// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";

contract SharedNameOperatorHandoverV5Test is SharedNameRegistryV5TestBase {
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
        uint256 resetAnnualRenewalPrice,
        bool retiredOperatorPolicy,
        uint64 overrideEpoch,
        uint64 policyRevision
    );
    event SalesEnabledSet(bytes32 indexed namespaceId, bool enabled, uint64 policyRevision);
    event NamespacePayeeSet(bytes32 indexed namespaceId, address indexed payee);

    function setUp() public override {
        super.setUp();
        cns = _namespaceWith("handover", tldController, op, payee, 1500, 30 days, 8);
        token.mint(buyer, 1000e6);
        vm.prank(buyer);
        token.approve(address(registry), type(uint256).max);
    }

    function _one(string memory v) private pure returns (string[] memory out) {
        out = new string[](1);
        out[0] = v;
    }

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

    function _oneA(address v) private pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = v;
    }

    function _liveSale(address who) private {
        vm.startPrank(who);
        registry.setLengthPrices(cns, _oneTier(100e6, RENEWAL_PRICE));
        registry.setSalesEnabled(cns, true);
        vm.stopPrank();
    }

    function _buy(string memory label, uint256 maxCost) private returns (uint256) {
        vm.prank(buyer);
        return registry.register(cns, label, 1, buyer, maxCost, type(uint256).max, 0, vm.getBlockTimestamp());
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
        registry.setLengthPrices(cns, _oneTier(100e6, 250_000));
        registry.setPremiumPrices(cns, _onePrem("gold", 300e6, 5e6));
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
        assertTrue(afterCfg.salesEnabled);
        assertEq(registry.policy(cns).revision, revBefore);
        (uint256 plainP, uint256 plainR) = registry.priceOf(cns, "plainname");
        assertEq(plainP, 100e6);
        assertEq(plainR, 250_000);
        (bool set, uint256 price, uint256 ren) = registry.premiumPriceOf(cns, "gold");
        assertTrue(set);
        assertEq(price, 300e6);
        assertEq(ren, 5e6);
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

    function testControllerCanCancelPendingHandoverWithoutChangingOperator() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.cancelNamespaceOperatorProposal(cns);
        vm.prank(tldController);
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

        // Admin and controller do not hold the operator slot, so neither can propose; controller uses setNamespaceOperator.
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeNamespaceOperator(cns, newOp);

        vm.prank(tldController);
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
        vm.prank(admin);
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
        vm.prank(tldController);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.cancelNamespaceOperatorProposal(unknown);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.pendingNamespaceOperator(unknown);
        vm.prank(tldController);
        vm.expectRevert(IShared.NamespaceUnknown.selector);
        registry.setNamespaceOperator(unknown, newOp, replacementPayee, RENEWAL_PRICE, true);
    }

    function testHandoverIsScopedToItsNamespace() public {
        bytes32 other = _namespaceWith("handoverb", tldController, otherNewOp, payee, 1500, 30 days, 8);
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
    // Pending handover cleared by rebind and controller override
    // ------------------------------------------------------------------

    function testRebindClearsPendingHandover() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);

        address newController = makeAddr("new-tld-controller");
        vm.warp(vm.getBlockTimestamp() + 1);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.Authority memory a = registry.authority(cns);
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: cns,
            controller: newController,
            authorizationHash: keccak256("new-tld-owner-epoch"),
            evidenceHash: keccak256("proof-2"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(att);

        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, newOp);
        vm.prank(newController);
        registry.rebindNamespace(att, sigs, address(0), replacementPayee, RENEWAL_PRICE);

        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.saleConfig(cns).operator, address(0));
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, address(0));

        // The cleared proposal also cannot be revived once the new controller installs a fresh operator.
        vm.prank(newController);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    function testControllerOverrideClearsPendingHandover() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);

        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, newOp);
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);

        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    function testControllerClearOperatorToZeroClearsPendingAndRemovesAllOperatorPower() public {
        vm.prank(op);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.prank(tldController);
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
        registry.setLengthPrices(cns, _oneTier(1, 1));
        registry.setPremiumPrices(cns, _onePrem("premiumone", 1, 2));
        registry.setReservations(cns, _one("reservedone"), _oneA(attackerPayee));
        registry.setSalesEnabled(cns, true);
        vm.stopPrank();
        (uint256 oldP, uint256 oldR) = registry.priceOf(cns, "plainname");
        assertEq(oldP, 1);
        assertEq(oldR, 1);

        uint64 revBefore = registry.policy(cns).revision;
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, newOp, replacementPayee, RENEWAL_PRICE, true, 1, revBefore + 1);
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        IShared.SaleConfig memory sc = registry.saleConfig(cns);
        assertEq(sc.operator, newOp);
        assertEq(sc.payee, replacementPayee);
        assertFalse(sc.salesEnabled);
        assertEq(sc.pirateFeeBps, 1500);
        assertEq(registry.policy(cns).revision, revBefore + 1);

        IShared.PriceTier[] memory tiers = registry.lengthPrices(cns);
        assertEq(tiers.length, 1);
        assertEq(tiers[0].primaryPrice, NFS);
        assertEq(tiers[0].annualRenewalPrice, RENEWAL_PRICE);
        (uint256 pPlain, uint256 rPlain) = registry.priceOf(cns, "plainname");
        assertEq(pPlain, NFS);
        assertEq(rPlain, RENEWAL_PRICE);
        (bool set, uint256 pPrem, uint256 rPrem) = registry.premiumPriceOf(cns, "premiumone");
        assertFalse(set);
        assertEq(pPrem, 0);
        assertEq(rPrem, 0);
        (uint256 effPremP, uint256 effPremR) = registry.priceOf(cns, "premiumone");
        assertEq(effPremP, NFS);
        assertEq(effPremR, RENEWAL_PRICE);
        assertEq(registry.reservedFor(cns, "reservedone"), address(0));

        // The old key cannot act and a buyer cannot register at the old price.
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        vm.prank(buyer);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.register(cns, "plainname", 1, buyer, 1, type(uint256).max, 0, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(attackerPayee), 0);

        // Even once the new operator turns sales on, nothing from the old operator's price book applies.
        vm.prank(newOp);
        registry.setSalesEnabled(cns, true);
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(cns, "plainname", 1, buyer, 1, type(uint256).max, 0, vm.getBlockTimestamp());
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(cns, "premiumone", 1, buyer, 1, type(uint256).max, 0, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(attackerPayee), 0);
        // The reservation held for the old operator's address no longer blocks a buyer.
        vm.prank(newOp);
        registry.setLengthPrices(cns, _oneTier(50e6, RENEWAL_PRICE));
        _buy("reservedone", 50e6);
        assertEq(registry.owedBalance(replacementPayee), 42_500_000);
        assertEq(registry.owedBalance(attackerPayee), 0);
    }

    function testAdminSwapResetsFreeClaimOverridesFromOldOperator() public {
        // Old operator reserves a free label for an address and blocks another with a premium price.
        vm.startPrank(op);
        registry.setReservations(cns, _one("heldlabel1"), _oneA(stranger));
        registry.setPremiumPrices(cns, _onePrem("blockedone", 5e6, 7e6));
        vm.stopPrank();
        _expectSubmit(abi.encodeWithSelector(IShared.Reserved.selector, stranger), _claim(cns, "heldlabel1"));
        _expectSubmit(IShared.NotFree.selector, _claim(cns, "blockedone"));

        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        // Both labels are claimable again and lock the controller-chosen renewal price.
        uint256 id1 = _issue("heldlabel1");
        uint256 id2 = _issue("blockedone");
        assertEq(registry.ownerOf(id1), holder);
        assertEq(registry.ownerOf(id2), holder);
        assertEq(registry.lockedRenewalPrice(id1), RENEWAL_PRICE);
        assertEq(registry.lockedRenewalPrice(id2), RENEWAL_PRICE);
    }

    function testNewOperatorOverridesAfterSwapUseTheNewEpochAndAreIndependent() public {
        vm.prank(op);
        registry.setPremiumPrices(cns, _onePrem("oldpremium", 7e6, 3e6));
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        vm.startPrank(newOp);
        registry.setPremiumPrices(cns, _onePrem("newpremium", 9e6, 4e6));
        registry.setReservations(cns, _one("newreserved"), _oneA(buyer));
        registry.setSalesEnabled(cns, true);
        vm.stopPrank();

        (bool oldSet,,) = registry.premiumPriceOf(cns, "oldpremium");
        (bool newSet, uint256 newPrice, uint256 newRenewal) = registry.premiumPriceOf(cns, "newpremium");
        assertFalse(oldSet);
        assertTrue(newSet);
        assertEq(newPrice, 9e6);
        assertEq(newRenewal, 4e6);
        assertEq(registry.reservedFor(cns, "newreserved"), buyer);
        assertEq(registry.quotePaid(cns, "newreserved", 1).reservedFor, buyer);
        uint256 newId = _buy("newpremium", 9e6);
        assertEq(registry.lockedRenewalPrice(newId), 4e6);
        assertEq(registry.owedBalance(replacementPayee), 7_650_000);

        // clearPremiumPrices acts on the current epoch.
        vm.prank(newOp);
        registry.clearPremiumPrices(cns, _one("newpremium"));
        (newSet,,) = registry.premiumPriceOf(cns, "newpremium");
        assertFalse(newSet);
    }

    function testAdminSwapKeepsEarnedCreditsWithOldPayeeAndLockedRenewalPrices() public {
        _liveSale(op);
        uint256 id = _buy("plainname", 100e6);
        assertEq(registry.owedBalance(payee), 85e6);

        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 250_000, true);

        // Credits already earned remain withdrawable by their payee.
        assertEq(registry.owedBalance(payee), 85e6);
        registry.withdraw(payee);
        assertEq(token.balanceOf(payee), 85e6);

        // The issued name keeps its locked renewal price and the new payee receives the renewal.
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);
        uint64 exp1 = registry.expiresAt(id);
        vm.prank(buyer);
        registry.renew(id, 1, exp1, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(replacementPayee), 85_000);
    }

    function testControllerSwapInvalidArgumentsAreRefused() public {
        vm.startPrank(tldController);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(0), RENEWAL_PRICE, true);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(registry), RENEWAL_PRICE, true);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, uint256(type(uint128).max) + 1, true);
        vm.stopPrank();
        assertEq(registry.saleConfig(cns).operator, op);
    }

    function testOnlyControllerCanReplaceOperator() public {
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, stranger, stranger, 0, true);
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, admin, admin, 0, true);
        assertEq(registry.saleConfig(cns).operator, op);
    }

    function testSwapInOneNamespaceDoesNotTouchAnotherNamespace() public {
        bytes32 other = _namespaceWith("handoverb", tldController, otherNewOp, payee, 1500, 30 days, 8);
        vm.startPrank(otherNewOp);
        registry.setLengthPrices(other, _oneTier(11e6, 2e6));
        registry.setPremiumPrices(other, _onePrem("plainname", 13e6, 4e6));
        registry.setSalesEnabled(other, true);
        vm.stopPrank();

        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);

        assertTrue(registry.saleConfig(other).salesEnabled);
        assertEq(registry.saleConfig(other).operator, otherNewOp);
        (uint256 opP, uint256 opR) = registry.priceOf(other, "plainname");
        assertEq(opP, 13e6);
        assertEq(opR, 4e6);
        assertEq(registry.lengthPrices(other)[0].primaryPrice, 11e6);
        assertEq(registry.lengthPrices(other)[0].annualRenewalPrice, 2e6);
    }

    function testControllerCanReplaceOperatorRepeatedlyAndEpochAdvancesEachTime() public {
        vm.prank(op);
        registry.setReservations(cns, _one("firstreserved"), _oneA(stranger));
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(newOp);
        registry.setReservations(cns, _one("secondreserved"), _oneA(stranger));
        assertEq(registry.reservedFor(cns, "secondreserved"), stranger);

        uint64 nextRevision = registry.policy(cns).revision + 1;
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true, 2, nextRevision);
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);
        assertEq(registry.reservedFor(cns, "secondreserved"), address(0));
        assertEq(registry.reservedFor(cns, "firstreserved"), address(0));
    }

    function testVoluntaryRotationAfterControllerSwapStillWorks() public {
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, true);
        vm.prank(newOp);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.prank(otherNewOp);
        registry.acceptNamespaceOperator(cns);
        assertEq(registry.saleConfig(cns).operator, otherNewOp);
    }

    // ------------------------------------------------------------------
    // Controller swap with retireOperatorPolicy = false (lost-key recovery)
    // ------------------------------------------------------------------

    function testControllerSwapKeepPolicyResetsPayeeAndSalesButKeepsFullPriceBookAndRejectsNonzeroReset() public {
        vm.startPrank(op);
        registry.setNamespacePayee(cns, attackerPayee);
        registry.setLengthPrices(cns, _oneTier(100e6, 250_000));
        registry.setPremiumPrices(cns, _onePrem("premiumone", 300e6, 5e6));
        registry.setReservations(cns, _one("reservedone"), _oneA(holder));
        registry.setSalesEnabled(cns, true);
        registry.proposeNamespaceOperator(cns, otherNewOp);
        vm.stopPrank();

        // When retireOperatorPolicy is false, passing a nonzero reset renewal price is refused.
        vm.prank(tldController);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, RENEWAL_PRICE, false);

        uint64 revBefore = registry.policy(cns).revision;
        vm.expectEmit(true, true, false, true, address(registry));
        emit NamespaceOperatorProposalCleared(cns, otherNewOp);
        vm.expectEmit(true, false, false, true, address(registry));
        emit SalesEnabledSet(cns, false, revBefore + 1);
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, newOp, replacementPayee, 0, false, 0, revBefore + 1);
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 0, false);

        IShared.SaleConfig memory sc = registry.saleConfig(cns);
        assertEq(sc.operator, newOp);
        assertEq(sc.payee, replacementPayee);
        assertFalse(sc.salesEnabled);
        assertEq(registry.policy(cns).revision, revBefore + 1);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));

        // The price book (both first-year and renewal prices), premium prices and reservations are untouched.
        assertEq(registry.lengthPrices(cns)[0].primaryPrice, 100e6);
        assertEq(registry.lengthPrices(cns)[0].annualRenewalPrice, 250_000);
        (uint256 plainP, uint256 plainR) = registry.priceOf(cns, "plainname");
        assertEq(plainP, 100e6);
        assertEq(plainR, 250_000);
        (bool set, uint256 price, uint256 ren) = registry.premiumPriceOf(cns, "premiumone");
        assertTrue(set);
        assertEq(price, 300e6);
        assertEq(ren, 5e6);
        assertEq(registry.reservedFor(cns, "reservedone"), holder);

        // Old key is powerless and sales stay off until the new operator turns them on.
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSalesEnabled(cns, true);
        vm.prank(buyer);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.register(cns, "plainname", 1, buyer, 100e6, type(uint256).max, 0, vm.getBlockTimestamp());

        vm.prank(newOp);
        registry.setSalesEnabled(cns, true);
        uint256 boughtId = _buy("plainname", 100e6);
        assertEq(registry.lockedRenewalPrice(boughtId), 250_000);
        assertEq(registry.owedBalance(replacementPayee), 85e6);
        assertEq(registry.owedBalance(attackerPayee), 0);
    }

    function testControllerSwapKeepPolicyDoesNotReopenReservedOrPremiumLabelsToFreeClaims() public {
        vm.startPrank(op);
        registry.setReservations(cns, _one("heldlabel1"), _oneA(stranger));
        registry.setPremiumPrices(cns, _onePrem("blockedone", 5e6, 2e6));
        vm.stopPrank();

        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 0, false);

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
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 0, false);

        // New operator can overwrite and clear entries inherited from the old one.
        vm.startPrank(newOp);
        registry.setReservations(cns, _one("firstreserved"), _oneA(buyer));
        registry.setPremiumPrices(cns, _onePrem("newpremium", 9e6, 3e6));
        vm.stopPrank();
        assertEq(registry.reservedFor(cns, "firstreserved"), buyer);
        vm.prank(newOp);
        registry.clearPremiumPrices(cns, _one("newpremium"));
        (bool set,,) = registry.premiumPriceOf(cns, "newpremium");
        assertFalse(set);

        // A later retiring swap clears everything and starts the first epoch.
        uint64 nextRevision = registry.policy(cns).revision + 1;
        vm.expectEmit(true, true, true, true, address(registry));
        emit NamespaceOperatorReplaced(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true, 1, nextRevision);
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, otherNewOp, replacementPayee, RENEWAL_PRICE, true);
        assertEq(registry.reservedFor(cns, "firstreserved"), address(0));
    }

    function testKeepPolicySwapToZeroOperatorClearsPendingAndKeepsPriceBook() public {
        vm.startPrank(op);
        registry.setLengthPrices(cns, _oneTier(100e6, 250_000));
        registry.setSalesEnabled(cns, true);
        registry.proposeNamespaceOperator(cns, newOp);
        vm.stopPrank();

        vm.prank(tldController);
        registry.setNamespaceOperator(cns, address(0), replacementPayee, 0, false);

        assertEq(registry.saleConfig(cns).operator, address(0));
        assertFalse(registry.saleConfig(cns).salesEnabled);
        assertEq(registry.pendingNamespaceOperator(cns), address(0));
        assertEq(registry.lengthPrices(cns)[0].primaryPrice, 100e6);
        assertEq(registry.lengthPrices(cns)[0].annualRenewalPrice, 250_000);
        vm.prank(newOp);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.acceptNamespaceOperator(cns);
    }

    function testKeepPolicySwapIsControllerOnlyAndValidatesArguments() public {
        vm.prank(op);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 0, false);
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 0, false);
        vm.startPrank(tldController);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(0), 0, false);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, address(registry), 0, false);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 1, false);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, uint256(type(uint128).max) + 1, false);
        vm.stopPrank();
        assertEq(registry.saleConfig(cns).operator, op);
    }

    function testKeepPolicySwapKeepsEarnedCreditsAndLockedRenewalPrices() public {
        _liveSale(op);
        uint256 id = _buy("plainname", 100e6);
        vm.prank(tldController);
        registry.setNamespaceOperator(cns, newOp, replacementPayee, 0, false);
        assertEq(registry.owedBalance(payee), 85e6);
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);
        uint64 exp2 = registry.expiresAt(id);
        vm.prank(buyer);
        registry.renew(id, 1, exp2, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.owedBalance(replacementPayee), 85_000);
    }
}
