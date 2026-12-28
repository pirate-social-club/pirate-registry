// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {SharedNameRegistryV5} from "../../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";

abstract contract SharedNameRegistryV5TestBase is Test {
    // Disposable local fixtures only. These are not selected live fees or keys.
    uint256 internal constant GRANT_KEY = 0x12345;
    uint256 internal constant ALT_GRANT_KEY = 0x34567;
    uint256 internal constant CHECKER1_KEY = 0x11111;
    uint256 internal constant CHECKER2_KEY = 0x22222;
    uint256 internal constant CHECKER3_KEY = 0x33333;
    // Launch default ~$0.10/year in 6-decimal USD stablecoin native units.
    uint256 internal constant RENEWAL_PRICE = 100_000;
    uint64 internal constant DEFAULT_AUTH_LIFETIME = 7 days;
    bytes32 internal constant COMMUNITY = keccak256("fixture-community-instance");
    address internal admin = makeAddr("platform-admin");
    address internal tldController = makeAddr("tld-controller");
    address internal treasury = makeAddr("platform-treasury");
    address internal submitter = makeAddr("claim-submitter");
    address internal stranger = makeAddr("stranger");
    address internal holder = makeAddr("member-holder");
    address internal grantSigner;
    address internal altGrantSigner;
    address internal checker1;
    address internal checker2;
    address internal checker3;
    MockUSDC internal token;
    SharedNameRegistryV5 internal registry;
    bytes32 internal ns;
    uint256 internal requests;

    function setUp() public virtual {
        vm.chainId(31337);
        vm.warp(1_800_000_000);
        vm.roll(100);
        grantSigner = vm.addr(GRANT_KEY);
        altGrantSigner = vm.addr(ALT_GRANT_KEY);
        checker1 = vm.addr(CHECKER1_KEY);
        checker2 = vm.addr(CHECKER2_KEY);
        checker3 = vm.addr(CHECKER3_KEY);
        token = new MockUSDC();
        address[] memory initialCheckers = new address[](1);
        initialCheckers[0] = checker1;
        registry = new SharedNameRegistryV5(admin, address(token), treasury, initialCheckers, 1);
        ns = _namespace("testtld");
        token.mint(holder, 1000e6);
        vm.prank(holder);
        token.approve(address(registry), type(uint256).max);
    }

    function _signAttestation(SharedNameRegistryV5 reg_, IShared.NamespaceAttestation memory att, uint256[] memory keys)
        internal
        view
        returns (bytes[] memory sigs)
    {
        uint256 count = keys.length;
        uint256[] memory sorted = new uint256[](count);
        for (uint256 i; i < count; ++i) {
            sorted[i] = keys[i];
        }
        // Insertion sort by ascending signer address so contract check `signer > lastSigner` passes.
        for (uint256 i = 1; i < count; ++i) {
            uint256 key = sorted[i];
            address addr = vm.addr(key);
            uint256 j = i;
            while (j > 0 && vm.addr(sorted[j - 1]) > addr) {
                sorted[j] = sorted[j - 1];
                --j;
            }
            sorted[j] = key;
        }
        bytes32 digest = reg_.attestationHash(att);
        sigs = new bytes[](count);
        for (uint256 i; i < count; ++i) {
            sigs[i] = _signature(sorted[i], digest);
        }
    }

    function _signAttestation1(IShared.NamespaceAttestation memory att) internal view returns (bytes[] memory sigs) {
        uint256[] memory keys = new uint256[](1);
        keys[0] = CHECKER1_KEY;
        return _signAttestation(registry, att, keys);
    }

    function _defaultTiers(uint256 renewalPrice_) internal pure returns (IShared.PriceTier[] memory tiers) {
        tiers = new IShared.PriceTier[](1);
        tiers[0] = IShared.PriceTier(type(uint256).max, renewalPrice_);
    }

    function _namespace(string memory tld) internal returns (bytes32 id) {
        return _namespaceWith(tld, tldController, tldController, treasury, 10_000, DEFAULT_AUTH_LIFETIME, 8);
    }

    function _defaultOpenConfig(
        bytes32 expectedId,
        address operator_,
        address payee_,
        uint16 maxPirateFeeBps_,
        uint8 minFreeLength_
    ) internal view returns (IShared.OpenConfig memory) {
        return IShared.OpenConfig({
            operator: operator_,
            payee: payee_,
            maxPirateFeeBps: maxPirateFeeBps_,
            royaltyBps: 0,
            totalClaimLimit: 100,
            minFreeLabelLength: minFreeLength_,
            lengthPrices: _defaultTiers(RENEWAL_PRICE),
            premiumPrices: new IShared.LabelPrice[](0),
            reservations: new IShared.InitialReservation[](0),
            enableScope: true,
            initialScope: IShared.InitialScope({
                authorization: _authorization(expectedId, COMMUNITY),
                submitter: submitter,
                grantSigner: grantSigner,
                totalClaimLimit: 50
            }),
            issuanceEnabled: true,
            salesEnabled: false
        });
    }

    function _namespaceWith(
        string memory tld,
        address controller_,
        address operator_,
        address payee_,
        uint16 pirateFeeBps_,
        uint64 lifetime_,
        uint8 minFreeLength_
    ) internal returns (bytes32 id) {
        uint16 savedDefault = registry.defaultPirateFeeBps();
        if (savedDefault != pirateFeeBps_) {
            vm.prank(admin);
            registry.setDefaultPirateFeeBps(pirateFeeBps_);
        }
        bytes32 expectedId = registry.namespaceIdFor(tld);
        IShared.NamespaceAttestation memory att;
        {
            uint64 now_ = uint64(vm.getBlockTimestamp());
            att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Open,
                namespaceId: expectedId,
                controller: controller_,
                authorizationHash: keccak256("fixture-hns-authorization"),
                evidenceHash: keccak256("fixture-hns-proof"),
                observedAt: now_,
                validUntil: now_ + (lifetime_ == 0 ? DEFAULT_AUTH_LIFETIME : lifetime_),
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: 0
            });
        }
        IShared.OpenConfig memory cfg = _defaultOpenConfig(expectedId, operator_, payee_, pirateFeeBps_, minFreeLength_);
        bytes[] memory sigs = _signAttestation1(att);
        vm.prank(controller_);
        id = registry.openNamespace(tld, att, sigs, cfg);
        if (savedDefault != pirateFeeBps_) {
            vm.prank(admin);
            registry.setDefaultPirateFeeBps(savedDefault);
        }
    }

    function _authorization(bytes32 id, bytes32 community) internal view returns (IShared.ScopeAuthorization memory) {
        return IShared.ScopeAuthorization({
            namespaceId: id,
            communityId: community,
            installationId: keccak256(abi.encode("fixture-installation", community)),
            controller: holder,
            namespaceAuthorizationHash: keccak256("fixture-hns-authorization"),
            namespaceAuthorizationRevision: 1,
            evidenceHash: keccak256(abi.encode("fixture-community-authorization", id, community))
        });
    }

    function _authorize(IShared.ScopeAuthorization memory a, uint64 limit) internal {
        uint64 revision = registry.scope(a.namespaceId, a.communityId).revision;
        address ctrl = registry.authority(a.namespaceId).controller;
        vm.prank(ctrl);
        registry.authorizeScope(a, submitter, grantSigner, limit, revision);
    }

    function _refresh(bytes32 id, uint64 validUntil_) internal {
        IShared.Authority memory a = registry.authority(id);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: id,
            controller: a.controller,
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256(abi.encode("fixture-refresh", id, now_, validUntil_)),
            observedAt: now_,
            validUntil: validUntil_,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(att);
        registry.refreshNamespace(att, sigs);
    }

    function _claim(bytes32 id, string memory label) internal returns (IShared.FreeClaim memory c) {
        return _claimFor(id, COMMUNITY, label, holder);
    }

    function _claimFor(bytes32 id, bytes32 community, string memory label, address recipient)
        internal
        returns (IShared.FreeClaim memory c)
    {
        IShared.NameQuote memory q = registry.quote(id, community, label);
        c = IShared.FreeClaim({
            requestId: bytes32(++requests),
            communityId: community,
            namespaceId: id,
            label: label,
            recipient: recipient,
            generation: q.generation,
            authorityRevision: q.authorityRevision,
            policyRevision: q.policyRevision,
            scopeRevision: q.scopeRevision,
            scopeAuthorizationHash: q.scopeAuthorizationHash,
            issuedAt: uint64(vm.getBlockTimestamp()),
            deadline: uint64(vm.getBlockTimestamp() + 600),
            years_: 1,
            maxCost: 0
        });
    }

    function _signature(uint256 key, bytes32 digest) internal pure returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, digest);
        return abi.encodePacked(r, s, v);
    }

    function _signGrant(IShared.FreeClaim memory c) internal view returns (bytes memory) {
        return _signature(GRANT_KEY, registry.requestHash(c));
    }

    function _submit(IShared.FreeClaim memory c) internal returns (uint256) {
        bytes memory grant = _signGrant(c);
        vm.prank(submitter);
        return registry.claimFreeName(c, grant);
    }

    function _expectSubmit(bytes4 reason, IShared.FreeClaim memory c) internal {
        _expectSubmit(abi.encodePacked(reason), c);
    }

    function _expectSubmit(bytes memory reason, IShared.FreeClaim memory c) internal {
        bytes memory grant = _signGrant(c);
        vm.expectRevert(reason);
        vm.prank(submitter);
        registry.claimFreeName(c, grant);
    }

    function _expectAuthorize(bytes4 reason, IShared.ScopeAuthorization memory a, uint64 limit) internal {
        uint64 revision = registry.scope(a.namespaceId, a.communityId).revision;
        address ctrl = registry.authority(a.namespaceId).controller;
        vm.expectRevert(reason);
        vm.prank(ctrl);
        registry.authorizeScope(a, submitter, grantSigner, limit, revision);
    }

    function _issue(string memory label) internal returns (uint256) {
        return _submit(_claim(ns, label));
    }
}
