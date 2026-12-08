# Shared registry V4: launch specification

Normative source specification 4.1.1, 2026-12-07. Incorporates reviewer `t29`'s
decisions on `31fe47a` and replaces 4.0.2 in place. All V3 source
(`src/SharedNameRegistryV3.sol`), V3 generated ABI, V3 resolver
(`packages/resolver/src/shared-resolve.ts`), V2 `SLDRegistry` source,
deployments and holder records remain frozen and unchanged. V4 is a distinct
immutable, non-proxy deployment and EIP-712 domain (`PirateSharedNames`,
version `4`), not a proxy upgrade or a V3 fallback. No public deployment, live
Handshake update, live migration or funded transaction is authorized by this
specification.

## Product decision and launch posture

Workspace_owner decision, 2026-12-07: launch offers free `label.pirate`
usernames of eight or more characters only, while the deployed V4 registry
contract already contains every capability a community needs to sell
second-level names under its own admitted TLD when ready, so enabling
community sales later requires only Wizard and onboarding changes rather than
a new registry deployment or holder migration.

At launch, `.pirate` is admitted with Pirate as its namespace operator,
`pirateFeeBps = 10000`, `salesEnabled = false`, length price tiers initialized
to `[NOT_FOR_SALE]`, `minFreeLabelLength = 8`, every pre-existing `.pirate`
zone host reserved before opening, and one platform scope under a designated
Pirate platform community identifier that issues free usernames for members of
any community. Because name uniqueness is keyed by `(namespaceId, label)` and
recipients are not tied to `communityId`, one platform scope serves all
communities under `.pirate`.

## Deployment scope, chains and size ceilings

One immutable source deploys to local chains, MegaETH testnet and MegaETH
mainnet. The constructor accepts `block.chainid` values `4326` (MegaETH
mainnet, hex `0x10e6`, per `https://docs.megaeth.com`), `6343` (MegaETH
testnet) and `31337` (local Anvil and Foundry), reverting `UnsupportedChain()`
on every other chain.

Per the workspace_owner's MegaETH-only ruling of 2026-11-04, this repository's
V4 contract size gate replaces Ethereum's 24,576-byte EIP-170 ceiling with
MegaETH's published contract limits
(`https://docs.megaeth.com/spec/megaevm/contract-limits`), checked
independently:

* Maximum deployed runtime bytecode: 524,288 bytes (512 KiB).
* Maximum complete deployment initcode (creation bytecode plus encoded
  constructor arguments): 548,864 bytes (536 KiB).

Every qualification report measures and reports both the actual deployed
runtime size and the complete deployment initcode size (including constructor
arguments) independently against MegaETH's limits, and reports the exact
measured comparison against Ethereum's 24,576-byte ceiling regardless of which
side of 24,576 bytes the compiled artifact lands on. Local test chains and CI
start with `--code-size-limit 524288` (and matching Foundry configuration),
and the first authorized testnet rehearsal must deploy the real compiled
bytecode.

Compiler settings remain pinned to `solc 0.8.30`, `evm_version = "cancun"`,
`optimizer = true`, `optimizer_runs = 200`, `via_ir = false`,
`bytecode_hash = "none"`, `cbor_metadata = false`, with Solar retained as a
separate cross-compiler test profile. Fixed ERC-721 collection metadata
(`"Pirate Shared Names"`, `"PSN"`) and fixed `eip712Domain` accessors remain
unchanged, while `tokenURI(uint256 tokenId)` renders self-contained on-chain
per-token JSON and SVG metadata as specified below.

## Roles and access boundaries

Four distinct roles exist; no role may escalate into another.

1. Pirate `admin` (two-step handover via `transferAdmin` and `acceptAdmin`):
   admits namespaces (`registerNamespace`), attests and switches namespace
   authority (`attestNamespace`, `rebindNamespace`, `setNamespaceIssuance`,
   `setMaxAuthorityLifetime`), assigns or clears namespace operators
   (`setNamespaceOperator`, which also resets what the previous operator left
   live, see role 3), lowers `pirateFeeBps` (`setPirateFeeBps`),
   configures free-claim policy (`configurePolicy`), authorizes and revokes
   free-claim scopes (`authorizeScope`, `revokeScope`), imports pre-opening
   holders (`importNames`), and sets `treasury` and `refresher`.
2. `refresher` (single address set via `setRefresher`, `address(0)` disables):
   may call `refreshNamespace` and nothing else. It cannot activate an
   unattested namespace, re-enable a namespace whose `issuanceEnabled` is
   `false`, bypass `migrationRequired`, change `authorizationHash`, advance
   `revision`, revive a revoked scope, change operators, change prices, move
   funds or alter governance.
