// Disposable local-chain acceptance for SharedNameRegistryV4 (assignment 1).
// Spawns an ephemeral Anvil configured with MegaETH's 524,288-byte runtime
// code-size limit, deploys the real compiled V4 bytecode, and replays all
// launch acceptance cases end to end through the V4 SDK and resolver packages.
import assert from 'node:assert/strict';
import { execFileSync, spawn, type ChildProcess } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { setTimeout as sleep } from 'node:timers/promises';
import {
  createPublicClient, createTestClient, createWalletClient, defineChain, encodeFunctionData, http, keccak256,
  parseEventLogs, stringToHex, type Abi, type Hex,
} from 'viem';
import { mnemonicToAccount } from 'viem/accounts';
import { dnsKey, encodeA, encodeRRset, RRTYPE, textKey } from '../packages/resolver/src/encoding.ts';
import { sharedNamespaceIdFor } from '../packages/resolver/src/shared-keys.ts';
import {
  sharedRegistryV4Abi, sharedRegistryV4Build, sharedRegistryV4Sizes,
} from '../packages/resolver/src/shared-v4-build.ts';
import {
  quoteScopeClaim, resolveSharedNameV4, type V4ScopeProofPort,
} from '../packages/resolver/src/shared-v4-read.ts';
import { sharedSourceSha256V4, verifySharedSourceV4 } from '../packages/resolver/src/shared-v4-source.ts';
import {
  claimTypedDataV4, launchDefaultAnnualRenewalPrice, prepareSharedClaimV4, type ScopeAuthorizationV4,
} from '../packages/sdk/src/shared-names-v4.ts';
import { reconcileSharedClaimV4 } from '../packages/sdk/src/shared-v4-receipts.ts';

const ROOT = new URL('../', import.meta.url);
const MNEMONIC = 'test test test test test test test test test test test junk';
const NFS = (1n << 256n) - 1n;
const ZERO_DIGEST = ('0x' + '0'.repeat(64)) as Hex;

function assertEip1559(raw: Hex): asserts raw is `0x02${string}` {
  assert.ok(raw.startsWith('0x02'), 'expected EIP-1559 serialized transaction');
}

function freePort(): Promise<number> {
  return new Promise((resolve, reject) => {
    const server = createServer();
    server.once('error', reject);
    server.listen(0, '127.0.0.1', () => {
      const addr = server.address();
      assert.ok(addr && typeof addr !== 'string');
      const { port } = addr;
      server.close(err => err ? reject(err) : resolve(port));
    });
  });
}

async function startEphemeralAnvil(port: number): Promise<ChildProcess> {
  const anvilBin = process.env.ANVIL_BIN ?? `${process.env.HOME}/.foundry/bin/anvil`;
  const child = spawn(anvilBin, [
    '--port', String(port),
    '--slots-in-an-epoch', '1',
    '--code-size-limit', '524288',
    '--silent',
  ], { stdio: 'ignore' });
  const rpcUrl = `http://127.0.0.1:${port}`;
  const client = createPublicClient({ transport: http(rpcUrl, { retryCount: 0 }) });
  const deadline = Date.now() + 20_000;
  while (Date.now() < deadline) {
    try {
      if (await client.getChainId() === 31337) return child;
    } catch {}
    await sleep(100);
  }
  child.kill('SIGTERM');
  throw new Error('timed out waiting for ephemeral anvil');
}

