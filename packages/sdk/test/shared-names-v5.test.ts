// Uses the actual compiled V5 solc artifact. No fabricated ABI fixture.
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { hashTypedData, isHex, keccak256, type Abi, type Hex } from 'viem';
import {
  attestationTypedDataV5,
  launchDefaultAnnualRenewalPrice,
  prepareSharedClaimV5, scopeAuthorizationTypedDataV5, claimTypedDataV5,
  type ScopeAuthorizationV5, type SharedV5SourceSelection, type SharedV5QuoteSnapshot,
} from '../src/shared-names-v5.ts';

const artifact: { abi: Abi; deployedBytecode: { object: unknown } } = JSON.parse(readFileSync(
  new URL('../../../out/SharedNameRegistryV5.sol/SharedNameRegistryV5.json', import.meta.url), 'utf8'));
assert.ok(Array.isArray(artifact.abi), 'actual compiled V5 ABI required');
function requireCompiledRuntime(value: unknown): Hex {
  assert.ok(typeof value === 'string' && isHex(value) && value.length > 2, 'actual compiled runtime required');
  return value;
}
const code = requireCompiledRuntime(artifact.deployedBytecode.object);
const abi = artifact.abi;
const h = (byte: string): Hex => {
  const value = `0x${byte.repeat(64)}`;
  assert.ok(isHex(value) && value.length === 66);
  return value;
};

function fixture() {
  const source: SharedV5SourceSelection = {
    schema: 'pirate.shared-registry-v5-preparation/1', protocolVersion: 5, chainId: 31337,
    registry: '0x1111111111111111111111111111111111111111',
    sourceCommit: '1'.repeat(40), sourceSha256: '2'.repeat(64),
    abiSha256: createHash('sha256').update(JSON.stringify(abi)).digest('hex'), runtimeCodeHash: keccak256(code),
  };
  const authorization: ScopeAuthorizationV5 = {
    namespaceId: h('3'), communityId: h('4'),
    installationId: h('5'), controller: '0x2222222222222222222222222222222222222222',
    namespaceAuthorizationHash: h('6'), namespaceAuthorizationRevision: 1n, evidenceHash: h('7'),
  };
  const authorizationHash = hashTypedData(scopeAuthorizationTypedDataV5(abi, source, authorization));
  const snapshot: SharedV5QuoteSnapshot = {
    chainId: 31337, registry: source.registry, label: 'member001',
    block: { tag: 'safe', number: 10n, hash: h('8'), timestamp: 1000n },
    authority: {
      controller: '0x6666666666666666666666666666666666666666',
      authorizationHash: authorization.namespaceAuthorizationHash, evidenceHash: h('b'),
      observedAt: 900n, validUntil: 4000n,
      revision: 1n, bindingRevision: 1n, freshnessVersion: 1n, issuanceEnabled: true, paused: false, opened: true,
    },
    externalValidUntil: { namespace: 3500n, scope: 3600n },
    scope: {
      submitter: '0x4444444444444444444444444444444444444444',
      grantSigner: '0x3333333333333333333333333333333333333333',
      totalClaimLimit: 10n, totalClaims: 1n, revision: 1n, enabled: true, authorizationHash,
      namespaceAuthorizationHash: authorization.namespaceAuthorizationHash, namespaceAuthorizationRevision: 1n,
    },
    quote: {
      authorityRevision: 1n, policyRevision: 1n, scopeRevision: 1n, generation: 1n, status: 0,
      reservedFor: '0x0000000000000000000000000000000000000000', initialPrice: 0n, paidPrice: (1n << 256n) - 1n,
      renewalToken: '0x5555555555555555555555555555555555555555', annualRenewalPrice: 5n, royaltyBps: 250,
      namespaceClaimsRemaining: 99n, scopeClaimsRemaining: 9n, minFreeLabelLength: 8,
      issuanceEnabled: true, salesEnabled: false,
      scopeAuthorizationHash: authorizationHash, authorityValidUntil: 4000n,
    },
  };
  const input = { requestId: h('9'), label: 'member001', recipient: authorization.controller };
  const timing = { signingMarginSeconds: 60, inclusionMarginSeconds: 60 };
  const prepare = (now = 1000n) =>
    prepareSharedClaimV5(abi, source, snapshot, authorization, input, now, timing);
  return { source, authorization, snapshot, input, timing, prepare };
}