3. Namespace `operator` (one address per namespace, set at `registerNamespace`
   or via `setNamespaceOperator`, automatically cleared to `address(0)` when
   an existing `authorizationHash` changes in `rebindNamespace`): may hand its
   own role to a new key without a Pirate admin transaction through
   `proposeNamespaceOperator` (current operator only) and
   `acceptNamespaceOperator` (the proposed address only). The proposer keeps
   all powers until acceptance, a later proposal replaces an earlier one, and
   the current operator or the admin can withdraw it with
   `cancelNamespaceOperatorProposal`. A voluntary handover keeps the payee,
   prices, reservations and sales switch as they are, because the operator
   chose its successor; the successor should read `saleConfig` before
   accepting. `rebindNamespace` and `setNamespaceOperator` both clear a pending
   proposal. An admin `setNamespaceOperator(namespaceId, newOperator, newPayee,
   newAnnualRenewalPrice, retireOperatorPolicy)` never leaves the old
   operator's payee or sales switch live: it always switches sales off, sets
   the admin-supplied payee and annual renewal price, and bumps the policy
   revision. `retireOperatorPolicy` chooses what happens to the old price
   book. Use `true` for a compromised key: length tiers return to
   `[NOT_FOR_SALE]` and earlier per-label premium prices and reservations stop
   applying. Use `false` for a lost key: tiers, premium prices and
   reservations are kept, so reserved or premium labels do not become
   free-claimable and the new operator does not have to re-enter them (which
   is storage-heavy on MegaETH); use it only when the old price book can be
   trusted, because a key that may have been misused could have left hostile
   prices behind that go live as soon as the new operator calls
   `setSalesEnabled`. With `true`, labels the old operator reserved
   or priced become free-claimable on a namespace with a free-claim scope
   until the new operator re-enters them, so stop grant issuance before such a
   swap, re-enter the reservations and prices, then resume. The new operator
   must call `setSalesEnabled`. Credits already owed to the old payee stay
   withdrawable by that payee, and issued names keep their locked renewal
   prices. The operator may call
   `setLengthPrices`, `setPrice`, `setPremiumPrices`, `clearPremiumPrices`,
   `setReservations`, `setSalesEnabled`, `setNamespacePayee` and
   `setAnnualRenewalPrice` for its own namespace only, without a Pirate admin
   transaction. Even Pirate `admin` must hold the namespace's `operator` slot
   to call these functions (for `.pirate`, Pirate sets itself as operator). A
   namespace operator cannot act on another namespace, touch any existing
   holder, alter free-claim budgets (`totalClaimLimit`, `minFreeLabelLength`)
   or scopes, or call governance functions.
4. Scope `submitter` and `grantSigner` (per-scope on `Scope`, both nonzero and
   strictly distinct): `grantSigner` signs `FreeClaim` EIP-712 grants for that
   scope and `submitter` broadcasts `claimFreeName`. Putting `grantSigner` on
   `Scope` rather than `Policy` lets a community that later offers free names
   under its own TLD sign its own grants within its admitted scope budget
   without depending on a Pirate signing service. Rotating either `submitter`
   or `grantSigner` via `authorizeScope` increments `s.revision`, invalidating
   all pending grants while preserving consumed receipts and lifetime counters.

## Namespace admission, authority epoch, rebinding and lapse recovery

`registerNamespace(string tld, bool migrationRequired, address operator_, address payee_, uint16 pirateFeeBps_, uint64 maxAuthorityLifetime_, uint256 initialAnnualRenewalPrice_)`
registers a canonical TLD once, requiring `payee_ != address(0)`,
`payee_ != address(this)`, `pirateFeeBps_ <= 10_000`,
`0 < maxAuthorityLifetime_ <= MAX_AUTHORITY_LIFETIME` (`30 days`) and
`initialAnnualRenewalPrice_ <= type(uint128).max`. It initializes
`salesEnabled = false`, `opened = false`, `annualRenewalPrice = initialAnnualRenewalPrice_`
and `_lengthPrices` to `[NOT_FOR_SALE]` (`type(uint256).max`), so every label
length starts closed to paid sales while remaining eligible for sponsored free
claims once opened.

Launch default annual renewal rate: approximately `$0.10/year` in the
configured dollar-denominated ERC-20 payment token's native units, computed by
the off-chain admission/launch helper `launchDefaultAnnualRenewalPrice(tokenDecimals)`
in `@pirate-registry/sdk/v4` (`10n ** BigInt(tokenDecimals - 1)`, for example
`100_000` for 6-decimal USDC/USDM) with explicit token decimals and no on-chain
USD oracle. The namespace operator may override `annualRenewalPrice` at any
time for future registrations and claims via `setAnnualRenewalPrice`.

`Authority` records `tld`, `authorizationHash`, `evidenceHash`, `observedAt`,
`validUntil`, `maxAuthorityLifetime`, `revision`, `freshnessVersion`,
`migrationRequired`, `issuanceEnabled`, `opened` and `migrationManifestHash`.

`MAX_AUTHORITY_LIFETIME` is raised from 1 day to 30 days. Pirate selects each
namespace's `maxAuthorityLifetime` up to 30 days at admission and may adjust
it later via `setMaxAuthorityLifetime(namespaceId, maxLifetime)` for future
attestations and refreshes. Observation windows must satisfy
`observedAt <= block.timestamp`, `validUntil > block.timestamp`,
`validUntil > observedAt` and `validUntil - observedAt <= maxAuthorityLifetime`.

`attestNamespace(bytes32 namespaceId, bytes32 authorizationHash, bytes32 evidenceHash, uint64 observedAt, uint64 validUntil, bool issuanceEnabled, bytes32 migrationManifestHash)`
is admin-only and handles initial attestation, same-hash re-attestation (such
as lapse recovery or issuance toggles), and explicit pre-opening migration
completion:

* Requires `authorizationHash != 0`, `evidenceHash != 0`,
  `observedAt >= a.observedAt`, and a valid observation window within
  `a.maxAuthorityLifetime`.
* Refuses changing an already-set `a.authorizationHash`: if
  `a.authorizationHash != bytes32(0) && authorizationHash != a.authorizationHash`,
  `attestNamespace` reverts `InvalidConfiguration()`. Changing an existing
  authority hash must go through `rebindNamespace` so the future-renewal payee
  is explicitly selected or reaffirmed.
