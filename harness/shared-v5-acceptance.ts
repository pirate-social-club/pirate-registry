// Disposable local-chain acceptance for SharedNameRegistryV5.
// Spawns an ephemeral Anvil configured with MegaETH's 524,288-byte runtime
// code-size limit, deploys the real compiled V5 bytecode, and verifies:
//   - Bytecode/immutable template verification and MegaETH size ceilings
//   - Plain & emoji free claims, visible-length pricing, emoji & Cyrillic TLDs
//   - Seller door (auction + zero-price community-coin sale) and 730-day authority
//   - Valid JSON and strict XML well-formedness on rendered tokenURI metadata
import assert from 'node:assert/strict';
import { execFileSync, spawn, type ChildProcess } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { setTimeout as sleep } from 'node:timers/promises';
import {
  createPublicClient, createTestClient, createWalletClient, defineChain, encodeFunctionData, http, keccak256,
  stringToHex, type Abi, type Hex,
} from 'viem';
import { mnemonicToAccount } from 'viem/accounts';
import { dnsKey, encodeA, encodeRRset, RRTYPE } from '../packages/resolver/src/encoding.ts';
import { sharedNamespaceIdForV5 } from '../packages/resolver/src/shared-keys-v5.ts';
import {
  sharedRegistryV5Abi, sharedRegistryV5Build, sharedRegistryV5Sizes,
} from '../packages/resolver/src/shared-v5-build.ts';
import {
  quoteScopeClaim, resolveSharedNameV5, type V5ScopeProofPort,
} from '../packages/resolver/src/shared-v5-read.ts';
import { sharedSourceSha256V5, verifySharedSourceV5 } from '../packages/resolver/src/shared-v5-source.ts';
import {
  claimTypedDataV5, launchDefaultAnnualRenewalPrice, prepareSharedClaimV5, type ScopeAuthorizationV5,
} from '../packages/sdk/src/shared-names-v5.ts';
import { reconcileSharedClaimV5 } from '../packages/sdk/src/shared-v5-receipts.ts';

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

