# Shared Name Highest-Bid Auction V5

`SharedNameHighestBidAuctionV5` (`src/SharedNameHighestBidAuctionV5.sol`) is a standalone highest-bid `$USDm` auction seller for `SharedNameRegistryV5`. It settles winning bids through `SharedNameRegistryV5.sell` without modifying the registry contract, without fees, without an owner or admin, without pause or upgradeability, and without implementing `IERC721Receiver`.

## Constants and Immutables

- `registry`: immutable `ISharedNameRegistryV5` verified as a non-zero contract in the constructor.
- `paymentToken`: immutable `IERC20` read from `registry.paymentToken()` and verified as a non-zero contract.
- `minBidIncrement`: immutable `5 * (10 ** IERC20Metadata(paymentToken).decimals())` (`decimals <= 18`, reverting `InvalidPaymentToken` otherwise). This yields `+5 USDm` on both 6-decimal mocks (`5_000_000`) and 18-decimal `$USDm` (`5e18`).
- `MIN_PURCHASE_YEARS = 1`, `MAX_PURCHASE_YEARS = 5`, `BPS_DENOMINATOR = 10_000`, `NOT_FOR_SALE = type(uint256).max`, `MAX_SELL_PRICE = 5 * type(uint128).max`, `ENTRANCE_LABEL_HASH = keccak256("club")`.
- `EXTENSION_WINDOW = 10 minutes`, `MAX_EXTENSION = 24 hours`, `SETTLE_WINDOW = 7 days`, `REFUND_PUSH_GAS = 300_000`, `REFUND_HELPER_GAS = 360_000`, `REFUND_OUTER_RESERVE = 60_000`.

## Security Model

- Exact deposit conservation: `bid` measures `paymentToken.balanceOf(address(this))` before and after `safeTransferFrom(msg.sender, address(this), amount)` and reverts `UnexpectedDeposit` unless the balance increases by exact `amount` (rejecting fee-on-transfer or under-delivering tokens). `totalEscrowed` tracks all live obligations so `paymentToken.balanceOf(address(this)) >= totalEscrowed == sum(active lot.highestBid) + sum(pendingRefunds[addr])` holds at every step.
- Credit-first outbid refund and independent pull withdrawal: when a bidder is outbid (or a lot is refunded via `refundInvalidated` / `refundExpired`), the contract credits `pendingRefunds[prevBidder] += prevBid` first, requires `gasleft() >= REFUND_HELPER_GAS + REFUND_OUTER_RESERVE` (reverting `InsufficientRefundGas` on underfunded calls), and dispatches an isolated self-only call `this.pushExactRefund(prevBidder, prevBid)` with `gas: REFUND_HELPER_GAS`. Inside `pushExactRefund`, `paymentToken.transfer(to, amount)` is called with `gas: REFUND_PUSH_GAS` and verified to return empty data or a 32-byte `uint256(1)` while reducing the auction's token balance by exact `amount`; any revert, out-of-gas, `false`, short non-empty return, non-boolean 32-byte return, or wrong balance delta reverts only `pushExactRefund`, rolling back any token debit atomically. On helper success, `pendingRefunds[prevBidder]` and `totalEscrowed` are decremented and `RefundPaid` is emitted; on helper failure, the full credit stays backed in `pendingRefunds[prevBidder]`, `RefundCredited` is emitted, and the outer transaction still succeeds. `claimRefund(address to)` withdraws `pendingRefunds[msg.sender]` to any non-zero, non-self address completely independently of lot state, operator, or registry.
- Immutable `lotHash` with mutable `endTime`: `createLot` hashes `(address(this), block.chainid, lotId, namespaceId, labelHash, years_, startPrice, minBidIncrement, startTime, originalEndTime, EXTENSION_WINDOW, hardEndTime, SETTLE_WINDOW, maxRenewalPrice, maxRoyaltyBps, bindingRevision, authorizationHash, expectedGeneration)`. Because `lotHash` binds `originalEndTime` rather than the mutable `endTime`, anti-sniping extensions never invalidate concurrent bidders' `expectedLotHash`, while chain rollbacks or ID reuse still revert `LotMismatch`.
- No `try/catch` around `registry.sell`: settlement verifies every live V5 precondition and calls `registry.sell` unconditionally after setting an exact `forceApprove`, then resets allowance to `0`. An out-of-gas caller or refusing ERC-721 recipient cannot force an early refund; escrow stays intact for retry or winner redirection via `settleTo`.
- Zero custody of names: the contract does not implement `IERC721Receiver` and rejects `recipient == address(0)` and `recipient == address(this)`. All state-changing escrow entry points are guarded by `ReentrancyGuardTransient`.

