// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {Test} from "forge-std/Test.sol";
import {SharedNameHighestBidAuctionV5} from "../src/SharedNameHighestBidAuctionV5.sol";
import {ISharedNameHighestBidAuctionV5 as IAuction} from "../src/interfaces/ISharedNameHighestBidAuctionV5.sol";
import {SharedNameRegistryV5} from "../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./shared/SharedNameRegistryV5TestBase.sol";
import {MockSuccessorV5} from "./mocks/MockSuccessorV5.sol";

contract HbaRejectingReceiver {}

contract HbaZeroTokenRegistryStub {
    function paymentToken() external pure returns (address) {
        return address(0);
    }
}

contract HbaCustomTokenRegistryStub {
    address public immutable paymentToken;

    constructor(address token_) {
        paymentToken = token_;
    }
}

contract MockDecToken is ERC20 {
    uint8 private immutable _dec;

    constructor(uint8 dec_) ERC20("Mock Dec USDm", "mUSDm") {
        _dec = dec_;
    }

    function decimals() public view override returns (uint8) {
        return _dec;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}

contract MockFalseReturnToken is ERC20 {
    mapping(address => bool) public failTransferTo;

    constructor() ERC20("False Return USDm", "fUSDm") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setFailTransferTo(address account, bool value) external {
        failTransferTo[account] = value;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        if (failTransferTo[to]) return false;
        return super.transfer(to, value);
    }
}

contract MockFeeOnTransferToken is ERC20 {
    constructor() ERC20("Fee Token", "FEE") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function _update(address from, address to, uint256 value) internal override {
        if (from != address(0) && to != address(0) && value > 1) {
            super._update(from, address(0), 1);
            super._update(from, to, value - 1);
            return;
        }
        super._update(from, to, value);
    }
}

contract MockQuirkyReturnToken is ERC20 {
    // 0 = normal true; 1 = debit + return uint256(2); 2 = debit + return false;
    // 3 = debit + return hex"01"; 4 = debit + return empty; 5 = burn gas + normal true
    mapping(address => uint8) public modeFor;
    mapping(address => uint256) public burnGasFor;

    constructor() ERC20("Quirky USDm", "qUSDm") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    function setMode(address to, uint8 mode) external {
        modeFor[to] = mode;
    }

    function setBurnGas(address to, uint256 gasToBurn) external {
        modeFor[to] = 5;
        burnGasFor[to] = gasToBurn;
    }

    function transfer(address to, uint256 value) public override returns (bool) {
        uint8 m = modeFor[to];
        if (m == 5) {
            uint256 target = gasleft() > burnGasFor[to] ? gasleft() - burnGasFor[to] : 0;
            uint256 acc;
            while (gasleft() > target) {
                unchecked {
                    acc += uint256(keccak256(abi.encode(acc)));
                }
            }
            if (acc == type(uint256).max) revert();
            return super.transfer(to, value);
        }
        bool ok = super.transfer(to, value);
        if (m == 0) return ok;
        if (m == 1) {
            assembly {
                mstore(0x00, 2)
                return(0x00, 0x20)
            }
        }
        if (m == 2) return false;
        if (m == 3) {
            assembly {
                mstore8(0x00, 1)
                return(0x00, 0x01)
            }
        }
        if (m == 4) {
            assembly {
                return(0x00, 0x00)
            }
        }
        return ok;
    }
}

contract HbaReenteringReceiver is IERC721Receiver {
    SharedNameHighestBidAuctionV5 public immutable auction;
    uint256 public lotId;
    uint256 public secondLotId;
    bytes32 public secondLotHash;
    uint64 public deadline;

    bool public callbackRan;
    bytes public settleErr;
    bytes public settleToErr;
    bytes public bidErr;
    bytes public claimErr;
    bytes public refundInvErr;
    bytes public refundExpErr;
    bytes public refundExpToErr;

    constructor(SharedNameHighestBidAuctionV5 auction_) {
        auction = auction_;
    }

    function configure(uint256 lotId_, uint256 secondLotId_, bytes32 secondLotHash_, uint64 deadline_) external {
        lotId = lotId_;
        secondLotId = secondLotId_;
        secondLotHash = secondLotHash_;
        deadline = deadline_;
        callbackRan = false;
    }

    function onERC721Received(address, address, uint256, bytes calldata) external override returns (bytes4) {
        callbackRan = true;
        try auction.settle(lotId) {
            revert("reentrant settle succeeded");
        } catch (bytes memory err) {
            settleErr = err;
        }
        try auction.settleTo(lotId, address(this)) {
            revert("reentrant settleTo succeeded");
        } catch (bytes memory err) {
            settleToErr = err;
        }
        try auction.bid(secondLotId, secondLotHash, address(this), 100e6, 10e6, 250, deadline) {
            revert("reentrant bid succeeded");
        } catch (bytes memory err) {
            bidErr = err;
        }
        try auction.claimRefund(address(this)) {
            revert("reentrant claimRefund succeeded");
        } catch (bytes memory err) {
            claimErr = err;
        }
        try auction.refundInvalidated(lotId) {
            revert("reentrant refundInvalidated succeeded");
        } catch (bytes memory err) {
            refundInvErr = err;
        }
        try auction.refundExpired(lotId) {
            revert("reentrant refundExpired succeeded");
        } catch (bytes memory err) {
            refundExpErr = err;
        }
        try auction.refundExpiredTo(lotId, address(this)) {
            revert("reentrant refundExpiredTo succeeded");
        } catch (bytes memory err) {
            refundExpToErr = err;
        }
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract SharedNameHighestBidAuctionV5Test is SharedNameRegistryV5TestBase {
    uint256 internal constant NFS = type(uint256).max;

    address internal op = makeAddr("hba-op");
    address internal newOp = makeAddr("hba-op-2");
    address internal newController = makeAddr("hba-controller-2");
    address internal payee = makeAddr("hba-payee");
    address internal bidder1 = makeAddr("hba-bidder-1");
    address internal bidder2 = makeAddr("hba-bidder-2");
    address internal bidder3 = makeAddr("hba-bidder-3");
    address internal recipient1 = makeAddr("hba-recipient-1");
    address internal recipient2 = makeAddr("hba-recipient-2");
    address internal altTo = makeAddr("hba-alt-to");

    SharedNameHighestBidAuctionV5 internal auction;
    bytes32 internal tldId;

    function setUp() public override {
        super.setUp();
        auction = new SharedNameHighestBidAuctionV5(registry);
        tldId = _namespaceWith("hba", tldController, op, payee, 1000, 30 days, 8);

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
        registry.setRoyaltyBps(tldId, 250);
        registry.setSeller(tldId, address(auction), true);
        registry.setSalesEnabled(tldId, true);
        vm.stopPrank();

        _fundBidder(bidder1, 100_000e6);
        _fundBidder(bidder2, 100_000e6);
        _fundBidder(bidder3, 100_000e6);
    }

    function _fundBidder(address who, uint256 amount) internal {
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

    function _createDefaultLot(string memory label)
        internal
        returns (uint256 lotId, bytes32 h, uint64 start, uint64 end)
    {
        _lockLabel(label, 10e6);
        start = uint64(vm.getBlockTimestamp() + 100);
        end = start + 1 hours;
        vm.prank(op);
        lotId = auction.createLot(tldId, label, 2, 100e6, start, end, 10e6, 250);
        h = auction.getLot(lotId).lotHash;
    }

    function _rebindTld(address nextCtrl, address nextOp, address nextPayee) internal {
        IShared.Authority memory a = registry.authority(tldId);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Rebind,
            namespaceId: tldId,
            controller: nextCtrl,
            authorizationHash: keccak256("rebound-auth-hash"),
            evidenceHash: keccak256("rebound-evidence"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(att);
        vm.prank(nextCtrl);
        registry.rebindNamespace(att, sigs, nextOp, nextPayee, 10e6);
    }

    function _pauseTld() internal {
        IShared.Authority memory a = registry.authority(tldId);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        if (now_ <= a.observedAt) {
            now_ = a.observedAt + 1;
            vm.warp(now_);
        }
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Pause,
            namespaceId: tldId,
            controller: address(0),
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256("pause-evidence"),
            observedAt: now_,
            validUntil: 0,
            submitBy: now_ + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory sigs = _signAttestation1(att);
        registry.pauseNamespace(att, sigs);
    }

    // ------------------------------------------------------------------
    // 1. Constructor, decimals (6 & 18 & >18), and lotHash specification
    // ------------------------------------------------------------------

    function testConstructorValidationAndDecimals() public {
        vm.expectRevert(IAuction.InvalidRegistry.selector);
        new SharedNameHighestBidAuctionV5(IShared(address(0)));

        vm.expectRevert(IAuction.InvalidRegistry.selector);
        new SharedNameHighestBidAuctionV5(IShared(stranger));

        HbaZeroTokenRegistryStub zeroStub = new HbaZeroTokenRegistryStub();
        vm.expectRevert(IAuction.InvalidPaymentToken.selector);
        new SharedNameHighestBidAuctionV5(IShared(address(zeroStub)));

        HbaCustomTokenRegistryStub eoaTokenStub = new HbaCustomTokenRegistryStub(stranger);
        vm.expectRevert(IAuction.InvalidPaymentToken.selector);
        new SharedNameHighestBidAuctionV5(IShared(address(eoaTokenStub)));

        // dec > 18 rejected
        MockDecToken tok19 = new MockDecToken(19);
        HbaCustomTokenRegistryStub stub19 = new HbaCustomTokenRegistryStub(address(tok19));
        vm.expectRevert(IAuction.InvalidPaymentToken.selector);
        new SharedNameHighestBidAuctionV5(IShared(address(stub19)));

        // 6-decimal token -> +5_000_000
        assertEq(address(auction.registry()), address(registry));
        assertEq(address(auction.paymentToken()), address(token));
        assertEq(auction.minBidIncrement(), 5_000_000);
    }

    function test18DecimalUSDmMinBidIncrementAndLotHash() public {
        MockDecToken usdm18 = new MockDecToken(18);
        address[] memory initialCheckers = new address[](1);
        initialCheckers[0] = checker1;
        SharedNameRegistryV5 reg18 = new SharedNameRegistryV5(admin, address(usdm18), treasury, initialCheckers, 1);
        SharedNameHighestBidAuctionV5 auc18 = new SharedNameHighestBidAuctionV5(reg18);
        assertEq(auc18.minBidIncrement(), 5e18);

        bytes32 id18 = reg18.namespaceIdFor("mega");
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: id18,
            controller: tldController,
            authorizationHash: keccak256("mega-auth"),
            evidenceHash: keccak256("mega-proof"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: reg18.checkerEpoch(),
            expectedRevision: 0
        });
        uint256[] memory keys = new uint256[](1);
        keys[0] = CHECKER1_KEY;
        bytes[] memory sigs = _signAttestation(reg18, att, keys);
        IShared.OpenConfig memory cfg = _defaultOpenConfig(id18, op, payee, 1000, 8);
        cfg.enableScope = false;
        cfg.salesEnabled = true;
        vm.prank(tldController);
        reg18.openNamespace("mega", att, sigs, cfg);

        vm.startPrank(op);
        reg18.setSeller(id18, address(auc18), true);
        reg18.setPremiumPrices(id18, _onePrem("gold", NFS, 10e18));
        reg18.setReservations(id18, _oneStr("gold"), _oneAddr(address(auc18)));
        vm.stopPrank();

        uint64 start = now_ + 10;
        uint64 end = start + 1 hours;
        vm.prank(op);
        uint256 lotId = auc18.createLot(id18, "gold", 1, 100e18, start, end, 10e18, 250);
        IAuction.Lot memory lot = auc18.getLot(lotId);

        bytes32 expectedHash = keccak256(
            bytes.concat(
                abi.encode(
                    address(auc18),
                    vm.getChainId(),
                    lotId,
                    id18,
                    keccak256(bytes("gold")),
                    uint8(1),
                    uint256(100e18),
                    uint256(5e18),
                    start,
                    end
                ),
                abi.encode(
                    uint64(10 minutes),
                    end + uint64(24 hours),
                    uint64(7 days),
                    uint256(10e18),
                    uint16(250),
                    uint64(1),
                    keccak256("mega-auth"),
                    uint64(1)
                )
            )
        );
        assertEq(lot.lotHash, expectedHash);

        usdm18.mint(bidder1, 1000e18);
        usdm18.mint(bidder2, 1000e18);
        vm.prank(bidder1);
        usdm18.approve(address(auc18), type(uint256).max);
        vm.prank(bidder2);
        usdm18.approve(address(auc18), type(uint256).max);

        vm.warp(start);
        vm.prank(bidder1);
        auc18.bid(lotId, lot.lotHash, recipient1, 100e18, 10e18, 250, end);

        vm.prank(bidder2);
        vm.expectRevert(abi.encodeWithSelector(IAuction.BidTooLow.selector, 105e18 - 1, 105e18));
        auc18.bid(lotId, lot.lotHash, recipient2, 105e18 - 1, 10e18, 250, end);

        vm.prank(bidder2);
        auc18.bid(lotId, lot.lotHash, recipient2, 105e18, 10e18, 250, end);
        assertEq(usdm18.balanceOf(bidder1), 1000e18);
        assertEq(auc18.totalEscrowed(), 105e18);
    }

    // ------------------------------------------------------------------
    // 2. Full happy path + anti-sniping + 24h hard cap + settlement
    // ------------------------------------------------------------------

    function testHappyPathBidExtendHardCapAndSettle() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("flagship");
        uint64 hardEnd = end + 24 hours;

        // First bid at startPrice (100 USDm)
        vm.warp(start);
        uint256 b1Before = token.balanceOf(bidder1);
        vm.prank(bidder1);
        auction.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);
        assertEq(token.balanceOf(bidder1), b1Before - 100e6);
        assertEq(auction.totalEscrowed(), 100e6);
        assertEq(auction.getLot(lotId).endTime, end);

        // Second bid below +5 USDm reverts
        vm.prank(bidder2);
        vm.expectRevert(abi.encodeWithSelector(IAuction.BidTooLow.selector, 104_999_999, 105_000_000));
        auction.bid(lotId, h, recipient2, 104_999_999, 10e6, 250, end);

        // Second bid at +5 USDm immediately refunds bidder1
        vm.prank(bidder2);
        auction.bid(lotId, h, recipient2, 105e6, 10e6, 250, end);
        assertEq(token.balanceOf(bidder1), b1Before);
        assertEq(auction.pendingRefunds(bidder1), 0);
        assertEq(auction.totalEscrowed(), 105e6);

        // Bid in last 10 minutes extends endTime by 10 minutes from timestamp
        vm.warp(end - 2 minutes);
        vm.prank(bidder1);
        auction.bid(lotId, h, recipient1, 110e6, 10e6, 250, end + 1 hours);
        uint64 extended1 = uint64(end - 2 minutes + 10 minutes);
        assertEq(auction.getLot(lotId).endTime, extended1);
        // lotHash stays immutable after extension
        assertEq(auction.getLot(lotId).lotHash, h);

        // Repeated extensions cap cleanly at hardEndTime = originalEndTime + 24 hours
        uint256 nextAmt = 115e6;
        address nextB = bidder2;
        uint64 curEnd = extended1;
        while (curEnd < hardEnd) {
            vm.warp(curEnd - 1);
            vm.prank(nextB);
            auction.bid(lotId, h, nextB == bidder1 ? recipient1 : recipient2, nextAmt, 10e6, 250, hardEnd + 1);
            curEnd = auction.getLot(lotId).endTime;
            nextAmt += 5e6;
            nextB = nextB == bidder1 ? bidder2 : bidder1;
        }
        assertEq(curEnd, hardEnd);

        // A late bid at hardEnd - 1 does not push endTime past hardEnd
        vm.warp(hardEnd - 1);
        vm.prank(nextB);
        auction.bid(lotId, h, recipient2, nextAmt, 10e6, 250, hardEnd + 1);
        assertEq(auction.getLot(lotId).endTime, hardEnd);

        // After hardEnd, permissionless settle succeeds
        vm.warp(hardEnd + 1);
        uint256 regBalBefore = token.balanceOf(address(registry));
        vm.prank(stranger);
        uint256 tokenId = auction.settle(lotId);

        assertEq(registry.ownerOf(tokenId), recipient2);
        assertEq(token.balanceOf(address(registry)), regBalBefore + nextAmt);
        assertEq(token.allowance(address(auction), address(registry)), 0);
        assertEq(token.balanceOf(address(auction)), 0);
        assertEq(auction.totalEscrowed(), 0);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("flagship"))), 0);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Settled));
    }

    // ------------------------------------------------------------------
    // 3. Failed inline payout (reverting & false-returning) -> claimRefund
    // ------------------------------------------------------------------

    function testInlinePayoutFailureRevertingERC20AndIndependentClaim() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("blacklisted");

        vm.warp(start);
        vm.prank(bidder1);
        auction.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);

        // Blacklist bidder1 so inline transfer reverts
        token.setBlacklisted(bidder1, true);

        vm.prank(bidder2);
        auction.bid(lotId, h, recipient2, 105e6, 10e6, 250, end);

        assertEq(auction.pendingRefunds(bidder1), 100e6);
        assertEq(auction.totalEscrowed(), 205e6);

        // Settle lot AND replace operator to prove claimRefund is independent of lot/operator/registry
        vm.warp(end + 1);
        auction.settle(lotId);
        vm.prank(tldController);
        registry.setNamespaceOperator(tldId, newOp, payee, 0, false);

        // Unblacklist? Not even needed when withdrawing to altTo, except MockUSDC checks msg.sender!
        // Here bidder1 is still blacklisted as recipient in MockUSDC; msg.sender is auction (not blacklisted),
        // so safeTransfer(altTo, 100e6) succeeds even while bidder1 remains blacklisted!
        vm.prank(bidder1);
        uint256 claimed = auction.claimRefund(altTo);
        assertEq(claimed, 100e6);
        assertEq(token.balanceOf(altTo), 100e6);
        assertEq(auction.pendingRefunds(bidder1), 0);
        assertEq(auction.totalEscrowed(), 0);

        // Second claim reverts NoRefundAvailable
        vm.prank(bidder1);
        vm.expectRevert(IAuction.NoRefundAvailable.selector);
        auction.claimRefund(altTo);
    }

    function testInlinePayoutFailureFalseReturningERC20AndClaim() public {
        MockFalseReturnToken fTok = new MockFalseReturnToken();
        address[] memory initialCheckers = new address[](1);
        initialCheckers[0] = checker1;
        SharedNameRegistryV5 fReg = new SharedNameRegistryV5(admin, address(fTok), treasury, initialCheckers, 1);
        SharedNameHighestBidAuctionV5 fAuc = new SharedNameHighestBidAuctionV5(fReg);

        bytes32 fNs = fReg.namespaceIdFor("falsetok");
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: fNs,
            controller: tldController,
            authorizationHash: keccak256("false-auth"),
            evidenceHash: keccak256("false-proof"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: fReg.checkerEpoch(),
            expectedRevision: 0
        });
        uint256[] memory keys = new uint256[](1);
        keys[0] = CHECKER1_KEY;
        bytes[] memory sigs = _signAttestation(fReg, att, keys);
        IShared.OpenConfig memory cfg = _defaultOpenConfig(fNs, op, payee, 1000, 8);
        cfg.enableScope = false;
        cfg.salesEnabled = true;
        vm.prank(tldController);
        fReg.openNamespace("falsetok", att, sigs, cfg);

        vm.startPrank(op);
        fReg.setSeller(fNs, address(fAuc), true);
        fReg.setPremiumPrices(fNs, _onePrem("silver", NFS, 10e6));
        fReg.setReservations(fNs, _oneStr("silver"), _oneAddr(address(fAuc)));
        vm.stopPrank();

        uint64 start = now_ + 10;
        uint64 end = start + 1 hours;
        vm.prank(op);
        uint256 lotId = fAuc.createLot(fNs, "silver", 1, 100e6, start, end, 10e6, 250);
        bytes32 h = fAuc.getLot(lotId).lotHash;

        fTok.mint(bidder1, 500e6);
        fTok.mint(bidder2, 500e6);
        vm.prank(bidder1);
        fTok.approve(address(fAuc), type(uint256).max);
        vm.prank(bidder2);
        fTok.approve(address(fAuc), type(uint256).max);

        vm.warp(start);
        vm.prank(bidder1);
        fAuc.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);

        fTok.setFailTransferTo(bidder1, true);
        vm.prank(bidder2);
        fAuc.bid(lotId, h, recipient2, 105e6, 10e6, 250, end);

        assertEq(fAuc.pendingRefunds(bidder1), 100e6);
        assertEq(fAuc.totalEscrowed(), 205e6);

        vm.prank(bidder1);
        uint256 claimed = fAuc.claimRefund(altTo);
        assertEq(claimed, 100e6);
        assertEq(fTok.balanceOf(altTo), 100e6);
        assertEq(fAuc.pendingRefunds(bidder1), 0);

        vm.prank(bidder1);
        vm.expectRevert(IAuction.NoRefundAvailable.selector);
        fAuc.claimRefund(altTo);
    }

    // ------------------------------------------------------------------
    // 4. Refused ERC-721 mint -> settleTo & post-window refundExpiredTo
    // ------------------------------------------------------------------

    function testRefusedERC721MintRecoveredViaSettleTo() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("refuse1");
        HbaRejectingReceiver bad = new HbaRejectingReceiver();

        vm.warp(start);
        vm.prank(bidder1);
        auction.bid(lotId, h, address(bad), 100e6, 10e6, 250, end);

        vm.warp(end + 1);
        vm.expectRevert();
        auction.settle(lotId);

        // Escrow remains intact
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Active));
        assertEq(auction.totalEscrowed(), 100e6);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("refuse1"))), lotId);

        // Non-winner cannot call settleTo
        vm.prank(bidder2);
        vm.expectRevert(IAuction.Unauthorized.selector);
        auction.settleTo(lotId, recipient1);

        // Winner redirects delivery via settleTo
        vm.prank(bidder1);
        uint256 tokenId = auction.settleTo(lotId, recipient1);
        assertEq(registry.ownerOf(tokenId), recipient1);
        assertEq(auction.totalEscrowed(), 0);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("refuse1"))), 0);
    }

    function testRefusedERC721MintUnfixedRecoveredViaRefundExpiredTo() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("refuse2");
        HbaRejectingReceiver bad = new HbaRejectingReceiver();

        vm.warp(start);
        vm.prank(bidder1);
        auction.bid(lotId, h, address(bad), 100e6, 10e6, 250, end);

        // Past 7-day settlement window, winner recovers 100% without calling V5
        vm.warp(end + 7 days + 1);
        vm.expectCall(address(registry), bytes(""), 0);
        vm.prank(bidder1);
        uint256 refunded = auction.refundExpiredTo(lotId, altTo);

        assertEq(refunded, 100e6);
        assertEq(token.balanceOf(altTo), 100e6);
        assertEq(auction.totalEscrowed(), 0);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("refuse2"))), 0);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Refunded));
    }

    // ------------------------------------------------------------------
    // 5. Switchable failures during 7-day window & post-window refund
    // ------------------------------------------------------------------

    function testSwitchableFailuresHoldEscrowUntilTimeout() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("switchable");

        vm.warp(start);
        vm.prank(bidder1);
        auction.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);

        vm.warp(end + 1);

        // 1. salesEnabled = false
        vm.prank(op);
        registry.setSalesEnabled(tldId, false);
        vm.expectRevert(IAuction.SalesDisabled.selector);
        auction.settle(lotId);
        vm.prank(op);
        registry.setSalesEnabled(tldId, true);

        // 2. seller revoked
        vm.prank(op);
        registry.setSeller(tldId, address(auction), false);
        vm.expectRevert(IAuction.SellerNotApproved.selector);
        auction.settle(lotId);
        vm.prank(op);
        registry.setSeller(tldId, address(auction), true);

        // 3. renewal raised above winner cap
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("switchable", NFS, 11e6));
        vm.expectRevert(IAuction.CapExceeded.selector);
        auction.settle(lotId);
        vm.prank(op);
        registry.setPremiumPrices(tldId, _onePrem("switchable", NFS, 10e6));

        // 4. royalty raised above winner cap
        vm.prank(op);
        registry.setRoyaltyBps(tldId, 300);
        vm.expectRevert(IAuction.CapExceeded.selector);
        auction.settle(lotId);
        vm.prank(op);
        registry.setRoyaltyBps(tldId, 250);

        // 5. issuanceEnabled = false (switchable authority pause by controller)
        vm.prank(tldController);
        registry.setNamespaceIssuance(tldId, false);
        vm.expectRevert(IAuction.AuthorityUnavailable.selector);
        auction.settle(lotId);

        // Escrow still intact and cannot be refunded before end + 7 days
        assertEq(auction.totalEscrowed(), 100e6);
        vm.expectRevert(IAuction.AuctionWindow.selector);
        auction.refundExpired(lotId);

        // At end + 7 days + 1, settle reverts SettlementWindowExpired and refundExpired returns 100% without V5
        vm.warp(end + 7 days + 1);
        vm.expectRevert(abi.encodeWithSelector(IAuction.SettlementWindowExpired.selector, end + 7 days));
        auction.settle(lotId);

        uint256 b1Before = token.balanceOf(bidder1);
        vm.expectCall(address(registry), bytes(""), 0);
        vm.prank(stranger);
        auction.refundExpired(lotId);
        assertEq(token.balanceOf(bidder1), b1Before + 100e6);
        assertEq(auction.totalEscrowed(), 0);
    }

    // ------------------------------------------------------------------
    // 6. Permanent invalidation vs switchable states on refundInvalidated
    // ------------------------------------------------------------------

    function testRefundInvalidatedRebindGenerationAndSuccessor() public {
        // Case A: Switchable states MUST revert LotNotInvalidated
        (uint256 lot1, bytes32 h1, uint64 s1, uint64 e1) = _createDefaultLot("inv1");
        vm.warp(s1);
        vm.prank(bidder1);
        auction.bid(lot1, h1, recipient1, 100e6, 10e6, 250, e1);

        vm.prank(op);
        registry.setSalesEnabled(tldId, false);
        vm.expectRevert(IAuction.LotNotInvalidated.selector);
        auction.refundInvalidated(lot1);
        vm.prank(op);
        registry.setSalesEnabled(tldId, true);

        vm.prank(tldController);
        registry.setNamespaceIssuance(tldId, false);
        vm.expectRevert(IAuction.LotNotInvalidated.selector);
        auction.refundInvalidated(lot1);
        vm.prank(tldController);
        registry.setNamespaceIssuance(tldId, true);

        vm.prank(op);
        registry.setSeller(tldId, address(auction), false);
        vm.expectRevert(IAuction.LotNotInvalidated.selector);
        auction.refundInvalidated(lot1);
        vm.prank(op);
        registry.setSeller(tldId, address(auction), true);

        // Case B: Generation change (operator clears reservation & gifts name) -> immediate refundInvalidated
        vm.startPrank(op);
        registry.setReservations(tldId, _oneStr("inv1"), _oneAddr(address(0)));
        registry.gift(tldId, "inv1", stranger);
        vm.stopPrank();

        uint256 b1Before = token.balanceOf(bidder1);
        vm.prank(stranger);
        auction.refundInvalidated(lot1);
        assertEq(token.balanceOf(bidder1), b1Before + 100e6);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("inv1"))), 0);
        assertEq(uint8(auction.getLot(lot1).status), uint8(IAuction.LotStatus.Refunded));

        // Case C: Rebind -> immediate refundInvalidated before endTime
        (uint256 lot2, bytes32 h2, uint64 s2, uint64 e2) = _createDefaultLot("inv2");
        vm.warp(s2);
        vm.prank(bidder2);
        auction.bid(lot2, h2, recipient2, 100e6, 10e6, 250, e2);

        _rebindTld(newController, newOp, payee);
        uint256 b2Before = token.balanceOf(bidder2);
        auction.refundInvalidated(lot2);
        assertEq(token.balanceOf(bidder2), b2Before + 100e6);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("inv2"))), 0);

        // Case D: Active successor -> immediate refundInvalidated
        vm.prank(newController);
        registry.setNamespaceIssuance(tldId, true);
        vm.startPrank(newOp);
        registry.setSeller(tldId, address(auction), true);
        registry.setSalesEnabled(tldId, true);
        registry.setPremiumPrices(tldId, _onePrem("inv3", NFS, 10e6));
        registry.setReservations(tldId, _oneStr("inv3"), _oneAddr(address(auction)));
        uint64 s3 = uint64(vm.getBlockTimestamp() + 10);
        uint64 e3 = s3 + 10 days;
        uint256 lot3 = auction.createLot(tldId, "inv3", 1, 100e6, s3, e3, 10e6, 250);
        vm.stopPrank();
        bytes32 h3 = auction.getLot(lot3).lotHash;

        vm.warp(s3);
        vm.prank(bidder3);
        auction.bid(lot3, h3, recipient1, 100e6, 10e6, 250, e3);

        MockSuccessorV5 succ = new MockSuccessorV5(address(registry));
        vm.prank(newController);
        registry.proposeSuccessor(tldId, address(succ));
        vm.warp(vm.getBlockTimestamp() + 7 days + 1);
        vm.prank(newController);
        registry.activateSuccessor(tldId);

        uint256 b3Before = token.balanceOf(bidder3);
        auction.refundInvalidated(lot3);
        assertEq(token.balanceOf(bidder3), b3Before + 100e6);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("inv3"))), 0);
    }

    // ------------------------------------------------------------------
    // 7. Exact settlement / refund boundary
    // ------------------------------------------------------------------

    function testExactSettlementRefundBoundary() public {
        (uint256 lot1, bytes32 h1, uint64 s1, uint64 e1) = _createDefaultLot("bound1");
        (uint256 lot2, bytes32 h2,, uint64 e2) = _createDefaultLot("bound2");

        vm.warp(s1);
        vm.prank(bidder1);
        auction.bid(lot1, h1, recipient1, 100e6, 10e6, 250, e1);
        vm.prank(bidder2);
        auction.bid(lot2, h2, recipient2, 100e6, 10e6, 250, e2);

        // At exact endTime + 7 days: refundExpired reverts, settle succeeds
        vm.warp(e1 + 7 days);
        vm.expectRevert(IAuction.AuctionWindow.selector);
        auction.refundExpired(lot1);
        vm.prank(bidder1);
        vm.expectRevert(IAuction.AuctionWindow.selector);
        auction.refundExpiredTo(lot1, altTo);

        uint256 tokenId = auction.settle(lot1);
        assertEq(registry.ownerOf(tokenId), recipient1);

        // At exact endTime + 7 days + 1: settle & settleTo revert SettlementWindowExpired, refundExpiredTo succeeds
        vm.warp(e2 + 7 days + 1);
        vm.expectRevert(abi.encodeWithSelector(IAuction.SettlementWindowExpired.selector, e2 + 7 days));
        auction.settle(lot2);
        vm.prank(bidder2);
        vm.expectRevert(abi.encodeWithSelector(IAuction.SettlementWindowExpired.selector, e2 + 7 days));
        auction.settleTo(lot2, recipient2);

        vm.prank(bidder2);
        uint256 out = auction.refundExpiredTo(lot2, altTo);
        assertEq(out, 100e6);
        assertEq(token.balanceOf(altTo), 100e6);
    }

    // ------------------------------------------------------------------
    // 8. Guards, rollback hash, empty close, reentry, fee-on-transfer
    // ------------------------------------------------------------------

    function testGuardsCancelExpireRollbackAndRepeatedActions() public {
        (uint256 lot1, bytes32 h1, uint64 s1, uint64 e1) = _createDefaultLot("guard1");

        // Wrong expectedLotHash reverts LotMismatch on bid & cancelLot
        bytes32 wrongHash = keccak256("wrong");
        vm.warp(s1);
        vm.prank(bidder1);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, h1, wrongHash));
        auction.bid(lot1, wrongHash, recipient1, 100e6, 10e6, 250, e1);

        vm.prank(op);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, h1, wrongHash));
        auction.cancelLot(lot1, wrongHash);

        // Place first bid -> self-outbid reverts AlreadyHighestBidder; cancelLot reverts BidsAlreadyPlaced
        vm.prank(bidder1);
        auction.bid(lot1, h1, recipient1, 100e6, 10e6, 250, e1);

        vm.prank(bidder1);
        vm.expectRevert(IAuction.AlreadyHighestBidder.selector);
        auction.bid(lot1, h1, recipient1, 110e6, 10e6, 250, e1);

        vm.prank(op);
        vm.expectRevert(IAuction.BidsAlreadyPlaced.selector);
        auction.cancelLot(lot1, h1);

        // Settle then repeated settle / refundExpired / refundInvalidated all revert LotNotActive
        vm.warp(e1 + 1);
        auction.settle(lot1);

        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.settle(lot1);
        vm.warp(e1 + 7 days + 1);
        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.refundExpired(lot1);
        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.refundInvalidated(lot1);

        // Empty lot: operator can cancelLot before bid
        (uint256 lot2, bytes32 h2,,) = _createDefaultLot("guard2");
        vm.prank(op);
        auction.cancelLot(lot2, h2);
        assertEq(uint8(auction.getLot(lot2).status), uint8(IAuction.LotStatus.Cancelled));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("guard2"))), 0);

        // Empty ended lot: anyone can expireLot
        (uint256 lot3,,, uint64 e3) = _createDefaultLot("guard3");
        vm.expectRevert(IAuction.AuctionWindow.selector);
        auction.expireLot(lot3);
        vm.warp(e3 + 1);
        vm.prank(stranger);
        auction.expireLot(lot3);
        assertEq(uint8(auction.getLot(lot3).status), uint8(IAuction.LotStatus.Cancelled));
        assertEq(auction.activeLotId(tldId, keccak256(bytes("guard3"))), 0);
    }

    function testReentryBlockedDuringOnERC721Received() public {
        (uint256 lot1, bytes32 h1, uint64 s1, uint64 e1) = _createDefaultLot("reenter1");
        (uint256 lot2, bytes32 h2,, uint64 e2) = _createDefaultLot("reenter2");
        HbaReenteringReceiver recv = new HbaReenteringReceiver(auction);
        recv.configure(lot1, lot2, h2, e2);

        vm.warp(s1);
        vm.prank(bidder1);
        auction.bid(lot1, h1, address(recv), 100e6, 10e6, 250, e1);

        vm.warp(e1 + 1);
        auction.settle(lot1);

        assertTrue(recv.callbackRan());
        bytes memory reent = abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        assertEq(recv.settleErr(), reent);
        assertEq(recv.settleToErr(), reent);
        assertEq(recv.bidErr(), reent);
        assertEq(recv.claimErr(), reent);
        assertEq(recv.refundInvErr(), reent);
        assertEq(recv.refundExpErr(), reent);
        assertEq(recv.refundExpToErr(), reent);
    }

    function testFeeOnTransferTokenRejected() public {
        MockFeeOnTransferToken feeTok = new MockFeeOnTransferToken();
        address[] memory initialCheckers = new address[](1);
        initialCheckers[0] = checker1;
        SharedNameRegistryV5 feeReg = new SharedNameRegistryV5(admin, address(feeTok), treasury, initialCheckers, 1);
        SharedNameHighestBidAuctionV5 feeAuc = new SharedNameHighestBidAuctionV5(feeReg);

        bytes32 fNs = feeReg.namespaceIdFor("feetok");
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: fNs,
            controller: tldController,
            authorizationHash: keccak256("fee-auth"),
            evidenceHash: keccak256("fee-proof"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: feeReg.checkerEpoch(),
            expectedRevision: 0
        });
        uint256[] memory keys = new uint256[](1);
        keys[0] = CHECKER1_KEY;
        bytes[] memory sigs = _signAttestation(feeReg, att, keys);
        IShared.OpenConfig memory cfg = _defaultOpenConfig(fNs, op, payee, 1000, 8);
        cfg.enableScope = false;
        cfg.salesEnabled = true;
        vm.prank(tldController);
        feeReg.openNamespace("feetok", att, sigs, cfg);

        vm.startPrank(op);
        feeReg.setSeller(fNs, address(feeAuc), true);
        feeReg.setPremiumPrices(fNs, _onePrem("feeitem", NFS, 10e6));
        feeReg.setReservations(fNs, _oneStr("feeitem"), _oneAddr(address(feeAuc)));
        vm.stopPrank();

        uint64 start = now_ + 10;
        uint64 end = start + 1 hours;
        vm.prank(op);
        uint256 lotId = feeAuc.createLot(fNs, "feeitem", 1, 100e6, start, end, 10e6, 250);
        bytes32 h = feeAuc.getLot(lotId).lotHash;

        feeTok.mint(bidder1, 500e6);
        vm.prank(bidder1);
        feeTok.approve(address(feeAuc), type(uint256).max);

        vm.warp(start);
        vm.prank(bidder1);
        vm.expectRevert(IAuction.UnexpectedDeposit.selector);
        feeAuc.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);
    }

    // ------------------------------------------------------------------
    // 9. Round 1 polish regression tests (pushExactRefund, gas, pause, rollback)
    // ------------------------------------------------------------------

    function _deployQuirkyStack(string memory tld)
        internal
        returns (MockQuirkyReturnToken qTok, SharedNameRegistryV5 qReg, SharedNameHighestBidAuctionV5 qAuc, bytes32 qNs)
    {
        qTok = new MockQuirkyReturnToken();
        address[] memory initialCheckers = new address[](1);
        initialCheckers[0] = checker1;
        qReg = new SharedNameRegistryV5(admin, address(qTok), treasury, initialCheckers, 1);
        qAuc = new SharedNameHighestBidAuctionV5(qReg);

        qNs = qReg.namespaceIdFor(tld);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: qNs,
            controller: tldController,
            authorizationHash: keccak256(abi.encode("quirky-auth", tld)),
            evidenceHash: keccak256(abi.encode("quirky-proof", tld)),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: qReg.checkerEpoch(),
            expectedRevision: 0
        });
        uint256[] memory keys = new uint256[](1);
        keys[0] = CHECKER1_KEY;
        bytes[] memory sigs = _signAttestation(qReg, att, keys);
        IShared.OpenConfig memory cfg = _defaultOpenConfig(qNs, op, payee, 1000, 8);
        cfg.enableScope = false;
        cfg.salesEnabled = true;
        vm.prank(tldController);
        qReg.openNamespace(tld, att, sigs, cfg);

        vm.prank(op);
        qReg.setSeller(qNs, address(qAuc), true);

        qTok.mint(bidder1, 10_000e6);
        qTok.mint(bidder2, 10_000e6);
        qTok.mint(bidder3, 10_000e6);
        vm.prank(bidder1);
        qTok.approve(address(qAuc), type(uint256).max);
        vm.prank(bidder2);
        qTok.approve(address(qAuc), type(uint256).max);
        vm.prank(bidder3);
        qTok.approve(address(qAuc), type(uint256).max);
    }

    function _createQuirkyLot(
        SharedNameRegistryV5 qReg,
        SharedNameHighestBidAuctionV5 qAuc,
        bytes32 qNs,
        string memory lbl
    ) internal returns (uint256 lotId, bytes32 h, uint64 start, uint64 end) {
        vm.startPrank(op);
        qReg.setPremiumPrices(qNs, _onePrem(lbl, NFS, 10e6));
        qReg.setReservations(qNs, _oneStr(lbl), _oneAddr(address(qAuc)));
        start = uint64(vm.getBlockTimestamp() + 10);
        end = start + 1 hours;
        lotId = qAuc.createLot(qNs, lbl, 1, 100e6, start, end, 10e6, 250);
        vm.stopPrank();
        h = qAuc.getLot(lotId).lotHash;
    }

    function testBadReturnAfterDebitAndEmptyReturnAcrossAllRefundPaths() public {
        (MockQuirkyReturnToken qTok, SharedNameRegistryV5 qReg, SharedNameHighestBidAuctionV5 qAuc, bytes32 qNs) =
            _deployQuirkyStack("quirk");

        // Direct external call to pushExactRefund reverts Unauthorized
        vm.prank(stranger);
        vm.expectRevert(IAuction.Unauthorized.selector);
        qAuc.pushExactRefund(stranger, 1);

        // Path 1: replacement bid — malformed uint256(2), false, short hex"01" after debit + empty return
        (uint256 lot1, bytes32 h1, uint64 s1, uint64 e1) = _createQuirkyLot(qReg, qAuc, qNs, "qbid");
        vm.warp(s1);

        // bidder1 bids 100; mode 1 = debit + return uint256(2)
        vm.prank(bidder1);
        qAuc.bid(lot1, h1, recipient1, 100e6, 10e6, 250, e1);
        qTok.setMode(bidder1, 1);
        vm.prank(bidder2);
        qAuc.bid(lot1, h1, recipient2, 105e6, 10e6, 250, e1);
        // Debit was rolled back: auction holds 100 + 105 = 205, bidder1 has 100 credit
        assertEq(qTok.balanceOf(address(qAuc)), 205e6);
        assertEq(qAuc.totalEscrowed(), 205e6);
        assertEq(qAuc.pendingRefunds(bidder1), 100e6);

        // bidder2 mode 2 = debit + return false; bidder3 outbids -> debit rolled back & credit preserved
        qTok.setMode(bidder2, 2);
        vm.prank(bidder3);
        qAuc.bid(lot1, h1, recipient1, 110e6, 10e6, 250, e1);
        assertEq(qTok.balanceOf(address(qAuc)), 315e6);
        assertEq(qAuc.totalEscrowed(), 315e6);
        assertEq(qAuc.pendingRefunds(bidder2), 105e6);

        // bidder3 mode 3 = debit + return hex"01"; bidder1 (who already has 100 credit!) outbids
        qTok.setMode(bidder3, 3);
        vm.prank(bidder1);
        qAuc.bid(lot1, h1, recipient1, 115e6, 10e6, 250, e1);
        assertEq(qTok.balanceOf(address(qAuc)), 430e6);
        assertEq(qAuc.totalEscrowed(), 430e6);
        assertEq(qAuc.pendingRefunds(bidder3), 110e6);

        // Empty return (ret.length == 0) with exact debit succeeds inline (RefundPaid) even with existing credit!
        uint256 b1BalBefore = qTok.balanceOf(bidder1);
        qTok.setMode(bidder1, 4);
        vm.prank(bidder2);
        qAuc.bid(lot1, h1, recipient2, 120e6, 10e6, 250, e1);
        assertEq(qTok.balanceOf(bidder1), b1BalBefore + 115e6);
        assertEq(qAuc.pendingRefunds(bidder1), 100e6); // prior credit untouched
        assertEq(qTok.balanceOf(address(qAuc)), qAuc.totalEscrowed());

        // Path 2: refundInvalidated with bad return after debit (mode 1) + pre-existing credit on bidder1
        (uint256 lot2, bytes32 h2, uint64 s2, uint64 e2) = _createQuirkyLot(qReg, qAuc, qNs, "qinv");
        vm.warp(s2);
        vm.prank(bidder1);
        qAuc.bid(lot2, h2, recipient1, 100e6, 10e6, 250, e2);
        qTok.setMode(bidder1, 1);
        vm.startPrank(op);
        qReg.setReservations(qNs, _oneStr("qinv"), _oneAddr(address(0)));
        qReg.gift(qNs, "qinv", stranger);
        vm.stopPrank();
        qAuc.refundInvalidated(lot2);
        assertEq(qAuc.pendingRefunds(bidder1), 200e6); // 100 prior + 100 from lot2
        assertEq(qTok.balanceOf(address(qAuc)), qAuc.totalEscrowed());

        // Path 3: refundExpired with short return after debit (mode 3) on bidder2 (who already has 105 credit)
        vm.warp(e1 + 7 days + 1);
        qTok.setMode(bidder2, 3);
        qAuc.refundExpired(lot1);
        assertEq(qAuc.pendingRefunds(bidder2), 225e6); // 105 prior + 120 from lot1
        assertEq(qTok.balanceOf(address(qAuc)), qAuc.totalEscrowed());

        // Independent claimRefund(altTo) succeeds exactly once for each credited bidder; second reverts
        vm.prank(bidder1);
        assertEq(qAuc.claimRefund(altTo), 200e6);
        vm.prank(bidder1);
        vm.expectRevert(IAuction.NoRefundAvailable.selector);
        qAuc.claimRefund(altTo);

        vm.prank(bidder2);
        assertEq(qAuc.claimRefund(altTo), 225e6);
        vm.prank(bidder2);
        vm.expectRevert(IAuction.NoRefundAvailable.selector);
        qAuc.claimRefund(altTo);

        vm.prank(bidder3);
        assertEq(qAuc.claimRefund(altTo), 110e6);
        assertEq(qTok.balanceOf(altTo), 535e6);
        assertEq(qAuc.totalEscrowed(), 0);
        assertEq(qTok.balanceOf(address(qAuc)), 0);
    }

    function testGasBudget200kSucceedsInlineAndOver300kCredits() public {
        (MockQuirkyReturnToken qTok, SharedNameRegistryV5 qReg, SharedNameHighestBidAuctionV5 qAuc, bytes32 qNs) =
            _deployQuirkyStack("gasbud");

        // ~200,000 gas transfer succeeds inline on bid, refundInvalidated, and refundExpired
        {
            (uint256 lot1, bytes32 h1, uint64 s1, uint64 e1) = _createQuirkyLot(qReg, qAuc, qNs, "gas1");
            vm.warp(s1);
            vm.prank(bidder1);
            qAuc.bid(lot1, h1, recipient1, 100e6, 10e6, 250, e1);

            qTok.setBurnGas(bidder1, 200_000);
            uint256 b1Before = qTok.balanceOf(bidder1);
            vm.prank(bidder2);
            qAuc.bid(lot1, h1, recipient2, 105e6, 10e6, 250, e1);
            assertEq(qTok.balanceOf(bidder1), b1Before + 100e6);
            assertEq(qAuc.pendingRefunds(bidder1), 0);

            // refundExpired with ~200,000 gas succeeds inline
            qTok.setBurnGas(bidder2, 200_000);
            uint256 b2Before = qTok.balanceOf(bidder2);
            vm.warp(e1 + 7 days + 1);
            qAuc.refundExpired(lot1);
            assertEq(qTok.balanceOf(bidder2), b2Before + 105e6);
            assertEq(qAuc.pendingRefunds(bidder2), 0);
        }

        // refundInvalidated with ~200,000 gas succeeds inline
        {
            (uint256 lot2, bytes32 h2, uint64 s2, uint64 e2) = _createQuirkyLot(qReg, qAuc, qNs, "gas2");
            vm.warp(s2);
            vm.prank(bidder1);
            qAuc.bid(lot2, h2, recipient1, 100e6, 10e6, 250, e2);
            vm.startPrank(op);
            qReg.setReservations(qNs, _oneStr("gas2"), _oneAddr(address(0)));
            qReg.gift(qNs, "gas2", stranger);
            vm.stopPrank();
            uint256 b1Before = qTok.balanceOf(bidder1);
            qAuc.refundInvalidated(lot2);
            assertEq(qTok.balanceOf(bidder1), b1Before + 100e6);
            assertEq(qAuc.pendingRefunds(bidder1), 0);
        }

        // >300,000 gas in transfer rolls back only helper and preserves one backed credit, claimable once
        {
            (uint256 lot3, bytes32 h3, uint64 s3, uint64 e3) = _createQuirkyLot(qReg, qAuc, qNs, "gas3");
            vm.warp(s3);
            vm.prank(bidder1);
            qAuc.bid(lot3, h3, recipient1, 100e6, 10e6, 250, e3);
            qTok.setBurnGas(bidder1, 310_000);
            vm.prank(bidder2);
            qAuc.bid(lot3, h3, recipient2, 105e6, 10e6, 250, e3);
            assertEq(qAuc.pendingRefunds(bidder1), 100e6);
            assertEq(qTok.balanceOf(address(qAuc)), 205e6);
            assertEq(qAuc.totalEscrowed(), 205e6);
        }

        vm.prank(bidder1);
        assertEq(qAuc.claimRefund(altTo), 100e6);
        vm.prank(bidder1);
        vm.expectRevert(IAuction.NoRefundAvailable.selector);
        qAuc.claimRefund(altTo);
    }

    function testUnderfundedOuterCallRevertsInsufficientRefundGas() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("lowgas");
        vm.warp(start);
        vm.prank(bidder1);
        auction.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);

        // Outbid with < 420,000 gas remaining at refund dispatch reverts InsufficientRefundGas
        vm.prank(bidder2);
        vm.expectRevert(SharedNameHighestBidAuctionV5.InsufficientRefundGas.selector);
        auction.bid{gas: 400_000}(lotId, h, recipient2, 105e6, 10e6, 250, end);

        // refundExpired with < 420,000 gas reverts InsufficientRefundGas
        vm.warp(end + 7 days + 1);
        vm.expectRevert(SharedNameHighestBidAuctionV5.InsufficientRefundGas.selector);
        auction.refundExpired{gas: 300_000}(lotId);
    }

    function testRealCheckerPauseInvalidatesImmediatelyWhileSwitchableIssuanceAndRefreshDoNot() public {
        (uint256 lotId, bytes32 h, uint64 start, uint64 end) = _createDefaultLot("pausedlot");
        vm.warp(start);
        vm.prank(bidder1);
        auction.bid(lotId, h, recipient1, 100e6, 10e6, 250, end);

        // Negative controls: routine refresh and switchable issuance pause do NOT open refundInvalidated
        _refresh(tldId, uint64(vm.getBlockTimestamp() + 30 days));
        vm.expectRevert(IAuction.LotNotInvalidated.selector);
        auction.refundInvalidated(lotId);

        vm.prank(tldController);
        registry.setNamespaceIssuance(tldId, false);
        vm.expectRevert(IAuction.LotNotInvalidated.selector);
        auction.refundInvalidated(lotId);
        vm.prank(tldController);
        registry.setNamespaceIssuance(tldId, true);

        // Real checker pauseNamespace increments bindingRevision irreversibly -> immediate refundInvalidated before end
        _pauseTld();
        assertLt(vm.getBlockTimestamp(), end);
        uint256 b1Before = token.balanceOf(bidder1);
        vm.prank(stranger);
        auction.refundInvalidated(lotId);

        assertEq(token.balanceOf(bidder1), b1Before + 100e6);
        assertEq(auction.activeLotId(tldId, keccak256(bytes("pausedlot"))), 0);
        assertEq(uint8(auction.getLot(lotId).status), uint8(IAuction.LotStatus.Refunded));
        assertEq(auction.totalEscrowed(), 0);

        // Second refundInvalidated reverts LotNotActive
        vm.expectRevert(IAuction.LotNotActive.selector);
        auction.refundInvalidated(lotId);
    }

    function testSnapshotRollbackIdReuseRejectedByExpectedLotHash() public {
        uint256 snap = vm.snapshotState();
        (uint256 lotIdA, bytes32 hashA, uint64 startA, uint64 endA) = _createDefaultLot("snapa");

        // Simulate chain rollback and ID reuse for a different label
        vm.revertToState(snap);
        (uint256 lotIdB, bytes32 hashB, uint64 startB, uint64 endB) = _createDefaultLot("snapb");
        assertEq(lotIdA, lotIdB);
        assertTrue(hashA != hashB);

        vm.warp(startB);
        vm.prank(bidder1);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashB, hashA));
        auction.bid(lotIdB, hashA, recipient1, 100e6, 10e6, 250, endB);

        vm.prank(op);
        vm.expectRevert(abi.encodeWithSelector(IAuction.LotMismatch.selector, hashB, hashA));
        auction.cancelLot(lotIdB, hashA);
        assertEq(startA, startB);
        assertEq(endA, endB);
    }
}

