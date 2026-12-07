import { getAddress, hashTypedData, hexToBytes, type Address, type Hex } from 'viem';
import { scopeAuthorizationTypedDataV4, type ScopeAuthorizationV4, type SharedV4QuoteSnapshot } from '../../sdk/src/shared-names-v4.ts';
import { addrKey, decodeRdata, decodeRRset, dnsKey, DNS_TYPES, RRTYPE, textKey, type DnsType } from './encoding.ts';
import type { PinnedBlock } from './evm.ts';
import { requireShared } from './shared-errors.ts';
import { requireCanonicalSharedLabel, sharedNameKeyFor, sharedNamespaceIdFor, sharedTokenIdFor } from './shared-keys.ts';
import { verifySharedSourceV4, type SharedRegistrySourceV4, type SharedV4SourceOptions } from './shared-v4-source.ts';

type Verified = Awaited<ReturnType<typeof verifySharedSourceV4>>;
type AuthorityV4 = SharedV4QuoteSnapshot['authority'] & { tld: string };
const ZERO_ADDRESS = '0x0000000000000000000000000000000000000000';
const ZERO_DIGEST = '0x' + '0'.repeat(64);

export interface V4NamespaceContext {
  tld: string;
  namespaceId: Hex;
  source: SharedRegistrySourceV4;
  block: PinnedBlock;
  authority: AuthorityV4;
}

/** The owner checks external HNS proof, including the exact source target and
 * authorization epoch. finish rechecks that external observation's anchor. */
export interface V4NamespaceProofPort {
  verifyNamespace(context: V4NamespaceContext): Promise<{
    namespaceAuthorizationHash: Hex;
    validUntil: bigint;
    finish(): Promise<void>;
  }>;
}

/** The owner authenticates canonical Directory, installation, controller
 * consent and configuration against the same namespace authorization. */
export interface V4ScopeProofPort extends V4NamespaceProofPort {
  verifyScope(context: V4NamespaceContext & { authorization: ScopeAuthorizationV4 }): Promise<{
    evidenceHash: Hex;
    validUntil: bigint;
    finish(): Promise<void>;
  }>;
}

function read<T>(v: Verified, method: string, args: readonly unknown[]): Promise<T> {
  // The decoder uses the exact full ABI authenticated by verifySharedSourceV4.
  return v.reader.read(v.source.registry, v.abi, method, args) as Promise<T>;
}
function beforeExpiry(current: bigint, expiry: bigint) {
  requireShared(typeof expiry === 'bigint' && current < expiry, 'authority_stale', 'V4 proof expired');
}

async function namespaceContext(v: Verified, tld: string, proofs: V4NamespaceProofPort) {
  const namespaceId = sharedNamespaceIdFor(tld);
  const authority = await read<AuthorityV4>(v, 'authority', [namespaceId]);
  requireShared(authority.tld === tld, 'namespace_mismatch', 'registry namespace differs');
  requireShared(!authority.migrationRequired, 'migration_required', 'namespace requires explicit migration');
  requireShared(authority.revision > 0n && authority.freshnessVersion > 0n && authority.authorizationHash !== ZERO_DIGEST
    && authority.evidenceHash !== ZERO_DIGEST && authority.observedAt <= v.reader.block.timestamp
    && authority.validUntil > authority.observedAt && authority.validUntil - authority.observedAt <= 86400n,
    'authority_stale', 'V4 namespace authority is unavailable');
  beforeExpiry(v.checkTime(), authority.validUntil);
  const block = v.reader.block;
  const context = { tld, namespaceId, source: v.source, block, authority };
  const proof = await proofs.verifyNamespace(structuredClone(context));
  requireShared(proof.namespaceAuthorizationHash === authority.authorizationHash && typeof proof.finish === 'function',
    'namespace_mismatch', 'external namespace authorization differs');
  beforeExpiry(v.checkTime(), proof.validUntil);
  const validUntil = proof.validUntil < authority.validUntil ? proof.validUntil : authority.validUntil;
  beforeExpiry(v.checkTime(), validUntil);
  return { context, validUntil, async finish() {
    await proof.finish();
    beforeExpiry(v.checkTime(), validUntil);
  } };
}

/** Contract quote and authorization from one safe block. It conveys no
 * authority to allocate a nonce, sign, submit or replace a claim. */
