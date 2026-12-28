import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { test, type TestContext } from 'node:test';
import {
  bytesToHex, decodeFunctionData, domainSeparator, encodeAbiParameters, encodeDeployData, encodeEventTopics,
  encodeFunctionData, encodeFunctionResult, getContractAddress, hashTypedData, hexToBytes, keccak256, padHex,
  stringToHex, toHex, type Abi, type Hex,
} from 'viem';
import { privateKeyToAccount } from 'viem/accounts';
import {
  prepareSharedClaimV5, scopeAuthorizationTypedDataV5, type ScopeAuthorizationV5, type SharedV5SourceSelection,
} from '../../sdk/src/shared-names-v5.ts';
import { reconcileSharedClaimV5 } from '../../sdk/src/shared-v5-receipts.ts';
import { dnsKey, encodeA, encodeRRset, RRTYPE } from '../src/encoding.ts';
import { sharedNameKeyFor, sharedNamespaceIdFor, sharedTokenIdFor } from '../src/shared-keys.ts';
import {
  displayNameLabelV5, isValidSharedTldV5, requireCanonicalSharedLabelV5, requireCanonicalSharedTldV5,
  sharedNameKeyForV5, sharedNamespaceIdForV5, sharedTokenIdForV5, visibleLengthV5,
} from '../src/shared-keys-v5.ts';
import {
  sharedRegistryV5Abi, sharedRegistryV5Build, sharedRegistryV5Immutables, sharedRegistryV5Sizes,
} from '../src/shared-v5-build.ts';
import { quoteScopeClaim, resolveSharedNameV5, type V5ScopeProofPort } from '../src/shared-v5-read.ts';
import { parseSharedRegistrySourceV5, sharedSourceSha256V5, verifySharedSourceV5 } from '../src/shared-v5-source.ts';

const h = (digit: string): Hex => {
  const hex = '0x' + digit.repeat(64);
  assertOkHex(hex);
  return hex;
};
function assertOkHex(value: unknown): asserts value is Hex {
  assert.ok(typeof value === 'string' && value.startsWith('0x') && /^0x[0-9a-f]*$/.test(value));
}

const artifact: { abi: Abi; bytecode: { object: Hex }; deployedBytecode: { object: Hex } } = JSON.parse(readFileSync(
  new URL('../../../out/SharedNameRegistryV5.sol/SharedNameRegistryV5.json', import.meta.url), 'utf8'));
const { abi } = artifact;
const initCode = artifact.bytecode.object;
const sourceCommit = 'a'.repeat(40);
const chainId = 31337;
const deployer = '0x1111111111111111111111111111111111111111';
const registry = getContractAddress({ from: deployer, nonce: 5n });
const recipient = '0x2222222222222222222222222222222222222222';
const paymentToken = '0x3333333333333333333333333333333333333333';
const grantSigner = '0x4444444444444444444444444444444444444444';
const holder = '0x5555555555555555555555555555555555555555';
const checkerA = '0x6666666666666666666666666666666666666666';
const tldController = '0x7777777777777777777777777777777777777777';
const localSubmitter = privateKeyToAccount(h('1'));
const tld = 'testtld';
const label = 'member001';
const namespaceId = sharedNamespaceIdForV5(tld);
const nameKey = sharedNameKeyForV5(namespaceId, label);
const tokenId = sharedTokenIdForV5(nameKey, 1n);
const deployment = { blockNumber: '5', blockHash: h('2'), transactionHash: h('3') };
const safeHash = h('4');
const claimBlockHash = h('5');
const relayHash = h('6');
const baseAuthority = {
  tld, controller: tldController, authorizationHash: h('7'), evidenceHash: h('8'), observedAt: 950n,
  validUntil: 1800n, revision: 2n, bindingRevision: 1n, freshnessVersion: 4n, issuanceEnabled: true, paused: false, opened: true,
};
const authorization: ScopeAuthorizationV5 = {
  namespaceId, communityId: h('9'), installationId: h('a'), controller: recipient,
  namespaceAuthorizationHash: baseAuthority.authorizationHash, namespaceAuthorizationRevision: baseAuthority.revision,
  evidenceHash: h('b'),
};
const requestId = h('c');
const timing = { signingMarginSeconds: 30, inclusionMarginSeconds: 30 };