// ----------------------------------------------------------------------
// Conservation invariant fuzz test across concurrent lots
// ----------------------------------------------------------------------

contract HighestBidAuctionHandler is Test {
    uint256 internal constant NFS = type(uint256).max;

    SharedNameRegistryV5 public immutable registry;
    SharedNameHighestBidAuctionV5 public immutable auction;
    MockFalseReturnToken public immutable token;
    bytes32 public immutable tldId;
    address public immutable op;

    address[4] public bidders;
    string[5] public labels = ["lot0", "lot1", "lot2", "lot3", "lot4"];
    uint256[] public createdLots;

    constructor(
        SharedNameRegistryV5 registry_,
        SharedNameHighestBidAuctionV5 auction_,
        MockFalseReturnToken token_,
        bytes32 tldId_,
        address op_
    ) {
        registry = registry_;
        auction = auction_;
        token = token_;
        tldId = tldId_;
        op = op_;

        bidders[0] = makeAddr("inv-bidder-0");
        bidders[1] = makeAddr("inv-bidder-1");
        bidders[2] = makeAddr("inv-bidder-2");
        bidders[3] = makeAddr("inv-bidder-3"); // failed-push bidder
        token.setFailTransferTo(bidders[3], true);

        for (uint256 i; i < 4; ++i) {
            token.mint(bidders[i], 10_000_000e6);
            vm.prank(bidders[i]);
            token.approve(address(auction), type(uint256).max);
        }
    }

    function createLot(uint256 labelIdx, uint256 startPriceSeed) external {
        string memory lbl = labels[labelIdx % labels.length];
        if (auction.activeLotId(tldId, keccak256(bytes(lbl))) != 0) return;
        if (!registry.available(tldId, lbl)) return;

        IShared.LabelPrice[] memory lp = new IShared.LabelPrice[](1);
        lp[0] = IShared.LabelPrice(lbl, NFS, 10e6);
        string[] memory ls = new string[](1);
        ls[0] = lbl;
        address[] memory cs = new address[](1);
        cs[0] = address(auction);

        vm.startPrank(op);
        registry.setPremiumPrices(tldId, lp);
        registry.setReservations(tldId, ls, cs);
        uint64 now_ = uint64(vm.getBlockTimestamp());
        uint256 startPrice = bound(startPriceSeed, 10e6, 500e6);
        try auction.createLot(tldId, lbl, 1, startPrice, now_, now_ + 1 hours, 10e6, 250) returns (uint256 id) {
            createdLots.push(id);
        } catch {}
        vm.stopPrank();
    }

    function bid(uint256 lotSeed, uint256 bidderSeed, uint256 bumpSeed) external {
        if (createdLots.length == 0) return;
        uint256 lotId = createdLots[lotSeed % createdLots.length];
        IAuction.Lot memory lot = auction.getLot(lotId);
        if (lot.status != IAuction.LotStatus.Active) return;

        address b = bidders[bidderSeed % 4];
        if (b == lot.highestBidder) b = bidders[(bidderSeed + 1) % 4];
        uint256 minBid = lot.bidCount == 0 ? lot.startPrice : lot.highestBid + auction.minBidIncrement();
        uint256 amount = minBid + bound(bumpSeed, 0, 20e6);

        vm.prank(b);
        try auction.bid(lotId, lot.lotHash, b, amount, 10e6, 250, vm.getBlockTimestamp() + 1 hours) {} catch {}
    }

    function claimRefund(uint256 bidderSeed) external {
        address b = bidders[bidderSeed % 4];
        if (auction.pendingRefunds(b) == 0) return;
        address alt = makeAddr("inv-alt-recipient");
        vm.prank(b);
        try auction.claimRefund(alt) {} catch {}
    }

    function cancelLot(uint256 lotSeed) external {
        if (createdLots.length == 0) return;
        uint256 lotId = createdLots[lotSeed % createdLots.length];
        IAuction.Lot memory lot = auction.getLot(lotId);
        vm.prank(op);
        try auction.cancelLot(lotId, lot.lotHash) {} catch {}
    }

    function expireLot(uint256 lotSeed) external {
        if (createdLots.length == 0) return;
        uint256 lotId = createdLots[lotSeed % createdLots.length];
        try auction.expireLot(lotId) {} catch {}
    }

    function settle(uint256 lotSeed) external {
        if (createdLots.length == 0) return;
        uint256 lotId = createdLots[lotSeed % createdLots.length];
        try auction.settle(lotId) {} catch {}
    }

    function refundExpired(uint256 lotSeed, bool toWinnerAlt) external {
        if (createdLots.length == 0) return;
        uint256 lotId = createdLots[lotSeed % createdLots.length];
        if (toWinnerAlt) {
            IAuction.Lot memory lot = auction.getLot(lotId);
            vm.prank(lot.highestBidder);
            try auction.refundExpiredTo(lotId, makeAddr("inv-expired-alt")) {} catch {}
        } else {
            try auction.refundExpired(lotId) {} catch {}
        }
    }

    function warp(uint256 deltaSeed) external {
        uint64 delta = uint64(bound(deltaSeed, 1, 2 days));
        uint64 nextTs = uint64(vm.getBlockTimestamp()) + delta;
        if (nextTs < registry.authority(tldId).validUntil - 1 days) {
            vm.warp(nextTs);
        }
    }

    function createdLotCount() external view returns (uint256) {
        return createdLots.length;
    }

    function bidderAt(uint256 i) external view returns (address) {
        return bidders[i];
    }
}

