# Shared registry V4: launch specification

Normative source specification 4.1.0, 2026-12-07. Replaces 4.0.2 in place. All
V3 source (`src/SharedNameRegistryV3.sol`), V3 generated ABI, V2 `SLDRegistry`
source, deployments and holder records remain unchanged. V4 is a distinct
immutable, non-proxy deployment and EIP-712 domain (`PirateSharedNames`,
version `4`), not a proxy upgrade or a V3 fallback. No public deployment, live
Handshake update, migration or funded transaction is authorized by this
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

## Deployment scope, chains and size ceiling

One immutable source deploys to local chains, MegaETH testnet and MegaETH
mainnet. The constructor accepts `block.chainid` values `4326` (MegaETH
mainnet, hex `0x10e6`, per `https://docs.megaeth.com`), `6343` (MegaETH
testnet) and `31337` (local Anvil and Foundry), reverting `UnsupportedChain()`
on every other chain.

Per the workspace_owner's MegaETH-only ruling of 2026-11-04, this repository's
V4 contract size gate replaces Ethereum's 24,576-byte EIP-170 ceiling with
MegaETH's published contract limits
(`https://docs.megaeth.com/spec/megaevm/contract-limits`): 524,288 bytes
(512 KiB) maximum deployed runtime bytecode and 548,864 bytes (536 KiB)
maximum initcode. V4 runtime intentionally exceeds 24,576 bytes to avoid
artificial feature cuts or a second deployment; every qualification report
states exact V4 runtime and initcode sizes against the MegaETH ceiling and
notes plainly that V4 exceeds Ethereum's 24,576-byte ceiling. Local test
chains and CI start with `--code-size-limit 524288` (and matching Foundry
config), and the first authorized testnet rehearsal must deploy the real
compiled bytecode.

Compiler settings remain pinned to `solc 0.8.30`, `evm_version = "cancun"`,
`optimizer = true`, `optimizer_runs = 200`, `via_ir = false`,
`bytecode_hash = "none"`, `cbor_metadata = false`, with Solar retained as a
separate cross-compiler test profile. Fixed ERC-721 metadata (`"Pirate Shared
Names"`, `"PSN"`, empty `tokenURI` for existing tokens) and fixed `eip712Domain`
accessors remain unchanged.

## Roles and access boundaries

Four distinct roles exist; no role may escalate into another.

1. Pirate `admin` (two-step handover via `transferAdmin` and `acceptAdmin`):
   admits namespaces (`registerNamespace`), attests and switches namespace
   authority (`attestNamespace`, `setNamespaceIssuance`,
   `setMaxAuthorityLifetime`), assigns or clears namespace operators
   (`setNamespaceOperator`), lowers `pirateFeeBps` (`setPirateFeeBps`),
   configures free-claim policy (`configurePolicy`), authorizes and revokes
   free-claim scopes (`authorizeScope`, `revokeScope`), imports pre-opening
   holders (`importNames`), and sets `treasury` and `refresher`.
2. `refresher` (single address set via `setRefresher`, `address(0)` disables):
   may call `refreshNamespace` and nothing else. It cannot activate an
   unattested namespace, re-enable a namespace whose `issuanceEnabled` is
   `false`, bypass `migrationRequired`, change `authorizationHash`, advance
   `revision`, touch scopes, change operators, change prices, move funds or
   alter governance.
