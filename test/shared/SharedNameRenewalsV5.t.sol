// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {SharedNameRegistryV5} from "../../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";

/// @notice Minimal auction seller illustrating how an external seller enforces a
/// bidder's maximum renewal rate at settlement before calling `sell()`.
contract CappedAuctionSeller {
    error BidderRenewalCapExceeded(uint256 actual, uint256 maxAllowed);

    SharedNameRegistryV5 public immutable registry;
    MockUSDC public immutable paymentToken;

    constructor(SharedNameRegistryV5 registry_, MockUSDC paymentToken_) {
        registry = registry_;
        paymentToken = paymentToken_;
    }

    function settle(
        bytes32 namespaceId,
        string calldata label,
        uint8 years_,
        address winner,
        uint256 bidPrice,
        uint256 bidderMaxRenewal
    ) external returns (uint256 tokenId) {
        (, uint256 renewal) = registry.priceOf(namespaceId, label);
        if (renewal > bidderMaxRenewal) revert BidderRenewalCapExceeded(renewal, bidderMaxRenewal);
        if (bidPrice != 0) paymentToken.approve(address(registry), bidPrice);
        return registry.sell(namespaceId, label, years_, winner, bidPrice);
    }
}

/// @notice Rejecting ERC-721 receiver to verify failed mints roll back balances,
/// credits, counters, generation, and any prior generation burn.
contract RejectingReceiver {}

