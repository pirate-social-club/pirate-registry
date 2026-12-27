import { getAddress, hashTypedData, hexToBytes, type Address, type Hex } from 'viem';
import {
  scopeAuthorizationTypedDataV5, type ScopeAuthorizationV5, type SharedV5QuoteSnapshot,
} from '../../sdk/src/shared-names-v5.ts';
import { addrKey, decodeRdata, decodeRRset, dnsKey, DNS_TYPES, RRTYPE, textKey, type DnsType } from './encoding.ts';
import type { PinnedBlock } from './evm.ts';
import { requireShared } from './shared-errors.ts';
import {
  requireCanonicalSharedLabelV5, requireCanonicalSharedTldV5, sharedNameKeyForV5, sharedNamespaceIdForV5,
  sharedTokenIdForV5,
} from './shared-keys-v5.ts';
import { verifySharedSourceV5, type SharedRegistrySourceV5, type SharedV5SourceOptions } from './shared-v5-source.ts';

type Verified = Awaited<ReturnType<typeof verifySharedSourceV5>>;
type AuthorityV5 = SharedV5QuoteSnapshot['authority'] & { tld: string };
const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000';
const ZERO_DIGEST = '0x' + '0'.repeat(64);
const MAX_AUTHORITY_LIFETIME = 730n * 86400n;

export interface V5NamespaceContext {
  tld: string;
  namespaceId: Hex;
  source: SharedRegistrySourceV5;
  block: PinnedBlock;
  authority: AuthorityV5;
}

/** The owner checks live external HNS delegation and registry identity proof
 * against the exact source target. finish rechecks that external anchor. */
export interface V5NamespaceProofPort {
  verifyNamespace(context: V5NamespaceContext): Promise<{
    namespaceAuthorizationHash: Hex;
    validUntil: bigint;
    finish(): Promise<void>;
  }>;
}

/** The owner authenticates canonical Directory, installation, controller
 * consent and configuration against the same namespace authorization. */
export interface V5ScopeProofPort extends V5NamespaceProofPort {
  verifyScope(context: V5NamespaceContext & { authorization: ScopeAuthorizationV5 }): Promise<{
    evidenceHash: Hex;
    validUntil: bigint;
    finish(): Promise<void>;
  }>;
}

function read<T>(v: Verified, method: string, args: readonly unknown[]): Promise<T> {
  // The decoder uses the exact full ABI authenticated by verifySharedSourceV5.
  return v.reader.read(v.source.registry, v.abi, method, args) as Promise<T>;
}

function beforeExpiry(current: bigint, expiry: bigint) {
  requireShared(typeof expiry === 'bigint' && current < expiry, 'authority_stale', 'V5 proof expired');
}

/** Resolution checks live external HNS delegation and registry identity,
 * never gating active-name resolution on on-chain issuance attestation expiry. */
async function resolutionNamespaceContext(v: Verified, tld: string, proofs: V5NamespaceProofPort) {
  const namespaceId = sharedNamespaceIdForV5(tld);
  const authority = await read<AuthorityV5>(v, 'authority', [namespaceId]);
  requireShared(authority.tld === tld, 'namespace_mismatch', 'registry namespace differs');
  requireShared(!authority.migrationRequired, 'migration_required', 'namespace requires explicit migration');
  requireShared(authority.revision > 0n && authority.authorizationHash !== ZERO_DIGEST,
    'authority_stale', 'V5 namespace has never been attested');
  const block = v.reader.block;
  const context = { tld, namespaceId, source: v.source, block, authority };
  const proof = await proofs.verifyNamespace(structuredClone(context));
  requireShared(proof.namespaceAuthorizationHash === authority.authorizationHash && typeof proof.finish === 'function',
    'namespace_mismatch', 'external namespace delegation differs');
  beforeExpiry(v.checkTime(), proof.validUntil);
  return {
    context,
    proofValidUntil: proof.validUntil,
    async finish() {
      await proof.finish();
      beforeExpiry(v.checkTime(), proof.validUntil);
    },
  };
}

/** Issuance preflight requires both fresh on-chain authority attestation and
 * fresh external namespace proof. Lowering `maxAuthorityLifetime` governs
 * future observations only, so an already-attested window is bounded by the
 * contract's 730-day `MAX_AUTHORITY_LIFETIME` ceiling to match on-chain rules. */
