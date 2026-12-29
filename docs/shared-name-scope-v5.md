# Shared Name Registry V5 Specification

`SharedNameRegistryV5` is the immutable mainnet-target version of the shared multi-TLD ERC-721 names registry on MegaETH (chain IDs `4326`, `6343`, and local `31337`). It builds directly on `SharedNameRegistryV4` while keeping all V2, V3, and V4 files untouched and pinned.

## Delta from V4

1. On-chain visible character counting (`src/NameLabel.sol`, `visibleLength(label)`):
   - Plain names follow the canonical lowercase ASCII LDH rule (1..63 bytes, no leading/trailing hyphen, no `--` at positions 3 and 4) and count their byte length.
   - `xn--` names are decoded on-chain per RFC 3492 and restricted to ASCII `a-z`, `0-9`, `-`, and emoji (requiring at least one emoji, counting optional skin-tone modifiers, two-letter regional flags, and keycap digits `0-9` + `U+20E3` as single visible characters, and enforcing hyphen rules on the decoded form). The refusal of `--` at positions 3 and 4 counts code points of the decoded name, matching UTS 46. Invalid labels return `0`.
   - `visibleLength` is decoded once per call via `SharedNameKeysV5.nameKeyAndVisibleLength` and used everywhere V4 used byte length (`claimFreeName`, `register`, `sell`, `gift`, `priceOf`, `quote`, `quotePaid`, `_validateClaim`). Storage keys and token IDs remain hashed from the ASCII label using the same three domain constants so plain names keep identical IDs.
   - Public `register` stays open without any signature.
2. Multi-script and emoji TLDs (`src/SharedNameKeysV5.sol`, `NameLabel.isValidTld`):
   - Any `xn--` TLD up to 63 characters (in any script) is accepted because TLD ownership is proved on Handshake; all other `--` at positions 3 and 4 remain refused.
3. Self-contained on-chain metadata (`src/SharedNameMetadataV5.sol`):
   - Renders the 390x390 SVG card with restored `U+FE0F` emoji colour presentation (non-emoji `xn--` TLDs render in ASCII address form), dynamic monospace font sizing (1 unit per ASCII character, 2 units per emoji), and `#8B9095` / `#CBA748` Active/Expired status header.
   - JSON title is the full display name, description is `<fullName> on Handshake.`, and attributes are `TLD`, `Length` (visible characters), `Status`, and `Expires`.
4. Brand-neutral collection and EIP-712 domain:
   - Collection name `Community Names`, symbol `NAMES`, EIP-712 domain name `Community Names`, version `5`.
