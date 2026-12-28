// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;
// Random use of version 5 against my own books, kept from the written rules and not from the code: who may do what, what it
// costs, who is owed what, who holds which name. Every single answer and every balance has to agree.
import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {SharedNameRegistryV5 as Reg} from "../../../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as I} from "../../../src/interfaces/ISharedNameRegistryV5.sol";
import {MockUSDC} from "../../mocks/MockUSDC.sol";

contract MoneyTest is Test {
    uint256 constant NFS = type(uint256).max;
    uint256 constant KEY = 0x99;
    uint256 constant BIG = type(uint128).max;

    struct Tld {
        address operator;
        address payee;
        uint256 fee;
        bool sales;
        uint256 validUntil;
        uint256 claims;
        uint256 limit;
        uint256 minFree;
        uint256 epoch;
    }

    struct Name {
        uint256 token;
        address holder;
        uint256 expiry;
        uint256 annual;
        uint256 generation;
    }
    address admin = makeAddr("admin");
    address refresher = makeAddr("refresher");
    address submitter = makeAddr("submitter");
    address[7] all;
    address[3] ops;
    Reg reg;
    MockUSDC token;
    bytes32[2] ids;
    bytes32 community = keccak256("c");
    uint256 requests;
    uint256 rnd;
    uint256 constant GOOD = 14;
    string[16] labels = [
        "a",
        "ab",
        "tidal",
        "nightowl",
        "midnight-harbor",
        "xn--qg8h",
        "xn--ayxx-5z33c9a4byf25jj6co8fw7u",
        "xn--im8hmt",
        "xn--cb-ef72aoa305ab3ez4a",
        "7",
        "coast",
        "sailor-one",
        "sailor-two",
        "a1b2c3d4",
        "aa--bb",
        "-bad"
    ];
    uint8[16] len = [1, 2, 5, 8, 15, 1, 9, 2, 5, 1, 5, 10, 10, 8, 0, 0];
    Tld[2] tlds;
    uint256[][2] tiers;
    uint256[][2] tierRenewals;
    mapping(bytes32 => Name) held_;
    mapping(bytes32 => bool) ownSet;
    mapping(bytes32 => uint256) ownPrice;
    mapping(bytes32 => uint256) ownRenewal;
    mapping(bytes32 => address) keptFor;
    mapping(bytes32 => bool) allowed;
    mapping(address => uint256) owed;
    mapping(address => uint256) cash;
    uint256 platform;
    uint256 gifts;
    mapping(string => uint256) yes;
    mapping(string => uint256) no;
    string[] kinds;
    mapping(string => bool) seen;
    uint256 t;
    uint256 l;
    uint256 y;
    address by;
    address to;
    uint256 cost;
    bool ok;
    bytes out;

    function setUp() public {
        vm.chainId(31337);
        vm.warp(1_800_000_000);
        vm.roll(100);
        token = new MockUSDC();
        all = [
            makeAddr("m0"),
            makeAddr("m1"),
            makeAddr("m2"),
            makeAddr("m3"),
            makeAddr("s0"),
            makeAddr("s1"),
            makeAddr("treasury")
        ];
        ops = [makeAddr("o0"), makeAddr("o1"), makeAddr("o2")];
        reg = new Reg(admin, address(token), all[6]);
        vm.prank(admin);
        reg.setRefresher(refresher);
        for (uint256 i; i < 6; ++i) {
            cash[all[i]] = 1e11;
            token.mint(all[i], 1e11);
            vm.prank(all[i]);
            token.approve(address(reg), NFS);
        }
        open(0, "harbor", 1500, 40, 8);
        open(1, "xn--qg8h", 333, 15, 3);
    }

    function open(uint256 i, string memory name, uint16 fee, uint64 limit, uint8 minFree) internal {
        uint64 n = uint64(vm.getBlockTimestamp());
        vm.startPrank(admin);
        ids[i] = reg.registerNamespace(name, false, ops[i], all[i], fee, 730 days, 100_000);
        reg.attestNamespace(ids[i], keccak256("h"), keccak256("e"), n, n + 730 days, true, bytes32(0));
        reg.configurePolicy(ids[i], limit, minFree);
        reg.authorizeScope(
            I.ScopeAuthorization(ids[i], community, keccak256("i"), all[0], keccak256("h"), 1, keccak256("e")),
            submitter,
            vm.addr(KEY),
            1e9,
            0
        );
        vm.stopPrank();
        I.PriceTier[] memory pt = new I.PriceTier[](8);
        uint256[] memory p = new uint256[](8);
        uint256[] memory ren = new uint256[](8);
        for (uint256 j; j < 8; ++j) {
            p[j] = j == 7 ? NFS : (8 - j) * 3e6;
            ren[j] = (j + 1) * 100_000;
            pt[j] = I.PriceTier(p[j], ren[j]);
        }
        vm.startPrank(ops[i]);
        reg.setLengthPrices(ids[i], pt);
        reg.setSalesEnabled(ids[i], true);
        vm.stopPrank();
        tiers[i] = p;
        tierRenewals[i] = ren;
        tlds[i] = Tld(ops[i], all[i], fee, true, n + 730 days, 0, limit, minFree, 0);
    }

    // my books
    function r(uint256 n) internal returns (uint256) {
        rnd = uint256(keccak256(abi.encode(rnd)));
        return rnd % n;
    }

    function k() internal view returns (bytes32) {
        return keccak256(abi.encode(t, l));
    }

    function ke() internal view returns (bytes32) {
        return keccak256(abi.encode(t, tlds[t].epoch, l));
    }

    function ks(address a) internal view returns (bytes32) {
        return keccak256(abi.encode("s", t, tlds[t].epoch, a));
    }

    function isFree() internal view returns (bool) {
        return held_[k()].generation == 0 || block.timestamp >= held_[k()].expiry + 30 days;
    }

    function tier() internal view returns (uint256) {
        uint256 n = tiers[t].length;
        return tiers[t][len[l] < n ? len[l] - 1 : n - 1];
    }

    function tierRenewal() internal view returns (uint256) {
        uint256 n = tierRenewals[t].length;
        return tierRenewals[t][len[l] < n ? len[l] - 1 : n - 1];
    }

    function price() internal view returns (uint256) {
        return ownSet[ke()] ? ownPrice[ke()] : tier();
    }

    function renewal() internal view returns (uint256) {
        return ownSet[ke()] ? ownRenewal[ke()] : tierRenewal();
    }

    function isOpen() internal view returns (bool) {
        return block.timestamp < tlds[t].validUntil;
    }

    function paid() internal {
        cash[by] -= cost;
        uint256 p = cost * tlds[t].fee / 10_000;
        platform += p;
        owed[tlds[t].payee] += cost - p;
    }

    function issued() internal {
        Name storage n = held_[k()];
        uint256 old = n.token;
        n.token = abi.decode(out, (uint256));
        assertTrue(n.token != old, "a new token for every generation");
        n.generation++;
        n.holder = to;
        n.expiry = block.timestamp + y * 365 days;
        n.annual = renewal();
        if (old != 0) {
            (bool s,) = address(reg).staticcall(abi.encodeWithSignature("ownerOf(uint256)", old));
            assertFalse(s, "the old token is gone");
        }
    }

    function go(string memory what, address from, bytes memory data, bool want) internal {
        vm.prank(from);
        (ok, out) = address(reg).call(data);
        if (ok != want) console2.log(what, vm.toString(out));
        assertEq(
            ok, want, string.concat(what, want ? ": refused, my books allow it" : ": accepted, my books refuse it")
        );
        if (!seen[what]) {
            seen[what] = true;
            kinds.push(what);
        }
        if (ok) ++yes[what];
        else ++no[what];
    }

    function pick() internal {
        t = r(2);
        l = r(25) == 0 ? GOOD + r(2) : r(GOOD);
        y = r(12) == 0 ? r(8) : r(3) == 0 ? 1 + r(4) : 1;
        by = all[r(6)];
        to = r(3) == 0 ? all[r(6)] : by;
        cost = 0;
    }

    // what people do
    function register() internal {
        uint256 p = len[l] == 0 ? 0 : price();
        uint256 a = len[l] == 0 ? 0 : renewal();
        bool sane = p != 0 && p != NFS;
        if (sane) cost = p + (y == 0 ? 0 : y - 1) * a;
        uint256 most = r(8) == 0 && cost > 0 ? cost - 1 : r(2) == 0 ? cost : NFS;
        uint256 mostYear = r(10) == 0 && a > 0 ? a - 1 : a;
        address keep = keptFor[ke()];
        bool want = sane && y >= 1 && y <= 5 && isOpen() && tlds[t].sales && isFree()
            && (keep == address(0) || keep == to) && mostYear >= a && most >= cost && cash[by] >= cost;
        go(
            "register",
            by,
            abi.encodeCall(Reg.register, (ids[t], labels[l], uint8(y), to, most, mostYear, block.timestamp)),
            want
        );
        if (ok) {
            paid();
            issued();
        }
    }

    function sell() internal {
        if (r(5) != 0) by = all[4 + r(2)];
        cost = r(5) == 0 ? 0 : r(12) == 0 ? BIG + r(2) : r(12) == 0 ? cash[by] + 1 : 1 + r(40e6);
        address keep = keptFor[ke()];
        bool want = len[l] != 0 && y >= 1 && y <= 5 && cost <= BIG && isOpen() && tlds[t].sales && allowed[ks(by)]
            && isFree() && (keep == address(0) || keep == to || keep == by) && cash[by] >= cost;
        if (ownSet[ke()] && ownPrice[ke()] == NFS && keep != by) want = false;
        if (cost == 0 && tlds[t].claims >= tlds[t].limit) want = false;
        go(
            cost == 0 ? "sell for nothing" : "sell",
            by,
            abi.encodeCall(Reg.sell, (ids[t], labels[l], uint8(y), to, cost)),
            want
        );
        if (ok) {
            if (cost == 0) tlds[t].claims++;
            else paid();
            issued();
        }
    }

    function claim() internal {
        if (len[l] == 0) {
            go("quote", by, abi.encodeCall(Reg.quote, (ids[t], community, labels[l])), false);
            return;
        }
        I.NameQuote memory q = reg.quote(ids[t], community, labels[l]);
        uint64 n = uint64(block.timestamp);
        y = 1;
        address keep = keptFor[ke()];
        I.FreeClaim memory c = I.FreeClaim(
            bytes32(++requests),
            community,
            ids[t],
            labels[l],
            to,
            q.generation,
            q.authorityRevision,
            q.policyRevision,
            q.scopeRevision,
            q.scopeAuthorizationHash,
            n,
            n + 600,
            1,
            0
        );
        (uint8 v, bytes32 a, bytes32 b) = vm.sign(KEY, reg.requestHash(c));
        bool want = block.timestamp + 600 <= tlds[t].validUntil && len[l] >= tlds[t].minFree && isFree()
            && (ownSet[ke()] ? ownPrice[ke()] == 0 : tier() == NFS) && (keep == address(0) || keep == to)
            && tlds[t].claims < tlds[t].limit;
        go("claimFreeName", submitter, abi.encodeCall(Reg.claimFreeName, (c, abi.encodePacked(a, b, v))), want);
        if (ok) {
            tlds[t].claims++;
            issued();
        }
    }

    function renew() internal {
        Name storage n = held_[k()];
        cost = n.annual * y;
        uint256 most = r(8) == 0 && cost > 0 ? cost - 1 : cost;
        bool want = n.generation != 0 && y >= 1 && y <= 5 && block.timestamp < n.expiry + 30 days
            && n.expiry + y * 365 days <= block.timestamp + 3650 days && most >= cost && cash[by] >= cost;
        go("renew", by, abi.encodeCall(Reg.renew, (n.token, uint8(y), most, block.timestamp)), want);
        if (ok) {
            paid();
            n.expiry += y * 365 days;
        }
    }

    function send() internal {
        Name storage n = held_[k()];
        if (n.generation == 0) return;
        if (r(4) != 0) by = n.holder;
        go(
            "transferFrom",
            by,
            abi.encodeWithSignature("transferFrom(address,address,uint256)", n.holder, to, n.token),
            by == n.holder && block.timestamp < n.expiry
        );
        if (ok) n.holder = to;
    }

    function payout() internal {
        go("withdraw", by, abi.encodeCall(Reg.withdraw, (to)), true);
        assertEq(abi.decode(out, (uint256)), owed[to], "paid out");
        cash[to] += owed[to];
        owed[to] = 0;
    }

    function sweep() internal {
        go("sweep", by, abi.encodeCall(Reg.sweep, ()), true);
        cash[all[6]] += platform + gifts;
        platform = 0;
        gifts = 0;
    }

    function gift() internal {
        uint256 x = r(5e6);
        vm.prank(by);
        token.transfer(address(reg), x);
        cash[by] -= x;
        gifts += x;
    }

    // what operators and the platform do
    function one(string memory a) internal pure returns (string[] memory x) {
        x = new string[](1);
        x[0] = a;
    }

    function num(uint256 a) internal pure returns (uint256[] memory x) {
        x = new uint256[](1);
        x[0] = a;
    }

    function adr(address a) internal pure returns (address[] memory x) {
        x = new address[](1);
        x[0] = a;
    }

    function settings() internal {
        uint256 c = r(21);
        Tld storage d = tlds[t];
        address o = r(8) == 0 ? by : d.operator;
        bool isOp = o == d.operator;
        address a = r(8) == 0 ? by : admin;
        bool isAdmin = a == admin;
        uint256 x;
        if (c <= 2 || c >= 18) {
            address s = r(5) == 0 ? by : all[4 + r(2)];
            bool on = r(4) != 0;
            go("setSeller", o, abi.encodeCall(Reg.setSeller, (ids[t], s, on)), isOp);
            if (ok) allowed[ks(s)] = on;
        } else if (c == 3) {
            bool retire = r(2) == 0;
            address n = ops[r(3)];
            x = retire ? (r(4) == 0 ? 0 : r(3e6)) : (r(5) == 0 ? 1 + r(3e6) : 0);
            bool want = isAdmin && (retire || x == 0);
            go(
                retire ? "setNamespaceOperator, retire" : "setNamespaceOperator, keep",
                a,
                abi.encodeCall(Reg.setNamespaceOperator, (ids[t], n, to, x, retire)),
                want
            );
            if (ok) {
                d.operator = n;
                d.payee = to;
                d.sales = false;
                if (retire) {
                    d.epoch++;
                    tiers[t] = num(NFS);
                    tierRenewals[t] = num(x);
                }
            }
        } else if (c == 4) {
            address n = ops[r(3)];
            if (n == d.operator) return;
            go("proposeNamespaceOperator", o, abi.encodeCall(Reg.proposeNamespaceOperator, (ids[t], n)), isOp);
            if (ok) {
                go("acceptNamespaceOperator", n, abi.encodeCall(Reg.acceptNamespaceOperator, (ids[t])), true);
                d.operator = n;
            }
        } else if (c == 5 || c == 11) {
            uint256 m = 1 + r(10);
            I.PriceTier[] memory pt = new I.PriceTier[](m);
            uint256[] memory p = new uint256[](m);
            uint256[] memory ren = new uint256[](m);
            x = 50e6;
            for (uint256 i; i < m; ++i) {
                if (r(3) == 0) p[i] = NFS;
                else p[i] = x = 1 + r(x);
                ren[i] = r(4) == 0 ? 0 : r(5e6);
                pt[i] = I.PriceTier(p[i], ren[i]);
            }
            go("setLengthPrices", o, abi.encodeCall(Reg.setLengthPrices, (ids[t], pt)), isOp);
            if (ok) {
                tiers[t] = p;
                tierRenewals[t] = ren;
            }
        } else if (c == 6) {
            x = r(3) == 0 ? NFS : r(4) == 0 ? 0 : 1 + r(50e6);
            uint256 ren = r(4) == 0 ? 0 : r(5e6);
            I.LabelPrice[] memory entries = new I.LabelPrice[](1);
            entries[0] = I.LabelPrice(labels[l], x, ren);
            go("setPremiumPrices", o, abi.encodeCall(Reg.setPremiumPrices, (ids[t], entries)), isOp && len[l] != 0);
            if (ok) {
                ownSet[ke()] = true;
                ownPrice[ke()] = x;
                ownRenewal[ke()] = ren;
            }
        } else if (c == 7) {
            go(
                "clearPremiumPrices",
                o,
                abi.encodeCall(Reg.clearPremiumPrices, (ids[t], one(labels[l]))),
                isOp && len[l] != 0
            );
            if (ok) {
                ownSet[ke()] = false;
                ownPrice[ke()] = 0;
                ownRenewal[ke()] = 0;
            }
        } else if (c == 8) {
            address h = r(2) == 0 ? address(0) : all[r(6)];
            go(
                "setReservations",
                o,
                abi.encodeCall(Reg.setReservations, (ids[t], one(labels[l]), adr(h))),
                isOp && len[l] != 0
            );
            if (ok) keptFor[ke()] = h;
        } else if (c <= 10 || (c >= 15 && c <= 17)) {
            bool on = r(8) != 0;
            go("setSalesEnabled", o, abi.encodeCall(Reg.setSalesEnabled, (ids[t], on)), isOp);
            if (ok) d.sales = on;
        } else if (c == 12) {
            go("setNamespacePayee", o, abi.encodeCall(Reg.setNamespacePayee, (ids[t], to)), isOp);
            if (ok) d.payee = to;
        } else if (c == 13) {
            x = r(1600);
            go("setPirateFeeBps", a, abi.encodeCall(Reg.setPirateFeeBps, (ids[t], uint16(x))), isAdmin && x < d.fee);
            if (ok) d.fee = x;
        } else {
            x = d.claims + r(20);
            if (r(6) == 0 && x > 5) x -= 5;
            uint256 m = 1 + r(10);
            go(
                "configurePolicy",
                a,
                abi.encodeCall(Reg.configurePolicy, (ids[t], uint64(x), uint8(m))),
                isAdmin && x != 0 && x >= d.claims
            );
            if (ok) {
                d.limit = x;
                d.minFree = m;
            }
        }
    }

    function refresh() internal {
        I.Authority memory a = reg.authority(ids[t]);
        uint64 n = uint64(block.timestamp);
        go(
            "refreshNamespace",
            refresher,
            abi.encodeCall(
                Reg.refreshNamespace,
                (ids[t], a.authorizationHash, keccak256("f"), n, n + 730 days, a.revision, a.freshnessVersion)
            ),
            n + 730 days > tlds[t].validUntil
        );
        if (ok) tlds[t].validUntil = n + 730 days;
    }

    function checkMoney() internal view {
        uint256 sum;
        for (uint256 i; i < 7; ++i) {
            assertEq(token.balanceOf(all[i]), cash[all[i]], "somebody's money");
            assertEq(reg.owedBalance(all[i]), owed[all[i]], "what somebody is owed");
            sum += owed[all[i]];
        }
        assertEq(reg.totalPayeeOwed(), sum, "sum of what is owed");
        assertEq(reg.pirateOwed(), platform, "the platform's share");
        assertEq(token.balanceOf(address(reg)), sum + platform + gifts, "money held");
        assertEq(reg.policy(ids[t]).totalClaims, tlds[t].claims, "number of free names");
    }

    function checkName() internal view {
        if (len[l] == 0) return;
        (uint256 gotP, uint256 gotR) = reg.priceOf(ids[t], labels[l]);
        assertEq(gotP, price(), "effective first price");
        assertEq(gotR, renewal(), "effective renewal price");
        Name storage n = held_[k()];
        (uint256 x, uint64 g, I.Status s) = reg.currentToken(ids[t], labels[l]);
        assertEq(g, n.generation, "generation");
        if (g == 0) return;
        assertEq(x, n.token, "token");
        assertEq(reg.ownerOf(x), n.holder, "holder");
        assertEq(reg.expiresAt(x), n.expiry, "end");
        assertEq(reg.lockedRenewalPrice(x), n.annual, "yearly price");
        bool active = block.timestamp < n.expiry;
        assertEq(
            uint8(s),
            uint8(active ? I.Status.Active : block.timestamp < n.expiry + 30 days ? I.Status.Grace : I.Status.Released),
            "state"
        );
        assertEq(reg.effectiveOwner(x), active ? n.holder : address(0), "shown holder");
    }

    /// one action per call, so that memory is given back
    function step(uint256 seed) external {
        rnd = uint256(keccak256(abi.encode(seed)));
        pick();
        uint256 c = r(100);
        if (c < 18) {
            register();
        } else if (c < 38) {
            sell();
        } else if (c < 50) {
            claim();
        } else if (c < 58) {
            renew();
        } else if (c < 63) {
            send();
        } else if (c < 66) {
            payout();
        } else if (c < 68) {
            sweep();
        } else if (c < 69) {
            gift();
        } else if (c < 90) {
            settings();
        } else if (c < 94) {
            refresh();
        } else {
            vm.warp(vm.getBlockTimestamp() + r(r(3) == 0 ? 420 days : 20 days));
            vm.roll(vm.getBlockNumber() + 1 + r(50));
        }
        checkMoney();
        checkName();
    }

    function checkAll() external {
        for (t = 0; t < 2; ++t) {
            for (l = 0; l < GOOD; ++l) {
                checkName();
            }
            checkMoney();
            if (t == 1) break;
        }
    }

    function test_my_books_agree() public {
        vm.pauseGasMetering();
        uint256 seed = vm.envOr("SEED", uint256(1)) * 1e6;
        uint256 n = vm.envOr("STEPS", uint256(3000));
        for (uint256 i; i < n; ++i) {
            this.step(seed + i);
            if (i % 50 == 0) this.checkAll();
        }
        this.checkAll();
        for (uint256 i; i < kinds.length; ++i) {
            console2.log(kinds[i], yes[kinds[i]], no[kinds[i]]);
        }
    }
}