test('launchDefaultAnnualRenewalPrice computes ~$0.10/year in explicit token decimals without an oracle', () => {
  assert.equal(launchDefaultAnnualRenewalPrice(6), 100_000n);
  assert.equal(launchDefaultAnnualRenewalPrice(18), 100_000_000_000_000_000n);
  assert.equal(launchDefaultAnnualRenewalPrice(2), 10n);
  for (const bad of [0, -1, 19, 1.5, NaN]) {
    assert.throws(() => launchDefaultAnnualRenewalPrice(bad), /v5_token_decimals/);
  }
});

test('V5 uses compiled fields, Community Names v5 domain, exact authorization and namespace/grant deadlines without recipient consent', () => {
  const f = fixture(), op = f.prepare();
  assert.equal(op.schema, 'pirate.member-name-claim/5');
  assert.equal(op.transactionReady, false);
  assert.equal(op.claim.issuedAt, 1000n);
  assert.equal(op.claim.deadline, 1900n);
  assert.equal(op.submitBy, 1840n);
  assert.equal(op.grantSigner, f.snapshot.scope.grantSigner);
  assert.equal(op.claim.scopeAuthorizationHash, f.snapshot.scope.authorizationHash);
  assert.equal(op.claim.communityId, f.authorization.communityId);
  assert.equal(op.claim.namespaceId, f.authorization.namespaceId);
  assert.equal(op.claim.requestId, f.input.requestId);
  const typed = claimTypedDataV5(abi, f.source, op.claim);
  assert.equal(typed.domain.name, 'Community Names');
  assert.equal(typed.domain.version, '5');
  assert.equal(op.requestHash, hashTypedData(typed));
});

test('V5 sets issuedAt from quote block timestamp even when server clock runs ahead', () => {
  const f = fixture();
  const op = f.prepare(1050n);
  assert.equal(op.claim.issuedAt, f.snapshot.block.timestamp);
  assert.equal(op.claim.issuedAt, 1000n);
  assert.equal(op.claim.deadline, 1900n);
});

test('unverified B cannot borrow A scope even in the same namespace', () => {
  const f = fixture();
  f.authorization.communityId = h('a');
  assert.throws(() => f.prepare(), /v5_scope_binding/);
});

test('swapping label against verified snapshot is refused', () => {
  const f = fixture();
  f.input.label = 'member002';
  assert.throws(() => f.prepare(), /v5_label_mismatch/);
});

test('verified external namespace and scope proof bounds cap deadlines and refuse expired evidence', () => {
  const f = fixture();
  f.snapshot.externalValidUntil.scope = 1500n;
  assert.equal(f.prepare(1000n).claim.deadline, 1499n);
  assert.throws(() => f.prepare(1500n), /v5_scope_unavailable/);
  assert.throws(() => f.prepare(1380n), /v5_claim_window_insufficient/);

  f.snapshot.externalValidUntil.scope = 3600n;
  f.snapshot.externalValidUntil.namespace = 1400n;
  assert.equal(f.prepare(1000n).claim.deadline, 1399n);
  assert.throws(() => f.prepare(1400n), /v5_authority_unavailable/);
  assert.throws(() => f.prepare(1280n), /v5_claim_window_insufficient/);
});

test('attestationTypedDataV5 builds compiled EIP-712 typed data for checker statements', () => {
  const f = fixture();
  const typed = attestationTypedDataV5(abi, f.source, {
    action: 1,
    namespaceId: f.authorization.namespaceId,
    controller: f.snapshot.authority.controller,
    authorizationHash: f.snapshot.authority.authorizationHash,
    evidenceHash: f.snapshot.authority.evidenceHash,
    observedAt: 900n,
    validUntil: 900n + 30n * 86400n,
    submitBy: 1800n,
    checkerEpoch: 1n,
    expectedRevision: 0n,
  });
  assert.equal(typed.primaryType, 'NamespaceAttestation');
  assert.equal(typed.domain.name, 'Community Names');
  assert.equal(typed.domain.version, '5');
  assert.match(hashTypedData(typed), /^0x[0-9a-f]{64}$/);
});

test('revoked and unconfigured scopes refuse independently of quote flags', () => {
  const f = fixture();
  f.snapshot.scope.enabled = false;
  assert.throws(() => f.prepare(), /v5_scope_unavailable/);
  f.snapshot.scope.enabled = true;
  f.snapshot.scope.authorizationHash = h('0');
  assert.throws(() => f.prepare(), /v5_scope_binding/);
});

