import {
  decodeFunctionData, encodeFunctionData, getAddress, hashTypedData, keccak256, parseEventLogs,
  parseTransaction, recoverTransactionAddress, type Address, type Hex, type TransactionSerialized,
} from 'viem';
import type { PinnedBlock } from '../../resolver/src/evm.ts';
import { requireShared } from '../../resolver/src/shared-errors.ts';
import { sharedNameKeyForV5, sharedTokenIdForV5 } from '../../resolver/src/shared-keys-v5.ts';
import { verifySharedSourceV5, type SharedRegistrySourceV5, type SharedV5SourceOptions } from '../../resolver/src/shared-v5-source.ts';
import { claimTypedDataV5, scopeAuthorizationTypedDataV5, type FreeClaimV5, type prepareSharedClaimV5 } from './shared-names-v5.ts';

const ZERO_DIGEST = '0x' + '0'.repeat(64);
type Prepared = ReturnType<typeof prepareSharedClaimV5>;
export interface SharedV5RecoveryOriginal {
  selectionSha256: string;
  prepared: Prepared;
  signed?: {
    raw: TransactionSerialized;
    hash: Hex;
    sender: Address;
    nonce: number;
  } & ({ route: 'direct' } | { route: 'gateway'; gatewaySelectionSha256: string });
}
/** The gateway owner authenticates the selected gateway and its exact outer
 * transaction, then returns the registry calldata for this single claim.
 * This port neither broadcasts nor substitutes a different operation. */
export interface SharedV5GatewayRecoveryPort {
  verifyOriginalGatewayCall(input: {
    source: SharedRegistrySourceV5;
    gatewaySelectionSha256: string;
    block: PinnedBlock;
    original: SharedV5RecoveryOriginal;
    target: Address;
    data: Hex;
  }): Promise<Hex>;
}
interface ClaimEvent {
  namespaceId: Hex;
  communityId: Hex;
  requestId: Hex;
  requestHash: Hex;
  nameKey: Hex;
  label: string;
  tokenId: bigint;
  generation: bigint;
  recipient: Address;
  expiry: bigint;
  annualRenewalPrice: bigint;
  royaltyBps: number;
}

/** Verify historical consumption independently of current HNS and ownership.
 * A relay may consume the exact claim in another transaction. It does not
 * confirm the original signed transaction or authorize releasing its nonce. */