/** Strict XML well-formedness checker for self-contained SVG strings. */
function assertStrictValidSvgXml(svg: string): void {
  assert.ok(svg.startsWith('<svg ') && svg.endsWith('</svg>'), 'expected <svg> root element');
  const stack: string[] = [];
  let i = 0;
  while (i < svg.length) {
    if (svg[i] === '<') {
      const close = svg.indexOf('>', i + 1);
      assert.ok(close > i, 'unclosed XML tag');
      const raw = svg.slice(i + 1, close);
      assert.ok(!raw.includes('<'), 'unescaped < inside XML tag');
      if (raw.startsWith('/')) {
        const name = raw.slice(1).trim();
        assert.equal(stack.pop(), name, `mismatched XML closing tag </${name}>`);
      } else {
        const selfClosing = raw.endsWith('/');
        const body = selfClosing ? raw.slice(0, -1).trim() : raw.trim();
        const space = body.search(/\s/);
        const name = space === -1 ? body : body.slice(0, space);
        assert.match(name, /^[A-Za-z_][A-Za-z0-9_:-]*$/, `invalid XML element name ${name}`);
        if (space !== -1) {
          const attrs = body.slice(space + 1).trim();
          assert.match(attrs, /^(?:[A-Za-z_][A-Za-z0-9_:-]*="[^"<>&]*"(?:\s+|$))+$/, `malformed XML attributes: ${attrs}`);
        }
        if (!selfClosing) stack.push(name);
      }
      i = close + 1;
    } else {
      const next = svg.indexOf('<', i);
      const text = next === -1 ? svg.slice(i) : svg.slice(i, next);
      assert.ok(!/[<>&]/.test(text), `unescaped XML character in text node: ${text}`);
      i = next === -1 ? svg.length : next;
    }
  }
  assert.equal(stack.length, 0, `unclosed XML elements: ${stack.join(',')}`);
}

function decodeAndValidateTokenUri(uri: string) {
  assert.ok(uri.startsWith('data:application/json;base64,'));
  const jsonText = Buffer.from(uri.slice('data:application/json;base64,'.length), 'base64').toString('utf8');
  const meta = JSON.parse(jsonText) as {
    name: string;
    description: string;
    image: string;
    attributes: Array<{ trait_type: string; value: string | number; display_type?: string }>;
  };
  assert.equal(meta.description, `${meta.name} on Handshake.`);
  assert.ok(!jsonText.includes('Pirate') && !jsonText.includes('PSN'), 'old brand string must not appear in metadata');
  assert.ok(meta.image.startsWith('data:image/svg+xml;base64,'));
  const svg = Buffer.from(meta.image.slice('data:image/svg+xml;base64,'.length), 'base64').toString('utf8');
  assertStrictValidSvgXml(svg);
  return { meta, svg };
}

async function main() {
  const port = await freePort();
  const rpcUrl = `http://127.0.0.1:${port}`;
  const anvil = await startEphemeralAnvil(port);
  try {
    const publicClient = createPublicClient({ transport: http(rpcUrl, { retryCount: 0 }) });
    const chain = defineChain({
      id: 31337, name: 'v5 local acceptance',
      nativeCurrency: { name: 'Ether', symbol: 'ETH', decimals: 18 },
      rpcUrls: { default: { http: [rpcUrl] } },
    });
    const testClient = createTestClient({ chain, mode: 'anvil', transport: http(rpcUrl) });
    const accounts = Array.from({ length: 10 }, (_, addressIndex) => mnemonicToAccount(MNEMONIC, { addressIndex }));
    const [
      admin, refresher, treasury, grantSigner, submitter,
      memberA, communityOperator, communityPayee, buyer, seller,
    ] = accounts;
    const wallet = (index: number) => createWalletClient({ chain, account: accounts[index], transport: http(rpcUrl) });

    const loadArtifact = (name: string) => JSON.parse(readFileSync(
      new URL(`out/${name}.sol/${name}.json`, ROOT), 'utf8',
    )) as { abi: Abi; bytecode: { object: Hex }; deployedBytecode: { object: Hex } };
    const mockUsdc = loadArtifact('MockUSDC');
    const v5Artifact = loadArtifact('SharedNameRegistryV5');
    assert.deepEqual(v5Artifact.abi, sharedRegistryV5Abi, 'generated V5 ABI differs from compiled artifact');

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
    const v5Receipt = await deploy(v5Artifact, [admin.address, paymentToken, treasury.address]);
    const registry = v5Receipt.contractAddress!;
    await settle();

    const liveCode = await publicClient.getCode({ address: registry });
    assert.ok(liveCode && liveCode !== '0x');
    const liveRuntimeBytes = (liveCode.length - 2) / 2;
    assert.equal(liveRuntimeBytes, sharedRegistryV5Sizes.runtimeBytes);
    assert.ok(liveRuntimeBytes <= 524_288, 'V5 runtime exceeds MegaETH 524,288-byte limit');
    assert.ok(sharedRegistryV5Sizes.completeInitCodeBytes <= 548_864, 'V5 initcode exceeds MegaETH 548,864-byte limit');

    const sourceCommit = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: ROOT, encoding: 'utf8' }).trim();
    const source = {
      schema: 'pirate.shared-registry-source/5' as const,
      protocolVersion: 5 as const,
      sourceCommit,
      sourceSha256: sharedRegistryV5Build.sourceSha256,
      abiSha256: sharedRegistryV5Build.abiSha256,
      chainId: 31337 as const,
      registry,
      runtimeCodeHash: keccak256(liveCode),
      deployment: {
        blockNumber: v5Receipt.blockNumber.toString(),
        blockHash: v5Receipt.blockHash,
        transactionHash: v5Receipt.transactionHash,
      },
      constructor: { admin: admin.address, paymentToken, treasury: treasury.address },
    };
    const expectedSourceSha256 = sharedSourceSha256V5(source);
    const currentNow = async () => (await publicClient.getBlock()).timestamp;
    const sourceOptions = async () => {
      const now = await currentNow();
      return {
        source, expectedSourceSha256, abi: v5Artifact.abi, initCode: v5Artifact.bytecode.object,
        rpcUrl, maxAgeSeconds: 300, now: () => now,
      };
    };

    await verifySharedSourceV5(await sourceOptions());

    const writeReg = async (accountIndex: number, functionName: string, args: readonly unknown[]) => {
      const hash = await wallet(accountIndex).writeContract({
        address: registry, abi: v5Artifact.abi, functionName, args,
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

    await writeReg(0, 'setRefresher', [refresher.address]);

    const waveTld = 'xn--qg8h';
    const cyrillicTld = 'xn--80ak6aa92e';
    const waveNs = sharedNamespaceIdForV5(waveTld);
    const cyrillicNs = sharedNamespaceIdForV5(cyrillicTld);
    const waveAuthHash = keccak256(stringToHex('hns-wave-auth'));
    const cyrillicAuthHash = keccak256(stringToHex('hns-cyrillic-auth'));
    const communityId = keccak256(stringToHex('community-v5-acceptance'));
    const renewalPrice = launchDefaultAnnualRenewalPrice(6);
    const now0 = await currentNow();

    // Admit emoji TLD (xn--qg8h) with 730-day authority lifetime!
    await writeReg(0, 'registerNamespace', [
      waveTld, false, communityOperator.address, communityPayee.address, 1500, 730n * 86400n, renewalPrice,
    ]);
    await writeReg(0, 'attestNamespace', [
      waveNs, waveAuthHash, keccak256(stringToHex('wave-ev-1')), now0, now0 + 730n * 86400n, true, ZERO_DIGEST,
    ]);
    await writeReg(0, 'configurePolicy', [waveNs, 100n, 8]);
    const waveScopeAuth: ScopeAuthorizationV5 = {
      namespaceId: waveNs, communityId, installationId: keccak256(stringToHex('inst-wave')),
      controller: communityOperator.address, namespaceAuthorizationHash: waveAuthHash,
      namespaceAuthorizationRevision: 1n, evidenceHash: keccak256(stringToHex('wave-scope-ev')),
    };
    await writeReg(0, 'authorizeScope', [waveScopeAuth, submitter.address, grantSigner.address, 50n, 0n]);

    // Admit Cyrillic TLD (xn--80ak6aa92e) with 730-day authority lifetime!
    await writeReg(0, 'registerNamespace', [
      cyrillicTld, false, communityOperator.address, communityPayee.address, 1000, 730n * 86400n, renewalPrice,
    ]);
    await writeReg(0, 'attestNamespace', [
      cyrillicNs, cyrillicAuthHash, keccak256(stringToHex('cyr-ev-1')), now0, now0 + 730n * 86400n, true, ZERO_DIGEST,
    ]);
    await writeReg(0, 'configurePolicy', [cyrillicNs, 100n, 8]);
    const cyrScopeAuth: ScopeAuthorizationV5 = {
      namespaceId: cyrillicNs, communityId, installationId: keccak256(stringToHex('inst-cyr')),
      controller: communityOperator.address, namespaceAuthorizationHash: cyrillicAuthHash,
      namespaceAuthorizationRevision: 1n, evidenceHash: keccak256(stringToHex('cyr-scope-ev')),
    };
    await writeReg(0, 'authorizeScope', [cyrScopeAuth, submitter.address, grantSigner.address, 50n, 0n]);

    // Operator sets 8-tier length pricing (with per-length renewal prices), enables sales, closes auctioned name, holds for seller, allows seller.
    await writeReg(6, 'setLengthPrices', [waveNs, [
      { primaryPrice: 500_000_000n, annualRenewalPrice: 50_000_000n },
      { primaryPrice: 200_000_000n, annualRenewalPrice: 25_000_000n },
      { primaryPrice: 100_000_000n, annualRenewalPrice: 10_000_000n },
      { primaryPrice: 50_000_000n, annualRenewalPrice: 5_000_000n },
      { primaryPrice: 25_000_000n, annualRenewalPrice: 2_000_000n },
      { primaryPrice: 15_000_000n, annualRenewalPrice: 1_000_000n },
      { primaryPrice: 10_000_000n, annualRenewalPrice: 500_000n },
      { primaryPrice: NFS, annualRenewalPrice: renewalPrice },
    ]]);
    await writeReg(6, 'setPremiumPrices', [waveNs, [
      { label: 'club', primaryPrice: NFS, annualRenewalPrice: 75_000_000n },
    ]]);
    await writeReg(6, 'setReservations', [waveNs, ['club'], [seller.address]]);
    await writeReg(6, 'setSeller', [waveNs, seller.address, true]);
    await writeReg(6, 'setSalesEnabled', [waveNs, true]);
    await writeUsdc(0, 'mint', [buyer.address, 2_000_000_000n]);
    await writeUsdc(0, 'mint', [seller.address, 2_000_000_000n]);
    await writeUsdc(8, 'approve', [registry, 2_000_000_000n]);
    await writeUsdc(9, 'approve', [registry, 2_000_000_000n]);
    await settle();

    const makeProofs = (authHash: Hex, extUntil: bigint, scopeEv: Hex): V5ScopeProofPort => ({
      async verifyNamespace() { return { namespaceAuthorizationHash: authHash, validUntil: extUntil, finish: async () => {} }; },
      async verifyScope() { return { evidenceHash: scopeEv, validUntil: extUntil, finish: async () => {} }; },
    });

    // Claim 8-emoji name + 63-byte longest emoji name on emoji TLD, and plain name on Cyrillic TLD.
    const claimAndVerify = async (tld: string, scopeAuth: ScopeAuthorizationV5, authHash: Hex, label: string, tag: string) => {
      const opts = await sourceOptions();
      const quoted = await quoteScopeClaim(opts, { tld, label, authorization: scopeAuth },
        makeProofs(authHash, opts.now() + 3600n, scopeAuth.evidenceHash));
      const prepared = prepareSharedClaimV5(v5Artifact.abi, quoted.preparationSource, quoted.snapshot, quoted.authorization,
        { requestId: keccak256(stringToHex(tag)), label, recipient: memberA.address }, quoted.observedAt,
        { signingMarginSeconds: 30, inclusionMarginSeconds: 30 });
      const grantSig = await grantSigner.signTypedData(claimTypedDataV5(v5Artifact.abi, quoted.preparationSource, prepared.claim));
      const data = encodeFunctionData({ abi: v5Artifact.abi, functionName: 'claimFreeName', args: [prepared.claim, grantSig] });
      const nonce = await publicClient.getTransactionCount({ address: submitter.address });
      const raw = await submitter.signTransaction({
        chainId: 31337, nonce,
        to: registry, data, value: 0n, gas: 1_000_000n, maxFeePerGas: 2_000_000_000n, maxPriorityFeePerGas: 1_000_000n,
      });
      assertEip1559(raw);
      const txHash = await publicClient.sendRawTransaction({ serializedTransaction: raw });
      const receipt = await publicClient.waitForTransactionReceipt({ hash: txHash });
      assert.equal(receipt.status, 'success');
      await settle();
      const rec = await reconcileSharedClaimV5(await sourceOptions(), {
        selectionSha256: quoted.selectionSha256, prepared,
        signed: { raw, hash: txHash, sender: submitter.address, nonce, route: 'direct' },
      }, async () => {});
      assert.equal(rec.state, 'consumed');
      return rec.original.tokenId;
    };

    const eightEmojiToken = await claimAndVerify(waveTld, waveScopeAuth, waveAuthHash, 'xn--1-2sn360a5p05cja68nfd94cbwhy35e', 'req-8emoji');
    const longestEmojiToken = await claimAndVerify(waveTld, waveScopeAuth, waveAuthHash, 'xn--1-2sn79w2xa4388nla07qpdx1dncvem88f85a00gzshxprzhai6gta8d13c', 'req-longest');
    const cyrillicToken = await claimAndVerify(cyrillicTld, cyrScopeAuth, cyrillicAuthHash, 'nightowl', 'req-cyr');

    // Public register() buys 1-emoji name (xn--qg8h) at 1-letter tier (500e6 primary, 50e6 renewal);
    // seller sells auctioned closed name (club -> 75e6 renewal) and coin-store name (abc -> 10e6 renewal, price=0).
    await writeReg(8, 'register', [waveNs, 'xn--qg8h', 1, buyer.address, 500_000_000n, 50_000_000n, now0 + 3600n]);
    await writeReg(9, 'sell', [waveNs, 'club', 2, buyer.address, 1_000_000_000n]);
    await writeReg(9, 'sell', [waveNs, 'abc', 1, buyer.address, 0n]);
    const [clubTokenId] = await publicClient.readContract({
      address: registry, abi: v5Artifact.abi, functionName: 'currentToken', args: [waveNs, 'club'],
    }) as [bigint, bigint, number];
    const [abcTokenId] = await publicClient.readContract({
      address: registry, abi: v5Artifact.abi, functionName: 'currentToken', args: [waveNs, 'abc'],
    }) as [bigint, bigint, number];
    assert.equal(
      await publicClient.readContract({ address: registry, abi: v5Artifact.abi, functionName: 'lockedRenewalPrice', args: [clubTokenId] }),
      75_000_000n,
    );
    assert.equal(
      await publicClient.readContract({ address: registry, abi: v5Artifact.abi, functionName: 'lockedRenewalPrice', args: [abcTokenId] }),
      10_000_000n,
    );

    // Set DNS A record on emoji name and resolve through resolveSharedNameV5!
    await writeReg(5, 'setRecord', [eightEmojiToken, dnsKey('', RRTYPE.A), encodeRRset({ ttl: 300, rdatas: [encodeA('203.0.113.42')] })]);
    await settle();

    const resolved = await resolveSharedNameV5(await sourceOptions(), {
      name: `xn--1-2sn360a5p05cja68nfd94cbwhy35e.${waveTld}`, dnsTypes: ['A'],
    }, makeProofs(waveAuthHash, (await currentNow()) + 3600n, waveScopeAuth.evidenceHash));
    assert.deepEqual(resolved.records.dns.A?.values, ['203.0.113.42']);

    // Validate JSON + strict SVG XML on every minted tokenURI!
    for (const tokenId of [eightEmojiToken, longestEmojiToken, cyrillicToken]) {
      const uri = await publicClient.readContract({
        address: registry, abi: v5Artifact.abi, functionName: 'tokenURI', args: [tokenId],
      }) as string;
      const { meta } = decodeAndValidateTokenUri(uri);
      assert.equal(meta.attributes.length, 4);
    }
    const cyrUri = await publicClient.readContract({
      address: registry, abi: v5Artifact.abi, functionName: 'tokenURI', args: [cyrillicToken],
    }) as string;
    assert.equal(decodeAndValidateTokenUri(cyrUri).meta.name, 'nightowl.xn--80ak6aa92e');

    console.log(JSON.stringify({
      ok: true,
      protocolVersion: 5,
      runtimeBytes: liveRuntimeBytes,
      completeInitCodeBytes: sharedRegistryV5Sizes.completeInitCodeBytes,
      checks: [
        'verifySharedSourceV5', 'emoji_tld_730d_authority', 'cyrillic_tld_display_fallback',
        'emoji_free_claim_and_reconcile', 'longest_63b_emoji_claim', 'public_register_1_emoji',
        'seller_door_auction_and_zero_price', 'resolveSharedNameV5_emoji', 'tokenURI_json_and_strict_xml',
      ],
    }, null, 2));
  } finally {
    anvil.kill('SIGTERM');
  }
}

main().catch((error) => {
  console.error(error);
  process.exit(1);
});