test('installation, controller and evidence changes cannot use the saved commitment', () => {
  for (const field of ['installationId', 'controller', 'evidenceHash'] as const) {
    const f = fixture();
    if (field === 'controller') f.authorization.controller = '0x6666666666666666666666666666666666666666';
    else f.authorization[field] = h('a');
    assert.throws(() => f.prepare(), /v5_scope_binding/);
  }
});

test('changed namespace authorization and inconsistent quote revisions refuse', () => {
  const f = fixture();
  f.snapshot.authority.authorizationHash = h('a');
  assert.throws(() => f.prepare(), /v5_scope_binding/);
  f.snapshot.authority.authorizationHash = f.authorization.namespaceAuthorizationHash;
  f.snapshot.quote.scopeRevision++;
  assert.throws(() => f.prepare(), /v5_scope_binding/);
});

test('namespace validity and the 900-second limit independently bound deadlines', () => {
  const f = fixture();
  assert.equal(f.prepare().claim.deadline, 1900n);
  f.snapshot.authority.validUntil = 1300n;
  f.snapshot.quote.authorityValidUntil = 1300n;
  assert.equal(f.prepare().claim.deadline, 1299n);
  assert.equal(f.prepare(1179n).claim.deadline, 1299n);
  assert.throws(() => f.prepare(1180n), /v5_claim_window_insufficient/);
});

test('no zero, negative, noninteger or excessive timing policy is accepted', () => {
  for (const value of [0, -1, 1.5, NaN, Infinity, 901]) {
    const f = fixture();
    f.timing.signingMarginSeconds = value;
    assert.throws(() => f.prepare(), /v5_timing/);
  }
});

test('caps and per-scope grant-signer submitter separation remain enforced', () => {
  const f = fixture();
  f.snapshot.scope.totalClaims = 10n;
  f.snapshot.quote.scopeClaimsRemaining = 0n;
  assert.throws(() => f.prepare(), /v5_issuance_limit/);
  f.snapshot.scope.totalClaims = 1n;
  f.snapshot.quote.scopeClaimsRemaining = 9n;
  f.snapshot.scope.submitter = f.snapshot.scope.grantSigner;
  assert.throws(() => f.prepare(), /v5_roles/);
});

test('configurable minFreeLabelLength enforces plain and emoji visible-length boundaries and premiums/reservations refuse free flow', () => {
  const f = fixture();
  f.snapshot.quote.minFreeLabelLength = 9;
  f.snapshot.label = 'seven77';
  f.input.label = 'seven77';
  assert.throws(() => f.prepare(), /v5_not_free/);
  f.snapshot.label = 'eight888';
  f.input.label = 'eight888';
  assert.throws(() => f.prepare(), /v5_not_free/);
  f.snapshot.label = 'nine99999';
  f.input.label = 'nine99999';
  assert.equal(f.prepare().claim.label, 'nine99999');

  // Emoji visible-length boundaries (1 emoji is 8 ASCII bytes but 1 visible char!).
  f.snapshot.quote.minFreeLabelLength = 8;
  f.snapshot.label = 'xn--qg8h';
  f.input.label = 'xn--qg8h';
  assert.throws(() => f.prepare(), /v5_not_free/);
  f.snapshot.label = 'xn--r7hz259nkba10bxc02ir9c'; // 7 emoji
  f.input.label = 'xn--r7hz259nkba10bxc02ir9c';
  assert.throws(() => f.prepare(), /v5_not_free/);
  f.snapshot.label = 'xn--r7hz259nkba10bxcg75wozd'; // 8 emoji
  f.input.label = 'xn--r7hz259nkba10bxcg75wozd';
  assert.equal(f.prepare().claim.label, 'xn--r7hz259nkba10bxcg75wozd');

  f.snapshot.quote.minFreeLabelLength = 7;
  f.snapshot.label = 'xn--r7hz259nkba10bxc02ir9c';
  f.input.label = 'xn--r7hz259nkba10bxc02ir9c';
  assert.equal(f.prepare().claim.label, 'xn--r7hz259nkba10bxc02ir9c');

  f.snapshot.label = 'seven77';
  f.input.label = 'seven77';
  assert.equal(f.prepare().claim.label, 'seven77');

  f.snapshot.quote.initialPrice = 1n;
  assert.throws(() => f.prepare(), /v5_not_free/);
  f.snapshot.quote.initialPrice = 0n;
  f.snapshot.quote.reservedFor = f.snapshot.scope.grantSigner;
  assert.throws(() => f.prepare(), /v5_reserved/);
  f.snapshot.quote.reservedFor = f.input.recipient;
  for (const label of ['short', 'Member001', 'ab--cdefg', 'xn--80ak6aa92e', 'member001\n']) {
    f.snapshot.label = label;
    f.input.label = label;
    assert.throws(() => f.prepare());
  }
});