async function issuanceNamespaceContext(v: Verified, tld: string, proofs: V5NamespaceProofPort) {
  const ns = await resolutionNamespaceContext(v, tld, proofs);
  const { authority } = ns.context;
  requireShared(authority.issuanceEnabled && authority.freshnessVersion > 0n
    && authority.evidenceHash !== ZERO_DIGEST && authority.observedAt <= v.reader.block.timestamp
    && authority.maxAuthorityLifetime > 0n && authority.maxAuthorityLifetime <= MAX_AUTHORITY_LIFETIME
    && authority.validUntil > authority.observedAt
    && authority.validUntil - authority.observedAt <= MAX_AUTHORITY_LIFETIME,
    'authority_stale', 'V5 namespace issuance authority is unavailable');
  beforeExpiry(v.checkTime(), authority.validUntil);
  const validUntil = ns.proofValidUntil < authority.validUntil ? ns.proofValidUntil : authority.validUntil;
  beforeExpiry(v.checkTime(), validUntil);
  return {
    context: ns.context,
    proofValidUntil: ns.proofValidUntil,
    validUntil,
    async finish() {
      await ns.finish();
      beforeExpiry(v.checkTime(), validUntil);
    },
  };
}

/** Contract quote and authorization from one safe block. It conveys no
 * authority to allocate a nonce, sign, submit or replace a claim. */
export async function quoteScopeClaim(options: SharedV5SourceOptions, input: {
  tld: string;
  label: string;
  authorization: ScopeAuthorizationV5;
}, proofs: V5ScopeProofPort) {
  const { tld, label, authorization } = structuredClone(input);
  requireCanonicalSharedLabelV5(label);
  const namespaceId = sharedNamespaceIdForV5(tld);
  requireShared(authorization.namespaceId === namespaceId, 'namespace_mismatch', 'scope names another namespace');
  const v = await verifySharedSourceV5(options);
  const ns = await issuanceNamespaceContext(v, tld, proofs);
  const { authority } = ns.context;
  const [scope, quote, policy, authorizationHash] = await Promise.all([
    read<SharedV5QuoteSnapshot['scope']>(v, 'scope', [namespaceId, authorization.communityId]),
    read<SharedV5QuoteSnapshot['quote']>(v, 'quote', [namespaceId, authorization.communityId, label]),
    read<{ totalClaimLimit: bigint; totalClaims: bigint; revision: bigint;
      minFreeLabelLength: number; configured: boolean }>(v, 'policy', [namespaceId]),
    read<Hex>(v, 'scopeAuthorizationHash', [authorization]),
  ]);
  requireShared(authorizationHash !== ZERO_DIGEST
    && authorizationHash === hashTypedData(scopeAuthorizationTypedDataV5(v.abi, v.preparationSource, authorization))
    && scope.authorizationHash === authorizationHash
    && quote.scopeAuthorizationHash === authorizationHash
    && authorization.namespaceAuthorizationHash === authority.authorizationHash
    && scope.namespaceAuthorizationHash === authority.authorizationHash
    && authorization.namespaceAuthorizationRevision === authority.revision
    && scope.namespaceAuthorizationRevision === authority.revision
    && quote.authorityRevision === authority.revision
    && quote.scopeRevision === scope.revision
    && quote.authorityValidUntil === authority.validUntil
    && quote.policyRevision === policy.revision
    && Number(quote.minFreeLabelLength) === Number(policy.minFreeLabelLength)
    && quote.namespaceClaimsRemaining === policy.totalClaimLimit - policy.totalClaims
    && quote.scopeClaimsRemaining === scope.totalClaimLimit - scope.totalClaims
    && getAddress(quote.renewalToken) === v.source.constructor.paymentToken,
    'source_mismatch', 'inconsistent V5 scope, policy or quote');
  requireShared(policy.configured && scope.enabled && scope.revision > 0n,
    'authority_stale', 'V5 scope is unavailable');
  const proof = await proofs.verifyScope(structuredClone({ ...ns.context, authorization }));
  requireShared(proof.evidenceHash === authorization.evidenceHash && typeof proof.finish === 'function'
    && typeof proof.validUntil === 'bigint',
    'source_mismatch', 'external scope proof does not cover the selected scope');
  beforeExpiry(v.checkTime(), proof.validUntil);
  await proof.finish();
  await ns.finish();
  await v.finish();
  const observedAt = v.checkTime();
  beforeExpiry(observedAt, authority.validUntil);
  beforeExpiry(observedAt, ns.proofValidUntil);
  beforeExpiry(observedAt, proof.validUntil);
  const verifiedValidUntil = [authority.validUntil, ns.proofValidUntil, proof.validUntil]
    .reduce((minimum, value) => value < minimum ? value : minimum);
  beforeExpiry(observedAt, verifiedValidUntil);
  const snapshot: SharedV5QuoteSnapshot = {
    chainId: v.source.chainId, registry: v.source.registry, label,
    block: { ...v.reader.block, tag: 'safe' }, authority,
    externalValidUntil: { namespace: ns.proofValidUntil, scope: proof.validUntil },
    scope: { ...scope, submitter: getAddress(scope.submitter), grantSigner: getAddress(scope.grantSigner) },
    quote,
  };
  return {
    preparationSource: v.preparationSource, selectionSha256: v.selectionSha256,
    authorization, snapshot, observedAt, verifiedValidUntil,
  };
}

