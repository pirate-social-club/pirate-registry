// Opt-in V5 preparation only. No ABI artifact, RPC, signing, journal or broadcast.
import { createHash } from 'node:crypto';
import { getAddress, hashTypedData, type Abi, type Address, type Hex } from 'viem';
import { requireCanonicalSharedLabelV5 } from '../../resolver/src/shared-keys-v5.ts';

const MAX_AUTHORITY_LIFETIME = 30n * 86400n;

/** Launch default annual renewal rate (~$0.10/year) in a dollar-denominated
 * ERC-20 payment token's native units, using explicit token decimals (no
 * on-chain USD oracle). For 6-decimal USDC/USDM this returns 100_000n. */
export function launchDefaultAnnualRenewalPrice(tokenDecimals: number): bigint {
  requireV5(Number.isInteger(tokenDecimals) && tokenDecimals >= 1 && tokenDecimals <= 18, 'v5_token_decimals');
  return 10n ** BigInt(tokenDecimals - 1);
}

export interface NamespaceAttestationV5 {
  action: number;
  namespaceId: Hex;
  controller: Address;
  authorizationHash: Hex;
  evidenceHash: Hex;
  observedAt: bigint;
  validUntil: bigint;
  submitBy: bigint;
  checkerEpoch: bigint;
  expectedRevision: bigint;
}
export interface ScopeAuthorizationV5 {
  namespaceId: Hex;
  communityId: Hex;
  installationId: Hex;
  controller: Address;
  namespaceAuthorizationHash: Hex;
  namespaceAuthorizationRevision: bigint;
  evidenceHash: Hex;
}
export interface ScopeStateV5 {
  submitter: Address;
  grantSigner: Address;
  totalClaimLimit: bigint;
  totalClaims: bigint;
  revision: bigint;
  enabled: boolean;
  authorizationHash: Hex;
  namespaceAuthorizationHash: Hex;
  namespaceAuthorizationRevision: bigint;
}
/** Selection from an externally verified V5 source profile, not a verifier. */
export interface SharedV5SourceSelection {
  schema: 'pirate.shared-registry-v5-preparation/1';
  protocolVersion: 5;
  chainId: 31337 | 6343 | 4326;
  registry: Address;
  sourceCommit: string;
  sourceSha256: string;
  abiSha256: string;
  runtimeCodeHash: Hex;
}
export interface FreeClaimV5 {
  requestId: Hex;
  communityId: Hex;
  namespaceId: Hex;
  label: string;
  recipient: Address;
  generation: bigint;
  authorityRevision: bigint;
  policyRevision: bigint;
  scopeRevision: bigint;
  scopeAuthorizationHash: Hex;
  issuedAt: bigint;
  deadline: bigint;
  years_: number;
  maxCost: bigint;
}
export interface SharedV5QuoteSnapshot {
  chainId: number;
  registry: Address;
  label: string;
  block: { tag: 'safe'; number: bigint; hash: Hex; timestamp: bigint };
  authority: {
    controller: Address;
    authorizationHash: Hex;
    evidenceHash: Hex;
    observedAt: bigint;
    validUntil: bigint;
    revision: bigint;
    bindingRevision: bigint;
    freshnessVersion: bigint;
    issuanceEnabled: boolean;
    paused: boolean;
    opened: boolean;
  };
  externalValidUntil: {
    namespace: bigint;
    scope: bigint;
  };
  scope: ScopeStateV5;
  quote: {
    authorityRevision: bigint;
    policyRevision: bigint;
    scopeRevision: bigint;
    generation: bigint;
    status: number;
    reservedFor: Address;
    initialPrice: bigint;
    paidPrice: bigint;
    renewalToken: Address;
    annualRenewalPrice: bigint;
    royaltyBps: number;
    namespaceClaimsRemaining: bigint;
    scopeClaimsRemaining: bigint;
    minFreeLabelLength: number;
    issuanceEnabled: boolean;
    salesEnabled: boolean;
    scopeAuthorizationHash: Hex;
    authorityValidUntil: bigint;
  };
}
export interface SharedV5Timing {
  signingMarginSeconds: number;
  inclusionMarginSeconds: number;
}