5. Permissionless checker-attested TLDs and residual admin separation:
   - Constructor takes `(admin_, paymentToken_, treasury_, initialCheckers_, initialThreshold_)`. Checkers are verified in-contract via `m-of-n` sorted distinct `ECDSA.recover` signatures over EIP-712 `NamespaceAttestation` (`Open`, `Refresh`, `Rebind`, `Pause`) bound to `action`, `namespaceId`, `controller`, `authorizationHash`, `evidenceHash`, `observedAt`, `validUntil`, `submitBy`, `checkerEpoch`, and `expectedRevision`. `submitBy` may be at most `MAX_ATTESTATION_SUBMIT_WINDOW` (`1 days`) after `observedAt` for all four actions (checkers aim for about 30 minutes and a fresh statement is always free).
   - Admin manages the checker set (`removeChecker` and `raiseCheckerThreshold` take effect immediately and bump `checkerEpoch`, invalidating unsubmitted statements; `proposeAddChecker`/`cancelAddChecker`/`executeAddChecker` and `proposeLowerThreshold`/`cancelLowerThreshold`/`executeLowerThreshold` require `TIMELOCK_DELAY = 7 days` and bump `checkerEpoch` on execution; threshold stays in `1..checkers.length`). An unexecuted proposal to add a checker does not expire on its own; the admin cancels what it does not use. Admin retains only checker management, two-step admin handover (`transferAdmin`/`acceptAdmin`), `setTreasury` (which sweeps owed funds and surplus to the old treasury first), downward-only `setPirateFeeBps`, and `setDefaultPirateFeeBps` (starting at `0`, applying only to future openings and bounded by `OpenConfig.maxPirateFeeBps`).
   - `openNamespace(tld, att, checkerSigs, config)` and `rebindNamespace(att, checkerSigs, newOperator, newPayee, resetAnnualRenewalPrice)` are called directly by `att.controller`. `openNamespace` configures operator, payee, royalty, policy, length tiers, premium prices, reservations, and optional initial scope in one transaction with `issuanceEnabled` / `salesEnabled` activated last (or staged with `issuanceEnabled = false` for large batched lists).
   - `Authority` tracks two independent revisions: `bindingRevision` (starts at `1` at opening and advances only on `pauseNamespace` and `rebindNamespace`) and `revision` (also advances when the controller switches `setNamespaceIssuance`). `Refresh`, `Rebind`, and `Pause` compare `expectedRevision` against `bindingRevision` so toggling local issuance still invalidates old scopes and free-claim grants without allowing an incumbent controller to invalidate pending ownership statements.
   - `refreshNamespace` and `pauseNamespace` can be submitted by any gas payer. `MAX_AUTHORITY_LIFETIME` is `30 days`; `refreshNamespace` updates freshness only (`observedAt`, `validUntil`, `evidenceHash`, `freshnessVersion`) without bumping `revision` or `bindingRevision` and never switches `issuanceEnabled` on, so routine refreshes never race or block a newer `rebindNamespace` and continue working while local issuance is off (during staging, voluntary suspension, or post-rebind setup). Only a checker-attested `pauseNamespace` sets `Authority.paused = true`, stopping refreshes, new issuance, and privileged controller/operator writes immediately without touching holder rights or withdrawals; a paused TLD recovers only via `rebindNamespace` (which clears `paused`).
   - `rebindNamespace` retires every setting of the previous owner (length tiers, per-label prices, reservations, sellers, operator, pending operator handover, pending successor proposal, scopes, royalty rate, sales, issuance, and policy configuration/limits) while preserving existing holders, expiry, locked renewals, locked royalties, records, active successors, lifetime `totalClaims`, and earned balances.
   - TLD-level governance (`setNamespaceIssuance`, `setNamespaceOperator`, `cancelNamespaceOperatorProposal`, `configurePolicy`, `authorizeScope`, `revokeScope`, `proposeSuccessor`, `cancelSuccessor`, `activateSuccessor`) belongs solely to `Authority.controller`. `importNames`, `migrationRequired`, `migrationManifestHash`, `refresher`, `setRefresher`, and `setMaxAuthorityLifetime` are removed.
6. Per-TLD successor cutover and holder-only voluntary export (`src/interfaces/ISharedNameSuccessor.sol`):
   - No proxy, no global successor, and no TLD-wide freeze. Each TLD controller may propose a contract successor (`proposeSuccessor`), cancel before activation (`cancelSuccessor`; also cleared by `rebindNamespace`), and activate permanently after `TIMELOCK_DELAY = 7 days` (`activateSuccessor`).
   - An active successor stops new issuance on V5 only (`claimFreeName`, `register`, `sell`, `gift`, `available`, `quote`, `quotePaid`). Existing holders keep renewing, transferring, editing records, and payees keep withdrawing forever.
   - `exportToken(tokenId)` is callable only by `_ownerOf(tokenId)` (rejecting managers, ERC-721 approved addresses, operators, controllers, and admin) while `Active` or `Grace`. It marks `t.exported = true`, burns the token while preserving `_recordVersions[tokenId]` so `record(tokenId, key)` stays readable, and calls `ISharedNameSuccessor(dest).onExported(...)` inside `nonReentrant`, reverting completely unless `ISharedNameSuccessor.onExported.selector` is returned. `_status` checks `t.exported` before timestamps so exported names stay `Status.Exported` forever.
7. Configurable ERC-2981 resale royalties:
   - `setRoyaltyBps(namespaceId, royaltyBps)` (`onlyLiveOperator`, `0..10_000`, default `0`, bumps `Policy.revision`) sets the future resale royalty paid to the TLD's current `SaleConfig.payee` with 0% platform share.
   - Locked at issuance inside `TokenState` slot 2 (zero extra storage slots) across `claimFreeName`, `register`, `sell`, and `gift`. `register` takes `uint16 maxRoyaltyBps`; quotes and issuance events include `royaltyBps`; `supportsInterface` advertises `IERC2981` (`0x2a55205a`); `royaltyInfo` uses `Math.mulDiv` and returns `(address(0), 0)` unless `Active` or `Grace` with `royaltyBps > 0`.