export async function quoteScopeClaim(options: SharedV4SourceOptions, input: {
  tld: string;
  label: string;
  authorization: ScopeAuthorizationV4;
}, proofs: V4ScopeProofPort) {
  const { tld, label, authorization } = structuredClone(input);
  requireCanonicalSharedLabel(label);
  const namespaceId = sharedNamespaceIdFor(tld);
  requireShared(authorization.namespaceId === namespaceId, 'namespace_mismatch', 'scope names another namespace');
  const v = await verifySharedSourceV4(options);
  const ns = await namespaceContext(v, tld, proofs);
  const { authority } = ns.context;
  const [scope, quote, policy, authorizationHash] = await Promise.all([
    read<SharedV4QuoteSnapshot['scope']>(v, 'scope', [namespaceId, authorization.communityId]),
    read<SharedV4QuoteSnapshot['quote']>(v, 'quote', [namespaceId, authorization.communityId, label]),
    read<{ grantSigner: Address; revision: bigint; totalClaims: bigint; totalClaimLimit: bigint }>(
      v, 'policy', [namespaceId]),
    read<Hex>(v, 'scopeAuthorizationHash', [authorization]),
  ]);
  requireShared(authorizationHash !== ZERO_DIGEST
    && authorizationHash === hashTypedData(scopeAuthorizationTypedDataV4(v.abi, v.preparationSource, authorization))
    && scope.authorizationHash === authorizationHash
    && quote.scopeAuthorizationHash === authorizationHash && authorization.namespaceAuthorizationHash === authority.authorizationHash
    && scope.namespaceAuthorizationHash === authority.authorizationHash
    && authorization.namespaceAuthorizationRevision === authority.revision
    && scope.namespaceAuthorizationRevision === authority.revision && quote.authorityRevision === authority.revision
    && quote.scopeRevision === scope.revision && quote.scopeValidUntil === scope.validUntil
    && quote.policyRevision === policy.revision
    && quote.namespaceClaimsRemaining === policy.totalClaimLimit - policy.totalClaims
    && quote.scopeClaimsRemaining === scope.totalClaimLimit - scope.totalClaims
    && getAddress(quote.renewalToken) === v.source.constructor.paymentToken,
    'source_mismatch', 'inconsistent V4 scope, policy or quote');
  requireShared(authority.issuanceEnabled && scope.enabled && scope.revision > 0n
    && scope.observedAt <= v.reader.block.timestamp && scope.validUntil <= ns.validUntil
    && scope.validUntil > scope.observedAt && scope.validUntil - scope.observedAt <= 86400n,
    'authority_stale', 'V4 scope is unavailable');
  beforeExpiry(v.checkTime(), scope.validUntil);
  const proof = await proofs.verifyScope(structuredClone({ ...ns.context, authorization }));
  requireShared(proof.evidenceHash === authorization.evidenceHash && typeof proof.finish === 'function'
    && typeof proof.validUntil === 'bigint' && scope.validUntil <= proof.validUntil,
    'source_mismatch', 'external scope proof does not cover the selected scope');
  await proof.finish();
  await ns.finish();
  await v.finish();
  const observedAt = v.checkTime();
  beforeExpiry(observedAt, scope.validUntil);
  const snapshot: SharedV4QuoteSnapshot = {
    chainId: v.source.chainId, registry: v.source.registry,
    block: { ...v.reader.block, tag: 'safe' }, authority, grantSigner: getAddress(policy.grantSigner), scope, quote,
  };
  return { preparationSource: v.preparationSource, selectionSha256: v.selectionSha256,
    authorization, snapshot, observedAt };
}

export async function resolveSharedNameV4(options: SharedV4SourceOptions, input: {
  name: string;
  dnsTypes?: DnsType[];
  textKeys?: string[];
  coinTypes?: bigint[];
}, proofs: V4NamespaceProofPort) {
  const { name, dnsTypes, textKeys, coinTypes } = structuredClone(input);
  requireShared(/^[a-zA-Z0-9.-]+(?![\s\S])/.test(name), 'label_invalid', 'expected an ASCII DNS name');
  const labels = (name.endsWith('.') ? name.slice(0, -1) : name).toLowerCase().split('.');
  requireShared(labels.length >= 2, 'label_invalid', 'name requires label and TLD');
  labels.forEach(requireCanonicalSharedLabel);
  const tld = labels.at(-1)!;
  const label = labels.at(-2)!;
  const relative = labels.slice(0, -2).join('.');
  const v = await verifySharedSourceV4(options);
  const ns = await namespaceContext(v, tld, proofs);
  const { namespaceId } = ns.context;
  const [tokenId, generation, status] = await read<readonly [bigint, bigint, number]>(
    v, 'currentToken', [namespaceId, label]);
  requireShared(status === 1 && generation > 0n, 'not_active', 'V4 name is inactive');
  requireShared(tokenId === sharedTokenIdFor(sharedNameKeyFor(namespaceId, label), generation),
    'identity_mismatch', 'V4 token identity differs');
  const [holder, expiry, tokenNamespace] = await Promise.all([
    read<Address>(v, 'effectiveOwner', [tokenId]),
    read<bigint>(v, 'expiresAt', [tokenId]),
    read<Hex>(v, 'namespaceOf', [tokenId]),
  ]);
  requireShared(tokenNamespace === namespaceId && getAddress(holder) !== ZERO_ADDRESS,
    'identity_mismatch', 'V4 token namespace or holder differs');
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
  const usableUntil = expiry < ns.validUntil ? expiry : ns.validUntil;
  requireShared(now < usableUntil, 'not_active', 'V4 name or authority expired during resolution');
  for (const set of Object.values(dns)) if (set) set.ttl = Math.min(set.ttl, Number(usableUntil - now));
  return { name: labels.join('.'), usable: true as const, namespaceId, usableUntil,
    token: { tokenId, generation, holder: getAddress(holder), expiry }, records: { dns, text, addr },
    source: v.selectionSha256, registry: v.source.registry, chainId: v.source.chainId,
    block: v.reader.block, authority: ns.context.authority };
}
