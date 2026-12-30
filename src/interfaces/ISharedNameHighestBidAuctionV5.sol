// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISharedNameRegistryV5} from "./ISharedNameRegistryV5.sol";

/// @notice Highest-bid `$USDm` auction seller for `SharedNameRegistryV5`.
interface ISharedNameHighestBidAuctionV5 {
    enum LotStatus {
        None,
        Active,
        Settled,
        Cancelled,
        Refunded
    }

    struct Lot {
        bytes32 namespaceId;
        bytes32 labelHash;
        string label;
        uint8 years_;
        uint16 maxRoyaltyBps;
        uint16 winnerMaxRoyaltyBps;
        LotStatus status;
        uint64 startTime;
        uint64 originalEndTime;
        uint64 endTime;
        uint64 hardEndTime;
        uint64 bindingRevision;
        uint64 expectedGeneration;
        uint64 bidCount;
        bytes32 authorizationHash;
        bytes32 lotHash;
        address highestBidder;
        address highestRecipient;
        uint256 startPrice;
        uint256 highestBid;
        uint256 maxRenewalPrice;
        uint256 winnerMaxRenewalPrice;
    }

    event LotCreated(uint256 indexed lotId, bytes32 indexed namespaceId, bytes32 indexed labelHash, bytes32 lotHash);
    event BidPlaced(uint256 indexed lotId, address indexed bidder, uint256 amount, uint64 endTime);
    event RefundPaid(uint256 indexed lotId, address indexed bidder, uint256 amount);
    event RefundCredited(uint256 indexed lotId, address indexed bidder, uint256 amount);
    event RefundClaimed(address indexed bidder, address indexed to, uint256 amount);
    event LotCancelled(uint256 indexed lotId, address indexed caller, bool expired);
    event LotRefunded(uint256 indexed lotId, address indexed bidder, uint256 amount, bool invalidated);
    event LotSettled(uint256 indexed lotId, uint256 indexed tokenId, address indexed recipient, uint256 price);

    error InvalidRegistry();
    error InvalidPaymentToken();
    error Unauthorized();
    error InvalidParams();
    error LotAlreadyActive(uint256 existingLotId);
    error LotNotActive();
    error LotMismatch(bytes32 actualLotHash, bytes32 expectedLotHash);
    error LotInvalidated();
    error AuctionWindow();
    error DeadlinePassed();
    error InvalidRecipient();
    error AlreadyHighestBidder();
    error BidTooLow(uint256 amount, uint256 minBid);
    error UnexpectedDeposit();
    error BidsAlreadyPlaced();
    error NoBidsPlaced();
    error NoRefundAvailable();
    error LotNotInvalidated();
    error SettlementWindowExpired(uint64 deadline);
    error CapExceeded();
    error SellerNotApproved();
    error SalesDisabled();
    error AuthorityUnavailable();
    error NamespaceMoved();
    error NotReservedForAuction();
    error LabelNotLockedForAuction();
    error LabelNotAvailable();

    function registry() external view returns (ISharedNameRegistryV5);
    function paymentToken() external view returns (IERC20);
    function minBidIncrement() external view returns (uint256);
    function nextLotId() external view returns (uint256);
    function totalEscrowed() external view returns (uint256);
    function activeLotId(bytes32 namespaceId, bytes32 labelHash) external view returns (uint256);
    function pendingRefunds(address bidder) external view returns (uint256);
    function getLot(uint256 lotId) external view returns (Lot memory);
    function createLot(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        uint256 startPrice,
        uint64 startTime,
        uint64 endTime,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps
    ) external returns (uint256 lotId);
    function bid(
        uint256 lotId,
        bytes32 expectedLotHash,
        address recipient,
        uint256 amount,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        uint256 deadline
    ) external;
    function claimRefund(address to) external returns (uint256 amount);
    function cancelLot(uint256 lotId, bytes32 expectedLotHash) external;
    function expireLot(uint256 lotId) external;
    function refundInvalidated(uint256 lotId) external;
    function settle(uint256 lotId) external returns (uint256 tokenId);
    function settleTo(uint256 lotId, address recipient) external returns (uint256 tokenId);
    function refundExpired(uint256 lotId) external;
    function refundExpiredTo(uint256 lotId, address to) external returns (uint256 amount);
}