function requireV5(condition: unknown, code: string): asserts condition {
  if (!condition) throw new Error(code);
}
function nonzero32(value: unknown): asserts value is Hex {
  requireV5(typeof value === 'string' && /^0x[0-9a-f]{64}(?![\s\S])/.test(value)
    && value !== `0x${'0'.repeat(64)}`, 'v5_invalid_digest');
}
function uint64(value: bigint, positive = false): void {
  requireV5(typeof value === 'bigint' && value >= (positive ? 1n : 0n)
    && value <= (1n << 64n) - 1n, 'v5_invalid_uint64');
}
function nonzeroAddress(value: Address): Address {
  const address = getAddress(value);
  requireV5(address !== '0x0000000000000000000000000000000000000000', 'v5_zero_address');
  return address;
}
function selected(abi: Abi, source: SharedV5SourceSelection): void {
  requireV5(source.schema === 'pirate.shared-registry-v5-preparation/1' && source.protocolVersion === 5
    && (source.chainId === 31337 || source.chainId === 6343 || source.chainId === 4326), 'v5_profile_required');
  requireV5(/^[0-9a-f]{40}(?![\s\S])/.test(source.sourceCommit)
    && /^[0-9a-f]{64}(?![\s\S])/.test(source.sourceSha256)
    && /^[0-9a-f]{64}(?![\s\S])/.test(source.abiSha256), 'v5_profile_pin');
  nonzeroAddress(source.registry);
  nonzero32(source.runtimeCodeHash);
  requireV5(createHash('sha256').update(JSON.stringify(abi)).digest('hex') === source.abiSha256,
    'v5_abi_pin');
}
function tupleFields(abi: Abi, name: string, expectedNames: readonly string[], expectedInputCount?: number) {
  const fn = abi.find(item => item.type === 'function' && item.name === name);
  requireV5(fn?.type === 'function', 'v5_compiled_interface_required');
  if (expectedInputCount !== undefined) {
    requireV5(fn.inputs.length === expectedInputCount, 'v5_compiled_interface_required');
  }
  const tuple = fn.inputs[0];
  requireV5(tuple?.type === 'tuple' && 'components' in tuple, 'v5_compiled_interface_required');
  const fields = tuple.components.map(field => ({ name: field.name ?? '', type: field.type }));
  requireV5(fields.map(field => field.name).join(',') === expectedNames.join(',')
    && fields.every(field => ['bytes32', 'address', 'string', 'uint64', 'uint8', 'uint256'].includes(field.type)),
  'v5_compiled_interface_required');
  return fields;
}
function domain(source: SharedV5SourceSelection) {
  return {
    name: 'Community Names', version: '5', chainId: source.chainId,
    verifyingContract: getAddress(source.registry),
  };
}
export function attestationTypedDataV5(abi: Abi, source: SharedV5SourceSelection,
  attestation: NamespaceAttestationV5) {
  selected(abi, source);
  const fields = tupleFields(abi, 'attestationHash', [
    'action', 'namespaceId', 'controller', 'authorizationHash', 'evidenceHash',
    'observedAt', 'validUntil', 'submitBy', 'checkerEpoch', 'expectedRevision',
  ], 1);
  return {
    domain: domain(source), primaryType: 'NamespaceAttestation' as const,
    types: { NamespaceAttestation: fields },
    message: {
      ...attestation,
      controller: getAddress(attestation.controller),
    },
  };
}
export function scopeAuthorizationTypedDataV5(abi: Abi, source: SharedV5SourceSelection,
  authorization: ScopeAuthorizationV5) {
  selected(abi, source);
  for (const value of [authorization.namespaceId, authorization.communityId, authorization.installationId,
    authorization.namespaceAuthorizationHash, authorization.evidenceHash]) nonzero32(value);
  const fields = tupleFields(abi, 'scopeAuthorizationHash', ['namespaceId', 'communityId', 'installationId',
    'controller', 'namespaceAuthorizationHash', 'namespaceAuthorizationRevision', 'evidenceHash'], 1);
  uint64(authorization.namespaceAuthorizationRevision, true);
  const message = {
    namespaceId: authorization.namespaceId, communityId: authorization.communityId,
    installationId: authorization.installationId, controller: nonzeroAddress(authorization.controller),
    namespaceAuthorizationHash: authorization.namespaceAuthorizationHash,
    namespaceAuthorizationRevision: authorization.namespaceAuthorizationRevision, evidenceHash: authorization.evidenceHash,
  };
  return {
    domain: domain(source), primaryType: 'ScopeAuthorization' as const,
    types: { ScopeAuthorization: fields }, message,
  };
}
export function claimTypedDataV5(abi: Abi, source: SharedV5SourceSelection, claim: FreeClaimV5) {
  selected(abi, source);
  const fields = tupleFields(abi, 'claimFreeName', ['requestId', 'communityId', 'namespaceId', 'label',
    'recipient', 'generation', 'authorityRevision', 'policyRevision', 'scopeRevision',
    'scopeAuthorizationHash', 'issuedAt', 'deadline', 'years_', 'maxCost'], 2);
  return {
    domain: domain(source), primaryType: 'FreeClaim' as const, types: { FreeClaim: fields },
    message: { ...claim },
  };
}

