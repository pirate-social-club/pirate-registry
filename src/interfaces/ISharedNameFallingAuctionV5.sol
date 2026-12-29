// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ISharedNameRegistryV5} from "./ISharedNameRegistryV5.sol";

/// @notice Zero-custody falling-price `$USDm` auction seller for `SharedNameRegistryV5`.
interface ISharedNameFallingAuctionV5 {
    enum LotStatus {
        None,
        Active,
        Settled,
        Cancelled
    }

    struct Lot {
        bytes32 namespaceId;
        bytes32 labelHash;
        string label;
        uint8 years_;
        uint16 maxRoyaltyBps;
        uint64 startTime;
        uint64 endTime;
        LotStatus status;
        uint64 bindingRevision;
        uint64 expectedGeneration;
        bytes32 authorizationHash;
        bytes32 lotHash;
        uint256 startPrice;
        uint256 floorPrice;
        uint256 maxRenewalPrice;
    }

    event LotCreated(
        uint256 indexed lotId,
        bytes32 indexed namespaceId,
        bytes32 indexed labelHash,
        bytes32 lotHash,
        string label,
        uint8 years_,
        uint256 startPrice,
        uint256 floorPrice,
        uint64 startTime,
        uint64 endTime,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        address operator
    );

    event LotCancelled(uint256 indexed lotId, address indexed caller, bool expired);

    event LotSettled(
        uint256 indexed lotId,
        bytes32 indexed namespaceId,
        bytes32 indexed labelHash,
        uint256 tokenId,
        address buyer,
        address recipient,
        uint256 price,
        uint8 years_,
        uint256 annualRenewalPrice,
        uint16 royaltyBps
    );

    error InvalidRegistry();
    error InvalidPaymentToken();
    error Unauthorized();
    error InvalidLabel();
    error EntranceLabelForbidden();
    error InvalidYears();
    error InvalidPriceRange();
    error InvalidSchedule();
    error InvalidRoyaltyCap();
    error LotAlreadyActive(uint256 existingLotId);
    error LotNotFound();
    error LotNotActive();
    error LotMismatch(bytes32 actualLotHash, bytes32 expectedLotHash);
    error BindingChanged(uint64 currentBindingRevision, bytes32 currentAuthorizationHash);
    error GenerationChanged(uint64 currentNextGeneration, uint64 expectedGeneration);
    error AuctionNotStarted(uint64 startTime);
    error AuctionEnded(uint64 endTime);
    error AuctionNotEnded(uint64 endTime);
    error DeadlinePassed();
    error InvalidRecipient();
    error PriceAboveMax(uint256 price, uint256 maxPrice);
    error RenewalPriceAboveMax(uint256 annualRenewalPrice, uint256 maxRenewalPrice);
    error RoyaltyAboveMax(uint16 royaltyBps, uint16 maxRoyaltyBps);
    error SellerNotApproved();
    error SalesDisabled();
    error AuthorityUnavailable();
    error NamespaceMoved(address successor);
    error NotReservedForAuction(address currentClaimant);
    error LabelNotLockedForAuction(uint256 primaryPrice);
    error LabelNotAvailable(ISharedNameRegistryV5.Status status);

    function registry() external view returns (ISharedNameRegistryV5);
    function paymentToken() external view returns (IERC20);
    function nextLotId() external view returns (uint256);
    function activeLotId(bytes32 namespaceId, bytes32 labelHash) external view returns (uint256);
    function getLot(uint256 lotId) external view returns (Lot memory);
    function lotHash(uint256 lotId) external view returns (bytes32);
    function currentPrice(uint256 lotId) external view returns (uint256);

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
    ) external returns (uint256 lotId);

    function cancelLot(uint256 lotId, bytes32 expectedLotHash) external;
    function expireLot(uint256 lotId) external;

    function buy(
        uint256 lotId,
        bytes32 expectedLotHash,
        address recipient,
        uint256 maxPrice,
        uint256 maxRenewalPrice,
        uint16 maxRoyaltyBps,
        uint256 deadline
    ) external returns (uint256 tokenId);
}