* Migration completion in the opening transition:
  * If `a.migrationRequired == false`, `migrationManifestHash` must be
    `bytes32(0)` (else `InvalidConfiguration()`).
  * If `a.migrationRequired == true` and `migrationManifestHash == bytes32(0)`:
    `issuanceEnabled` must be `false` (else `MigrationRequired()`). This allows
    recording a closed pre-opening attestation while migration remains open.
  * If `a.migrationRequired == true` and `migrationManifestHash != bytes32(0)`:
    requires `!a.opened` and `issuanceEnabled == true` (else
    `InvalidConfiguration()` / `NamespaceAlreadyOpened()`). The hash binds the
    opening transition to the reconciled migration inventory digest defined in
    `docs/SHARED-NAMES-MIGRATION-V1.md`. On success, the contract clears
    `a.migrationRequired = false`, records `a.migrationManifestHash`, enables
    issuance, permanently latches `a.opened = true`, advances `a.revision++`
    and `a.freshnessVersion++`, and emits `MigrationCompleted(namespaceId, migrationManifestHash)`
    alongside `AuthorityAttested`.
* Semantic revision (`a.revision`) rules:
  * First attestation (`a.revision == 0`), migration completion, or a change in
    `issuanceEnabled` increments `a.revision++`.
  * Repeating the exact same `authorizationHash` and the exact same
    `issuanceEnabled` (for example after a lapse on a still-authorized mandate)
    preserves `a.revision` unchanged and increments only `a.freshnessVersion++`,
    so admitted scopes survive.
* First enable (`issuanceEnabled == true` when `!a.opened`) permanently latches
  `a.opened = true`.

`rebindNamespace(bytes32 namespaceId, bytes32 authorizationHash, bytes32 evidenceHash, uint64 observedAt, uint64 validUntil, bool issuanceEnabled, address newPayee)`
is admin-only and is the sole path to transition an already-attested namespace
to a different `authorizationHash` (TLD ownership or delegation epoch change):

* Requires `a.authorizationHash != bytes32(0)`,
  `authorizationHash != bytes32(0)`, `authorizationHash != a.authorizationHash`,
  `evidenceHash != bytes32(0)`, `observedAt >= a.observedAt`, valid
  observation window, `!a.migrationRequired` when `issuanceEnabled == true`,
  and an explicitly specified `newPayee != address(0) && newPayee != address(this)`
  (either a newly selected payee or an explicit reaffirmation of the prior
  payee) to receive future renewal proceeds under the new authority epoch.
* Automatically clears `ns.operator = address(0)` and disables
  `ns.salesEnabled = false` (advancing `policy.revision++` if `salesEnabled`
  was `true`), sets `ns.payee = newPayee`, leaves all already-earned
  `_owed[priorPayee]` balances untouched, increments both `a.revision++` and
  `a.freshnessVersion++`, and latches `a.opened = true` if `issuanceEnabled`
  becomes `true` for the first time.
* Because `a.revision` and `a.authorizationHash` both change, every scope from
  the prior epoch is immediately unusable until explicitly re-admitted.

`refreshNamespace(bytes32 namespaceId, bytes32 authorizationHash, bytes32 evidenceHash, uint64 observedAt, uint64 validUntil, uint64 expectedRevision, uint64 expectedFreshnessVersion)`
is callable by `admin` or `refresher`. It requires CAS match on both
`expectedRevision` and `expectedFreshnessVersion`, `!a.migrationRequired`,
`a.authorizationHash != 0`, `a.issuanceEnabled == true`,
`authorizationHash == a.authorizationHash`, `evidenceHash != 0`,
`observedAt > a.observedAt`, `validUntil >= a.validUntil` and a valid
observation window within `a.maxAuthorityLifetime`.

If a scheduled refresh is missed and `block.timestamp >= a.validUntil` while
`a.issuanceEnabled == true` and `a.authorizationHash` is unchanged,
`refreshNamespace` succeeds on fresh evidence of the same still-authorized
mandate, reopening issuance without advancing `a.revision` and without needing
the admin key or scope re-admission. An explicit disable
(`a.issuanceEnabled == false`), changed authority (`authorizationHash`
mismatch), `migrationRequired == true`, or a revoked scope (`s.enabled == false`)
all survive `refreshNamespace` and can never be overridden by `refresher`.

`setNamespaceIssuance(bytes32 namespaceId, bool enabled)` is admin-only. When
`enabled == true`, it requires `!a.migrationRequired`,
`a.authorizationHash != bytes32(0)` and `block.timestamp < a.validUntil`, and
permanently latches `a.opened = true`. Repeating the current `issuanceEnabled`
setting (`enabled == a.issuanceEnabled`) preserves `a.revision` unchanged; an
actual switch (`enabled != a.issuanceEnabled`) increments `a.revision++` and
emits `AuthorityAttested`.

## Community scopes (without rolling scope expiry)

Separate rolling scope expiry (`observedAt`, `validUntil` on `Scope`) and
`refreshScope` / `ScopeRefreshed` are removed. A scope is current if and only
if `s.enabled`, `s.authorizationHash != bytes32(0)`,
`s.namespaceAuthorizationHash == a.authorizationHash` and
`s.namespaceAuthorizationRevision == a.revision`. Issuance remains bounded by
namespace authority `a.validUntil`, per-grant deadlines
(`deadline <= a.validUntil`, `deadline - issuedAt <= MAX_GRANT_LIFETIME`),
lifetime claim counters and explicit scope revocation.

