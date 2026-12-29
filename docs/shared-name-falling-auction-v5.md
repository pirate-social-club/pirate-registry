# Shared Name Falling Auction V5

`SharedNameFallingAuctionV5` (`src/SharedNameFallingAuctionV5.sol`) is a zero-custody falling-price `$USDm` auction seller for `SharedNameRegistryV5`. It settles purchases atomically through `SharedNameRegistryV5.sell` without modifying the registry contract, holding user funds, or accepting ERC-721 tokens.

## Security Model

- Zero custody of funds: `buy` pulls the exact falling price from `msg.sender` via `SafeERC20.safeTransferFrom`, grants `registry` an exact `forceApprove`, invokes `registry.sell`, and resets allowance to `0`. Any failure (including an ERC-721 rejecting recipient) reverts the entire transaction atomically, leaving zero residual balance or allowance in the auction contract.
- Zero custody of names: the contract does not implement `IERC721Receiver` and explicitly rejects `recipient == address(this)`, so no name token can ever become stuck inside the auction contract.
- Registry lock enforcement: every lot requires the auction contract to be an approved seller (`isSeller`), namespace sales and authority to be open without an active successor, the label to be reserved to the auction contract (`reservedFor == address(this)`), the label's primary price to be `NOT_FOR_SALE` (`type(uint256).max`) so direct `register` cannot bypass the auction, and the label to be available (`Status.Unknown` or `Status.Released`).
- Post-listing buyer protection: `buy` re-verifies all live registry conditions and enforces both the lot-level and buyer-supplied caps on `annualRenewalPrice` and `royaltyBps`, plus `maxPrice` and `deadline`. If an operator raises renewals or royalties above either cap, disables sales, revokes the seller, clears the reservation, lifts `NOT_FOR_SALE`, or gifts the name, settlement reverts cleanly before any token transfer.
- Quota and entrance protection: `floorPrice` must be strictly positive (`> 0`) and `startPrice <= 5 * type(uint128).max` (`MAX_SELL_PRICE`), ensuring auction sales never hit `price == 0` and never consume free claim quota. The community entrance label `"club"` is unconditionally rejected.

## Lifecycle

1. Namespace setup by the live operator on `SharedNameRegistryV5`:
   - Approve the auction contract with `setSeller(namespaceId, auction, true)`.
   - Lock the label with `NOT_FOR_SALE` (`setPremiumPrices` or a closed length tier) and reserve it to the auction contract (`setReservations`).
   - Ensure `salesEnabled` is `true` and namespace authority is fresh.
2. Lot creation (`createLot`):
   - Callable only by the namespace's current live operator (`registry.saleConfig(namespaceId).operator`).
   - Validates canonical label syntax via `NameLabel.visibleLength`, term bounds (`1..5` years), positive price range (`0 < floorPrice <= startPrice <= MAX_SELL_PRICE`), schedule (`endTime > startTime` and `endTime > block.timestamp`), `maxRoyaltyBps <= 10_000`, and no existing active lot for `(namespaceId, keccak256(bytes(label)))`.
   - Emits `LotCreated`.
3. Price curve (`currentPrice`):
   - Active on the closed interval `[startTime, endTime]`.
   - Reverts `AuctionNotStarted` before `startTime` and `AuctionEnded` after `endTime`.
   - Linear decay via `Math.mulDiv(startPrice - floorPrice, timestamp - startTime, endTime - startTime)`, returning exact `startPrice` at `startTime`, exact `floorPrice` at `endTime`, and a monotonically non-increasing price throughout.
4. Settlement (`buy`):
   - Any buyer calls `buy(lotId, recipient, maxPrice, maxRenewalPrice, maxRoyaltyBps, deadline)`.
   - Updates lot state to `Settled` and clears `activeLotId` before external calls (CEI).
   - Revenue splits on `SharedNameRegistryV5` according to the namespace's `pirateFeeBps` (for example 90% community payee / 10% platform at `1000` bps), and `LotSettled` emits `buyer = msg.sender` alongside `recipient` for accurate indexer attribution.
5. Cancellation and expiry (`cancelLot`, `expireLot`):
   - `cancelLot(lotId)` is callable by the namespace's current operator while the lot is active, emitting `LotCancelled(lotId, msg.sender, false)`.
   - `expireLot(lotId)` is permissionless once `block.timestamp > endTime`, emitting `LotCancelled(lotId, msg.sender, true)` and clearing `activeLotId` so the label is never permanently wedged and can be relisted.
