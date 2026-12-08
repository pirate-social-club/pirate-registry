// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ISharedNameRegistryV4 as IShared} from "../../src/interfaces/ISharedNameRegistryV4.sol";
import {SharedNameRegistryV4TestBase} from "./SharedNameRegistryV4TestBase.sol";

contract SharedNameOperatorHandoverV4Test is SharedNameRegistryV4TestBase {
    uint256 internal constant NFS = type(uint256).max;

    address internal op = makeAddr("community-operator");
    address internal newOp = makeAddr("community-operator-new-key");
    address internal otherNewOp = makeAddr("community-operator-other-key");
    address internal payee = makeAddr("community-payee");
    address internal attackerPayee = makeAddr("old-operator-payee");
    address internal replacementPayee = makeAddr("replacement-payee");
    address internal buyer = makeAddr("paid-buyer");

    bytes32 internal cns;

    event NamespaceOperatorSet(bytes32 indexed namespaceId, address indexed operator);
    event NamespaceOperatorProposed(
        bytes32 indexed namespaceId, address indexed operator, address indexed pendingOperator
    );
    event NamespaceOperatorHandoverAccepted(
        bytes32 indexed namespaceId, address indexed previousOperator, address indexed newOperator
    );
    event NamespaceOperatorProposalCleared(bytes32 indexed namespaceId, address indexed pendingOperator);
    event NamespaceOperatorReplaced(
        bytes32 indexed namespaceId,
        address indexed newOperator,
        address indexed newPayee,
        uint256 annualRenewalPrice,
        bool retiredOperatorPolicy,
        uint64 overrideEpoch,
        uint64 policyRevision
    );
    event SalesEnabledSet(bytes32 indexed namespaceId, bool enabled, uint64 policyRevision);
    event NamespacePayeeSet(bytes32 indexed namespaceId, address indexed payee);

    function setUp() public override {
        super.setUp();
        cns = _namespaceWith("handover", false, op, payee, 1500, 30 days, 8);
        token.mint(buyer, 1000e6);
        vm.prank(buyer);
        token.approve(address(registry), type(uint256).max);
    }

    function _one(string memory v) private pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = v;
    }

    function _oneU(uint256 v) private pure returns (uint256[] memory out) {
        out = new uint256[](1);
        out[0] = v;
    }

    function _oneA(address v) private pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = v;
    }

    function _liveSale(address who) private {
        vm.startPrank(who);
        registry.setLengthPrices(cns, _oneU(100e6));
        registry.setSalesEnabled(cns, true);
        vm.stopPrank();
    }

    function _buy(string memory label, uint256 maxCost) private returns (uint256) {
        vm.prank(buyer);
        return registry.register(cns, label, 1, buyer, maxCost, type(uint256).max, vm.getBlockTimestamp());
    }

    // ------------------------------------------------------------------
    // Operator-initiated two-step handover
    // ------------------------------------------------------------------

    function testOperatorProposesAndNewKeyAcceptsWithoutAdmin() public {
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorProposed(cns, op, newOp);
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);

        // Proposal alone changes nothing: proposer keeps the role, proposee has none.
        assertEq(registry.pendingNamespaceOperator(cns), newOp);
        assertEq(registry.saleConfig(cns).operator, op);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        vm.prank(op);
        registry.setSalesEnabled(cns, false);

        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorSet(cns, newOp);
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorHandoverAccepted(cns, op, newOp);
        vm.prank(newOp);
        registry.acceptNamespaceOperator(cns);

        assertEq(registry.saleConfig(cns).operator, newOp);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));

        // Old key is powerless; new key works. No admin transaction was needed.
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.prank(newOp);
        registry.setSalesEnabled(cns, true);
    }

    function testVoluntaryRotationKeepsPolicyAndPayeeAndNewKeyCanContinueSelling() public {
        vm.startPrank(op);
        registry.setLengthPrices(cns, _oneU(100e6));
        registry.setPremiumPrices(cns, _one("gold"), _oneU(300e6));
        registry.setReservations(cns, _one("reservedname"), _oneA(holder));
        registry.setSalesEnabled(cns, true);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.stopPrank();
        IShared.SaleConfig memory beforeCfg = registry.saleConfig(cns);
        uint64 revBefore = registry.policy(cns).revision;

        vm.prank(newOp);
        registry.acceptNamespaceOperator(cns);

        IShared.SaleConfig memory afterCfg = registry.saleConfig(cns);
        assertEq(afterCfg.operator, newOp);
        assertEq(afterCfg.payee, beforeCfg.payee);
        assertEq(afterCfg.annualRenewalPrice, beforeCfg.annualRenewalPrice);
        assertTrue(afterCfg.salesEnabled);
        assertEq(registry.policy(cns).revision, revBefore);
        assertEq(registry.priceOf(cns, "plainname"), 100e6);
        (bool set, uint256 price) = registry.premiumPriceOf(cns, "gold");
        assertTrue(set);
        assertEq(price, 300e6);
        assertEq(registry.reservedFor(cns, "reservedname"), holder);

        // Sales stay live and the new key controls the payee.
        _buy("plainname", 100e6);
        assertEq(registry.owedBalance(payee), 85e6);
        vm.prank(newOp);
        registry.setNamespacePayee(cns, replacementPayee);
        _buy("another", 100e6);
        assertEq(registry.owedBalance(replacementPayee), 85e6);
    }

    function testProposalCanBeReplacedAndOnlyLatestProposeeAccepts() public {
        vm.startPrank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.stopPrank();
        assertEq(registry.pendingNamespaceOperator(cns), otherNewOp);

        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        vm.prank(otherNewOp);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    function testOperatorCancelsPendingHandover() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);

        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, newOp);
        vm.prank(op);
        registry.cancelNamespaceOperatorProposal(cns);

        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, op);

        // Nothing left to cancel.
        vm.prank(op);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.cancelNamespaceOperatorProposal(cns);
    }

    function testAdminCanCancelPendingHandoverWithoutChangingOperator() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(admin);
        registry.cancelNamespaceOperatorProposal(cns);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.saleConfig(cns).operator, op);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
    }

    function testAcceptanceIsOneShot() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(newOp);
        registry.acceptNamespaceOperator(cns);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
    }

    // ------------------------------------------------------------------
    // Unauthorized proposal, acceptance and cancellation
    // ------------------------------------------------------------------

    function testUnauthorizedProposalsAreRefused() public {
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, stranger);

        // Admin does not hold the operator slot, so it cannot propose; it uses setNamespaceOperator.
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, newOp);

        vm.prank(refresher);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, newOp);

        // A pending proposee is not yet an operator and cannot propose onward.
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        assertEq(registry.pendingNamespaceOperator(cns), newOp);
    }

    function testInvalidProposalsAreRefused() public {
        vm.startPrank(op);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.proposeNamespaceOperator(cns, address(0));
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.proposeNamespaceOperator(cns, op);
        vm.stopPrank();
        assertEq(registry.pendingNamespaceOperator(cns), address(0));
    }

    function testUnauthorizedAcceptanceIsRefused() public {
        // Nothing pending: nobody can accept, including a stranger and address zero.
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        vm.prank(address(0));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);

        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, op);
        assertEq(registry.pendingNamespaceOperator(cns), newOp);
    }

    function testUnauthorizedCancellationIsRefused() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.cancelNamespaceOperatorProposal(cns);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.cancelNamespaceOperatorProposal(cns);
        vm.prank(refresher);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.cancelNamespaceOperatorProposal(cns);
        assertEq(registry.pendingNamespaceOperator(cns), newOp);
    }

    function testUnknownNamespaceRevertsOnHandoverSurface() public {
        bytes32 unknown = keccak256("unknown-namespace");
        vm.prank(op);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.proposeNamespaceOperator(unknown, newOp);
        vm.prank(newOp);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.acceptNamespaceOperator(unknown);
        vm.prank(admin);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.cancelNamespaceOperatorProposal(unknown);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.pendingNamespaceOperator(unknown);
        vm.prank(admin);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.setNamespaceOperator(unknown, newOp, replacementPayee, RENEWAL_PRICE, true);
    }

    function testHandoverIsScopedToItsNamespace() public {
        bytes32 other = _namespaceWith("handoverb", false, otherNewOp, payee, 1500, 30 days, 8);
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        assertEq(registry.pendingNamespaceOperator(other), address(0));
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(other);
        // The operator of another namespace cannot propose or cancel here.
        vm.prank(otherNewOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.prank(otherNewOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.cancelNamespaceOperatorProposal(cns);
    }

    // ------------------------------------------------------------------
    // Pending handover cleared by rebind and admin override
    // ------------------------------------------------------------------

    function testRebindClearsPendingHandover() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);

        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, newOp);
        vm.prank(admin);
        registry.rebindNamespace(
            cns,
            keccak256("new-tld-owner-epoch"),
            keccak256("proof-2"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 30 days),
            true,
            replacementPayee
        );

        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.saleConfig(cns).operator, address(0));
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, address(0));

        // The cleared proposal also cannot be revived once admin installs a fresh operator.
        vm.prank(admin);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    function testAdminOverrideClearsPendingHandover() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);

        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, newOp);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);

        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    function testAdminClearOperatorToZeroClearsPendingAndRemovesAllOperatorPower() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, address(0), replacementPayee, RENEWAL_PRICE, true);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.saleConfig(cns).operator, address(0));
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        // With no operator, nobody can propose.
        vm.prank(address(0));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, newOp);
    }

    // ------------------------------------------------------------------
    // Admin swap resets the old operator's payee, prices and sales switch
    // ------------------------------------------------------------------

    function testAdminSwapDoesNotLeaveOldOperatorPayeePricesOrSalesLive() public {
        // Compromised or departing operator sets an absurd price, its own payee and turns sales on.
        vm.startPrank(op);
        registry.setNamespacePayee(cns, attackerPayee);
        registry.setLengthPrices(cns, _oneU(1));
        registry.setPremiumPrices(cns, _one("premiumone"), _oneU(1));
        registry.setReservations(cns, _one("reservedone"), _oneA(attackerPayee));
        registry.setAnnualRenewalPrice(cns, 1);
        registry.setSalesEnabled(cns, true);
        vm.stopPrank();
        assertEq(registry.priceOf(cns, "plainname"), 1);

        uint64 revBefore = registry.policy(cns).revision;
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, newOp, replacementPayee, RENEWAL_PRICE, true, 1, revBefore + 1);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        IShared.SaleConfig memory sc = registry.saleConfig(cns);
        assertEq(sc.operator, newOp);
        assertEq(sc.payee, replacementPayee);
        assertEq(sc.annualRenewalPrice, RENEWAL_PRICE);
        assertFalse(sc.salesEnabled);
        assertEq(sc.pirateFeeBps, 1500);
        assertEq(registry.policy(cns).revision, revBefore + 1);

        uint256[] memory tiers = registry.lengthPrices(cns);
        assertEq(tiers.length, 1);
        assertEq(tiers[0], NFS);
        assertEq(registry.priceOf(cns, "plainname"), NFS);
        (bool set,) = registry.premiumPriceOf(cns, "premiumone");
        assertFalse(set);
        assertEq(registry.priceOf(cns, "premiumone"), NFS);
        assertEq(registry.reservedFor(cns, "reservedone"), address(0));

        // The old key cannot act and a buyer cannot register at the old price.
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        vm.prank(buyer);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.register(cns, "plainname", 1, buyer, 1, type(uint256).max, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(attackerPayee), 0);

        // Even once the new operator turns sales on, nothing from the old operator's price book applies.
        vm.prank(newOp);
        registry.setSalesEnabled(cns, true);
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(cns, "plainname", 1, buyer, 1, type(uint256).max, vm.getBlockTimestamp());
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(cns, "premiumone", 1, buyer, 1, type(uint256).max, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(attackerPayee), 0);
        // The reservation held for the old operator's address no longer blocks a buyer.
        vm.prank(newOp);
        registry.setLengthPrices(cns, _oneU(50e6));
        _buy("reservedone", 50e6);
        assertEq(registry.owedBalance(replacementPayee), 42_500_000);
        assertEq(registry.owedBalance(attackerPayee), 0);
    }

    function testAdminSwapResetsFreeClaimOverridesFromOldOperator() public {
        // Old operator reserves a free label for an address and blocks another with a premium price.
        vm.startPrank(op);
        registry.setReservations(cns, _one("heldlabel1"), _oneA(stranger));
        registry.setPremiumPrices(cns, _one("blockedone"), _oneU(5e6));
        vm.stopPrank();
        _expectSubmit(abi.encodeWithSelector(IShared.Reserved.selector, stranger), _claim(cns, "heldlabel1"));
        _expectSubmit(IShared.NotFree.selector, _claim(cns, "blockedone"));

        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        // Both labels are claimable again and lock the admin-chosen renewal price.
        uint256 id1 = _issue("heldlabel1");
        uint256 id2 = _issue("blockedone");
        assertEq(registry.ownerOf(id1), holder);
        assertEq(registry.ownerOf(id2), holder);
        assertEq(registry.lockedRenewalPrice(id1), RENEWAL_PRICE);
    }

    function testNewOperatorOverridesAfterSwapUseTheNewEpochAndAreIndependent() public {
        vm.prank(op);
        registry.setPremiumPrices(cns, _one("oldpremium"), _oneU(7e6));
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        vm.startPrank(newOp);
        registry.setPremiumPrices(cns, _one("newpremium"), _oneU(9e6));
        registry.setReservations(cns, _one("newreserved"), _oneA(buyer));
        registry.setSalesEnabled(cns, true);
        vm.stopPrank();

        (bool oldSet,) = registry.premiumPriceOf(cns, "oldpremium");
        (bool newSet, uint256 newPrice) = registry.premiumPriceOf(cns, "newpremium");
        assertFalse(oldSet);
        assertTrue(newSet);
        assertEq(newPrice, 9e6);
        assertEq(registry.reservedFor(cns, "newreserved"), buyer);
        assertEq(registry.quotePaid(cns, "newreserved", 1).reservedFor, buyer);
        _buy("newpremium", 9e6);
        assertEq(registry.owedBalance(replacementPayee), 7_650_000);

        // clearPremiumPrices acts on the current epoch.
        vm.prank(newOp);
        registry.clearPremiumPrices(cns, _one("newpremium"));
        (newSet,) = registry.premiumPriceOf(cns, "newpremium");
        assertFalse(newSet);
    }

    function testAdminSwapKeepsEarnedCreditsWithOldPayeeAndLockedRenewalPrices() public {
        _liveSale(op);
        uint256 id = _buy("plainname", 100e6);
        assertEq(registry.owedBalance(payee), 85e6);

        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 250_000, true);

        // Credits already earned remain withdrawable by their payee.
        assertEq(registry.owedBalance(payee), 85e6);
        registry.withdraw(payee);
        assertEq(token.balanceOf(payee), 85e6);

        // The issued name keeps its locked renewal price and the new payee receives the renewal.
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);
        vm.prank(buyer);
        registry.renew(id, 1, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(replacementPayee), 85_000);
    }

    function testAdminSwapInvalidArgumentsAreRefused() public {
        vm.startPrank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(0), RENEWAL_PRICE, true);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(registry), RENEWAL_PRICE, true);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, uint256(type(uint128).max) + 1, true);
        vm.stopPrank();
        assertEq(registry.saleConfig(cns).operator, op);
    }

    function testOnlyAdminCanReplaceOperator() public {
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, stranger, stranger, 0, true);
        vm.prank(refresher);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, refresher, refresher, 0, true);
        assertEq(registry.saleConfig(cns).operator, op);
    }

    function testSwapInOneNamespaceDoesNotTouchAnotherNamespace() public {
        bytes32 other = _namespaceWith("handoverb", false, otherNewOp, payee, 1500, 30 days, 8);
        vm.startPrank(otherNewOp);
        registry.setLengthPrices(other, _oneU(11e6));
        registry.setPremiumPrices(other, _one("plainname"), _oneU(13e6));
        registry.setSalesEnabled(other, true);
        vm.stopPrank();

        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        assertTrue(registry.saleConfig(other).salesEnabled);
        assertEq(registry.saleConfig(other).operator, otherNewOp);
        assertEq(registry.priceOf(other, "plainname"), 13e6);
        assertEq(registry.lengthPrices(other)[0], 11e6);
    }

    function testAdminCanReplaceOperatorRepeatedlyAndEpochAdvancesEachTime() public {
        vm.prank(op);
        registry.setReservations(cns, _one("firstreserved"), _oneA(stranger));
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(newOp);
        registry.setReservations(cns, _one("secondreserved"), _oneA(stranger));
        assertEq(registry.reservedFor(cns, "secondreserved"), stranger);

        uint64 nextRevision = registry.policy(cns).revision + 1;
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true, 2, nextRevision);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);
        assertEq(registry.reservedFor(cns, "secondreserved"), address(0));
        assertEq(registry.reservedFor(cns, "firstreserved"), address(0));
    }

    function testVoluntaryRotationAfterAdminSwapStillWorks() public {
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(newOp);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.prank(otherNewOp);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    // ------------------------------------------------------------------
    // Admin swap with retireOperatorPolicy = false (lost-key recovery)
    // ------------------------------------------------------------------

    function testAdminSwapKeepPolicyResetsPayeeSalesAndRenewalButKeepsPriceBook() public {
        vm.startPrank(op);
        registry.setNamespacePayee(cns, attackerPayee);
        registry.setLengthPrices(cns, _oneU(100e6));
        registry.setPremiumPrices(cns, _one("premiumone"), _oneU(300e6));
        registry.setReservations(cns, _one("reservedone"), _oneA(holder));
        registry.setAnnualRenewalPrice(cns, 1);
        registry.setSalesEnabled(cns, true);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.stopPrank();

        uint64 revBefore = registry.policy(cns).revision;
        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, otherNewOp);
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, newOp, replacementPayee, RENEWAL_PRICE, false, 0, revBefore + 1);
        vm.expectEmit(true, false, false, true, address(registry));
        emit SalesEnabledSet(cns, false, revBefore + 1);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, false);

        IShared.SaleConfig memory sc = registry.saleConfig(cns);
        assertEq(sc.operator, newOp);
        assertEq(sc.payee, replacementPayee);
        assertEq(sc.annualRenewalPrice, RENEWAL_PRICE);
        assertFalse(sc.salesEnabled);
        assertEq(registry.policy(cns).revision, revBefore + 1);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));

        // The price book, premium prices and reservations are untouched.
        assertEq(registry.lengthPrices(cns)[0], 100e6);
        assertEq(registry.priceOf(cns, "plainname"), 100e6);
        (bool set, uint256 price) = registry.premiumPriceOf(cns, "premiumone");
        assertTrue(set);
        assertEq(price, 300e6);
        assertEq(registry.reservedFor(cns, "reservedone"), holder);

        // Old key is powerless and sales stay off until the new operator turns them on.
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        vm.prank(buyer);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.register(cns, "plainname", 1, buyer, 100e6, type(uint256).max, vm.getBlockTimestamp());

        vm.prank(newOp);
        registry.setSalesEnabled(cns, true);
        _buy("plainname", 100e6);
        assertEq(registry.owedBalance(replacementPayee), 85e6);
        assertEq(registry.owedBalance(attackerPayee), 0);
    }

    function testAdminSwapKeepPolicyDoesNotReopenReservedOrPremiumLabelsToFreeClaims() public {
        vm.startPrank(op);
        registry.setReservations(cns, _one("heldlabel1"), _oneA(stranger));
        registry.setPremiumPrices(cns, _one("blockedone"), _oneU(5e6));
        vm.stopPrank();

        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, false);

        _expectSubmit(abi.encodeWithSelector(IShared.Reserved.selector, stranger), _claim(cns, "heldlabel1"));
        _expectSubmit(IShared.NotFree.selector, _claim(cns, "blockedone"));

        // The reserved claimant still gets its label, and ordinary labels remain free.
        uint256 reservedId = _submit(_claimFor(cns, COMMUNITY, "heldlabel1", stranger));
        assertEq(registry.ownerOf(reservedId), stranger);
        assertEq(registry.lockedRenewalPrice(reservedId), RENEWAL_PRICE);
        assertEq(registry.ownerOf(_issue("ordinaryname")), holder);
    }

    function testKeepPolicySwapThenNewOperatorEditsShareTheSameSlotsAndLaterRetireClearsThem() public {
        vm.prank(op);
        registry.setReservations(cns, _one("firstreserved"), _oneA(stranger));
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, false);

        // New operator can overwrite and clear entries inherited from the old one.
        vm.startPrank(newOp);
        registry.setReservations(cns, _one("firstreserved"), _oneA(buyer));
        registry.setPremiumPrices(cns, _one("newpremium"), _oneU(9e6));
        vm.stopPrank();
        assertEq(registry.reservedFor(cns, "firstreserved"), buyer);
        vm.prank(newOp);
        registry.clearPremiumPrices(cns, _one("newpremium"));
        (bool set,) = registry.premiumPriceOf(cns, "newpremium");
        assertFalse(set);

        // A later retiring swap clears everything and starts the first epoch.
        uint64 nextRevision = registry.policy(cns).revision + 1;
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true, 1, nextRevision);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);
        assertEq(registry.reservedFor(cns, "firstreserved"), address(0));
    }

    function testKeepPolicySwapToZeroOperatorClearsPendingAndKeepsPriceBook() public {
        vm.startPrank(op);
        registry.setLengthPrices(cns, _oneU(100e6));
        registry.setSalesEnabled(cns, true);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.stopPrank();

        vm.prank(admin);
        registry.setNamespaceOperator(cns, address(0), replacementPayee, RENEWAL_PRICE, false);

        assertEq(registry.saleConfig(cns).operator, address(0));
        assertFalse(registry.saleConfig(cns).salesEnabled);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.lengthPrices(cns)[0], 100e6);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
    }

    function testKeepPolicySwapIsAdminOnlyAndValidatesArguments() public {
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, false);
        vm.startPrank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(0), RENEWAL_PRICE, false);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(registry), RENEWAL_PRICE, false);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, uint256(type(uint128).max) + 1, false);
        vm.stopPrank();
        assertEq(registry.saleConfig(cns).operator, op);
    }

    function testKeepPolicySwapKeepsEarnedCreditsAndLockedRenewalPrices() public {
        _liveSale(op);
        uint256 id = _buy("plainname", 100e6);
        vm.prank(admin);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 250_000, false);
        assertEq(registry.owedBalance(payee), 85e6);
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);
        vm.prank(buyer);
        registry.renew(id, 1, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(replacementPayee), 85_000);
    }
}
