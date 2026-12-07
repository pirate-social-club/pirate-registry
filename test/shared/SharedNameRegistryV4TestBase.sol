// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {SharedNameRegistryV4} from "../../src/SharedNameRegistryV4.sol";
import {ISharedNameRegistryV4 as IShared} from "../../src/interfaces/ISharedNameRegistryV4.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";

abstract contract SharedNameRegistryV4TestBase is Test {
    // Disposable local fixtures only. These are not selected live fees or keys.
    uint256 internal constant GRANT_KEY = 0x12345;
    uint256 internal constant ALT_GRANT_KEY = 0x34567;
    // Launch default ~$0.10/year in 6-decimal USD stablecoin native units.
    uint256 internal constant RENEWAL_PRICE = 100_000;
    uint64 internal constant DEFAULT_AUTH_LIFETIME = 7 days;
    bytes32 internal constant COMMUNITY = keccak256("fixture-community-instance");
    address internal admin = makeAddr("platform-admin");
    address internal refresher = makeAddr("authority-refresher");
    address internal treasury = makeAddr("platform-treasury");
    address internal submitter = makeAddr("claim-submitter");
    address internal stranger = makeAddr("stranger");
    address internal holder = makeAddr("member-holder");
    address internal grantSigner;
    address internal altGrantSigner;
    MockUSDC internal token;
    SharedNameRegistryV4 internal registry;
    bytes32 internal ns;
    uint256 internal requests;

    function setUp() public virtual {
        vm.chainId(31337);
        vm.warp(1_800_000_000);
        vm.roll(100);
        grantSigner = vm.addr(GRANT_KEY);
        altGrantSigner = vm.addr(ALT_GRANT_KEY);
        token = new MockUSDC();
        registry = new SharedNameRegistryV4(admin, address(token), treasury);
        vm.prank(admin);
        registry.setRefresher(refresher);
        ns = _namespace("testtld", false);
        token.mint(holder, 1000e6);
        vm.prank(holder);
        token.approve(address(registry), type(uint256).max);
    }

    function _namespace(string memory tld, bool migration) internal returns (bytes32 id) {
        return _namespaceWith(tld, migration, admin, treasury, 10_000, DEFAULT_AUTH_LIFETIME, 8);
    }

    function _namespaceWith(
        string memory tld,
        bool migration,
        address operator_,
        address payee_,
        uint16 pirateFeeBps_,
        uint64 maxLifetime_,
        uint8 minFreeLength_
    ) internal returns (bytes32 id) {
        vm.startPrank(admin);
        id = registry.registerNamespace(tld, migration, operator_, payee_, pirateFeeBps_, maxLifetime_, RENEWAL_PRICE);
        registry.attestNamespace(
            id,
            keccak256("fixture-hns-authorization"),
            keccak256("fixture-hns-proof"),
            uint64(vm.getBlockTimestamp()),
            uint64(vm.getBlockTimestamp() + 1 days),
            !migration,
            bytes32(0)
        );
        registry.configurePolicy(id, 100, minFreeLength_);
        if (!migration) {
            registry.authorizeScope(_authorization(id, COMMUNITY), submitter, grantSigner, 50, 0);
        }
        vm.stopPrank();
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
        vm.prank(admin);
        registry.authorizeScope(a, submitter, grantSigner, limit, revision);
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
        vm.expectRevert(reason);
        vm.prank(admin);
        registry.authorizeScope(a, submitter, grantSigner, limit, revision);
    }

    function _issue(string memory label) internal returns (uint256) {
        return _submit(_claim(ns, label));
    }
}