`ScopeAuthorization` retains its seven EIP-712 fields and
`scopeAuthorizationHash(authorization)` computation unchanged.

* `authorizeScope(ScopeAuthorization authorization, address submitter, address grantSigner, uint64 totalClaimLimit, uint64 expectedRevision)`
  is admin-only, requires current enabled non-migrating namespace authority,
  configured policy, matching `namespaceAuthorizationHash` and
  `namespaceAuthorizationRevision`, nonzero binding fields, nonzero distinct
  `submitter` and `grantSigner`, `totalClaimLimit > 0`,
  `totalClaimLimit >= s.totalClaims` and CAS `s.revision == expectedRevision`.
  It enables the scope and increments `s.revision++`.
* `revokeScope(bytes32 namespaceId, bytes32 communityId, uint64 expectedRevision)`
  is admin-only, checks CAS `s.revision == expectedRevision` and `s.enabled`,
  disables the scope and increments `s.revision++`, retaining commitment and
  lifetime counters for audit.

External mandate responsibility: Pirate `admin`, acting on verified Directory,
installation and controller evidence, is the sole authority responsible for
calling `revokeScope` or rebinding via `authorizeScope` whenever a community's
controller, installation or binding changes. If an external community mandate
has an independent end date earlier than `a.validUntil`, Pirate's verifier and
admin must enforce that mandate end date off chain by halting grant issuance
and calling `revokeScope` at or before the mandate end date.

Lifetime counters `p.totalClaims` and `s.totalClaims` and permanent receipts
`_receipts[communityId][requestId]` never reset or refill.

## Paid registration and per-namespace sale policy

Sale policy ports `src/SLDRegistry.sol` per namespace with one consistent rule
set shared between readback views (`quote`, `quotePaid`, `priceOf`,
`premiumPriceOf`, `reservedFor`) and issuance paths (`register`,
`claimFreeName`).

Price domain:

* Length tiers (`_lengthPrices[namespaceId]`): 1 to `MAX_LENGTH_TIERS` (10)
  entries. Each entry is either `NOT_FOR_SALE` (`type(uint256).max`, meaning
  that length tier is closed to public paid sale without blocking sponsored
  free claims) or a strictly positive finite price `1 <= price <= type(uint128).max`.
  Finite entries must be non-increasing with label length (`p <= lastFinite`),
  while `NOT_FOR_SALE` may appear at any index (allowing both short lengths
  like 1..3 and long free-only lengths like 8+ to be closed to public sale
  while middle lengths like 4..7 are priced).
* Per-label premiums (`_premiumSet[key]`, `_premiumPrice[key]`): override the
  length tier for one canonical label. Three distinct meanings:
  * `1 <= price <= type(uint128).max`: positive annual price for paid
    `register`, and ineligible for free `claimFreeName` (`NotFree()`).
  * `NOT_FOR_SALE` (`type(uint256).max`): explicit label block. Refused by
    both paid `register` (`NotForSale()`) and free `claimFreeName`
    (`NotFree()`). This distinguishes an explicit per-label block from the
    default closed length tier (`NOT_FOR_SALE` with `_premiumSet[key] == false`),
    which keeps sponsored 8+ free claims eligible.
  * `0`: overrides a positive length tier to zero so the label is eligible for
    a scoped free grant (`claimFreeName`), while remaining ineligible for
    permissionless public `register` (which requires a strictly positive price).

Operator policy setters (all `onlyOperator(namespaceId)`):

* `setLengthPrices(namespaceId, uint256[] prices)`: validates 1..10 entries
  and the price domain above. Advances `p.revision++` once.
* `setPrice(namespaceId, uint256 annualPrice)`: one-tier shorthand for
  `setLengthPrices`. Advances `p.revision++` once.
* `setPremiumPrices(namespaceId, string[] labels, uint256[] prices)`:
  non-empty equal-length atomic batch of canonical labels and prices
  (`price == NOT_FOR_SALE || price <= type(uint128).max`). Advances
  `p.revision++` once for the entire batch.
* `clearPremiumPrices(namespaceId, string[] labels)`: non-empty atomic batch
  that clears per-label overrides so labels fall back to the length table.
  Advances `p.revision++` once for the entire batch.
* `setReservations(namespaceId, string[] labels, address[] claimants)`:
  non-empty equal-length atomic batch of canonical labels and claimants
  (`address(0)` clears a reservation). Advances `p.revision++` once for the
  entire batch. A reservation binds the next registration or claim's
  `recipient` only; it never affects an existing Active or Grace token.
* `setSalesEnabled(namespaceId, bool enabled)`: switches public paid
  registration on or off. Advances `p.revision++` once.
* `setNamespacePayee(namespaceId, address newPayee)`: sets the namespace payee
  (`!= address(0)`, `!= address(this)`) for future sales and renewals only.
* `setAnnualRenewalPrice(namespaceId, uint256 newAnnualRenewalPrice)`: sets
  the namespace's single annual renewal rate (`<= type(uint128).max`) for all
  newly issued free and paid names in this namespace, without needing a Pirate
  admin transaction and without affecting any existing token's locked renewal
  rate. Advances `p.revision++` once so pending free-claim grants cannot
  silently bind to a changed renewal rate.

The legacy single-label `setNamePolicy` setter is removed in favor of the
three atomic batch setters above.

Public paid registration:

`register(bytes32 namespaceId, string calldata label, uint8 years_, address recipient, uint256 maxCost, uint256 maxAnnualRenewalPrice, uint256 deadline) external nonReentrant returns (uint256 tokenId)`