8. Delegated sale door (`setSeller`, `isSeller`, `sell`) and direct operator gift (`gift`):
   - `setSeller(namespaceId, seller, allowed)` is operator-only and scoped under `_overrideEpochs[namespaceId]`. `sell(namespaceId, label, years_, recipient, price)` accepts `0..MAX_SELL_PRICE` where `MAX_SELL_PRICE = 5 * type(uint128).max` (matching 5-year `register` totals). Positive `price` splits via `pirateFeeBps`; `price == 0` performs no token transfer and counts against `Policy.totalClaimLimit`.
   - `gift(namespaceId, label, recipient)` (`onlyLiveOperator`, `nonReentrant`) mints a 1-year name at 0 cost even while `salesEnabled == false`. It may gift `NOT_FOR_SALE` labels directly without clearing them first, still refuses labels reserved for another beneficiary and any `Active` or `Grace` name, counts once against `Policy.totalClaimLimit`, locks effective `annualRenewalPrice` and current `royaltyBps`, and emits both `NameRegistered` and `NameGifted`.
9. Per-length and per-name renewal prices and namespace-scoped claim receipts:
   - Length tiers (`PriceTier { primaryPrice, annualRenewalPrice }`, up to `MAX_LENGTH_TIERS = 10`) and per-label overrides (`LabelPrice { label, primaryPrice, annualRenewalPrice }`) store and set first-year and annual renewal prices as pairs; existing tokens stay locked to the renewal rate recorded at issuance until released.
   - `configurePolicy` permits `totalClaimLimit == 0` when `totalClaims == 0` for paid-only TLDs.
   - Claim receipts are keyed per namespace (`_receipts[namespaceId][communityId][requestId]`, getter `claimReceipt(namespaceId, communityId, requestId)`), isolating identical `(communityId, requestId)` pairs across independent TLDs while preserving same-TLD replay protection.
10. Expiry-guarded renewals (`renew(tokenId, years_, expectedExpiry, maxCost, deadline)`):
    - Callers pass the exact `uint64 expectedExpiry` they reviewed. `renew` reverts with `ExpiryMismatch(current, expected)` before any state write, revenue credit, or token transfer whenever `t.expiry != expectedExpiry` (`0` has no wildcard meaning), and rejects any resulting expiry above `type(uint64).max` with `TermTooLong()`. Because each successful renewal advances `t.expiry` by at least one year, at most one renewal from a given `expectedExpiry` can succeed regardless of order, payer, term, allowance, or chain rollback.

## Measured Local EVM Gas Table (solc 0.8.30, optimizer 200 runs, steady state)

Measured in `test/shared/SharedNameV5Features.t.sol:testGasTableV5` (warm namespace counters and payee slots, fresh label per call):

| Label | `claimFreeName` | `register` | `sell` |
| --- | --- | --- | --- |
| Plain (`nightowl`, 8 bytes, 8 visible) | 342,288 | 269,526 | 275,228 |
| One emoji (`xn--qg8h`, 8 bytes, 1 visible) | 350,257 | 277,509 | 283,200 |
| Longest emoji (`xn--1-2sn79w2xa4388nla07qpdx1dncvem88f85a00gzshxprzhai6gta8d13c`, 63 bytes, 19 visible) | 561,277 | 488,514 | 494,216 |

MegaETH prices storage writes differently from local EVM; re-measure `claimFreeName` on MegaETH testnet (`6343`) before locking production `gasLimit`.

## Bytecode Size (MegaETH Ceilings)

- Runtime bytecode: `60,435` bytes (MegaETH ceiling `524,288` bytes, headroom `463,853` bytes).
- Complete initcode (creation `62,607` + 5-arg 3-checker constructor args `288`): `62,895` bytes (MegaETH ceiling `548,864` bytes, headroom `485,969` bytes).