contract SharedNameRenewalsV5Test is SharedNameRegistryV5TestBase {
    uint256 internal constant NFS = type(uint256).max;
    uint256 internal constant MAX_U128 = type(uint128).max;

    string internal constant ONE_EMOJI = "xn--qg8h"; // 8 bytes, 1 visible char
    string internal constant EIGHT_EMOJI = "xn--r7hz259nkba10bxcg75wozd"; // 8 visible chars
    string internal constant NINE_MIXED = "xn--nightowl-mx15g"; // 9 visible chars
    string internal constant LONGEST_EMOJI = "xn--1-2sn79w2xa4388nla07qpdx1dncvem88f85a00gzshxprzhai6gta8d13c"; // 19 visible

    address internal op = makeAddr("renew-op");
    address internal newOp = makeAddr("renew-op-2");
    address internal payee = makeAddr("renew-payee");
    address internal newPayee = makeAddr("renew-payee-2");
    address internal buyer = makeAddr("renew-buyer");
    address internal buyer2 = makeAddr("renew-buyer-2");
    address internal seller = makeAddr("renew-seller");

    event LengthPricesChanged(bytes32 indexed namespaceId, IShared.PriceTier[] prices, uint64 policyRevision);
    event PremiumPriceSet(
        bytes32 indexed namespaceId,
        bytes32 indexed nameKey,
        string label,
        uint256 price,
        uint256 annualRenewalPrice,
        uint64 policyRevision
    );
    event RevenueCredited(bytes32 indexed namespaceId, address indexed payee, uint256 payeeShare, uint256 pirateShare);

    function _oneStr(string memory v) private pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = v;
    }

    function _oneAddr(address v) private pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = v;
    }

    function _oneTier(uint256 p, uint256 r) private pure returns (IShared.PriceTier[] memory out) {
        out = new IShared.PriceTier[](1);
        out[0] = IShared.PriceTier(p, r);
    }

    function _onePrem(string memory l, uint256 p, uint256 r) private pure returns (IShared.LabelPrice[] memory out) {
        out = new IShared.LabelPrice[](1);
        out[0] = IShared.LabelPrice(l, p, r);
    }

    function _fund(address who, uint256 amount) private {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(registry), type(uint256).max);
    }

    function _openTld(string memory tld, uint16 feeBps) private returns (bytes32 id) {
        id = _namespaceWith(tld, false, op, payee, feeBps, 730 days, 8);
        uint64 nowTs = uint64(vm.getBlockTimestamp());
        vm.prank(admin);
        registry.attestNamespace(
            id,
            keccak256("fixture-hns-authorization"),
            keccak256("renew-proof"),
            nowTs,
            nowTs + 730 days,
            true,
            bytes32(0)
        );
    }

    function _refreshTld(bytes32 id, bytes32 ev) private {
        uint64 nowTs = uint64(vm.getBlockTimestamp());
        IShared.Authority memory a = registry.authority(id);
        vm.prank(refresher);
        registry.refreshNamespace(
            id, keccak256("fixture-hns-authorization"), ev, nowTs, nowTs + 730 days, a.revision, a.freshnessVersion
        );
    }

    // ------------------------------------------------------------------
    // 1. Low first year + high renewal, same price, free/paid combinations,
    //    and quotePaid(1..5) exact equality with register()
    // ------------------------------------------------------------------

    function testLowFirstYearHighRenewalSamePriceAndZeroCombinations() public {
        bytes32 id = _openTld("pricing", 1500); // 15% platform, 85% payee
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](10);
        // Non-monotonic renewals across monotonically non-increasing primaries:
        tiers[0] = IShared.PriceTier(50e6, 200e6); // 1L: low first year (50), high renewal (200)
        tiers[1] = IShared.PriceTier(40e6, 40e6); // 2L: same price both years
        tiers[2] = IShared.PriceTier(30e6, 0); // 3L: paid first year, free renewal forever
        tiers[3] = IShared.PriceTier(20e6, 15e6); // 4L
        tiers[4] = IShared.PriceTier(10e6, 25e6); // 5L (higher renewal than 4L!)
        tiers[5] = IShared.PriceTier(5e6, 5e6); // 6L
        tiers[6] = IShared.PriceTier(1e6, 50e6); // 7L: $1 first year, $50 renewal
        tiers[7] = IShared.PriceTier(NFS, 3e6); // 8L: free first year, $3 renewal
        tiers[8] = IShared.PriceTier(NFS, 1e6); // 9L: free first year, $1 renewal
        tiers[9] = IShared.PriceTier(NFS, 0); // 10L+: free first year, free renewal

        vm.startPrank(op);
        registry.setLengthPrices(id, tiers);
        registry.setPremiumPrices(id, _onePrem("vipname", 7e6, 99e6));
        registry.setSalesEnabled(id, true);
        vm.stopPrank();

        _fund(buyer, 5_000e6);

        // Low first year ($1) + high renewal ($50): quotePaid 1..5 equals register() exact charge!
        {
            string[5] memory labels7 = ["seven01", "seven02", "seven03", "seven04", "seven05"];
            for (uint8 y = 1; y <= 5; ++y) {
                IShared.PaidQuote memory pq = registry.quotePaid(id, labels7[y - 1], y);
                assertTrue(pq.purchasable);
                assertEq(pq.primaryPrice, 1e6);
                assertEq(pq.annualRenewalPrice, 50e6);
                uint256 expectedCost = 1e6 + uint256(y - 1) * 50e6;
                assertEq(pq.totalCost, expectedCost);

                uint256 balBefore = token.balanceOf(buyer);
                vm.prank(buyer);
                uint256 tid = registry.register(
                    id, labels7[y - 1], y, buyer, pq.totalCost, pq.annualRenewalPrice, vm.getBlockTimestamp()
                );
                assertEq(balBefore - token.balanceOf(buyer), expectedCost);
                assertEq(registry.lockedRenewalPrice(tid), 50e6);
                assertEq(registry.expiresAt(tid), vm.getBlockTimestamp() + uint256(y) * 365 days);
            }

            // Renew a 7L token for 2 years: exact 2 * $50 = $100, split 15% / 85%.
            (uint256 tok7,,) = registry.currentToken(id, "seven01");
            uint256 pBefore = registry.pirateOwed();
            uint256 oBefore = registry.owedBalance(payee);
            uint256 bBefore = token.balanceOf(buyer);
            vm.prank(buyer);
            registry.renew(tok7, 2, 100e6, vm.getBlockTimestamp());
            assertEq(bBefore - token.balanceOf(buyer), 100e6);
            assertEq(registry.pirateOwed() - pBefore, 15e6);
            assertEq(registry.owedBalance(payee) - oBefore, 85e6);
        }

        // Same price both years (2L: 40 first, 40 renewal) + custom premium (vipname: 7 first, 99 renewal).
        {
            vm.startPrank(buyer);
            uint256 tok2 = registry.register(id, "ab", 1, buyer, 40e6, 40e6, vm.getBlockTimestamp());
            uint256 tokVip = registry.register(id, "vipname", 2, buyer, 7e6 + 99e6, 99e6, vm.getBlockTimestamp());
            vm.stopPrank();
            assertEq(registry.lockedRenewalPrice(tok2), 40e6);
            assertEq(registry.lockedRenewalPrice(tokVip), 99e6);
            uint256 b2 = token.balanceOf(buyer);
            vm.startPrank(buyer);
            registry.renew(tok2, 1, 40e6, vm.getBlockTimestamp());
            registry.renew(tokVip, 1, 99e6, vm.getBlockTimestamp());
            vm.stopPrank();
            assertEq(b2 - token.balanceOf(buyer), 139e6);
        }

        // Paid first year ($30) with free renewal ($0): 5 years costs $30; third party with 0 balance & 0 allowance renews free!
        address penniless = makeAddr("zero-balance-zero-allowance");
        {
            IShared.PaidQuote memory pq3 = registry.quotePaid(id, "abc", 5);
            assertEq(pq3.totalCost, 30e6);
            assertEq(pq3.annualRenewalPrice, 0);
            uint256 b3 = token.balanceOf(buyer);
            vm.prank(buyer);
            uint256 tok3 = registry.register(id, "abc", 5, buyer, 30e6, 0, vm.getBlockTimestamp());
            assertEq(b3 - token.balanceOf(buyer), 30e6);
            assertEq(registry.lockedRenewalPrice(tok3), 0);

            assertEq(token.balanceOf(penniless), 0);
            assertEq(token.allowance(penniless, address(registry)), 0);
            uint256 regBalBefore = token.balanceOf(address(registry));
            uint256 pBeforeZero = registry.pirateOwed();
            uint256 oBeforeZero = registry.owedBalance(payee);
            vm.prank(penniless);
            registry.renew(tok3, 5, 0, vm.getBlockTimestamp()); // total 10 years (MAX_REMAINING)
            assertEq(token.balanceOf(address(registry)), regBalBefore);
            assertEq(registry.pirateOwed(), pBeforeZero);
            assertEq(registry.owedBalance(payee), oBeforeZero);
            // TermTooLong still applies on free renewal!
            vm.prank(penniless);
            vm.expectRevert(IShared.TermTooLong.selector);
            registry.renew(tok3, 1, 0, vm.getBlockTimestamp());
        }

        // Free claims on lengths 8 ($3), 9 ($1), 10+ ($0) and emoji counted in visible chars (8 vs 9 vs 19):
        {
            uint256 free8 = _submit(_claimFor(id, COMMUNITY, "eightchr", holder));
            uint256 free9 = _submit(_claimFor(id, COMMUNITY, "ninechars", holder));
            uint256 free10 = _submit(_claimFor(id, COMMUNITY, "tencharact", holder));
            uint256 free11 = _submit(_claimFor(id, COMMUNITY, "elevenchars", holder));
            uint256 free63 = _submit(
                _claimFor(id, COMMUNITY, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", holder)
            );
            uint256 freeEmoji8 = _submit(_claimFor(id, COMMUNITY, EIGHT_EMOJI, holder));
            uint256 freeEmoji9 = _submit(_claimFor(id, COMMUNITY, NINE_MIXED, holder));
            uint256 freeEmoji19 = _submit(_claimFor(id, COMMUNITY, LONGEST_EMOJI, holder));

            assertEq(registry.lockedRenewalPrice(free8), 3e6);
            assertEq(registry.lockedRenewalPrice(free9), 1e6);
            assertEq(registry.lockedRenewalPrice(free10), 0);
            assertEq(registry.lockedRenewalPrice(free11), 0);
            assertEq(registry.lockedRenewalPrice(free63), 0);
            assertEq(registry.lockedRenewalPrice(freeEmoji8), 3e6);
            assertEq(registry.lockedRenewalPrice(freeEmoji9), 1e6);
            assertEq(registry.lockedRenewalPrice(freeEmoji19), 0);

            // Renew free8 ($3) and free10 ($0 with penniless caller)
            vm.prank(buyer);
            registry.renew(free8, 1, 3e6, vm.getBlockTimestamp());
            vm.prank(penniless);
            registry.renew(free10, 1, 0, vm.getBlockTimestamp());
        }

        // One-emoji paid name (xn--qg8h, 8 ASCII bytes, 1 visible char) takes tier 1 (50 first, 200 renewal), NOT tier 8!
        {
            (uint256 e1P, uint256 e1R) = registry.priceOf(id, ONE_EMOJI);
            assertEq(e1P, 50e6);
            assertEq(e1R, 200e6);
            IShared.PaidQuote memory e1q = registry.quotePaid(id, ONE_EMOJI, 2);
            assertEq(e1q.primaryPrice, 50e6);
            assertEq(e1q.annualRenewalPrice, 200e6);
            assertEq(e1q.totalCost, 250e6);
            vm.prank(buyer);
            uint256 e1Id = registry.register(id, ONE_EMOJI, 2, buyer, 250e6, 200e6, vm.getBlockTimestamp());
            assertEq(registry.lockedRenewalPrice(e1Id), 200e6);
        }
    }

    // ------------------------------------------------------------------
    // 2. Price rises / lowers after purchase, gen-2 after Released,
    //    slippage caps (including cheaper primary + higher renewal),
    //    and largest legal pair (uint128.max, uint128.max) over 5 years
    // ------------------------------------------------------------------

    function testPriceChangesAfterPurchaseCapsMaxValuesAndFeeRounding() public {
        bytes32 id = _openTld("caps", 333); // odd bps for single-rounding check
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](2);
        tiers[0] = IShared.PriceTier(100e6, 10e6);
        tiers[1] = IShared.PriceTier(20e6, 5e6);
        vm.startPrank(op);
        registry.setLengthPrices(id, tiers);
        registry.setSalesEnabled(id, true);
        vm.stopPrank();

        _fund(buyer, 1_000e6);
        _fund(buyer2, 1_000e6);

        // First buyer locks 5e6 renewal on "alpha".
        vm.prank(buyer);
        uint256 id1 = registry.register(id, "alpha", 1, buyer, 20e6, 5e6, vm.getBlockTimestamp());
        assertEq(registry.lockedRenewalPrice(id1), 5e6);

        // Operator raises renewal to 40e6, lowers primary to 10e6 (offsetting 2-yr cost on a cheaper primary? no, 10+40 > 25):
        // Specifically test: cheaper primary (15e6) + higher renewal (10e6) -> 1-yr total cost is LOWER (15 < 20),
        // yet register MUST revert RenewalPriceAboveMax when maxAnnualRenewalPrice == 5e6!
        tiers[1] = IShared.PriceTier(15e6, 10e6);
        vm.prank(op);
        registry.setLengthPrices(id, tiers);

        vm.prank(buyer2);
        vm.expectRevert(abi.encodeWithSelector(IShared.RenewalPriceAboveMax.selector, 10e6, 5e6));
        registry.register(id, "bravo", 1, buyer2, 20e6, 5e6, vm.getBlockTimestamp());

        // Multi-year CostAboveMax: renewal (10e6) <= maxAnnualRenewalPrice (10e6), but 15 + 2*10 = 35 > maxCost 34!
        vm.prank(buyer2);
        vm.expectRevert(abi.encodeWithSelector(IShared.CostAboveMax.selector, 35e6, 34e6));
        registry.register(id, "bravo", 3, buyer2, 34e6, 10e6, vm.getBlockTimestamp());

        // Exact cap succeeds for next buyer and locks new 10e6 renewal; first holder still pays old 5e6!
        vm.prank(buyer2);
        uint256 id2 = registry.register(id, "bravo", 3, buyer2, 35e6, 10e6, vm.getBlockTimestamp());
        assertEq(registry.lockedRenewalPrice(id2), 10e6);

        // Operator then LOWERS renewal to 1e6, buyer transfers id1 to buyer2, enters grace, payee changes:
        // holder STILL pays exact locked 5e6 (no retroactive discount), credited to newPayee, old credits safe!
        tiers[1] = IShared.PriceTier(15e6, 1e6);
        vm.startPrank(op);
        registry.setLengthPrices(id, tiers);
        registry.setNamespacePayee(id, newPayee);
        vm.stopPrank();

        uint256 oldPayeeOwed = registry.owedBalance(payee);
        vm.prank(buyer);
        registry.transferFrom(buyer, buyer2, id1);
        vm.warp(registry.expiresAt(id1) + 1 days); // Grace
        assertEq(uint8(registry.status(id1)), uint8(IShared.Status.Grace));

        uint256 bBefore = token.balanceOf(buyer2);
        vm.prank(buyer2);
        registry.renew(id1, 1, 5e6, vm.getBlockTimestamp());
        assertEq(bBefore - token.balanceOf(buyer2), 5e6);
        assertEq(registry.owedBalance(payee), oldPayeeOwed);
        assertEq(registry.owedBalance(newPayee), 5e6 - (5e6 * 333) / 10_000);

        // Old payee can still withdraw its prior credits cleanly.
        registry.withdraw(payee);
        assertEq(token.balanceOf(payee), oldPayeeOwed);

        // Let id1 lapse past Grace into Released -> gen 2 locks CURRENT renewal (1e6), burns gen 1!
        vm.warp(uint256(registry.expiresAt(id1)) + 30 days);
        assertEq(uint8(registry.status(id1)), uint8(IShared.Status.Released));
        _refreshTld(id, keccak256("gen2-proof"));
        vm.prank(buyer2);
        uint256 gen2 = registry.register(id, "alpha", 1, buyer2, 15e6, 1e6, vm.getBlockTimestamp());
        assertEq(registry.generationOf(gen2), 2);
        assertEq(registry.lockedRenewalPrice(gen2), 1e6);
        assertEq(uint8(registry.status(id1)), uint8(IShared.Status.Superseded));
    }

    function testMaxPairFiveYearsAndFeeRounding() public {
        // Largest legal pair (uint128.max, uint128.max) over 5 years + bps 0, 1, 10_000 single-rounding checks:
        uint16[3] memory bpsList = [uint16(0), uint16(1), uint16(10_000)];
        string[3] memory tldList = ["max0", "max1", "max10k"];
        uint256 maxFiveYears = MAX_U128 + 4 * MAX_U128;
        for (uint256 i; i < 3; ++i) {
            bytes32 mId = _openTld(tldList[i], bpsList[i]);
            vm.startPrank(op);
            registry.setLengthPrices(mId, _oneTier(MAX_U128, MAX_U128));
            registry.setSalesEnabled(mId, true);
            vm.stopPrank();

            IShared.PaidQuote memory mq = registry.quotePaid(mId, "giant", 5);
            assertTrue(mq.purchasable);
            assertEq(mq.totalCost, maxFiveYears);

            address whale = makeAddr(string.concat("whale-", vm.toString(i)));
            _fund(whale, maxFiveYears);

            // 1 unit short on maxAnnualRenewalPrice reverts RenewalPriceAboveMax.
            vm.prank(whale);
            vm.expectRevert(abi.encodeWithSelector(IShared.RenewalPriceAboveMax.selector, MAX_U128, MAX_U128 - 1));
            registry.register(mId, "giant", 5, whale, maxFiveYears, MAX_U128 - 1, vm.getBlockTimestamp());

            // 1 unit short on maxCost reverts CostAboveMax.
            vm.prank(whale);
            vm.expectRevert(abi.encodeWithSelector(IShared.CostAboveMax.selector, maxFiveYears, maxFiveYears - 1));
            registry.register(mId, "giant", 5, whale, maxFiveYears - 1, MAX_U128, vm.getBlockTimestamp());

            // Exact cap succeeds and rounds once on the full 5-year charge.
            uint256 p0 = registry.pirateOwed();
            uint256 o0 = registry.owedBalance(payee);
            vm.prank(whale);
            uint256 tid = registry.register(mId, "giant", 5, whale, maxFiveYears, MAX_U128, vm.getBlockTimestamp());
            assertEq(registry.lockedRenewalPrice(tid), MAX_U128);
            uint256 expPirate = (maxFiveYears * bpsList[i]) / 10_000;
            uint256 expPayee = maxFiveYears - expPirate;
            assertEq(registry.pirateOwed() - p0, expPirate);
            assertEq(registry.owedBalance(payee) - o0, expPayee);
        }
    }

    // ------------------------------------------------------------------
    // 3. Bounds, bad final row atomicity, duplicates, clear/overwrite,
    //    shrink/regrow, clamping (10 vs 11 vs 63), and both-zero override
    // ------------------------------------------------------------------

    function testLengthTierBoundsShrinkRegrowAndClamping() public {
        bytes32 id = _openTld("bounds", 1000);
        uint64 rev0 = registry.policy(id).revision;

        // Empty length list -> InvalidPrices.
        {
            IShared.PriceTier[] memory emptyTiers = new IShared.PriceTier[](0);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setLengthPrices(id, emptyTiers);
        }

        // 11-tier list (> MAX_LENGTH_TIERS = 10) -> InvalidPrices.
        {
            IShared.PriceTier[] memory eleven = new IShared.PriceTier[](11);
            for (uint256 i; i < 11; ++i) {
                eleven[i] = IShared.PriceTier(NFS, 1e6);
            }
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setLengthPrices(id, eleven);
        }

        // Renewal = NOT_FOR_SALE or > uint128.max on CLOSED or FINITE tier, or primary > uint128.max -> InvalidPrices!
        {
            IShared.PriceTier[] memory bad = new IShared.PriceTier[](2);
            bad[0] = IShared.PriceTier(10e6, 1e6);
            bad[1] = IShared.PriceTier(NFS, NFS);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setLengthPrices(id, bad);

            bad[1] = IShared.PriceTier(NFS, MAX_U128 + 1);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setLengthPrices(id, bad);

            bad[1] = IShared.PriceTier(5e6, MAX_U128 + 1);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setLengthPrices(id, bad);

            bad[1] = IShared.PriceTier(MAX_U128 + 1, 1e6);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setLengthPrices(id, bad);
        }

        // Confirm none of the failed batches changed tiers or policy revision!
        assertEq(registry.policy(id).revision, rev0);
        assertEq(registry.lengthPrices(id).length, 1);
        assertEq(registry.lengthPrices(id)[0].annualRenewalPrice, RENEWAL_PRICE);

        // Valid 10-tier schedule: test shrink (10 -> 3) and regrow (3 -> 10) and last-row clamping at 10, 11, 63.
        IShared.PriceTier[] memory ten = new IShared.PriceTier[](10);
        for (uint256 i; i < 10; ++i) {
            ten[i] = IShared.PriceTier(i == 9 ? NFS : (10 - i) * 1e6, (i + 1) * 1e6);
        }
        vm.prank(op);
        registry.setLengthPrices(id, ten);
        assertEq(registry.lengthPrices(id).length, 10);

        {
            (uint256 p10, uint256 r10) = registry.priceOf(id, "tencharact");
            (uint256 p11, uint256 r11) = registry.priceOf(id, "elevenchars");
            (uint256 p63, uint256 r63) =
                registry.priceOf(id, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa");
            assertEq(p10, NFS);
            assertEq(r10, 10e6);
            assertEq(p11, NFS);
            assertEq(r11, 10e6);
            assertEq(p63, NFS);
            assertEq(r63, 10e6);
        }

        // Shrink 10 -> 3: lengths 3, 4, 10 all read tier 3!
        {
            IShared.PriceTier[] memory three = new IShared.PriceTier[](3);
            three[0] = IShared.PriceTier(50e6, 5e6);
            three[1] = IShared.PriceTier(25e6, 4e6);
            three[2] = IShared.PriceTier(10e6, 7e6);
            vm.prank(op);
            registry.setLengthPrices(id, three);
            assertEq(registry.lengthPrices(id).length, 3);
            (uint256 sp, uint256 sr) = registry.priceOf(id, "tencharact");
            assertEq(sp, 10e6);
            assertEq(sr, 7e6);
        }

        // Regrow 3 -> 10 restores 10 distinct rows cleanly.
        vm.prank(op);
        registry.setLengthPrices(id, ten);
        assertEq(registry.lengthPrices(id).length, 10);
        (uint256 rp, uint256 rr) = registry.priceOf(id, "tencharact");
        assertEq(rp, NFS);
        assertEq(rr, 10e6);
    }

    function testPremiumBatchAtomicityDuplicatesZeroAndClear() public {
        bytes32 id = _openTld("prembounds", 1000);
        IShared.PriceTier[] memory ten = new IShared.PriceTier[](10);
        for (uint256 i; i < 10; ++i) {
            ten[i] = IShared.PriceTier(i == 9 ? NFS : (10 - i) * 1e6, (i + 1) * 1e6);
        }
        vm.prank(op);
        registry.setLengthPrices(id, ten);

        // Premium batch validation & atomicity: empty reverts LengthMismatch; bad final row rolls back earlier rows!
        {
            IShared.LabelPrice[] memory emptyPrem = new IShared.LabelPrice[](0);
            vm.prank(op);
            vm.expectRevert(IShared.LengthMismatch.selector);
            registry.setPremiumPrices(id, emptyPrem);
        }

        uint64 revBeforeBadPrem = registry.policy(id).revision;
        {
            IShared.LabelPrice[] memory badPremBatch = new IShared.LabelPrice[](2);
            badPremBatch[0] = IShared.LabelPrice("goodone1", 12e6, 3e6);
            badPremBatch[1] = IShared.LabelPrice("badone01", NFS, NFS); // invalid renewal on blocked row
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setPremiumPrices(id, badPremBatch);

            badPremBatch[1] = IShared.LabelPrice("badone01", MAX_U128 + 1, 1e6);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setPremiumPrices(id, badPremBatch);

            badPremBatch[1] = IShared.LabelPrice("badone01", 5e6, MAX_U128 + 1);
            vm.prank(op);
            vm.expectRevert(IShared.InvalidPrices.selector);
            registry.setPremiumPrices(id, badPremBatch);
        }

        assertEq(registry.policy(id).revision, revBeforeBadPrem);
        (bool goodSet,,) = registry.premiumPriceOf(id, "goodone1");
        assertFalse(goodSet);

        // Duplicate label in one setPremiumPrices call: last row wins, revision bumps once!
        {
            IShared.LabelPrice[] memory dupBatch = new IShared.LabelPrice[](2);
            dupBatch[0] = IShared.LabelPrice("duplabel", 100e6, 50e6);
            dupBatch[1] = IShared.LabelPrice("duplabel", 25e6, 2e6);
            vm.prank(op);
            registry.setPremiumPrices(id, dupBatch);
            assertEq(registry.policy(id).revision, revBeforeBadPrem + 1);
            (bool dupSet, uint256 dupP, uint256 dupR) = registry.premiumPriceOf(id, "duplabel");
            assertTrue(dupSet);
            assertEq(dupP, 25e6);
            assertEq(dupR, 2e6);
            (uint256 effDupP, uint256 effDupR) = registry.priceOf(id, "duplabel");
            assertEq(effDupP, 25e6);
            assertEq(effDupR, 2e6);
        }

        // Overwrite to (0, 0) without clearing: distinct from absence (set == true), allows free claim with 0 renewal over paid tier 8!
        {
            vm.prank(op);
            registry.setPremiumPrices(id, _onePrem("duplabel", 0, 0));
            (bool dupSet, uint256 dupP, uint256 dupR) = registry.premiumPriceOf(id, "duplabel");
            assertTrue(dupSet);
            assertEq(dupP, 0);
            assertEq(dupR, 0);
            IShared.NameQuote memory qZero = registry.quote(id, COMMUNITY, "duplabel");
            assertTrue(qZero.issuanceEnabled);
            assertEq(qZero.initialPrice, 0);
            assertEq(qZero.paidPrice, 0);
            assertEq(qZero.annualRenewalPrice, 0);
            // quotePaid MUST report totalCost == 0 when primaryPrice == 0 (and purchasable == false)!
            IShared.PaidQuote memory pqZero = registry.quotePaid(id, "duplabel", 5);
            assertFalse(pqZero.purchasable);
            assertEq(pqZero.totalCost, 0);
            assertEq(pqZero.annualRenewalPrice, 0);
        }

        // clearPremiumPrices restores (false, 0, 0) and falls back immediately to tier 8 (3e6 primary, 8e6 renewal)!
        {
            vm.prank(op);
            registry.clearPremiumPrices(id, _oneStr("duplabel"));
            (bool dupSet, uint256 dupP, uint256 dupR) = registry.premiumPriceOf(id, "duplabel");
            assertFalse(dupSet);
            assertEq(dupP, 0);
            assertEq(dupR, 0);
            (uint256 effDupP, uint256 effDupR) = registry.priceOf(id, "duplabel");
            assertEq(effDupP, 3e6);
            assertEq(effDupR, 8e6);
            assertEq(registry.quote(id, COMMUNITY, "duplabel").annualRenewalPrice, 8e6);
            assertEq(registry.quotePaid(id, "duplabel", 1).annualRenewalPrice, 8e6);
        }
    }

    // ------------------------------------------------------------------
    // 4. Seller door with per-length & per-premium renewals, zero-price sale,
    //    auction renewal cap check at settlement, and failed-mint rollback
    // ------------------------------------------------------------------

    function testSellerDoorRenewalsAuctionCapAndRollback() public {
        bytes32 id = _openTld("sellers", 1000);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](8);
        tiers[0] = IShared.PriceTier(500e6, 55e6); // 1L -> 55e6 renewal
        tiers[1] = IShared.PriceTier(200e6, 22e6);
        tiers[2] = IShared.PriceTier(100e6, 11e6);
        tiers[3] = IShared.PriceTier(50e6, 5e6);
        tiers[4] = IShared.PriceTier(25e6, 4e6);
        tiers[5] = IShared.PriceTier(15e6, 3e6);
        tiers[6] = IShared.PriceTier(10e6, 2e6);
        tiers[7] = IShared.PriceTier(NFS, 777_000); // 8L+ closed tier -> 777_000 renewal

        CappedAuctionSeller auction = new CappedAuctionSeller(registry, token);
        _fund(seller, 5_000e6);
        _fund(address(auction), 5_000e6);
        _fund(buyer, 5_000e6);

        vm.startPrank(op);
        registry.setLengthPrices(id, tiers);
        registry.setPremiumPrices(id, _onePrem("crown", NFS, 88e6)); // blocked premium reserved to seller
        registry.setPremiumPrices(id, _onePrem("gift0", 0, 123_000)); // zero-first-year premium over paid tier
        registry.setPremiumPrices(id, _onePrem("cleared1", 99e6, 99e6));
        registry.setPremiumPrices(id, _onePrem("bidname", NFS, 10e6));
        registry.setReservations(id, _oneStr("crown"), _oneAddr(seller));
        registry.setReservations(id, _oneStr("bidname"), _oneAddr(address(auction)));
        registry.setSeller(id, seller, true);
        registry.setSeller(id, address(auction), true);
        registry.setSalesEnabled(id, true);
        vm.stopPrank();

        // 1. Blocked premium reserved to seller: 5-year sale charges EXACTLY bid price (100e6), locks 88e6 renewal!
        {
            uint256 sBal0 = token.balanceOf(seller);
            vm.prank(seller);
            uint256 crownId = registry.sell(id, "crown", 5, buyer, 100e6);
            assertEq(sBal0 - token.balanceOf(seller), 100e6);
            assertEq(registry.lockedRenewalPrice(crownId), 88e6);
            assertEq(registry.expiresAt(crownId), vm.getBlockTimestamp() + 5 * 365 days);
            uint256 bBal0 = token.balanceOf(buyer);
            vm.prank(buyer);
            registry.renew(crownId, 2, 176e6, vm.getBlockTimestamp());
            assertEq(bBal0 - token.balanceOf(buyer), 176e6);
        }

        // 2. Closed length tier (8L+): locks 777_000; 1-emoji (1 visible char) locks 55e6 (tier 1, NOT tier 8)!
        // 3. Zero-first-year premium over paid tier: locks 123_000!
        {
            vm.startPrank(seller);
            uint256 closed8Id = registry.sell(id, "eightlen", 1, buyer, 10e6);
            uint256 emoji1Id = registry.sell(id, ONE_EMOJI, 1, buyer, 10e6);
            uint256 gift0Id = registry.sell(id, "gift0", 1, buyer, 10e6);
            vm.stopPrank();
            assertEq(registry.lockedRenewalPrice(closed8Id), 777_000);
            assertEq(registry.lockedRenewalPrice(emoji1Id), 55e6);
            assertEq(registry.lockedRenewalPrice(gift0Id), 123_000);
        }

        // 4. Cleared override falls back to length tier renewal (8L -> 777_000) on sell!
        {
            vm.prank(op);
            registry.clearPremiumPrices(id, _oneStr("cleared1"));
            vm.prank(seller);
            uint256 clearedId = registry.sell(id, "cleared1", 1, buyer, 10e6);
            assertEq(registry.lockedRenewalPrice(clearedId), 777_000);
        }

        // 5. Price == 0 sale: consumes 1 namespace claim and 0 scope claims, transfers 0 tokens, locks tier renewal!
        {
            uint64 nsClaimsBefore = registry.policy(id).totalClaims;
            uint64 scopeClaimsBefore = registry.scope(id, COMMUNITY).totalClaims;
            uint256 sBalZero = token.balanceOf(seller);
            vm.prank(seller);
            uint256 coinId = registry.sell(id, "abc", 1, buyer, 0); // 3L -> 11e6 renewal
            assertEq(token.balanceOf(seller), sBalZero);
            assertEq(registry.policy(id).totalClaims, nsClaimsBefore + 1);
            assertEq(registry.scope(id, COMMUNITY).totalClaims, scopeClaimsBefore);
            assertEq(registry.lockedRenewalPrice(coinId), 11e6);
        }

        // 6. Auction seller enforces bidder's renewal ceiling: operator reprices renewal above cap -> reverts!
        {
            vm.prank(op);
            registry.setPremiumPrices(id, _onePrem("bidname", NFS, 25e6));
            vm.expectRevert(abi.encodeWithSelector(CappedAuctionSeller.BidderRenewalCapExceeded.selector, 25e6, 10e6));
            auction.settle(id, "bidname", 1, buyer, 500e6, 10e6);

            // When renewal is within bidder's cap, auction settles cleanly and locks 25e6.
            uint256 aucId = auction.settle(id, "bidname", 1, buyer, 500e6, 25e6);
            assertEq(registry.ownerOf(aucId), buyer);
            assertEq(registry.lockedRenewalPrice(aucId), 25e6);
        }

        // 7. Failed mint (ERC-721 receiver rejects) rolls back balances, credits, counters, generation, and prior burn!
        {
            uint256 gen1 = _submit(_claimFor(id, COMMUNITY, "rollback", holder));
            vm.warp(uint256(registry.expiresAt(gen1)) + 30 days);
            assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Released));
            _refreshTld(id, keccak256("rb-proof"));

            RejectingReceiver badRecv = new RejectingReceiver();
            uint256 sBalSnap = token.balanceOf(seller);
            uint256 pOwedSnap = registry.pirateOwed();
            uint256 oOwedSnap = registry.owedBalance(payee);
            uint64 claimsSnap = registry.policy(id).totalClaims;

            vm.prank(seller);
            vm.expectRevert();
            registry.sell(id, "rollback", 1, address(badRecv), 50e6);

            vm.prank(seller);
            vm.expectRevert();
            registry.sell(id, "rollback", 1, address(badRecv), 0);

            // Everything rolled back: gen-1 still exists (unburned), generation still 1, balances/credits/claims unchanged!
            assertEq(registry.ownerOf(gen1), holder);
            (, uint64 curGen, IShared.Status curSt) = registry.currentToken(id, "rollback");
            assertEq(curGen, 1);
            assertEq(uint8(curSt), uint8(IShared.Status.Released));
            assertEq(token.balanceOf(seller), sBalSnap);
            assertEq(registry.pirateOwed(), pOwedSnap);
            assertEq(registry.owedBalance(payee), oOwedSnap);
            assertEq(registry.policy(id).totalClaims, claimsSnap);
        }
    }

    // ------------------------------------------------------------------
    // 5. Operator replacement twice (retire + keep), LengthPricesChanged events,
    //    imported terms unaffected by live tier edits, and two TLDs independent
    // ------------------------------------------------------------------

    function testOperatorRetireEventsImportedTermsAndTwoTlds() public {
        // Imported token before opening keeps exact imported renewal even after live tier changes.
        {
            bytes32 migNs = _namespaceWith("migrated", true, op, payee, 1000, 730 days, 8);
            IShared.ImportedName[] memory imp = new IShared.ImportedName[](1);
            imp[0] = IShared.ImportedName({
                label: "legacyname",
                holder: holder,
                expiry: uint64(vm.getBlockTimestamp() + 365 days),
                annualRenewalPrice: 4_321_000,
                records: new IShared.ImportedRecord[](0)
            });
            vm.startPrank(admin);
            registry.importNames(migNs, imp);
            registry.attestNamespace(
                migNs,
                keccak256("fixture-hns-authorization"),
                keccak256("mig-open"),
                uint64(vm.getBlockTimestamp()),
                uint64(vm.getBlockTimestamp() + 365 days),
                true,
                keccak256("manifest")
            );
            vm.stopPrank();
            vm.prank(op);
            registry.setLengthPrices(migNs, _oneTier(NFS, 100_000));
            (uint256 impId,,) = registry.currentToken(migNs, "legacyname");
            assertEq(registry.lockedRenewalPrice(impId), 4_321_000);
            _fund(holder, 10e6);
            uint256 hBal = token.balanceOf(holder);
            vm.prank(holder);
            registry.renew(impId, 1, 4_321_000, vm.getBlockTimestamp());
            assertEq(hBal - token.balanceOf(holder), 4_321_000);
        }

        // Two independent TLDs: retire one twice, confirm LengthPricesChanged emits the real reset tier,
        // and confirm the second TLD's same-label renewal schedule is untouched.
        {
            bytes32 tld1 = _openTld("one", 1000);
            bytes32 tld2 = _openTld("two", 1000);
            vm.startPrank(op);
            registry.setLengthPrices(tld1, _oneTier(10e6, 9e6));
            registry.setPremiumPrices(tld1, _onePrem("shared", 50e6, 40e6));
            registry.setLengthPrices(tld2, _oneTier(20e6, 8e6));
            registry.setPremiumPrices(tld2, _onePrem("shared", 60e6, 30e6));
            vm.stopPrank();

            // First retire on tld1 resets length tier to (NOT_FOR_SALE, 1_500_000) and clears premium renewal.
            uint64 nextRev = registry.policy(tld1).revision + 1;
            vm.expectEmit(true, false, false, true, address(registry));
            emit LengthPricesChanged(tld1, _oneTier(NFS, 1_500_000), nextRev);
            vm.prank(admin);
            registry.setNamespaceOperator(tld1, newOp, newPayee, 1_500_000, true);

            (uint256 p1, uint256 r1) = registry.priceOf(tld1, "shared");
            assertEq(p1, NFS);
            assertEq(r1, 1_500_000);

            // Second retire on tld1 resets to (NOT_FOR_SALE, 0).
            vm.prank(newOp);
            registry.setPremiumPrices(tld1, _onePrem("shared", 70e6, 7e6));
            vm.prank(admin);
            registry.setNamespaceOperator(tld1, op, payee, 0, true);
            (p1, r1) = registry.priceOf(tld1, "shared");
            assertEq(p1, NFS);
            assertEq(r1, 0);

            // tld2 is completely unaffected!
            (uint256 p2, uint256 r2) = registry.priceOf(tld2, "shared");
            assertEq(p2, 60e6);
            assertEq(r2, 30e6);
        }
    }
}