Any buyer calls `register` directly without a grant signer, submitter or
community backend. Zero-price issuance is never performed through `register`;
it goes exclusively through the scoped grant `claimFreeName`. One year
(`years_ = 1`) is the initial user-facing term; paid registration includes the
first year at the quoted one-time primary price (`primaryPrice`). If a buyer
explicitly prepays extra years (`2 <= years_ <= MAX_PURCHASE_YEARS`), each
extra year charges only the namespace's annual renewal rate:
`cost = primaryPrice + (years_ - 1) * annualRenewalPrice`. Requirements:

1. `block.timestamp <= deadline` (`DeadlinePassed()`).
2. `1 <= years_ <= MAX_PURCHASE_YEARS` (5) (`InvalidYears()`).
3. `recipient != address(0)` (`InvalidClaim()`).
4. Namespace exists, `!a.migrationRequired` (`MigrationRequired()`),
   `a.issuanceEnabled && block.timestamp < a.validUntil`
   (`AuthorityUnavailable()`), and `salesEnabled == true` (`SalesDisabled()`).
5. Canonical label via `nameKeyFor(namespaceId, label)`. Paid registration is
   governed by canonical label syntax (1 to 63 bytes) and primary price tiers
   / premiums; `minFreeLabelLength` does not apply.
6. Label is unregistered (`previous == 0`) or its previous generation is
   `Status.Released` (`Unavailable()`), and `previous < type(uint64).max`.
7. If reserved (`reservedFor != address(0)`), `recipient == reservedFor`
   (`Reserved(reservedFor)`). The payer (`msg.sender`) may be anyone.
8. One-time primary price `primaryPrice = _primaryPriceFor(namespaceId, key, len)`
   satisfies `primaryPrice > 0 && primaryPrice != NOT_FOR_SALE` (`NotForSale()`).
9. Accepted renewal rate `annualRenewalPrice = sc.annualRenewalPrice` satisfies
   `annualRenewalPrice <= maxAnnualRenewalPrice`
   (`RenewalPriceAboveMax(annualRenewalPrice, maxAnnualRenewalPrice)`), binding
   the buyer's quoted renewal rate even if the operator reprices between quote
   and mint.
10. `cost = primaryPrice + uint256(years_ - 1) * annualRenewalPrice` satisfies
    `cost <= maxCost` (`CostAboveMax(cost, maxCost)`).

Before external token transfer or ERC-721 receiver callbacks, `register`
writes the new generation state (`expiry = block.timestamp + years_ * YEAR`,
`annualRenewalPrice = sc.annualRenewalPrice`), credits the namespace revenue
split, burns any `Released` previous generation, and emits `NameRegistered`
carrying both `primaryPrice`, `annualRenewalPrice` and `cost`. It then pulls
`cost` via `SafeERC20.safeTransferFrom` and calls `_safeMint(recipient, tokenId)`.

Both newly issued free names (`claimFreeName`) and newly issued paid names
(`register`) lock the namespace's current `annualRenewalPrice` for that
generation. That locked rate survives transfers and future operator changes to
primary prices or `annualRenewalPrice`. Imported names (`importNames`) retain
their explicit imported `annualRenewalPrice`. Existing lifecycle terms (1 to 5
years per renewal, 10-year max remaining term, 30-day renewal-only grace then
release for anyone under the current policy) remain unchanged.

Discretionary primary pricing outside ordinary free 8+ claims uses the same
sale policy without adding a second sales contract:

* Short labels (for example 1 to 7 characters) are priced through the
  namespace's length tiers (`setLengthPrices`) or per-label premiums
  (`setPremiumPrices`) while ordinary 8+ length tiers remain `NOT_FOR_SALE`
  and free-claimable through `claimFreeName`.
* Specific 8+ character labels can carry discretionary primary prices via
  `setPremiumPrices`, making those labels purchasable via `register` (once
  `salesEnabled == true`) and ineligible for free `claimFreeName` (`NotFree()`),
  while every other 8+ label remains free via scoped `claimFreeName`.

## Marketplace interoperability and self-contained on-chain `tokenURI`

Every issued name is a standard ERC-721 token supporting ERC-165 (`0x01ffc9a7`),
ERC-721 (`0x80ac58cd`), ERC-721 Metadata (`0x5b5e139f`) and ERC-4906
(`0x49064906`). Two distinct sales mechanisms exist, with no custom exchange or
order-matching contract in this repository:

1. Ordinary registry primary purchase: a buyer calls `register` directly on
   `SharedNameRegistryV4` for an unregistered or `Released` label that has a
   positive price with `salesEnabled == true`. The registry mints a new
   generation, locks its annual renewal price and splits proceeds between the
   namespace payee and Pirate.
2. Secondary or treasury marketplace listing: a holder or treasury that already
   holds an `Active` name NFT lists it on an external MegaETH ERC-721
   marketplace using standard ERC-721 `approve(operator, tokenId)` or
   `setApprovalForAll(operator, true)`. When a buyer fills the listing on that
   marketplace, the marketplace operator transfers the token via `transferFrom`
   or `safeTransferFrom`. The registry enforces `Status.Active`, clears the
   prior token approval (per OpenZeppelin ERC-721), clears `_managers[tokenId]`
   and advances `_recordVersions[tokenId]` strictly before any receiver
   callback, so the buyer receives a clean record slate. Listing an expired
   (`Grace` or `Released`) token fails on transfer with `NotActive(tokenId)`.