contract SharedNameHighestBidAuctionV5InvariantTest is SharedNameRegistryV5TestBase {
    MockFalseReturnToken internal invToken;
    SharedNameRegistryV5 internal invReg;
    SharedNameHighestBidAuctionV5 internal invAuction;
    HighestBidAuctionHandler internal handler;

    function setUp() public override {
        super.setUp();
        invToken = new MockFalseReturnToken();
        address[] memory initialCheckers = new address[](1);
        initialCheckers[0] = checker1;
        invReg = new SharedNameRegistryV5(admin, address(invToken), treasury, initialCheckers, 1);
        invAuction = new SharedNameHighestBidAuctionV5(invReg);

        address invOp = makeAddr("inv-op");
        address invPayee = makeAddr("inv-payee");
        bytes32 invNs = invReg.namespaceIdFor("invhba");
        uint64 now_ = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory att = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: invNs,
            controller: tldController,
            authorizationHash: keccak256("inv-auth"),
            evidenceHash: keccak256("inv-proof"),
            observedAt: now_,
            validUntil: now_ + 30 days,
            submitBy: now_ + 600,
            checkerEpoch: invReg.checkerEpoch(),
            expectedRevision: 0
        });
        uint256[] memory keys = new uint256[](1);
        keys[0] = CHECKER1_KEY;
        bytes[] memory sigs = _signAttestation(invReg, att, keys);
        IShared.OpenConfig memory cfg = _defaultOpenConfig(invNs, invOp, invPayee, 1000, 8);
        cfg.enableScope = false;
        cfg.salesEnabled = true;
        vm.prank(tldController);
        invReg.openNamespace("invhba", att, sigs, cfg);

        vm.prank(invOp);
        invReg.setSeller(invNs, address(invAuction), true);

        handler = new HighestBidAuctionHandler(invReg, invAuction, invToken, invNs, invOp);
        targetContract(address(handler));
    }

    function invariantEscrowConservation() public view {
        uint256 activeSum;
        uint256 count = handler.createdLotCount();
        for (uint256 i; i < count; ++i) {
            uint256 lotId = handler.createdLots(i);
            IAuction.Lot memory lot = invAuction.getLot(lotId);
            if (lot.status == IAuction.LotStatus.Active) {
                activeSum += lot.highestBid;
            }
        }

        uint256 refundSum;
        for (uint256 i; i < 4; ++i) {
            refundSum += invAuction.pendingRefunds(handler.bidderAt(i));
        }

        uint256 expected = activeSum + refundSum;
        assertEq(invAuction.totalEscrowed(), expected);
        assertGe(invToken.balanceOf(address(invAuction)), expected);
        assertEq(invToken.allowance(address(invAuction), address(invReg)), 0);
    }
}
