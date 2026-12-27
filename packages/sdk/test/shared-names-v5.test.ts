import assert from 'node:assert/strict';
import { test } from 'node:test';
import { hashTypedData, keccak256, stringToHex, type Hex } from 'viem';
import { sharedNamespaceIdForV5 } from '../../resolver/src/shared-keys-v5.ts';
import { sharedRegistryV5Abi, sharedRegistryV5Build } from '../../resolver/src/shared-v5-build.ts';
import {
  claimTypedDataV5, launchDefaultAnnualRenewalPriceV5, prepareSharedClaimV5, scopeAuthorizationTypedDataV5,
  type ScopeAuthorizationV5, type SharedV5QuoteSnapshot, type SharedV5SourceSelection,
} from '../src/shared-names-v5.ts';

const ZERO = '0x0000000000000000000000000000000000000000' as const;
const SOURCE: SharedV5SourceSelection = {
  schema: 'pirate.shared-registry-v5-preparation/1',
  protocolVersion: 5,
  chainId: 31337,
  registry: '0x1111111111111111111111111111111111111111',
  sourceCommit: '491fc951020cfc4d83d860e982bf73c50f9e0112',
  sourceSha256: sharedRegistryV5Build.sourceSha256,
  abiSha256: sharedRegistryV5Build.abiSha256,
  runtimeCodeHash: ('0x' + 'ab'.repeat(32)) as Hex,
};

function makeFixture(label: string, tld = 'harbor', maxAuthorityLifetime = 730n * 86400n) {
  const namespaceId = sharedNamespaceIdForV5(tld);
  const communityId = keccak256(stringToHex('comm-v5'));
  const authHash = keccak256(stringToHex('hns-auth-v5'));
  const now = 1_800_000_000n;
  const observedAt = now - 100n;
  const validUntil = observedAt + maxAuthorityLifetime;
  const authorization: ScopeAuthorizationV5 = {
    namespaceId,
    communityId,
    installationId: keccak256(stringToHex('inst-v5')),
    controller: '0x2222222222222222222222222222222222222222',
    namespaceAuthorizationHash: authHash,
    namespaceAuthorizationRevision: 1n,
    evidenceHash: keccak256(stringToHex('ev-v5')),
  };
  const scopeAuthHash = hashTypedData(scopeAuthorizationTypedDataV5(sharedRegistryV5Abi, SOURCE, authorization));
  const snapshot: SharedV5QuoteSnapshot = {
    chainId: 31337,
    registry: SOURCE.registry,
    label,
    block: { tag: 'safe', number: 100n, hash: ('0x' + 'cd'.repeat(32)) as Hex, timestamp: now - 10n },
    authority: {
      authorizationHash: authHash,
      evidenceHash: keccak256(stringToHex('ns-ev-v5')),
      observedAt: now - 100n,
      validUntil,
      maxAuthorityLifetime,
      revision: 1n,
      freshnessVersion: 1n,
      migrationRequired: false,
      issuanceEnabled: true,
      opened: true,
      migrationManifestHash: ('0x' + '00'.repeat(32)) as Hex,
    },
    externalValidUntil: { namespace: now + 3600n, scope: now + 3600n },
    scope: {
      submitter: '0x3333333333333333333333333333333333333333',
      grantSigner: '0x4444444444444444444444444444444444444444',
      totalClaimLimit: 100n,
      totalClaims: 0n,
      revision: 1n,
      enabled: true,
      authorizationHash: scopeAuthHash,
      namespaceAuthorizationHash: authHash,
      namespaceAuthorizationRevision: 1n,
    },
    quote: {
      authorityRevision: 1n,
      policyRevision: 1n,
      scopeRevision: 1n,
      generation: 1n,
      status: 0,
      reservedFor: ZERO,
      initialPrice: 0n,
      paidPrice: (1n << 256n) - 1n,
      renewalToken: '0x5555555555555555555555555555555555555555',
      annualRenewalPrice: launchDefaultAnnualRenewalPriceV5(6),
      namespaceClaimsRemaining: 100n,
      scopeClaimsRemaining: 100n,
      minFreeLabelLength: 8,
      issuanceEnabled: true,
      salesEnabled: false,
      scopeAuthorizationHash: scopeAuthHash,
      authorityValidUntil: validUntil,
    },
  };
  return { now, authorization, snapshot };
}

test('V5 SDK uses Community Names v5 EIP-712 domain, enforces emoji visible length, and accepts 730-day authority', () => {
  // 1 emoji (xn--qg8h, 8 ASCII bytes, 1 visible char) MUST be rejected by visible length check!
  const oneEmoji = makeFixture('xn--qg8h');
  assert.throws(
    () => prepareSharedClaimV5(sharedRegistryV5Abi, SOURCE, oneEmoji.snapshot, oneEmoji.authorization,
      { requestId: keccak256(stringToHex('r1')), label: 'xn--qg8h', recipient: '0x6666666666666666666666666666666666666666' },
      oneEmoji.now, { signingMarginSeconds: 30, inclusionMarginSeconds: 30 }),
    /v5_not_free/,
  );

  // 8 emoji on an emoji TLD with 730-day authority prepares cleanly with domain Community Names / 5!
  const eightEmojiLabel = 'xn--r7hz259nkba10bxcg75wozd';
  const eightEmoji = makeFixture(eightEmojiLabel, 'xn--qg8h', 730n * 86400n);
  const prepared = prepareSharedClaimV5(sharedRegistryV5Abi, SOURCE, eightEmoji.snapshot, eightEmoji.authorization,
    { requestId: keccak256(stringToHex('r2')), label: eightEmojiLabel, recipient: '0x6666666666666666666666666666666666666666' },
    eightEmoji.now, { signingMarginSeconds: 30, inclusionMarginSeconds: 30 });
  assert.equal(prepared.schema, 'pirate.member-name-claim/5');
  const typed = claimTypedDataV5(sharedRegistryV5Abi, SOURCE, prepared.claim);
  assert.equal(typed.domain.name, 'Community Names');
  assert.equal(typed.domain.version, '5');
});