`tokenURI(uint256 tokenId)` requires an existing owned token (reverting
`ERC721NonexistentToken` for unknown or burned/superseded tokens) and returns
a self-contained `data:application/json;base64,...` URI that requires no
`.pirate` DNS resolution and no external HTTP server:

* `name`: canonical full name `label.tld` (always preserved in full even for
  maximum 63+`.`+63 character names).
* `description`: concise registration description naming `label.tld`.
* `image`: self-contained `data:image/svg+xml;base64,...` 600x600 card
  displaying the full name (`label.tld` on one line up to 28 characters, or
  split across two centered lines `label` and `.tld` scaled down to 11 px for
  up to 64 characters per line so maximum-length names never clip inside the
  504 px inner width), lifecycle status (`Active`, `Grace` or `Released`) and
  UTC expiry date (`YYYY-MM-DD UTC`). Because labels and TLDs are restricted to
  lowercase ASCII `[a-z0-9-]`, both JSON and SVG outputs are free of script or
  markup injection.
* `attributes`: `TLD`, `Label`, `Status`, `Expires` (`display_type: "date"`,
  Unix timestamp seconds) and `Generation` (`display_type: "number"`).

Metadata refresh signaling: successful `renew` emits ERC-4906
`MetadataUpdate(tokenId)` so indexers and marketplaces refresh the updated
expiry immediately. Because clock-only status transitions (`Active` to `Grace`
to `Released`) occur without a transaction and cannot emit on-chain events,
the absolute `Expires` timestamp remains authoritative.

Qualification boundary: local tests and Anvil acceptance prove ERC-165,
ERC-721, `tokenURI` JSON/SVG decoding, approvals, operator transfers,
ownership/record reset, active/grace/released transfer boundaries and
discretionary pricing locally. Live MegaETH marketplace indexing, live listing
orders and actual member-wallet order signing are not performed by this
repository's local suite.

Storefront readback interface:

* `quotePaid(bytes32 namespaceId, string calldata label, uint8 years_) external view returns (PaidQuote memory)`
  returns `generation`, `status`, `reservedFor`, `paymentToken`, `primaryPrice`,
  `annualRenewalPrice`, `totalCost`, `pirateFeeBps`, `payee`,
  `authorityValidUntil` and `purchasable` computed from the exact same
  availability, authority, sales switch, positive primary price and extra-year
  renewal formula as `register`.
* `saleConfig(namespaceId)`, `lengthPrices(namespaceId)`,
  `priceOf(namespaceId, label)`, `premiumPriceOf(namespaceId, label)`,
  `reservedFor(namespaceId, label)` and `available(namespaceId, label)` expose
  all per-namespace sale parameters directly.

## Per-namespace revenue split and pull withdrawals

Proceeds of every paid `register` and `renew` are attributed to the token's
`namespaceId` and split at payment time:

* `pirateShare = (cost * ns.pirateFeeBps) / 10_000` (rounds down in favor of
  the namespace payee).
* `payeeShare = cost - pirateShare`, so `pirateShare + payeeShare == cost`.

`pirateFeeBps` is set at `registerNamespace` and can only decrease afterward
via `setPirateFeeBps(namespaceId, newFeeBps)` (`newFeeBps < current`).

Accounting credits `payeeShare` directly to `_owed[ns.payee]` (and adds to
`_totalPayeeOwed`) at the time of sale or renewal, rather than crediting a
mutable namespace bucket. A later `setNamespacePayee` call or a later
`rebindNamespace` authority transition can never redirect money already earned
by a prior payee. `pirateShare` is credited to `_pirateOwed`.

Withdrawals are pull-based and permissionless so a blocked or blacklisted
recipient never blocks purchases, renewals or unrelated payees' withdrawals:

* `withdraw(address payee) external nonReentrant returns (uint256 amount)`:
  callable by anyone; zeroes `_owed[payee]`, subtracts `amount` from
  `_totalPayeeOwed`, emits `Withdrawn(payee, amount)` and transfers `amount`
  to `payee`. If the token transfer reverts (for example because `payee` is
  blacklisted), the transaction reverts atomically, `_owed[payee]` and
  `_totalPayeeOwed` remain intact, and unrelated payees and Pirate can still
  withdraw freely. No redirect or `withdrawTo` override exists.
* `sweep() external nonReentrant`: callable by anyone; transfers
  `_pirateOwed` plus any unattributed surplus
  (`balanceOf(address(this)) - _totalPayeeOwed - _pirateOwed`) to current
  `treasury` and zeroes `_pirateOwed`. It can never touch `_totalPayeeOwed`.

## Free claims without recipient signature and configurable minimum length

`configurePolicy(bytes32 namespaceId, uint64 totalClaimLimit, uint8 minFreeLabelLength)`
is admin-only and sets the per-namespace lifetime free-claim cap
(`>= totalClaims`) and minimum free label length (`1 <= minFreeLabelLength <= 63`;
`8` for `.pirate`). The namespace's `annualRenewalPrice` lives on `SaleConfig`
(initialized at `registerNamespace` and updatable by the namespace `operator`
via `setAnnualRenewalPrice`, which also increments `policy.revision` so pending
free-claim grants cannot silently accept a changed renewal rate).

Effective free-claim price (`_freeInitialPrice(namespaceId, key, len)`), used
identically in `quote` and `claimFreeName`:

* If `_premiumSet[key]` is `true`: returns `_premiumPrice[key]`. A value of
  `0` is free-eligible; any positive price or `NOT_FOR_SALE` (explicit label
  block) is nonzero and causes `claimFreeName` to revert `NotFree()`.
