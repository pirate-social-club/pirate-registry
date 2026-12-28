// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC4906} from "@openzeppelin/contracts/interfaces/IERC4906.sol";
import {SharedNameRegistryV5} from "../../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";
import {RecordKeys} from "../../src/RecordKeys.sol";

contract TransferProbeReceiverV5 is IERC721Receiver {
    SharedNameRegistryV5 public immutable target;
    bytes32 public immutable probeKey;
    address public managerDuringCallback;
    uint64 public versionDuringCallback;
    bytes public recordDuringCallback;
    bool public callbackRan;

    constructor(SharedNameRegistryV5 target_, bytes32 probeKey_) {
        target = target_;
        probeKey = probeKey_;
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external returns (bytes4) {
        callbackRan = true;
        managerDuringCallback = target.recordManager(tokenId);
        versionDuringCallback = target.recordVersion(tokenId);
        recordDuringCallback = target.record(tokenId, probeKey);
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract SharedNameLaunchV5Test is SharedNameRegistryV5TestBase {
    uint256 internal constant NFS = type(uint256).max;

    address internal communityOperator = makeAddr("community-operator");
    address internal communityPayee = makeAddr("community-payee");
    address internal otherPayee = makeAddr("other-payee");
    address internal buyer = makeAddr("paid-buyer");
    address internal memberA = makeAddr("member-community-a");
    address internal memberB = makeAddr("member-community-b");

    function _oneTier(uint256 primary, uint256 renewal) private pure returns (IShared.PriceTier[] memory out) {
        out = new IShared.PriceTier[](1);
        out[0] = IShared.PriceTier(primary, renewal);
    }

    function _onePrem(string memory label, uint256 primary, uint256 renewal)
        private
        pure
        returns (IShared.LabelPrice[] memory out)
    {
        out = new IShared.LabelPrice[](1);
        out[0] = IShared.LabelPrice(label, primary, renewal);
    }

    function _oneStr(string memory value) private pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = value;
    }

    function _oneAddr(address value) private pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = value;
    }

    function _fundBuyer(address who, uint256 amount) private {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(registry), type(uint256).max);
    }

    function _admitCommunityTld(string memory tld, uint16 pirateFeeBps) private returns (bytes32 id) {
        id = _namespaceWith(tld, false, communityOperator, communityPayee, pirateFeeBps, 30 days, 8);
    }

    // ------------------------------------------------------------------
    // Acceptance 1: One platform scope serves multiple communities on .pirate;
    // same label under another TLD belongs to a different holder.
    // ------------------------------------------------------------------

    function testAcceptance1_PlatformScopeMultiCommunityAndCrossTldUniqueness() public {
        bytes32 pirateNs = _namespaceWith("pirate", false, admin, treasury, 10_000, 14 days, 8);
        bytes32 secondNs = _admitCommunityTld("clubtld", 1500);

        // Launch defaults: sales disabled and length tier closed to paid sale,
        // while 8+ free claims are eligible with the seeded renewal rate.
        assertFalse(registry.saleConfig(pirateNs).salesEnabled);
        IShared.PriceTier[] memory tiers = registry.lengthPrices(pirateNs);
        assertEq(tiers.length, 1);
        assertEq(tiers[0].primaryPrice, NFS);
        assertEq(tiers[0].annualRenewalPrice, RENEWAL_PRICE);
        (uint256 p0, uint256 r0) = registry.priceOf(pirateNs, "memberone");
        assertEq(p0, NFS);
        assertEq(r0, RENEWAL_PRICE);

        // Two members from different communities claim through the single platform scope
        // without any recipient signature.
        uint256 idA = _submit(_claimFor(pirateNs, COMMUNITY, "memberone", memberA));
        uint256 idB = _submit(_claimFor(pirateNs, COMMUNITY, "membertwo", memberB));
        assertEq(registry.ownerOf(idA), memberA);
        assertEq(registry.ownerOf(idB), memberB);
        assertEq(registry.namespaceOf(idA), pirateNs);
        assertEq(registry.namespaceOf(idB), pirateNs);

        // Same label under a second TLD goes to a different holder.
        uint256 secondId = _submit(_claimFor(secondNs, COMMUNITY, "memberone", stranger));
        assertEq(registry.ownerOf(secondId), stranger);
        assertNotEq(secondId, idA);
        assertEq(registry.ownerOf(idA), memberA);
    }

    // ------------------------------------------------------------------
    // Acceptance 2: Community operator pricing, paid registration, split,
    // pull withdrawals, and operator isolation against .pirate & governance.
    // ------------------------------------------------------------------

    function testAcceptance2_PaidSaleSplitWithdrawAndOperatorIsolation() public {
        bytes32 pirateNs = _namespaceWith("pirate", false, admin, treasury, 10_000, 14 days, 8);
        bytes32 communityNs = _admitCommunityTld("music", 1500); // 15% Pirate, 85% community payee

        // Before sales are enabled, register reverts SalesDisabled.
        _fundBuyer(buyer, 500e6);
        vm.prank(buyer);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.register(communityNs, "four", 1, buyer, 100e6, RENEWAL_PRICE, vm.getBlockTimestamp());

        // Operator configures 1..3 closed, 4-char = 50e6, 5..7 = 20e6, 8+ closed (free-only).
        IShared.PriceTier[] memory prices = new IShared.PriceTier[](8);
        prices[0] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        prices[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        prices[2] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        prices[3] = IShared.PriceTier(50e6, RENEWAL_PRICE);
        prices[4] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        prices[5] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        prices[6] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        prices[7] = IShared.PriceTier(NFS, RENEWAL_PRICE);

        uint64 revBefore = registry.policy(communityNs).revision;
        vm.startPrank(communityOperator);
        registry.setLengthPrices(communityNs, prices);
        registry.setSalesEnabled(communityNs, true);
        vm.stopPrank();
        assertEq(registry.policy(communityNs).revision, revBefore + 2);

        // Paid quote exposes primaryPrice, annualRenewalPrice and extra-year totalCost.
        IShared.PaidQuote memory pq = registry.quotePaid(communityNs, "four", 2);
        assertTrue(pq.purchasable);
        assertEq(pq.primaryPrice, 50e6);
        assertEq(pq.annualRenewalPrice, RENEWAL_PRICE);
        assertEq(pq.totalCost, 50e6 + RENEWAL_PRICE);
        assertEq(pq.pirateFeeBps, 1500);
        assertEq(pq.payee, communityPayee);

        // 8-char closed sale tier is still free-claimable, not publicly purchasable.
        assertFalse(registry.quotePaid(communityNs, "eightchr", 1).purchasable);
        assertTrue(registry.quote(communityNs, COMMUNITY, "eightchr").issuanceEnabled);

        // Buyer registers 4-char name for 2 years: year 1 at 50e6 primary + year 2 at 0.10e6 renewal.
        // 50,100,000 splits 15% Pirate (7,515,000) / 85% communityPayee (42,585,000).
        vm.prank(buyer);
        uint256 tokenId = registry.register(
            communityNs, "four", 2, buyer, 50e6 + RENEWAL_PRICE, RENEWAL_PRICE, vm.getBlockTimestamp()
        );
        assertEq(registry.ownerOf(tokenId), buyer);
        assertEq(registry.lockedRenewalPrice(tokenId), RENEWAL_PRICE);
        assertEq(registry.expiresAt(tokenId), vm.getBlockTimestamp() + 2 * 365 days);
        assertEq(registry.pirateOwed(), 7_515_000);
        assertEq(registry.owedBalance(communityPayee), 42_585_000);
        assertEq(registry.totalPayeeOwed(), 42_585_000);

        // Anyone may trigger withdrawals; each side receives its exact share.
        vm.prank(stranger);
        uint256 pulled = registry.withdraw(communityPayee);
        assertEq(pulled, 42_585_000);
        assertEq(token.balanceOf(communityPayee), 42_585_000);
        assertEq(registry.owedBalance(communityPayee), 0);
        assertEq(registry.totalPayeeOwed(), 0);

        vm.prank(stranger);
        registry.sweep();
        assertEq(token.balanceOf(treasury), 7_515_000);
        assertEq(registry.pirateOwed(), 0);

        // Operator tries every power against .pirate and every governance power -> all revert Unauthorized.
        vm.startPrank(communityOperator);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setLengthPrices(pirateNs, _oneTier(10e6, RENEWAL_PRICE));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setPremiumPrices(pirateNs, _onePrem("memberone", 10e6, RENEWAL_PRICE));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.clearPremiumPrices(pirateNs, _oneStr("memberone"));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setReservations(pirateNs, _oneStr("memberone"), _oneAddr(communityOperator));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(pirateNs, true);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespacePayee(pirateNs, communityPayee);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.configurePolicy(communityNs, 999, 1);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setPirateFeeBps(communityNs, 0);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(communityNs, stranger, communityPayee, RENEWAL_PRICE, true);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceIssuance(communityNs, false);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.revokeScope(communityNs, COMMUNITY, 1);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setRefresher(communityOperator);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setTreasury(communityOperator);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.transferAdmin(communityOperator);
        vm.stopPrank();

        // Even Pirate admin cannot invoke operator setters while communityOperator holds the slot.
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(communityNs, false);
    }

    function testPositiveLengthTierBlocksFreeClaimsEvenWhileSalesPaused() public {
        bytes32 communityNs = _admitCommunityTld("paused", 1000);
        IShared.PriceTier[] memory prices = new IShared.PriceTier[](8);
        for (uint256 i; i < 7; ++i) {
            prices[i] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        }
        prices[7] = IShared.PriceTier(10e6, RENEWAL_PRICE); // positive price for 8+ labels while salesEnabled remains false

        vm.prank(communityOperator);
        registry.setLengthPrices(communityNs, prices);
        assertFalse(registry.saleConfig(communityNs).salesEnabled);

        IShared.NameQuote memory q = registry.quote(communityNs, COMMUNITY, "eightchr");
        assertEq(q.initialPrice, 10e6);
        assertEq(q.paidPrice, 10e6);
        assertFalse(q.issuanceEnabled);
        assertFalse(q.salesEnabled);

        _expectSubmit(IShared.NotFree.selector, _claimFor(communityNs, COMMUNITY, "eightchr", holder));

        // Setting a 0-price premium overrides the positive length tier for scoped free claim,
        // while still disallowing permissionless public register (which requires a positive price).
        vm.startPrank(communityOperator);
        registry.setPremiumPrices(communityNs, _onePrem("eightchr", 0, RENEWAL_PRICE));
        registry.setSalesEnabled(communityNs, true);
        vm.stopPrank();

        assertFalse(registry.quotePaid(communityNs, "eightchr", 1).purchasable);
        assertEq(registry.quotePaid(communityNs, "eightchr", 3).totalCost, 0);
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(communityNs, "eightchr", 1, buyer, type(uint256).max, RENEWAL_PRICE, vm.getBlockTimestamp());

        assertTrue(registry.quote(communityNs, COMMUNITY, "eightchr").issuanceEnabled);
        assertEq(registry.ownerOf(_submit(_claimFor(communityNs, COMMUNITY, "eightchr", holder))), holder);
    }

    function testExplicitLabelBlockDistinguishedFromClosedLengthTierAndBatchRevisions() public {
        bytes32 communityNs = _admitCommunityTld("blocks", 1000);

        // Zero price in length tier is rejected (public sales require strictly positive prices).
        vm.prank(communityOperator);
        vm.expectRevert(IShared.InvalidPrices.selector);
        registry.setLengthPrices(communityNs, _oneTier(0, RENEWAL_PRICE));

        // Rising finite prices across NOT_FOR_SALE gaps are rejected.
        IShared.PriceTier[] memory bad = new IShared.PriceTier[](3);
        bad[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        bad[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        bad[2] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        vm.prank(communityOperator);
        vm.expectRevert(IShared.InvalidPrices.selector);
        registry.setLengthPrices(communityNs, bad);

        // Batch setPremiumPrices advances policy revision ONCE across multiple labels.
        string[] memory labels = new string[](2);
        labels[0] = "official1";
        labels[1] = "official2";
        IShared.LabelPrice[] memory entries = new IShared.LabelPrice[](2);
        entries[0] = IShared.LabelPrice("official1", NFS, RENEWAL_PRICE);
        entries[1] = IShared.LabelPrice("official2", 25e6, RENEWAL_PRICE);

        uint64 rev0 = registry.policy(communityNs).revision;
        vm.prank(communityOperator);
        registry.setPremiumPrices(communityNs, entries);
        assertEq(registry.policy(communityNs).revision, rev0 + 1);

        // Explicit NOT_FOR_SALE premium blocks free claim, unlike default closed length tier.
        assertFalse(registry.quote(communityNs, COMMUNITY, "official1").issuanceEnabled);
        assertEq(registry.quote(communityNs, COMMUNITY, "official1").initialPrice, NFS);
        _expectSubmit(IShared.NotFree.selector, _claimFor(communityNs, COMMUNITY, "official1", holder));
        assertTrue(registry.quote(communityNs, COMMUNITY, "unblocked").issuanceEnabled);

        // Batch clearPremiumPrices advances policy revision ONCE and restores free eligibility.
        vm.prank(communityOperator);
        registry.clearPremiumPrices(communityNs, labels);
        assertEq(registry.policy(communityNs).revision, rev0 + 2);
        assertTrue(registry.quote(communityNs, COMMUNITY, "official1").issuanceEnabled);

        // Batch setReservations advances policy revision ONCE.
        address[] memory claimants = new address[](2);
        claimants[0] = memberA;
        claimants[1] = memberB;
        vm.prank(communityOperator);
        registry.setReservations(communityNs, labels, claimants);
        assertEq(registry.policy(communityNs).revision, rev0 + 3);
        assertEq(registry.reservedFor(communityNs, "official1"), memberA);
        _expectSubmit(
            abi.encodeWithSelector(IShared.Reserved.selector, memberA),
            _claimFor(communityNs, COMMUNITY, "official1", memberB)
        );
        assertEq(registry.ownerOf(_submit(_claimFor(communityNs, COMMUNITY, "official1", memberA))), memberA);
    }

    function testRevenueIsolationBlacklistedPayeeFeeReductionAndPayeeChange() public {
        bytes32 nsA = _namespaceWith("tlda", false, communityOperator, communityPayee, 2000, 7 days, 8);
        bytes32 nsB = _namespaceWith("tldb", false, communityOperator, otherPayee, 1000, 7 days, 8);

        vm.startPrank(communityOperator);
        registry.setLengthPrices(nsA, _oneTier(100e6, RENEWAL_PRICE));
        registry.setSalesEnabled(nsA, true);
        registry.setLengthPrices(nsB, _oneTier(100e6, RENEWAL_PRICE));
        registry.setSalesEnabled(nsB, true);
        vm.stopPrank();

        // Pirate fee share can only go down, never up or equal.
        vm.startPrank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setPirateFeeBps(nsA, 2000);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setPirateFeeBps(nsA, 2500);
        registry.setPirateFeeBps(nsA, 1000); // reduced from 20% to 10%
        vm.stopPrank();

        // Blacklist communityPayee BEFORE purchase: purchases & renewals still succeed!
        token.setBlacklisted(communityPayee, true);
        _fundBuyer(buyer, 500e6);

        vm.startPrank(buyer);
        uint256 idA = registry.register(nsA, "alpha", 1, buyer, 100e6, RENEWAL_PRICE, vm.getBlockTimestamp());
        registry.register(nsB, "alpha", 1, buyer, 100e6, RENEWAL_PRICE, vm.getBlockTimestamp());
        vm.stopPrank();

        assertEq(registry.owedBalance(communityPayee), 90e6);
        assertEq(registry.owedBalance(otherPayee), 90e6);
        assertEq(registry.pirateOwed(), 20e6);
        assertEq(registry.totalPayeeOwed(), 180e6);

        // Changing payee after earning does NOT redirect communityPayee's 90e6.
        address replacementPayee = makeAddr("replacement-payee");
        vm.prank(communityOperator);
        registry.setNamespacePayee(nsA, replacementPayee);
        assertEq(registry.owedBalance(communityPayee), 90e6);
        assertEq(registry.owedBalance(replacementPayee), 0);

        // Future renewal goes to replacementPayee at locked RENEWAL_PRICE (100_000 -> 10k Pirate / 90k payee),
        // even if sales are paused and authority lapses!
        vm.prank(communityOperator);
        registry.setSalesEnabled(nsA, false);
        vm.warp(registry.authority(nsA).validUntil + 1);
        vm.prank(buyer);
        registry.renew(idA, 1, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(replacementPayee), 90_000);
        assertEq(registry.owedBalance(communityPayee), 90e6);
        assertEq(registry.pirateOwed(), 20e6 + 10_000);

        // Withdrawing blacklisted communityPayee reverts and retains its credit intact.
        vm.expectRevert(bytes("Blacklistable: account is blacklisted"));
        registry.withdraw(communityPayee);
        assertEq(registry.owedBalance(communityPayee), 90e6);

        // Unrelated payees and Pirate (plus unsolicited deposit) withdraw cleanly.
        token.mint(address(registry), 7e6);
        registry.withdraw(otherPayee);
        registry.withdraw(replacementPayee);
        registry.sweep();
        assertEq(token.balanceOf(otherPayee), 90e6);
        assertEq(token.balanceOf(replacementPayee), 90_000);
        assertEq(token.balanceOf(treasury), 27e6 + 10_000);
        assertEq(registry.owedBalance(communityPayee), 90e6);
        assertEq(registry.totalPayeeOwed(), 90e6);
        assertEq(token.balanceOf(address(registry)), 90e6);

        // Once unblacklisted, communityPayee's retained credit withdraws in full.
        token.setBlacklisted(communityPayee, false);
        registry.withdraw(communityPayee);
        assertEq(token.balanceOf(communityPayee), 90e6);
        assertEq(registry.totalPayeeOwed(), 0);
        assertEq(token.balanceOf(address(registry)), 0);
    }

    // ------------------------------------------------------------------
    // Authority rebinding, 30-day lifetime ceiling and refresher boundaries
    // ------------------------------------------------------------------

    function testRebindClearsOperatorDisablesSalesSetsNewPayeeAndPreservesOwed() public {
        bytes32 communityNs = _admitCommunityTld("rebind", 1000);
        vm.startPrank(communityOperator);
        registry.setLengthPrices(communityNs, _oneTier(100e6, RENEWAL_PRICE));
        registry.setSalesEnabled(communityNs, true);
        vm.stopPrank();

        _fundBuyer(buyer, 300e6);
        vm.prank(buyer);
        uint256 id = registry.register(communityNs, "name", 1, buyer, 100e6, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(communityPayee), 90e6);

        // attestNamespace refuses changing an existing authority hash.
        vm.prank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.attestNamespace(
            communityNs,
            keccak256("new-tld-owner-epoch"),
            keccak256("proof-2"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 30 days),
            true,
            bytes32(0)
        );

        // rebindNamespace transitions authority hash, clears operator, disables sales,
        // requires explicit newPayee for future renewals, and preserves prior owed balance.
        address newOwnerPayee = makeAddr("new-owner-payee");
        vm.prank(admin);
        registry.rebindNamespace(
            communityNs,
            keccak256("new-tld-owner-epoch"),
            keccak256("proof-2"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 30 days),
            true,
            newOwnerPayee
        );
        IShared.SaleConfig memory sc = registry.saleConfig(communityNs);
        assertEq(sc.operator, address(0));
        assertFalse(sc.salesEnabled);
        assertEq(sc.payee, newOwnerPayee);
        assertEq(registry.owedBalance(communityPayee), 90e6);

        // Prior operator can no longer act.
        vm.prank(communityOperator);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(communityNs, true);

        // Future renewal goes to newOwnerPayee at locked RENEWAL_PRICE without disturbing communityPayee's 90e6.
        vm.prank(buyer);
        registry.renew(id, 1, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(newOwnerPayee), 90_000);
        assertEq(registry.owedBalance(communityPayee), 90e6);
    }

    function testMaxAuthorityLifetimeUpTo30DaysAndRefresherCannotCallOtherFunctions() public {
        vm.prank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.registerNamespace("toolong", false, admin, treasury, 10_000, uint64(730 days + 1), RENEWAL_PRICE);

        bytes32 thirtyNs = _namespaceWith("thirty", false, admin, treasury, 10_000, 30 days, 8);
        vm.warp(vm.getBlockTimestamp() + 10);
        vm.prank(refresher);
        registry.refreshNamespace(
            thirtyNs,
            keccak256("fixture-hns-authorization"),
            keccak256("30d-proof"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 30 days),
            1,
            1
        );
        assertEq(registry.authority(thirtyNs).validUntil, vm.getBlockTimestamp() + 30 days);

        // Refresher cannot call admin or operator functions.
        vm.startPrank(refresher);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceIssuance(thirtyNs, false);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.attestNamespace(
            thirtyNs,
            keccak256("fixture-hns-authorization"),
            keccak256("p"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 1 days),
            true,
            bytes32(0)
        );
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(thirtyNs, refresher, treasury, RENEWAL_PRICE, true);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.revokeScope(thirtyNs, COMMUNITY, 1);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setLengthPrices(thirtyNs, _oneTier(10e6, RENEWAL_PRICE));
        vm.stopPrank();
    }

    function testCapReductionPreservesExistingAttestationEligibilityAndRestrictsFutureRefreshes() public {
        bytes32 cappedNs = _namespaceWith("capped", false, admin, treasury, 10_000, 30 days, 8);
        vm.warp(vm.getBlockTimestamp() + 10);
        uint64 obs = uint64(vm.getBlockTimestamp());
        vm.prank(refresher);
        registry.refreshNamespace(
            cappedNs, keccak256("fixture-hns-authorization"), keccak256("14d-proof"), obs, uint64(obs + 14 days), 1, 1
        );

        // Lower maxAuthorityLifetime to 1 day while the 14-day attestation is live.
        vm.prank(admin);
        registry.setMaxAuthorityLifetime(cappedNs, 1 days);
        assertEq(registry.authority(cappedNs).maxAuthorityLifetime, 1 days);

        // Existing 14-day attestation remains eligible on chain for quote and claimFreeName.
        assertTrue(registry.quote(cappedNs, COMMUNITY, "memberone").issuanceEnabled);
        assertEq(registry.ownerOf(_submit(_claimFor(cappedNs, COMMUNITY, "memberone", memberA))), memberA);

        // Future refresh cannot exceed the lowered 1-day cap, while a <= 1-day refresh succeeds.
        vm.warp(vm.getBlockTimestamp() + 15 days);
        uint64 later = uint64(vm.getBlockTimestamp());
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        vm.prank(refresher);
        registry.refreshNamespace(
            cappedNs,
            keccak256("fixture-hns-authorization"),
            keccak256("too-long-after-cap"),
            later,
            uint64(later + 2 days),
            1,
            2
        );
        vm.prank(refresher);
        registry.refreshNamespace(
            cappedNs,
            keccak256("fixture-hns-authorization"),
            keccak256("within-cap"),
            later,
            uint64(later + 1 days),
            1,
            2
        );
        assertEq(registry.authority(cappedNs).validUntil, later + 1 days);
    }

    // ------------------------------------------------------------------
    // Acceptance 4 + t29 review: Pre-opening import and migrationRequired=true
    // full lifecycle (import -> finalize/open -> verify -> disable -> import refused)
    // ------------------------------------------------------------------

    function testAcceptance4_PreOpeningImportAndMigrationCompletionLifecycle() public {
        vm.prank(admin);
        bytes32 migNs = registry.registerNamespace("migpirate", true, admin, treasury, 10_000, 14 days, RENEWAL_PRICE);

        // Cannot open without migrationManifestHash.
        vm.prank(admin);
        vm.expectRevert(IShared.MigrationRequired.selector);
        registry.attestNamespace(
            migNs,
            keccak256("mig-auth"),
            keccak256("mig-proof"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 14 days),
            true,
            bytes32(0)
        );

        // Build two imported names: one Active with two records, one in Grace.
        bytes32 urlKey = RecordKeys.text("url");
        bytes32 addrKey = RecordKeys.addr(60);
        IShared.ImportedRecord[] memory recs = new IShared.ImportedRecord[](2);
        recs[0] = IShared.ImportedRecord({key: urlKey, value: bytes("https://member-a.pirate")});
        recs[1] = IShared.ImportedRecord({key: addrKey, value: abi.encodePacked(memberA)});

        uint64 activeExpiry = uint64(vm.getBlockTimestamp() + 200 days);
        uint64 graceExpiry = uint64(vm.getBlockTimestamp() - 5 days);

        // Import in multiple batches before finalization.
        {
            IShared.ImportedName[] memory batch1 = new IShared.ImportedName[](1);
            batch1[0] = IShared.ImportedName({
                label: "memberone", holder: memberA, expiry: activeExpiry, annualRenewalPrice: 3e6, records: recs
            });
            IShared.ImportedName[] memory batch2 = new IShared.ImportedName[](1);
            batch2[0] = IShared.ImportedName({
                label: "membertwo",
                holder: memberB,
                expiry: graceExpiry,
                annualRenewalPrice: 0,
                records: new IShared.ImportedRecord[](0)
            });

            vm.startPrank(admin);
            registry.importNames(migNs, batch1);
            registry.importNames(migNs, batch2);
            vm.expectRevert(IShared.Unavailable.selector);
            registry.importNames(migNs, batch1);
            vm.stopPrank();
        }

        // Before migration finalization/opening, imported names are frozen against
        // transfers, renewals, record edits and record-manager changes.
        {
            (uint256 preIdA,,) = registry.currentToken(migNs, "memberone");
            _fundBuyer(memberA, 10e6);
            vm.startPrank(memberA);
            vm.expectRevert(IShared.MigrationRequired.selector);
            registry.transferFrom(memberA, stranger, preIdA);
            vm.expectRevert(IShared.MigrationRequired.selector);
            registry.setRecord(preIdA, urlKey, bytes("https://mutated.invalid"));
            vm.expectRevert(IShared.MigrationRequired.selector);
            registry.setRecordManager(preIdA, stranger);
            vm.expectRevert(IShared.MigrationRequired.selector);
            registry.renew(preIdA, 1, 3e6, vm.getBlockTimestamp());
            vm.stopPrank();
        }

        // Finalize migration and open atomically bound to reconciled inventory digest.
        bytes32 manifestHash = keccak256("pirate.shared-names-migration/1:reconciled-inventory");
        vm.expectEmit(true, true, false, true, address(registry));
        emit IShared.MigrationCompleted(migNs, manifestHash);
        vm.prank(admin);
        registry.attestNamespace(
            migNs,
            keccak256("mig-auth"),
            keccak256("mig-proof"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 14 days),
            true,
            manifestHash
        );

        IShared.Authority memory a = registry.authority(migNs);
        assertFalse(a.migrationRequired);
        assertTrue(a.issuanceEnabled);
        assertTrue(a.opened);
        assertEq(a.migrationManifestHash, manifestHash);

        // Verify original holders, terms, locked renewal prices and records read back intact.
        {
            (uint256 idA, uint64 genA, IShared.Status stA) = registry.currentToken(migNs, "memberone");
            assertEq(genA, 1);
            assertEq(uint8(stA), uint8(IShared.Status.Active));
            assertEq(registry.effectiveOwner(idA), memberA);
            assertEq(registry.expiresAt(idA), activeExpiry);
            assertEq(registry.lockedRenewalPrice(idA), 3e6);
            assertEq(registry.recordVersion(idA), 0);
            assertEq(registry.record(idA, urlKey), bytes("https://member-a.pirate"));
            assertEq(registry.record(idA, addrKey), abi.encodePacked(memberA));
        }

        {
            (uint256 idB, uint64 genB, IShared.Status stB) = registry.currentToken(migNs, "membertwo");
            assertEq(genB, 1);
            assertEq(uint8(stB), uint8(IShared.Status.Grace));
            assertEq(registry.registrant(idB), memberB);
            assertEq(registry.effectiveOwner(idB), address(0));
            assertEq(registry.expiresAt(idB), graceExpiry);
        }

        // Disable issuance and verify importNames stays permanently closed, while
        // holder rights (records, record manager, renewal and transfer) still work.
        vm.prank(admin);
        registry.setNamespaceIssuance(migNs, false);
        assertFalse(registry.authority(migNs).issuanceEnabled);
        assertTrue(registry.authority(migNs).opened);

        {
            IShared.ImportedName[] memory late = new IShared.ImportedName[](1);
            late[0] = IShared.ImportedName({
                label: "memberthree",
                holder: stranger,
                expiry: activeExpiry,
                annualRenewalPrice: 0,
                records: new IShared.ImportedRecord[](0)
            });
            vm.prank(admin);
            vm.expectRevert(IShared.NamespaceAlreadyOpened.selector);
            registry.importNames(migNs, late);
        }

        {
            (uint256 idA,,) = registry.currentToken(migNs, "memberone");
            vm.startPrank(memberA);
            registry.setRecord(idA, urlKey, bytes("https://updated-after-disable.pirate"));
            registry.setRecordManager(idA, submitter);
            registry.renew(idA, 1, 3e6, vm.getBlockTimestamp());
            registry.transferFrom(memberA, stranger, idA);
            vm.stopPrank();
            assertEq(registry.ownerOf(idA), stranger);
            assertEq(registry.expiresAt(idA), activeExpiry + 365 days);
            assertEq(registry.recordVersion(idA), 1);
            assertEq(registry.recordManager(idA), address(0));
        }
    }

    function testUnopenedCleanNamespaceAlsoFreezesImportedTokensUntilOpening() public {
        vm.prank(admin);
        bytes32 cleanNs =
            registry.registerNamespace("cleanimport", false, admin, treasury, 10_000, 14 days, RENEWAL_PRICE);
        IShared.ImportedName[] memory batch = new IShared.ImportedName[](1);
        batch[0] = IShared.ImportedName({
            label: "preopenname",
            holder: memberA,
            expiry: uint64(vm.getBlockTimestamp() + 100 days),
            annualRenewalPrice: 0,
            records: new IShared.ImportedRecord[](0)
        });
        vm.prank(admin);
        registry.importNames(cleanNs, batch);
        (uint256 id,,) = registry.currentToken(cleanNs, "preopenname");

        vm.startPrank(memberA);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.transferFrom(memberA, stranger, id);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.setRecord(id, RecordKeys.text("url"), bytes("https://x"));
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.renew(id, 1, 0, vm.getBlockTimestamp());
        vm.stopPrank();

        vm.prank(admin);
        registry.attestNamespace(
            cleanNs,
            keccak256("clean-auth"),
            keccak256("clean-proof"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 14 days),
            true,
            bytes32(0)
        );
        vm.prank(memberA);
        registry.transferFrom(memberA, stranger, id);
        assertEq(registry.ownerOf(id), stranger);
    }

    // ------------------------------------------------------------------
    // Acceptance 5: 7, 8 and 9 character boundary under namespaces whose
    // free-claim minimum is NOT 8.
    // ------------------------------------------------------------------

    function testAcceptance5_LabelLengthBoundariesUnderNonEightMinimum() public {
        bytes32 min9 = _namespaceWith("nineplus", false, admin, treasury, 10_000, 7 days, 9);
        assertFalse(registry.quote(min9, COMMUNITY, "seven77").issuanceEnabled);
        assertFalse(registry.quote(min9, COMMUNITY, "eight888").issuanceEnabled);
        assertTrue(registry.quote(min9, COMMUNITY, "nine99999").issuanceEnabled);

        _expectSubmit(IShared.InvalidClaim.selector, _claimFor(min9, COMMUNITY, "seven77", memberA));
        _expectSubmit(IShared.InvalidClaim.selector, _claimFor(min9, COMMUNITY, "eight888", memberA));
        assertEq(registry.ownerOf(_submit(_claimFor(min9, COMMUNITY, "nine99999", memberA))), memberA);

        bytes32 min7 = _namespaceWith("sevenplus", false, admin, treasury, 10_000, 7 days, 7);
        assertFalse(registry.quote(min7, COMMUNITY, "six666").issuanceEnabled);
        assertTrue(registry.quote(min7, COMMUNITY, "seven77").issuanceEnabled);
        assertTrue(registry.quote(min7, COMMUNITY, "eight888").issuanceEnabled);
        assertTrue(registry.quote(min7, COMMUNITY, "nine99999").issuanceEnabled);

        _expectSubmit(IShared.InvalidClaim.selector, _claimFor(min7, COMMUNITY, "six666", memberB));
        assertEq(registry.ownerOf(_submit(_claimFor(min7, COMMUNITY, "seven77", memberB))), memberB);
        assertEq(registry.ownerOf(_submit(_claimFor(min7, COMMUNITY, "eight888", memberB))), memberB);
        assertEq(registry.ownerOf(_submit(_claimFor(min7, COMMUNITY, "nine99999", memberB))), memberB);
    }

    // ------------------------------------------------------------------
    // Review item 4: Record versioning on actual holder change, self-transfer
    // preservation, manager clearing strictly before receiver callbacks.
    // ------------------------------------------------------------------

    function testRecordVersioningSelfTransferAndPreCallbackClearing() public {
        uint256 id = _issue("member001");
        bytes32 key = RecordKeys.text("avatar");
        vm.startPrank(holder);
        registry.setRecord(id, key, bytes("ipfs://holder-v0"));
        registry.setRecordManager(id, submitter);

        // Self-transfer preserves records, version and manager.
        registry.transferFrom(holder, holder, id);
        assertEq(registry.recordVersion(id), 0);
        assertEq(registry.record(id, key), bytes("ipfs://holder-v0"));
        assertEq(registry.recordManager(id), submitter);

        // safeTransferFrom to a different holder clears manager & advances record version
        // strictly BEFORE onERC721Received runs.
        TransferProbeReceiverV5 receiver = new TransferProbeReceiverV5(registry, key);
        registry.safeTransferFrom(holder, address(receiver), id);
        vm.stopPrank();

        assertTrue(receiver.callbackRan());
        assertEq(receiver.managerDuringCallback(), address(0));
        assertEq(receiver.versionDuringCallback(), 1);
        assertEq(receiver.recordDuringCallback(), "");
        assertEq(registry.recordVersion(id), 1);
        assertEq(registry.record(id, key), "");
        assertEq(registry.recordManager(id), address(0));

        // New holder sets a new record at version 1; transferring back to original holder
        // advances to version 2 and does NOT revive version 0 records.
        vm.startPrank(address(receiver));
        registry.setRecord(id, key, bytes("ipfs://receiver-v1"));
        assertEq(registry.record(id, key), bytes("ipfs://receiver-v1"));
        registry.transferFrom(address(receiver), holder, id);
        vm.stopPrank();

        assertEq(registry.recordVersion(id), 2);
        assertEq(registry.record(id, key), "");
    }

    // ------------------------------------------------------------------
    // Chain ID allowlist (4326 MegaETH mainnet, 6343 testnet, 31337 local)
    // ------------------------------------------------------------------

    function testConstructorAllowsMegaEthMainnetTestnetLocalAndRejectsOthers() public {
        vm.chainId(4326);
        SharedNameRegistryV5 mainnetReg = new SharedNameRegistryV5(admin, address(token), treasury);
        assertEq(mainnetReg.PROTOCOL_VERSION(), 5);

        vm.chainId(6343);
        SharedNameRegistryV5 testnetReg = new SharedNameRegistryV5(admin, address(token), treasury);
        assertEq(testnetReg.PROTOCOL_VERSION(), 5);

        vm.chainId(1);
        vm.expectRevert(IShared.UnsupportedChain.selector);
        new SharedNameRegistryV5(admin, address(token), treasury);

        vm.chainId(8453);
        vm.expectRevert(IShared.UnsupportedChain.selector);
        new SharedNameRegistryV5(admin, address(token), treasury);
    }

    // ------------------------------------------------------------------
    // Marketplace-ready ERC-721 metadata, approvals, operator transfers,
    // active vs expired behavior, and discretionary primary pricing
    // ------------------------------------------------------------------

    function testMarketplaceMetadataApprovalsOperatorTransfersAndResetForFreeAndPaidNames() public {
        bytes32 pirateNs = _namespaceWith("pirate", false, admin, treasury, 10_000, 14 days, 8);
        bytes32 clubNs = _admitCommunityTld("club", 1500);
        address marketplaceOperator = makeAddr("marketplace-operator");
        address secondaryBuyer = makeAddr("secondary-buyer");

        // ERC-165 / ERC-721 / IERC721Metadata / ERC-4906 interface surface.
        assertTrue(registry.supportsInterface(0x01ffc9a7)); // ERC-165
        assertTrue(registry.supportsInterface(0x80ac58cd)); // ERC-721
        assertTrue(registry.supportsInterface(0x5b5e139f)); // IERC721Metadata
        assertTrue(registry.supportsInterface(0x49064906)); // ERC-4906
        assertEq(registry.name(), "Community Names");
        assertEq(registry.symbol(), "NAMES");

        // Configure .club discretionary primary prices:
        // - short 4-char label priced at 50e6 via length tier
        // - specific 8+ label "flagship" priced at 250e6 via per-label premium
        // - ordinary 8+ labels remain NOT_FOR_SALE on paid path and free via claimFreeName.
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](8);
        tiers[0] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        tiers[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        tiers[2] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        tiers[3] = IShared.PriceTier(50e6, RENEWAL_PRICE);
        tiers[4] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        tiers[5] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        tiers[6] = IShared.PriceTier(20e6, RENEWAL_PRICE);
        tiers[7] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        vm.startPrank(communityOperator);
        registry.setLengthPrices(clubNs, tiers);
        registry.setPremiumPrices(clubNs, _onePrem("flagship", 250e6, RENEWAL_PRICE));
        registry.setSalesEnabled(clubNs, true);
        vm.stopPrank();

        // Ordinary 8+ label stays free on .club and .pirate; priced 8+ "flagship" refuses free flow.
        _expectSubmit(IShared.NotFree.selector, _claimFor(clubNs, COMMUNITY, "flagship", memberA));
        uint256 freePirateId = _submit(_claimFor(pirateNs, COMMUNITY, "memberone", memberA));
        uint256 freeClubId = _submit(_claimFor(clubNs, COMMUNITY, "ordinary8", memberA));
        assertEq(registry.lockedRenewalPrice(freeClubId), RENEWAL_PRICE);

        // Short priced label & priced 8+ exception both purchase via register at one-time primary price,
        // locking the namespace's decoupled annual renewal rate (RENEWAL_PRICE = $0.10/yr).
        _fundBuyer(buyer, 500e6);
        vm.startPrank(buyer);
        uint256 shortPaidId = registry.register(clubNs, "jazz", 1, buyer, 50e6, RENEWAL_PRICE, vm.getBlockTimestamp());
        uint256 premium8Id =
            registry.register(clubNs, "flagship", 1, buyer, 250e6, RENEWAL_PRICE, vm.getBlockTimestamp());
        vm.stopPrank();
        assertEq(registry.lockedRenewalPrice(shortPaidId), RENEWAL_PRICE);
        assertEq(registry.lockedRenewalPrice(premium8Id), RENEWAL_PRICE);

        // Self-contained on-chain tokenURI returns data:application/json;base64,... with full name,
        // expiry and base64 SVG image, requiring no external DNS.
        string memory freeUri = registry.tokenURI(freePirateId);
        assertEq(_prefix(freeUri, 29), "data:application/json;base64,");
        string memory paidUri = registry.tokenURI(premium8Id);
        assertEq(_prefix(paidUri, 29), "data:application/json;base64,");
        assertNotEq(keccak256(bytes(freeUri)), keccak256(bytes(paidUri)));

        // Set records and record managers on both the free name and the paid name.
        bytes32 walletKey = RecordKeys.text("wallet");
        vm.startPrank(memberA);
        registry.setRecord(freePirateId, walletKey, bytes("memberA-wallet"));
        registry.setRecordManager(freePirateId, submitter);
        // Single-token approval to marketplace operator (as when listing a holder or treasury NFT).
        registry.approve(marketplaceOperator, freePirateId);
        vm.stopPrank();
        assertEq(registry.getApproved(freePirateId), marketplaceOperator);

        vm.startPrank(buyer);
        registry.setRecord(shortPaidId, walletKey, bytes("buyer-wallet"));
        registry.setRecordManager(shortPaidId, submitter);
        // Operator approval for all (standard marketplace listing flow).
        registry.setApprovalForAll(marketplaceOperator, true);
        vm.stopPrank();
        assertTrue(registry.isApprovedForAll(buyer, marketplaceOperator));

        // Marketplace operator transfers both the free name and the paid name to secondaryBuyer.
        vm.startPrank(marketplaceOperator);
        registry.safeTransferFrom(memberA, secondaryBuyer, freePirateId);
        registry.safeTransferFrom(buyer, secondaryBuyer, shortPaidId);
        vm.stopPrank();

        // Ownership updates, single approval clears, record managers clear, and records reset cleanly.
        assertEq(registry.ownerOf(freePirateId), secondaryBuyer);
        assertEq(registry.effectiveOwner(freePirateId), secondaryBuyer);
        assertEq(registry.getApproved(freePirateId), address(0));
        assertEq(registry.recordManager(freePirateId), address(0));
        assertEq(registry.recordVersion(freePirateId), 1);
        assertEq(registry.record(freePirateId, walletKey), "");

        assertEq(registry.ownerOf(shortPaidId), secondaryBuyer);
        assertEq(registry.effectiveOwner(shortPaidId), secondaryBuyer);
        assertEq(registry.recordManager(shortPaidId), address(0));
        assertEq(registry.recordVersion(shortPaidId), 1);
        assertEq(registry.record(shortPaidId, walletKey), "");

        // Operator can no longer move freePirateId after single approval cleared.
        vm.prank(marketplaceOperator);
        vm.expectRevert();
        registry.transferFrom(secondaryBuyer, memberA, freePirateId);
    }

    function testMarketplaceActiveGraceAndReleasedTransferAndMetadataBehavior() public {
        uint256 id = _issue("member001");
        address marketplaceOperator = makeAddr("marketplace-operator");
        vm.prank(holder);
        registry.setApprovalForAll(marketplaceOperator, true);

        string memory activeUri = registry.tokenURI(id);

        // Enter Grace: transfer and record edits revert NotActive; tokenURI reflects Grace; renew recovers Active.
        vm.warp(registry.expiresAt(id));
        assertEq(uint8(registry.status(id)), uint8(IShared.Status.Grace));
        assertEq(registry.effectiveOwner(id), address(0));
        assertEq(registry.registrant(id), holder);
        string memory graceUri = registry.tokenURI(id);
        assertNotEq(keccak256(bytes(activeUri)), keccak256(bytes(graceUri)));

        vm.prank(marketplaceOperator);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotActive.selector, id));
        registry.transferFrom(holder, stranger, id);

        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotActive.selector, id));
        registry.setRecord(id, RecordKeys.text("url"), bytes("https://x"));

        // Enter Released: transfer reverts NotActive, renew reverts NotRenewable, tokenURI reflects Released.
        vm.warp(uint256(registry.expiresAt(id)) + 30 days);
        assertEq(uint8(registry.status(id)), uint8(IShared.Status.Released));
        assertEq(registry.effectiveOwner(id), address(0));
        assertEq(registry.registrant(id), address(0));
        string memory releasedUri = registry.tokenURI(id);
        assertNotEq(keccak256(bytes(graceUri)), keccak256(bytes(releasedUri)));

        vm.prank(marketplaceOperator);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotActive.selector, id));
        registry.transferFrom(holder, stranger, id);

        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotRenewable.selector, IShared.Status.Released));
        registry.renew(id, 1, RENEWAL_PRICE, vm.getBlockTimestamp());
    }

    // ------------------------------------------------------------------
    // Owner clarification proofs: two independent TLDs selling same label,
    // premium first-year + cheap renewal, quote-to-mint slippage binding,
    // and free 8+ expiry -> grace -> release -> reclaim under current policy.
    // ------------------------------------------------------------------

    function testTwoTldsSellSameLabelIndependentlyWithDifferentPrimaryAndRenewalRates() public {
        address opMusic = makeAddr("music-operator");
        address opArt = makeAddr("art-operator");
        address payeeMusic = makeAddr("music-payee");
        address payeeArt = makeAddr("art-payee");

        bytes32 musicNs = _namespaceWith("music", false, opMusic, payeeMusic, 1500, 14 days, 8);
        bytes32 artNs = _namespaceWith("art", false, opArt, payeeArt, 1000, 14 days, 8);

        // Each operator independently configures primary prices and its own annual renewal rate
        // without any Pirate admin transaction and without cross-namespace access.
        vm.startPrank(opMusic);
        registry.setLengthPrices(musicNs, _oneTier(100e6, 100_000)); // $0.10/yr
        registry.setSalesEnabled(musicNs, true);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setLengthPrices(artNs, _oneTier(100e6, 9e6));
        vm.stopPrank();

        vm.startPrank(opArt);
        registry.setLengthPrices(artNs, _oneTier(25e6, 2e6)); // $2.00/yr
        registry.setSalesEnabled(artNs, true);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setLengthPrices(musicNs, _oneTier(25e6, 9e6));
        vm.stopPrank();

        // Buy the exact same label "star" on both TLDs:
        // - star.music: 1 year = 100e6 primary, locked renewal = 100_000 ($0.10/yr)
        // - star.art: 3 years = 25e6 primary + 2 * 2e6 extra years = 29e6, locked renewal = 2e6
        _fundBuyer(buyer, 200e6);
        IShared.PaidQuote memory qMusic = registry.quotePaid(musicNs, "star", 1);
        IShared.PaidQuote memory qArt = registry.quotePaid(artNs, "star", 3);
        assertEq(qMusic.primaryPrice, 100e6);
        assertEq(qMusic.annualRenewalPrice, 100_000);
        assertEq(qMusic.totalCost, 100e6);
        assertEq(qArt.primaryPrice, 25e6);
        assertEq(qArt.annualRenewalPrice, 2e6);
        assertEq(qArt.totalCost, 29e6);

        vm.startPrank(buyer);
        uint256 musicId = registry.register(
            musicNs, "star", 1, memberA, qMusic.totalCost, qMusic.annualRenewalPrice, vm.getBlockTimestamp()
        );
        uint256 artId = registry.register(
            artNs, "star", 3, memberB, qArt.totalCost, qArt.annualRenewalPrice, vm.getBlockTimestamp()
        );
        vm.stopPrank();

        assertNotEq(musicId, artId);
        assertEq(registry.ownerOf(musicId), memberA);
        assertEq(registry.ownerOf(artId), memberB);
        assertEq(registry.lockedRenewalPrice(musicId), 100_000);
        assertEq(registry.lockedRenewalPrice(artId), 2e6);

        // Verify independent proceeds splits and withdrawals.
        registry.withdraw(payeeMusic);
        registry.withdraw(payeeArt);
        registry.sweep();
        assertEq(token.balanceOf(payeeMusic), 85e6);
        assertEq(token.balanceOf(payeeArt), 26_100_000);
        assertEq(token.balanceOf(treasury), 17_900_000);
    }

    function testPremiumFirstYearThenCheapRenewalAndPriceChangesBetweenQuoteAndMint() public {
        bytes32 clubNs = _admitCommunityTld("club", 1000);
        vm.startPrank(communityOperator);
        registry.setPremiumPrices(clubNs, _onePrem("flagship", 250e6, RENEWAL_PRICE));
        registry.setSalesEnabled(clubNs, true);
        vm.stopPrank();

        // Quote 1 year (250e6 primary, 0.10e6 renewal) and 3 years (250.20e6 total).
        IShared.PaidQuote memory q1 = registry.quotePaid(clubNs, "flagship", 1);
        IShared.PaidQuote memory q3 = registry.quotePaid(clubNs, "flagship", 3);
        assertEq(q1.primaryPrice, 250e6);
        assertEq(q1.annualRenewalPrice, RENEWAL_PRICE);
        assertEq(q1.totalCost, 250e6);
        assertEq(q3.totalCost, 250e6 + 2 * RENEWAL_PRICE);

        _fundBuyer(buyer, 600e6);

        // Operator raises primary price between quote and mint -> reverts CostAboveMax.
        vm.prank(communityOperator);
        registry.setPremiumPrices(clubNs, _onePrem("flagship", 300e6, RENEWAL_PRICE));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IShared.CostAboveMax.selector, 300e6, 250e6));
        registry.register(clubNs, "flagship", 1, buyer, q1.totalCost, q1.annualRenewalPrice, vm.getBlockTimestamp());

        // Restore primary to 250e6, then operator raises annualRenewalPrice between quote and mint:
        // even for a 1-year purchase where cost == 250e6, register MUST revert RenewalPriceAboveMax!
        vm.prank(communityOperator);
        registry.setPremiumPrices(clubNs, _onePrem("flagship", 250e6, 5e6));
        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(IShared.RenewalPriceAboveMax.selector, 5e6, RENEWAL_PRICE));
        registry.register(clubNs, "flagship", 1, buyer, q1.totalCost, q1.annualRenewalPrice, vm.getBlockTimestamp());

        // Free-claim grant quoted before an operator renewal-rate change also reverts RevisionMismatch!
        IShared.FreeClaim memory freeBeforeReprice = _claimFor(clubNs, COMMUNITY, "ordinary8", memberA);
        bytes memory freeSig = _signGrant(freeBeforeReprice);
        vm.startPrank(communityOperator);
        registry.setLengthPrices(clubNs, _oneTier(NFS, 5e6));
        registry.setPremiumPrices(clubNs, _onePrem("flagship", 250e6, RENEWAL_PRICE));
        vm.stopPrank();
        vm.expectRevert(IShared.RevisionMismatch.selector);
        vm.prank(submitter);
        registry.claimFreeName(freeBeforeReprice, freeSig);

        // Purchase 1 year at 250e6 primary with 0.10e6 renewal locked.
        vm.prank(buyer);
        uint256 id = registry.register(
            clubNs, "flagship", 1, buyer, q1.totalCost, q1.annualRenewalPrice, vm.getBlockTimestamp()
        );
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);

        // Operator later raises renewal rate to 10e6 and primary to 500e6, and buyer transfers NFT:
        // new holder STILL renews cheaply at the locked 0.10e6 rate!
        vm.prank(communityOperator);
        registry.setPremiumPrices(clubNs, _onePrem("flagship", 500e6, 10e6));

        vm.prank(buyer);
        registry.transferFrom(buyer, memberA, id);
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);

        _fundBuyer(memberA, 1e6);
        uint256 beforeBal = token.balanceOf(memberA);
        vm.prank(memberA);
        registry.renew(id, 1, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(beforeBal - token.balanceOf(memberA), RENEWAL_PRICE);
    }

    function testFreeEightPlusExpiryGraceAndReclaimUnderCurrentPolicy() public {
        bytes32 pirateNs = _namespaceWith("pirate", false, admin, treasury, 10_000, 14 days, 8);
        uint256 gen1 = _submit(_claimFor(pirateNs, COMMUNITY, "memberone", memberA));
        assertEq(registry.ownerOf(gen1), memberA);
        assertEq(registry.lockedRenewalPrice(gen1), RENEWAL_PRICE);

        // Warp into 30-day renewal-only Grace: transfer and new registration/claim fail.
        vm.warp(registry.expiresAt(gen1) + 1);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Grace));
        vm.prank(memberA);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotActive.selector, gen1));
        registry.transferFrom(memberA, memberB, gen1);

        // Warp past 30-day Grace into Released; refresh authority; operator updates .pirate
        // renewal rate to 0.25e6 and prices "memberone" at 5e6 for reclaim under current policy.
        vm.warp(uint256(registry.expiresAt(gen1)) + 30 days);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Released));
        vm.prank(memberA);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotRenewable.selector, IShared.Status.Released));
        registry.renew(gen1, 1, RENEWAL_PRICE, vm.getBlockTimestamp());

        vm.prank(refresher);
        registry.refreshNamespace(
            pirateNs,
            keccak256("fixture-hns-authorization"),
            keccak256("reclaim-proof"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 14 days),
            1,
            1
        );
        vm.startPrank(admin);
        registry.setPremiumPrices(pirateNs, _onePrem("memberone", 5e6, 250_000));
        registry.setSalesEnabled(pirateNs, true);
        vm.stopPrank();

        // Anyone can reclaim the Released label under the current policy as generation 2.
        _fundBuyer(memberB, 10e6);
        vm.prank(memberB);
        uint256 gen2 = registry.register(pirateNs, "memberone", 1, memberB, 5e6, 250_000, vm.getBlockTimestamp());
        assertEq(registry.generationOf(gen2), 2);
        assertEq(registry.ownerOf(gen2), memberB);
        assertEq(registry.lockedRenewalPrice(gen2), 250_000);
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Superseded));
    }

    function testERC4906MetadataUpdateOnRenewAndMaxLengthTokenURI() public {
        string memory maxTld = "t01234567890123456789012345678901234567890123456789012345678901";
        string memory maxLabel = "l01234567890123456789012345678901234567890123456789012345678901";
        assertEq(bytes(maxTld).length, 63);
        assertEq(bytes(maxLabel).length, 63);

        bytes32 maxNs = _namespaceWith(maxTld, false, admin, treasury, 10_000, 14 days, 8);
        uint256 maxId = _submit(_claimFor(maxNs, COMMUNITY, maxLabel, memberA));

        string memory beforeUri = registry.tokenURI(maxId);
        assertEq(_prefix(beforeUri, 29), "data:application/json;base64,");

        // Renew emits ERC-4906 MetadataUpdate(maxId) and updates tokenURI expiry.
        _fundBuyer(memberA, 1e6);
        vm.expectEmit(false, false, false, true, address(registry));
        emit IERC4906.MetadataUpdate(maxId);
        vm.prank(memberA);
        registry.renew(maxId, 1, RENEWAL_PRICE, vm.getBlockTimestamp());

        string memory afterUri = registry.tokenURI(maxId);
        assertEq(_prefix(afterUri, 29), "data:application/json;base64,");
        assertNotEq(keccak256(bytes(beforeUri)), keccak256(bytes(afterUri)));

        // Zero-cost renewal also emits ERC-4906 MetadataUpdate.
        vm.prank(admin);
        registry.setLengthPrices(maxNs, _oneTier(NFS, 0));
        uint256 freeRenewalId = _submit(_claimFor(maxNs, COMMUNITY, "ordinary8", memberB));
        vm.expectEmit(false, false, false, true, address(registry));
        emit IERC4906.MetadataUpdate(freeRenewalId);
        vm.prank(memberB);
        registry.renew(freeRenewalId, 1, 0, vm.getBlockTimestamp());
    }

    function _prefix(string memory value, uint256 len) private pure returns (string memory) {
        bytes memory src = bytes(value);
        bytes memory out = new bytes(len);
        for (uint256 i; i < len; ++i) {
            out[i] = src[i];
        }
        return string(out);
    }
}
