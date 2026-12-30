// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {NameLabel} from "./NameLabel.sol";
import {ISharedNameRegistryV5} from "./interfaces/ISharedNameRegistryV5.sol";
import {ISharedNameHighestBidAuctionV5} from "./interfaces/ISharedNameHighestBidAuctionV5.sol";

/// @notice Highest-bid `$USDm` auction seller for `SharedNameRegistryV5` without `IERC721Receiver`.
contract SharedNameHighestBidAuctionV5 is ReentrancyGuardTransient, ISharedNameHighestBidAuctionV5 {
    using SafeERC20 for IERC20;

    uint8 public constant MIN_PURCHASE_YEARS = 1;
    uint8 public constant MAX_PURCHASE_YEARS = 5;
    uint16 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant NOT_FOR_SALE = type(uint256).max;
    uint256 public constant MAX_SELL_PRICE = uint256(MAX_PURCHASE_YEARS) * uint256(type(uint128).max);
    bytes32 public constant ENTRANCE_LABEL_HASH = keccak256("club");
    uint64 public constant EXTENSION_WINDOW = 10 minutes;
    uint64 public constant MAX_EXTENSION = 24 hours;
    uint64 public constant SETTLE_WINDOW = 7 days;
    uint256 public constant REFUND_PUSH_GAS = 300_000;
    uint256 public constant REFUND_HELPER_GAS = 360_000;
    uint256 public constant REFUND_OUTER_RESERVE = 60_000;

    error InsufficientRefundGas();

    ISharedNameRegistryV5 public immutable override registry;
    IERC20 public immutable override paymentToken;
    uint256 public immutable override minBidIncrement;
    uint256 public override nextLotId;
    uint256 public override totalEscrowed;
    mapping(bytes32 => mapping(bytes32 => uint256)) public override activeLotId;
    mapping(address => uint256) public override pendingRefunds;
    mapping(uint256 => Lot) private _lots;

    constructor(ISharedNameRegistryV5 registry_) {
        if (address(registry_) == address(0) || address(registry_).code.length == 0) revert InvalidRegistry();
        address token_ = registry_.paymentToken();
        if (token_ == address(0) || token_.code.length == 0) revert InvalidPaymentToken();
        uint8 dec = IERC20Metadata(token_).decimals();
        if (dec > 18) revert InvalidPaymentToken();
        registry = registry_;
        paymentToken = IERC20(token_);
        minBidIncrement = 5 * (10 ** uint256(dec));
    }

    function getLot(uint256 lotId) external view override returns (Lot memory) {
        return _lots[lotId];
    }

    function createLot(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        uint256 startPrice,
        uint64 startTime,
        uint64 endTime,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps
    ) external override returns (uint256 lotId) {
        lotId = nextLotId + 1;
        Lot storage lot = _lots[lotId];
        _validateAndPin(namespaceId, label, maxRenewalPrice, maxRoyaltyBps, lot);
        if (
            years_ < MIN_PURCHASE_YEARS || years_ > MAX_PURCHASE_YEARS || startPrice == 0 || startPrice > MAX_SELL_PRICE
                || endTime <= startTime || endTime <= block.timestamp
                || endTime > type(uint64).max - MAX_EXTENSION - SETTLE_WINDOW || maxRoyaltyBps > BPS_DENOMINATOR
        ) revert InvalidParams();

        nextLotId = lotId;
        lot.label = label;
        (lot.namespaceId, lot.years_, lot.maxRoyaltyBps, lot.status) =
        (namespaceId, years_, maxRoyaltyBps, LotStatus.Active);
        (lot.startTime, lot.originalEndTime, lot.endTime, lot.hardEndTime) =
        (startTime, endTime, endTime, endTime + MAX_EXTENSION);
        (lot.startPrice, lot.maxRenewalPrice) = (startPrice, maxRenewalPrice);
        _finalizeLot(lotId, lot);
    }

    function bid(
        uint256 lotId,
        bytes32 expectedLotHash,
        address recipient,
        uint256 amount,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        uint256 deadline
    ) external override nonReentrant {
        Lot storage lot = _activeLot(lotId);
        if (lot.lotHash != expectedLotHash) revert LotMismatch(lot.lotHash, expectedLotHash);
        if (block.timestamp > deadline) revert DeadlinePassed();
        if (block.timestamp < lot.startTime || block.timestamp > lot.endTime) revert AuctionWindow();
        if (recipient == address(0) || recipient == address(this)) revert InvalidRecipient();
        if (msg.sender == lot.highestBidder) revert AlreadyHighestBidder();
        if (amount > MAX_SELL_PRICE) revert InvalidParams();
        {
            uint256 minBid = lot.bidCount == 0 ? lot.startPrice : lot.highestBid + minBidIncrement;
            if (amount < minBid) revert BidTooLow(amount, minBid);
            uint256 effRenewal = lot.maxRenewalPrice < maxRenewalPrice ? lot.maxRenewalPrice : maxRenewalPrice;
            uint16 effRoyalty = lot.maxRoyaltyBps < maxRoyaltyBps ? lot.maxRoyaltyBps : maxRoyaltyBps;
            _verifyLotLive(lot, effRenewal, effRoyalty);
            lot.winnerMaxRenewalPrice = effRenewal;
            lot.winnerMaxRoyaltyBps = effRoyalty;
        }
        {
            uint256 balBefore = paymentToken.balanceOf(address(this));
            paymentToken.safeTransferFrom(msg.sender, address(this), amount);
            if (paymentToken.balanceOf(address(this)) != balBefore + amount) revert UnexpectedDeposit();
            totalEscrowed += amount;
        }
        address prevBidder = lot.highestBidder;
        uint256 prevBid = lot.highestBid;
        (lot.highestBidder, lot.highestRecipient, lot.highestBid) = (msg.sender, recipient, amount);
        lot.bidCount += 1;
        uint64 newEnd = lot.endTime;
        uint64 extended = uint64(block.timestamp) + EXTENSION_WINDOW;
        if (extended > newEnd) lot.endTime = newEnd = extended < lot.hardEndTime ? extended : lot.hardEndTime;
        emit BidPlaced(lotId, msg.sender, amount, newEnd);
        if (prevBidder != address(0)) _creditAndTryRefund(lotId, prevBidder, prevBid);
    }

    function claimRefund(address to) external override nonReentrant returns (uint256 amount) {
        if (to == address(0) || to == address(this)) revert InvalidRecipient();
        amount = pendingRefunds[msg.sender];
        if (amount == 0) revert NoRefundAvailable();
        pendingRefunds[msg.sender] = 0;
        totalEscrowed -= amount;
        paymentToken.safeTransfer(to, amount);
        emit RefundClaimed(msg.sender, to, amount);
    }

    function cancelLot(uint256 lotId, bytes32 expectedLotHash) external override {
        Lot storage lot = _activeLot(lotId);
        address op = registry.saleConfig(lot.namespaceId).operator;
        if (op == address(0) || msg.sender != op) revert Unauthorized();
        if (lot.lotHash != expectedLotHash) revert LotMismatch(lot.lotHash, expectedLotHash);
        if (lot.bidCount != 0) revert BidsAlreadyPlaced();
        _closeSlot(lotId, lot, LotStatus.Cancelled);
        emit LotCancelled(lotId, msg.sender, false);
    }

    function expireLot(uint256 lotId) external override {
        Lot storage lot = _activeLot(lotId);
        if (block.timestamp <= lot.endTime) revert AuctionWindow();
        if (lot.bidCount != 0) revert BidsAlreadyPlaced();
        _closeSlot(lotId, lot, LotStatus.Cancelled);
        emit LotCancelled(lotId, msg.sender, true);
    }

    function refundInvalidated(uint256 lotId) external override nonReentrant {
        Lot storage lot = _activeLot(lotId);
        ISharedNameRegistryV5.Authority memory a = registry.authority(lot.namespaceId);
        bool inv = !a.opened || a.bindingRevision != lot.bindingRevision || a.authorizationHash != lot.authorizationHash
            || registry.successor(lot.namespaceId).active != address(0);
        if (!inv) {
            (, uint64 gen,) = registry.currentToken(lot.namespaceId, lot.label);
            inv = gen == type(uint64).max || gen + 1 != lot.expectedGeneration;
        }
        if (!inv) revert LotNotInvalidated();
        _closeSlot(lotId, lot, LotStatus.Refunded);
        emit LotRefunded(lotId, lot.highestBidder, lot.highestBid, true);
        if (lot.highestBid != 0) _creditAndTryRefund(lotId, lot.highestBidder, lot.highestBid);
    }

    function settle(uint256 lotId) external override nonReentrant returns (uint256) {
        return _settle(lotId, _lots[lotId].highestRecipient);
    }

    function settleTo(uint256 lotId, address recipient) external override nonReentrant returns (uint256) {
        if (msg.sender != _lots[lotId].highestBidder) revert Unauthorized();
        return _settle(lotId, recipient);
    }

    function refundExpired(uint256 lotId) external override nonReentrant {
        Lot storage lot = _expiredBidLot(lotId);
        _closeSlot(lotId, lot, LotStatus.Refunded);
        emit LotRefunded(lotId, lot.highestBidder, lot.highestBid, false);
        _creditAndTryRefund(lotId, lot.highestBidder, lot.highestBid);
    }

    function refundExpiredTo(uint256 lotId, address to) external override nonReentrant returns (uint256 amount) {
        Lot storage lot = _expiredBidLot(lotId);
        if (msg.sender != lot.highestBidder) revert Unauthorized();
        if (to == address(0) || to == address(this)) revert InvalidRecipient();
        _closeSlot(lotId, lot, LotStatus.Refunded);
        uint256 bidAmount = lot.highestBid;
        amount = pendingRefunds[msg.sender] + bidAmount;
        pendingRefunds[msg.sender] = 0;
        totalEscrowed -= amount;
        emit LotRefunded(lotId, msg.sender, bidAmount, false);
        paymentToken.safeTransfer(to, amount);
        emit RefundClaimed(msg.sender, to, amount);
    }

    function _activeLot(uint256 lotId) private view returns (Lot storage lot) {
        lot = _lots[lotId];
        if (lot.status != LotStatus.Active) revert LotNotActive();
    }

    function _expiredBidLot(uint256 lotId) private view returns (Lot storage lot) {
        lot = _activeLot(lotId);
        if (lot.bidCount == 0) revert NoBidsPlaced();
        if (block.timestamp <= lot.endTime + SETTLE_WINDOW) revert AuctionWindow();
    }

    function _closeSlot(uint256 lotId, Lot storage lot, LotStatus newStatus) private {
        lot.status = newStatus;
        if (activeLotId[lot.namespaceId][lot.labelHash] == lotId) delete activeLotId[lot.namespaceId][lot.labelHash];
    }

    function _settle(uint256 lotId, address target) private returns (uint256 tokenId) {
        Lot storage lot = _activeLot(lotId);
        if (lot.bidCount == 0) revert NoBidsPlaced();
        if (block.timestamp <= lot.endTime) revert AuctionWindow();
        uint64 deadline = lot.endTime + SETTLE_WINDOW;
        if (block.timestamp > deadline) revert SettlementWindowExpired(deadline);
        if (target == address(0) || target == address(this)) revert InvalidRecipient();
        _verifyLotLive(lot, lot.winnerMaxRenewalPrice, lot.winnerMaxRoyaltyBps);
        _closeSlot(lotId, lot, LotStatus.Settled);
        uint256 price = lot.highestBid;
        totalEscrowed -= price;
        paymentToken.forceApprove(address(registry), price);
        tokenId = registry.sell(lot.namespaceId, lot.label, lot.years_, target, price);
        paymentToken.forceApprove(address(registry), 0);
        emit LotSettled(lotId, tokenId, target, price);
    }

    function pushExactRefund(address to, uint256 amount) external {
        if (msg.sender != address(this)) revert Unauthorized();
        uint256 balBefore = paymentToken.balanceOf(address(this));
        if (balBefore < amount) revert();
        (bool ok, bytes memory ret) =
            address(paymentToken).call{gas: REFUND_PUSH_GAS}(abi.encodeCall(IERC20.transfer, (to, amount)));
        if (!ok) revert();
        if (ret.length != 0 && (ret.length != 32 || abi.decode(ret, (uint256)) != 1)) revert();
        if (paymentToken.balanceOf(address(this)) != balBefore - amount) revert();
    }

    function _creditAndTryRefund(uint256 lotId, address to, uint256 amount) private {
        pendingRefunds[to] += amount;
        if (gasleft() < REFUND_HELPER_GAS + REFUND_OUTER_RESERVE) revert InsufficientRefundGas();
        (bool ok,) = address(this).call{gas: REFUND_HELPER_GAS}(abi.encodeCall(this.pushExactRefund, (to, amount)));
        if (ok) {
            pendingRefunds[to] -= amount;
            totalEscrowed -= amount;
            emit RefundPaid(lotId, to, amount);
        } else {
            emit RefundCredited(lotId, to, amount);
        }
    }

    function _validateAndPin(
        bytes32 namespaceId,
        string calldata label,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        Lot storage lot
    ) private {
        address op = registry.saleConfig(namespaceId).operator;
        if (op == address(0) || msg.sender != op) revert Unauthorized();
        bytes32 labelHash = keccak256(bytes(label));
        if (NameLabel.visibleLength(bytes(label)) == 0 || labelHash == ENTRANCE_LABEL_HASH) revert InvalidParams();
        uint256 existingId = activeLotId[namespaceId][labelHash];
        if (existingId != 0) revert LotAlreadyActive(existingId);
        lot.labelHash = labelHash;
        (lot.bindingRevision, lot.authorizationHash, lot.expectedGeneration) =
            _verifyLiveConditions(namespaceId, label, maxRenewalPrice, maxRoyaltyBps);
    }

    function _finalizeLot(uint256 lotId, Lot storage lot) private {
        bytes memory p1 = abi.encode(
            address(this),
            block.chainid,
            lotId,
            lot.namespaceId,
            lot.labelHash,
            lot.years_,
            lot.startPrice,
            minBidIncrement,
            lot.startTime,
            lot.originalEndTime
        );
        bytes memory p2 = abi.encode(
            EXTENSION_WINDOW,
            lot.hardEndTime,
            SETTLE_WINDOW,
            lot.maxRenewalPrice,
            lot.maxRoyaltyBps,
            lot.bindingRevision,
            lot.authorizationHash,
            lot.expectedGeneration
        );
        lot.lotHash = keccak256(bytes.concat(p1, p2));
        activeLotId[lot.namespaceId][lot.labelHash] = lotId;
        emit LotCreated(lotId, lot.namespaceId, lot.labelHash, lot.lotHash);
    }

    function _verifyLotLive(Lot storage lot, uint256 maxRenewal, uint16 maxRoyalty) private view {
        (uint64 rev, bytes32 authHash, uint64 nextGen) =
            _verifyLiveConditions(lot.namespaceId, lot.label, maxRenewal, maxRoyalty);
        if (rev != lot.bindingRevision || authHash != lot.authorizationHash || nextGen != lot.expectedGeneration) {
            revert LotInvalidated();
        }
    }

    function _verifyLiveConditions(bytes32 nsId, string memory label, uint256 maxRenewal, uint16 maxRoyalty)
        private
        view
        returns (uint64 rev, bytes32 authHash, uint64 nextGen)
    {
        {
            ISharedNameRegistryV5.Authority memory a = registry.authority(nsId);
            if (registry.successor(nsId).active != address(0)) revert NamespaceMoved();
            if (!a.opened || !a.issuanceEnabled || a.paused || block.timestamp >= a.validUntil) {
                revert AuthorityUnavailable();
            }
            (rev, authHash) = (a.bindingRevision, a.authorizationHash);
        }
        {
            ISharedNameRegistryV5.SaleConfig memory sc = registry.saleConfig(nsId);
            if (!sc.salesEnabled) revert SalesDisabled();
            if (sc.royaltyBps > maxRoyalty) revert CapExceeded();
        }
        if (!registry.isSeller(nsId, address(this))) revert SellerNotApproved();
        if (registry.reservedFor(nsId, label) != address(this)) revert NotReservedForAuction();
        {
            (uint256 primaryPrice, uint256 renewal) = registry.priceOf(nsId, label);
            if (primaryPrice != NOT_FOR_SALE) revert LabelNotLockedForAuction();
            if (renewal > maxRenewal) revert CapExceeded();
        }
        (, uint64 gen, ISharedNameRegistryV5.Status st) = registry.currentToken(nsId, label);
        if (
            gen == type(uint64).max
                || (st != ISharedNameRegistryV5.Status.Unknown && st != ISharedNameRegistryV5.Status.Released)
        ) revert LabelNotAvailable();
        nextGen = gen + 1;
    }
}
