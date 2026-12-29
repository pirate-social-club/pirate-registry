// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {NameLabel} from "./NameLabel.sol";
import {ISharedNameRegistryV5} from "./interfaces/ISharedNameRegistryV5.sol";
import {ISharedNameFallingAuctionV5} from "./interfaces/ISharedNameFallingAuctionV5.sol";

/// @notice Zero-custody falling-price `$USDm` auction seller for `SharedNameRegistryV5`.
/// Intentionally does not implement `IERC721Receiver` so ERC-721 names can never
/// become trapped in this contract. Never retains payment tokens across settlements.
contract SharedNameFallingAuctionV5 is ReentrancyGuardTransient, ISharedNameFallingAuctionV5 {
    using SafeERC20 for IERC20;

    uint8 public constant MIN_PURCHASE_YEARS = 1;
    uint8 public constant MAX_PURCHASE_YEARS = 5;
    uint16 public constant BPS_DENOMINATOR = 10_000;
    uint256 public constant NOT_FOR_SALE = type(uint256).max;
    uint256 public constant MAX_SELL_PRICE = uint256(MAX_PURCHASE_YEARS) * uint256(type(uint128).max);
    bytes32 public constant ENTRANCE_LABEL_HASH = keccak256("club");

    ISharedNameRegistryV5 public immutable override registry;
    IERC20 public immutable override paymentToken;

    uint256 public override nextLotId;
    mapping(bytes32 => mapping(bytes32 => uint256)) public override activeLotId;
    mapping(uint256 => Lot) private _lots;

    struct LiveSnapshot {
        uint256 annualRenewalPrice;
        uint16 royaltyBps;
        uint64 bindingRevision;
        bytes32 authorizationHash;
        uint64 nextGeneration;
    }

    constructor(ISharedNameRegistryV5 registry_) {
        if (address(registry_) == address(0) || address(registry_).code.length == 0) {
            revert InvalidRegistry();
        }
        address token_ = registry_.paymentToken();
        if (token_ == address(0) || token_.code.length == 0) {
            revert InvalidPaymentToken();
        }
        registry = registry_;
        paymentToken = IERC20(token_);
    }

    function getLot(uint256 lotId) external view override returns (Lot memory) {
        return _lots[lotId];
    }

    function lotHash(uint256 lotId) external view override returns (bytes32) {
        Lot storage lot = _lots[lotId];
        if (lot.status == LotStatus.None) revert LotNotFound();
        return lot.lotHash;
    }

    function currentPrice(uint256 lotId) public view override returns (uint256) {
        Lot storage lot = _lots[lotId];
        if (lot.status == LotStatus.None) revert LotNotFound();
        if (lot.status != LotStatus.Active) revert LotNotActive();
        return _priceAt(lot, block.timestamp);
    }

    function createLot(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        uint256 startPrice,
        uint256 floorPrice,
        uint64 startTime,
        uint64 endTime,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps
    ) external override returns (uint256 lotId) {
        lotId = nextLotId + 1;
        Lot storage lot = _lots[lotId];
        _validateAndPin(namespaceId, label, maxRenewalPrice, maxRoyaltyBps, lot);

        if (years_ < MIN_PURCHASE_YEARS || years_ > MAX_PURCHASE_YEARS) revert InvalidYears();
        if (floorPrice == 0 || startPrice < floorPrice || startPrice > MAX_SELL_PRICE) revert InvalidPriceRange();
        if (endTime <= startTime || endTime <= block.timestamp) revert InvalidSchedule();
        if (maxRoyaltyBps > BPS_DENOMINATOR) revert InvalidRoyaltyCap();

        nextLotId = lotId;
        lot.namespaceId = namespaceId;
        lot.label = label;
        lot.years_ = years_;
        lot.maxRoyaltyBps = maxRoyaltyBps;
        lot.startTime = startTime;
        lot.endTime = endTime;
        lot.status = LotStatus.Active;
        lot.startPrice = startPrice;
        lot.floorPrice = floorPrice;
        lot.maxRenewalPrice = maxRenewalPrice;

        _finalizeLot(lotId, lot, msg.sender);
    }

    function cancelLot(uint256 lotId, bytes32 expectedLotHash) external override {
        Lot storage lot = _lots[lotId];
        if (lot.status == LotStatus.None) revert LotNotFound();
        if (lot.status != LotStatus.Active) revert LotNotActive();

        ISharedNameRegistryV5.SaleConfig memory sc = registry.saleConfig(lot.namespaceId);
        if (sc.operator == address(0) || msg.sender != sc.operator) revert Unauthorized();
        if (lot.lotHash != expectedLotHash) revert LotMismatch(lot.lotHash, expectedLotHash);

        lot.status = LotStatus.Cancelled;
        if (activeLotId[lot.namespaceId][lot.labelHash] == lotId) {
            delete activeLotId[lot.namespaceId][lot.labelHash];
        }

        emit LotCancelled(lotId, msg.sender, false);
    }

    function expireLot(uint256 lotId) external override {
        Lot storage lot = _lots[lotId];
        if (lot.status == LotStatus.None) revert LotNotFound();
        if (lot.status != LotStatus.Active) revert LotNotActive();
        if (block.timestamp <= lot.endTime) revert AuctionNotEnded(lot.endTime);

        lot.status = LotStatus.Cancelled;
        if (activeLotId[lot.namespaceId][lot.labelHash] == lotId) {
            delete activeLotId[lot.namespaceId][lot.labelHash];
        }

        emit LotCancelled(lotId, msg.sender, true);
    }

    function buy(
        uint256 lotId,
        bytes32 expectedLotHash,
        address recipient,
        uint256 maxPrice,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        uint256 deadline
    ) external override nonReentrant returns (uint256 tokenId) {
        Lot storage lot = _lots[lotId];
        if (lot.status == LotStatus.None) revert LotNotFound();
        if (lot.status != LotStatus.Active) revert LotNotActive();
        if (lot.lotHash != expectedLotHash) revert LotMismatch(lot.lotHash, expectedLotHash);

        if (block.timestamp > deadline) revert DeadlinePassed();
        if (recipient == address(0) || recipient == address(this)) revert InvalidRecipient();

        uint256 price = _priceAt(lot, block.timestamp);
        if (price == 0) revert InvalidPriceRange();
        if (price > maxPrice) revert PriceAboveMax(price, maxPrice);

        LiveSnapshot memory snap;
        {
            uint256 effectiveMaxRenewal = lot.maxRenewalPrice < maxRenewalPrice ? lot.maxRenewalPrice : maxRenewalPrice;
            uint16 effectiveMaxRoyalty = lot.maxRoyaltyBps < maxRoyaltyBps ? lot.maxRoyaltyBps : maxRoyaltyBps;
            ISharedNameRegistryV5.SaleConfig memory sc = registry.saleConfig(lot.namespaceId);
            snap = _verifyLiveConditions(lot.namespaceId, lot.label, sc, effectiveMaxRenewal, effectiveMaxRoyalty);
        }

        if (snap.bindingRevision != lot.bindingRevision || snap.authorizationHash != lot.authorizationHash) {
            revert BindingChanged(snap.bindingRevision, snap.authorizationHash);
        }
        if (snap.nextGeneration != lot.expectedGeneration) {
            revert GenerationChanged(snap.nextGeneration, lot.expectedGeneration);
        }

        lot.status = LotStatus.Settled;
        if (activeLotId[lot.namespaceId][lot.labelHash] == lotId) {
            delete activeLotId[lot.namespaceId][lot.labelHash];
        }

        paymentToken.safeTransferFrom(msg.sender, address(this), price);
        paymentToken.forceApprove(address(registry), price);
        tokenId = registry.sell(lot.namespaceId, lot.label, lot.years_, recipient, price);
        paymentToken.forceApprove(address(registry), 0);

        emit LotSettled(
            lotId,
            lot.namespaceId,
            lot.labelHash,
            tokenId,
            msg.sender,
            recipient,
            price,
            lot.years_,
            snap.annualRenewalPrice,
            snap.royaltyBps
        );
    }

    function _validateAndPin(
        bytes32 namespaceId,
        string calldata label,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        Lot storage lot
    ) private {
        ISharedNameRegistryV5.SaleConfig memory sc = registry.saleConfig(namespaceId);
        if (sc.operator == address(0) || msg.sender != sc.operator) revert Unauthorized();

        if (NameLabel.visibleLength(bytes(label)) == 0) revert InvalidLabel();
        bytes32 labelHash = keccak256(bytes(label));
        if (labelHash == ENTRANCE_LABEL_HASH) revert EntranceLabelForbidden();

        uint256 existingId = activeLotId[namespaceId][labelHash];
        if (existingId != 0) revert LotAlreadyActive(existingId);

        LiveSnapshot memory snap = _verifyLiveConditions(namespaceId, label, sc, maxRenewalPrice, maxRoyaltyBps);
        lot.labelHash = labelHash;
        lot.bindingRevision = snap.bindingRevision;
        lot.expectedGeneration = snap.nextGeneration;
        lot.authorizationHash = snap.authorizationHash;
    }

    function _finalizeLot(uint256 lotId, Lot storage lot, address operator) private {
        lot.lotHash = _computeLotHash(lotId, lot);
        activeLotId[lot.namespaceId][lot.labelHash] = lotId;
        _emitLotCreated(lotId, lot, operator);
    }

    function _computeLotHash(uint256 lotId, Lot storage lot) private view returns (bytes32) {
        bytes memory part1 = abi.encode(
            address(this),
            block.chainid,
            lotId,
            lot.namespaceId,
            lot.labelHash,
            lot.years_,
            lot.startPrice,
            lot.floorPrice
        );
        bytes memory part2 = abi.encode(
            lot.startTime,
            lot.endTime,
            lot.maxRenewalPrice,
            lot.maxRoyaltyBps,
            lot.bindingRevision,
            lot.authorizationHash,
            lot.expectedGeneration
        );
        return keccak256(bytes.concat(part1, part2));
    }

    function _emitLotCreated(uint256 lotId, Lot storage lot, address operator) private {
        emit LotCreated(
            lotId,
            lot.namespaceId,
            lot.labelHash,
            lot.lotHash,
            lot.label,
            lot.years_,
            lot.startPrice,
            lot.floorPrice,
            lot.startTime,
            lot.endTime,
            lot.maxRenewalPrice,
            lot.maxRoyaltyBps,
            operator
        );
    }

    function _priceAt(Lot storage lot, uint256 timestamp) private view returns (uint256) {
        uint64 startTime = lot.startTime;
        uint64 endTime = lot.endTime;
        if (timestamp < startTime) revert AuctionNotStarted(startTime);
        if (timestamp > endTime) revert AuctionEnded(endTime);

        uint256 startPrice = lot.startPrice;
        uint256 floorPrice = lot.floorPrice;
        if (startPrice == floorPrice || timestamp == startTime) return startPrice;
        if (timestamp == endTime) return floorPrice;

        uint256 drop = Math.mulDiv(startPrice - floorPrice, timestamp - startTime, endTime - startTime);
        return startPrice - drop;
    }

    function _verifyLiveConditions(
        bytes32 namespaceId,
        string memory label,
        ISharedNameRegistryV5.SaleConfig memory sc,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps
    ) private view returns (LiveSnapshot memory snap) {
        ISharedNameRegistryV5.Authority memory auth = registry.authority(namespaceId);
        address activeSuccessor = registry.successor(namespaceId).active;
        if (activeSuccessor != address(0)) revert NamespaceMoved(activeSuccessor);
        if (!auth.issuanceEnabled || auth.paused || block.timestamp >= auth.validUntil) {
            revert AuthorityUnavailable();
        }
        if (!sc.salesEnabled) revert SalesDisabled();
        if (!registry.isSeller(namespaceId, address(this))) revert SellerNotApproved();

        address claimant = registry.reservedFor(namespaceId, label);
        if (claimant != address(this)) revert NotReservedForAuction(claimant);

        uint256 primaryPrice;
        (primaryPrice, snap.annualRenewalPrice) = registry.priceOf(namespaceId, label);
        if (primaryPrice != NOT_FOR_SALE) revert LabelNotLockedForAuction(primaryPrice);
        if (snap.annualRenewalPrice > maxRenewalPrice) {
            revert RenewalPriceAboveMax(snap.annualRenewalPrice, maxRenewalPrice);
        }

        snap.royaltyBps = sc.royaltyBps;
        if (snap.royaltyBps > maxRoyaltyBps) {
            revert RoyaltyAboveMax(snap.royaltyBps, maxRoyaltyBps);
        }

        (, uint64 generation, ISharedNameRegistryV5.Status currentStatus) = registry.currentToken(namespaceId, label);
        if (
            generation == type(uint64).max
                || (currentStatus != ISharedNameRegistryV5.Status.Unknown
                    && currentStatus != ISharedNameRegistryV5.Status.Released)
        ) {
            revert LabelNotAvailable(currentStatus);
        }

        snap.bindingRevision = auth.bindingRevision;
        snap.authorizationHash = auth.authorizationHash;
        snap.nextGeneration = generation + 1;
    }
}