3. Namespace `operator` (one address per namespace, set at `registerNamespace`
   or via `setNamespaceOperator`, automatically cleared to `address(0)` when
   the namespace's `authorizationHash` changes): may call `setLengthPrices`,
   `setPrice`, `setPremiumPrices`, `clearPremiumPrices`, `setReservations`,
   `setSalesEnabled` and `setNamespacePayee` for its own namespace only. Even
   Pirate `admin` must hold the namespace's `operator` slot to call these
   functions (for `.pirate`, Pirate sets itself as operator). A namespace
   operator cannot act on another namespace, touch any existing holder, alter
   free-claim budgets or scopes, or call governance functions.
4. Scope `submitter` and `grantSigner` (per-scope, must be nonzero and
   distinct): `grantSigner` signs `FreeClaim` EIP-712 grants for that scope and
   `submitter` broadcasts `claimFreeName`. Putting `grantSigner` on `Scope`
   rather than `Policy` lets a community that later offers free names under its
   own TLD sign its own grants within its admitted scope budget without
   depending on a Pirate signing service. (Pending `t29` confirmation; if
   `t29` prefers namespace-level `grantSigner`, it stays on `Policy`.)

## Namespace admission, authority epoch and lapse recovery

`registerNamespace(string tld, bool migrationRequired, address operator_, address payee_, uint16 pirateFeeBps_, uint64 maxAuthorityLifetime_)`
registers a canonical TLD once, requiring `payee_ != address(0)`,
`payee_ != address(this)`, `pirateFeeBps_ <= 10_000` and
`0 < maxAuthorityLifetime_ <= MAX_AUTHORITY_LIFETIME` (`30 days`). It
initializes `salesEnabled = false`, `opened = false` and `_lengthPrices` to
`[NOT_FOR_SALE]` (`type(uint256).max`), so every label length starts closed to
paid sales.

`Authority` records `tld`, `authorizationHash`, `evidenceHash`, `observedAt`,
`validUntil`, `maxAuthorityLifetime`, `revision`, `freshnessVersion`,
`migrationRequired`, `issuanceEnabled` and `opened`.

`MAX_AUTHORITY_LIFETIME` is raised from 1 day to 30 days. Pirate selects each
namespace's `maxAuthorityLifetime` up to 30 days at admission and may adjust
it later via `setMaxAuthorityLifetime(namespaceId, maxLifetime)` for future
attestations and refreshes. Observation windows must satisfy
`observedAt <= block.timestamp`, `validUntil > block.timestamp`,
`validUntil > observedAt` and `validUntil - observedAt <= maxAuthorityLifetime`.

`attestNamespace(namespaceId, authorizationHash, evidenceHash, observedAt, validUntil, issuanceEnabled)`
is admin-only and enforces `authorizationHash != 0`, `evidenceHash != 0`,
`observedAt >= a.observedAt`, the namespace observation window and
`!(issuanceEnabled && a.migrationRequired)`.

Semantic revision (`a.revision`) rules:

* First attestation (`a.revision == 0`), a changed `authorizationHash`, or a
  changed `issuanceEnabled` increments `a.revision++`.
* Re-attesting the exact same `authorizationHash` with the same
  `issuanceEnabled` (for example after a lapse) keeps `a.revision` unchanged
  and increments only `a.freshnessVersion++`, so admitted scopes survive.
* When an existing nonzero `a.authorizationHash` changes to a different hash
  (TLD ownership or delegation epoch change), the contract automatically clears
  `operator = address(0)` and `salesEnabled = false` (advancing
  `policy.revision` if `salesEnabled` was `true`) so the previous TLD owner's
  operator loses control immediately and sales stay closed until the new
  epoch's operator is appointed and re-enables them.
* Setting `issuanceEnabled = true` for the first time (in `attestNamespace` or
  `setNamespaceIssuance`) permanently sets the one-way latch `a.opened = true`.

`refreshNamespace(namespaceId, authorizationHash, evidenceHash, observedAt, validUntil, expectedRevision, expectedFreshnessVersion)`
is callable by `admin` or `refresher`. It requires CAS match on both
`expectedRevision` and `expectedFreshnessVersion`, `!a.migrationRequired`,
`a.authorizationHash != 0`, `a.issuanceEnabled == true`,
`authorizationHash == a.authorizationHash`, `evidenceHash != 0`,
`observedAt > a.observedAt`, `validUntil >= a.validUntil` and a valid
observation window within `a.maxAuthorityLifetime`. Unlike 4.0.2,
`refreshNamespace` does not revert when `block.timestamp >= a.validUntil`: if
a scheduled refresh is missed and the attestation lapses while
`issuanceEnabled` remains `true`, the `refresher` key reopens issuance for the
same `authorizationHash` without advancing `a.revision` and without needing
the admin key or scope re-admission. It increments only `a.freshnessVersion`.

`setNamespaceIssuance(namespaceId, enabled)` remains admin-only, requires
unexpired non-migrating authority when enabling, sets `a.opened = true` on
first enable, and always increments `a.revision++`.

## Community scopes (without separate scope expiry)

Separate scope `observedAt`, `validUntil` and `refreshScope` are dropped
(pending `t29` confirmation). A scope is current while `s.enabled`,
`s.authorizationHash != 0`, `s.namespaceAuthorizationHash == a.authorizationHash`
and `s.namespaceAuthorizationRevision == a.revision`. Issuance is already
time-bounded by `a.validUntil` and by each grant's `deadline <= a.validUntil`
within `MAX_GRANT_LIFETIME` (15 minutes), and Pirate can revoke any scope
immediately with `revokeScope`.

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
  disables an enabled scope and increments `s.revision++`, retaining counters
  and commitment for audit.

Lifetime counters `p.totalClaims` and `s.totalClaims` never reset or refill.

## Paid registration and per-namespace sale policy

Sale policy ports `src/SLDRegistry.sol` per namespace. Every configured price
must be either `NOT_FOR_SALE` (`type(uint256).max`) or `<= type(uint128).max`
so multi-year multiplication (`<= 5` years) and basis-point splits never
overflow.

Operator policy setters (all `onlyOperator(namespaceId)`):

* `setLengthPrices(namespaceId, uint256[] prices)`: 1 to `MAX_LENGTH_TIERS`
  (10) entries, non-increasing (`prices[i] <= prices[i - 1]`). Entry `i`
  prices labels of length `i + 1` and the last entry prices every longer
  label. Advances `p.revision++` once.
* `setPrice(namespaceId, uint256 annualPrice)`: one-tier shorthand for
  `setLengthPrices`.
* `setPremiumPrices(namespaceId, string[] labels, uint256[] prices)`:
  non-empty equal-length batch of canonical labels and prices (`0` is a valid
  price; `NOT_FOR_SALE` closes the label). Advances `p.revision++` once for
  the entire batch.
* `clearPremiumPrices(namespaceId, string[] labels)`: non-empty batch that
  clears per-label overrides so labels fall back to the length table. Advances
  `p.revision++` once.
* `setReservations(namespaceId, string[] labels, address[] claimants)`:
  non-empty equal-length batch of canonical labels and claimants (`address(0)`
  clears a reservation). Advances `p.revision++` once. A reservation binds the
  next registration or claim's `recipient` only; it never affects an existing
  Active or Grace token.
* `setSalesEnabled(namespaceId, bool enabled)`: enables or disables paid
  registrations for the namespace. Advances `p.revision++` once.
* `setNamespacePayee(namespaceId, address newPayee)`: sets the namespace payee
  (`!= address(0)`, `!= address(this)`) for future sales and renewals only.

The legacy single-label `setNamePolicy` setter is replaced by the batch
setters above so bulk reservation and premium updates advance `p.revision`
once instead of once per label.

Paid registration:

`register(bytes32 namespaceId, string calldata label, uint8 years_, address recipient, uint256 maxCost, uint256 deadline) external nonReentrant returns (uint256 tokenId)`

Any buyer calls `register` directly without a grant signer, submitter or
community backend. Requirements:

1. `block.timestamp <= deadline` (`DeadlinePassed()`).
2. `1 <= years_ <= MAX_PURCHASE_YEARS` (5) (`InvalidYears()`).
3. `recipient != address(0)` (`InvalidClaim()`).
4. Namespace exists, `!a.migrationRequired` (`MigrationRequired()`),
   `a.issuanceEnabled && block.timestamp < a.validUntil`
   (`AuthorityUnavailable()`), and `salesEnabled == true` (`SalesDisabled()`).
5. Canonical label via `nameKeyFor(namespaceId, label)`. Paid registration is
   governed by canonical label syntax (1 to 63 bytes) and the namespace's
   price tiers and premiums; `minFreeLabelLength` does not apply.
6. Label is unregistered (`previous == 0`) or its previous generation is
   `Status.Released` (`Unavailable()`), and `previous < type(uint64).max`.
7. If reserved (`reservedFor != address(0)`), `recipient == reservedFor`
   (`Reserved(reservedFor)`). The payer (`msg.sender`) may be anyone.
8. Annual price `price = _annualPriceFor(namespaceId, key, len)` (per-label
   premium if set, else length tier) is not `NOT_FOR_SALE` (`NotForSale()`).
9. `cost = price * years_` satisfies `cost <= maxCost`
   (`CostAboveMax(cost, maxCost)`).

Before any external token transfer or ERC-721 receiver callback, `register`
writes the new generation state (`expiry = block.timestamp + years_ * YEAR`,
`annualRenewalPrice = price`), credits the namespace revenue split, burns any
`Released` previous generation, and emits `NameRegistered`. It then pulls
`cost` via `SafeERC20.safeTransferFrom` if `cost != 0` and calls
`_safeMint(recipient, tokenId)`.

## Per-namespace revenue split and pull withdrawals

Proceeds of every paid `register` and `renew` are attributed to the token's
`namespaceId` and split at payment time:

* `pirateShare = (cost * ns.pirateFeeBps) / 10_000` (rounds down in favor of
  the namespace payee).
* `payeeShare = cost - pirateShare`, so `pirateShare + payeeShare == cost`
  with no dust loss.

`pirateFeeBps` is set at `registerNamespace` and can only decrease afterward
via `setPirateFeeBps(namespaceId, newFeeBps)` (`newFeeBps < current`).

Accounting credits `payeeShare` directly to `_owed[ns.payee]` (and adds to
`_totalPayeeOwed`) at the time of sale or renewal, rather than crediting a
mutable namespace bucket. Consequently, a later `setNamespacePayee` call or a
later TLD ownership change can never redirect money already earned by a prior
payee. `pirateShare` is credited to `_pirateOwed`.

Withdrawals are pull-based so a blocked or blacklisted recipient never blocks
purchases, renewals, or other namespaces' withdrawals:

* `withdraw(address payee) external nonReentrant returns (uint256 amount)`:
  callable by anyone; zeroes `_owed[payee]`, subtracts `amount` from
  `_totalPayeeOwed`, emits `Withdrawn(payee, amount)` and transfers `amount`
  to `payee`.
* `withdrawTo(address destination) external nonReentrant returns (uint256 amount)`:
  callable only by `msg.sender` to rescue its own `_owed[msg.sender]` to a
  nonzero non-self `destination` if `msg.sender` itself is token-blacklisted
  (pending `t29` confirmation).
* `sweep() external nonReentrant`: callable by anyone; transfers
  `_pirateOwed` plus any unattributed surplus
  (`balanceOf(address(this)) - _totalPayeeOwed - _pirateOwed`) to current
  `treasury` and zeroes `_pirateOwed`. It can never touch `_totalPayeeOwed`.

## Free claims without recipient signature and configurable minimum length

`configurePolicy(bytes32 namespaceId, uint256 annualRenewalPrice, uint64 totalClaimLimit, uint8 minFreeLabelLength)`
sets the per-namespace free-claim renewal price (`<= type(uint128).max`),
lifetime claim limit (`>= totalClaims`) and minimum free label length
(`1 <= minFreeLabelLength <= 63`; `8` for `.pirate`).

Effective initial price for the free path:

* If a per-label premium is set on `nameKey`, that premium price applies
  (`0` allows free claim; any nonzero price or `NOT_FOR_SALE` reverts
  `NotFree()`).
* Otherwise, if `salesEnabled == true` and the label's length tier has a live
  nonzero finite price (`tier != 0 && tier != NOT_FOR_SALE`), `claimFreeName`
  reverts `NotFree()`.
* Otherwise (including when `salesEnabled == false` or the length tier is
  `NOT_FOR_SALE`, which is `.pirate`'s launch configuration), the free initial
  price is `0`.

`claimFreeName(FreeClaim calldata claim, bytes calldata grantSignature) external nonReentrant returns (uint256 tokenId)`
drops `recipientSignature`, `ACCEPTANCE_TYPEHASH` and
`recipientAcceptanceHash`. It enforces:

1. Replay / conflict check against `_receipts[communityId][requestId]`.
2. Current enabled non-migrating namespace authority
   (`a.issuanceEnabled && block.timestamp < a.validUntil`) and current enabled
   scope (`_scopeCurrent(s, a)`).
3. Configured policy, `msg.sender == s.submitter` and
   `msg.sender != s.grantSigner`.
4. Exact revisions and `scopeAuthorizationHash`.
5. Nonzero `requestId`, `communityId`, `recipient`; `years_ == 1`;
   `maxCost == 0`; `bytes(label).length >= p.minFreeLabelLength`.
6. `issuedAt <= block.timestamp <= deadline`,
   `deadline - issuedAt <= MAX_GRANT_LIFETIME` (15 minutes) and
   `deadline <= a.validUntil`.
7. Canonical label validation before signature verification.
8. `SignatureChecker.isValidSignatureNow(s.grantSigner, requestHash(claim), grantSignature)`.
9. Availability (`previous == 0` or `Released`), effective free initial price
   `== 0`, reservation match (`reservedFor == address(0) || reservedFor == recipient`),
   and namespace/scope lifetime caps.

Security trade-off (explicit): dropping the recipient wallet signature removes
browser wallet signature popups (workspace_owner ruling, 2026-12-02) and
avoids ERC-8010 unactivated smart-account signature rejection on first claim.
The issuing service authenticates the member's signed-in wallet off chain.
What this gives up: if both a scope's `grantSigner` and `submitter` are
compromised, the attacker can mint free names to recipient addresses that did
not ask for them, bounded by the namespace and scope lifetime claim limits,
canonical label length policy and reservations. Existing holders, records,
renewals and other namespaces remain unaffected.

## Pre-opening holder import and one-way latch

To recreate names issued at launch on MegaETH testnet when `.pirate` opens on
MegaETH mainnet without a second contract source, `SharedNameRegistryV4` adds
one import function behind a permanent per-namespace latch `a.opened`:

`importNames(bytes32 namespaceId, ImportedName[] calldata entries) external onlyAdmin nonReentrant`

where `ImportedName` holds `label`, `holder`, `expiry`, `annualRenewalPrice`
and `ImportedRecord[] records` (`bytes32 key`, `bytes value`).

Rules:

1. Reverts `NamespaceAlreadyOpened()` once `a.opened == true`. The first call
   to `attestNamespace(..., issuanceEnabled = true)` or
   `setNamespaceIssuance(..., true)` sets `a.opened = true` permanently; no
   function can ever clear it, even if issuance is later suspended or
   authority lapses.
2. Requires non-empty `entries`. For each entry: canonical label,
   `_generations[key] == 0` (reverts `Unavailable()` on duplicate),
   `holder != address(0)`, `expiry != 0`, `uint256(expiry) + GRACE > block.timestamp`
   (Active or Grace), `expiry <= block.timestamp + MAX_REMAINING`,
   `annualRenewalPrice <= type(uint128).max`, and each record
   `value.length <= MAX_RECORD_BYTES`.
3. Mints generation `1` at `tokenIdFor(key, 1)` using `_mint(holder, tokenId)`
   (avoiding arbitrary ERC-721 receiver callbacks during admin import), stores
   records at record version `0`, emits `RecordSet` for each record and
   `NameImported`, and does not consume free-claim budgets.

## Holder rights, renewals and record version on transfer

Holder rights remain independent of namespace authority freshness, scope
revocation and sale switches:

* `renew(tokenId, years_, maxCost, deadline)` remains permissionless during
  `Active` and `Grace` at `lockedRenewalPrice(tokenId)`, splitting any nonzero
  cost into `_pirateOwed` and `_owed[ns.payee]`.
* `setRecord` and `setRecordManager` require `Active` status. Writing empty
  bytes deletes the storage slot.
* Transferring a token (`from != address(0) && to != address(0)`) requires
  `Active` status, clears `_managers[tokenId]`, and increments a per-token
  `_recordVersions[tokenId]++` (emitting `RecordsCleared(tokenId, newVersion)`),
  so a transferred or sold name never continues answering with the previous
  holder's records. Mint (`from == address(0)`, including `importNames`) keeps
  version `0` so imported records remain readable. (Recommended #3, pending
  `t29` confirmation.)

## Resolver and SDK updates

Resolution is separated from on-chain issuance attestation:

* `packages/resolver/src/shared-v4-read.ts` (`resolveSharedNameV4`): stops
  refusing a name when the on-chain attestation `authority.validUntil` has
  lapsed or `authority.issuanceEnabled` is `false`. The resolver verifies the
  pinned registry source, canonical safe block, `authority.tld == tld`,
  `!authority.migrationRequired`, the live external Handshake delegation proof
  (`proofs.verifyNamespace`), and the token's `Active` status, holder, expiry
  and records. `usableUntil` is bounded by `min(token.expiry, proof.validUntil)`,
  never by `authority.validUntil`.
* `quoteScopeClaim` (issuance preflight) continues to require
  `authority.issuanceEnabled`, unexpired `authority.validUntil > now`,
  observation window `<= authority.maxAuthorityLifetime`, and current scope
  matching the namespace epoch.
* `packages/resolver/src/shared-v4-source.ts` and
  `packages/sdk/src/shared-names-v4.ts`: accept chain IDs `4326 | 6343 | 31337`,
  drop `acceptanceTypedDataV4` and scope expiry checks, read `minFreeLabelLength`
  from policy/quote and `grantSigner` from scope, and update `shared-v4-receipts.ts`
  for 2-argument `claimFreeName(claim, grantSignature)` decoding.
* Frozen V3 resolver (`packages/resolver/src/shared-resolve.ts`) and V3 tests
  remain untouched unless `t29` requests updating V3 resolution too.

## Items for `t29` confirmation before Solidity edits

1. Confirm dropping separate scope expiry (`observedAt`, `validUntil`) and
   `refreshScope`, relying on `a.validUntil` + grant deadlines + `revokeScope`.
2. Confirm recommended item 1: moving `grantSigner` onto `Scope` instead of
   `Policy`.
3. Confirm recommended item 2: replacing single-label `setNamePolicy` with
   batch `setPremiumPrices`, `clearPremiumPrices` and `setReservations`
   (advancing `policy.revision` once per batch).
4. Confirm recommended item 3: advancing `_recordVersions[tokenId]` on
   ERC-721 transfer (`from != address(0) && to != address(0)`) to clear prior
   holder records.
5. Confirm `withdrawTo(destination)` self-rescue for a blacklisted payee
   address and clearing `salesEnabled = false` alongside `operator = address(0)`
   when `authorizationHash` changes.
6. Confirm leaving V3 `packages/resolver/src/shared-resolve.ts` frozen while
   fixing lapsed-attestation resolution in V4 `packages/resolver/src/shared-v4-read.ts`.
