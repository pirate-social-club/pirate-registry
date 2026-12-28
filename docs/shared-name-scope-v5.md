# Shared Name Registry V5 Specification

`SharedNameRegistryV5` is the immutable mainnet-target version of the shared multi-TLD ERC-721 names registry on MegaETH (chain IDs `4326`, `6343`, and local `31337`). It builds directly on `SharedNameRegistryV4` with minimal diff while keeping all V2, V3, and V4 files untouched and pinned.

## Delta from V4

1. On-chain visible character counting (`src/NameLabel.sol`, `visibleLength(label)`):
   - Plain names follow the canonical lowercase ASCII LDH rule (1..63 bytes, no leading/trailing hyphen, no `--` at positions 3 and 4) and count their byte length.
   - `xn--` names are decoded on-chain per RFC 3492 and restricted to ASCII `a-z`, `0-9`, `-`, and emoji (requiring at least one emoji, counting optional skin-tone modifiers, two-letter regional flags, and keycap digits `0-9` + `U+20E3` as single visible characters, and enforcing hyphen rules on the decoded form). The refusal of `--` at positions 3 and 4 counts code points of the decoded name, matching UTS 46. Invalid labels return `0`.
   - `visibleLength` is decoded once per call via `SharedNameKeysV5.nameKeyAndVisibleLength` and used everywhere V4 used byte length (`claimFreeName`, `register`, `priceOf`, `quote`, `quotePaid`, `_validateClaim`). Storage keys and token IDs remain hashed from the ASCII label using the same three domain constants so plain names keep identical IDs.
   - Public `register` stays open without any signature.
2. Multi-script and emoji TLDs (`src/SharedNameKeysV5.sol`, `NameLabel.isValidTld`):
   - Any `xn--` TLD up to 63 characters (in any script) is accepted because TLD ownership is proved on Handshake; all other `--` at positions 3 and 4 remain refused.
3. Self-contained on-chain metadata (`src/SharedNameMetadataV5.sol`):
   - Renders the 390x390 SVG card with restored `U+FE0F` emoji colour presentation (non-emoji `xn--` TLDs render in ASCII address form), dynamic monospace font sizing (1 unit per ASCII character, 2 units per emoji), and `#8B9095` / `#CBA748` Active/Expired status header.
   - JSON title is the full display name, description is `<fullName> on Handshake.`, and attributes are `TLD`, `Length` (visible characters), `Status`, and `Expires`.
4. Brand-neutral collection and EIP-712 domain:
   - Collection name `Community Names`, symbol `NAMES`, EIP-712 domain name `Community Names`, version `5`.
5. Delegated sale door (`setSeller`, `isSeller`, `sell`):
   - `setSeller(namespaceId, seller, allowed)` is operator-only and scoped under `_overrideEpochs[namespaceId]`, so retiring operator policy via `setNamespaceOperator(..., true)` immediately invalidates old sellers.
   - `sell(namespaceId, label, years_, recipient, price)` allows an operator-approved seller (for auctions or alternate-currency stores) to mint an unregistered or Released name while sales are enabled and authority is open, never touching active or grace names. Held names require reservation for `recipient` or `msg.sender`; per-label `NOT_FOR_SALE` names require reservation for `msg.sender`; length-closed names are allowed. Any finite price in the registry (including `sell(..., price)`, length tiers, and per-label prices) is at most `type(uint128).max`. Positive `price` is paid by the seller and split via `pirateFeeBps`; `price == 0` performs no token transfer and counts against the namespace `totalClaimLimit`. Renewal price locks and `NameRegistered` emits with `price` as both `primaryPrice` and `cost`.
6. Authority lifetime ceiling:
   - `MAX_AUTHORITY_LIFETIME` is raised from 30 days to `730 days` (matching Handshake's 2-year renewal period), while per-TLD `maxAuthorityLifetime` still allows shorter caps such as 30 days.
7. Per-length and per-name renewal prices:
   - Length tiers (`PriceTier { primaryPrice, annualRenewalPrice }`, up to `MAX_LENGTH_TIERS = 10`) and per-label overrides (`LabelPrice { label, primaryPrice, annualRenewalPrice }`) store and set first-year and annual renewal prices as pairs; `SaleConfig.annualRenewalPrice`, `setAnnualRenewalPrice`, `AnnualRenewalPriceSet`, and one-amount `setPrice` are removed.
   - One internal lookup (`_pricePairFor`) serves `claimFreeName`, `register`, `sell`, `priceOf`, `quote`, and `quotePaid`, decoding the label once per call. Renewal prices allow `0..type(uint128).max` in any order and are validated before the `NOT_FOR_SALE` primary skip; existing tokens stay locked to the renewal rate recorded at issuance until released.
   - `registerNamespace` seeds tier 0 to `(NOT_FOR_SALE, initialAnnualRenewalPrice_)`. `setNamespaceOperator` resets tiers to `(NOT_FOR_SALE, newAnnualRenewalPrice)` and advances `_overrideEpochs` when `retireOperatorPolicy` is true, and keeps the full price book (requiring `newAnnualRenewalPrice == 0`) when false. `quotePaid` computes `totalCost` only when `primaryPrice` is finite and strictly positive.

## Measured Local EVM Gas Table (solc 0.8.30, optimizer 200 runs, steady state)

Measured in `test/shared/SharedNameV5Features.t.sol:testGasTableV5` (warm namespace counters and payee slots, fresh label per call):

| Label | `claimFreeName` | `register` | `sell` |
| --- | --- | --- | --- |
| Plain (`nightowl`, 8 bytes, 8 visible) | 336,846 | 266,388 | 272,362 |
| One emoji (`xn--qg8h`, 8 bytes, 1 visible) | 344,822 | 274,372 | 280,335 |
| Longest emoji (`xn--1-2sn79w2xa4388nla07qpdx1dncvem88f85a00gzshxprzhai6gta8d13c`, 63 bytes, 19 visible) | 555,838 | 485,376 | 491,350 |

MegaETH prices storage writes differently from local EVM; re-measure `claimFreeName` on MegaETH testnet (`6343`) before locking production `gasLimit`.

## Bytecode Size (MegaETH Ceilings)

- Runtime bytecode: `49,386` bytes (MegaETH ceiling `524,288` bytes, headroom `474,902` bytes).
- Complete initcode (creation + 3 constructor args): `50,981` bytes (MegaETH ceiling `548,864` bytes, headroom `497,883` bytes).
