// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {SharedNameRegistryV4} from "../../src/SharedNameRegistryV4.sol";
import {ISharedNameRegistryV4 as IShared} from "../../src/interfaces/ISharedNameRegistryV4.sol";
import {SharedNameRegistryV4TestBase} from "./SharedNameRegistryV4TestBase.sol";
import {RecordKeys} from "../../src/RecordKeys.sol";

contract TransferProbeReceiver is IERC721Receiver {
    SharedNameRegistryV4 public immutable target;
    bytes32 public immutable probeKey;
    address public managerDuringCallback;
    uint64 public versionDuringCallback;
    bytes public recordDuringCallback;
    bool public callbackRan;

    constructor(SharedNameRegistryV4 target_, bytes32 probeKey_) {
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

contract SharedNameLaunchV4Test is SharedNameRegistryV4TestBase {
    uint256 internal constant NFS = type(uint256).max;

    address internal communityOperator = makeAddr("community-operator");
    address internal communityPayee = makeAddr("community-payee");
    address internal otherPayee = makeAddr("other-payee");
    address internal buyer = makeAddr("paid-buyer");
    address internal memberA = makeAddr("member-community-a");
    address internal memberB = makeAddr("member-community-b");

    function _oneStr(string memory value) private pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = value;
    }

    function _oneUint(uint256 value) private pure returns (uint256[] memory out) {
        out = new uint256[](1);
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
        // while 8+ free claims are eligible.
        assertFalse(registry.saleConfig(pirateNs).salesEnabled);
        uint256[] memory tiers = registry.lengthPrices(pirateNs);
        assertEq(tiers.length, 1);
        assertEq(tiers[0], NFS);
        assertEq(registry.priceOf(pirateNs, "memberone"), NFS);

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
        registry.register(communityNs, "four", 1, buyer, 100e6, vm.getBlockTimestamp());

        // Operator configures 1..3 closed, 4-char = 50e6, 5..7 = 20e6, 8+ closed (free-only).
        uint256[] memory prices = new uint256[](8);
        prices[0] = NFS;
        prices[1] = NFS;
        prices[2] = NFS;
        prices[3] = 50e6;
        prices[4] = 20e6;
        prices[5] = 20e6;
        prices[6] = 20e6;
        prices[7] = NFS;

        uint64 revBefore = registry.policy(communityNs).revision;
        vm.startPrank(communityOperator);
        registry.setLengthPrices(communityNs, prices);
        registry.setSalesEnabled(communityNs, true);
        vm.stopPrank();
        assertEq(registry.policy(communityNs).revision, revBefore + 2);

        // Paid quote matches registration rules.
        IShared.PaidQuote memory pq = registry.quotePaid(communityNs, "four", 2);
        assertTrue(pq.purchasable);
        assertEq(pq.annualPrice, 50e6);
        assertEq(pq.totalCost, 100e6);
        assertEq(pq.pirateFeeBps, 1500);
        assertEq(pq.payee, communityPayee);

        // 8-char closed sale tier is still free-claimable, not publicly purchasable.
        assertFalse(registry.quotePaid(communityNs, "eightchr", 1).purchasable);
        assertTrue(registry.quote(communityNs, COMMUNITY, "eightchr").issuanceEnabled);

        // Buyer registers 4-char name for 2 years = 100e6 (15e6 Pirate, 85e6 communityPayee).
        vm.prank(buyer);
        uint256 tokenId = registry.register(communityNs, "four", 2, buyer, 100e6, vm.getBlockTimestamp());
        assertEq(registry.ownerOf(tokenId), buyer);
        assertEq(registry.lockedRenewalPrice(tokenId), 50e6);
        assertEq(registry.expiresAt(tokenId), vm.getBlockTimestamp() + 2 * 365 days);
        assertEq(registry.pirateOwed(), 15e6);
        assertEq(registry.owedBalance(communityPayee), 85e6);
        assertEq(registry.totalPayeeOwed(), 85e6);

        // Anyone may trigger withdrawals; each side receives its exact share.
        vm.prank(stranger);
        uint256 pulled = registry.withdraw(communityPayee);
        assertEq(pulled, 85e6);
        assertEq(token.balanceOf(communityPayee), 85e6);
        assertEq(registry.owedBalance(communityPayee), 0);
        assertEq(registry.totalPayeeOwed(), 0);

        vm.prank(stranger);
        registry.sweep();
        assertEq(token.balanceOf(treasury), 15e6);
        assertEq(registry.pirateOwed(), 0);

        // Operator tries every power against .pirate and every governance power -> all revert Unauthorized.
        vm.startPrank(communityOperator);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setPrice(pirateNs, 10e6);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setLengthPrices(pirateNs, _oneUint(10e6));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setPremiumPrices(pirateNs, _oneStr("memberone"), _oneUint(10e6));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.clearPremiumPrices(pirateNs, _oneStr("memberone"));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setReservations(pirateNs, _oneStr("memberone"), _oneAddr(communityOperator));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(pirateNs, true);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespacePayee(pirateNs, communityPayee);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.configurePolicy(communityNs, 0, 999, 1);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setPirateFeeBps(communityNs, 0);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(communityNs, stranger);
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
        uint256[] memory prices = new uint256[](8);
        for (uint256 i; i < 7; ++i) {
            prices[i] = NFS;
        }
        prices[7] = 10e6; // positive price for 8+ labels while salesEnabled remains false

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
        registry.setPremiumPrices(communityNs, _oneStr("eightchr"), _oneUint(0));
        registry.setSalesEnabled(communityNs, true);
        vm.stopPrank();

        assertFalse(registry.quotePaid(communityNs, "eightchr", 1).purchasable);
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(communityNs, "eightchr", 1, buyer, type(uint256).max, vm.getBlockTimestamp());

        assertTrue(registry.quote(communityNs, COMMUNITY, "eightchr").issuanceEnabled);
        assertEq(registry.ownerOf(_submit(_claimFor(communityNs, COMMUNITY, "eightchr", holder))), holder);
    }

    function testExplicitLabelBlockDistinguishedFromClosedLengthTierAndBatchRevisions() public {
        bytes32 communityNs = _admitCommunityTld("blocks", 1000);

        // Zero price in length tier is rejected (public sales require strictly positive prices).
        vm.prank(communityOperator);
        vm.expectRevert(IShared.InvalidPrices.selector);
        registry.setPrice(communityNs, 0);

        // Rising finite prices across NOT_FOR_SALE gaps are rejected.
        uint256[] memory bad = new uint256[](3);
        bad[0] = 10e6;
        bad[1] = NFS;
        bad[2] = 20e6;
        vm.prank(communityOperator);
        vm.expectRevert(IShared.InvalidPrices.selector);
        registry.setLengthPrices(communityNs, bad);

        // Batch setPremiumPrices advances policy revision ONCE across multiple labels.
        string[] memory labels = new string[](2);
        labels[0] = "official1";
        labels[1] = "official2";
        uint256[] memory blockPrices = new uint256[](2);
        blockPrices[0] = NFS;
        blockPrices[1] = 25e6;

        uint64 rev0 = registry.policy(communityNs).revision;
        vm.prank(communityOperator);
        registry.setPremiumPrices(communityNs, labels, blockPrices);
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
        registry.setPrice(nsA, 100e6);
        registry.setSalesEnabled(nsA, true);
        registry.setPrice(nsB, 100e6);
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
        uint256 idA = registry.register(nsA, "alpha", 1, buyer, 100e6, vm.getBlockTimestamp());
        registry.register(nsB, "alpha", 1, buyer, 100e6, vm.getBlockTimestamp());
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

        // Future renewal goes to replacementPayee, even if sales are paused and authority lapses!
        vm.prank(communityOperator);
        registry.setSalesEnabled(nsA, false);
        vm.warp(registry.authority(nsA).validUntil + 1);
        vm.prank(buyer);
        registry.renew(idA, 1, 100e6, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(replacementPayee), 90e6);
        assertEq(registry.owedBalance(communityPayee), 90e6);
        assertEq(registry.pirateOwed(), 30e6);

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
        assertEq(token.balanceOf(replacementPayee), 90e6);
        assertEq(token.balanceOf(treasury), 37e6);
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
        registry.setPrice(communityNs, 100e6);
        registry.setSalesEnabled(communityNs, true);
        vm.stopPrank();

        _fundBuyer(buyer, 300e6);
        vm.prank(buyer);
        uint256 id = registry.register(communityNs, "name", 1, buyer, 100e6, vm.getBlockTimestamp());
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

        // Future renewal goes to newOwnerPayee without disturbing communityPayee's 90e6.
        vm.prank(buyer);
        registry.renew(id, 1, 100e6, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(newOwnerPayee), 90e6);
        assertEq(registry.owedBalance(communityPayee), 90e6);
    }

    function testMaxAuthorityLifetimeUpTo30DaysAndRefresherCannotCallOtherFunctions() public {
        vm.prank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.registerNamespace("toolong", false, admin, treasury, 10_000, uint64(30 days + 1));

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
        registry.setNamespaceOperator(thirtyNs, refresher);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.revokeScope(thirtyNs, COMMUNITY, 1);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setPrice(thirtyNs, 10e6);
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
        bytes32 migNs = registry.registerNamespace("migpirate", true, admin, treasury, 10_000, 14 days);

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
        bytes32 cleanNs = registry.registerNamespace("cleanimport", false, admin, treasury, 10_000, 14 days);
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
        TransferProbeReceiver receiver = new TransferProbeReceiver(registry, key);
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
        SharedNameRegistryV4 mainnetReg = new SharedNameRegistryV4(admin, address(token), treasury);
        assertEq(mainnetReg.PROTOCOL_VERSION(), 4);

        vm.chainId(6343);
        SharedNameRegistryV4 testnetReg = new SharedNameRegistryV4(admin, address(token), treasury);
        assertEq(testnetReg.PROTOCOL_VERSION(), 4);

        vm.chainId(1);
        vm.expectRevert(IShared.UnsupportedChain.selector);
        new SharedNameRegistryV4(admin, address(token), treasury);

        vm.chainId(8453);
        vm.expectRevert(IShared.UnsupportedChain.selector);
        new SharedNameRegistryV4(admin, address(token), treasury);
    }
}