* Otherwise (`_premiumSet[key]` is `false`): looks up the length tier
  `tier = _lengthTierPrice(namespaceId, len)`.
  * If `tier == NOT_FOR_SALE` (the default closed sale tier, including
    `.pirate` at launch), returns `0` (free-eligible).
  * If `tier` is a configured positive length price (`tier > 0 && tier != NOT_FOR_SALE`),
    returns `tier` even while `salesEnabled == false`, so a configured
    positive length price remains ineligible for free claims (`NotFree()`)
    while public sales are paused.

`claimFreeName(FreeClaim calldata claim, bytes calldata grantSignature) external nonReentrant returns (uint256 tokenId)`
drops `recipientSignature`, `ACCEPTANCE_TYPEHASH` and
`recipientAcceptanceHash`. It enforces:

1. Replay / conflict check against `_receipts[communityId][requestId]`.
2. Current enabled non-migrating namespace authority
   (`a.issuanceEnabled && block.timestamp < a.validUntil`) and current enabled
   scope (`_scopeCurrent(s, a)`).
3. Configured policy, `msg.sender == s.submitter` and
   `msg.sender != s.grantSigner`.
4. Exact revisions (`authorityRevision`, `policyRevision`, `scopeRevision`)
   and `scopeAuthorizationHash`.
5. Nonzero `requestId`, `communityId`, `recipient`; `years_ == 1`;
   `maxCost == 0`; `bytes(label).length >= p.minFreeLabelLength`.
6. `issuedAt <= block.timestamp <= deadline`,
   `deadline - issuedAt <= MAX_GRANT_LIFETIME` (15 minutes) and
   `deadline <= a.validUntil`.
7. Canonical label validation before signature verification.
8. `SignatureChecker.isValidSignatureNow(s.grantSigner, requestHash(claim), grantSignature)`.
9. Availability (`previous == 0` or `Released`),
   `_freeInitialPrice(c.namespaceId, key, bytes(c.label).length) == 0`
   (`NotFree()`), reservation match
   (`reservedFor == address(0) || reservedFor == recipient`), and
   namespace/scope lifetime caps.

Security trade-off (explicit): dropping the recipient wallet signature removes
browser wallet signature popups (workspace_owner ruling, 2026-12-02) and
avoids ERC-8010 unactivated smart-account signature rejection on first claim.
The issuing service authenticates the member's signed-in wallet off chain.
What this gives up: if both a scope's `grantSigner` and `submitter` are
compromised, the attacker can mint free names to recipient addresses that did
not ask for them, bounded by the namespace and scope lifetime claim limits,
canonical label length policy, positive price tiers, explicit blocks and
reservations. Existing holders, records, renewals and other namespaces remain
unaffected.

## Pre-opening holder import and one-way latch

To recreate names issued on MegaETH testnet when `.pirate` opens on MegaETH
mainnet (or to complete an explicit migration bound to
`docs/SHARED-NAMES-MIGRATION-V1.md`) without a second contract source,
`SharedNameRegistryV4` adds one import function behind the permanent
per-namespace latch `a.opened`:

`importNames(bytes32 namespaceId, ImportedName[] calldata entries) external onlyAdmin nonReentrant`

where `ImportedName` holds `label`, `holder`, `expiry`, `annualRenewalPrice`
and `ImportedRecord[] records` (`bytes32 key`, `bytes value`).

Rules:

1. Reverts `NamespaceAlreadyOpened()` once `a.opened == true`. The first call
   that enables issuance (`attestNamespace`, `rebindNamespace` or
   `setNamespaceIssuance` setting `issuanceEnabled = true`) sets
   `a.opened = true` permanently. No function can ever clear `a.opened`, even
   if issuance is later disabled via `setNamespaceIssuance(ns, false)` or
   authority lapses.
2. Works on any registered, never-opened namespace whether `migrationRequired`
   is `false` or `true`. For a namespace registered with
   `migrationRequired = true`, the admin imports the complete reconciled
   inventory via one or more `importNames` calls, then finalizes migration and
   opens the namespace atomically in `attestNamespace` with a nonzero
   `migrationManifestHash` matching the inventory digest in
   `docs/SHARED-NAMES-MIGRATION-V1.md`.
3. Requires non-empty `entries`. For each entry: canonical label,
   `_generations[key] == 0` (reverts `Unavailable()` on duplicate),
   `holder != address(0)`, `expiry != 0`,
   `uint256(expiry) + GRACE > block.timestamp` (Active or Grace),
   `expiry <= block.timestamp + MAX_REMAINING`,
   `annualRenewalPrice <= type(uint128).max`, and each record
   `value.length <= MAX_RECORD_BYTES`.
4. Mints generation `1` at `tokenIdFor(key, 1)` using `_mint(holder, tokenId)`
   (avoiding arbitrary ERC-721 receiver callbacks during admin import), stores
   records at initial record version `0`, emits `RecordSet` for each record
   and `NameImported`, and does not consume free-claim budgets.
5. Pre-opening immutability: while a namespace has `migrationRequired == true`
   or `opened == false`, imported tokens are non-transferable, non-renewable
   and record-immutable (`transferFrom`/`safeTransferFrom`, `renew`,
   `setRecord` and `setRecordManager` revert `MigrationRequired()` while
   `migrationRequired` is set, or `AuthorityUnavailable()` while `!opened`).
   This guarantees imported holder, expiry, locked renewal price and records
   remain identical to the reconciled inventory across multiple import batches
   through the exact opening block, preventing two simultaneously spendable
   authoritative copies. Once the namespace opens (`opened == true` and
   `migrationRequired == false`), all holder rights are permanently active even
   if new issuance is later disabled or authority lapses.

