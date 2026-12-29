// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

contract SharedNameScopeValidityV5Test is SharedNameRegistryV5TestBase {
    bytes32 private constant OTHER = keccak256("fixture-other-community");

    event ScopeAuthorized(
        bytes32 indexed namespaceId,
        bytes32 indexed communityId,
        bytes32 indexed authorizationHash,
        IShared.ScopeAuthorization authorization,
        address submitter,
        address grantSigner,
        uint64 totalClaimLimit,
        uint64 revision
    );
    event ScopeRevoked(
        bytes32 indexed namespaceId, bytes32 indexed communityId, bytes32 indexed authorizationHash, uint64 revision
    );

    function _openShortTld(string memory tld, uint64 lifetime_) private returns (bytes32 id) {
        return _namespaceWith(tld, tldController, tldController, treasury, 10_000, lifetime_, 8);
    }

    function _rebind(bytes32 id, address newCtrl, bytes32 newAuthHash, address newPayee, uint64 lifetime_) private {
        IShared.Authority memory a = registry.authority(id);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: id,
            controller: newCtrl,
            authorizationHash: newAuthHash,
            evidenceHash: keccak256(abi.encode("rebind-proof", id, now_, newAuthHash)),
            observedAt: now_,
            validUntil: now_ + lifetime_,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(att);
        vm.prank(newCtrl);
        registry.rebindNamespace(att, sigs, newCtrl, newPayee, RENEWAL_PRICE);
    }

    function testUnverifiedCommunityBCannotBorrowCommunityAScope() public {
        assertTrue(registry.quote(ns, COMMUNITY, "member001").issuanceEnabled);
        IShared.Scope memory b = registry.scope(ns, OTHER);
        assertFalse(b.enabled);
        assertEq(b.authorizationHash, bytes32(0));
        assertFalse(registry.quote(ns, OTHER, "member001").issuanceEnabled);
        IShared.FreeClaim memory c = _claim(ns, "member001");
        c.communityId = OTHER;
        _expectSubmit(IShared.ScopeUnavailable.selector, c);
        assertEq(registry.policy(ns).totalClaims, 0);
    }

    function testDeadlineEqualNamespaceExpirySucceedsOnlyBeforeExpiry() public {
        bytes32 shortNs = _openShortTld("shortok", 100);
        IShared.FreeClaim memory c = _claim(shortNs, "member001");
        c.deadline = registry.authority(shortNs).validUntil;
        vm.warp(c.deadline - 1);
        assertEq(registry.ownerOf(_submit(c)), holder);
    }

    function testExactNamespaceExpiryRefusesEvenInclusiveGrantDeadline() public {
        bytes32 shortNs = _openShortTld("shortexp", 100);
        IShared.FreeClaim memory c = _claim(shortNs, "member001");
        c.deadline = registry.authority(shortNs).validUntil;
        vm.warp(c.deadline);
        _expectSubmit(IShared.AuthorityUnavailable.selector, c);
    }

    function testGrantDeadlineCannotExceedNamespaceValidity() public {
        bytes32 shortNs = _openShortTld("shortover", 100);
        IShared.FreeClaim memory c = _claim(shortNs, "member001");
        c.deadline = registry.authority(shortNs).validUntil + 1;
        _expectSubmit(IShared.GrantExpired.selector, c);
    }

    function testGrantDeadlineRemainsInclusiveWithinLiveScope() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        vm.warp(c.deadline);
        assertEq(registry.ownerOf(_submit(c)), holder);
    }

    function testElapsedGrantRefusesEvenWhenScopeIsLive() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        vm.warp(c.deadline + 1);
        _expectSubmit(IShared.GrantExpired.selector, c);
    }

    function testWrongNamespaceAuthorizationRefusesActivation() public {
        IShared.ScopeAuthorization memory a = _authorization(ns, COMMUNITY);
        a.namespaceAuthorizationHash = keccak256("wrong-namespace-authorization");
        _expectAuthorize(IShared.InvalidConfiguration.selector, a, 50);
    }

    function testZeroBindingFieldsRefuseActivation() public {
        for (uint256 field; field < 6; ++field) {
            IShared.ScopeAuthorization memory a = _authorization(ns, OTHER);
            if (field == 0) a.communityId = bytes32(0);
            if (field == 1) a.installationId = bytes32(0);
            if (field == 2) a.controller = address(0);
            if (field == 3) a.evidenceHash = bytes32(0);
            if (field == 4) a.namespaceAuthorizationHash = bytes32(0);
            if (field == 5) a.namespaceAuthorizationRevision = 0;
            _expectAuthorize(IShared.InvalidConfiguration.selector, a, 2);
        }
    }

    function testWrongCommitmentRefusesOtherwiseSignedClaim() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        c.scopeAuthorizationHash = registry.scopeAuthorizationHash(_authorization(ns, OTHER));
        _expectSubmit(IShared.RevisionMismatch.selector, c);
    }

    function testRevocationEmitsAndInvalidatesCollectedSignatures() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        bytes memory grant = _signGrant(c);
        vm.expectEmit(true, true, true, true, address(registry));
        emit ScopeRevoked(ns, COMMUNITY, c.scopeAuthorizationHash, 2);
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, 1);
        assertFalse(registry.quote(ns, COMMUNITY, c.label).issuanceEnabled);
        vm.expectRevert(IShared.ScopeUnavailable.selector);
        vm.prank(submitter);
        registry.claimFreeName(c, grant);
    }

    function testReactivationCannotReplayOldGrantEvenWithSameBinding() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        bytes memory grant = _signGrant(c);
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, 1);
        _authorize(_authorization(ns, COMMUNITY), 50);
        vm.expectRevert(IShared.RevisionMismatch.selector);
        vm.prank(submitter);
        registry.claimFreeName(c, grant);
    }

    function testExplicitBindingChangeRejectsOriginalGrant() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        IShared.ScopeAuthorization memory a = _authorization(ns, COMMUNITY);
        a.controller = stranger;
        _authorize(a, 50);
        _expectSubmit(IShared.RevisionMismatch.selector, c);
    }

    function testRevokeRefusesStaleCAS() public {
        vm.expectRevert(IShared.RevisionMismatch.selector);
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, 0);
    }

    function testNonControllerAndAdminCannotAdministerScopes() public {
        address[5] memory callers = [stranger, submitter, holder, grantSigner, admin];
        IShared.ScopeAuthorization memory a = _authorization(ns, COMMUNITY);
        for (uint256 index; index < callers.length; ++index) {
            vm.startPrank(callers[index]);
            vm.expectRevert(IShared.Unauthorized.selector);
            registry.authorizeScope(a, submitter, grantSigner, 50, 1);
            vm.expectRevert(IShared.Unauthorized.selector);
            registry.revokeScope(ns, COMMUNITY, 1);
            if (callers[index] != admin) {
                vm.expectRevert(IShared.Unauthorized.selector);
                registry.transferAdmin(callers[index]);
            }
            vm.stopPrank();
        }
    }

    function testSignerAndSubmitterMustRemainDifferentAndRotationInvalidatesPendingGrants() public {
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        vm.prank(tldController);
        registry.authorizeScope(_authorization(ns, COMMUNITY), grantSigner, grantSigner, 50, 1);

        uint256 firstId = _issue("member001");
        assertEq(registry.ownerOf(firstId), holder);
        IShared.FreeClaim memory pending = _claim(ns, "member002");
        bytes memory pendingGrant = _signGrant(pending);

        // Rotating grantSigner invalidates pending grants while preserving counters and receipts.
        vm.prank(tldController);
        registry.authorizeScope(_authorization(ns, COMMUNITY), submitter, altGrantSigner, 50, 1);
        assertEq(registry.scope(ns, COMMUNITY).totalClaims, 1);
        assertEq(registry.scope(ns, COMMUNITY).grantSigner, altGrantSigner);
        vm.expectRevert(IShared.RevisionMismatch.selector);
        vm.prank(submitter);
        registry.claimFreeName(pending, pendingGrant);

        // Rotating submitter invalidates pending grants as well.
        IShared.FreeClaim memory next = _claim(ns, "member002");
        bytes memory altGrant = _signature(ALT_GRANT_KEY, registry.requestHash(next));
        address newSubmitter = makeAddr("new-submitter");
        vm.prank(tldController);
        registry.authorizeScope(_authorization(ns, COMMUNITY), newSubmitter, altGrantSigner, 50, 2);
        vm.expectRevert(IShared.RevisionMismatch.selector);
        vm.prank(newSubmitter);
        registry.claimFreeName(next, altGrant);
        assertEq(registry.scope(ns, COMMUNITY).totalClaims, 1);
        assertEq(registry.claimReceipt(ns, COMMUNITY, bytes32(uint256(1))).tokenId, firstId);
    }

    function testNamespaceAuthorizationChangeClosesScopeUntilExplicitAdmission() public {
        vm.warp(vm.getBlockTimestamp() + 1);
        _rebind(ns, tldController, keccak256("changed-hns-authorization"), treasury, 1 days);
        assertFalse(registry.quote(ns, COMMUNITY, "member001").issuanceEnabled);
        _expectSubmit(IShared.AuthorityUnavailable.selector, _claim(ns, "member001"));

        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, true);
        assertFalse(registry.quote(ns, COMMUNITY, "member001").issuanceEnabled);
        _expectSubmit(IShared.ScopeUnavailable.selector, _claim(ns, "member001"));

        IShared.ScopeAuthorization memory a = _authorization(ns, COMMUNITY);
        a.namespaceAuthorizationHash = keccak256("changed-hns-authorization");
        a.namespaceAuthorizationRevision = registry.authority(ns).revision;
        _expectAuthorize(IShared.InvalidConfiguration.selector, a, 50);

        vm.prank(tldController);
        registry.configurePolicy(ns, 100, 8);
        _authorize(a, 50);
        assertEq(registry.ownerOf(_issue("member001")), holder);
    }

    function testFreshScopeCannotOverrideSuspendedNamespace() public {
        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, false);
        assertFalse(registry.quote(ns, COMMUNITY, "member001").issuanceEnabled);
        _expectSubmit(IShared.AuthorityUnavailable.selector, _claim(ns, "member001"));
    }

    function testLifetimeCapsSurviveRevocationAndReauthorization() public {
        _authorize(_authorization(ns, COMMUNITY), 1);
        _issue("member001");
        uint64 rev = registry.scope(ns, COMMUNITY).revision;
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, rev);
        _authorize(_authorization(ns, COMMUNITY), 1);
        assertEq(registry.scope(ns, COMMUNITY).totalClaims, 1);
        assertFalse(registry.quote(ns, COMMUNITY, "member002").issuanceEnabled);
        _expectSubmit(IShared.IssuanceLimit.selector, _claim(ns, "member002"));
        _expectAuthorize(IShared.InvalidConfiguration.selector, _authorization(ns, COMMUNITY), 0);
    }

    function testNamespaceCapRemainsSharedAcrossAuthorizedCommunities() public {
        vm.prank(tldController);
        registry.configurePolicy(ns, 1, 8);
        _authorize(_authorization(ns, OTHER), 2);
        _issue("member001");
        IShared.FreeClaim memory c = _claimFor(ns, OTHER, "member002", holder);
        _expectSubmit(IShared.IssuanceLimit.selector, c);
    }

    function testActivationEventAndStaleActivationRefusal() public {
        IShared.ScopeAuthorization memory a = _authorization(ns, OTHER);
        vm.expectEmit(true, true, true, true, address(registry));
        emit ScopeAuthorized(ns, OTHER, registry.scopeAuthorizationHash(a), a, submitter, grantSigner, 2, 1);
        _authorize(a, 2);
        vm.expectRevert(IShared.RevisionMismatch.selector);
        vm.prank(tldController);
        registry.authorizeScope(a, submitter, grantSigner, 2, 0);
    }

    function testAuthorizationDigestBindsChainContractAndEveryField() public {
        IShared.ScopeAuthorization memory a = _authorization(ns, COMMUNITY);
        bytes32 expected = keccak256(
            abi.encodePacked(
                hex"1901",
                keccak256(
                    abi.encode(
                        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                        keccak256("Community Names"),
                        keccak256("5"),
                        block.chainid,
                        address(registry)
                    )
                ),
                keccak256(
                    abi.encode(
                        registry.SCOPE_AUTHORIZATION_TYPEHASH(),
                        a.namespaceId,
                        a.communityId,
                        a.installationId,
                        a.controller,
                        a.namespaceAuthorizationHash,
                        a.namespaceAuthorizationRevision,
                        a.evidenceHash
                    )
                )
            )
        );
        assertEq(registry.scopeAuthorizationHash(a), expected);
        for (uint256 field; field < 7; ++field) {
            IShared.ScopeAuthorization memory changed = _authorization(ns, COMMUNITY);
            if (field == 0) changed.namespaceId = bytes32(uint256(1));
            if (field == 1) changed.communityId = OTHER;
            if (field == 2) changed.installationId = bytes32(uint256(2));
            if (field == 3) changed.controller = stranger;
            if (field == 4) changed.namespaceAuthorizationHash = bytes32(uint256(3));
            if (field == 5) changed.evidenceHash = bytes32(uint256(4));
            if (field == 6) changed.namespaceAuthorizationRevision = 2;
            assertNotEq(registry.scopeAuthorizationHash(changed), expected);
        }
        vm.chainId(6343);
        assertNotEq(registry.scopeAuthorizationHash(a), expected);
        vm.chainId(4326);
        assertNotEq(registry.scopeAuthorizationHash(a), expected);
    }

    function testIssuerGrantHashMatchesIndependentEncoding() public view {
        IShared.FreeClaim memory c = _claimView();
        bytes32 domainHash = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Community Names"),
                keccak256("5"),
                block.chainid,
                address(registry)
            )
        );
        bytes memory identity = abi.encode(
            registry.CLAIM_TYPEHASH(), c.requestId, c.communityId, c.namespaceId, keccak256(bytes(c.label)), c.recipient
        );
        bytes memory terms = abi.encode(
            c.generation,
            c.authorityRevision,
            c.policyRevision,
            c.scopeRevision,
            c.scopeAuthorizationHash,
            c.issuedAt,
            c.deadline,
            c.years_,
            c.maxCost
        );
        bytes32 structHash = keccak256(bytes.concat(identity, terms));
        assertEq(registry.requestHash(c), keccak256(abi.encodePacked(hex"1901", domainHash, structHash)));
        bytes32 otherDomain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Community Names"),
                keccak256("5"),
                block.chainid,
                stranger
            )
        );
        assertNotEq(registry.requestHash(c), keccak256(abi.encodePacked(hex"1901", otherDomain, structHash)));
    }

    function _claimView() private view returns (IShared.FreeClaim memory c) {
        IShared.NameQuote memory q = registry.quote(ns, COMMUNITY, "member001");
        c.requestId = bytes32(uint256(1));
        c.communityId = COMMUNITY;
        c.namespaceId = ns;
        c.label = "member001";
        c.recipient = holder;
        c.generation = q.generation;
        c.authorityRevision = q.authorityRevision;
        c.policyRevision = q.policyRevision;
        c.scopeRevision = q.scopeRevision;
        c.scopeAuthorizationHash = q.scopeAuthorizationHash;
        c.issuedAt = uint64(vm.getBlockTimestamp());
        c.deadline = uint64(vm.getBlockTimestamp() + 100);
        c.years_ = 1;
        c.maxCost = 0;
    }

    function testRevokedScopeRetainsNFTLockedRenewalReceiptAndClearsRecordsOnTransfer() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        uint256 id = _submit(c);
        IShared.ClaimReceipt memory receipt = registry.claimReceipt(ns, COMMUNITY, c.requestId);
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, c.scopeRevision);
        vm.prank(holder);
        registry.setRecord(id, bytes32(uint256(1)), hex"1234");
        assertEq(registry.record(id, bytes32(uint256(1))), hex"1234");
        vm.prank(holder);
        registry.transferFrom(holder, stranger, id);
        uint64 priorExpiry = registry.expiresAt(id);
        vm.prank(holder);
        registry.renew(id, 1, priorExpiry, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.ownerOf(id), stranger);
        assertEq(registry.record(id, bytes32(uint256(1))), "");
        assertEq(registry.recordVersion(id), 1);
        vm.prank(stranger);
        registry.setRecord(id, bytes32(uint256(1)), hex"5678");
        assertEq(registry.record(id, bytes32(uint256(1))), hex"5678");
        assertEq(registry.lockedRenewalPrice(id), RENEWAL_PRICE);
        assertEq(registry.expiresAt(id), priorExpiry + 365 days);
        IShared.ClaimReceipt memory retained = registry.claimReceipt(ns, COMMUNITY, c.requestId);
        assertEq(retained.requestHash, receipt.requestHash);
        assertEq(retained.tokenId, id);
        _expectSubmit(abi.encodeWithSelector(IShared.RequestAlreadyUsed.selector, receipt.requestHash, id), c);
    }

    function testAuthorizedCommunitiesShareUniquenessAndRetainOriginalReceiptAfterRelease() public {
        IShared.FreeClaim memory original = _claim(ns, "member001");
        uint256 oldId = _submit(original);
        _authorize(_authorization(ns, OTHER), 2);
        IShared.FreeClaim memory next = _claimFor(ns, OTHER, "member001", holder);
        _expectSubmit(IShared.Unavailable.selector, next);
        vm.warp(uint256(registry.expiresAt(oldId)) + 30 days);
        assertEq(uint256(registry.status(oldId)), uint256(IShared.Status.Released));
        // Permissionless refresh after lapse preserves revision so scopes survive.
        _refresh(ns, uint64(vm.getBlockTimestamp() + 1 days));
        next = _claimFor(ns, OTHER, "member001", holder);
        uint256 nextId = _submit(next);
        assertNotEq(nextId, oldId);
        assertEq(registry.generationOf(nextId), 2);
        assertEq(uint256(registry.status(oldId)), uint256(IShared.Status.Superseded));
        assertEq(registry.claimReceipt(ns, COMMUNITY, original.requestId).tokenId, oldId);
        assertEq(registry.policy(ns).totalClaims, 2);
        assertEq(registry.scope(ns, COMMUNITY).totalClaims, 1);
        assertEq(registry.scope(ns, OTHER).totalClaims, 1);
    }

    function testNamespaceObservationRefreshPreservesCollectedGrantAndCounters() public {
        _issue("member001");
        IShared.FreeClaim memory c = _claim(ns, "member002");
        bytes memory grant = _signGrant(c);
        IShared.Authority memory before_ = registry.authority(ns);
        IShared.Scope memory scopeBefore = registry.scope(ns, COMMUNITY);
        vm.warp(vm.getBlockTimestamp() + 10);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        bytes32 ev = keccak256("new-observation");
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: ns,
            controller: before_.controller,
            authorizationHash: before_.authorizationHash,
            evidenceHash: ev,
            observedAt: now_,
            validUntil: now_ + 10 days,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: before_.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(att);
        vm.expectEmit(true, false, false, true, address(registry));
        emit IShared.AuthorityAttested(
            ns,
            before_.authorizationHash,
            ev,
            now_,
            now_ + 10 days,
            before_.revision,
            before_.freshnessVersion + 1,
            true
        );
        vm.prank(stranger);
        registry.refreshNamespace(att, sigs);
        IShared.Authority memory after_ = registry.authority(ns);
        assertEq(after_.revision, before_.revision);
        assertEq(after_.authorizationHash, before_.authorizationHash);
        assertEq(after_.freshnessVersion, before_.freshnessVersion + 1);
        assertEq(after_.evidenceHash, ev);
        assertEq(registry.scope(ns, COMMUNITY).authorizationHash, scopeBefore.authorizationHash);
        assertEq(registry.scope(ns, COMMUNITY).revision, scopeBefore.revision);
        assertEq(registry.scope(ns, COMMUNITY).totalClaims, 1);
        assertEq(registry.scope(ns, COMMUNITY).totalClaimLimit, scopeBefore.totalClaimLimit);
        assertEq(registry.scope(ns, COMMUNITY).submitter, scopeBefore.submitter);
        assertEq(registry.scope(ns, COMMUNITY).grantSigner, grantSigner);
        assertEq(registry.policy(ns).totalClaims, 1);
        assertEq(registry.policy(ns).totalClaimLimit, 100);
        assertTrue(registry.quote(ns, COMMUNITY, c.label).issuanceEnabled);
        vm.prank(submitter);
        assertEq(registry.ownerOf(registry.claimFreeName(c, grant)), holder);
    }

    function testNamespaceRefreshCannotExtendOriginalSignedDeadline() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        bytes memory grant = _signGrant(c);
        vm.warp(uint256(c.deadline) + 1);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 10 days));
        assertTrue(registry.quote(ns, COMMUNITY, c.label).issuanceEnabled);
        vm.expectRevert(IShared.GrantExpired.selector);
        vm.prank(submitter);
        registry.claimFreeName(c, grant);
        assertEq(registry.policy(ns).totalClaims, 0);
    }

    function testNamespaceRefreshCannotReviveRevokedCommunityScope() public {
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, 1);
        vm.warp(vm.getBlockTimestamp() + 10);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 10 days));
        assertFalse(registry.quote(ns, COMMUNITY, "member001").issuanceEnabled);
        _expectSubmit(IShared.ScopeUnavailable.selector, _claim(ns, "member001"));
    }

    function testLapsedNamespaceRecoversViaPermissionlessRefreshPreservingScopes() public {
        bytes32 shortNs = _openShortTld("lapsed", 100);
        IShared.FreeClaim memory c = _claim(shortNs, "member001");
        c.deadline = registry.authority(shortNs).validUntil;
        bytes memory expiredGrant = _signGrant(c);

        // Allow attestation to lapse: issuance stops.
        vm.warp(c.deadline);
        assertFalse(registry.quote(shortNs, COMMUNITY, "member001").issuanceEnabled);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        vm.prank(submitter);
        registry.claimFreeName(c, expiredGrant);

        // Anyone relays a fresh checker-signed refresh: preserves revision and scope.
        vm.warp(vm.getBlockTimestamp() + 10);
        _refresh(shortNs, uint64(vm.getBlockTimestamp() + DEFAULT_AUTH_LIFETIME));
        assertEq(registry.authority(shortNs).revision, 1);
        assertEq(registry.authority(shortNs).freshnessVersion, 2);
        assertTrue(registry.quote(shortNs, COMMUNITY, "member001").issuanceEnabled);

        // Lapsed grant stays expired; fresh grant succeeds without re-authorizing scope.
        vm.expectRevert(IShared.GrantExpired.selector);
        vm.prank(submitter);
        registry.claimFreeName(c, expiredGrant);
        assertEq(registry.ownerOf(_submit(_claim(shortNs, "member001"))), holder);
    }

    function testNamespaceRevokeReenableCannotReuseOldScopeOrGrant() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        // Repeating current issuance setting preserves epoch.
        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, true);
        assertEq(registry.authority(ns).revision, 1);

        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, false);
        assertEq(registry.authority(ns).revision, 2);
        assertEq(registry.authority(ns).bindingRevision, 1);
        vm.warp(vm.getBlockTimestamp() + 1);
        IShared.Authority memory a = registry.authority(ns);
        // Refresh while local issuance is off succeeds without turning issuance on or changing revisions.
        IShared.NamespaceAttestation memory offRefresh = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: ns,
            controller: a.controller,
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256("next-proof"),
            observedAt: uint64(vm.getBlockTimestamp()),
            validUntil: uint64(vm.getBlockTimestamp() + 10 days),
            submitBy: uint64(vm.getBlockTimestamp() + 600),
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(offRefresh);
        registry.refreshNamespace(offRefresh, sigs);
        assertFalse(registry.authority(ns).issuanceEnabled);
        assertEq(registry.authority(ns).revision, 2);
        assertEq(registry.authority(ns).bindingRevision, 1);
        assertEq(registry.authority(ns).validUntil, uint64(vm.getBlockTimestamp() + 10 days));

        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, true);
        assertEq(registry.authority(ns).revision, 3);
        assertEq(registry.authority(ns).bindingRevision, 1);
        assertFalse(registry.quote(ns, COMMUNITY, c.label).issuanceEnabled);
        IShared.ScopeAuthorization memory sa = _authorization(ns, COMMUNITY);
        sa.namespaceAuthorizationRevision = 3;
        _authorize(sa, 50);
        _expectSubmit(IShared.RevisionMismatch.selector, c);
    }

    function testNamespaceOwnershipEpochReturningToSameHashCannotRestoreScope() public {
        IShared.FreeClaim memory c = _claim(ns, "member001");
        vm.warp(vm.getBlockTimestamp() + 1);
        _rebind(ns, tldController, keccak256("different-owner"), treasury, 1 days);
        vm.warp(vm.getBlockTimestamp() + 1);
        _rebind(ns, tldController, keccak256("fixture-hns-authorization"), treasury, 1 days);
        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, true);
        assertEq(registry.authority(ns).revision, 4);
        assertEq(registry.scope(ns, COMMUNITY).namespaceAuthorizationRevision, 1);
        assertFalse(registry.quote(ns, COMMUNITY, c.label).issuanceEnabled);
        _expectSubmit(IShared.ScopeUnavailable.selector, c);
        IShared.ScopeAuthorization memory current = _authorization(ns, COMMUNITY);
        current.namespaceAuthorizationRevision = 4;
        _expectAuthorize(IShared.InvalidConfiguration.selector, current, 50);
        vm.prank(tldController);
        registry.configurePolicy(ns, 100, 8);
        _authorize(current, 50);
        _expectSubmit(IShared.RevisionMismatch.selector, c);
    }

    function testNamespaceRefreshRejectsChangedBindingInvalidEvidenceAndUnboundedTime() public {
        IShared.Authority memory a = registry.authority(ns);
        uint64 obs = a.observedAt;
        // Same observedAt -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory sameObs = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: a.evidenceHash,
                observedAt: obs,
                validUntil: a.validUntil,
                submitBy: obs + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(sameObs);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(sameObs, sigs);
        }

        vm.warp(vm.getBlockTimestamp() + 1);
        uint64 now_ = uint64(vm.getBlockTimestamp());

        // Wrong authorizationHash -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: keccak256("other-binding"),
                evidenceHash: a.evidenceHash,
                observedAt: now_,
                validUntil: now_ + 10 days,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(att);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(att, sigs);
        }

        // Zero evidenceHash -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: bytes32(0),
                observedAt: now_,
                validUntil: now_ + 10 days,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(att);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(att, sigs);
        }

        // Future observedAt -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: a.evidenceHash,
                observedAt: now_ + 1,
                validUntil: now_ + 10 days,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(att);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(att, sigs);
        }

        // Shorter validUntil -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: a.evidenceHash,
                observedAt: now_,
                validUntil: a.validUntil - 1,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(att);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(att, sigs);
        }

        // Exceeds 30-day MAX_AUTHORITY_LIFETIME -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: a.evidenceHash,
                observedAt: now_,
                validUntil: now_ + 30 days + 1,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(att);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(att, sigs);
        }

        // Valid 30-day refresh succeeds.
        _refresh(ns, now_ + 30 days);
        assertEq(registry.authority(ns).revision, 1);
        assertEq(registry.authority(ns).freshnessVersion, 2);
    }

    function testNamespaceRefreshRejectsStaleRevisionAndReplay() public {
        IShared.Authority memory a = registry.authority(ns);
        vm.warp(vm.getBlockTimestamp() + 1);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory badRev = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: ns,
            controller: a.controller,
            authorizationHash: a.authorizationHash,
            evidenceHash: a.evidenceHash,
            observedAt: now_,
            validUntil: now_ + 10 days,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: 0
        });
        bytes[] memory badSigs = _signAttestation1(badRev);
        vm.expectRevert(IShared.RevisionMismatch.selector);
        registry.refreshNamespace(badRev, badSigs);

        // Valid refresh cannot be replayed because observedAt <= a.observedAt.
        IShared.NamespaceAttestation memory good = badRev;
        good.expectedRevision = 1;
        bytes[] memory goodSigs = _signAttestation1(good);
        registry.refreshNamespace(good, goodSigs);
        assertEq(registry.authority(ns).freshnessVersion, 2);

        vm.expectRevert(IShared.InvalidAttestation.selector);
        registry.refreshNamespace(good, goodSigs);
    }

    function testFixedCollectionMetadataRetainsERC721AndERC2981Surface() public view {
        assertEq(registry.name(), "Community Names");
        assertEq(registry.symbol(), "NAMES");
        assertTrue(registry.supportsInterface(0x80ac58cd));
        assertTrue(registry.supportsInterface(0x5b5e139f));
        assertTrue(registry.supportsInterface(0x49064906));
        assertTrue(registry.supportsInterface(0x2a55205a));
        assertTrue(registry.supportsInterface(0x01ffc9a7));
        assertFalse(registry.supportsInterface(0xffffffff));
    }

    function testTokenURIKeepsExistenceReleasedAndSupersededBehavior() public {
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0));
        registry.tokenURI(0);
        uint256 oldId = _issue("member001");
        string memory activeUri = registry.tokenURI(oldId);
        assertTrue(bytes(activeUri).length > 29);
        vm.warp(uint256(registry.expiresAt(oldId)) + 30 days);
        assertEq(uint256(registry.status(oldId)), uint256(IShared.Status.Released));
        string memory releasedUri = registry.tokenURI(oldId);
        assertTrue(bytes(releasedUri).length > 29);
        assertNotEq(keccak256(bytes(activeUri)), keccak256(bytes(releasedUri)));
        _refresh(ns, uint64(vm.getBlockTimestamp() + 1 days));
        uint256 currentId = _issue("member001");
        assertTrue(bytes(registry.tokenURI(currentId)).length > 29);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, oldId));
        registry.tokenURI(oldId);
    }

    function testFixedDomainViewAndInheritedDigestTrackCurrentChain() public {
        IShared.ScopeAuthorization memory a = _authorization(ns, COMMUNITY);
        bytes32 original = registry.scopeAuthorizationHash(a);
        _assertCurrentDomainView();
        vm.chainId(6343);
        _assertCurrentDomainView();
        assertNotEq(registry.scopeAuthorizationHash(a), original);
        vm.chainId(4326);
        _assertCurrentDomainView();
        assertNotEq(registry.scopeAuthorizationHash(a), original);
        vm.chainId(31337);
        _assertCurrentDomainView();
        assertEq(registry.scopeAuthorizationHash(a), original);
    }

    function _assertCurrentDomainView() private view {
        (
            bytes1 fields,
            string memory domainName,
            string memory version,
            uint256 chainId,
            address verifyingContract,
            bytes32 salt,
            uint256[] memory extensions
        ) = registry.eip712Domain();
        assertEq(uint256(uint8(fields)), 15);
        assertEq(domainName, "Community Names");
        assertEq(version, "5");
        assertEq(chainId, block.chainid);
        assertEq(verifyingContract, address(registry));
        assertEq(salt, bytes32(0));
        assertEq(extensions.length, 0);
    }

    function testLapsedAuthorityAndRevokedScopeDoNotBlockZeroPriceThirdPartyRenewalInGrace() public {
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](1);
        tiers[0] = IShared.PriceTier(type(uint256).max, 0);
        vm.prank(tldController);
        registry.setLengthPrices(ns, tiers);
        uint256 id = _issue("member001");
        vm.prank(tldController);
        registry.revokeScope(ns, COMMUNITY, 1);
        uint64 priorExpiry = registry.expiresAt(id);
        vm.warp(priorExpiry + 1);
        assertEq(uint256(registry.status(id)), uint256(IShared.Status.Grace));
        vm.prank(stranger);
        registry.renew(id, 1, priorExpiry, 0, vm.getBlockTimestamp());
        assertEq(uint256(registry.status(id)), uint256(IShared.Status.Active));
        assertEq(registry.ownerOf(id), holder);
    }
}
