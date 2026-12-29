// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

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

contract SharedNameFallingAuctionV5Test is SharedNameRegistryV5TestBase {
    uint256 internal constant NFS = type(uint256).max;
    string internal constant ONE_EMOJI = "xn--qg8h";

    address internal op = makeAddr("auction-op");
    address internal newOp = makeAddr("auction-op-2");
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

    function _lockLabel(string memory label, uint256 renewal) internal {
        vm.startPrank(op);
        registry.setPremiumPrices(tldId, _onePrem(label, NFS, renewal));
        registry.setReservations(tldId, _oneStr(label), _oneAddr(address(auction)));
        vm.stopPrank();
    }

    function _createDefaultLot(string memory label) internal returns (uint256 lotId, uint64 start, uint64 end) {
        _lockLabel(label, 10e6);
        start = uint64(vm.getBlockTimestamp() + 100);
        end = start + 1_000;
        vm.prank(op);
        lotId = auction.createLot(tldId, label, 2, 1_000e6, 200e6, start, end, 10e6, 250);
    }

    // ------------------------------------------------------------------
    // 1. Constructor & basic configuration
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

    // ------------------------------------------------------------------
    // 2. Full falling-price lifecycle & fuzz monotonicity
    // ------------------------------------------------------------------

    function testFallingPriceLifecycleStartMidpointEndAndBounds() public {
        (uint256 lotId, uint64 start, uint64 end) = _createDefaultLot("crown");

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
        (uint256 lotId, uint64 start,) = _createDefaultLot("alpha");
        vm.warp(start + 500); // midpoint -> 600e6
        uint256 expectedPrice = 600e6;
        assertEq(auction.currentPrice(lotId), expectedPrice);

        uint256 buyerBalBefore = token.balanceOf(buyer);
        uint256 payeeOwedBefore = registry.owedBalance(payee);
        uint256 pirateOwedBefore = registry.pirateOwed();
        uint64 claimsBefore = registry.policy(tldId).totalClaims;

        bytes32 labelHash = keccak256(bytes("alpha"));
        bytes32 nameKey = registry.nameKeyFor(tldId, "alpha");
        uint256 expectedTokenId = registry.tokenIdFor(nameKey, 1);

        vm.expectEmit(true, true, true, true, address(auction));
        emit IAuction.LotSettled(
            lotId, tldId, labelHash, expectedTokenId, buyer, recipient, expectedPrice, 2, 10e6, 250
        );

        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, recipient, expectedPrice, 10e6, 250, vm.getBlockTimestamp());

        assertEq(tokenId, expectedTokenId);
        assertEq(registry.ownerOf(tokenId), recipient);
        assertEq(registry.expiresAt(tokenId), vm.getBlockTimestamp() + 2 * 365 days);
        assertEq(registry.lockedRenewalPrice(tokenId), 10e6);
        assertEq(registry.lockedRoyaltyBps(tokenId), 250);
        (address royaltyRecv, uint256 royaltyAmt) = registry.royaltyInfo(tokenId, 1_000e6);
        assertEq(royaltyRecv, payee);
        assertEq(royaltyAmt, 25e6);

        // Exact 90% payee / 10% platform split
        assertEq(buyerBalBefore - token.balanceOf(buyer), expectedPrice);
        assertEq(registry.owedBalance(payee) - payeeOwedBefore, 540e6);
        assertEq(registry.pirateOwed() - pirateOwedBefore, 60e6);

        // Positive price does NOT consume free claim quota
        assertEq(registry.policy(tldId).totalClaims, claimsBefore);

        // Zero residual balance and allowance in auction contract
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.allowance(address(auction), address(registry)), 0);

        // Lot is settled and activeLotId cleared
        assertEq(auction.activeLotId(tldId, labelHash), 0);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Settled));

        // Double-buy reverts LotNotActive
        vm.prank(buyer);
        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.buy(lotId, buyer, expectedPrice, 10e6, 250, vm.getBlockTimestamp());
    }

    function testEmojiLabelAndFiveYearPurchase() public {
        _lockLabel(ONE_EMOJI, 50e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1 days;

        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, ONE_EMOJI, 5, 500e6, 100e6, start, end, 50e6, 250);

        vm.warp(end);
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, buyer, 100e6, 50e6, 250, end);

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

        uint256 balBefore = token.balanceOf(buyer);

        // Operator raises renewal above lot cap (16e6 > 15e6) -> reverts even if buyer allows 20e6
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("renewcap", NFS, 16e6));

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RenewalPriceAboveMax.selector, 16e6, 15e6));
        auction.buy(lotId, buyer, 500e6, 20e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Operator sets renewal within lot cap (14e6 <= 15e6) but above buyer cap (12e6) -> reverts
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("renewcap", NFS, 14e6));

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RenewalPriceAboveMax.selector, 14e6, 12e6));
        auction.buy(lotId, buyer, 500e6, 12e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Matching buyer cap succeeds cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, buyer, 500e6, 14e6, 250, end);
        assertEq(registry.lockedRenewalPrice(tokenId), 14e6);
    }

    function testBuyerProtectionRoyaltyCapLotAndBuyer() public {
        _lockLabel("roycap", 10e6);
        uint64 start = uint64(vm.getBlockTimestamp());
        uint64 end = start + 1_000;
        vm.prank(op);
        uint256 lotId = auction.createLot(tldId, "roycap", 1, 500e6, 100e6, start, end, 10e6, 500);

        uint256 balBefore = token.balanceOf(buyer);

        // Operator raises royalty above lot cap (600 > 500) -> reverts even if buyer allows 1000
        vm.prank(op);
        registry.setRoyaltyBps(tldId, 600);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RoyaltyAboveMax.selector, 600, 500));
        auction.buy(lotId, buyer, 500e6, 10e6, 1_000, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Operator lowers royalty within lot cap (400 <= 500) but above buyer cap (300) -> reverts
        vm.prank(op);
        registry.setRoyaltyBps(tldId, 400);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.RoyaltyAboveMax.selector, 400, 300));
        auction.buy(lotId, buyer, 500e6, 10e6, 300, end);
        assertEq(token.balanceOf(buyer), balBefore);

        // Matching buyer cap succeeds cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, buyer, 500e6, 10e6, 400, end);
        assertEq(registry.lockedRoyaltyBps(tokenId), 400);
    }

    function testBuyerProtectionRegistryMutationsRevertCleanly() public {
        (uint256 lotId, uint64 start, uint64 end) = _createDefaultLot("guarded");
        vm.warp(start);
        uint256 balBefore = token.balanceOf(buyer);

        // 1. Operator disables sales
        vm.prank(op);
        registry.setSalesEnabled(tldId, false);
        vm.prank(buyer);
        vm.expectRevert(IAuction.SalesDisabled.selector);
        auction.buy(lotId, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setSalesEnabled(tldId, true);

        // 2. Operator revokes seller
        vm.prank(op);
        registry.setSeller(tldId, address(auction), false);
        vm.prank(buyer);
        vm.expectRevert(IAuction.SellerNotApproved.selector);
        auction.buy(lotId, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setSeller(tldId, address(auction), true);

        // 3. Operator clears reservation
        vm.prank(op);
        registry.setReservations(tldId, _oneStr("guarded"), _oneAddr(address(0)));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.NotReservedForAuction.selector, address(0)));
        auction.buy(lotId, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        vm.prank(op);
        registry.setReservations(tldId, _oneStr("guarded"), _oneAddr(address(auction)));

        // 4. Operator lifts NOT_FOR_SALE
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("guarded", 50e6, 10e6));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LabelNotLockedForAuction.selector, 50e6));
        auction.buy(lotId, buyer, 1_000e6, 10e6, 250, end);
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
        auction.buy(lotId, buyer, 1_000e6, 10e6, 250, end);
        assertEq(token.balanceOf(buyer), balBefore);
        assertEq(token.balanceOf(address(auction)), 0);
    }

    function testBuyerProtectionDeadlineAndMaxPrice() public {
        (uint256 lotId, uint64 start, uint64 end) = _createDefaultLot("slip");
        vm.warp(start);

        // Deadline passed
        vm.prank(buyer);
        vm.expectRevert(IAuction.DeadlinePassed.selector);
        auction.buy(lotId, buyer, 1_000e6, 10e6, 250, start - 1);

        // Price above maxPrice
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IAuction.PriceAboveMax.selector, 1_000e6, 999e6));
        auction.buy(lotId, buyer, 999e6, 10e6, 250, end);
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
        (uint256 lotId,,) = _createDefaultLot("handover");

        // Non-operator cannot cancel
        vm.prank(stranger);
        vm.expectRevert(IAuction.Unauthorized.selector);
        auction.cancelLot(lotId);

        // Controller replaces operator (without retiring policy)
        vm.prank(tldController);
        registry.setNamespaceOperator(tldId, newOp, payee, 0, false);

        // Old operator can no longer cancel or create
        vm.prank(op);
        vm.expectRevert(IAuction.Unauthorized.selector);
        auction.cancelLot(lotId);

        // New operator can cancel the existing lot
        vm.expectEmit(true, true, false, true, address(auction));
        emit IAuction.LotCancelled(lotId, newOp, false);
        vm.prank(newOp);
        auction.cancelLot(lotId);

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
        (uint256 lotId, uint64 start, uint64 end) = _createDefaultLot("atomic");
        vm.warp(start);

        // address(0) rejected
        vm.prank(buyer);
        vm.expectRevert(IAuction.InvalidRecipient.selector);
        auction.buy(lotId, address(0), 1_000e6, 10e6, 250, end);

        // address(auction) rejected
        vm.prank(buyer);
        vm.expectRevert(IAuction.InvalidRecipient.selector);
        auction.buy(lotId, address(auction), 1_000e6, 10e6, 250, end);

        // ERC-721 rejecting receiver atomically reverts without trapping funds or closing lot
        AuctionRejectingReceiver badRecv = new AuctionRejectingReceiver();
        uint256 buyerBalBefore = token.balanceOf(buyer);
        uint256 payeeOwedBefore = registry.owedBalance(payee);
        uint256 pirateOwedBefore = registry.pirateOwed();

        vm.prank(buyer);
        vm.expectRevert();
        auction.buy(lotId, address(badRecv), 1_000e6, 10e6, 250, end);

        assertEq(token.balanceOf(buyer), buyerBalBefore);
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(token.allowance(address(auction), address(registry)), 0);
        assertEq(registry.owedBalance(payee), payeeOwedBefore);
        assertEq(registry.pirateOwed(), pirateOwedBefore);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Active));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("atomic"))), lotId);

        // Valid recipient can still buy the same lot cleanly
        vm.prank(buyer);
        uint256 tokenId = auction.buy(lotId, recipient, 1_000e6, 10e6, 250, end);
        assertEq(registry.ownerOf(tokenId), recipient);
    }

    function testPermissionlessExpireLotAllowsRelisting() public {
        (uint256 lotId, uint64 start, uint64 end) = _createDefaultLot("relist");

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

        vm.prank(buyer);
        uint256 gen2 = auction.buy(lotId, recipient, 300e6, 12e6, 250, end);
        assertEq(registry.generationOf(gen2), 2);
        assertEq(registry.ownerOf(gen2), recipient);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Superseded));
    }
}