## Holder rights, renewals and record version on transfer

Holder rights remain independent of namespace authority freshness, scope
revocation and sale switches:

* `renew(tokenId, years_, maxCost, deadline)` remains permissionless during
  `Active` and `Grace` at `lockedRenewalPrice(tokenId)`, splitting any nonzero
  cost into `_pirateOwed` and `_owed[ns.payee]`.
* `setRecord` and `setRecordManager` require `Active` status. Writing empty
  bytes deletes the storage slot.
* Transferring a token to a different holder
  (`from != address(0) && to != address(0) && from != to`) requires `Active`
  status, clears `_managers[tokenId]` (emitting `RecordManagerSet(tokenId, address(0))`)
  and increments `_recordVersions[tokenId]++` (emitting
  `RecordsCleared(tokenId, newVersion)`) inside `_update` strictly before
  `super._update` and before any ERC-721 receiver callback (`onERC721Received`).
  Consequently, a transferred or sold name never continues answering with the
  seller's records or former record manager.
* Self-transfer (`from != address(0) && from == to`) requires `Active` status
  and preserves that holder's `_recordVersions[tokenId]` and records.
* Mint (`from == address(0)`), including `importNames`, keeps record version
  `0` so initial/imported records remain readable. Burn (`to == address(0)`)
  clears `_managers[tokenId]`.

## Resolver, SDK and V4 artifact regeneration

V3 (`src/SharedNameRegistryV3.sol`, `packages/resolver/src/shared-resolve.ts`,
`packages/resolver/src/shared-abi.ts` and V3 tests) remains frozen.

V4 separates resolution from issuance preflight in
`packages/resolver/src/shared-v4-read.ts`:

* `resolveSharedNameV4` verifies the pinned V4 source, compiled ABI, initcode,
  deployed runtime and deployment transaction (`verifySharedSourceV4`),
  canonical safe-block consistency, `authority.tld === tld`,
  `!authority.migrationRequired`, the live external Handshake delegation and
  registry identity proof (`proofs.verifyNamespace`) through the final read,
  and the token's `Active` status, holder, expiry and current-version records.
  It does not refuse a name when the on-chain issuance attestation
  `authority.validUntil` has lapsed or `authority.issuanceEnabled` is `false`.
  It refuses on changed delegation or expired external proof, and bounds
  returned DNS TTL by `min(token.expiry, proof.validUntil) - now`.
* `quoteScopeClaim` (issuance preflight) enforces `authority.issuanceEnabled`,
  unexpired `authority.validUntil > now`, `0 < authority.maxAuthorityLifetime <= 30 days`,
  `authority.validUntil - authority.observedAt <= 30 days` (the contract's
  `MAX_AUTHORITY_LIFETIME` hard ceiling, so lowering `maxAuthorityLifetime` for
  future observations never disagrees with on-chain eligibility of an already-attested
  window), current enabled scope matching the namespace epoch, and both
  `proofs.verifyNamespace` and `proofs.verifyScope`. After the final async
  `v.finish()` recheck, it revalidates `authority.validUntil`, the external
  namespace proof deadline and the external scope proof deadline against the
  latest clock, and binds both the exact quoted `label` and
  `externalValidUntil: { namespace, scope }` directly inside the returned
  `SharedV4QuoteSnapshot`.
* `packages/resolver/src/shared-v4-source.ts` and
  `packages/sdk/src/shared-names-v4.ts` accept chain IDs `4326 | 6343 | 31337`,
  drop `acceptanceTypedDataV4` and rolling scope expiry checks, read
  `minFreeLabelLength` from policy/quote and `grantSigner` from scope, enforce
  `input.label === snapshot.label` and mandatory `snapshot.externalValidUntil`
  bounds (bounding `claim.deadline` strictly before `min(authority.validUntil,
  externalValidUntil.namespace, externalValidUntil.scope)` as well as
  `block.timestamp + 900`), and regenerate V4 compiled ABI, source/initcode/runtime
  template SHA-256 fingerprints and compiler immutable offsets from the real
  `solc 0.8.30` artifact. `packages/sdk/src/shared-v4-receipts.ts` decodes
  2-argument `claimFreeName(claim, grantSignature)`.

## Consumer import paths (assignment 2 and downstream callers)

Root package entrypoints (`@pirate-registry/resolver` and
`@pirate-registry/sdk`) retain the frozen V2/V3 exports unchanged. V4
consumers import the dedicated opt-in subpath entrypoints:

* `@pirate-registry/resolver/v4`: exports `verifySharedSourceV4`,
  `parseSharedRegistrySourceV4`, `sharedSourceSha256V4`, `quoteScopeClaim`,
  `resolveSharedNameV4`, `sharedRegistryV4Abi`, `sharedRegistryV4Build`,
  `sharedRegistryV4Immutables`, `sharedRegistryV4Sizes` and the V4 source,
  proof-port and context types.
* `@pirate-registry/resolver/abi/v4`: raw generated JSON bundle
  (`packages/resolver/abi/shared-name-registry-v4.json`).
* `@pirate-registry/sdk/v4`: exports `scopeAuthorizationTypedDataV4`,
  `claimTypedDataV4`, `prepareSharedClaimV4`, `reconcileSharedClaimV4` and the
  V4 claim, quote-snapshot and recovery types.