function deployedCode(domainContract = registry, tamperOutsideImmutables = false, targetChainId: number = chainId) {
  const bytes = hexToBytes(artifact.deployedBytecode.object);
  for (const offset of sharedRegistryV5Immutables.paymentTokenOffsets) {
    bytes.set(hexToBytes(padHex(paymentToken)), offset);
  }
  bytes.set(hexToBytes(padHex(domainContract)), sharedRegistryV5Immutables.verifyingContractOffset);
  bytes.set(hexToBytes(padHex(toHex(targetChainId))), sharedRegistryV5Immutables.chainIdOffset);
  bytes.set(hexToBytes(domainSeparator({
    domain: { name: 'Community Names', version: '5', chainId: targetChainId, verifyingContract: registry },
  })), sharedRegistryV5Immutables.domainSeparatorOffset);
  bytes.set(hexToBytes(keccak256(stringToHex('Community Names'))), sharedRegistryV5Immutables.hashedNameOffset);
  bytes.set(hexToBytes(keccak256(stringToHex('5'))), sharedRegistryV5Immutables.hashedVersionOffset);
  if (tamperOutsideImmutables) bytes[0] ^= 1;
  return bytesToHex(bytes);
}

async function fixture(
  t: TestContext,
  overrideChainId: 31337 | 6343 | 4326 = 31337,
  overrideTld = tld,
  overrideLabel = label,
) {
  const nsId = sharedNamespaceIdForV5(overrideTld);
  const nKey = sharedNameKeyForV5(nsId, overrideLabel);
  const tId = sharedTokenIdForV5(nKey, 1n);
  const authBase = { ...baseAuthority, tld: overrideTld };
  const authScope: ScopeAuthorizationV5 = { ...authorization, namespaceId: nsId };
  const state = {
    code: deployedCode(registry, false, overrideChainId),
    now: 1005n, safeTimestamp: 1000n, safeHashRecheck: safeHash,
    deploymentInput: encodeDeployData({ abi, bytecode: initCode, args: [deployer, paymentToken, deployer, [checkerA], 1] }),
    authorityValidUntil: authBase.validUntil, authorityIssuanceEnabled: true,
    scopeEnabled: true, externalNamespaceValidUntil: 1600n,
    namespaceHash: authBase.authorizationHash, externalScopeEvidence: authScope.evidenceHash,
    externalScopeValidUntil: 1550n, expiry: 1200n, recordVersion: 0n, hasARecord: true,
    recordedHash: h('0'), recordedToken: 0n, recordedBlock: 0n,
    claimBlockReorg: false, claimBlockReads: 0, receiptLogPresent: true, wrongEvent: false, receiptsSucceeded: true,
    advanceClockOnSafeRecheck: 0n,
  };
  const currentAuthority = () => ({
    ...authBase,
    validUntil: state.authorityValidUntil,
    issuanceEnabled: state.authorityIssuanceEnabled,
  });
  const profile = () => ({
    schema: 'pirate.shared-registry-source/5', protocolVersion: 5, sourceCommit,
    sourceSha256: sharedRegistryV5Build.sourceSha256, abiSha256: sharedRegistryV5Build.abiSha256,
    chainId: overrideChainId, registry, runtimeCodeHash: keccak256(state.code), deployment,
    constructor: { admin: deployer, paymentToken, treasury: deployer, checkers: [checkerA], threshold: 1 },
  });
  function options() {
    const source = profile();
    return {
      source, expectedSourceSha256: sharedSourceSha256V5(source), abi, initCode, rpcUrl,
      maxAgeSeconds: 120, now: () => state.now,
    };
  }
  const preparationSource: SharedV5SourceSelection = {
    schema: 'pirate.shared-registry-v5-preparation/1',
    protocolVersion: 5, chainId: overrideChainId, registry, runtimeCodeHash: keccak256(state.code),
    sourceCommit, sourceSha256: sharedRegistryV5Build.sourceSha256, abiSha256: sharedRegistryV5Build.abiSha256,
  };
  const scopeHash = hashTypedData(scopeAuthorizationTypedDataV5(abi, preparationSource, authScope));
  const calls: string[] = [];
  const checks: string[] = [];
  const proofs: V5ScopeProofPort = {
    async verifyNamespace(context) {
      assert.equal(context.namespaceId, nsId);
      assert.equal(context.source.registry, registry);
      assert.equal(context.block.hash, safeHash);
      return {
        namespaceAuthorizationHash: state.namespaceHash, validUntil: state.externalNamespaceValidUntil,
        finish: async () => { checks.push('namespace'); },
      };
    },
    async verifyScope(context) {
      assert.deepEqual(context.authorization, authScope);
      return {
        evidenceHash: state.externalScopeEvidence, validUntil: state.externalScopeValidUntil,
        finish: async () => { checks.push('scope'); },
      };
    },
  };
  let original: Awaited<ReturnType<typeof originalClaim>> | undefined;
  function registryRead(data: Hex) {
    const call = decodeFunctionData({ abi, data });
    calls.push(call.functionName);
    const result = (value: unknown) => encodeFunctionResult({ abi, functionName: call.functionName, result: value });
    switch (call.functionName) {
      case 'PROTOCOL_VERSION': return result(5);
      case 'paymentToken': return result(paymentToken);
      case 'authority':
        assert.deepEqual(call.args, [nsId]);
        return result(currentAuthority());
      case 'scope':
        assert.deepEqual(call.args, [nsId, authScope.communityId]);
        return result({
          submitter: localSubmitter.address, grantSigner, totalClaimLimit: 5n, totalClaims: 1n, revision: 3n,
          enabled: state.scopeEnabled, authorizationHash: scopeHash,
          namespaceAuthorizationHash: authBase.authorizationHash,
          namespaceAuthorizationRevision: authBase.revision,
        });
      case 'policy':
        assert.deepEqual(call.args, [nsId]);
        return result({
          totalClaimLimit: 10n, totalClaims: 2n,
          revision: 5n, minFreeLabelLength: 8, configured: true,
        });
      case 'quote':
        assert.deepEqual(call.args, [nsId, authScope.communityId, overrideLabel]);
        return result({
          authorityRevision: authBase.revision, policyRevision: 5n, scopeRevision: 3n,
          generation: 1n, status: 0,
          reservedFor: '0x0000000000000000000000000000000000000000', initialPrice: 0n, paidPrice: (1n << 256n) - 1n,
          renewalToken: paymentToken, annualRenewalPrice: 10n, royaltyBps: 500,
          namespaceClaimsRemaining: 8n, scopeClaimsRemaining: 4n, minFreeLabelLength: 8,
          issuanceEnabled: true, salesEnabled: false,
          scopeAuthorizationHash: scopeHash, authorityValidUntil: state.authorityValidUntil,
        });
      case 'scopeAuthorizationHash':
        assert.deepEqual(call.args, [authScope]);
        return result(scopeHash);
      case 'currentToken': return result([tId, 1n, 1]);
      case 'effectiveOwner': return result(holder);
      case 'expiresAt': return result(state.expiry);
      case 'namespaceOf': return result(nsId);
      case 'recordVersion': return result(state.recordVersion);
      case 'record': return result(state.hasARecord && call.args?.[1] === dnsKey('', RRTYPE.A)
        ? encodeRRset({ ttl: 3600, rdatas: [encodeA('192.0.2.10')] }) : '0x');
      case 'claimReceipt':
        assert.deepEqual(call.args, [nsId, authScope.communityId, requestId]);
        return result({ requestHash: state.recordedHash, tokenId: state.recordedToken, blockNumber: state.recordedBlock });
      default: throw new Error('unexpected registry call ' + call.functionName);
    }
  }
  const block = (number: bigint, hash: Hex, timestamp: bigint) => ({
    number: toHex(number), hash, timestamp: toHex(timestamp), transactions: [],
  });
  const txStub = (hash: Hex, blockHash: Hex, blockNumber: bigint) => ({
    hash, blockHash, blockNumber: toHex(blockNumber), transactionIndex: '0x0',
  });
  function event() {
    assert.ok(original);
    const op = original.prepared;
    const entry = abi.find(item => item.type === 'event' && item.name === 'FreeNameClaimed');
    assert.ok(entry?.type === 'event');
    return {
      ...txStub(relayHash, claimBlockHash, 20n), transactionHash: relayHash, logIndex: '0x0', removed: false,
      address: registry, topics: encodeEventTopics({
        abi, eventName: 'FreeNameClaimed',
        args: { namespaceId: nsId, communityId: authScope.communityId, requestId },
      }),
      data: encodeAbiParameters(entry.inputs.filter(input => !input.indexed), [
        state.wrongEvent ? h('f') : op.requestHash, nKey, overrideLabel, tId, 1n, recipient,
        1020n + 365n * 86400n, op.annualRenewalPrice, op.royaltyBps,
      ]),
    };
  }
  function rpc(method: string, args: unknown[]) {
    switch (method) {
      case 'eth_chainId': return toHex(overrideChainId);
      case 'eth_getBlockByNumber':
        switch (args[0]) {
          case 'safe': return block(30n, safeHash, state.safeTimestamp);
          case '0x1e':
            if (state.advanceClockOnSafeRecheck > 0n) {
              state.now += state.advanceClockOnSafeRecheck;
              state.advanceClockOnSafeRecheck = 0n;
            }
            return block(30n, state.safeHashRecheck, state.safeTimestamp);
          case '0x5': return block(5n, deployment.blockHash, 800n);
          case '0x14':
            state.claimBlockReads += 1;
            return block(20n, state.claimBlockReorg && state.claimBlockReads > 1 ? h('f') : claimBlockHash, 1020n);
          default: throw new Error('unexpected block ' + args[0]);
        }
      case 'eth_getCode':
      case 'eth_call': {
        assert.deepEqual(args[1], { blockHash: safeHash, requireCanonical: true });
        if (method === 'eth_getCode') {
          assert.equal(args[0], registry);
          return state.code;
        }
        const call = args[0] as { to: string; data: Hex };
        assert.equal(call.to, registry);
        return registryRead(call.data);
      }
      case 'eth_getTransactionByHash':
        assert.deepEqual(args, [deployment.transactionHash]);
        return {
          ...txStub(deployment.transactionHash, deployment.blockHash, 5n), input: state.deploymentInput,
          from: deployer, nonce: '0x5', to: null, value: '0x0', type: '0x0',
        };
      case 'eth_getTransactionReceipt':
        if (args[0] === deployment.transactionHash) {
          return {
            ...txStub(deployment.transactionHash, deployment.blockHash, 5n),
            transactionHash: deployment.transactionHash, contractAddress: registry, logs: [], status: '0x1',
          };
        }
        assert.deepEqual(args, [relayHash]);
        return {
          ...txStub(relayHash, claimBlockHash, 20n), transactionHash: relayHash, contractAddress: null,
          logs: state.receiptLogPresent ? [event()] : [], status: state.receiptsSucceeded ? '0x1' : '0x0',
        };
      case 'eth_getLogs':
        assert.deepEqual(args, [{ address: registry, blockHash: claimBlockHash, topics: event().topics }]);
        return [event()];
      default: throw new Error('unexpected RPC method ' + method);
    }
  }
  const server = createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    const message = JSON.parse(body) as { id: number; method: string; params?: unknown[] };
    res.setHeader('content-type', 'application/json');
    try {
      res.end(JSON.stringify({ jsonrpc: '2.0', id: message.id, result: rpc(message.method, message.params ?? []) }));
    } catch (error) {
      res.end(JSON.stringify({ jsonrpc: '2.0', id: message.id, error: { code: -32000, message: String(error) } }));
    }
  });
  await new Promise<void>((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  t.after(() => new Promise<void>((resolve, reject) => server.close(error => error ? reject(error) : resolve())));
  const addr = server.address();
  assert.ok(addr && typeof addr !== 'string');
  const rpcUrl = 'http://127.0.0.1:' + addr.port;
  const quote = () => quoteScopeClaim(options(), { tld: overrideTld, label: overrideLabel, authorization: authScope }, proofs);
  async function originalClaim() {
    const checked = await quote();
    const prepared = prepareSharedClaimV5(abi, checked.preparationSource, checked.snapshot, checked.authorization,
      { requestId, label: overrideLabel, recipient }, checked.observedAt, timing);
    // A disposable fixture key signs bytes locally so relay recovery checks the real signed hash.
    const data = encodeFunctionData({ abi, functionName: 'claimFreeName', args: [prepared.claim, '0x12'] });
    const raw = await localSubmitter.signTransaction({
      chainId: overrideChainId, to: registry, nonce: 7, gas: 100000n,
      maxFeePerGas: 2n, maxPriorityFeePerGas: 1n, data,
    });
    assertEip1559(raw);
    return {
      selectionSha256: checked.selectionSha256, prepared,
      signed: { route: 'direct' as const, raw, hash: keccak256(raw), sender: localSubmitter.address, nonce: 7 },
    };
  }
  const arrangeRecovery = async (consumed = true) => {
    original = await originalClaim();
    state.now = 1035n;
    state.safeTimestamp = 1030n;
    if (consumed) {
      state.recordedHash = original.prepared.requestHash;
      state.recordedToken = tId;
      state.recordedBlock = 20n;
    }
    calls.length = 0;
    return original;
  };
  return { options, state, proofs, calls, checks, quote, arrangeRecovery, tokenId: tId, authScope };
}

function assertEip1559(raw: Hex): asserts raw is `0x02${string}` {
  assert.ok(raw.startsWith('0x02'));
}

const authorizeFixture = async () => {};

test('V5 identity keys preserve V4 values for plain names and allow emoji labels, xn-- TLDs, and all 3,772 cases', () => {
  assert.equal(sharedNamespaceIdForV5('pirate'), sharedNamespaceIdFor('pirate'));
  const pirateNs = sharedNamespaceIdForV5('pirate');
  assert.equal(sharedNameKeyForV5(pirateNs, 'nightowl'), sharedNameKeyFor(pirateNs, 'nightowl'));
  assert.equal(
    sharedTokenIdForV5(sharedNameKeyForV5(pirateNs, 'nightowl'), 1n),
    sharedTokenIdFor(sharedNameKeyFor(pirateNs, 'nightowl'), 1n),
  );

  // Refused labels: non-emoji punycode, empty xn--, non-xn double hyphen, hyphens at ends.
  for (const bad of ['', '-', 'a-', '-a', 'ab--cd', 'xn--', 'xn--80ak6aa92e', 'xn--a', 'xn--qg8h-', 'UPPER']) {
    assert.equal(visibleLengthV5(bad), 0, `expected refusal for ${bad}`);
    assert.equal(displayNameLabelV5(bad), '');
    assert.throws(() => requireCanonicalSharedLabelV5(bad), /label_invalid/);
  }

  // TLDs: any xn--* TLD up to 63 chars allowed (emoji or other scripts), other `--` at 3-4 refused.
  assert.equal(isValidSharedTldV5('harbor'), true);
  assert.equal(isValidSharedTldV5('xn--qg8h'), true);
  assert.equal(isValidSharedTldV5('xn--80ak6aa92e'), true);
  assert.equal(isValidSharedTldV5('xn--'), false);
  assert.equal(isValidSharedTldV5('ab--cd'), false);
  assert.doesNotThrow(() => requireCanonicalSharedTldV5('xn--80ak6aa92e'));
  assert.throws(() => requireCanonicalSharedTldV5('ab--cd'), /label_invalid/);

  // Exhaustively verify all 3,772 reference cases packed in test/shared/NameLabelCasesV5.t.sol.
  const solSource = readFileSync(new URL('../../../test/shared/NameLabelCasesV5.t.sol', import.meta.url), 'utf8');
  const hexChunks = [...solSource.matchAll(/return hex"([0-9a-fA-F]+)";/g)].map(m => Buffer.from(m[1], 'hex'));
  assert.ok(hexChunks.length >= 1);
  let accepted = 0;
  let refused = 0;
  for (const buf of hexChunks) {
    let p = 0;
    while (p < buf.length) {
      const lLen = buf[p++]!;
      const caseLabel = buf.subarray(p, p + lLen).toString('utf8');
      p += lLen;
      const wantLen = buf[p++]!;
      const dLen = buf[p++]!;
      const wantDisp = buf.subarray(p, p + dLen).toString('utf8');
      p += dLen;
      assert.equal(visibleLengthV5(caseLabel), wantLen, caseLabel);
      assert.equal(displayNameLabelV5(caseLabel), wantDisp, caseLabel);
      if (wantLen > 0) ++accepted;
      else ++refused;
    }
  }
  assert.equal(accepted, 3089);
  assert.equal(refused, 683);
});

test('V5 compiled ABI bundle, sizes, immutables, and source parser validate cleanly', () => {
  assert.ok(sharedRegistryV5Abi.length > 50);
  assert.ok(sharedRegistryV5Sizes.runtimeBytes <= 524_288);
  assert.ok(sharedRegistryV5Sizes.completeInitCodeBytes <= 548_864);
  assert.ok(sharedRegistryV5Immutables.paymentTokenOffsets.length >= 1);
  const source = {
    schema: 'pirate.shared-registry-source/5',
    protocolVersion: 5,
    sourceCommit,
    sourceSha256: sharedRegistryV5Build.sourceSha256,
    abiSha256: sharedRegistryV5Build.abiSha256,
    chainId: 4326,
    registry,
    runtimeCodeHash: h('a'),
    deployment,
    constructor: { admin: deployer, paymentToken, treasury: deployer, checkers: [checkerA], threshold: 1 },
  };
  assert.equal(parseSharedRegistrySourceV5(source).protocolVersion, 5);
  assert.throws(() => parseSharedRegistrySourceV5({ ...source, schema: 'pirate.shared-registry-source/4', protocolVersion: 4 }));
});

test('V5 source verifies exact selected profile, MegaETH mainnet 4326, calldata and compiled runtime', async t => {
  const f = await fixture(t);
  const checked = await verifySharedSourceV5(f.options());
  assert.equal(checked.source.registry, registry);
  assert.equal(checked.reader.block.hash, safeHash);
  await assert.rejects(verifySharedSourceV5({ ...f.options(), expectedSourceSha256: '0'.repeat(64) }), /source_mismatch/);
  const deploymentInput = f.state.deploymentInput;
  f.state.deploymentInput = '0x1234';
  await assert.rejects(verifySharedSourceV5(f.options()), /deployment_mismatch/);
  f.state.deploymentInput = deploymentInput;
  f.state.code = deployedCode(holder);
  await assert.rejects(verifySharedSourceV5(f.options()), /code_mismatch.*immutable/);
  f.state.code = deployedCode(registry, true);
  await assert.rejects(verifySharedSourceV5(f.options()), /code_mismatch.*outside/);

  // MegaETH mainnet chainId 4326 is accepted by the same source verifier.
  const mainnet = await fixture(t, 4326);
  const mainnetChecked = await verifySharedSourceV5(mainnet.options());
  assert.equal(mainnetChecked.source.chainId, 4326);
});

test('V5 quote binds label, both proof ports and preparation to one safe block', async t => {
  const f = await fixture(t);
  const q = await f.quote();
  assert.equal(q.snapshot.block.hash, safeHash);
  assert.equal(q.snapshot.block.tag, 'safe');
  assert.equal(q.snapshot.label, label);
  assert.equal(q.snapshot.externalValidUntil.namespace, 1600n);
  assert.equal(q.snapshot.externalValidUntil.scope, 1550n);
  assert.equal(q.verifiedValidUntil, 1550n);
  assert.equal(q.snapshot.quote.scopeClaimsRemaining, 4n);
  assert.equal(q.snapshot.scope.grantSigner, grantSigner);
  assert.equal(q.selectionSha256, f.options().expectedSourceSha256);
  const prepared = prepareSharedClaimV5(abi, q.preparationSource, q.snapshot, q.authorization,
    { requestId, label, recipient }, q.observedAt, timing);
  assert.equal(prepared.claim.deadline, 1549n);
  assert.deepEqual(f.checks, ['scope', 'namespace']);

  // Swapping label against a verified snapshot is refused.
  assert.throws(() => prepareSharedClaimV5(abi, q.preparationSource, q.snapshot, q.authorization,
    { requestId, label: 'member002', recipient }, q.observedAt, timing), /v5_label_mismatch/);

  // Tighter namespace proof bound propagates into snapshot and caps claim.deadline.
  f.state.externalNamespaceValidUntil = 1400n;
  const qTightNs = await f.quote();
  assert.equal(qTightNs.verifiedValidUntil, 1400n);
  assert.equal(qTightNs.snapshot.externalValidUntil.namespace, 1400n);
  const prepTightNs = prepareSharedClaimV5(abi, qTightNs.preparationSource, qTightNs.snapshot, qTightNs.authorization,
    { requestId, label, recipient }, qTightNs.observedAt, timing);
  assert.equal(prepTightNs.claim.deadline, 1399n);
  f.state.externalNamespaceValidUntil = 1600n;

  f.state.externalScopeEvidence = h('f');
  await assert.rejects(f.quote(), /source_mismatch.*scope proof/);
  f.state.externalScopeEvidence = authorization.evidenceHash;
  f.state.scopeEnabled = false;
  await assert.rejects(f.quote(), /authority_stale/);
});

test('V5 quote fails closed for lapsed attestation, proof expiry during final recheck, epoch mismatch and late reorg', async t => {
  const f = await fixture(t);
  f.state.authorityValidUntil = f.state.now;
  await assert.rejects(f.quote(), /authority_stale/);
  f.state.authorityValidUntil = baseAuthority.validUntil;
  f.state.namespaceHash = h('f');
  await assert.rejects(f.quote(), /namespace_mismatch/);
  f.state.namespaceHash = baseAuthority.authorizationHash;
  const options = f.options();
  // Scope proof expiring during proof.finish() refuses.
  f.state.externalScopeValidUntil = 1080n;
  await assert.rejects(quoteScopeClaim(options, { tld, label, authorization }, {
    ...f.proofs,
    async verifyScope(context) {
      const proof = await f.proofs.verifyScope(context);
      return { ...proof, finish: async () => { f.state.now = 1080n; } };
    },
  }), /authority_stale/);
  f.state.now = 1005n;
  f.state.externalScopeValidUntil = 1550n;

  // Namespace proof expiring during final v.finish() (after proof.finish & ns.finish) refuses!
  f.state.externalNamespaceValidUntil = 1060n;
  let nsFinished = false;
  await assert.rejects(quoteScopeClaim(options, { tld, label, authorization }, {
    ...f.proofs,
    async verifyNamespace(context) {
      const proof = await f.proofs.verifyNamespace(context);
      return {
        ...proof,
        finish: async () => {
          nsFinished = true;
          // Trigger clock advance past namespace proof expiry during v.finish()'s safe-block recheck.
          f.state.advanceClockOnSafeRecheck = 55n;
        },
      };
    },
  }), /authority_stale/);
  assert.equal(nsFinished, true);
  f.state.now = 1005n;
  f.state.externalNamespaceValidUntil = 1600n;

  await assert.rejects(quoteScopeClaim(options, { tld, label, authorization }, {
    ...f.proofs,
    async verifyScope(context) {
      const proof = await f.proofs.verifyScope(context);
      return { ...proof, finish: async () => { f.state.safeHashRecheck = h('f'); } };
    },
  }), /source_unconfirmed/);
});

test('V5 subpath package exports expose resolver, ABI and SDK V5 entrypoints cleanly', async () => {
  const resolverV5 = await import('@pirate-registry/resolver/v5');
  const abiV5 = await import('@pirate-registry/resolver/abi/v5', { with: { type: 'json' } });
  const sdkV5 = await import('@pirate-registry/sdk/v5');
  assert.equal(typeof resolverV5.verifySharedSourceV5, 'function');
  assert.equal(typeof resolverV5.quoteScopeClaim, 'function');
  assert.equal(typeof resolverV5.resolveSharedNameV5, 'function');
  assert.equal(resolverV5.sharedRegistryV5Build.abiSha256, sharedRegistryV5Build.abiSha256);
  assert.equal(abiV5.default.protocolVersion, 5);
  assert.deepEqual(abiV5.default.abi, sharedRegistryV5Abi);
  assert.equal(typeof sdkV5.launchDefaultAnnualRenewalPrice, 'function');
  assert.equal(typeof sdkV5.prepareSharedClaimV5, 'function');
  assert.equal(typeof sdkV5.reconcileSharedClaimV5, 'function');
});

test('V5 resolution succeeds across lapsed attestation and disabled issuance while refusing stale external proof or changed delegation', async t => {
  const f = await fixture(t);
  // Lapsed on-chain attestation & disabled issuance & revoked scope:
  // issuance preflight refuses, but active-name resolution succeeds!
  f.state.authorityValidUntil = 999n;
  f.state.authorityIssuanceEnabled = false;
  f.state.scopeEnabled = false;
  f.state.externalNamespaceValidUntil = 1100n;
  await assert.rejects(f.quote(), /authority_stale/);

  const result = await resolveSharedNameV5(f.options(), { name: 'MEMBER001.testtld.', dnsTypes: ['A'] }, f.proofs);
  assert.equal(result.token.holder, holder);
  assert.equal(result.token.recordVersion, 0n);
  assert.equal(result.usableUntil, 1100n);
  assert.deepEqual(result.records.dns.A, { ttl: 95, values: ['192.0.2.10'] });
  assert.ok(!f.calls.includes('scope'));
  assert.deepEqual(f.checks, ['namespace']);

  // After a transfer advances recordVersion and clears records, resolver reports empty records and new version.
  f.state.recordVersion = 1n;
  f.state.hasARecord = false;
  const afterTransfer = await resolveSharedNameV5(f.options(), { name: 'member001.testtld', dnsTypes: ['A'] }, f.proofs);
  assert.equal(afterTransfer.token.recordVersion, 1n);
  assert.equal(afterTransfer.records.dns.A, undefined);

  // Changed external HNS delegation refuses resolution.
  f.state.namespaceHash = h('f');
  await assert.rejects(resolveSharedNameV5(f.options(), { name: 'member001.testtld', dnsTypes: ['A'] }, f.proofs),
    /namespace_mismatch/);
  f.state.namespaceHash = baseAuthority.authorizationHash;

  // Expired external HNS proof refuses resolution.
  f.state.externalNamespaceValidUntil = f.state.now;
  await assert.rejects(resolveSharedNameV5(f.options(), { name: 'member001.testtld', dnsTypes: ['A'] }, f.proofs),
    /authority_stale/);
  f.state.externalNamespaceValidUntil = 1100n;

  await assert.rejects(resolveSharedNameV5(f.options(), { name: 'members.' + '\u212a' + 'ey' }, f.proofs), /label_invalid/);
});

test('V5 quote, resolution and recovery work for emoji names on emoji TLDs with 30-day authority', async t => {
  const emojiTld = 'xn--qg8h';
  const emojiLabel = 'xn--1-2sn360a5p05cja68nfd94cbwhy35e';
  const f = await fixture(t, 31337, emojiTld, emojiLabel);
  f.state.authorityValidUntil = 950n + 30n * 86400n;
  const quoted = await f.quote();
  assert.equal(quoted.snapshot.label, emojiLabel);
  assert.equal(quoted.snapshot.quote.royaltyBps, 500);
  const resolved = await resolveSharedNameV5(f.options(), { name: `${emojiLabel}.${emojiTld}`, dnsTypes: ['A'] }, f.proofs);
  assert.equal(resolved.token.tokenId, f.tokenId);
  assert.deepEqual(resolved.records.dns.A?.values, ['192.0.2.10']);
  const original = await f.arrangeRecovery(true);
  const rec = await reconcileSharedClaimV5(f.options(), original, authorizeFixture);
  assert.equal(rec.state, 'consumed');
  if (rec.state !== 'consumed') assert.fail('consumed receipt required');
  assert.equal(rec.original.tokenId, f.tokenId);
  assert.equal(rec.original.royaltyBps, 500);
});

test('V5 recovery accepts an exact consumed claim from a different relay without consulting current usability', async t => {
  const f = await fixture(t);
  const original = await f.arrangeRecovery();
  const r = await reconcileSharedClaimV5(f.options(), original, async approved => {
    approved.selectionSha256 = '0'.repeat(64);
  });
  assert.equal(r.state, 'consumed');
  if (r.state !== 'consumed') assert.fail('consumed receipt required');
  assert.equal(r.transactionHash, relayHash);
  assert.equal(r.expectedTransactionHash, original.signed.hash);
  assert.equal(r.transactionHashChanged, true);
  assert.equal(r.original.recipient, recipient);
  assert.equal(r.original.tokenId, tokenId);
  assert.equal(r.automaticReissueAllowed, false);
  assert.equal(r.resolutionEligibility, 'not-checked');
  assert.ok(!f.calls.some(call => ['authority', 'scope', 'effectiveOwner'].includes(call)));
});

test('V5 recovery rejects a different original, different event, missing receipt log and receipt reorg', async t => {
  const f = await fixture(t);
  const original = await f.arrangeRecovery();
  const recover = () => reconcileSharedClaimV5(f.options(), original, authorizeFixture);
  await assert.rejects(reconcileSharedClaimV5(f.options(), {
    ...original,
    signed: { ...original.signed, hash: relayHash },
  }, authorizeFixture), /digest_mismatch/);
  await assert.rejects(reconcileSharedClaimV5(f.options(), {
    ...original,
    selectionSha256: '0'.repeat(64),
  }, authorizeFixture), /source_mismatch/);
  f.state.wrongEvent = true;
  await assert.rejects(recover(), /receipt_mismatch/);
  f.state.wrongEvent = false;
  f.state.receiptLogPresent = false;
  await assert.rejects(recover(), /receipt_mismatch/);
  f.state.receiptLogPresent = true;
  f.state.receiptsSucceeded = false;
  await assert.rejects(recover(), /receipt_reorg/);
  f.state.receiptsSucceeded = true;
  f.state.claimBlockReads = 0;
  f.state.claimBlockReorg = true;
  await assert.rejects(recover(), /receipt_reorg/);
});

test('V5 empty recovery uses safe time, never permits reissue and refuses contradictory records', async t => {
  const f = await fixture(t);
  const original = await f.arrangeRecovery(false);
  const recover = () => reconcileSharedClaimV5(f.options(), original, authorizeFixture);
  f.state.safeTimestamp = original.prepared.claim.deadline;
  f.state.now = f.state.safeTimestamp + 1n;
  const pending = await recover();
  assert.equal(pending.state, 'pending');
  assert.equal(pending.automaticReissueAllowed, false);
  f.state.safeTimestamp += 1n;
  const expired = await recover();
  assert.equal(expired.state, 'expired-unconsumed');
  assert.equal(expired.automaticReissueAllowed, false);
  f.state.recordedToken = tokenId;
  await assert.rejects(recover(), /receipt_mismatch/);
});

test('V5 recovery refuses an outer transaction without its selected gateway verifier', async t => {
  const f = await fixture(t);
  const original = await f.arrangeRecovery();
  const gatewayAddress = '0x9999999999999999999999999999999999999999';
  const outerData = '0x1234';
  const raw = await localSubmitter.signTransaction({
    chainId, to: gatewayAddress, nonce: 7, gas: 100000n,
    maxFeePerGas: 2n, maxPriorityFeePerGas: 1n, data: outerData,
  });
  assertEip1559(raw);
  const gatewaySelectionSha256 = 'a'.repeat(64);
  const gateway = {
    ...original, signed: {
      ...original.signed, route: 'gateway' as const,
      gatewaySelectionSha256, raw, hash: keccak256(raw),
    },
  };
  await assert.rejects(reconcileSharedClaimV5(f.options(), {
    ...gateway,
    signed: { ...gateway.signed, gatewaySelectionSha256: '' },
  }, authorizeFixture), /source_mismatch.*gateway/);
  await assert.rejects(reconcileSharedClaimV5(f.options(), gateway, authorizeFixture), /gateway_verifier_required/);
  await assert.rejects(reconcileSharedClaimV5(f.options(), {
    ...gateway,
    signed: { ...gateway.signed, route: 'direct' },
  }, authorizeFixture), /digest_mismatch.*direct/);
  assert.ok(!f.calls.includes('claimReceipt'));
  await assert.rejects(reconcileSharedClaimV5(f.options(), gateway, authorizeFixture, {
    async verifyOriginalGatewayCall() {
      return encodeFunctionData({
        abi, functionName: 'claimFreeName',
        args: [{ ...original.prepared.claim, label: 'member002' }, '0x12'],
      });
    },
  }), /digest_mismatch.*calldata/);
  const r = await reconcileSharedClaimV5(f.options(), gateway, authorizeFixture, {
    async verifyOriginalGatewayCall(input) {
      assert.equal(input.source.registry, registry);
      assert.equal(input.gatewaySelectionSha256, gatewaySelectionSha256);
      assert.equal(input.block.hash, safeHash);
      assert.equal(input.data, outerData);
      assert.equal(input.target, gatewayAddress);
      assert.equal(input.original.signed?.raw, raw);
      return encodeFunctionData({ abi, functionName: 'claimFreeName', args: [original.prepared.claim, '0x12'] });
    },
  });
  assert.equal(r.state, 'consumed');
  assert.equal(r.expectedTransactionHash, gateway.signed.hash);
  assert.equal(r.automaticReissueAllowed, false);
});