test('safe snapshot chain and registry binding accept MegaETH mainnet 4326 and cannot be borrowed', () => {
  const f = fixture();
  f.snapshot.chainId = 6343;
  assert.throws(() => f.prepare(), /v5_snapshot_binding/);
  f.snapshot.chainId = 4326;
  f.source.chainId = 4326;
  const authHash4326 = hashTypedData(scopeAuthorizationTypedDataV5(abi, f.source, f.authorization));
  f.snapshot.scope.authorizationHash = authHash4326;
  f.snapshot.quote.scopeAuthorizationHash = authHash4326;
  assert.equal(f.prepare().source.chainId, 4326);
  f.snapshot.registry = '0x7777777777777777777777777777777777777777';
  assert.throws(() => f.prepare(), /v5_snapshot_binding/);
});

test('future clock cannot extend preparation lifetime', () => {
  const f = fixture();
  assert.throws(() => f.prepare(999n), /v5_clock/);
});

test('compiled ABI pin and exact canonical profile strings are mandatory', () => {
  const f = fixture();
  f.source.abiSha256 = 'a'.repeat(64);
  assert.throws(() => f.prepare(), /v5_abi_pin/);
  for (const suffix of ['\n', '\r\n', '\u2028', '\u2029']) {
    const g = fixture();
    g.source.sourceCommit += suffix;
    assert.throws(() => g.prepare(), /v5_profile_pin/);
  }
});

test('actual V3 artifact and V4 profile cannot silently enter the V5 preparation path', () => {
  const v3: { abi: Abi } = JSON.parse(readFileSync(
    new URL('../../../out/SharedNameRegistryV3.sol/SharedNameRegistryV3.json', import.meta.url), 'utf8'));
  const f = fixture();
  f.source.abiSha256 = createHash('sha256').update(JSON.stringify(v3.abi)).digest('hex');
  assert.throws(() => prepareSharedClaimV5(v3.abi, f.source, f.snapshot, f.authorization, f.input, 1000n, f.timing),
    /v5_compiled_interface_required/);
  const wrong = { ...f.source, protocolVersion: 4 };
  assert.throws(() => Reflect.apply(prepareSharedClaimV5, undefined,
    [abi, wrong, f.snapshot, f.authorization, f.input, 1000n, f.timing]), /v5_profile_required/);
});

test('issuer digest binds commitment, chain, contract, brand and version', () => {
  const f = fixture(), op = f.prepare();
  const issuer = claimTypedDataV5(abi, f.source, op.claim);
  const changed = { ...op.claim, scopeAuthorizationHash: h('a') };
  assert.notEqual(hashTypedData(claimTypedDataV5(abi, f.source, changed)), op.requestHash);
  assert.notEqual(hashTypedData({ ...issuer, domain: { ...issuer.domain, chainId: 6343 } }), op.requestHash);
  assert.notEqual(hashTypedData({ ...issuer, domain: { ...issuer.domain, chainId: 4326 } }), op.requestHash);
  assert.notEqual(hashTypedData({
    ...issuer, domain: {
      ...issuer.domain,
      verifyingContract: '0x7777777777777777777777777777777777777777',
    },
  }), op.requestHash);
  assert.notEqual(hashTypedData({ ...issuer, domain: { ...issuer.domain, version: '4' } }), op.requestHash);
  assert.notEqual(hashTypedData({ ...issuer, domain: { ...issuer.domain, name: 'PirateSharedNames' } }), op.requestHash);
});