export async function reconcileSharedClaimV5(options: SharedV5SourceOptions,
  original: SharedV5RecoveryOriginal, authorizeRecovery: (original: SharedV5RecoveryOriginal) => Promise<void>,
  gateway?: SharedV5GatewayRecoveryPort) {
  const saved = structuredClone(original);
  // Own a single original before any asynchronous authorization or RPC.
  await authorizeRecovery(structuredClone(saved));
  const { prepared: op, signed } = saved;
  requireShared(op.schema === 'pirate.member-name-claim/5' && op.transactionReady === false,
    'operation_version', 'unsupported V5 recovery envelope');
  requireShared(saved.selectionSha256 === options.expectedSourceSha256, 'source_mismatch', 'V5 recovery profile differs from original');
  const v = await verifySharedSourceV5(options);
  const { source, reader, abi } = v;
  const c = op.claim;
  requireShared(op.source.schema === v.preparationSource.schema && op.source.protocolVersion === 5
    && op.source.sourceCommit === source.sourceCommit && op.source.sourceSha256 === source.sourceSha256
    && op.source.abiSha256 === source.abiSha256 && op.source.chainId === source.chainId
    && getAddress(op.source.registry) === source.registry && op.source.runtimeCodeHash === source.runtimeCodeHash
    && getAddress(op.renewalToken) === source.constructor.paymentToken,
    'source_mismatch', 'V5 recovery source differs from original');
  requireShared(c.communityId === op.authorization.communityId && c.namespaceId === op.authorization.namespaceId
    && c.authorityRevision === op.authorization.namespaceAuthorizationRevision
    && c.scopeAuthorizationHash === hashTypedData(scopeAuthorizationTypedDataV5(abi, v.preparationSource, op.authorization))
    && op.requestHash === hashTypedData(claimTypedDataV5(abi, v.preparationSource, c)),
    'digest_mismatch', 'stored V5 operation changed');
  const nameKey = sharedNameKeyForV5(c.namespaceId, c.label);
  const tokenId = sharedTokenIdForV5(nameKey, c.generation);
  if (signed) {
    requireShared(keccak256(signed.raw) === signed.hash, 'digest_mismatch', 'original signed transaction hash differs');
    const tx = parseTransaction(signed.raw);
    requireShared(tx.chainId === source.chainId && tx.to != null && (tx.value ?? 0n) === 0n
      && tx.nonce === signed.nonce && tx.data !== undefined
      && getAddress(await recoverTransactionAddress({ serializedTransaction: signed.raw })) === getAddress(signed.sender),
      'digest_mismatch', 'original signed transaction fields differ');
    const target = getAddress(tx.to);
    let calldata = tx.data;
    if (signed.route === 'gateway') {
      requireShared(/^[0-9a-f]{64}(?![\s\S])/.test(signed.gatewaySelectionSha256),
        'source_mismatch', 'missing original V5 gateway profile pin');
      requireShared(target !== source.registry && typeof gateway?.verifyOriginalGatewayCall === 'function',
        'gateway_verifier_required', 'original outer transaction requires an owned V5 gateway verifier');
      calldata = await gateway.verifyOriginalGatewayCall(structuredClone({
        source, block: reader.block,
        gatewaySelectionSha256: signed.gatewaySelectionSha256, original: saved, target, data: tx.data,
      }));
    } else {
      requireShared(signed.route === 'direct' && target === source.registry,
        'digest_mismatch', 'original direct transaction target differs');
    }
    const call = decodeFunctionData({ abi, data: calldata });
    requireShared(call.functionName === 'claimFreeName' && call.args?.length === 2,
      'digest_mismatch', 'original transaction does not call V5 claim');
    const [claim, grant] = call.args as readonly [FreeClaimV5, Hex];
    requireShared(hashTypedData(claimTypedDataV5(abi, v.preparationSource, claim)) === op.requestHash
      && encodeFunctionData({ abi, functionName: 'claimFreeName', args: [c, grant] }) === calldata,
      'digest_mismatch', 'original signed V5 calldata differs');
  }
  const recorded = await reader.read(source.registry, abi, 'claimReceipt', [c.namespaceId, c.communityId, c.requestId]) as {
    requestHash: Hex; tokenId: bigint; blockNumber: bigint;
  };
  const provenance = {
    observedBlock: reader.block, selectionSha256: v.selectionSha256,
    registry: source.registry, chainId: source.chainId, requestHash: op.requestHash,
    expectedTransactionHash: signed?.hash, automaticReissueAllowed: false as const,
  };

  if (recorded.requestHash === ZERO_DIGEST) {
    requireShared(recorded.tokenId === 0n && recorded.blockNumber === 0n, 'receipt_mismatch', 'malformed empty V5 receipt');
    await v.finish();
    return {
      ...provenance, state: reader.block.timestamp > c.deadline ? 'expired-unconsumed' as const : 'pending' as const,
      reason: 'no_canonical_claim_receipt' as const,
    };
  }
  requireShared(recorded.requestHash === op.requestHash && recorded.tokenId === tokenId,
    'receipt_conflict', 'request ID was consumed by another V5 operation');
  requireShared(recorded.blockNumber >= BigInt(source.deployment.blockNumber)
    && recorded.blockNumber <= reader.block.number, 'receipt_unconfirmed', 'V5 claim is newer than the safe block');
  requireShared(await reader.read(source.registry, abi, 'namespaceOf', [tokenId]) === c.namespaceId,
    'receipt_mismatch', 'original V5 token namespace differs');
  const claimBlock = await reader.client.getBlock({ blockNumber: recorded.blockNumber });
  requireShared(claimBlock.number === recorded.blockNumber && claimBlock.hash !== null
    && claimBlock.timestamp >= c.issuedAt && claimBlock.timestamp <= c.deadline,
    'receipt_reorg', 'V5 claim block unavailable');
  const entry = abi.find(item => item.type === 'event' && item.name === 'FreeNameClaimed');
  requireShared(entry?.type === 'event', 'abi_mismatch', 'compiled V5 claim event unavailable');
  const logs = await reader.client.getLogs({
    address: source.registry, blockHash: claimBlock.hash,
    event: entry, args: { namespaceId: c.namespaceId, communityId: c.communityId, requestId: c.requestId },
  });
  const events = parseEventLogs({ abi, eventName: 'FreeNameClaimed', logs, strict: true })
    .map(event => ({ event, args: event.args as ClaimEvent | undefined }))
    .filter(({ args }) => args?.communityId === c.communityId && args?.requestId === c.requestId);
  requireShared(events.length === 1, 'receipt_ambiguous', 'expected one canonical V5 claim event');
  const { event, args } = events[0];
  requireShared(args !== undefined && !event.removed && getAddress(event.address) === source.registry
    && event.blockHash === claimBlock.hash && event.blockNumber === claimBlock.number && event.transactionHash !== null
    && typeof event.logIndex === 'number' && Number.isSafeInteger(event.logIndex) && event.logIndex >= 0
    && args.namespaceId === c.namespaceId && args.requestHash === op.requestHash && args.nameKey === nameKey
    && args.tokenId === tokenId && args.generation === c.generation && args.label === c.label
    && getAddress(args.recipient) === getAddress(c.recipient)
    && args.expiry === claimBlock.timestamp + 365n * 24n * 60n * 60n
    && args.annualRenewalPrice === op.annualRenewalPrice
    && Number(args.royaltyBps) === op.royaltyBps,
    'receipt_mismatch', 'V5 claim event differs from retained original');
  const receipt = await reader.client.getTransactionReceipt({ hash: event.transactionHash });
  requireShared(receipt.status === 'success' && receipt.transactionHash === event.transactionHash
    && receipt.blockHash === claimBlock.hash && receipt.blockNumber === claimBlock.number,
    'receipt_reorg', 'V5 claim transaction is not canonical and successful');
  const matching = receipt.logs.filter(log => !log.removed && getAddress(log.address) === source.registry
    && log.transactionHash === event.transactionHash && log.blockHash === claimBlock.hash
    && log.blockNumber === claimBlock.number && log.logIndex === event.logIndex && log.data === event.data
    && log.topics.length === event.topics.length && log.topics.every((topic, i) => topic === event.topics[i]));
  requireShared(matching.length === 1, 'receipt_mismatch', 'V5 claim log absent from successful receipt');
  const canonical = await reader.client.getBlock({ blockNumber: recorded.blockNumber });
  requireShared(canonical.number === claimBlock.number && canonical.hash === claimBlock.hash
    && canonical.timestamp === claimBlock.timestamp, 'receipt_reorg', 'V5 claim block changed during recovery');
  await v.finish();
  return {
    ...provenance, state: 'consumed' as const, transactionHash: receipt.transactionHash,
    transactionHashChanged: signed !== undefined && signed.hash !== receipt.transactionHash,
    original: {
      tokenId, generation: c.generation, recipient: getAddress(c.recipient), expiry: args.expiry,
      annualRenewalPrice: args.annualRenewalPrice, royaltyBps: Number(args.royaltyBps),
      renewalToken: source.constructor.paymentToken,
    },
    claimBlock: { number: recorded.blockNumber, hash: claimBlock.hash }, resolutionEligibility: 'not-checked' as const,
  };
}