async function main() {
  const port = await freePort();
  const rpcUrl = `http://127.0.0.1:${port}`;
  const anvil = await startEphemeralAnvil(port);
  try {
    const publicClient = createPublicClient({ transport: http(rpcUrl, { retryCount: 0 }) });
    const chain = defineChain({
      id: 31337, name: 'v4 local acceptance',
      nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
      rpcUrls: { default: { http: [rpcUrl] } },
    });
    const testClient = createTestClient({ chain, mode: 'anvil', transport: http(rpcUrl) });
    const accounts = Array.from({ length: 10 }, (_, addressIndex) => mnemonicToAccount(MNEMONIC, { addressIndex }));
    const [
      admin, refresher, treasury, grantSigner, submitter,
      memberA, memberB, communityOperator, communityPayee, buyer,
    ] = accounts;
    const wallet = (index: number) => createWalletClient({ chain, account: accounts[index], transport: http(rpcUrl) });

    const loadArtifact = (name: string) => JSON.parse(readFileSync(
      new URL(`out/${name}.sol/${name}.json`, ROOT), 'utf8',
    )) as { abi: Abi; bytecode: { object: Hex }; deployedBytecode: { object: Hex } };
    const mockUsdc = loadArtifact('MockUSDC');
    const v4Artifact = loadArtifact('SharedNameRegistryV4');
    assert.deepEqual(v4Artifact.abi, sharedRegistryV4Abi, 'generated V4 ABI differs from compiled artifact');

    const deploy = async (artifact: { abi: Abi; bytecode: { object: Hex } }, args: readonly unknown[]) => {
      const hash = await wallet(0).deployContract({ abi: artifact.abi, bytecode: artifact.bytecode.object, args });
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.equal(receipt.status, 'success');
      assert.ok(receipt.contractAddress);
      return receipt;
    };
    const settle = () => testClient.mine({ blocks: 2 });

    const usdcReceipt = await deploy(mockUsdc, []);
    const paymentToken = usdcReceipt.contractAddress!;
    const v4Receipt = await deploy(v4Artifact, [admin.address, paymentToken, treasury.address]);
    const registry = v4Receipt.contractAddress!;
    await settle();

    // Measure actual live deployed bytecode and verify against MegaETH limits + source verifier.
    const liveCode = await publicClient.getCode({ address: registry });
    assert.ok(liveCode && liveCode !== '0x');
    const liveRuntimeBytes = (liveCode.length - 2) / 2;
    assert.equal(liveRuntimeBytes, sharedRegistryV4Sizes.runtimeBytes);
    assert.ok(liveRuntimeBytes <= 524_288, 'runtime exceeds MegaETH 524,288-byte limit');
    assert.ok(sharedRegistryV4Sizes.completeInitCodeBytes <= 548_864, 'complete initcode exceeds MegaETH 548,864-byte limit');

    const sourceCommit = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: ROOT, encoding: 'utf8' }).trim();
    const source = {
      schema: 'pirate.shared-registry-source/4' as const,
      protocolVersion: 4 as const,
      sourceCommit,
      sourceSha256: sharedRegistryV4Build.sourceSha256,
      abiSha256: sharedRegistryV4Build.abiSha256,
      chainId: 31337 as const,
      registry,
      runtimeCodeHash: keccak256(liveCode),
      deployment: {
        blockNumber: v4Receipt.blockNumber.toString(),
        blockHash: v4Receipt.blockHash,
        transactionHash: v4Receipt.transactionHash,
      },
      constructor: { admin: admin.address, paymentToken, treasury: treasury.address },
    };
    const expectedSourceSha256 = sharedSourceSha256V4(source);
    const currentNow = async () => (await publicClient.getBlock()).timestamp;
    const sourceOptions = async () => {
      const now = await currentNow();
      return {
        source, expectedSourceSha256, abi: v4Artifact.abi, initCode: v4Artifact.bytecode.object,
        rpcUrl, maxAgeSeconds: 300, now: () => now,
      };
    };

    // Proves real deployed bytecode matches every compiler immutable offset and template hash.
    await verifySharedSourceV4(await sourceOptions());

    const writeReg = async (accountIndex: number, functionName: string, args: readonly unknown[]) => {
      const hash = await wallet(accountIndex).writeContract({
        address: registry, abi: v4Artifact.abi, functionName, args,
      } as never);
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.equal(receipt.status, 'success', `${functionName} failed`);
      return receipt;
    };
    const writeUsdc = async (accountIndex: number, functionName: string, args: readonly unknown[]) => {
      const hash = await wallet(accountIndex).writeContract({
        address: paymentToken, abi: mockUsdc.abi, functionName, args,
      } as never);
      const receipt = await publicClient.waitForTransactionReceipt({ hash });
      assert.equal(receipt.status, 'success', `usdc.${functionName} failed`);
      return receipt;
    };
    const expectRegRevert = async (accountIndex: number, functionName: string, args: readonly unknown[]) => {
      await assert.rejects(wallet(accountIndex).writeContract({
        address: registry, abi: v4Artifact.abi, functionName, args,
      } as never));
    };

    await writeReg(0, 'setRefresher', [refresher.address]);

    const pirateNs = sharedNamespaceIdFor('pirate');
    const clubNs = sharedNamespaceIdFor('club');
    const pirateAuthHash = keccak256(stringToHex('hns-pirate-auth-epoch-1'));
    const clubAuthHash = keccak256(stringToHex('hns-club-auth-epoch-1'));
    const platformCommunity = keccak256(stringToHex('pirate-platform-scope'));
    const now0 = await currentNow();

    // Launch default ~$0.10/year for 6-decimal USD payment token (100_000 native units).
    const launchRenewalPrice = launchDefaultAnnualRenewalPrice(6);
    assert.equal(launchRenewalPrice, 100_000n);

    // Admit .pirate (launch posture: sales disabled, 100% Pirate, 14d max lifetime, min free length 8).
    await writeReg(0, 'registerNamespace', [
      'pirate', false, admin.address, treasury.address, 10_000, 14n * 86400n, launchRenewalPrice,
    ]);
    await writeReg(0, 'attestNamespace', [
      pirateNs, pirateAuthHash, keccak256(stringToHex('pirate-evidence-1')), now0, now0 + 1800n, true, ZERO_DIGEST,
    ]);
    await writeReg(0, 'configurePolicy', [pirateNs, 100n, 8]);
    const pirateScopeAuth: ScopeAuthorizationV4 = {
      namespaceId: pirateNs, communityId: platformCommunity,
      installationId: keccak256(stringToHex('pirate-platform-installation')),
      controller: admin.address, namespaceAuthorizationHash: pirateAuthHash,
      namespaceAuthorizationRevision: 1n, evidenceHash: keccak256(stringToHex('pirate-scope-evidence-1')),
    };
    await writeReg(0, 'authorizeScope', [pirateScopeAuth, submitter.address, grantSigner.address, 50n, 0n]);

    // Admit second TLD .club (community operator, community payee, 15% Pirate share, 30d max lifetime).
    await writeReg(0, 'registerNamespace', [
      'club', false, communityOperator.address, communityPayee.address, 1500, 30n * 86400n, launchRenewalPrice,
    ]);
    await writeReg(0, 'attestNamespace', [
      clubNs, clubAuthHash, keccak256(stringToHex('club-evidence-1')), now0, now0 + 86400n, true, ZERO_DIGEST,
    ]);
    await writeReg(0, 'configurePolicy', [clubNs, 100n, 8]);
    const clubScopeAuth: ScopeAuthorizationV4 = {
      namespaceId: clubNs, communityId: platformCommunity,
      installationId: keccak256(stringToHex('club-installation')),
      controller: communityOperator.address, namespaceAuthorizationHash: clubAuthHash,
      namespaceAuthorizationRevision: 1n, evidenceHash: keccak256(stringToHex('club-scope-evidence-1')),
    };
    await writeReg(0, 'authorizeScope', [clubScopeAuth, submitter.address, grantSigner.address, 50n, 0n]);
    await settle();

    const makeProofs = (authHash: Hex, externalValidUntil: bigint, scopeEvidence = pirateScopeAuth.evidenceHash): V4ScopeProofPort => ({
      async verifyNamespace() {
        return { namespaceAuthorizationHash: authHash, validUntil: externalValidUntil, finish: async () => {} };
      },
      async verifyScope() {
        return { evidenceHash: scopeEvidence, validUntil: externalValidUntil, finish: async () => {} };
      },
    });

    const timing = { signingMarginSeconds: 30, inclusionMarginSeconds: 30 };

    // -----------------------------------------------------------------------
    // Acceptance 1: Two members from different communities claim free .pirate
    // names through one platform scope with no recipient signature; same label
    // under .club goes to a different holder.
    // -----------------------------------------------------------------------
    const claimViaPlatform = async (tld: string, scopeAuth: ScopeAuthorizationV4, authHash: Hex,
      label: string, recipient: `0x${string}`, reqTag: string) => {
      const opts = await sourceOptions();
      const extUntil = opts.now() + 3600n;
      const quoted = await quoteScopeClaim(opts, { tld, label, authorization: scopeAuth },
        makeProofs(authHash, extUntil, scopeAuth.evidenceHash));
      assert.equal(quoted.snapshot.label, label);
      const swappedLabel = label.length < 63 ? `${label}x` : `${label.slice(0, -1)}${label.endsWith('z') ? 'y' : 'z'}`;
      assert.throws(() => prepareSharedClaimV4(v4Artifact.abi, quoted.preparationSource, quoted.snapshot,
        quoted.authorization, { requestId: keccak256(stringToHex(`${reqTag}-swap`)), label: swappedLabel, recipient },
        quoted.observedAt, timing), /v4_label_mismatch/);
      const prepared = prepareSharedClaimV4(v4Artifact.abi, quoted.preparationSource, quoted.snapshot,
        quoted.authorization, { requestId: keccak256(stringToHex(reqTag)), label, recipient },
        quoted.observedAt, timing);
      const grantSig = await grantSigner.signTypedData(claimTypedDataV4(v4Artifact.abi, quoted.preparationSource, prepared.claim));
      const data = encodeFunctionData({ abi: v4Artifact.abi, functionName: 'claimFreeName', args: [prepared.claim, grantSig] });
      const nonce = await publicClient.getTransactionCount({ address: submitter.address });
      const raw = await submitter.signTransaction({
        chainId: 31337, to: registry, nonce, gas: 500_000n,
        maxFeePerGas: 2_000_000_000n, maxPriorityFeePerGas: 1_000_000_000n, data,
      });
      assertEip1559(raw);
      const txHash = await publicClient.sendRawTransaction({ serializedTransaction: raw });
      const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });
      assert.equal(receipt.status, 'success');
      await settle();
      const recovered = await reconcileSharedClaimV4(await sourceOptions(), {
        selectionSha256: quoted.selectionSha256, prepared,
        signed: { route: 'direct', raw, hash: keccak256(raw), sender: submitter.address, nonce },
      }, async () => {});
      assert.equal(recovered.state, 'consumed');
      return recovered.original.tokenId;
    };

    const pirateIdA = await claimViaPlatform('pirate', pirateScopeAuth, pirateAuthHash, 'memberone', memberA.address, 'req-a');
    const pirateIdB = await claimViaPlatform('pirate', pirateScopeAuth, pirateAuthHash, 'membertwo', memberB.address, 'req-b');
    const clubIdA = await claimViaPlatform('club', clubScopeAuth, clubAuthHash, 'memberone', buyer.address, 'req-club-a');
    assert.notEqual(pirateIdA, clubIdA);
    assert.equal(await publicClient.readContract({ address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [pirateIdA] }), memberA.address);
    assert.equal(await publicClient.readContract({ address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [pirateIdB] }), memberB.address);
    assert.equal(await publicClient.readContract({ address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [clubIdA] }), buyer.address);

    // -----------------------------------------------------------------------
    // Acceptance 2: Community operator prices 4-char names, buyer registers
    // by paying, proceeds split by admitted share (15/85), payee and Pirate
    // withdraw independently, and operator attempts against .pirate all revert.
    // -----------------------------------------------------------------------
    await writeReg(7, 'setLengthPrices', [clubNs, [NFS, NFS, NFS, 50_000_000n, 20_000_000n, 20_000_000n, 20_000_000n, NFS]]);
    await writeReg(7, 'setPremiumPrices', [clubNs, ['flagship'], [250_000_000n]]);
    await writeReg(7, 'setSalesEnabled', [clubNs, true]);
    const paidQuote = await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'quotePaid', args: [clubNs, 'jazz', 1],
    }) as { purchasable: boolean; primaryPrice: bigint; annualRenewalPrice: bigint; totalCost: bigint };
    assert.equal(paidQuote.purchasable, true);
    assert.equal(paidQuote.primaryPrice, 50_000_000n);
    assert.equal(paidQuote.annualRenewalPrice, launchRenewalPrice);
    assert.equal(paidQuote.totalCost, 50_000_000n);
    const premium8Quote = await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'quotePaid', args: [clubNs, 'flagship', 1],
    }) as { purchasable: boolean; primaryPrice: bigint; annualRenewalPrice: bigint; totalCost: bigint };
    assert.equal(premium8Quote.purchasable, true);
    assert.equal(premium8Quote.primaryPrice, 250_000_000n);
    assert.equal(premium8Quote.annualRenewalPrice, launchRenewalPrice);

    await writeUsdc(0, 'mint', [buyer.address, 400_000_000n]);
    await writeUsdc(9, 'approve', [registry, 400_000_000n]);
    await writeReg(9, 'register', [
      clubNs, 'jazz', 1, buyer.address, 50_000_000n, launchRenewalPrice, (await currentNow()) + 600n,
    ]);
    await writeReg(9, 'register', [
      clubNs, 'flagship', 1, buyer.address, 250_000_000n, launchRenewalPrice, (await currentNow()) + 600n,
    ]);

    // Verify self-contained on-chain tokenURI JSON + SVG decoding (no external DNS/HTTP)
    // and marketplace operator transfer with record/manager reset for a paid name.
    const [jazzId] = await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'currentToken', args: [clubNs, 'jazz'],
    }) as [bigint, bigint, number];
    const [flagshipId] = await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'currentToken', args: [clubNs, 'flagship'],
    }) as [bigint, bigint, number];
    // Premium $250 first-year name locks the decoupled $0.10/yr renewal rate, surviving operator repricing!
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'lockedRenewalPrice', args: [flagshipId],
    }), launchRenewalPrice);
    await writeReg(7, 'setAnnualRenewalPrice', [clubNs, 2_000_000n]);
    // Stale maxAnnualRenewalPrice (100_000) reverts when operator raised renewal to 2_000_000 between quote and mint!
    await expectRegRevert(9, 'register', [
      clubNs, 'rock', 1, buyer.address, 50_000_000n, launchRenewalPrice, (await currentNow()) + 600n,
    ]);
    // Existing holder of flagship.club still renews cheaply at locked $0.10/yr and emits ERC-4906 MetadataUpdate!
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'supportsInterface', args: ['0x49064906'],
    }), true);
    const renewReceipt = await writeReg(9, 'renew', [flagshipId, 1, launchRenewalPrice, (await currentNow()) + 600n]);
    const metaUpdates = parseEventLogs({
      abi: v4Artifact.abi, eventName: 'MetadataUpdate', logs: renewReceipt.logs, strict: true,
    }) as { args: { _tokenId: bigint } }[];
    assert.equal(metaUpdates.length, 1);
    assert.equal(metaUpdates[0].args._tokenId, flagshipId);
    await writeReg(7, 'setAnnualRenewalPrice', [clubNs, launchRenewalPrice]);

    const decodeTokenUri = async (tokenId: bigint) => {
      const uri = await publicClient.readContract({
        address: registry, abi: v4Artifact.abi, functionName: 'tokenURI', args: [tokenId],
      }) as string;
      assert.ok(uri.startsWith('data:application/json;base64,'), 'expected base64 JSON data URI');
      const metadata = JSON.parse(Buffer.from(uri.slice('data:application/json;base64,'.length), 'base64').toString('utf8')) as {
        name: string;
        description: string;
        image: string;
        attributes: { trait_type: string; value: string | number; display_type?: string }[];
      };
      assert.ok(metadata.image.startsWith('data:image/svg+xml;base64,'), 'expected base64 SVG image data URI');
      const svg = Buffer.from(metadata.image.slice('data:image/svg+xml;base64,'.length), 'base64').toString('utf8');
      return { metadata, svg };
    };

    const pirateCard = await decodeTokenUri(pirateIdA);
    const pirateExpiry = await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'expiresAt', args: [pirateIdA],
    }) as bigint;
    const expectedUtcDate = new Date(Number(pirateExpiry) * 1000).toISOString().slice(0, 10);
    assert.equal(pirateCard.metadata.name, 'memberone.pirate');
    assert.ok(pirateCard.svg.includes('memberone.pirate'));
    assert.ok(pirateCard.svg.includes(`Expires ${expectedUtcDate} UTC`));
    assert.ok(pirateCard.metadata.attributes.some(a => a.trait_type === 'Status' && a.value === 'Active'));
    assert.ok(pirateCard.metadata.attributes.some(a => a.trait_type === 'Expires' && a.value === Number(pirateExpiry)));

    const paidCard = await decodeTokenUri(flagshipId);
    assert.equal(paidCard.metadata.name, 'flagship.club');
    assert.ok(paidCard.svg.includes('flagship.club'));

    // Maximum-length valid name (63-char label + "." + 63-char TLD = 127 chars):
    // full JSON name preserved and SVG splits across two 11px lines fitting inside the 600px viewBox.
    const maxTld = 't01234567890123456789012345678901234567890123456789012345678901';
    const maxLabel = 'l01234567890123456789012345678901234567890123456789012345678901';
    const maxNs = sharedNamespaceIdFor(maxTld);
    const maxAuthHash = keccak256(stringToHex('hns-max-auth-1'));
    const maxNow = await currentNow();
    await writeReg(0, 'registerNamespace', [
      maxTld, false, admin.address, treasury.address, 10_000, 14n * 86400n, launchRenewalPrice,
    ]);
    await writeReg(0, 'attestNamespace', [
      maxNs, maxAuthHash, keccak256(stringToHex('max-evidence-1')), maxNow, maxNow + 86400n, true, ZERO_DIGEST,
    ]);
    await writeReg(0, 'configurePolicy', [maxNs, 10n, 8]);
    const maxScopeAuth: ScopeAuthorizationV4 = {
      namespaceId: maxNs, communityId: platformCommunity,
      installationId: keccak256(stringToHex('max-installation')),
      controller: admin.address, namespaceAuthorizationHash: maxAuthHash,
      namespaceAuthorizationRevision: 1n, evidenceHash: keccak256(stringToHex('max-scope-evidence-1')),
    };
    await writeReg(0, 'authorizeScope', [maxScopeAuth, submitter.address, grantSigner.address, 10n, 0n]);
    await settle();
    const maxId = await claimViaPlatform(maxTld, maxScopeAuth, maxAuthHash, maxLabel, memberA.address, 'req-max');
    const maxCard = await decodeTokenUri(maxId);
    assert.equal(maxCard.metadata.name, `${maxLabel}.${maxTld}`);
    assert.equal(maxCard.metadata.name.length, 127);
    assert.ok(maxCard.svg.includes(`font-size="11" font-weight="700">${maxLabel}</text>`));
    assert.ok(maxCard.svg.includes(`font-size="11" font-weight="700">.${maxTld}</text>`));

    // Marketplace operator approval & transfer on both a free .pirate name (single approve)
    // and a paid .club name (setApprovalForAll) clears records and manager.
    await writeReg(6, 'setRecord', [pirateIdB, textKey('wallet'), stringToHex(memberB.address)]);
    await writeReg(6, 'setRecordManager', [pirateIdB, submitter.address]);
    await writeReg(6, 'approve', [communityOperator.address, pirateIdB]);
    await writeReg(7, 'safeTransferFrom', [memberB.address, memberA.address, pirateIdB]);
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [pirateIdB],
    }), memberA.address);
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'recordVersion', args: [pirateIdB],
    }), 1n);
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'record', args: [pirateIdB, textKey('wallet')],
    }), '0x');

    await writeReg(9, 'setRecord', [jazzId, textKey('wallet'), stringToHex(buyer.address)]);
    await writeReg(9, 'setRecordManager', [jazzId, submitter.address]);
    await writeReg(9, 'setApprovalForAll', [communityOperator.address, true]);
    await writeReg(7, 'safeTransferFrom', [buyer.address, memberA.address, jazzId]);
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [jazzId],
    }), memberA.address);
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'recordVersion', args: [jazzId],
    }), 1n);
    assert.equal(await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'record', args: [jazzId, textKey('wallet')],
    }), '0x');

    await writeReg(6, 'withdraw', [communityPayee.address]);
    await writeReg(6, 'sweep', []);
    // Total collected on .club = 50M + 250M + 0.10M renewal = 300_100_000 (15% Pirate = 45_015_000, 85% payee = 255_085_000).
    assert.equal(await publicClient.readContract({ address: paymentToken, abi: mockUsdc.abi, functionName: 'balanceOf', args: [communityPayee.address] }), 255_085_000n);
    assert.equal(await publicClient.readContract({ address: paymentToken, abi: mockUsdc.abi, functionName: 'balanceOf', args: [treasury.address] }), 45_015_000n);

    // Operator tries every power against .pirate -> all revert.
    await expectRegRevert(7, 'setPrice', [pirateNs, 10_000_000n]);
    await expectRegRevert(7, 'setLengthPrices', [pirateNs, [10_000_000n]]);
    await expectRegRevert(7, 'setPremiumPrices', [pirateNs, ['memberone'], [10_000_000n]]);
    await expectRegRevert(7, 'clearPremiumPrices', [pirateNs, ['memberone']]);
    await expectRegRevert(7, 'setReservations', [pirateNs, ['memberone'], [communityOperator.address]]);
    await expectRegRevert(7, 'setSalesEnabled', [pirateNs, true]);
    await expectRegRevert(7, 'setNamespacePayee', [pirateNs, communityPayee.address]);
    await expectRegRevert(7, 'setAnnualRenewalPrice', [pirateNs, 1_000_000n]);

    // -----------------------------------------------------------------------
    // Acceptance 3: Attestation lapses -> issuance stops, existing names still
    // resolve through resolveSharedNameV4, refresher key reopens issuance, and
    // no scope needs re-admission. Also verify self-transfer & holder-transfer
    // record versioning through resolver readback.
    // -----------------------------------------------------------------------
    await writeReg(5, 'setRecord', [pirateIdA, dnsKey('', RRTYPE.A), encodeRRset({ ttl: 3600, rdatas: [encodeA('192.0.2.42')] })]);
    await writeReg(5, 'setRecord', [pirateIdA, textKey('wallet'), stringToHex(memberA.address)]);
    await settle();

    // Warp past .pirate's validUntil (1800s).
    await testClient.increaseTime({ seconds: 2000 });
    await settle();
    const lapsedNow = await currentNow();

    // Issuance preflight refuses on lapsed attestation.
    await assert.rejects(
      quoteScopeClaim(await sourceOptions(), { tld: 'pirate', label: 'memberthree', authorization: pirateScopeAuth },
        makeProofs(pirateAuthHash, lapsedNow + 3600n)),
      /authority_stale/,
    );
    // Resolution succeeds despite lapsed on-chain attestation, bounded by live external HNS proof.
    const resolvedLapsed = await resolveSharedNameV4(
      await sourceOptions(), { name: 'memberone.pirate', dnsTypes: ['A'], textKeys: ['wallet'] },
      makeProofs(pirateAuthHash, lapsedNow + 1200n),
    );
    assert.equal(resolvedLapsed.token.holder, memberA.address);
    assert.equal(resolvedLapsed.token.recordVersion, 0n);
    assert.deepEqual(resolvedLapsed.records.dns.A?.values, ['192.0.2.42']);
    assert.equal(resolvedLapsed.records.text.wallet, memberA.address);

    // Self-transfer preserves records; transfer to memberB clears records and bumps recordVersion to 1.
    await writeReg(5, 'transferFrom', [memberA.address, memberA.address, pirateIdA]);
    await settle();
    const afterSelf = await resolveSharedNameV4(
      await sourceOptions(), { name: 'memberone.pirate', dnsTypes: ['A'], textKeys: ['wallet'] },
      makeProofs(pirateAuthHash, (await currentNow()) + 1200n),
    );
    assert.equal(afterSelf.token.recordVersion, 0n);
    assert.equal(afterSelf.records.text.wallet, memberA.address);

    await writeReg(5, 'transferFrom', [memberA.address, memberB.address, pirateIdA]);
    await settle();
    const afterTransfer = await resolveSharedNameV4(
      await sourceOptions(), { name: 'memberone.pirate', dnsTypes: ['A'], textKeys: ['wallet'] },
      makeProofs(pirateAuthHash, (await currentNow()) + 1200n),
    );
    assert.equal(afterTransfer.token.holder, memberB.address);
    assert.equal(afterTransfer.token.recordVersion, 1n);
    assert.equal(afterTransfer.records.dns.A, undefined);
    assert.equal(afterTransfer.records.text.wallet, undefined);

    // Refresher key reopens .pirate issuance without touching admin or re-admitting scope.
    const refreshNow = await currentNow();
    await writeReg(1, 'refreshNamespace', [
      pirateNs, pirateAuthHash, keccak256(stringToHex('pirate-evidence-2')),
      refreshNow, refreshNow + 7n * 86400n, 1n, 1n,
    ]);
    // Lower maxAuthorityLifetime below the live 7-day attestation: official readers
    // still agree with on-chain eligibility and complete the free claim.
    await writeReg(0, 'setMaxAuthorityLifetime', [pirateNs, 3600n]);
    await settle();
    const pirateIdC = await claimViaPlatform('pirate', pirateScopeAuth, pirateAuthHash, 'memberthree', memberA.address, 'req-c');
    assert.equal(await publicClient.readContract({ address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [pirateIdC] }), memberA.address);

    // -----------------------------------------------------------------------
    // Acceptance 4: Complete migrationRequired=true pre-opening import
    // lifecycle (multi-batch import -> pre-opening immutability -> finalize &
    // open -> resolver verify -> disable issuance -> permanent import latch +
    // holder rights still work).
    // -----------------------------------------------------------------------
    const migNs = sharedNamespaceIdFor('migpirate');
    const migAuthHash = keccak256(stringToHex('hns-migpirate-auth-1'));
    const migManifestHash = keccak256(stringToHex('pirate.shared-names-migration/1:local-acceptance'));
    const migNow = await currentNow();
    const importedExpiry = migNow + 200n * 86400n;
    await writeReg(0, 'registerNamespace', [
      'migpirate', true, admin.address, treasury.address, 10_000, 14n * 86400n, launchRenewalPrice,
    ]);
    await writeReg(0, 'importNames', [migNs, [{
      label: 'importedone',
      holder: memberA.address,
      expiry: importedExpiry,
      annualRenewalPrice: 2_000_000n,
      records: [{ key: textKey('wallet'), value: stringToHex(memberA.address) }],
    }]]);
    await writeReg(0, 'importNames', [migNs, [{
      label: 'importedtwo',
      holder: memberB.address,
      expiry: importedExpiry,
      annualRenewalPrice: 0n,
      records: [{ key: textKey('wallet'), value: stringToHex(memberB.address) }],
    }]]);
    const [importedIdOne] = await publicClient.readContract({
      address: registry, abi: v4Artifact.abi, functionName: 'currentToken', args: [migNs, 'importedone'],
    }) as [bigint, bigint, number];
    // Pre-opening immutability: holder cannot transfer, edit records, set manager or renew before opening.
    await expectRegRevert(5, 'transferFrom', [memberA.address, memberB.address, importedIdOne]);
    await expectRegRevert(5, 'setRecord', [importedIdOne, textKey('wallet'), stringToHex(memberB.address)]);
    await expectRegRevert(5, 'setRecordManager', [importedIdOne, submitter.address]);
    await expectRegRevert(5, 'renew', [importedIdOne, 1, 2_000_000n, (await currentNow()) + 600n]);

    await writeReg(0, 'attestNamespace', [
      migNs, migAuthHash, keccak256(stringToHex('mig-evidence-1')),
      migNow, migNow + 7n * 86400n, true, migManifestHash,
    ]);
    await settle();
    const resolvedImported = await resolveSharedNameV4(
      await sourceOptions(), { name: 'importedone.migpirate', textKeys: ['wallet'] },
      makeProofs(migAuthHash, (await currentNow()) + 1200n),
    );
    assert.equal(resolvedImported.token.holder, memberA.address);
    assert.equal(resolvedImported.token.expiry, importedExpiry);
    assert.equal(resolvedImported.token.recordVersion, 0n);
    assert.equal(resolvedImported.records.text.wallet, memberA.address);

    await writeReg(0, 'setNamespaceIssuance', [migNs, false]);
    await expectRegRevert(0, 'importNames', [migNs, [{
      label: 'importedthree',
      holder: memberB.address,
      expiry: importedExpiry,
      annualRenewalPrice: 0n,
      records: [],
    }]]);

    // After opening and disabling issuance, holder rights still work cleanly.
    await writeUsdc(0, 'mint', [memberA.address, 10_000_000n]);
    await writeUsdc(5, 'approve', [registry, 10_000_000n]);
    await writeReg(5, 'setRecord', [importedIdOne, textKey('wallet'), stringToHex('updated-after-disable')]);
    await writeReg(5, 'renew', [importedIdOne, 1, 2_000_000n, (await currentNow()) + 600n]);
    await writeReg(5, 'transferFrom', [memberA.address, memberB.address, importedIdOne]);
    assert.equal(
      await publicClient.readContract({ address: registry, abi: v4Artifact.abi, functionName: 'effectiveOwner', args: [importedIdOne] }),
      memberB.address,
    );

    console.log(JSON.stringify({
      schema: 'pirate.shared-v4-local-acceptance/1',
      passed: true,
      chainId: 31337,
      anvilCodeSizeLimit: 524_288,
      registry,
      sourceCommit,
      sizes: sharedRegistryV4Sizes,
      checks: [
        'live deployment on anvil --code-size-limit 524288',
        'verifySharedSourceV4 against live deployed bytecode and compiler immutable offsets',
        'acceptance 1: multi-community platform scope without recipient signature + cross-TLD uniqueness',
        'acceptance 2: community operator pricing, paid register, 15/85 split, pull withdraw & sweep, operator isolation',
        'acceptance 3: lapsed attestation refuses issuance while resolveSharedNameV4 succeeds; refresher reopens without scope re-admission; transfer record versioning',
        'acceptance 4: migrationRequired=true import -> finalize/open -> resolver verify -> disable -> permanent import latch',
      ],
    }, null, 2));
  } finally {
    anvil.kill('SIGTERM');
  }
}

main().catch((error: unknown) => {
  console.error(error instanceof Error ? error.stack : String(error));
  process.exitCode = 1;
});