test('fresh namespace observations up to 30 days preserve scope binding and original prepared operation', () => {
  const f = fixture(), original = f.prepare();
  f.snapshot.block.number++;
  f.snapshot.block.hash = h('a');
  f.snapshot.block.timestamp = 1010n;
  f.snapshot.authority.observedAt = 1010n;
  f.snapshot.authority.validUntil = 1010n + 30n * 86400n;
  f.snapshot.quote.authorityValidUntil = f.snapshot.authority.validUntil;
  f.snapshot.authority.evidenceHash = h('c');
  f.snapshot.authority.freshnessVersion++;
  const next = f.prepare(1010n);
  assert.equal(next.claim.authorityRevision, original.claim.authorityRevision);
  assert.equal(next.claim.scopeRevision, original.claim.scopeRevision);
  assert.equal(next.claim.scopeAuthorizationHash, original.claim.scopeAuthorizationHash);
  assert.equal(original.claim.issuedAt, 1000n);
  assert.equal(original.claim.deadline, 1900n);
  assert.equal(original.royaltyBps, 250);
  assert.equal(original.requestHash, hashTypedData(claimTypedDataV5(abi, f.source, original.claim)));
});

test('same namespace hash after a new epoch cannot reuse the previous scope', () => {
  const f = fixture();
  f.snapshot.authority.revision = 2n;
  f.snapshot.quote.authorityRevision = 2n;
  assert.throws(() => f.prepare(), /v5_scope_binding/);
  f.authorization.namespaceAuthorizationRevision = 2n;
  assert.throws(() => f.prepare(), /v5_scope_binding/);
  f.snapshot.scope.namespaceAuthorizationRevision = 2n;
  assert.throws(() => f.prepare(), /v5_scope_binding/);
});

test('namespace epoch is part of the compiled scope authorization digest', () => {
  const f = fixture();
  const original = hashTypedData(scopeAuthorizationTypedDataV5(abi, f.source, f.authorization));
  f.authorization.namespaceAuthorizationRevision = 2n;
  assert.notEqual(hashTypedData(scopeAuthorizationTypedDataV5(abi, f.source, f.authorization)), original);
  f.authorization.namespaceAuthorizationRevision = 0n;
  assert.throws(() => scopeAuthorizationTypedDataV5(abi, f.source, f.authorization), /v5_invalid_uint64/);
});

test('namespace observation requires nonzero proof, version and bounded nonfuture time up to 30 days', () => {
  const missing = fixture();
  missing.snapshot.authority.evidenceHash = h('0');
  assert.throws(() => missing.prepare(), /v5_invalid_digest/);
  const version = fixture();
  version.snapshot.authority.freshnessVersion = 0n;
  assert.throws(() => version.prepare(), /v5_invalid_uint64/);
  const future = fixture();
  future.snapshot.authority.observedAt = 1001n;
  assert.throws(() => future.prepare(), /v5_authority_unavailable/);
  const excessive = fixture();
  excessive.snapshot.authority.validUntil = excessive.snapshot.authority.observedAt + 30n * 86400n + 1n;
  excessive.snapshot.quote.authorityValidUntil = excessive.snapshot.authority.validUntil;
  assert.throws(() => excessive.prepare(), /v5_authority_unavailable/);
});

test('scope flags cannot authorize an expired or paused namespace, and out-of-range royalty refuses', () => {
  const expired = fixture();
  expired.snapshot.authority.validUntil = 1000n;
  expired.snapshot.quote.authorityValidUntil = 1000n;
  assert.throws(() => expired.prepare(), /v5_authority_unavailable/);
  const suspended = fixture();
  suspended.snapshot.authority.issuanceEnabled = false;
  assert.throws(() => suspended.prepare(), /v5_authority_unavailable/);
  const paused = fixture();
  paused.snapshot.authority.paused = true;
  assert.throws(() => paused.prepare(), /v5_authority_unavailable/);
  const badRoyalty = fixture();
  badRoyalty.snapshot.quote.royaltyBps = 10_001;
  assert.throws(() => badRoyalty.prepare(), /v5_royalty_terms/);
});

test('prepared request and its snapshot stay immutable when inputs are later changed', () => {
  const f = fixture(), op = f.prepare();
  f.input.requestId = h('a');
  f.authorization.communityId = h('b');
  f.snapshot.block.hash = h('c');
  f.source.registry = '0x7777777777777777777777777777777777777777';
  assert.equal(op.claim.requestId, h('9'));
  assert.equal(op.claim.communityId, h('4'));
  assert.equal(op.quoteBlock.hash, h('8'));
  assert.equal(op.source.registry, '0x1111111111111111111111111111111111111111');
  assert.ok(Object.isFrozen(op) && Object.isFrozen(op.claim) && Object.isFrozen(op.authorization)
    && Object.isFrozen(op.source) && Object.isFrozen(op.quoteBlock) && Object.isFrozen(op.timing));
});
