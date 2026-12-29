// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC2981} from "@openzeppelin/contracts/interfaces/IERC2981.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {SharedNameRegistryV5} from "../../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";
import {
    MockSuccessorV5,
    BadMagicSuccessorV5,
    RevertingSuccessorV5,
    ReentrantSuccessorV5
} from "../mocks/MockSuccessorV5.sol";

contract RejectingReceiverV5 is IERC721Receiver {
    error ReceiverRefused();

    function onERC721Received(address, address, uint256, bytes calldata) external pure override returns (bytes4) {
        revert ReceiverRefused();
    }
}

contract ForwardingReceiverV5 is IERC721Receiver {
    address public immutable targetRegistry;
    address public immutable forwardTo;

    constructor(address targetRegistry_, address forwardTo_) {
        targetRegistry = targetRegistry_;
        forwardTo = forwardTo_;
    }

    function onERC721Received(address, address, uint256 tokenId, bytes calldata) external override returns (bytes4) {
        SharedNameRegistryV5(targetRegistry).transferFrom(address(this), forwardTo, tokenId);
        return IERC721Receiver.onERC721Received.selector;
    }
}

/// @notice Operator-receiver contract that tries to reenter `gift` inside `onERC721Received`.
contract ReentrantGiftReceiverV5 is IERC721Receiver {
    SharedNameRegistryV5 public immutable target;
    bytes32 public namespaceId;
    bool public attempted;
    bytes public revertData;

    constructor(SharedNameRegistryV5 target_) {
        target = target_;
    }

    function startGift(bytes32 namespaceId_, string calldata firstLabel) external returns (uint256) {
        namespaceId = namespaceId_;
        attempted = false;
        revertData = "";
        return target.gift(namespaceId_, firstLabel, address(this));
    }

    function onERC721Received(address, address, uint256, bytes calldata) external override returns (bytes4) {
        if (!attempted) {
            attempted = true;
            try target.gift(namespaceId, "reenteredgift", address(this)) {}
            catch (bytes memory err) {
                revertData = err;
            }
        }
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract SharedNameOpenTldsV5Test is SharedNameRegistryV5TestBase {
    uint256 private constant NFS = type(uint256).max;
    uint256 private constant CHECKER4_KEY = 0x44444;
    uint256 private constant STRANGER_KEY = 0x55555;

    event FreeNameClaimed(
        bytes32 indexed namespaceId,
        bytes32 indexed communityId,
        bytes32 indexed requestId,
        bytes32 requestHash,
        bytes32 nameKey,
        string label,
        uint256 tokenId,
        uint64 generation,
        address recipient,
        uint64 expiry,
        uint256 annualRenewalPrice,
        uint16 royaltyBps
    );

    event NameRegistered(
        bytes32 indexed namespaceId,
        bytes32 indexed nameKey,
        string label,
        uint256 indexed tokenId,
        uint64 generation,
        address recipient,
        address payer,
        uint64 expiry,
        uint256 primaryPrice,
        uint256 annualRenewalPrice,
        uint16 royaltyBps,
        uint256 cost
    );
    event NameGifted(bytes32 indexed namespaceId, uint256 indexed tokenId, address indexed recipient, address operator);
    event TokenExported(
        uint256 indexed tokenId,
        bytes32 indexed namespaceId,
        address indexed successor,
        address holder,
        uint64 recordVersion
    );

    function _deployTwoOfThree() private returns (SharedNameRegistryV5 reg) {
        address[] memory list = new address[](3);
        list[0] = checker1;
        list[1] = checker2;
        list[2] = checker3;
        reg = new SharedNameRegistryV5(admin, address(token), treasury, list, 2);
    }

    function _twoKeys(uint256 k1, uint256 k2) private pure returns (uint256[] memory keys) {
        keys = new uint256[](2);
        keys[0] = k1;
        keys[1] = k2;
    }

    function _oneKey(uint256 k1) private pure returns (uint256[] memory keys) {
        keys = new uint256[](1);
        keys[0] = k1;
    }

    function _openAtt(SharedNameRegistryV5 reg, string memory tld, address ctrl, uint64 lifetime_)
        private
        view
        returns (IShared.NamespaceAttestation memory)
    {
        uint64 now_ = uint64(vm.getBlockTimestamp());
        return IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: reg.namespaceIdFor(tld),
            controller: ctrl,
            authorizationHash: keccak256(abi.encode("auth", tld, ctrl)),
            evidenceHash: keccak256(abi.encode("ev", tld, now_)),
            observedAt: now_,
            validUntil: now_ + lifetime_,
            submitBy: now_ + 600,
            checkerEpoch: reg.checkerEpoch(),
            expectedRevision: 0
        });
    }

    function _simpleOpenConfig(address op_, address payee_, uint16 maxFee, uint16 royalty_, bool active)
        private
        pure
        returns (IShared.OpenConfig memory)
    {
        IShared.ScopeAuthorization memory emptyAuth;
        return IShared.OpenConfig({
            operator: op_,
            payee: payee_,
            maxPirateFeeBps: maxFee,
            royaltyBps: royalty_,
            totalClaimLimit: 50,
            minFreeLabelLength: 8,
            lengthPrices: _defaultTiers(RENEWAL_PRICE),
            premiumPrices: new IShared.LabelPrice[](0),
            reservations: new IShared.InitialReservation[](0),
            enableScope: false,
            initialScope: IShared.InitialScope(emptyAuth, address(0), address(0), 0),
            issuanceEnabled: active,
            salesEnabled: false
        });
    }

    // ---------------------------------------------------------------------
    // A. Checkers, threshold, epoch, timelocks and attestation attacks
    // ---------------------------------------------------------------------

    function testTwoOfThreeCheckersAndAttestationAttacks() public {
        SharedNameRegistryV5 reg = _deployTwoOfThree();
        assertEq(reg.checkerThreshold(), 2);
        assertEq(reg.checkerEpoch(), 1);
        assertEq(reg.checkers().length, 3);
        assertTrue(reg.isChecker(checker1));
        assertTrue(reg.isChecker(checker2));
        assertTrue(reg.isChecker(checker3));

        IShared.NamespaceAttestation memory att = _openAtt(reg, "openone", tldController, 30 days);
        IShared.OpenConfig memory cfg = _simpleOpenConfig(tldController, treasury, 0, 0, true);

        // 1. One stolen checker below 2-of-3 threshold fails.
        {
            bytes[] memory oneSig = _signAttestation(reg, att, _oneKey(CHECKER1_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.InsufficientCheckerSignatures.selector);
            reg.openNamespace("openone", att, oneSig, cfg);
        }

        // 2. Duplicate signature from the same checker fails.
        {
            bytes memory s1 = _signature(CHECKER1_KEY, reg.attestationHash(att));
            bytes[] memory dup = new bytes[](2);
            dup[0] = s1;
            dup[1] = s1;
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidSignature.selector);
            reg.openNamespace("openone", att, dup, cfg);
        }

        // 3. Unsorted descending signatures fail.
        {
            bytes[] memory sorted = _signAttestation(reg, att, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            bytes[] memory reversed = new bytes[](2);
            reversed[0] = sorted[1];
            reversed[1] = sorted[0];
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidSignature.selector);
            reg.openNamespace("openone", att, reversed, cfg);
        }

        // 4. Unknown signer paired with valid checker fails.
        {
            bytes[] memory badSigner = _signAttestation(reg, att, _twoKeys(CHECKER1_KEY, STRANGER_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.Unauthorized.selector);
            reg.openNamespace("openone", att, badSigner, cfg);
        }

        // 5. Wrong checkerEpoch fails.
        {
            IShared.NamespaceAttestation memory wrongEpoch = _openAtt(reg, "openone", tldController, 30 days);
            wrongEpoch.checkerEpoch = 2;
            bytes[] memory sigs = _signAttestation(reg, wrongEpoch, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.CheckerEpochMismatch.selector);
            reg.openNamespace("openone", wrongEpoch, sigs, cfg);
        }

        // 6. Expired submitBy fails.
        {
            IShared.NamespaceAttestation memory expired = _openAtt(reg, "openone", tldController, 30 days);
            expired.submitBy = uint64(vm.getBlockTimestamp() - 1);
            bytes[] memory sigs = _signAttestation(reg, expired, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.AttestationExpired.selector);
            reg.openNamespace("openone", expired, sigs, cfg);
        }

        // 7. Early / future observedAt fails.
        {
            IShared.NamespaceAttestation memory early = _openAtt(reg, "openone", tldController, 30 days);
            early.observedAt = uint64(vm.getBlockTimestamp() + 1);
            bytes[] memory sigs = _signAttestation(reg, early, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            reg.openNamespace("openone", early, sigs, cfg);
        }

        // 8. Wrong action fails (Rebind signed instead of Open).
        {
            IShared.NamespaceAttestation memory wrongAction = _openAtt(reg, "openone", tldController, 30 days);
            wrongAction.action = IShared.AttestationAction.Rebind;
            bytes[] memory sigs = _signAttestation(reg, wrongAction, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            reg.openNamespace("openone", wrongAction, sigs, cfg);
        }

        // 9. Foreign namespaceId (attestation for openone submitted for opentwo) fails.
        {
            bytes[] memory sigs = _signAttestation(reg, att, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            reg.openNamespace("opentwo", att, sigs, cfg);
        }

        // 10. Non-controller caller (relayer/stranger) fails.
        {
            bytes[] memory sigs = _signAttestation(reg, att, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(stranger);
            vm.expectRevert(IShared.Unauthorized.selector);
            reg.openNamespace("openone", att, sigs, cfg);
        }

        // 11. Valid 2-of-3 open succeeds; exact replay fails NamespaceAlreadyExists.
        bytes[] memory validSigs = _signAttestation(reg, att, _twoKeys(CHECKER2_KEY, CHECKER3_KEY));
        vm.prank(tldController);
        bytes32 id = reg.openNamespace("openone", att, validSigs, cfg);
        assertEq(reg.authority(id).controller, tldController);

        vm.prank(tldController);
        vm.expectRevert(IShared.NamespaceAlreadyExists.selector);
        reg.openNamespace("openone", att, validSigs, cfg);

        // 12. Cross-TLD initialScope hijack inside openNamespace fails.
        {
            IShared.NamespaceAttestation memory att2 = _openAtt(reg, "opentwo", stranger, 30 days);
            IShared.OpenConfig memory hijackCfg = _simpleOpenConfig(stranger, stranger, 0, 0, true);
            hijackCfg.enableScope = true;
            hijackCfg.initialScope = IShared.InitialScope({
                authorization: IShared.ScopeAuthorization({
                    namespaceId: id, // victim TLD instead of opentwo!
                    communityId: COMMUNITY,
                    installationId: keccak256("inst"),
                    controller: stranger,
                    namespaceAuthorizationHash: reg.authority(id).authorizationHash,
                    namespaceAuthorizationRevision: 1,
                    evidenceHash: keccak256("ev")
                }),
                submitter: submitter,
                grantSigner: grantSigner,
                totalClaimLimit: 10
            });
            bytes[] memory sigs2 = _signAttestation(reg, att2, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));
            vm.prank(stranger);
            vm.expectRevert(IShared.InvalidConfiguration.selector);
            reg.openNamespace("opentwo", att2, sigs2, hijackCfg);
        }
    }

    function testCheckerAdminTimelocksAndEpochInvalidation() public {
        SharedNameRegistryV5 reg = _deployTwoOfThree();
        address checker4 = vm.addr(CHECKER4_KEY);

        // Sign an open attestation at epoch 1 before checker rotation.
        IShared.NamespaceAttestation memory epoch1Att = _openAtt(reg, "staleepoch", tldController, 10 days);
        bytes[] memory epoch1Sigs = _signAttestation(reg, epoch1Att, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));

        // Stranger cannot manage checkers.
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        reg.removeChecker(checker3);

        // Remove checker3 immediately -> epoch bumps 1 -> 2, invalidating epoch1Att!
        vm.prank(admin);
        reg.removeChecker(checker3);
        assertFalse(reg.isChecker(checker3));
        assertEq(reg.checkerEpoch(), 2);

        vm.prank(tldController);
        vm.expectRevert(IShared.CheckerEpochMismatch.selector);
        reg.openNamespace("staleepoch", epoch1Att, epoch1Sigs, _simpleOpenConfig(tldController, treasury, 0, 0, true));

        // Cannot remove below threshold (2 checkers left, threshold == 2).
        vm.prank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        reg.removeChecker(checker2);

        // Proposing checker4 requires 7-day timelock and is cancellable.
        vm.startPrank(admin);
        reg.proposeAddChecker(checker4);
        uint64 readyAt = reg.pendingCheckerAdd(checker4);
        assertEq(readyAt, uint64(vm.getBlockTimestamp() + 7 days));
        vm.expectRevert(abi.encodeWithSelector(IShared.TimelockActive.selector, readyAt));
        reg.executeAddChecker(checker4);
        reg.cancelAddChecker(checker4);
        assertEq(reg.pendingCheckerAdd(checker4), 0);

        reg.proposeAddChecker(checker4);
        readyAt = reg.pendingCheckerAdd(checker4);
        vm.warp(readyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(IShared.TimelockActive.selector, readyAt));
        reg.executeAddChecker(checker4);
        vm.warp(readyAt);
        reg.executeAddChecker(checker4);
        assertTrue(reg.isChecker(checker4));
        assertEq(reg.checkerEpoch(), 3);

        // Lowering threshold to 0 is forbidden; lowering to 1 waits 7 days, can be explicitly cancelled,
        // and is also cleared automatically if threshold is raised.
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        reg.cancelLowerThreshold();
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        reg.proposeLowerThreshold(0);
        reg.proposeLowerThreshold(1);
        (uint8 pendingT, uint64 lowerReady) = reg.pendingLowerThreshold();
        assertEq(pendingT, 1);
        assertEq(lowerReady, uint64(vm.getBlockTimestamp() + 7 days));
        vm.expectRevert(abi.encodeWithSelector(IShared.TimelockActive.selector, lowerReady));
        reg.executeLowerThreshold();
        reg.cancelLowerThreshold();
        (pendingT, lowerReady) = reg.pendingLowerThreshold();
        assertEq(pendingT, 0);
        assertEq(lowerReady, 0);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        reg.executeLowerThreshold();

        reg.proposeLowerThreshold(1);
        // Raising threshold to 3 works immediately, bumps epoch, and clears pending lower proposal!
        reg.raiseCheckerThreshold(3);
        assertEq(reg.checkerThreshold(), 3);
        assertEq(reg.checkerEpoch(), 4);
        (pendingT, lowerReady) = reg.pendingLowerThreshold();
        assertEq(pendingT, 0);
        assertEq(lowerReady, 0);

        // Lowering threshold from 3 -> 2 succeeds after 7 days and bumps epoch to 5.
        reg.proposeLowerThreshold(2);
        (, lowerReady) = reg.pendingLowerThreshold();
        vm.warp(lowerReady);
        reg.executeLowerThreshold();
        assertEq(reg.checkerThreshold(), 2);
        assertEq(reg.checkerEpoch(), 5);
        vm.stopPrank();
    }

    function testDefaultFeeBpsMaxPirateFeeBpsAndDownwardDiscount() public {
        SharedNameRegistryV5 reg = _deployTwoOfThree();
        assertEq(reg.defaultPirateFeeBps(), 0);

        vm.prank(admin);
        reg.setDefaultPirateFeeBps(500);
        assertEq(reg.defaultPirateFeeBps(), 500);

        IShared.NamespaceAttestation memory att = _openAtt(reg, "feetld", tldController, 30 days);
        bytes[] memory sigs = _signAttestation(reg, att, _twoKeys(CHECKER1_KEY, CHECKER2_KEY));

        // Controller's maxPirateFeeBps protects against admin raising fee before open tx lands.
        vm.prank(tldController);
        vm.expectRevert(abi.encodeWithSelector(IShared.FeeAboveMax.selector, uint16(500), uint16(499)));
        reg.openNamespace("feetld", att, sigs, _simpleOpenConfig(tldController, treasury, 499, 0, true));

        vm.prank(tldController);
        bytes32 id = reg.openNamespace("feetld", att, sigs, _simpleOpenConfig(tldController, treasury, 500, 0, true));
        assertEq(reg.saleConfig(id).pirateFeeBps, 500);

        // Raising default fee does not change already-open TLD.
        vm.prank(admin);
        reg.setDefaultPirateFeeBps(1200);
        assertEq(reg.saleConfig(id).pirateFeeBps, 500);

        // Admin may only lower an open TLD's fee.
        vm.startPrank(admin);
        reg.setPirateFeeBps(id, 250);
        assertEq(reg.saleConfig(id).pirateFeeBps, 250);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        reg.setPirateFeeBps(id, 250);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        reg.setPirateFeeBps(id, 300);
        vm.stopPrank();
    }

    function testAtomicOneTxOpenAndStagedBatchedOpen() public {
        IShared.LabelPrice[] memory prems = new IShared.LabelPrice[](1);
        prems[0] = IShared.LabelPrice("club", NFS, 5e6);

        // 1. Atomic 1-tx open with tiers, blocked entrance label, reservation, royalty, scope, issuance + sales active last.
        {
            bytes32 id1 = registry.namespaceIdFor("atomiconetx");
            IShared.NamespaceAttestation memory att1 = _openAtt(registry, "atomiconetx", tldController, 30 days);
            IShared.PriceTier[] memory tiers = new IShared.PriceTier[](2);
            tiers[0] = IShared.PriceTier(10e6, 2e6);
            tiers[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
            IShared.InitialReservation[] memory res = new IShared.InitialReservation[](1);
            res[0] = IShared.InitialReservation("foundername", holder);
            IShared.ScopeAuthorization memory auth1 = IShared.ScopeAuthorization({
                namespaceId: id1,
                communityId: COMMUNITY,
                installationId: keccak256("inst-atomic"),
                controller: tldController,
                namespaceAuthorizationHash: att1.authorizationHash,
                namespaceAuthorizationRevision: 1,
                evidenceHash: keccak256("ev-atomic")
            });
            IShared.OpenConfig memory cfg1 = IShared.OpenConfig({
                operator: tldController,
                payee: treasury,
                maxPirateFeeBps: 0,
                royaltyBps: 500,
                totalClaimLimit: 25,
                minFreeLabelLength: 8,
                lengthPrices: tiers,
                premiumPrices: prems,
                reservations: res,
                enableScope: true,
                initialScope: IShared.InitialScope(auth1, submitter, grantSigner, 10),
                issuanceEnabled: true,
                salesEnabled: true
            });
            bytes[] memory sigs1 = _signAttestation1(att1);
            vm.prank(tldController);
            registry.openNamespace("atomiconetx", att1, sigs1, cfg1);

            assertTrue(registry.authority(id1).issuanceEnabled);
            assertTrue(registry.saleConfig(id1).salesEnabled);
            assertEq(registry.saleConfig(id1).royaltyBps, 500);
            assertEq(registry.reservedFor(id1, "foundername"), holder);
            (bool clubSet, uint256 clubP, uint256 clubR) = registry.premiumPriceOf(id1, "club");
            assertTrue(clubSet);
            assertEq(clubP, NFS);
            assertEq(clubR, 5e6);

            // Paid 1-char name works immediately with 500 bps locked royalty.
            vm.prank(holder);
            uint256 paidId = registry.register(id1, "z", 1, holder, 10e6, 2e6, 500, vm.getBlockTimestamp());
            assertEq(registry.lockedRoyaltyBps(paidId), 500);
            // Free claim on reserved 8+ label works immediately.
            uint256 freeId = _submit(_claim(id1, "foundername"));
            assertEq(registry.ownerOf(freeId), holder);
            assertEq(registry.lockedRoyaltyBps(freeId), 500);
        }

        // 2. Staged open (issuanceEnabled = false -> batch writes -> flip issuance on).
        {
            IShared.NamespaceAttestation memory att2 = _openAtt(registry, "stagedtld", tldController, 30 days);
            bytes[] memory sigs2 = _signAttestation1(att2);
            IShared.OpenConfig memory badStaged = _simpleOpenConfig(tldController, treasury, 0, 0, false);
            badStaged.salesEnabled = true;
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidConfiguration.selector);
            registry.openNamespace("stagedtld", att2, sigs2, badStaged);

            IShared.OpenConfig memory staged = _simpleOpenConfig(tldController, treasury, 0, 0, false);
            vm.prank(tldController);
            bytes32 id2 = registry.openNamespace("stagedtld", att2, sigs2, staged);
            assertFalse(registry.authority(id2).issuanceEnabled);
            assertFalse(registry.authority(id2).opened);

            // Batched operator writes succeed while issuance is off, while gifts remain blocked.
            vm.startPrank(tldController);
            registry.setPremiumPrices(id2, prems);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.gift(id2, "member001", holder);
            registry.setNamespaceIssuance(id2, true);
            assertTrue(registry.authority(id2).opened);
            uint256 giftId = registry.gift(id2, "member001", holder);
            assertEq(registry.ownerOf(giftId), holder);
            vm.stopPrank();
        }
    }

    function testRefreshRacingRebindAndStaleRebindRejected() public {
        IShared.Authority memory initial = registry.authority(ns);
        uint64 t0 = initial.observedAt;
        address buyerCtrl = makeAddr("new-buyer-controller");
        address buyerPayee = makeAddr("new-buyer-payee");

        // Pre-sign BOTH rebinds (stale at t0 + 50, newer at t0 + 200) BEFORE refresh runs,
        // and submit the exact unchanged signatures AFTER refresh!
        vm.warp(t0 + 250);
        IShared.NamespaceAttestation memory staleRebind = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: ns,
            controller: buyerCtrl,
            authorizationHash: keccak256("buyer-auth"),
            evidenceHash: keccak256("stale-rebind"),
            observedAt: t0 + 50,
            validUntil: t0 + 50 + 30 days,
            submitBy: t0 + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: initial.bindingRevision
        });
        bytes[] memory staleSigs = _signAttestation1(staleRebind);

        IShared.NamespaceAttestation memory newerRebind = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: ns,
            controller: buyerCtrl,
            authorizationHash: keccak256("buyer-auth"),
            evidenceHash: keccak256("newer-rebind"),
            observedAt: t0 + 200,
            validUntil: t0 + 200 + 30 days,
            submitBy: t0 + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: initial.bindingRevision
        });
        bytes[] memory newerSigs = _signAttestation1(newerRebind);

        IShared.NamespaceAttestation memory refreshAtt = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: ns,
            controller: initial.controller,
            authorizationHash: initial.authorizationHash,
            evidenceHash: keccak256("refresh-at-100"),
            observedAt: t0 + 100,
            validUntil: t0 + 100 + 30 days,
            submitBy: t0 + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: initial.bindingRevision
        });
        // Anyone can submit refresh; freshnessVersion advances while revision and bindingRevision stay 1.
        bytes[] memory refreshSigs = _signAttestation1(refreshAtt);
        vm.prank(stranger);
        registry.refreshNamespace(refreshAtt, refreshSigs);
        assertEq(registry.authority(ns).revision, initial.revision);
        assertEq(registry.authority(ns).bindingRevision, initial.bindingRevision);
        assertEq(registry.authority(ns).freshnessVersion, initial.freshnessVersion + 1);

        // Replaying the same refresh fails.
        vm.expectRevert(IShared.InvalidAttestation.selector);
        registry.refreshNamespace(refreshAtt, refreshSigs);

        // Pre-signed stale rebind (observedAt <= refresh observedAt) fails!
        vm.prank(buyerCtrl);
        vm.expectRevert(IShared.InvalidAttestation.selector);
        registry.rebindNamespace(staleRebind, staleSigs, buyerCtrl, buyerPayee, RENEWAL_PRICE);

        // Pre-signed newer rebind (observedAt > refresh observedAt) SUCCEEDS unchanged after the racing refresh!
        vm.prank(buyerCtrl);
        registry.rebindNamespace(newerRebind, newerSigs, buyerCtrl, buyerPayee, RENEWAL_PRICE);
        assertEq(registry.authority(ns).controller, buyerCtrl);
        assertEq(registry.authority(ns).revision, initial.revision + 1);
        assertEq(registry.authority(ns).bindingRevision, initial.bindingRevision + 1);
    }

    function testPauseNamespaceStopsEverythingPrivilegedAndRecoversOnlyViaRebind() public {
        address op = tldController;
        vm.startPrank(op);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](1);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        registry.setLengthPrices(ns, tiers);
        registry.setSalesEnabled(ns, true);
        vm.stopPrank();

        vm.warp(vm.getBlockTimestamp() + 60);
        IShared.Authority memory a = registry.authority(ns);
        uint64 pauseAt = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory pauseAtt = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Pause,
            namespaceId: ns,
            controller: address(0),
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256("loss-of-hns-control"),
            observedAt: pauseAt,
            validUntil: 0,
            submitBy: pauseAt + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });

        // Wrong pause fields rejected (non-zero controller).
        {
            IShared.NamespaceAttestation memory badPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: tldController,
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("loss-of-hns-control"),
                observedAt: pauseAt,
                validUntil: 0,
                submitBy: pauseAt + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory badPauseSigs = _signAttestation1(badPause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(badPause, badPauseSigs);
        }

        // Stranger submits valid pause.
        bytes[] memory pauseSigs = _signAttestation1(pauseAtt);
        vm.prank(stranger);
        registry.pauseNamespace(pauseAtt, pauseSigs);
        assertFalse(registry.authority(ns).issuanceEnabled);
        assertTrue(registry.authority(ns).paused);
        assertEq(registry.authority(ns).validUntil, pauseAt);
        assertEq(registry.authority(ns).bindingRevision, a.bindingRevision + 1);

        // New issuance and privileged controller/operator writes are immediately blocked.
        vm.prank(holder);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.register(ns, "blocked", 1, holder, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());

        vm.startPrank(tldController);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.setNamespaceIssuance(ns, true);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.configurePolicy(ns, 200, 8);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.setRoyaltyBps(ns, 100);
        vm.stopPrank();

        // Refresh CANNOT revive a paused TLD.
        vm.warp(pauseAt + 10);
        IShared.Authority memory pausedA = registry.authority(ns);
        IShared.NamespaceAttestation memory reviveRefresh = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: ns,
            controller: pausedA.controller,
            authorizationHash: pausedA.authorizationHash,
            evidenceHash: keccak256("try-revive"),
            observedAt: uint64(vm.getBlockTimestamp()),
            validUntil: uint64(vm.getBlockTimestamp() + 10 days),
            submitBy: uint64(vm.getBlockTimestamp() + 600),
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: pausedA.bindingRevision
        });
        bytes[] memory reviveSigs = _signAttestation1(reviveRefresh);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.refreshNamespace(reviveRefresh, reviveSigs);

        // Rebind recovers control cleanly and clears paused.
        address recoveredCtrl = makeAddr("recovered-controller");
        address recoveredPayee = makeAddr("recovered-payee");
        IShared.NamespaceAttestation memory rebindAtt = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: ns,
            controller: recoveredCtrl,
            authorizationHash: keccak256("fresh-hns-binding"),
            evidenceHash: keccak256("recovered-ev"),
            observedAt: uint64(vm.getBlockTimestamp()),
            validUntil: uint64(vm.getBlockTimestamp() + 30 days),
            submitBy: uint64(vm.getBlockTimestamp() + 600),
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: pausedA.bindingRevision
        });
        bytes[] memory rebindSigs = _signAttestation1(rebindAtt);
        vm.prank(recoveredCtrl);
        registry.rebindNamespace(rebindAtt, rebindSigs, recoveredCtrl, recoveredPayee, RENEWAL_PRICE);
        assertEq(registry.authority(ns).controller, recoveredCtrl);
        assertFalse(registry.authority(ns).paused);
        assertEq(registry.authority(ns).bindingRevision, pausedA.bindingRevision + 1);
        assertEq(registry.authority(ns).validUntil, uint64(vm.getBlockTimestamp() + 30 days));
    }

    function testRebindRetiresEverythingOfOldOwnerAndPreservesHolders() public {
        address oldPayee = makeAddr("old-payee");
        address oldSeller = makeAddr("old-seller");
        bytes32 tld = _setupPreRebindTld(oldPayee, oldSeller);

        // Issue a paid token and a free token, write a DNS record, manager, and approvals, and accrue revenue.
        vm.prank(holder);
        uint256 paidToken = registry.register(tld, "keptpaid", 1, holder, 1e6, 50_000, 750, vm.getBlockTimestamp());
        uint64 paidExpiryBefore = registry.expiresAt(paidToken);
        uint256 freeToken = _submit(_claim(tld, "freeprem"));
        {
            vm.startPrank(holder);
            registry.setRecord(paidToken, bytes32("txt"), bytes("hello-old-era"));
            registry.setRecordManager(paidToken, makeAddr("kept-manager"));
            registry.approve(makeAddr("kept-approved"), paidToken);
            registry.setApprovalForAll(makeAddr("kept-op-all"), true);
            vm.stopPrank();
        }
        assertEq(registry.owedBalance(oldPayee), 900_000);
        assertEq(registry.policy(tld).totalClaims, 1);

        // New buyer rebinds the TLD.
        address newCtrl = makeAddr("buyer-controller");
        address newOp = makeAddr("buyer-operator");
        address newPayee = makeAddr("buyer-payee");
        {
            vm.warp(vm.getBlockTimestamp() + 10);
            IShared.NamespaceAttestation memory rebindAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: tld,
                controller: newCtrl,
                authorizationHash: keccak256("buyer-new-auth"),
                evidenceHash: keccak256("buyer-proof"),
                observedAt: uint64(vm.getBlockTimestamp()),
                validUntil: uint64(vm.getBlockTimestamp() + 30 days),
                submitBy: uint64(vm.getBlockTimestamp() + 600),
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(tld).bindingRevision
            });
            bytes[] memory rebindSigs = _signAttestation1(rebindAtt);
            vm.prank(newCtrl);
            registry.rebindNamespace(rebindAtt, rebindSigs, newOp, newPayee, 250_000);
        }

        // Every setting of the old owner is retired.
        assertEq(registry.authority(tld).controller, newCtrl);
        assertFalse(registry.authority(tld).issuanceEnabled);
        assertEq(registry.saleConfig(tld).operator, newOp);
        assertEq(registry.saleConfig(tld).payee, newPayee);
        assertEq(registry.saleConfig(tld).royaltyBps, 0);
        assertFalse(registry.saleConfig(tld).salesEnabled);
        assertEq(registry.pendingNamespaceOperator(tld), address(0));
        assertEq(registry.successor(tld).pending, address(0));
        assertEq(registry.successor(tld).activateAfter, 0);
        assertFalse(registry.isSeller(tld, oldSeller));
        assertEq(registry.reservedFor(tld, "heldvip"), address(0));
        {
            (bool premSet,,) = registry.premiumPriceOf(tld, "freeprem");
            assertFalse(premSet);
            (uint256 tierP, uint256 tierR) = registry.priceOf(tld, "a");
            assertEq(tierP, NFS);
            assertEq(tierR, 250_000);
        }

        // Policy limits & minFreeLabelLength are retired while lifetime totalClaims (1) stays intact!
        {
            IShared.Policy memory pol = registry.policy(tld);
            assertEq(pol.totalClaims, 1);
            assertEq(pol.totalClaimLimit, 1);
            assertEq(pol.minFreeLabelLength, 0);
            assertFalse(pol.configured);
        }

        // Existing holders, exact expiry, manager, approvals, locked renewals/royalties, records, and earned money stay intact!
        assertEq(registry.ownerOf(paidToken), holder);
        assertEq(registry.ownerOf(freeToken), holder);
        assertEq(registry.expiresAt(paidToken), paidExpiryBefore);
        assertEq(registry.recordManager(paidToken), makeAddr("kept-manager"));
        assertEq(registry.getApproved(paidToken), makeAddr("kept-approved"));
        assertTrue(registry.isApprovedForAll(holder, makeAddr("kept-op-all")));
        assertEq(registry.lockedRenewalPrice(paidToken), 50_000);
        assertEq(registry.lockedRoyaltyBps(paidToken), 750);
        assertEq(registry.lockedRenewalPrice(freeToken), 0);
        assertEq(registry.lockedRoyaltyBps(freeToken), 750);
        assertEq(registry.record(paidToken, bytes32("txt")), bytes("hello-old-era"));
        assertEq(registry.owedBalance(oldPayee), 900_000);
        assertEq(registry.withdraw(oldPayee), 900_000);

        // Re-enabling issuance without configurePolicy cannot gift, and resuming sales does NOT revive oldSeller!
        vm.prank(newCtrl);
        registry.setNamespaceIssuance(tld, true);
        vm.startPrank(newOp);
        vm.expectRevert(IShared.IssuanceLimit.selector);
        registry.gift(tld, "cannotgift", holder);
        registry.setSalesEnabled(tld, true);
        vm.stopPrank();
        vm.prank(oldSeller);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.sell(tld, "oldsellertry", 1, holder, 0);
    }

    function _setupPreRebindTld(address oldPayee, address oldSeller) private returns (bytes32 tld) {
        address oldOp = makeAddr("old-operator");
        address pendingOp = makeAddr("pending-operator");
        MockSuccessorV5 pendingSucc = new MockSuccessorV5(address(registry));
        tld = _namespaceWith("sellme", tldController, oldOp, oldPayee, 1000, 30 days, 1);

        vm.startPrank(tldController);
        registry.configurePolicy(tld, 500, 1);
        registry.proposeSuccessor(tld, address(pendingSucc));
        vm.stopPrank();

        vm.startPrank(oldOp);
        IShared.PriceTier[] memory cheapTiers = new IShared.PriceTier[](1);
        cheapTiers[0] = IShared.PriceTier(1e6, 50_000);
        registry.setLengthPrices(tld, cheapTiers);
        IShared.LabelPrice[] memory freePrem = new IShared.LabelPrice[](1);
        freePrem[0] = IShared.LabelPrice("freeprem", 0, 0);
        registry.setPremiumPrices(tld, freePrem);
        string[] memory rLabels = new string[](1);
        rLabels[0] = "heldvip";
        address[] memory rWho = new address[](1);
        rWho[0] = stranger;
        registry.setReservations(tld, rLabels, rWho);
        registry.setSeller(tld, oldSeller, true);
        registry.setRoyaltyBps(tld, 750);
        registry.setSalesEnabled(tld, true);
        registry.proposeNamespaceOperator(tld, pendingOp);
        vm.stopPrank();
    }

    function testSetTreasurySweepsOldTreasuryFirst() public {
        address op = tldController;
        address newTreasury = makeAddr("new-platform-treasury");
        vm.startPrank(op);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](1);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        registry.setLengthPrices(ns, tiers);
        registry.setSalesEnabled(ns, true);
        vm.stopPrank();

        // ns has 100% platform fee in default test base, plus add a 2e6 stray surplus transfer.
        vm.prank(holder);
        registry.register(ns, "treasury1", 1, holder, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        vm.prank(holder);
        token.transfer(address(registry), 2e6);
        assertEq(registry.pirateOwed(), 10e6);

        // Invalid new treasury reverts before sweeping.
        vm.prank(admin);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setTreasury(address(0));
        assertEq(registry.pirateOwed(), 10e6);
        assertEq(token.balanceOf(treasury), 0);

        // Valid setTreasury pays 12e6 (owed + surplus) to OLD treasury BEFORE switching.
        vm.prank(admin);
        registry.setTreasury(newTreasury);
        assertEq(token.balanceOf(treasury), 12e6);
        assertEq(token.balanceOf(newTreasury), 0);
        assertEq(registry.pirateOwed(), 0);
        assertEq(registry.treasury(), newTreasury);

        // Future platform revenue sweeps to newTreasury.
        vm.prank(holder);
        registry.register(ns, "treasury2", 1, holder, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        registry.sweep();
        assertEq(token.balanceOf(newTreasury), 10e6);
    }

    function testHolderAndPayeeImmunityDuringLapsePauseRebindAndSuccessor() public {
        address recipient2 = makeAddr("holder-two");
        address manager = makeAddr("record-manager");
        token.mint(recipient2, 100e6);
        vm.prank(recipient2);
        token.approve(address(registry), type(uint256).max);

        // 1. Authority lapse (> 30 days)
        {
            address payee1 = makeAddr("payee-lapse");
            bytes32 t1 = _namespaceWith("lapsetld", tldController, tldController, payee1, 1000, 7 days, 8);
            uint256 tok = _setupPaidToken(t1, "lapsename", holder);
            vm.warp(registry.authority(t1).validUntil + 5 days);
            _assertHolderAndPayeeWork(tok, payee1, recipient2, manager);
        }

        // 2. Checker-signed Pause
        {
            address payee2 = makeAddr("payee-pause");
            bytes32 t2 = _namespaceWith("pausetld", tldController, tldController, payee2, 1000, 30 days, 8);
            uint256 tok = _setupPaidToken(t2, "pausename", holder);
            vm.warp(vm.getBlockTimestamp() + 10);
            IShared.Authority memory a = registry.authority(t2);
            IShared.NamespaceAttestation memory pAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: t2,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("pause-ev"),
                observedAt: uint64(vm.getBlockTimestamp()),
                validUntil: 0,
                submitBy: uint64(vm.getBlockTimestamp() + 600),
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            registry.pauseNamespace(pAtt, _signAttestation1(pAtt));
            _assertHolderAndPayeeWork(tok, payee2, recipient2, manager);
        }

        // 3. Rebind to a brand new controller
        {
            address payee3 = makeAddr("payee-rebind");
            bytes32 t3 = _namespaceWith("rebindtld", tldController, tldController, payee3, 1000, 30 days, 8);
            uint256 tok = _setupPaidToken(t3, "rebindname", holder);
            vm.warp(vm.getBlockTimestamp() + 10);
            address newCtrl = makeAddr("new-ctrl-3");
            IShared.NamespaceAttestation memory rAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: t3,
                controller: newCtrl,
                authorizationHash: keccak256("rebind-auth-3"),
                evidenceHash: keccak256("rebind-ev-3"),
                observedAt: uint64(vm.getBlockTimestamp()),
                validUntil: uint64(vm.getBlockTimestamp() + 30 days),
                submitBy: uint64(vm.getBlockTimestamp() + 600),
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(t3).bindingRevision
            });
            bytes[] memory rSigs = _signAttestation1(rAtt);
            vm.prank(newCtrl);
            registry.rebindNamespace(rAtt, rSigs, newCtrl, makeAddr("new-payee-3"), RENEWAL_PRICE);
            _assertHolderAndPayeeWork(tok, payee3, recipient2, manager);
        }

        // 4. Active successor cutover
        {
            address payee4 = makeAddr("payee-succ");
            bytes32 t4 = _namespaceWith("succtld", tldController, tldController, payee4, 1000, 30 days, 8);
            uint256 tok = _setupPaidToken(t4, "succname", holder);
            MockSuccessorV5 succ = new MockSuccessorV5(address(registry));
            vm.prank(tldController);
            registry.proposeSuccessor(t4, address(succ));
            vm.warp(vm.getBlockTimestamp() + 7 days);
            vm.prank(tldController);
            registry.activateSuccessor(t4);
            _assertHolderAndPayeeWork(tok, payee4, recipient2, manager);
        }
    }

    function _setupPaidToken(bytes32 tldId, string memory label, address owner_) private returns (uint256 tok) {
        vm.startPrank(tldController);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](1);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        registry.setLengthPrices(tldId, tiers);
        registry.setSalesEnabled(tldId, true);
        vm.stopPrank();
        vm.prank(owner_);
        tok = registry.register(tldId, label, 1, owner_, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
    }

    function _assertHolderAndPayeeWork(uint256 tok, address payee_, address recipient2, address manager) private {
        // Renew works.
        uint64 expBefore = registry.expiresAt(tok);
        vm.prank(holder);
        registry.renew(tok, 1, expBefore, RENEWAL_PRICE, vm.getBlockTimestamp());
        assertEq(registry.expiresAt(tok), expBefore + 365 days);

        // Set record manager & record work.
        vm.startPrank(holder);
        registry.setRecordManager(tok, manager);
        registry.setRecord(tok, bytes32("a"), bytes("1.2.3.4"));
        vm.stopPrank();
        assertEq(registry.record(tok, bytes32("a")), bytes("1.2.3.4"));

        // Transfer works.
        vm.prank(holder);
        registry.transferFrom(holder, recipient2, tok);
        assertEq(registry.ownerOf(tok), recipient2);

        // Withdraw & sweep work.
        uint256 owed = registry.owedBalance(payee_);
        assertGt(owed, 0);
        assertEq(registry.withdraw(payee_), owed);
        registry.sweep();
    }

    // ---------------------------------------------------------------------
    // B. Moving names later: per-TLD successor and holder-only exportToken
    // ---------------------------------------------------------------------

    function testSuccessorTimelockCancelRebindAndIssuanceStop() public {
        MockSuccessorV5 succ = new MockSuccessorV5(address(registry));
        address seller = makeAddr("succ-seller");
        vm.startPrank(tldController);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](2);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        tiers[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        registry.setLengthPrices(ns, tiers);
        registry.setSalesEnabled(ns, true);
        registry.setSeller(ns, seller, true);
        vm.stopPrank();

        // Non-controller and non-contract addresses rejected.
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.proposeSuccessor(ns, address(succ));

        vm.startPrank(tldController);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.proposeSuccessor(ns, stranger);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.proposeSuccessor(ns, address(registry));

        // Propose, verify independent 7-day timelock, cancel.
        uint64 expectedReadyAt = uint64(vm.getBlockTimestamp() + 7 days);
        registry.proposeSuccessor(ns, address(succ));
        assertEq(registry.successor(ns).activateAfter, expectedReadyAt);
        vm.expectRevert(abi.encodeWithSelector(IShared.TimelockActive.selector, expectedReadyAt));
        registry.activateSuccessor(ns);
        registry.cancelSuccessor(ns);
        assertEq(registry.successor(ns).pending, address(0));

        // Before cutover: free-eligible 8+ label and paid 1-char label are BOTH enabled & available!
        assertTrue(registry.available(ns, "freeavail"));
        assertTrue(registry.quote(ns, COMMUNITY, "freeavail").issuanceEnabled);
        assertTrue(registry.quote(ns, COMMUNITY, "a").salesEnabled);
        assertTrue(registry.quotePaid(ns, "a", 1).purchasable);

        // Re-propose, wait 7 days independently verified, activate.
        expectedReadyAt = uint64(vm.getBlockTimestamp() + 7 days);
        registry.proposeSuccessor(ns, address(succ));
        assertEq(registry.successor(ns).activateAfter, expectedReadyAt);
        vm.warp(expectedReadyAt - 1);
        vm.expectRevert(abi.encodeWithSelector(IShared.TimelockActive.selector, expectedReadyAt));
        registry.activateSuccessor(ns);
        vm.warp(expectedReadyAt);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 30 days));
        registry.activateSuccessor(ns);
        assertEq(registry.successor(ns).active, address(succ));

        // Permanent: cannot propose another successor.
        vm.expectRevert(IShared.SuccessorAlreadyActive.selector);
        registry.proposeSuccessor(ns, address(succ));
        vm.stopPrank();

        // All four issuance paths revert NamespaceMoved and views flip to unavailable/disabled/unpurchasable.
        assertFalse(registry.available(ns, "freeavail"));
        assertFalse(registry.quote(ns, COMMUNITY, "freeavail").issuanceEnabled);
        assertFalse(registry.quote(ns, COMMUNITY, "a").salesEnabled);
        assertFalse(registry.quotePaid(ns, "a", 1).purchasable);

        _expectSubmit(abi.encodeWithSelector(IShared.NamespaceMoved.selector, address(succ)), _claim(ns, "freeavail"));

        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NamespaceMoved.selector, address(succ)));
        registry.register(ns, "a", 1, holder, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());

        vm.prank(seller);
        vm.expectRevert(abi.encodeWithSelector(IShared.NamespaceMoved.selector, address(succ)));
        registry.sell(ns, "freeavail", 1, holder, 0);

        vm.prank(tldController);
        vm.expectRevert(abi.encodeWithSelector(IShared.NamespaceMoved.selector, address(succ)));
        registry.gift(ns, "freeavail", holder);

        // Even a subsequent rebind DOES NOT clear an active successor!
        vm.warp(vm.getBlockTimestamp() + 10);
        address buyerCtrl = makeAddr("post-cutover-buyer");
        IShared.NamespaceAttestation memory rAtt = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: ns,
            controller: buyerCtrl,
            authorizationHash: keccak256("post-cutover-auth"),
            evidenceHash: keccak256("post-cutover-ev"),
            observedAt: uint64(vm.getBlockTimestamp()),
            validUntil: uint64(vm.getBlockTimestamp() + 30 days),
            submitBy: uint64(vm.getBlockTimestamp() + 600),
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: registry.authority(ns).bindingRevision
        });
        bytes[] memory rSigs = _signAttestation1(rAtt);
        vm.prank(buyerCtrl);
        registry.rebindNamespace(rAtt, rSigs, buyerCtrl, treasury, RENEWAL_PRICE);
        assertEq(registry.successor(ns).active, address(succ));
    }

    function testExportTokenActiveGraceRecordsSurviveAndForeverExported() public {
        vm.prank(tldController);
        registry.setRoyaltyBps(ns, 500);

        uint256 tokActive = _submit(_claim(ns, "exportact"));
        uint256 tokGrace = _submit(_claim(ns, "exportgrc"));
        uint256 tokReleased = _submit(_claim(ns, "exportrel"));

        address mgr = makeAddr("export-manager");
        vm.startPrank(holder);
        registry.setRecordManager(tokActive, mgr);
        registry.setRecord(tokActive, bytes32("txt"), bytes("stay-readable-active"));
        registry.setRecord(tokGrace, bytes32("txt"), bytes("stay-readable-grace"));
        vm.stopPrank();

        MockSuccessorV5 succ = new MockSuccessorV5(address(registry));
        // Cannot export before successor is active.
        vm.prank(holder);
        vm.expectRevert(IShared.SuccessorUnavailable.selector);
        registry.exportToken(tokActive);

        vm.prank(tldController);
        registry.proposeSuccessor(ns, address(succ));
        vm.warp(vm.getBlockTimestamp() + 7 days);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 30 days));
        vm.prank(tldController);
        registry.activateSuccessor(ns);

        // 1. Export in Active.
        uint64 activeExpiry = registry.expiresAt(tokActive);
        vm.expectEmit(true, true, true, true, address(registry));
        emit TokenExported(tokActive, ns, address(succ), holder, 0);
        vm.prank(holder);
        registry.exportToken(tokActive);

        assertEq(uint8(registry.status(tokActive)), uint8(IShared.Status.Exported));
        assertEq(registry.effectiveOwner(tokActive), address(0));
        assertEq(registry.registrant(tokActive), address(0));
        assertEq(registry.recordManager(tokActive), address(0));
        assertEq(registry.record(tokActive, bytes32("txt")), bytes("stay-readable-active"));
        assertEq(succ.readInheritedRecord(tokActive, bytes32("txt")), bytes("stay-readable-active"));
        MockSuccessorV5.ExportedToken memory ex1 = succ.exportedToken(tokActive);
        assertTrue(ex1.exists);
        assertEq(ex1.holder, holder);
        assertEq(ex1.namespaceId, ns);
        assertEq(ex1.label, "exportact");
        assertEq(ex1.generation, 1);
        assertEq(ex1.expiry, activeExpiry);
        assertEq(ex1.annualRenewalPrice, RENEWAL_PRICE);
        assertEq(ex1.royaltyBps, 500);
        assertEq(ex1.recordVersion, 0);

        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, tokActive));
        registry.ownerOf(tokActive);

        // 2. Warp into Grace -> export tokGrace succeeds.
        vm.warp(registry.expiresAt(tokGrace) + 5 days);
        assertEq(uint8(registry.status(tokGrace)), uint8(IShared.Status.Grace));
        vm.prank(holder);
        registry.exportToken(tokGrace);
        assertEq(uint8(registry.status(tokGrace)), uint8(IShared.Status.Exported));
        assertEq(succ.readInheritedRecord(tokGrace, bytes32("txt")), bytes("stay-readable-grace"));

        // 3. Warp PAST expiry + 30 days (+ 10 years): exported names STAY Status.Exported forever,
        // while unexported tokReleased becomes Released and refuses exportToken.
        vm.warp(uint256(activeExpiry) + 30 days + 3650 days);
        assertEq(uint8(registry.status(tokActive)), uint8(IShared.Status.Exported));
        assertEq(uint8(registry.status(tokGrace)), uint8(IShared.Status.Exported));
        assertEq(uint8(registry.status(tokReleased)), uint8(IShared.Status.Released));

        (,, IShared.Status curSt) = registry.currentToken(ns, "exportact");
        assertEq(uint8(curSt), uint8(IShared.Status.Exported));
        assertFalse(registry.available(ns, "exportact"));
        (address rRecv, uint256 rAmt) = registry.royaltyInfo(tokActive, 100e6);
        assertEq(rRecv, address(0));
        assertEq(rAmt, 0);

        uint64 expActive = registry.expiresAt(tokActive);
        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotRenewable.selector, IShared.Status.Exported));
        registry.renew(tokActive, 1, expActive, RENEWAL_PRICE, vm.getBlockTimestamp());

        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotExportable.selector, IShared.Status.Exported));
        registry.exportToken(tokActive);

        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotExportable.selector, IShared.Status.Released));
        registry.exportToken(tokReleased);

        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.NotExportable.selector, IShared.Status.Unknown));
        registry.exportToken(999_999);
    }

    function testExportTokenAuthorizationRejectsAllNonHolders() public {
        address approvedSingle = makeAddr("erc721-approved");
        address approvedAll = makeAddr("erc721-operator-all");
        address recManager = makeAddr("record-mgr");
        address op = makeAddr("ns-operator");

        bytes32 tld = _namespaceWith("authonly", tldController, op, treasury, 0, 30 days, 8);
        uint256 tok = _submit(_claim(tld, "holderonly"));

        vm.startPrank(holder);
        registry.approve(approvedSingle, tok);
        registry.setApprovalForAll(approvedAll, true);
        registry.setRecordManager(tok, recManager);
        vm.stopPrank();

        MockSuccessorV5 succ = new MockSuccessorV5(address(registry));
        vm.prank(tldController);
        registry.proposeSuccessor(tld, address(succ));
        vm.warp(vm.getBlockTimestamp() + 7 days);
        vm.prank(tldController);
        registry.activateSuccessor(tld);

        address[7] memory denied = [approvedSingle, approvedAll, recManager, tldController, op, admin, stranger];
        for (uint256 i; i < denied.length; ++i) {
            vm.prank(denied[i]);
            vm.expectRevert(IShared.Unauthorized.selector);
            registry.exportToken(tok);
        }

        // Only the actual holder succeeds.
        vm.prank(holder);
        registry.exportToken(tok);
        assertEq(uint8(registry.status(tok)), uint8(IShared.Status.Exported));
    }

    function testExportTokenHalfwayFailureBadMagicAndReentrancy() public {
        address keptMgr = makeAddr("export-fail-mgr");
        address keptApproved = makeAddr("export-fail-approved");

        // 1. Bad magic selector reverts entire export; approval, manager, and record survive untouched.
        {
            bytes32 t1 = _namespaceWith("badmagic", tldController, tldController, treasury, 0, 30 days, 8);
            uint256 tok = _submit(_claim(t1, "badmagic1"));
            vm.startPrank(holder);
            registry.approve(keptApproved, tok);
            registry.setRecordManager(tok, keptMgr);
            registry.setRecord(tok, bytes32("txt"), bytes("keep-on-bad-magic"));
            vm.stopPrank();

            BadMagicSuccessorV5 bad = new BadMagicSuccessorV5();
            vm.prank(tldController);
            registry.proposeSuccessor(t1, address(bad));
            vm.warp(vm.getBlockTimestamp() + 7 days);
            vm.prank(tldController);
            registry.activateSuccessor(t1);

            vm.prank(holder);
            vm.expectRevert(IShared.ExportFailed.selector);
            registry.exportToken(tok);
            assertEq(uint8(registry.status(tok)), uint8(IShared.Status.Active));
            assertEq(registry.ownerOf(tok), holder);
            assertEq(registry.getApproved(tok), keptApproved);
            assertEq(registry.recordManager(tok), keptMgr);
            assertEq(registry.record(tok, bytes32("txt")), bytes("keep-on-bad-magic"));
        }

        // 2. Reverting successor rolls back everything cleanly; approval, manager, and record survive untouched.
        {
            bytes32 t2 = _namespaceWith("halfway", tldController, tldController, treasury, 0, 30 days, 8);
            uint256 tok = _submit(_claim(t2, "halfway01"));
            vm.startPrank(holder);
            registry.approve(keptApproved, tok);
            registry.setRecordManager(tok, keptMgr);
            registry.setRecord(tok, bytes32("txt"), bytes("keep-on-revert"));
            vm.stopPrank();

            RevertingSuccessorV5 rev = new RevertingSuccessorV5();
            vm.prank(tldController);
            registry.proposeSuccessor(t2, address(rev));
            vm.warp(vm.getBlockTimestamp() + 7 days);
            vm.prank(tldController);
            registry.activateSuccessor(t2);

            vm.prank(holder);
            vm.expectRevert(RevertingSuccessorV5.HalfwayFailure.selector);
            registry.exportToken(tok);
            assertEq(rev.sideEffect(), 0);
            assertEq(uint8(registry.status(tok)), uint8(IShared.Status.Active));
            assertEq(registry.ownerOf(tok), holder);
            assertEq(registry.getApproved(tok), keptApproved);
            assertEq(registry.recordManager(tok), keptMgr);
            assertEq(registry.record(tok, bytes32("txt")), bytes("keep-on-revert"));
        }

        // 3. Reentrant successor is blocked across exportToken, renew, setRecord, and withdraw,
        // while the outer export finishes cleanly in Exported state.
        {
            address payeeR = makeAddr("reenter-payee");
            bytes32 t3 = _namespaceWith("reenter", tldController, tldController, payeeR, 0, 30 days, 8);
            uint256 tok1 = _submit(_claim(t3, "reenter01"));
            uint256 tok2 = _submit(_claim(t3, "reenter02"));
            uint256 tok3 = _submit(_claim(t3, "reenter03"));
            uint256 tok4 = _submit(_claim(t3, "reenter04"));

            ReentrantSuccessorV5 reent = new ReentrantSuccessorV5(registry, payeeR);
            vm.prank(tldController);
            registry.proposeSuccessor(t3, address(reent));
            vm.warp(vm.getBlockTimestamp() + 7 days);
            vm.prank(tldController);
            registry.activateSuccessor(t3);

            uint256[4] memory toks = [tok1, tok2, tok3, tok4];
            bytes4[4] memory expectedErrs = [
                ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
                ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector,
                IShared.NotActive.selector,
                ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector
            ];
            for (uint8 m = 1; m <= 4; ++m) {
                reent.setMode(m);
                vm.prank(holder);
                registry.exportToken(toks[m - 1]);
                assertTrue(reent.attempted());
                bytes memory err = reent.revertData();
                assertGe(err.length, 4);
                bytes4 gotSel;
                assembly ("memory-safe") {
                    gotSel := mload(add(err, 32))
                }
                assertEq(gotSel, expectedErrs[m - 1]);
                assertEq(uint8(registry.status(toks[m - 1])), uint8(IShared.Status.Exported));
                vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, toks[m - 1]));
                registry.ownerOf(toks[m - 1]);
            }
        }
    }

    // ---------------------------------------------------------------------
    // C. Resale fee (ERC-2981)
    // ---------------------------------------------------------------------

    function testRoyaltyBpsBoundsOverflowPayeeTrackingAndLockAcrossAllIssuancePaths() public {
        assertTrue(registry.supportsInterface(type(IERC2981).interfaceId));

        address payee2 = makeAddr("royalty-payee-2");
        address seller = makeAddr("royalty-seller");
        bytes32 tld =
            _namespaceWith("royalty", tldController, tldController, makeAddr("royalty-payee-1"), 1000, 30 days, 8);

        vm.startPrank(tldController);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](2);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        tiers[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        registry.setLengthPrices(tld, tiers);
        registry.setSalesEnabled(tld, true);
        registry.setSeller(tld, seller, true);

        // Bounds: 10_001 refused; 0, 1, 10_000, 750 allowed.
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setRoyaltyBps(tld, 10_001);
        registry.setRoyaltyBps(tld, 10_000);
        assertEq(registry.saleConfig(tld).royaltyBps, 10_000);
        registry.setRoyaltyBps(tld, 750);
        vm.stopPrank();

        // Issue across all 4 paths at 750 bps.
        uint256[4] memory locked750;
        locked750[0] = _submit(_claim(tld, "royclaim1"));
        vm.prank(holder);
        locked750[1] = registry.register(tld, "a", 1, holder, 10e6, RENEWAL_PRICE, 750, vm.getBlockTimestamp());
        vm.prank(seller);
        locked750[2] = registry.sell(tld, "roysell1", 1, holder, 0);
        vm.prank(tldController);
        locked750[3] = registry.gift(tld, "roygift1", holder);

        // Raise TLD royalty to 10_000 (100%) and change payee -> old tokens keep 750 bps and track payee2!
        vm.startPrank(tldController);
        registry.setRoyaltyBps(tld, 10_000);
        registry.setNamespacePayee(tld, payee2);
        uint256 idFull = registry.gift(tld, "royfull1", holder);
        registry.setRoyaltyBps(tld, 1);
        uint256 idOneBps = registry.gift(tld, "royonebp", holder);
        vm.stopPrank();

        for (uint256 i; i < 4; ++i) {
            assertEq(registry.lockedRoyaltyBps(locked750[i]), 750);
            (address recv, uint256 amt) = registry.royaltyInfo(locked750[i], 10_000);
            assertEq(recv, payee2);
            assertEq(amt, 750);
        }

        // Max uint256 salePrice does not overflow (Math.mulDiv), and 1 bps rounds down.
        {
            (address rFull, uint256 amtFull) = registry.royaltyInfo(idFull, type(uint256).max);
            assertEq(rFull, payee2);
            assertEq(amtFull, type(uint256).max);
        }
        {
            (address rOne, uint256 amtOneSmall) = registry.royaltyInfo(idOneBps, 9999);
            assertEq(rOne, payee2);
            assertEq(amtOneSmall, 0);
            (, uint256 amtOneMax) = registry.royaltyInfo(idOneBps, type(uint256).max);
            assertEq(amtOneMax, Math.mulDiv(type(uint256).max, 1, 10_000));
        }

        // Transfer keeps locked royalty intact.
        uint256 idClaim = locked750[0];
        vm.prank(holder);
        registry.transferFrom(holder, stranger, idClaim);
        assertEq(registry.lockedRoyaltyBps(idClaim), 750);

        // Grace still reports royalty; Released returns (0, 0); gen 2 locks current rate and old becomes Superseded (0, 0).
        uint64 exp = registry.expiresAt(idClaim);
        vm.warp(exp + 5 days);
        {
            (address rGrace, uint256 amtGrace) = registry.royaltyInfo(idClaim, 10_000);
            assertEq(rGrace, payee2);
            assertEq(amtGrace, 750);
        }

        vm.warp(uint256(exp) + 30 days);
        {
            (address rRel, uint256 amtRel) = registry.royaltyInfo(idClaim, 10_000);
            assertEq(rRel, address(0));
            assertEq(amtRel, 0);
        }

        _refresh(tld, uint64(vm.getBlockTimestamp() + 30 days));
        vm.startPrank(tldController);
        registry.setRoyaltyBps(tld, 250);
        uint256 gen2 = registry.gift(tld, "royclaim1", holder);
        vm.stopPrank();
        assertEq(registry.lockedRoyaltyBps(gen2), 250);
        {
            (address rSup, uint256 amtSup) = registry.royaltyInfo(idClaim, 10_000);
            assertEq(rSup, address(0));
            assertEq(amtSup, 0);
        }
    }

    function testRoyaltyFrontRunProtectionOnRegisterAndClaim() public {
        vm.startPrank(tldController);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](2);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        tiers[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        registry.setLengthPrices(ns, tiers);
        registry.setSalesEnabled(ns, true);
        registry.setRoyaltyBps(ns, 250);
        vm.stopPrank();

        // Prepare free claim grant signed when royaltyBps == 250.
        IShared.FreeClaim memory c = _claim(ns, "frontrun1");
        bytes memory grant = _signGrant(c);

        // Operator front-runs by raising royaltyBps to 1000.
        vm.prank(tldController);
        registry.setRoyaltyBps(ns, 1000);

        // 1. Paid register with maxRoyaltyBps == 250 reverts RoyaltyAboveMax(1000, 250).
        vm.prank(holder);
        vm.expectRevert(abi.encodeWithSelector(IShared.RoyaltyAboveMax.selector, uint16(1000), uint16(250)));
        registry.register(ns, "x", 1, holder, 10e6, RENEWAL_PRICE, 250, vm.getBlockTimestamp());

        // 2. Free claim signed before the royalty raise reverts RevisionMismatch.
        vm.prank(submitter);
        vm.expectRevert(IShared.RevisionMismatch.selector);
        registry.claimFreeName(c, grant);
    }

    // ---------------------------------------------------------------------
    // F. Direct operator gift
    // ---------------------------------------------------------------------

    function testOperatorGiftBlockedReservedActiveGraceReleasedAndQuota() public {
        address op = makeAddr("gift-operator");
        address seller = makeAddr("gift-seller");
        bytes32 tld = _namespaceWith("gifttld", tldController, op, treasury, 0, 30 days, 8);

        // Sales remain OFF; operator sets NOT_FOR_SALE premium, reservations, and royalty.
        assertFalse(registry.saleConfig(tld).salesEnabled);
        vm.prank(tldController);
        registry.configurePolicy(tld, 4, 8);

        vm.startPrank(op);
        registry.setRoyaltyBps(tld, 300);
        registry.setSeller(tld, seller, true);
        IShared.LabelPrice[] memory prems = new IShared.LabelPrice[](1);
        prems[0] = IShared.LabelPrice("vip", NFS, 2_500_000);
        registry.setPremiumPrices(tld, prems);
        string[] memory resLabels = new string[](3);
        resLabels[0] = "forstranger";
        resLabels[1] = "forholder";
        resLabels[2] = "forop";
        address[] memory resWho = new address[](3);
        resWho[0] = stranger;
        resWho[1] = holder;
        resWho[2] = op;
        registry.setReservations(tld, resLabels, resWho);
        vm.stopPrank();

        // Non-operators cannot call gift (controller, admin, seller, stranger).
        address[4] memory nonOps = [tldController, admin, seller, stranger];
        for (uint256 i; i < 4; ++i) {
            vm.prank(nonOps[i]);
            vm.expectRevert(IShared.Unauthorized.selector);
            registry.gift(tld, "vip", holder);
        }

        // 1. Blocked NOT_FOR_SALE name gifted directly while sales are OFF; emits NameRegistered + NameGifted.
        _assertVipGiftEvents(tld, op);

        // 2. Reservation for stranger refuses; reservation for recipient or operator succeeds.
        vm.startPrank(op);
        vm.expectRevert(abi.encodeWithSelector(IShared.Reserved.selector, stranger));
        registry.gift(tld, "forstranger", holder);
        uint256 tokForHolder = registry.gift(tld, "forholder", holder);
        uint256 tokForOp = registry.gift(tld, "forop", holder);
        assertEq(registry.ownerOf(tokForHolder), holder);
        assertEq(registry.ownerOf(tokForOp), holder);
        assertEq(registry.policy(tld).totalClaims, 3);

        // 3. Active and Grace names refuse gift; Released name gifts cleanly as gen 2 (using last quota slot 4/4).
        vm.expectRevert(IShared.Unavailable.selector);
        registry.gift(tld, "vip", stranger);
        vm.stopPrank();

        uint64 vipExp = registry.expiresAt(registry.tokenIdFor(registry.nameKeyFor(tld, "vip"), 1));
        vm.warp(vipExp + 1 days);
        _refresh(tld, uint64(vm.getBlockTimestamp() + 30 days));
        vm.prank(op);
        vm.expectRevert(IShared.Unavailable.selector);
        registry.gift(tld, "vip", stranger);

        vm.warp(uint256(vipExp) + 30 days);
        _refresh(tld, uint64(vm.getBlockTimestamp() + 30 days));
        vm.prank(op);
        uint256 vipGen2 = registry.gift(tld, "vip", stranger);
        assertEq(registry.generationOf(vipGen2), 2);
        assertEq(registry.ownerOf(vipGen2), stranger);
        assertEq(registry.policy(tld).totalClaims, 4);

        // 4. Quota exhausted (4/4) refuses further gifts.
        vm.prank(op);
        vm.expectRevert(IShared.IssuanceLimit.selector);
        registry.gift(tld, "fifthname", holder);
    }

    function testGiftReceiverRefusalRollbackAndImmediateForwarding() public {
        RejectingReceiverV5 rejector = new RejectingReceiverV5();
        address finalHolder = makeAddr("final-forwarded-holder");
        ForwardingReceiverV5 forwarder = new ForwardingReceiverV5(address(registry), finalHolder);

        // Mint gen 1 and let it expire into Released so rollback checks burn + generation + quota together!
        uint256 gen1 = _submit(_claim(ns, "rollback1"));
        uint64 claimsBefore = registry.policy(ns).totalClaims;
        vm.warp(uint256(registry.expiresAt(gen1)) + 30 days);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 30 days));
        assertEq(uint8(registry.status(gen1)), uint8(IShared.Status.Released));

        // Rejecting receiver reverts and rolls back quota, generation, and gen-1 burn!
        vm.prank(tldController);
        vm.expectRevert(RejectingReceiverV5.ReceiverRefused.selector);
        registry.gift(ns, "rollback1", address(rejector));
        assertEq(registry.policy(ns).totalClaims, claimsBefore);
        (, uint64 curGen, IShared.Status curSt) = registry.currentToken(ns, "rollback1");
        assertEq(curGen, 1);
        assertEq(uint8(curSt), uint8(IShared.Status.Released));
        assertEq(registry.ownerOf(gen1), holder);

        // Forwarding receiver passes the token on immediately inside onERC721Received.
        vm.prank(tldController);
        uint256 gen2 = registry.gift(ns, "rollback1", address(forwarder));
        assertEq(registry.generationOf(gen2), 2);
        assertEq(registry.ownerOf(gen2), finalHolder);
        assertEq(registry.recordVersion(gen2), 1);
        assertEq(registry.policy(ns).totalClaims, claimsBefore + 1);
    }

    // ---------------------------------------------------------------------
    // D. Small immutable fixes (namespace-scoped receipts, 5x sell cap, 0 limit)
    // ---------------------------------------------------------------------

    function testClaimReceiptsIsolatedPerNamespaceAndSameTldReplayBlocked() public {
        bytes32 ns2 = _namespaceWith("secondtld", tldController, tldController, treasury, 0, 30 days, 8);
        bytes32 sharedReq = bytes32(uint256(42));

        IShared.FreeClaim memory c1 = _claim(ns, "samereqid");
        c1.requestId = sharedReq;
        uint256 tok1 = _submit(c1);

        // Exact same communityId and requestId succeeds independently on ns2!
        IShared.FreeClaim memory c2 = _claim(ns2, "samereqid");
        c2.requestId = sharedReq;
        uint256 tok2 = _submit(c2);

        assertTrue(tok1 != tok2);
        assertEq(registry.claimReceipt(ns, COMMUNITY, sharedReq).tokenId, tok1);
        assertEq(registry.claimReceipt(ns2, COMMUNITY, sharedReq).tokenId, tok2);

        // Replay on ns1 reverts RequestAlreadyUsed; conflicting payload reverts RequestConflict.
        _expectSubmit(abi.encodeWithSelector(IShared.RequestAlreadyUsed.selector, registry.requestHash(c1), tok1), c1);
        IShared.FreeClaim memory conflict = c1;
        conflict.label = "othername";
        _expectSubmit(IShared.RequestConflict.selector, conflict);
    }

    function testSellAcceptsFiveTimesUint128MaxAndRejectsAbove() public {
        address seller = makeAddr("high-price-seller");
        address payee = makeAddr("high-price-payee");
        bytes32 tld = _namespaceWith("highsell", tldController, tldController, payee, 1000, 30 days, 8);

        vm.startPrank(tldController);
        registry.setSalesEnabled(tld, true);
        registry.setSeller(tld, seller, true);
        vm.stopPrank();

        uint256 maxSell = 5 * uint256(type(uint128).max);
        assertEq(registry.MAX_SELL_PRICE(), maxSell);
        uint256 midSell = uint256(type(uint128).max) + 1;

        token.mint(seller, maxSell + midSell);
        vm.startPrank(seller);
        token.approve(address(registry), type(uint256).max);

        // Above uint128.max succeeds!
        uint256 id1 = registry.sell(tld, "high1", 5, holder, midSell);
        assertEq(registry.ownerOf(id1), holder);

        // Exact 5 * uint128.max succeeds with exact 10% / 90% split and no overflow!
        uint256 id2 = registry.sell(tld, "high2", 5, holder, maxSell);
        assertEq(registry.ownerOf(id2), holder);

        uint256 expectedPirate = (midSell * 1000) / 10_000 + (maxSell * 1000) / 10_000;
        assertEq(registry.pirateOwed(), expectedPirate);
        assertEq(registry.owedBalance(payee), (midSell + maxSell) - expectedPirate);

        // 5 * uint128.max + 1 reverts InvalidPrices.
        vm.expectRevert(IShared.InvalidPrices.selector);
        registry.sell(tld, "high3", 5, holder, maxSell + 1);
        vm.stopPrank();
    }

    function testConfigurePolicyAllowsZeroTotalClaimLimitOnlyBeforeAnyClaim() public {
        bytes32 tld = _namespaceWith("paidonly", tldController, tldController, treasury, 0, 30 days, 8);

        // Zero totalClaimLimit allowed when totalClaims == 0.
        vm.prank(tldController);
        registry.configurePolicy(tld, 0, 8);
        assertEq(registry.policy(tld).totalClaimLimit, 0);
        assertEq(registry.quote(tld, COMMUNITY, "member001").namespaceClaimsRemaining, 0);

        // Free claims and gifts are refused, while paid sales still work.
        _expectSubmit(IShared.IssuanceLimit.selector, _claim(tld, "member001"));
        vm.prank(tldController);
        vm.expectRevert(IShared.IssuanceLimit.selector);
        registry.gift(tld, "member001", holder);

        vm.startPrank(tldController);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](1);
        tiers[0] = IShared.PriceTier(5e6, RENEWAL_PRICE);
        registry.setLengthPrices(tld, tiers);
        registry.setSalesEnabled(tld, true);
        vm.stopPrank();
        vm.prank(holder);
        uint256 paidTok = registry.register(tld, "paidonly1", 1, holder, 5e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        assertEq(registry.ownerOf(paidTok), holder);

        // Once 1 claim is used, setting totalClaimLimit == 0 is refused while 1 is allowed.
        vm.startPrank(tldController);
        registry.configurePolicy(tld, 1, 8);
        registry.gift(tld, "onegift01", holder);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.configurePolicy(tld, 0, 8);
        registry.configurePolicy(tld, 1, 8);
        vm.stopPrank();
    }

    function _assertVipGiftEvents(bytes32 tld, address op) private {
        bytes32 vipKey = registry.nameKeyFor(tld, "vip");
        uint256 expectedTok = registry.tokenIdFor(vipKey, 1);
        uint64 expectedExp = uint64(vm.getBlockTimestamp() + 365 days);
        vm.expectEmit(true, true, true, true, address(registry));
        emit NameRegistered(tld, vipKey, "vip", expectedTok, 1, holder, op, expectedExp, 0, 2_500_000, 300, 0);
        vm.expectEmit(true, true, true, true, address(registry));
        emit NameGifted(tld, expectedTok, holder, op);
        vm.prank(op);
        uint256 vipTok = registry.gift(tld, "vip", holder);
        assertEq(vipTok, expectedTok);
        assertEq(registry.ownerOf(vipTok), holder);
        assertEq(registry.lockedRenewalPrice(vipTok), 2_500_000);
        assertEq(registry.lockedRoyaltyBps(vipTok), 300);
        assertEq(registry.policy(tld).totalClaims, 1);
    }

    // ---------------------------------------------------------------------
    // Round 8 fixes and full mutant-coverage attack tests
    // ---------------------------------------------------------------------

    function _toggleIssuanceTwice(bytes32 id) private {
        vm.startPrank(tldController);
        registry.setNamespaceIssuance(id, false);
        registry.setNamespaceIssuance(id, true);
        vm.stopPrank();
    }

    /// Turned-around proof 1 from Round8Proofs: toggling setNamespaceIssuance raises `revision`
    /// (invalidating old grants and scopes) but NEVER raises `bindingRevision`, so the old owner
    /// cannot invalidate a signed Pause or Rebind to run out a 7-day successor timelock.
    function testOldOwnerTogglingIssuanceCannotDodgePauseOrRebindOrLockBuyerOut() public {
        address buyerCtrl = makeAddr("round8-buyer");
        MockSuccessorV5 theirs = new MockSuccessorV5(address(registry));

        // 1. Pre-toggle signed Rebind succeeds after old owner proposes successor and toggles issuance!
        {
            bytes32 tA = _namespaceWith("dodgea", tldController, tldController, treasury, 0, 30 days, 8);
            vm.prank(tldController);
            registry.proposeSuccessor(tA, address(theirs));

            vm.warp(vm.getBlockTimestamp() + 1 days);
            uint64 now_ = uint64(vm.getBlockTimestamp());
            // Create and sign oldClaim AFTER the time jump so the grant is still live when refused!
            IShared.FreeClaim memory oldClaim = _claim(tA, "oldclaim1");
            bytes memory oldGrant = _signGrant(oldClaim);
            assertLt(now_, oldClaim.deadline);
            IShared.NamespaceAttestation memory rebindAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: tA,
                controller: buyerCtrl,
                authorizationHash: keccak256("buyer-dodge-a"),
                evidenceHash: keccak256("ev-dodge-a"),
                observedAt: now_,
                validUntil: now_ + 30 days,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(tA).bindingRevision
            });
            bytes[] memory rebindSigs = _signAttestation1(rebindAtt);

            // Old owner toggles issuance off and on: revision jumps 1 -> 3, bindingRevision stays 1!
            _toggleIssuanceTwice(tA);
            assertEq(registry.authority(tA).revision, 3);
            assertEq(registry.authority(tA).bindingRevision, 1);

            // Old grant & scope ARE dead because revision moved.
            vm.prank(submitter);
            vm.expectRevert(IShared.ScopeUnavailable.selector);
            registry.claimFreeName(oldClaim, oldGrant);

            // Buyer's pre-toggle Rebind STILL SUCCEEDS, clears pending malicious successor, and lets buyer issue!
            vm.prank(buyerCtrl);
            registry.rebindNamespace(rebindAtt, rebindSigs, buyerCtrl, buyerCtrl, RENEWAL_PRICE);
            assertEq(registry.authority(tA).controller, buyerCtrl);
            assertEq(registry.authority(tA).bindingRevision, 2);
            assertEq(registry.successor(tA).pending, address(0));
            assertEq(registry.successor(tA).active, address(0));

            vm.startPrank(buyerCtrl);
            registry.configurePolicy(tA, 100, 1);
            registry.setNamespaceIssuance(tA, true);
            uint256 tok = registry.gift(tA, "firstname", buyerCtrl);
            vm.stopPrank();
            assertEq(registry.ownerOf(tok), buyerCtrl);
        }

        // 2. Pre-toggle signed Pause also succeeds after old owner toggles issuance and blocks activateSuccessor!
        {
            bytes32 tB = _namespaceWith("dodgeb", tldController, tldController, treasury, 0, 30 days, 8);
            vm.prank(tldController);
            registry.proposeSuccessor(tB, address(theirs));
            vm.warp(vm.getBlockTimestamp() + 7 days);

            uint64 now_ = uint64(vm.getBlockTimestamp());
            IShared.NamespaceAttestation memory pauseAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: tB,
                controller: address(0),
                authorizationHash: registry.authority(tB).authorizationHash,
                evidenceHash: keccak256("ev-dodge-b"),
                observedAt: now_,
                validUntil: 0,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(tB).bindingRevision
            });
            bytes[] memory pauseSigs = _signAttestation1(pauseAtt);

            _toggleIssuanceTwice(tB);
            assertEq(registry.authority(tB).revision, 3);
            assertEq(registry.authority(tB).bindingRevision, 1);

            vm.prank(stranger);
            registry.pauseNamespace(pauseAtt, pauseSigs);
            assertTrue(registry.authority(tB).paused);
            assertEq(registry.authority(tB).bindingRevision, 2);

            vm.prank(tldController);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.activateSuccessor(tB);
        }
    }

    /// Turned-around proof 2 from Round8Proofs: refreshing while issuance is locally off
    /// (voluntary stop, staged open, or post-rebind setup) works without wiping settings
    /// and never flips issuance on; only a checker Pause blocks refresh.
    function testIssuanceOffStagedAndPostRebindCanStillRefreshWithoutWipingSettings() public {
        // 1. Voluntary stop + 30-day lapse -> refresh restores freshness without wiping royalty, reservations or policy!
        vm.startPrank(tldController);
        registry.setRoyaltyBps(ns, 500);
        string[] memory rL = new string[](1);
        rL[0] = "savedres";
        address[] memory rA = new address[](1);
        rA[0] = holder;
        registry.setReservations(ns, rL, rA);
        registry.setNamespaceIssuance(ns, false);
        vm.stopPrank();

        IShared.Authority memory beforeStop = registry.authority(ns);
        // Refresh 1 day in while issuance is off succeeds and keeps issuance off.
        vm.warp(vm.getBlockTimestamp() + 1 days);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 30 days));
        assertFalse(registry.authority(ns).issuanceEnabled);
        assertEq(registry.saleConfig(ns).royaltyBps, 500);

        // Let authority lapse completely while issuance is still off -> refresh STILL recovers without rebind!
        vm.warp(uint256(registry.authority(ns).validUntil) + 5 days);
        vm.prank(tldController);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.setNamespaceIssuance(ns, true);

        _refresh(ns, uint64(vm.getBlockTimestamp() + 30 days));
        assertFalse(registry.authority(ns).issuanceEnabled);
        assertFalse(registry.authority(ns).paused);
        assertEq(registry.authority(ns).bindingRevision, beforeStop.bindingRevision);
        assertEq(registry.saleConfig(ns).royaltyBps, 500);
        assertEq(registry.reservedFor(ns, "savedres"), holder);
        assertTrue(registry.policy(ns).configured);

        // Controller can now resume issuance with all settings intact.
        vm.prank(tldController);
        registry.setNamespaceIssuance(ns, true);
        assertTrue(registry.authority(ns).issuanceEnabled);

        // 2. Staged open (issuanceEnabled = false) can refresh after lapse without losing batched reservations.
        {
            IShared.NamespaceAttestation memory openAtt = _openAtt(registry, "stagedref", tldController, 10 days);
            bytes[] memory openSigs = _signAttestation1(openAtt);
            vm.prank(tldController);
            bytes32 stagedId = registry.openNamespace(
                "stagedref", openAtt, openSigs, _simpleOpenConfig(tldController, treasury, 0, 400, false)
            );
            string[] memory stagedLabels = new string[](1);
            stagedLabels[0] = "stagedvip";
            address[] memory stagedClaimants = new address[](1);
            stagedClaimants[0] = holder;
            vm.prank(tldController);
            registry.setReservations(stagedId, stagedLabels, stagedClaimants);

            vm.warp(uint256(registry.authority(stagedId).validUntil) + 1 days);
            _refresh(stagedId, uint64(vm.getBlockTimestamp() + 30 days));
            assertFalse(registry.authority(stagedId).issuanceEnabled);
            assertEq(registry.saleConfig(stagedId).royaltyBps, 400);
            assertEq(registry.reservedFor(stagedId, "stagedvip"), holder);
            vm.prank(tldController);
            registry.setNamespaceIssuance(stagedId, true);
            assertTrue(registry.authority(stagedId).issuanceEnabled);
        }

        // 3. Post-rebind setup with issuance off: buyer installs a reservation, lets authority lapse,
        // refreshes the new binding, and keeps the new reservation while old settings stay retired and issuance stays off.
        {
            address buyerCtrl = makeAddr("post-rebind-buyer");
            address buyerPayee = makeAddr("post-rebind-payee");
            bytes32 tReb = _namespaceWith("rebindref", tldController, tldController, treasury, 0, 10 days, 8);
            vm.startPrank(tldController);
            IShared.LabelPrice[] memory oldPrem = new IShared.LabelPrice[](1);
            oldPrem[0] = IShared.LabelPrice("oldprem", 0, 0);
            registry.setPremiumPrices(tReb, oldPrem);
            string[] memory oldResL = new string[](1);
            oldResL[0] = "oldres";
            address[] memory oldResA = new address[](1);
            oldResA[0] = stranger;
            registry.setReservations(tReb, oldResL, oldResA);
            vm.stopPrank();

            vm.warp(vm.getBlockTimestamp() + 10);
            uint64 rebNow = uint64(vm.getBlockTimestamp());
            IShared.NamespaceAttestation memory rebAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: tReb,
                controller: buyerCtrl,
                authorizationHash: keccak256("post-rebind-auth"),
                evidenceHash: keccak256("post-rebind-ev"),
                observedAt: rebNow,
                validUntil: rebNow + 10 days,
                submitBy: rebNow + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(tReb).bindingRevision
            });
            bytes[] memory rebSigs = _signAttestation1(rebAtt);
            vm.prank(buyerCtrl);
            registry.rebindNamespace(rebAtt, rebSigs, buyerCtrl, buyerPayee, 200_000);
            assertFalse(registry.authority(tReb).issuanceEnabled);

            // Buyer sets a reservation while issuance is off, then authority lapses past validUntil.
            string[] memory buyerResL = new string[](1);
            buyerResL[0] = "buyerres";
            address[] memory buyerResA = new address[](1);
            buyerResA[0] = holder;
            vm.prank(buyerCtrl);
            registry.setReservations(tReb, buyerResL, buyerResA);

            vm.warp(uint256(registry.authority(tReb).validUntil) + 2 days);
            vm.prank(buyerCtrl);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.setNamespaceIssuance(tReb, true);

            // Refreshing the buyer's binding restores freshness without wiping the buyer's reservation,
            // keeps old settings retired, and keeps issuance off until the buyer enables it.
            _refresh(tReb, uint64(vm.getBlockTimestamp() + 30 days));
            assertFalse(registry.authority(tReb).issuanceEnabled);
            assertFalse(registry.authority(tReb).paused);
            assertEq(registry.reservedFor(tReb, "buyerres"), holder);
            assertEq(registry.reservedFor(tReb, "oldres"), address(0));
            (bool oldPremSet,,) = registry.premiumPriceOf(tReb, "oldprem");
            assertFalse(oldPremSet);

            vm.prank(buyerCtrl);
            registry.setNamespaceIssuance(tReb, true);
            assertTrue(registry.authority(tReb).issuanceEnabled);
        }
    }

    function testSubmitByAtMostOneDayAfterObservedAtAcrossAllFourActions() public {
        assertEq(registry.MAX_ATTESTATION_SUBMIT_WINDOW(), 1 days);
        uint64 now_ = uint64(vm.getBlockTimestamp());

        // 1. Open: observedAt + 1 day + 1 fails; observedAt + 1 day succeeds.
        {
            IShared.NamespaceAttestation memory badOpen = _openAtt(registry, "winopen", tldController, 30 days);
            badOpen.submitBy = badOpen.observedAt + 1 days + 1;
            bytes[] memory badSigs = _signAttestation1(badOpen);
            vm.prank(tldController);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.openNamespace("winopen", badOpen, badSigs, _simpleOpenConfig(tldController, treasury, 0, 0, true));

            IShared.NamespaceAttestation memory okOpen = _openAtt(registry, "winopen", tldController, 30 days);
            okOpen.submitBy = okOpen.observedAt + 1 days;
            bytes[] memory okSigs = _signAttestation1(okOpen);
            vm.prank(tldController);
            registry.openNamespace("winopen", okOpen, okSigs, _simpleOpenConfig(tldController, treasury, 0, 0, true));
        }

        // 2. Refresh: observedAt + 1 day + 1 fails; observedAt + 1 day succeeds.
        {
            vm.warp(now_ + 60);
            uint64 t1 = uint64(vm.getBlockTimestamp());
            IShared.Authority memory a = registry.authority(ns);
            IShared.NamespaceAttestation memory badRef = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("win-ref"),
                observedAt: t1,
                validUntil: t1 + 30 days,
                submitBy: t1 + 1 days + 1,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory badSigs = _signAttestation1(badRef);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.refreshNamespace(badRef, badSigs);

            IShared.NamespaceAttestation memory okRef = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Refresh,
                namespaceId: ns,
                controller: a.controller,
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("win-ref-ok"),
                observedAt: t1,
                validUntil: t1 + 30 days,
                submitBy: t1 + 1 days,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory okSigs = _signAttestation1(okRef);
            registry.refreshNamespace(okRef, okSigs);
        }

        // 3. Rebind: observedAt + 1 day + 1 fails; observedAt + 1 day succeeds.
        {
            vm.warp(vm.getBlockTimestamp() + 60);
            uint64 t2 = uint64(vm.getBlockTimestamp());
            address buyerCtrl = makeAddr("win-rebind-buyer");
            IShared.NamespaceAttestation memory badReb = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: ns,
                controller: buyerCtrl,
                authorizationHash: keccak256("win-rebind-auth"),
                evidenceHash: keccak256("win-rebind-ev"),
                observedAt: t2,
                validUntil: t2 + 30 days,
                submitBy: t2 + 1 days + 1,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(ns).bindingRevision
            });
            bytes[] memory badSigs = _signAttestation1(badReb);
            vm.prank(buyerCtrl);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.rebindNamespace(badReb, badSigs, buyerCtrl, treasury, RENEWAL_PRICE);

            IShared.NamespaceAttestation memory okReb = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: ns,
                controller: buyerCtrl,
                authorizationHash: keccak256("win-rebind-auth"),
                evidenceHash: keccak256("win-rebind-ev-ok"),
                observedAt: t2,
                validUntil: t2 + 30 days,
                submitBy: t2 + 1 days,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: registry.authority(ns).bindingRevision
            });
            bytes[] memory okSigs = _signAttestation1(okReb);
            vm.prank(buyerCtrl);
            registry.rebindNamespace(okReb, okSigs, buyerCtrl, treasury, RENEWAL_PRICE);
        }

        // 4. Pause: observedAt + 1 day + 1 fails; observedAt + 1 day succeeds.
        {
            vm.warp(vm.getBlockTimestamp() + 60);
            uint64 t3 = uint64(vm.getBlockTimestamp());
            IShared.Authority memory a = registry.authority(ns);
            IShared.NamespaceAttestation memory badPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("win-pause"),
                observedAt: t3,
                validUntil: 0,
                submitBy: t3 + 1 days + 1,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory badSigs = _signAttestation1(badPause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(badPause, badSigs);

            IShared.NamespaceAttestation memory okPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("win-pause-ok"),
                observedAt: t3,
                validUntil: 0,
                submitBy: t3 + 1 days,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory okSigs = _signAttestation1(okPause);
            registry.pauseNamespace(okPause, okSigs);
            assertTrue(registry.authority(ns).paused);
        }
    }

    function _independentAttestationDigest(
        IShared.NamespaceAttestation memory att,
        uint256 chainId_,
        address verifyingContract_
    ) private pure returns (bytes32) {
        bytes32 domainSep = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("Community Names"),
                keccak256("5"),
                chainId_,
                verifyingContract_
            )
        );
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "NamespaceAttestation(uint8 action,bytes32 namespaceId,address controller,bytes32 authorizationHash,bytes32 evidenceHash,uint64 observedAt,uint64 validUntil,uint64 submitBy,uint64 checkerEpoch,uint64 expectedRevision)"
                ),
                uint8(att.action),
                att.namespaceId,
                att.controller,
                att.authorizationHash,
                att.evidenceHash,
                att.observedAt,
                att.validUntil,
                att.submitBy,
                att.checkerEpoch,
                att.expectedRevision
            )
        );
        return keccak256(abi.encodePacked(hex"1901", domainSep, structHash));
    }

    function testAttestationDomainBindsRegistryAndChainIndependently() public {
        address[] memory list = new address[](1);
        list[0] = checker1;
        SharedNameRegistryV5 other = new SharedNameRegistryV5(admin, address(token), treasury, list, 1);

        vm.warp(vm.getBlockTimestamp() + 10);
        IShared.Authority memory a = registry.authority(ns);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory p = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Pause,
            namespaceId: ns,
            controller: address(0),
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256("domain-ev"),
            observedAt: now_,
            validUntil: 0,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });

        // Independently recomputed EIP-712 digest matches registry.attestationHash(p) byte-for-byte.
        bytes32 expectedDigest = _independentAttestationDigest(p, block.chainid, address(registry));
        assertEq(registry.attestationHash(p), expectedDigest);

        // 1. Statement signed for another registry contract with the exact same checker is refused.
        bytes[] memory foreignContractSigs = _signAttestation(other, p, _oneKey(CHECKER1_KEY));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.pauseNamespace(p, foreignContractSigs);

        // 2. Statement signed for another chain ID (MegaETH mainnet 4326) with the same checker & address is refused.
        bytes[] memory foreignChainSigs = new bytes[](1);
        foreignChainSigs[0] = _signature(CHECKER1_KEY, _independentAttestationDigest(p, 4326, address(registry)));
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.pauseNamespace(p, foreignChainSigs);

        // 3. Statement signed with our independently computed digest for this chain and contract succeeds!
        bytes[] memory goodSigs = new bytes[](1);
        goodSigs[0] = _signature(CHECKER1_KEY, expectedDigest);
        registry.pauseNamespace(p, goodSigs);
        assertTrue(registry.authority(ns).paused);
    }

    function testPauseAndRebindRejectFutureOldRevisionStaleObservationWrongBindingNonzeroValidityAndWrongCaller()
        public
    {
        address buyerCtrl = makeAddr("attack-buyer");
        vm.warp(vm.getBlockTimestamp() + 100);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.Authority memory a = registry.authority(ns);

        // 1. Pause observed in the future (observedAt > block.timestamp) -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory futurePause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("future-pause"),
                observedAt: now_ + 1,
                validUntil: 0,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(futurePause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(futurePause, sigs);
        }

        // 2. Pause whose ONLY invalid field is nonzero validUntil -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory nonzeroValidPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("nonzero-valid-pause"),
                observedAt: now_,
                validUntil: now_ + 1,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(nonzeroValidPause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(nonzeroValidPause, sigs);
        }

        // 3. Pause equal to OR strictly older than last observation -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory sameObsPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("stale-pause-equal"),
                observedAt: a.observedAt,
                validUntil: 0,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(sameObsPause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(sameObsPause, sigs);
        }
        {
            IShared.NamespaceAttestation memory olderObsPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("stale-pause-older"),
                observedAt: a.observedAt - 1,
                validUntil: 0,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(olderObsPause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(olderObsPause, sigs);
        }

        // 4. Pause for another binding (wrong authorizationHash) -> InvalidAttestation.
        {
            IShared.NamespaceAttestation memory wrongBindingPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: keccak256("other-binding"),
                evidenceHash: keccak256("wrong-bind-pause"),
                observedAt: now_,
                validUntil: 0,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory sigs = _signAttestation1(wrongBindingPause);
            vm.expectRevert(IShared.InvalidAttestation.selector);
            registry.pauseNamespace(wrongBindingPause, sigs);
        }

        // 5. Rebind submitted by non-controller (stranger or incumbent controller) -> Unauthorized.
        IShared.NamespaceAttestation memory validRebind = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: ns,
            controller: buyerCtrl,
            authorizationHash: keccak256("buyer-auth-valid"),
            evidenceHash: keccak256("buyer-ev-valid"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory validRebindSigs = _signAttestation1(validRebind);
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.rebindNamespace(validRebind, validRebindSigs, buyerCtrl, treasury, RENEWAL_PRICE);
        vm.prank(tldController);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.rebindNamespace(validRebind, validRebindSigs, buyerCtrl, treasury, RENEWAL_PRICE);

        // Execute valid rebind so bindingRevision advances 1 -> 2.
        vm.prank(buyerCtrl);
        registry.rebindNamespace(validRebind, validRebindSigs, buyerCtrl, treasury, RENEWAL_PRICE);
        assertEq(registry.authority(ns).bindingRevision, 2);

        // 6. Pause and Rebind carrying the OLD bindingRevision (1) -> RevisionMismatch!
        vm.warp(now_ + 60);
        uint64 tLater = uint64(vm.getBlockTimestamp());
        {
            IShared.NamespaceAttestation memory oldRevPause = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: ns,
                controller: address(0),
                authorizationHash: keccak256("buyer-auth-valid"),
                evidenceHash: keccak256("old-rev-pause"),
                observedAt: tLater,
                validUntil: 0,
                submitBy: tLater + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: 1
            });
            bytes[] memory sigs = _signAttestation1(oldRevPause);
            vm.expectRevert(IShared.RevisionMismatch.selector);
            registry.pauseNamespace(oldRevPause, sigs);
        }
        {
            address buyer2 = makeAddr("attack-buyer-2");
            IShared.NamespaceAttestation memory oldRevRebind = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Rebind,
                namespaceId: ns,
                controller: buyer2,
                authorizationHash: keccak256("buyer2-auth"),
                evidenceHash: keccak256("old-rev-rebind"),
                observedAt: tLater,
                validUntil: tLater + 30 days,
                submitBy: tLater + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: 1
            });
            bytes[] memory sigs = _signAttestation1(oldRevRebind);
            vm.prank(buyer2);
            vm.expectRevert(IShared.RevisionMismatch.selector);
            registry.rebindNamespace(oldRevRebind, sigs, buyer2, treasury, RENEWAL_PRICE);
        }
    }

    function testProposeAndActivateSuccessorRefuseAfterLapseAndPause() public {
        MockSuccessorV5 succ = new MockSuccessorV5(address(registry));

        // 1. proposeSuccessor & activateSuccessor refused after authority lapse.
        {
            bytes32 tLapse = _namespaceWith("succlapse", tldController, tldController, treasury, 0, 5 days, 8);
            vm.prank(tldController);
            registry.proposeSuccessor(tLapse, address(succ));
            // Warp past both 5-day validity AND 7-day timelock without refreshing -> lapsed!
            vm.warp(vm.getBlockTimestamp() + 7 days);
            vm.startPrank(tldController);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.activateSuccessor(tLapse);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.proposeSuccessor(tLapse, address(succ));
            vm.stopPrank();
        }

        // 2. proposeSuccessor & activateSuccessor refused after checker Pause.
        {
            bytes32 tPause = _namespaceWith("succpause", tldController, tldController, treasury, 0, 30 days, 8);
            vm.prank(tldController);
            registry.proposeSuccessor(tPause, address(succ));
            vm.warp(vm.getBlockTimestamp() + 7 days);
            IShared.Authority memory a = registry.authority(tPause);
            uint64 now_ = uint64(vm.getBlockTimestamp());
            IShared.NamespaceAttestation memory pAtt = IShared.NamespaceAttestation({
                action: IShared.AttestationAction.Pause,
                namespaceId: tPause,
                controller: address(0),
                authorizationHash: a.authorizationHash,
                evidenceHash: keccak256("pause-blocks-succ"),
                observedAt: now_,
                validUntil: 0,
                submitBy: now_ + 600,
                checkerEpoch: registry.checkerEpoch(),
                expectedRevision: a.bindingRevision
            });
            bytes[] memory pSigs = _signAttestation1(pAtt);
            registry.pauseNamespace(pAtt, pSigs);

            vm.startPrank(tldController);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.activateSuccessor(tPause);
            vm.expectRevert(IShared.AuthorityUnavailable.selector);
            registry.proposeSuccessor(tPause, address(succ));
            vm.stopPrank();
        }
    }

    function testExportTokenDuringCheckerPauseAndWithNonzeroRecordVersion() public {
        address holder2 = makeAddr("export-holder-2");
        uint256 tok = _submit(_claim(ns, "exportv1"));
        vm.prank(holder);
        registry.setRecord(tok, bytes32("old"), bytes("prior-owner-record"));

        // Transfer to holder2 -> recordVersion increments 0 -> 1 and old record is cleared!
        vm.prank(holder);
        registry.transferFrom(holder, holder2, tok);
        assertEq(registry.recordVersion(tok), 1);
        vm.prank(holder2);
        registry.setRecord(tok, bytes32("cur"), bytes("new-owner-record"));

        // Activate successor, THEN checkers pause the TLD!
        MockSuccessorV5 succ = new MockSuccessorV5(address(registry));
        vm.prank(tldController);
        registry.proposeSuccessor(ns, address(succ));
        vm.warp(vm.getBlockTimestamp() + 7 days);
        _refresh(ns, uint64(vm.getBlockTimestamp() + 30 days));
        vm.prank(tldController);
        registry.activateSuccessor(ns);

        vm.warp(vm.getBlockTimestamp() + 60);
        IShared.Authority memory a = registry.authority(ns);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory pAtt = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Pause,
            namespaceId: ns,
            controller: address(0),
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256("pause-during-export"),
            observedAt: now_,
            validUntil: 0,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory pSigs = _signAttestation1(pAtt);
        registry.pauseNamespace(pAtt, pSigs);
        assertTrue(registry.authority(ns).paused);

        // Holder2 STILL exports cleanly during checker pause, carrying recordVersion == 1 and only new records!
        vm.expectEmit(true, true, true, true, address(registry));
        emit TokenExported(tok, ns, address(succ), holder2, 1);
        vm.prank(holder2);
        registry.exportToken(tok);

        assertEq(uint8(registry.status(tok)), uint8(IShared.Status.Exported));
        MockSuccessorV5.ExportedToken memory ex = succ.exportedToken(tok);
        assertTrue(ex.exists);
        assertEq(ex.holder, holder2);
        assertEq(ex.recordVersion, 1);
        assertEq(succ.readInheritedRecord(tok, bytes32("cur")), bytes("new-owner-record"));
        assertEq(succ.readInheritedRecord(tok, bytes32("old")).length, 0);
    }

    function testGiftReentrancyBlockedByNonReentrant() public {
        ReentrantGiftReceiverV5 opReceiver = new ReentrantGiftReceiverV5(registry);
        bytes32 tld = _namespaceWith("giftreent", tldController, address(opReceiver), treasury, 0, 30 days, 8);

        // opReceiver IS the live operator, so ONLY nonReentrant blocks the nested gift inside onERC721Received!
        uint256 tok = opReceiver.startGift(tld, "firstgift");
        assertEq(registry.ownerOf(tok), address(opReceiver));
        assertTrue(opReceiver.attempted());
        bytes memory err = opReceiver.revertData();
        assertGe(err.length, 4);
        bytes4 gotSel;
        assembly ("memory-safe") {
            gotSel := mload(add(err, 32))
        }
        assertEq(gotSel, ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        assertEq(registry.policy(tld).totalClaims, 1);
        assertTrue(registry.available(tld, "reenteredgift"));
    }

    function testOpenConfigRejectsRoyaltyAbove10000AndNonzeroRoyaltyShownInQuotesAndFreeClaimEvent() public {
        // 1. OpenConfig with royaltyBps == 10_001 is refused.
        IShared.NamespaceAttestation memory badAtt = _openAtt(registry, "badroy", tldController, 30 days);
        bytes[] memory badSigs = _signAttestation1(badAtt);
        vm.prank(tldController);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.openNamespace("badroy", badAtt, badSigs, _simpleOpenConfig(tldController, treasury, 0, 10_001, true));

        // 2. Nonzero royaltyBps (750) appears in quote(), quotePaid(), AND emitted FreeNameClaimed event!
        vm.startPrank(tldController);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](2);
        tiers[0] = IShared.PriceTier(10e6, RENEWAL_PRICE);
        tiers[1] = IShared.PriceTier(NFS, RENEWAL_PRICE);
        registry.setLengthPrices(ns, tiers);
        registry.setRoyaltyBps(ns, 750);
        registry.setSalesEnabled(ns, true);
        vm.stopPrank();

        IShared.NameQuote memory q = registry.quote(ns, COMMUNITY, "freequote1");
        assertEq(q.royaltyBps, 750);
        IShared.PaidQuote memory pq = registry.quotePaid(ns, "a", 1);
        assertEq(pq.royaltyBps, 750);

        IShared.FreeClaim memory c = _claim(ns, "freequote1");
        bytes memory grant = _signGrant(c);
        bytes32 reqHash = registry.requestHash(c);
        bytes32 nKey = registry.nameKeyFor(ns, "freequote1");
        uint256 expectedTok = registry.tokenIdFor(nKey, 1);
        uint64 expectedExp = uint64(vm.getBlockTimestamp() + 365 days);

        vm.expectEmit(true, true, true, true, address(registry));
        emit FreeNameClaimed(
            ns,
            COMMUNITY,
            c.requestId,
            reqHash,
            nKey,
            "freequote1",
            expectedTok,
            1,
            holder,
            expectedExp,
            RENEWAL_PRICE,
            750
        );
        vm.prank(submitter);
        uint256 claimedTok = registry.claimFreeName(c, grant);
        assertEq(claimedTok, expectedTok);
        assertEq(registry.lockedRoyaltyBps(claimedTok), 750);
    }
}