/**
 * Pure preflight over an already source-verified, canonical safe-block snapshot.
 * Each snapshot is bound to its exact quoted `label` and verified external
 * `namespace` and `scope` proof deadlines. The caller must revalidate source,
 * evidence and time before signing/submission.
 */
export function prepareSharedClaimV5(abi: Abi, source: SharedV5SourceSelection,
  snapshot: SharedV5QuoteSnapshot, authorization: ScopeAuthorizationV5,
  input: { requestId: Hex; label: string; recipient: Address }, now: bigint, timing: SharedV5Timing) {
  selected(abi, source);
  nonzero32(input.requestId);
  const visLen = requireCanonicalSharedLabelV5(input.label);
  requireCanonicalSharedLabelV5(snapshot.label);
  requireV5(input.label === snapshot.label, 'v5_label_mismatch');
  const recipient = nonzeroAddress(input.recipient);
  const { block, scope, quote, authority, externalValidUntil } = snapshot;
  nonzero32(block.hash);
  requireV5(snapshot.chainId === source.chainId && getAddress(snapshot.registry) === getAddress(source.registry)
    && block.tag === 'safe' && block.number >= 0n, 'v5_snapshot_binding');
  requireV5(externalValidUntil !== null && typeof externalValidUntil === 'object', 'v5_snapshot_binding');
  uint64(externalValidUntil.namespace, true);
  uint64(externalValidUntil.scope, true);
  uint64(now);
  uint64(block.timestamp);
  requireV5(now >= block.timestamp, 'v5_clock');
  const authorizationHash = hashTypedData(scopeAuthorizationTypedDataV5(abi, source, authorization));
  nonzeroAddress(authority.controller);
  for (const value of [authority.observedAt, authority.validUntil]) uint64(value);
  nonzero32(authority.evidenceHash);
  for (const value of [scope.revision, scope.namespaceAuthorizationRevision, quote.generation, quote.authorityRevision,
    quote.policyRevision, authority.revision, authority.bindingRevision, authority.freshnessVersion]) uint64(value, true);
  for (const value of [scope.totalClaims, scope.totalClaimLimit]) uint64(value);
  const minLen = Number(quote.minFreeLabelLength);
  requireV5(Number.isInteger(minLen) && minLen >= 1 && minLen <= 63, 'v5_policy');
  requireV5(visLen >= minLen, 'v5_not_free');
  requireV5(authority.issuanceEnabled && !authority.paused && authority.validUntil > now
    && externalValidUntil.namespace > now
    && authority.observedAt <= block.timestamp && authority.validUntil > authority.observedAt
    && authority.validUntil - authority.observedAt <= MAX_AUTHORITY_LIFETIME,
    'v5_authority_unavailable');
  requireV5(scope.enabled && externalValidUntil.scope > now, 'v5_scope_unavailable');
  requireV5(scope.authorizationHash === authorizationHash && quote.scopeAuthorizationHash === authorizationHash
    && scope.namespaceAuthorizationHash === authorization.namespaceAuthorizationHash
    && authority.authorizationHash === authorization.namespaceAuthorizationHash
    && scope.namespaceAuthorizationRevision === authorization.namespaceAuthorizationRevision
    && authority.revision === authorization.namespaceAuthorizationRevision
    && quote.authorityRevision === authority.revision
    && quote.scopeRevision === scope.revision && quote.authorityValidUntil === authority.validUntil,
  'v5_scope_binding');
  requireV5(nonzeroAddress(scope.submitter) !== nonzeroAddress(scope.grantSigner), 'v5_roles');
  requireV5(scope.totalClaimLimit > scope.totalClaims && quote.namespaceClaimsRemaining > 0n
    && quote.scopeClaimsRemaining === scope.totalClaimLimit - scope.totalClaims, 'v5_issuance_limit');
  requireV5(quote.issuanceEnabled && quote.initialPrice === 0n && (quote.status === 0 || quote.status === 3),
    'v5_not_free');
  requireV5(quote.reservedFor === '0x0000000000000000000000000000000000000000'
    || getAddress(quote.reservedFor) === recipient, 'v5_reserved');
  nonzeroAddress(quote.renewalToken);
  requireV5(quote.annualRenewalPrice >= 0n && quote.annualRenewalPrice < (1n << 128n), 'v5_renewal_terms');
  const royaltyBps = Number(quote.royaltyBps);
  requireV5(Number.isInteger(royaltyBps) && royaltyBps >= 0 && royaltyBps <= 10_000, 'v5_royalty_terms');
  const budgets = [timing.signingMarginSeconds, timing.inclusionMarginSeconds];
  const total = budgets.reduce((sum, value) => sum + value, 0);
  requireV5(budgets.every(value => Number.isSafeInteger(value) && value > 0) && total <= 900, 'v5_timing');
  const verifiedValidUntil = [authority.validUntil, externalValidUntil.namespace, externalValidUntil.scope]
    .reduce((minimum, value) => value < minimum ? value : minimum);
  const deadline = [block.timestamp + 900n, verifiedValidUntil - 1n]
    .reduce((minimum, value) => value < minimum ? value : minimum);
  requireV5(deadline - now >= BigInt(total), 'v5_claim_window_insufficient');
  const claim: Readonly<FreeClaimV5> = Object.freeze({
    requestId: input.requestId,
    communityId: authorization.communityId, namespaceId: authorization.namespaceId, label: snapshot.label,
    recipient, generation: quote.generation, authorityRevision: quote.authorityRevision,
    policyRevision: quote.policyRevision, scopeRevision: scope.revision, scopeAuthorizationHash: authorizationHash,
    issuedAt: block.timestamp, deadline, years_: 1, maxCost: 0n,
  });
  return Object.freeze({
    schema: 'pirate.member-name-claim/5' as const, transactionReady: false as const,
    source: Object.freeze({ ...source }), authorization: Object.freeze({ ...authorization }), claim,
    requestHash: hashTypedData(claimTypedDataV5(abi, source, claim)),
    quoteBlock: Object.freeze({ ...block }), renewalToken: getAddress(quote.renewalToken),
    annualRenewalPrice: quote.annualRenewalPrice, royaltyBps, authorityValidUntil: authority.validUntil,
    verifiedValidUntil,
    externalValidUntil: Object.freeze({ ...externalValidUntil }),
    grantSigner: getAddress(scope.grantSigner),
    timing: Object.freeze({ ...timing }),
    submitBy: deadline - BigInt(timing.inclusionMarginSeconds),
  });
}