## Lifecycle

1. Lot creation (`createLot`):
   - Callable only by the namespace's current live operator (`registry.saleConfig(namespaceId).operator`).
   - Enforces the same live V5 preconditions as `SharedNameFallingAuctionV5`: open, unpaused, unexpired authority with issuance enabled, no active successor, `salesEnabled`, approved seller (`isSeller`), label reserved to the auction contract (`reservedFor == address(this)`), primary price locked at `NOT_FOR_SALE`, renewal and royalty within lot caps, canonical non-entrance label, and label available (`Status.Unknown` or `Status.Released`).
   - Validates `years_` in `[1, 5]`, `0 < startPrice <= MAX_SELL_PRICE`, `endTime > startTime`, `endTime > block.timestamp`, `endTime <= type(uint64).max - MAX_EXTENSION - SETTLE_WINDOW`, and `maxRoyaltyBps <= 10_000`.
   - Sets `originalEndTime = endTime`, `endTime = endTime`, `hardEndTime = endTime + MAX_EXTENSION`, pins `bindingRevision`, `authorizationHash`, and `expectedGeneration`, computes `lotHash`, records `activeLotId`, and emits `LotCreated`.
2. Bidding (`bid`):
   - Verifies active lot, `expectedLotHash`, `deadline`, `[startTime, endTime]`, valid `recipient`, `msg.sender != highestBidder` (`AlreadyHighestBidder`), `amount <= MAX_SELL_PRICE`, minimum bid (`startPrice` for the first bid or `highestBid + minBidIncrement` thereafter), and all live V5 preconditions under `min(lot cap, bidder cap)`.
   - Pulls exact `amount`, updates winner state and tighter winner caps, extends `endTime` to `min(block.timestamp + EXTENSION_WINDOW, hardEndTime)` if within the last 10 minutes, emits `BidPlaced`, and executes credit-first refund for the previous highest bidder.
3. Empty-lot close (`cancelLot`, `expireLot`):
   - `cancelLot(lotId, expectedLotHash)` is operator-only while `bidCount == 0` (reverts `BidsAlreadyPlaced` once any bid exists).
   - `expireLot(lotId)` is permissionless once `block.timestamp > endTime` and `bidCount == 0`.
4. Immediate invalidation refund (`refundInvalidated`):
   - Permissionless (before or after `endTime`) only on irreversible V5 changes: namespace not opened, `bindingRevision` changed (including checker-attested `pauseNamespace` and `rebindNamespace`), `authorizationHash` changed, `nextGeneration` changed, or `successor.active != address(0)`.
   - Reverts `LotNotInvalidated` on switchable states (`setNamespaceIssuance(false)`, `salesEnabled = false`, seller revocation, reservation or price edits) and routine refreshes so operators cannot cancel a bid auction mid-flight.
5. Bounded 7-day settlement window (`settle`, `settleTo`):
   - Active on `(endTime, endTime + SETTLE_WINDOW]` when `bidCount > 0`.
   - `settle(lotId)` is permissionless and delivers to `highestRecipient`; `settleTo(lotId, recipient)` is winner-only (`msg.sender == highestBidder`) so a smart-wallet winner can redirect delivery if `highestRecipient` refuses ERC-721 safe mints.
   - Any failing live V5 precondition or cap check reverts, keeping escrow intact for retry until `endTime + SETTLE_WINDOW`.
   - An operator who declines to deliver a winning bid (for example by leaving sales disabled through the 7-day settlement window, or by unreserving and issuing the label elsewhere) triggers a full 100% refund to the winning bidder; winning an auction guarantees either name delivery or a full refund.
6. Post-window timeout refund (`refundExpired`, `refundExpiredTo`):
   - Active strictly after `endTime + SETTLE_WINDOW` when `bidCount > 0`. Makes zero calls to `registry`.
   - `refundExpired(lotId)` is permissionless, closes the lot as `Refunded`, clears `activeLotId`, and runs credit-first push refund to `highestBidder`.
   - `refundExpiredTo(lotId, to)` is winner-only, closes the lot as `Refunded`, clears `activeLotId`, and transfers `pendingRefunds[msg.sender] + highestBid` directly to `to` in one transaction.