/** Resolve an active V5 name independently of on-chain issuance attestation
 * expiry. Live external HNS delegation proof and token expiry bound DNS TTL. */
export async function resolveSharedNameV5(options: SharedV5SourceOptions, input: {
  name: string;
  dnsTypes?: DnsType[];
  textKeys?: string[];
  coinTypes?: bigint[];
}, proofs: V5NamespaceProofPort) {
  const { name, dnsTypes, textKeys, coinTypes } = structuredClone(input);
  requireShared(/^[a-zA-Z0-9.-]+(?![\s\S])/.test(name), 'label_invalid', 'expected an ASCII DNS name');
  const labels = (name.endsWith('.') ? name.slice(0, -1) : name).toLowerCase().split('.');
  requireShared(labels.length >= 2, 'label_invalid', 'name requires label and TLD');
  const tld = labels.at(-1)!;
  const label = labels.at(-2)!;
  requireCanonicalSharedTldV5(tld);
  requireCanonicalSharedLabelV5(label);
  for (const sub of labels.slice(0, -2)) requireCanonicalSharedTldV5(sub);
  const relative = labels.slice(0, -2).join('.');
  const v = await verifySharedSourceV5(options);
  const ns = await resolutionNamespaceContext(v, tld, proofs);
  const { namespaceId } = ns.context;
  const [tokenId, generation, status] = await read<readonly [bigint, bigint, number]>(
    v, 'currentToken', [namespaceId, label]);
  requireShared(status === 1 && generation > 0n, 'not_active', 'V5 name is inactive');
  requireShared(tokenId === sharedTokenIdForV5(sharedNameKeyForV5(namespaceId, label), generation),
    'identity_mismatch', 'V5 token identity differs');
  const [holder, expiry, tokenNamespace, recordVersion] = await Promise.all([
    read<Address>(v, 'effectiveOwner', [tokenId]),
    read<bigint>(v, 'expiresAt', [tokenId]),
    read<Hex>(v, 'namespaceOf', [tokenId]),
    read<bigint>(v, 'recordVersion', [tokenId]),
  ]);
  requireShared(tokenNamespace === namespaceId && getAddress(holder) !== ZERO_ADDRESS,
    'identity_mismatch', 'V5 token namespace or holder differs');
  const readRecord = (key: Hex) => read<Hex>(v, 'record', [tokenId, key]);
  const dns: Partial<Record<DnsType, { ttl: number; values: (string | string[])[] }>> = {};
  for (const type of dnsTypes ?? DNS_TYPES) {
    const raw = await readRecord(dnsKey(relative, RRTYPE[type]));
    if (raw === '0x') continue;
    const set = decodeRRset(raw);
    dns[type] = { ttl: set.ttl, values: set.rdatas.map(value => decodeRdata(type, value)) };
  }
  requireShared(!dns.CNAME || Object.keys(dns).length === 1, 'record_malformed', 'CNAME coexists with other records');
  const text: Record<string, string> = Object.create(null);
  for (const key of textKeys ?? []) {
    const raw = await readRecord(textKey(key));
    if (raw !== '0x') text[key] = new TextDecoder('utf-8', { fatal: true }).decode(hexToBytes(raw));
  }
  const addr: Record<string, string> = {};
  for (const coin of coinTypes ?? [60n]) {
    const raw = await readRecord(addrKey(coin));
    if (raw === '0x') continue;
    requireShared((coin === 60n || (coin & 0x80000000n) !== 0n) && hexToBytes(raw).length === 20,
      'record_malformed', 'unsupported or malformed address record');
    addr[coin.toString()] = getAddress(raw);
  }
  await ns.finish();
  await v.finish();
  const now = v.checkTime();
  const usableUntil = expiry < ns.proofValidUntil ? expiry : ns.proofValidUntil;
  requireShared(now < usableUntil, 'not_active', 'V5 name or external proof expired during resolution');
  for (const set of Object.values(dns)) if (set) set.ttl = Math.min(set.ttl, Number(usableUntil - now));
  return {
    name: labels.join('.'), usable: true as const, namespaceId, usableUntil,
    token: { tokenId, generation, holder: getAddress(holder), expiry, recordVersion },
    records: { dns, text, addr },
    source: v.selectionSha256, registry: v.source.registry, chainId: v.source.chainId,
    block: v.reader.block, authority: ns.context.authority,
  };
}
