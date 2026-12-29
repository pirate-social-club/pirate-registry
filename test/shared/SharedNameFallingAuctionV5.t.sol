// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SharedNameFallingAuctionV5} from "../../src/SharedNameFallingAuctionV5.sol";
import {ISharedNameFallingAuctionV5 as IAuction} from "../../src/interfaces/ISharedNameFallingAuctionV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";

contract AuctionRejectingReceiver {}

contract ZeroTokenRegistryStub {
    function paymentToken() external pure returns (address) {
        return address(0);
    }
}

contract ReenteringAuctionReceiver is IERC721Receiver {
    SharedNameFallingAuctionV5 public immutable auction;
    IShared public immutable registry;
    bytes32 public immutable tldId;
    address public immutable payee;

    uint256 public settlingLotId;
    bytes32 public settlingLotHash;
    string public settlingLabel;
    uint256 public secondLotId;
    bytes32 public secondLotHash;
    uint64 public scheduleStart;
    uint64 public scheduleEnd;

    bool public callbackRan;
    bytes public buyErr;
    bytes public cancelErr;
    bytes public expireErr;
    bytes public createErr;
    bytes public regRegisterErr;
    bytes public regSellErr;
    bytes public regGiftErr;
    bytes public regRenewErr;
    bytes public regWithdrawErr;

    constructor(SharedNameFallingAuctionV5 auction_, IShared registry_, bytes32 tldId_, address payee_) {
        auction = auction_;
        registry = registry_;
        tldId = tldId_;
        payee = payee_;
    }

    function configure(
        uint256 settlingLotId_,
        bytes32 settlingLotHash_,
        string calldata settlingLabel_,
        uint256 secondLotId_,
        bytes32 secondLotHash_,
        uint64 scheduleStart_,
        uint64 scheduleEnd_
    ) external {
        settlingLotId = settlingLotId_;
        settlingLotHash = settlingLotHash_;
        settlingLabel = settlingLabel_;
        secondLotId = secondLotId_;
        secondLotHash = secondLotHash_;
        scheduleStart = scheduleStart_;
        scheduleEnd = scheduleEnd_;
        callbackRan = false;
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external override returns (bytes4) {
        callbackRan = true;

        try auction.buy(secondLotId, secondLotHash, address(this), 1_000e6, 10e6, 250, scheduleEnd) {
            revert("reentrant buy succeeded");
        } catch (bytes memory err) {
            buyErr = err;
        }

        try auction.cancelLot(settlingLotId, settlingLotHash) {
            revert("reentrant cancelLot succeeded");
        } catch (bytes memory err) {
            cancelErr = err;
        }

        try auction.expireLot(settlingLotId) {
            revert("reentrant expireLot succeeded");
        } catch (bytes memory err) {
            expireErr = err;
        }

        try auction.createLot(tldId, settlingLabel, 1, 500e6, 100e6, scheduleStart, scheduleEnd, 10e6, 250) {
            revert("reentrant createLot succeeded");
        } catch (bytes memory err) {
            createErr = err;
        }

        try registry.register(tldId, "other", 1, address(this), 1_000e6, 10e6, 250, scheduleEnd) {
            revert("reentrant register succeeded");
        } catch (bytes memory err) {
            regRegisterErr = err;
        }

        try registry.sell(tldId, "other", 1, address(this), 100e6) {
            revert("reentrant sell succeeded");
        } catch (bytes memory err) {
            regSellErr = err;
        }

        try registry.gift(tldId, "other", address(this)) {
            revert("reentrant gift succeeded");
        } catch (bytes memory err) {
            regGiftErr = err;
        }

        uint64 exp = registry.expiresAt(tokenId);
        try registry.renew(tokenId, 1, exp, 10e6, scheduleEnd) {
            revert("reentrant renew succeeded");
        } catch (bytes memory err) {
            regRenewErr = err;
        }

        try registry.withdraw(payee) {
            revert("reentrant withdraw succeeded");
        } catch (bytes memory err) {
            regWithdrawErr = err;
        }

        return IERC721Receiver.onERC721Received.selector;
    }
}

contract SharedNameFallingAuctionV5Test is SharedNameRegistryV5TestBase {
    uint256 internal constant NFS = type(uint256).max;
    string internal constant ONE_EMOJI = "xn--qg8h";

    address internal op = makeAddr("auction-op");
    address internal newOp = makeAddr("auction-op-2");
    address internal newController = makeAddr("auction-controller-2");
    address internal payee = makeAddr("auction-payee");
    address internal buyer = makeAddr("auction-buyer");
    address internal recipient = makeAddr("auction-recipient");

    SharedNameFallingAuctionV5 internal auction;
    bytes32 internal tldId;

    function setUp() public override {
        super.setUp();
        auction = new SharedNameFallingAuctionV5(registry);
        tldId = _namespaceWith("auction", tldController, op, payee, 1000, 30 days, 8); // 10% platform, 90% payee

        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](8);
        tiers[0] = IShared.PriceTier(500e6, 50e6);
        tiers[1] = IShared.PriceTier(200e6, 20e6);
        tiers[2] = IShared.PriceTier(100e6, 10e6);
        tiers[3] = IShared.PriceTier(50e6, 5e6);
        tiers[4] = IShared.PriceTier(25e6, 4e6);
        tiers[5] = IShared.PriceTier(15e6, 3e6);
        tiers[6] = IShared.PriceTier(10e6, 2e6);
        tiers[7] = IShared.PriceTier(NFS, 1e6);

        vm.startPrank(op);
        registry.setLengthPrices(tldId, tiers);
        registry.setRoyaltyBps(tldId, 250); // 2.5%
        registry.setSeller(tldId, address(auction), true);
        registry.setSalesEnabled(tldId, true);
        vm.stopPrank();

        _fundBuyer(buyer, 100_000e6);
    }

    function _fundBuyer(address who, uint256 amount) internal {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(auction), type(uint256).max);
    }

    function _oneStr(string memory v) internal pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = v;
    }

    function _oneAddr(address v) internal pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = v;
    }

    function _onePrem(string memory l, uint256 p, uint256 r) internal pure returns (IShared.LabelPrice[] memory out) {
        out = new IShared.LabelPrice[](1);
        out[0] = IShared.LabelPrice(l, p, r);
    }

    function _lockLabelAs(address operator_, string memory label, uint256 renewal) internal {
        vm.startPrank(operator_);
        registry.setPremiumPrices(tldId, _onePrem(label, NFS, renewal));
        registry.setReservations(tldId, _oneStr(label), _oneAddr(address(auction)));
        vm.stopPrank();
    }

    function _lockLabel(string memory label, uint256 renewal) internal {
        _lockLabelAs(op, label, renewal);
    }

    function _createDefaultLot(string memory label)
        internal
        returns (uint256 lotId, bytes32 h, uint64 start, uint64 end)
    {
        _lockLabel(label, 10e6);
        start = uint64(vm.getBlockTimestamp() + 100);
        end = start + 1_000;
        vm.prank(op);
        lotId = auction.createLot(tldId, label, 2, 1_000e6, 200e6, start, end, 10e6, 250);
        h = auction.lotHash(lotId);
    }

    // ------------------------------------------------------------------
    // 1. Constructor & lotHash computation
    // ------------------------------------------------------------------

    function testConstructorValidation() public {
        vm.expectRevert(IAuction.InvalidRegistry.selector);
        new SharedNameFallingAuctionV5(IShared(address(0)));

        vm.expectRevert(IAuction.InvalidRegistry.selector);
        new SharedNameFallingAuctionV5(IShared(stranger));

        ZeroTokenRegistryStub stub = new ZeroTokenRegistryStub();
        vm.expectRevert(IAuction.InvalidPaymentToken.selector);
        new SharedNameFallingAuctionV5(IShared(address(stub)));

        assertEq(address(auction.registry()), address(registry));
        assertEq(address(auction.paymentToken()), address(token));
    }

    function testLotHashMatchesSpecificationAndRevertsWhenUnknown() public {
        vm.expectRevert(IAuction.LotNotFound.selector);
        auction.lotHash(999);

        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("hashed");
        IShared.Authority memory auth = registry.authority(tldId);

        bytes32 expected = keccak256(
            bytes.concat(
                abi.encode(
                    address(auction),
                    block.chainid,
                    lotId,
                    tldId,
                    keccak256(bytes("hashed")),
                    uint8(2),
                    uint256(1_000e6),
                    uint256(200e6)
                ),
                abi.encode(
                    start, end, uint256(10e6), uint16(250), auth.bindingRevision, auth.authorizationHash, uint64(1)
                )
            )
        );
        assertEq(h, expected);
        assertEq(auction.getLot(lotId).lotHash, expected);
        assertEq(auction.getLot(lotId).bindingRevision, auth.bindingRevision);
        assertEq(auction.getLot(lotId).authorizationHash, auth.authorizationHash);
        assertEq(auction.getLot(lotId).expectedGeneration, 1);
    }

    // ------------------------------------------------------------------
    // 2. Full falling-price lifecycle & fuzz monotonicity
    // ------------------------------------------------------------------

    function testFallingPriceLifecycleStartMidpointEndAndBounds() public {
        (uint256 lotId,, uint64 start, uint64 end) = _createDefaultLot("crown");

        // Before startTime -> AuctionNotStarted
        vm.expectRevert(abi.encodeWithSelector(IAuction.AuctionNotStarted.selector, start));
        auction.currentPrice(lotId);

        // At startTime -> exact startPrice
        vm.warp(start);
        assertEq(auction.currentPrice(lotId), 1_000e6);

        // At 25% elapsed -> 1000 - 200 = 800
        vm.warp(start + 250);
        assertEq(auction.currentPrice(lotId), 800e6);

        // At midpoint -> 1000 - 400 = 600
        vm.warp(start + 500);
        assertEq(auction.currentPrice(lotId), 600e6);

        // At endTime -> exact floorPrice
        vm.warp(end);
        assertEq(auction.currentPrice(lotId), 200e6);

        // After endTime -> AuctionEnded
        vm.warp(end + 1);
        vm.expectRevert(abi.encodeWithSelector(IAuction.AuctionEnded.selector, end));
        auction.currentPrice(lotId);

        // Unknown lot -> LotNotFound
        vm.expectRevert(IAuction.LotNotFound.selector);
        auction.currentPrice(999);
    }

    function testFlatPriceAndImmediateStart() public {
        _lockLabel("flat", 5e6);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "flat", 1, 250e6, 250e6, now_ - 10, now_ + 500, 5e6, 250);

        assertEq(auction.currentPrice(lotId), 250e6);
        vm.warp(now_ + 250);
        assertEq(auction.currentPrice(lotId), 250e6);
        vm.warp(now_ + 500);
        assertEq(auction.currentPrice(lotId), 250e6);
    }

    function testFuzzPriceMonotonicity(
        uint128 startPriceRaw,
        uint128 floorPriceRaw,
        uint32 durationRaw,
        uint32 elapsed1Raw,
        uint32 elapsed2Raw
    ) public {
        uint256 floorPrice = bound(uint256(floorPriceRaw), 1, type(uint128).max);
        uint256 startPrice = bound(uint256(startPriceRaw), floorPrice, type(uint128).max);
        uint64 duration = uint64(bound(uint256(durationRaw), 1, 30 days));
        uint64 e1 = uint64(bound(uint256(elapsed1Raw), 0, duration));
        uint64 e2 = uint64(bound(uint256(elapsed2Raw), e1, duration));

        _lockLabel("fuzz", 5e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + duration;
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "fuzz", 1, startPrice, floorPrice, start, end, 5e6, 250);

        vm.warp(start);
        uint256 pStart = auction.currentPrice(lotId);
        assertEq(pStart, startPrice);

        vm.warp(start + e1);
        uint256 p1 = auction.currentPrice(lotId);

        vm.warp(start + e2);
        uint256 p2 = auction.currentPrice(lotId);

        vm.warp(end);
        uint256 pEnd = auction.currentPrice(lotId);
        assertEq(pEnd, floorPrice);

        assertGe(pStart, p1);
        assertGe(p1, p2);
        assertGe(p2, pEnd);
        assertGt(pEnd, 0);
    }

    // ------------------------------------------------------------------
    // 3. Settlement economics, split, locks, buyer attribution, zero custody
    // ------------------------------------------------------------------

    function testBuySplitLockedTermsBuyerAttributionAndZeroCustody() public {
        (uint256 lotId, bytes32 h, uint64 start,) = _createDefaultLot("alpha");
        vm.warp(start + 500); // midpoint -> 600e6
        uint256 expectedPrice = 600e6;
        assertEq(auction.currentPrice(lotId), expectedPrice);

        uint256 buyerBalBefore = token.balanceOf(buyer);
        uint256 payeeOwedBefore = registry.owedBalance(payee);
        uint256 pirateOwedBefore = registry.pirateOwed();
        uint64 claimsBefore = registry.policy(tldId).totalClaims;

        {
            bytes32 labelHash = keccak256(bytes("alpha"));
            uint256 expectedTokenId = registry.tokenIdFor(registry.nameKeyFor(tldId, "alpha"), 1);

            vm.expectEmit(true, true, true, true, address(auction));
            emit IAuction.LotSettled(
                lotId, tldId, labelHash, expectedTokenId, buyer, recipient, expectedPrice, 2, 10e6, 250
            );

            vm.prank(buyer);
            uint256 tokenId = auction.buy(lotId, h, recipient, expectedPrice, 10e6, 250, vm.getBlockTimestamp());

            assertEq(tokenId, expectedTokenId);
            assertEq(registry.ownerOf(tokenId), recipient);
            assertEq(registry.expiresAt(tokenId), vm.getBlockTimestamp() + 2 * 365 days);
            assertEq(registry.lockedRenewalPrice(tokenId), 10e6);
            assertEq(registry.lockedRoyaltyBps(tokenId), 250);
            (address royaltyRecv, uint256 royaltyAmt) = registry.royaltyInfo(tokenId, 1_000e6);
            assertEq(royaltyRecv, payee);
            assertEq(royaltyAmt, 25e6);
            assertEq(auction.activeLotId(tldId, labelHash), 0);
        }

        // Exact 90% payee / 10% platform split
        assertEq(buyerBalBefore - token.balanceOf(buyer), expectedPrice);
        assertEq(registry.owedBalance(payee) - payeeOwedBefore, 540e6);
        assertEq(registry.pirateOwed() - pirateOwedBefore, 60e6);

        // Positive price does NOT consume free claim quota
        assertEq(registry.policy(tldId).totalClaims, claimsBefore);

        // Zero residual balance and allowance in auction contract
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.allowance(address(auction), address(registry)), 0);

        // Lot is settled
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Settled));

        // Double-buy reverts LotNotActive
        vm.prank(buyer);
        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.buy(lotId, h, buyer, expectedPrice, 10e6, 250, vm.getBlockTimestamp());
    }

    function testEmojiLabelAndFiveYearPurchase() public {
        _lockLabel(ONE_EMOJI, 50e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1 days;

        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, ONE_EMOJI, 5, 500e6, 100e6, start, end, 50e6, 250);
        bytes32 h = auction.lotHash(lotId);

        vm.warp(end);
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, h, buyer, 100e6, 50e6, 250, end);

        assertEq(registry.ownerOf(tokenId), buyer);
        assertEq(registry.expiresAt(tokenId), end + 5 * 365 days);
        assertEq(registry.lockedRenewalPrice(tokenId), 50e6);
    }

    // ------------------------------------------------------------------
    // 4. Buyer protection against post-listing operator mutations
    // ------------------------------------------------------------------

    function testBuyerProtectionRenewalCapLotAndBuyer() public {
        _lockLabel("renewcap", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "renewcap", 1, 500e6, 100e6, start, end, 15e6, 250);
        bytes32 h = auction.lotHash(lotId);

        uint256 balBefore = token.balanceOf(buyer);

        // Operator raises renewal above lot cap (16e6 > 15e6) -> reverts even if buyer allows 20e6
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("renewcap", NFS, 16e6));

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RenewalPriceAboveMax.selector, 16e6, 15e6));
        auction.buy(lotId, h, buyer, 500e6, 20e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Operator sets renewal within lot cap (14e6 <= 15e6) but above buyer cap (12e6) -> reverts
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("renewcap", NFS, 14e6));

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RenewalPriceAboveMax.selector, 14e6, 12e6));
        auction.buy(lotId, h, buyer, 500e6, 12e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Matching buyer cap succeeds cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, h, buyer, 500e6, 14e6, 250, end);
        assertEq(registry.lockedRenewalPrice(tokenId), 14e6);
    }

    function testBuyerProtectionRoyaltyCapLotAndBuyer() public {
        _lockLabel("roycap", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "roycap", 1, 500e6, 100e6, start, end, 10e6, 500);
        bytes32 h = auction.lotHash(lotId);

        uint256 balBefore = token.balanceOf(buyer);

        // Operator raises royalty above lot cap (600 > 500) -> reverts even if buyer allows 1000
        vm.prank(op);
        registry.setRoyaltyBps(tldId, 600);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RoyaltyAboveMax.selector, 600, 500));
        auction.buy(lotId, h, buyer, 500e6, 10e6, 1_000, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Operator lowers royalty within lot cap (400 <= 500) but above buyer cap (300) -> reverts
        vm.prank(op);
        registry.setRoyaltyBps(tldId, 400);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RoyaltyAboveMax.selector, 400, 300));
        auction.buy(lotId, h, buyer, 500e6, 10e6, 300, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Matching buyer cap succeeds cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, h, buyer, 500e6, 10e6, 400, end);
        assertEq(registry.lockedRoyaltyBps(tokenId), 400);
    }

    function testBuyerProtectionRegistryMutationsRevertCleanly() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("guarded");
        vm.warp(start);
        uint256 balBefore = token.balanceOf(buyer);

        // 1. Operator disables sales
        vm.prank(op);
        registry.setSalesEnabled(tldId, false);
        vm.prank(buyer);
        vm.expectRevert(IAuction.SalesDisabled.selector);
        auction.buy(lotId, h, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setSalesEnabled(tldId, true);

        // 2. Operator revokes seller
        vm.prank(op);
        registry.setSeller(tldId, address(auction), false);
        vm.prank(buyer);
        vm.expectRevert(IAuction.SellerNotApproved.selector);
        auction.buy(lotId, h, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setSeller(tldId, address(auction), true);

        // 3. Operator clears reservation
        vm.prank(op);
        registry.setReservations(tldId, _oneStr("guarded"), _oneAddr(address(0)));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.NotReservedForAuction.selector, address(0)));
        auction.buy(lotId, h, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setReservations(tldId, _oneStr("guarded"), _oneAddr(address(auction)));

        // 4. Operator lifts NOT_FOR_SALE
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("guarded", 50e6, 10e6));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LabelNotLockedForAuction.selector, 50e6));
        auction.buy(lotId, h, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("guarded", NFS, 10e6));

        // 5. Operator gifts the name (must clear reservation to gift to recipient, then restore reservation)
        vm.startPrank(op);
        registry.setReservations(tldId, _oneStr("guarded"), _oneAddr(address(0)));
        registry.gift(tldId, "guarded", recipient);
        registry.setReservations(tldId, _oneStr("guarded"), _oneAddr(address(auction)));
        vm.stopPrank();

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LabelNotAvailable.selector, IShared.Status.Active));
        auction.buy(lotId, h, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        assertEq(token.balanceOf(address(auction)), 0);
    }

    function testBuyerProtectionDeadlineAndMaxPrice() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("slip");
        vm.warp(start);

        // Deadline passed
        vm.prank(buyer);
        vm.expectRevert(IAuction.DeadlinePassed.selector);
        auction.buy(lotId, h, buyer, 1_000e6, 10e6, 250, start - 1);

        // Price above maxPrice
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.PriceAboveMax.selector, 1_000e6, 999e6));
        auction.buy(lotId, h, buyer, 999e6, 10e6, 250, end);
    }

    // ------------------------------------------------------------------
    // 5. Security guards, operator handover, rejecting receiver, expiry
    // ------------------------------------------------------------------

    function testCreateLotValidationGuards() public {
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;

        // Non-operator rejected
        _lockLabel("valid", 10e6);
        vm.prank(stranger);
        vm.expectRevert(IAuction.Unauthorized.selector);
        auction.createLot(tldId, "valid", 1, 100e6, 10e6, start, end, 10e6, 250);

        // "club" entrance label rejected
        _lockLabel("club", 10e6);
        vm.prank(op);
        vm.expectRevert(IAuction.EntranceLabelForbidden.selector);
        auction.createLot(tldId, "club", 1, 100e6, 10e6, start, end, 10e6, 250);

        // Invalid label syntax rejected
        vm.prank(op);
        vm.expectRevert(IAuction.InvalidLabel.selector);
        auction.createLot(tldId, "BadLabel", 1, 100e6, 10e6, start, end, 10e6, 250);

        // Invalid years (0 and 6) rejected
        vm.startPrank(op);
        vm.expectRevert(IAuction.InvalidYears.selector);
        auction.createLot(tldId, "valid", 0, 100e6, 10e6, start, end, 10e6, 250);

        vm.expectRevert(IAuction.InvalidYears.selector);
        auction.createLot(tldId, "valid", 6, 100e6, 10e6, start, end, 10e6, 250);

        // floorPrice == 0 rejected
        vm.expectRevert(IAuction.InvalidPriceRange.selector);
        auction.createLot(tldId, "valid", 1, 100e6, 0, start, end, 10e6, 250);

        // startPrice < floorPrice rejected
        vm.expectRevert(IAuction.InvalidPriceRange.selector);
        auction.createLot(tldId, "valid", 1, 5e6, 10e6, start, end, 10e6, 250);

        // startPrice > MAX_SELL_PRICE rejected
        uint256 tooHigh = auction.MAX_SELL_PRICE() + 1;
        vm.expectRevert(IAuction.InvalidPriceRange.selector);
        auction.createLot(tldId, "valid", 1, tooHigh, 10e6, start, end, 10e6, 250);

        // Invalid schedule (endTime <= startTime or endTime <= block.timestamp)
        vm.expectRevert(IAuction.InvalidSchedule.selector);
        auction.createLot(tldId, "valid", 1, 100e6, 10e6, start, start, 10e6, 250);

        vm.expectRevert(IAuction.InvalidSchedule.selector);
        auction.createLot(tldId, "valid", 1, 100e6, 10e6, start - 10, start, 10e6, 250);

        // maxRoyaltyBps > 10_000 rejected
        vm.expectRevert(IAuction.InvalidRoyaltyCap.selector);
        auction.createLot(tldId, "valid", 1, 100e6, 10e6, start, end, 10e6, 10_001);
        vm.stopPrank();
    }

    function testOperatorReplacementTransfersAuthority() public {
        (uint256 lotId, bytes32 h,,) = _createDefaultLot("handover");

        // Non-operator cannot cancel
        vm.prank(stranger);
        vm.expectRevert(IAuction.Unauthorized.selector);
        auction.cancelLot(lotId, h);

        // Controller replaces operator (without retiring policy)
        vm.prank(tldController);
        registry.setNamespaceOperator(tldId, newOp, payee, 0, false);

        // Old operator can no longer cancel or create
        vm.prank(op);
        vm.expectRevert(IAuction.Unauthorized.selector);
        auction.cancelLot(lotId, h);

        // New operator can cancel the existing lot with its stored lotHash
        vm.expectEmit(true, true, false, true, address(auction));
        emit IAuction.LotCancelled(lotId, newOp, false);
        vm.prank(newOp);
        auction.cancelLot(lotId, h);

        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Cancelled));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("handover"))), 0);

        // Re-enable sales as newOp and create a new lot
        vm.startPrank(newOp);
        registry.setSalesEnabled(tldId, true);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint256 relistedId = auction.createLot(tldId, "handover", 1, 300e6, 100e6, start, start + 500, 10e6, 250);
        vm.stopPrank();
        assertEq(auction.activeLotId(tldId, keccak256(bytes("handover"))), relistedId);
    }

    function testRecipientValidationAndRejectingReceiverAtomicRollback() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("atomic");
        vm.warp(start);

        // address(0) rejected
        vm.prank(buyer);
        vm.expectRevert(IAuction.InvalidRecipient.selector);
        auction.buy(lotId, h, address(0), 1_000e6, 10e6, 250, end);

        // address(auction) rejected
        vm.prank(buyer);
        vm.expectRevert(IAuction.InvalidRecipient.selector);
        auction.buy(lotId, h, address(auction), 1_000e6, 10e6, 250, end);

        // ERC-721 rejecting receiver atomically reverts without trapping funds or closing lot
        AuctionRejectingReceiver badRecv = new AuctionRejectingReceiver();
        uint256 buyerBalBefore = token.balanceOf(buyer);
        uint256 payeeOwedBefore = registry.owedBalance(payee);
        uint256 pirateOwedBefore = registry.pirateOwed();

        vm.prank(buyer);
        vm.expectRevert();
        auction.buy(lotId, h, address(badRecv), 1_000e6, 10e6, 250, end);

        assertEq(token.balanceOf(buyer), buyerBalBefore);
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.allowance(address(auction), address(registry)), 0);
        assertEq(registry.owedBalance(payee), payeeOwedBefore);
        assertEq(registry.pirateOwed(), pirateOwedBefore);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Active));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("atomic"))), lotId);

        // Valid recipient can still buy the same lot cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, h, recipient, 1_000e6, 10e6, 250, end);
        assertEq(registry.ownerOf(tokenId), recipient);
    }

    function testPermissionlessExpireLotAllowsRelisting() public {
        (uint256 lotId,, uint64 start, uint64 end) = _createDefaultLot("relist");

        // Cannot create duplicate while active
        vm.prank(op);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotAlreadyActive.selector, lotId));
        auction.createLot(tldId, "relist", 1, 500e6, 100e6, start, end + 500, 10e6, 250);

        // Cannot expire at endTime (inclusive)
        vm.warp(end);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IAuction.AuctionNotEnded.selector, end));
        auction.expireLot(lotId);

        // After endTime, anyone can expire the lot
        vm.warp(end + 1);
        vm.expectEmit(true, true, false, true, address(auction));
        emit IAuction.LotCancelled(lotId, stranger, true);
        vm.prank(stranger);
        auction.expireLot(lotId);

        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Cancelled));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("relist"))), 0);

        // Second expireLot reverts LotNotActive
        vm.prank(stranger);
        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.expireLot(lotId);

        // Operator can now relist the same label
        uint64 nextStart = uint64(vm.getBlockTimestamp());
        uint64 nextEnd = nextStart + 1_000;
        vm.prank(op);
        uint256 lotId2 = auction.createLot(tldId, "relist", 1, 400e6, 50e6, nextStart, nextEnd, 10e6, 250);
        assertEq(lotId2, lotId + 1);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("relist"))), lotId2);
    }

    function testReleasedNameCanBeAuctionedAsGen2() public {
        // Register gen 1 directly via operator gift, let it lapse past Grace into Released
        vm.prank(op);
        uint256 gen1 = registry.gift(tldId, "phoenix", holder);
        assertEq(registry.generationOf(gen1), 1);

        vm.warp(uint256(registry.expiresAt(gen1)) + 30 days);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Released));
        _refresh(tldId, uint64(vm.getBlockTimestamp() + 30 days));

        _lockLabel("phoenix", 12e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "phoenix", 1, 300e6, 100e6, start, end, 12e6, 250);
        bytes32 h = auction.lotHash(lotId);
        assertEq(auction.getLot(lotId).expectedGeneration, 2);

        vm.prank(buyer);
        uint256 gen2 = auction.buy(lotId, h, recipient, 300e6, 12e6, 250, end);
        assertEq(registry.generationOf(gen2), 2);
        assertEq(registry.ownerOf(gen2), recipient);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Superseded));
    }

    // ------------------------------------------------------------------
    // 6. Rollback ID-reuse protection (buy + cancelLot)
    // ------------------------------------------------------------------

    function testRollbackIdReuseDifferentNameBlocksBuyAndCancel() public {
        _lockLabel("namea", 10e6);
        _lockLabel("nameb", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;

        uint256 snap = vm.snapshotState();

        // Pre-rollback: lot 1 is "namea"
        vm.prank(op);
        uint256 lotIdA = auction.createLot(tldId, "namea", 1, 500e6, 100e6, start, end, 10e6, 250);
        assertEq(lotIdA, 1);
        bytes32 hashA = auction.lotHash(lotIdA);

        // Chain rollback restores nextLotId to 0; lot 1 is now "nameb"
        vm.revertToState(snap);
        vm.prank(op);
        uint256 lotIdB = auction.createLot(tldId, "nameb", 1, 500e6, 100e6, start, end, 10e6, 250);
        assertEq(lotIdB, 1);
        bytes32 hashB = auction.lotHash(lotIdB);
        assertTrue(hashA != hashB);

        uint256 balBefore = token.balanceOf(buyer);

        // Prepared buy(1, hashA, ...) reverts LotMismatch with zero balance/allowance change
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashB, hashA));
        auction.buy(1, hashA, buyer, 500e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        assertEq(token.allowance(address(auction), address(registry)), 0);

        // Prepared cancelLot(1, hashA) also reverts LotMismatch and leaves lot 1 (nameb) Active
        vm.prank(op);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashB, hashA));
        auction.cancelLot(1, hashA);

        assertEq(uint8(auction.getLot(1).status), uint8(IAuction.LotStatus.Active));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("nameb"))), 1);
    }

    function testRollbackIdReuseSameNameDifferentYearsAndScheduleBlocksBuyAndCancel() public {
        _lockLabel("same", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;

        uint256 snap = vm.snapshotState();

        // Pre-rollback: lot 1 is "same", 1 year, [start, end]
        vm.prank(op);
        uint256 lotId1 = auction.createLot(tldId, "same", 1, 500e6, 100e6, start, end, 10e6, 250);
        assertEq(lotId1, 1);
        bytes32 hash1 = auction.lotHash(1);

        // Rollback 1: same name, ONLY years_ changed (1 -> 2)
        vm.revertToState(snap);
        vm.prank(op);
        uint256 lotIdYears = auction.createLot(tldId, "same", 2, 500e6, 100e6, start, end, 10e6, 250);
        assertEq(lotIdYears, 1);
        bytes32 hashYears = auction.lotHash(1);
        assertTrue(hashYears != hash1);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashYears, hash1));
        auction.buy(1, hash1, buyer, 500e6, 10e6, 250, end);

        vm.prank(op);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashYears, hash1));
        auction.cancelLot(1, hash1);

        // Rollback 2: same name and years_, ONLY schedule (startTime/endTime) changed
        vm.revertToState(snap);
        vm.prank(op);
        uint256 lotIdSched = auction.createLot(tldId, "same", 1, 500e6, 100e6, start + 1, end + 1, 10e6, 250);
        assertEq(lotIdSched, 1);
        bytes32 hashSched = auction.lotHash(1);
        assertTrue(hashSched != hash1);

        vm.warp(start + 1);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashSched, hash1));
        auction.buy(1, hash1, buyer, 500e6, 10e6, 250, end + 1);

        vm.prank(op);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashSched, hash1));
        auction.cancelLot(1, hash1);
    }

    // ------------------------------------------------------------------
    // 7. Binding & generation pinning (refresh survives, rebind & rollover rejected)
    // ------------------------------------------------------------------

    function testRoutineRefreshSurvivesActiveAuction() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("refreshok");

        // Advance time and perform a routine 30-day refreshNamespace
        vm.warp(start + 200);
        _refresh(tldId, uint64(vm.getBlockTimestamp() + 30 days));

        // Active lot still settles cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, h, recipient, 1_000e6, 10e6, 250, end);
        assertEq(registry.ownerOf(tokenId), recipient);
    }

    function testRebindRejectsOldLotBuyButAllowsNewOperatorCancelAndRelist() public {
        (uint256 lotId, bytes32 oldHash, uint64 start, uint64 end) = _createDefaultLot("rebound");
        vm.warp(start + 10);

        uint64 now_ = uint64(vm.getBlockTimestamp());
        bytes32 newAuthHash = keccak256("new-hns-authorization");
        uint64 oldBindingRev = registry.authority(tldId).bindingRevision;
        {
            IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: tldId,
                controller: newController,
                authorizationHash: newAuthHash,
                evidenceHash: keccak256("rebind-evidence"),
                observedAt: now_,
                validUntil: now_ + 30 days,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: oldBindingRev
            });
            bytes[] memory sigs = _signAttestation1(att);
            vm.prank(newController);
            registry.rebindNamespace(att, sigs, newOp, payee, 10e6);
        }

        // New controller enables issuance, new operator re-approves seller, sales, NOT_FOR_SALE, and reservation
        vm.prank(newController);
        registry.setNamespaceIssuance(tldId, true);
        vm.startPrank(newOp);
        registry.setSeller(tldId, address(auction), true);
        registry.setSalesEnabled(tldId, true);
        registry.setPremiumPrices(tldId, _onePrem("rebound", NFS, 10e6));
        registry.setReservations(tldId, _oneStr("rebound"), _oneAddr(address(auction)));
        vm.stopPrank();

        // Buying old lot reverts BindingChanged
        {
            uint256 balBefore = token.balanceOf(buyer);
            vm.prank(buyer);
            vm.expectRevert(abi.encodeWithSelector(IAuction.BindingChanged.selector, oldBindingRev + 1, newAuthHash));
            auction.buy(lotId, oldHash, buyer, 1_000e6, 10e6, 250, end);
            assertEq(token.balanceOf(buyer), balBefore);
        }

        // New operator can still cancel old lot against its stored lotHash and create a fresh lot
        vm.prank(newOp);
        auction.cancelLot(lotId, oldHash);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Cancelled));

        vm.prank(newOp);
        uint256 freshLotId = auction.createLot(tldId, "rebound", 1, 400e6, 100e6, now_, now_ + 1_000, 10e6, 250);
        bytes32 freshHash = auction.lotHash(freshLotId);

        vm.prank(buyer);
        uint256 tokenId = auction.buy(freshLotId, freshHash, recipient, 400e6, 10e6, 250, now_ + 1_000);
        assertEq(registry.ownerOf(tokenId), recipient);
    }

    function testGenerationRolloverRejectsOldLotBuyButAllowsCancelAndRelist() public {
        _lockLabel("rollover", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 500 days; // long window spanning expiry + grace
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "rollover", 1, 500e6, 100e6, start, end, 10e6, 250);
        bytes32 oldHash = auction.lotHash(lotId);

        // Operator unreserves, gifts gen 1, waits past expiry + grace (Released), refreshes, re-locks & re-reserves
        vm.startPrank(op);
        registry.setReservations(tldId, _oneStr("rollover"), _oneAddr(address(0)));
        uint256 gen1 = registry.gift(tldId, "rollover", holder);
        vm.stopPrank();

        vm.warp(uint256(registry.expiresAt(gen1)) + 30 days);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Released));
        _refresh(tldId, uint64(vm.getBlockTimestamp() + 30 days));
        _lockLabel("rollover", 10e6);

        // Buying old gen-1 lot reverts GenerationChanged(2, 1)
        uint256 balBefore = token.balanceOf(buyer);
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.GenerationChanged.selector, uint64(2), uint64(1)));
        auction.buy(lotId, oldHash, buyer, 500e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Operator cancels old lot and relists for gen 2
        vm.prank(op);
        auction.cancelLot(lotId, oldHash);

        uint64 nextStart = uint64(vm.getBlockTimestamp());
        vm.prank(op);
        uint256 lotId2 = auction.createLot(tldId, "rollover", 1, 300e6, 100e6, nextStart, nextStart + 1_000, 10e6, 250);
        bytes32 hash2 = auction.lotHash(lotId2);
        assertEq(auction.getLot(lotId2).expectedGeneration, 2);

        vm.prank(buyer);
        uint256 gen2 = auction.buy(lotId2, hash2, recipient, 300e6, 10e6, 250, nextStart + 1_000);
        assertEq(registry.generationOf(gen2), 2);
        assertEq(registry.ownerOf(gen2), recipient);
    }

    // ------------------------------------------------------------------
    // 8. Explicit onERC721Received reentry tests (ordinary + operator)
    // ------------------------------------------------------------------

    function testReentryOnERC721ReceivedAsOrdinaryRecipient() public {
        (uint256 lot1, bytes32 hash1, uint64 start, uint64 end) = _createDefaultLot("reenter1");
        (uint256 lot2, bytes32 hash2,,) = _createDefaultLot("reenter2");
        vm.warp(start);

        ReenteringAuctionReceiver receiver = new ReenteringAuctionReceiver(auction, registry, tldId, payee);
        _fundBuyer(address(receiver), 10_000e6);
        vm.prank(address(receiver));
        token.approve(address(registry), type(uint256).max);
        receiver.configure(lot1, hash1, "reenter1", lot2, hash2, start, end);

        uint256 buyerBalBefore = token.balanceOf(buyer);
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lot1, hash1, address(receiver), 1_000e6, 10e6, 250, end);

        assertTrue(receiver.callbackRan());
        bytes memory reentrantErr =
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        assertEq(receiver.buyErr(), reentrantErr);
        assertEq(receiver.cancelErr(), abi.encodeWithSelector(IAuction.LotNotActive.selector));
        assertEq(receiver.expireErr(), abi.encodeWithSelector(IAuction.LotNotActive.selector));
        assertEq(receiver.createErr(), abi.encodeWithSelector(IAuction.Unauthorized.selector));
        assertEq(receiver.regRegisterErr(), reentrantErr);
        assertEq(receiver.regSellErr(), reentrantErr);
        assertEq(receiver.regGiftErr(), abi.encodeWithSelector(IShared.Unauthorized.selector));
        assertEq(receiver.regRenewErr(), reentrantErr);
        assertEq(receiver.regWithdrawErr(), reentrantErr);

        // Purchase still settled cleanly with zero residual auction balance/allowance
        assertEq(registry.ownerOf(tokenId), address(receiver));
        assertEq(buyerBalBefore - token.balanceOf(buyer), 1_000e6);
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.allowance(address(auction), address(registry)), 0);
        assertEq(uint8(auction.getLot(lot1).status), uint8(IAuction.LotStatus.Settled));
        assertEq(uint8(auction.getLot(lot2).status), uint8(IAuction.LotStatus.Active));
    }

    function testReentryOnERC721ReceivedAsLiveOperator() public {
        ReenteringAuctionReceiver opReceiver = new ReenteringAuctionReceiver(auction, registry, tldId, payee);
        _fundBuyer(address(opReceiver), 10_000e6);
        vm.prank(address(opReceiver));
        token.approve(address(registry), type(uint256).max);

        // Transfer operator role to opReceiver (without retiring policy) and re-enable sales
        vm.prank(tldController);
        registry.setNamespaceOperator(tldId, address(opReceiver), payee, 0, false);
        vm.prank(address(opReceiver));
        registry.setSalesEnabled(tldId, true);

        _lockLabelAs(address(opReceiver), "opre1", 10e6);
        _lockLabelAs(address(opReceiver), "opre2", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;

        vm.startPrank(address(opReceiver));
        uint256 lot1 = auction.createLot(tldId, "opre1", 1, 500e6, 100e6, start, end, 10e6, 250);
        uint256 lot2 = auction.createLot(tldId, "opre2", 1, 500e6, 100e6, start, end, 10e6, 250);
        vm.stopPrank();
        bytes32 hash1 = auction.lotHash(lot1);
        bytes32 hash2 = auction.lotHash(lot2);

        opReceiver.configure(lot1, hash1, "opre1", lot2, hash2, start, end);

        uint256 buyerBalBefore = token.balanceOf(buyer);
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lot1, hash1, address(opReceiver), 500e6, 10e6, 250, end);

        assertTrue(opReceiver.callbackRan());
        bytes memory reentrantErr =
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        assertEq(opReceiver.buyErr(), reentrantErr);
        assertEq(opReceiver.cancelErr(), abi.encodeWithSelector(IAuction.LotNotActive.selector));
        assertEq(opReceiver.expireErr(), abi.encodeWithSelector(IAuction.LotNotActive.selector));
        assertEq(
            opReceiver.createErr(), abi.encodeWithSelector(IAuction.LabelNotAvailable.selector, IShared.Status.Active)
        );
        assertEq(opReceiver.regRegisterErr(), reentrantErr);
        assertEq(opReceiver.regSellErr(), reentrantErr);
        assertEq(opReceiver.regGiftErr(), reentrantErr);
        assertEq(opReceiver.regRenewErr(), reentrantErr);
        assertEq(opReceiver.regWithdrawErr(), reentrantErr);

        // Purchase still settled cleanly with zero residual auction balance/allowance
        assertEq(registry.ownerOf(tokenId), address(opReceiver));
        assertEq(buyerBalBefore - token.balanceOf(buyer), 500e6);
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.allowance(address(auction), address(registry)), 0);
        assertEq(uint8(auction.getLot(lot1).status), uint8(IAuction.LotStatus.Settled));
        assertEq(uint8(auction.getLot(lot2).status), uint8(IAuction.LotStatus.Active));
    }
}
