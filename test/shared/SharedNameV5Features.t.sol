// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {ReentrancyGuardTransient} from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";
import {console2} from "forge-std/console2.sol";
import {SharedNameKeys} from "../../src/SharedNameKeys.sol";
import {SharedNameKeysV5} from "../../src/SharedNameKeysV5.sol";
import {SharedNameRegistryV5} from "../../src/SharedNameRegistryV5.sol";
import {ISharedNameRegistryV5 as IShared} from "../../src/interfaces/ISharedNameRegistryV5.sol";
import {SharedNameRegistryV5TestBase} from "./SharedNameRegistryV5TestBase.sol";

contract ReentrantSellerRecipient is IERC721Receiver {
    SharedNameRegistryV5 public immutable target;
    bytes32 public immutable ns;
    uint8 public mode; // 1 = sell, 2 = register, 3 = withdraw
    address public payee;
    bool public attempted;
    bytes public revertData;

    constructor(SharedNameRegistryV5 target_, bytes32 ns_, address payee_) {
        target = target_;
        ns = ns_;
        payee = payee_;
    }

    function setMode(uint8 mode_) external {
        mode = mode_;
        attempted = false;
        revertData = "";
    }

    function onERC721Received(address, address, uint256, bytes calldata) external returns (bytes4) {
        if (!attempted && mode != 0) {
            attempted = true;
            if (mode == 1) {
                try target.sell(ns, "reenter1", 1, address(this), 0) {}
                catch (bytes memory err) {
                    revertData = err;
                }
            } else if (mode == 2) {
                try target.register(ns, "reenter2", 1, address(this), 100e6, type(uint256).max, 0, block.timestamp) {}
                catch (bytes memory err) {
                    revertData = err;
                }
            } else if (mode == 3) {
                try target.withdraw(payee) {}
                catch (bytes memory err) {
                    revertData = err;
                }
            }
        }
        return IERC721Receiver.onERC721Received.selector;
    }
}

contract SharedNameV5FeaturesTest is SharedNameRegistryV5TestBase {
    uint256 internal constant NFS = type(uint256).max;

    // 1 emoji (🌊), 7 emoji, 8 emoji, 63-byte 19-emoji label, and reference SVG labels
    string internal constant ONE_EMOJI = "xn--qg8h"; // 🌊 (8 ASCII bytes, 1 visible char)
    string internal constant SEVEN_EMOJI = "xn--r7hz259nkba10bxc02ir9c"; // 🌊🔥🎧🌙⚓🚀🎸 (7 visible)
    string internal constant EIGHT_EMOJI = "xn--r7hz259nkba10bxcg75wozd"; // 🌊🔥🎧🌙⚓🚀🎸🎹 (8 visible)
    string internal constant LONGEST_EMOJI = "xn--1-2sn79w2xa4388nla07qpdx1dncvem88f85a00gzshxprzhai6gta8d13c"; // 63 bytes, 19 visible
    string internal constant MIXED_NIGHTOWL_WAVE = "xn--nightowl-mx15g"; // nightowl🌊 (9 visible)
    string internal constant EIGHT_MIXED_EMOJI = "xn--1-2sn360a5p05cja68nfd94cbwhy35e"; // 🌊🔥❤️🇳🇱👍🏽1️⃣🎧🌙 (8 visible)
    string internal constant CYRILLIC_TLD = "xn--80ak6aa92e";

    address internal op = makeAddr("v5-operator");
    address internal payee = makeAddr("v5-payee");
    address internal buyer = makeAddr("v5-buyer");
    address internal seller = makeAddr("v5-seller");
    address internal otherSeller = makeAddr("v5-other-seller");
    address internal winner = makeAddr("v5-auction-winner");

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
    event SellerSet(bytes32 indexed namespaceId, address indexed seller, bool allowed);

    function _oneStr(string memory v) private pure returns (string[] memory out) {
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

    function _oneAddr(address v) private pure returns (address[] memory out) {
        out = new address[](1);
        out[0] = v;
    }

    function _fund(address who, uint256 amount) private {
        token.mint(who, amount);
        vm.prank(who);
        token.approve(address(registry), type(uint256).max);
    }

    function _setupSalesTld(string memory tld, uint16 feeBps) private returns (bytes32 id) {
        id = _namespaceWith(tld, tldController, op, payee, feeBps, 30 days, 8);
        IShared.PriceTier[] memory tiers = new IShared.PriceTier[](8);
        tiers[0] = IShared.PriceTier(500e6, RENEWAL_PRICE); // 1 visible char
        tiers[1] = IShared.PriceTier(200e6, RENEWAL_PRICE); // 2 visible chars
        tiers[2] = IShared.PriceTier(100e6, RENEWAL_PRICE); // 3 visible chars
        tiers[3] = IShared.PriceTier(50e6, RENEWAL_PRICE); // 4 visible chars
        tiers[4] = IShared.PriceTier(25e6, RENEWAL_PRICE); // 5 visible chars
        tiers[5] = IShared.PriceTier(15e6, RENEWAL_PRICE); // 6 visible chars
        tiers[6] = IShared.PriceTier(10e6, RENEWAL_PRICE); // 7 visible chars
        tiers[7] = IShared.PriceTier(NFS, RENEWAL_PRICE); // 8+ visible chars (free-claimable)
        vm.startPrank(op);
        registry.setLengthPrices(id, tiers);
        registry.setSalesEnabled(id, true);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------
    // 1. Emoji visible-length pricing, free threshold, own price, reserved, held
    // ------------------------------------------------------------------

    function testEmojiPricingClaimsReservationsAndPremiums() public {
        bytes32 id = _setupSalesTld("harbor", 1000);
        _fund(buyer, 5000e6);

        // Plain identities keep exact V4 constants and values.
        assertEq(registry.namespaceIdFor("harbor"), SharedNameKeys.namespaceIdFor("harbor"));
        assertEq(registry.nameKeyFor(id, "nightowl"), SharedNameKeys.nameKeyFor(id, "nightowl"));
        assertEq(
            registry.tokenIdFor(registry.nameKeyFor(id, "nightowl"), 1),
            SharedNameKeys.tokenIdFor(SharedNameKeys.nameKeyFor(id, "nightowl"), 1)
        );

        // Visible lengths match contract rules.
        assertEq(registry.visibleLength("nightowl"), 8);
        assertEq(registry.visibleLength(ONE_EMOJI), 1);
        assertEq(registry.visibleLength(SEVEN_EMOJI), 7);
        assertEq(registry.visibleLength(EIGHT_EMOJI), 8);
        assertEq(registry.visibleLength(LONGEST_EMOJI), 19);
        assertEq(registry.visibleLength("ab--cd"), 0);
        assertEq(registry.visibleLength("xn--"), 0);

        // One emoji costs what one letter costs; xn--qg8h is NOT free despite being 8 ASCII bytes!
        (uint256 emojiP, uint256 emojiR) = registry.priceOf(id, ONE_EMOJI);
        (uint256 aP, uint256 aR) = registry.priceOf(id, "a");
        assertEq(emojiP, aP);
        assertEq(emojiR, aR);
        assertEq(emojiP, 500e6);
        assertFalse(registry.quote(id, COMMUNITY, ONE_EMOJI).issuanceEnabled);
        _expectSubmit(IShared.InvalidClaim.selector, _claimFor(id, COMMUNITY, ONE_EMOJI, holder));

        // Seven emoji are NOT free and cost the 7-letter tier; eight emoji ARE free.
        (uint256 sevenP,) = registry.priceOf(id, SEVEN_EMOJI);
        assertEq(sevenP, 10e6);
        assertFalse(registry.quote(id, COMMUNITY, SEVEN_EMOJI).issuanceEnabled);
        _expectSubmit(IShared.InvalidClaim.selector, _claimFor(id, COMMUNITY, SEVEN_EMOJI, holder));

        (uint256 eightP,) = registry.priceOf(id, EIGHT_EMOJI);
        assertEq(eightP, NFS);
        assertTrue(registry.quote(id, COMMUNITY, EIGHT_EMOJI).issuanceEnabled);
        uint256 eightId = _submit(_claimFor(id, COMMUNITY, EIGHT_EMOJI, holder));
        assertEq(registry.ownerOf(eightId), holder);
        assertEq(registry.labelOf(eightId), EIGHT_EMOJI);

        // Plain register() stays open without any signature for emoji names.
        vm.prank(buyer);
        uint256 waveId = registry.register(id, ONE_EMOJI, 1, buyer, 500e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        assertEq(registry.ownerOf(waveId), buyer);

        // Own price (setPremiumPrices), reserved (NOT_FOR_SALE), and held (setReservations) all work with emoji.
        vm.startPrank(op);
        registry.setPremiumPrices(id, _onePrem(SEVEN_EMOJI, 77e6, RENEWAL_PRICE));
        registry.setPremiumPrices(id, _onePrem(MIXED_NIGHTOWL_WAVE, NFS, RENEWAL_PRICE));
        registry.setReservations(id, _oneStr(EIGHT_MIXED_EMOJI), _oneAddr(buyer));
        vm.stopPrank();

        (uint256 premSevenP,) = registry.priceOf(id, SEVEN_EMOJI);
        assertEq(premSevenP, 77e6);
        vm.prank(buyer);
        uint256 premEmojiId =
            registry.register(id, SEVEN_EMOJI, 1, buyer, 77e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        assertEq(registry.ownerOf(premEmojiId), buyer);

        // Reserved (NOT_FOR_SALE) emoji blocks both register and claimFreeName.
        vm.prank(buyer);
        vm.expectRevert(IShared.NotForSale.selector);
        registry.register(id, MIXED_NIGHTOWL_WAVE, 1, buyer, 1000e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        _expectSubmit(IShared.NotFree.selector, _claimFor(id, COMMUNITY, MIXED_NIGHTOWL_WAVE, holder));

        // Held emoji refuses stranger and allows the reserved recipient.
        _expectSubmit(
            abi.encodeWithSelector(IShared.Reserved.selector, buyer),
            _claimFor(id, COMMUNITY, EIGHT_MIXED_EMOJI, holder)
        );
        uint256 heldEmojiId = _submit(_claimFor(id, COMMUNITY, EIGHT_MIXED_EMOJI, buyer));
        assertEq(registry.ownerOf(heldEmojiId), buyer);
    }

    // ------------------------------------------------------------------
    // 2. Emoji and multi-script xn-- TLDs
    // ------------------------------------------------------------------

    function testEmojiAndMultiScriptTlds() public {
        bytes32 emojiTldNs = _setupSalesTld(ONE_EMOJI, 1000);
        bytes32 cyrillicTldNs = _setupSalesTld(CYRILLIC_TLD, 1000);

        uint256 id1 = _submit(_claimFor(emojiTldNs, COMMUNITY, MIXED_NIGHTOWL_WAVE, holder));
        uint256 id2 = _submit(_claimFor(cyrillicTldNs, COMMUNITY, "nightowl", holder));
        assertEq(registry.ownerOf(id1), holder);
        assertEq(registry.ownerOf(id2), holder);

        // Invalid TLDs stay refused.
        vm.expectRevert(SharedNameKeysV5.NonCanonicalLabel.selector);
        registry.namespaceIdFor("xn--");
        vm.expectRevert(SharedNameKeysV5.NonCanonicalLabel.selector);
        registry.namespaceIdFor("ab--cd");
        vm.expectRevert(SharedNameKeysV5.NonCanonicalLabel.selector);
        registry.namespaceIdFor("-bad");
        vm.expectRevert(SharedNameKeysV5.NonCanonicalLabel.selector);
        registry.namespaceIdFor("bad-");
    }

    // ------------------------------------------------------------------
    // 3. All 8 reference SVG pictures character for character + JSON fields
    // ------------------------------------------------------------------

    function _expectedTokenUri(
        string memory shownName,
        string memory shownTld,
        uint256 visLen,
        string memory statusText,
        uint64 expiry,
        string memory expectedSvg
    ) private pure returns (string memory) {
        string memory image = string.concat("data:image/svg+xml;base64,", Base64.encode(bytes(expectedSvg)));
        string memory json = string.concat(
            '{"name":"',
            shownName,
            '","description":"',
            shownName,
            ' on Handshake.","image":"',
            image,
            '","attributes":[{"trait_type":"TLD","value":"',
            shownTld,
            '"},{"display_type":"number","trait_type":"Length","value":',
            vm.toString(visLen),
            '},{"trait_type":"Status","value":"',
            statusText,
            '"},{"display_type":"date","trait_type":"Expires","value":',
            vm.toString(expiry),
            "}]}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(bytes(json)));
    }

    function testAllEightReferencePicturesAndMetadata() public {
        // 2027-12-28T00:00:00Z = 1829952000; warp to 1 year earlier so 1-year expiry is 2027-12-28.
        uint64 targetExpiry = 1829952000;
        vm.warp(targetExpiry - 365 days);

        bytes32 harborNs = _setupSalesTld("harbor", 1000);
        bytes32 waveNs = _setupSalesTld(ONE_EMOJI, 1000);
        _fund(buyer, 5000e6);

        // 1: nightowl.harbor (Active)
        uint256 id1 = _submit(_claimFor(harborNs, COMMUNITY, "nightowl", holder));
        assertEq(
            registry.tokenURI(id1),
            _expectedTokenUri(
                "nightowl.harbor",
                "harbor",
                8,
                "Active",
                targetExpiry,
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="47" fill="#D2D4D7">nightowl</text><text x="31" y="348" font-size="47" fill="#8B9095">.harbor</text></g></g></svg>'
            )
        );

        // 2: midnight-harbor-radio.harbor (Active)
        {
            uint256 id2 = _submit(_claimFor(harborNs, COMMUNITY, "midnight-harbor-radio", holder));
            assertEq(
                registry.tokenURI(id2),
                _expectedTokenUri(
                    "midnight-harbor-radio.harbor",
                    "harbor",
                    21,
                    "Active",
                    targetExpiry,
                    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="26" fill="#D2D4D7">midnight-harbor-radio</text><text x="31" y="348" font-size="47" fill="#8B9095">.harbor</text></g></g></svg>'
                )
            );
        }

        // 4: 🌊.harbor (Active)
        {
            vm.prank(buyer);
            uint256 id4 =
                registry.register(harborNs, ONE_EMOJI, 1, buyer, 500e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
            assertEq(
                registry.tokenURI(id4),
                _expectedTokenUri(
                    unicode"🌊️.harbor",
                    "harbor",
                    1,
                    "Active",
                    targetExpiry,
                    unicode'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="47" fill="#D2D4D7">🌊️</text><text x="31" y="348" font-size="47" fill="#8B9095">.harbor</text></g></g></svg>'
                )
            );
        }

        // 5: nightowl🌊.🌊 (Active)
        {
            uint256 id5 = _submit(_claimFor(waveNs, COMMUNITY, MIXED_NIGHTOWL_WAVE, holder));
            assertEq(
                registry.tokenURI(id5),
                _expectedTokenUri(
                    unicode"nightowl🌊️.🌊️",
                    unicode"🌊️",
                    9,
                    "Active",
                    targetExpiry,
                    unicode'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="47" fill="#D2D4D7">nightowl🌊️</text><text x="31" y="348" font-size="47" fill="#8B9095">.🌊️</text></g></g></svg>'
                )
            );
        }

        // 6: 🌊🔥❤️🇳🇱👍🏽1️⃣🎧🌙.🌊 (Active)
        {
            uint256 id6 = _submit(_claimFor(waveNs, COMMUNITY, EIGHT_MIXED_EMOJI, holder));
            assertEq(
                registry.tokenURI(id6),
                _expectedTokenUri(
                    unicode"🌊️🔥️❤️🇳🇱👍🏽1️⃣🎧️🌙️.🌊️",
                    unicode"🌊️",
                    8,
                    "Active",
                    targetExpiry,
                    unicode'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="34" fill="#D2D4D7">🌊️🔥️❤️🇳🇱👍🏽1️⃣🎧️🌙️</text><text x="31" y="348" font-size="47" fill="#8B9095">.🌊️</text></g></g></svg>'
                )
            );
        }

        // 7: 63 a's . 63 b's (Active)
        {
            string memory a63 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
            string memory b63 = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
            bytes32 longTldNs = _setupSalesTld(b63, 1000);
            uint256 id7 = _submit(_claimFor(longTldNs, COMMUNITY, a63, holder));
            assertEq(
                registry.tokenURI(id7),
                _expectedTokenUri(
                    string.concat(a63, ".", b63),
                    b63,
                    63,
                    "Active",
                    targetExpiry,
                    string.concat(
                        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="8" fill="#D2D4D7">',
                        a63,
                        '</text><text x="31" y="348" font-size="8" fill="#8B9095">.',
                        b63,
                        "</text></g></g></svg>"
                    )
                )
            );
        }

        // 8: nightowl.xn--80ak6aa92e (Active, non-emoji xn-- TLD stays in address form)
        {
            bytes32 cyrillicNs = _setupSalesTld(CYRILLIC_TLD, 1000);
            uint256 id8 = _submit(_claimFor(cyrillicNs, COMMUNITY, "nightowl", holder));
            assertEq(
                registry.tokenURI(id8),
                _expectedTokenUri(
                    "nightowl.xn--80ak6aa92e",
                    "xn--80ak6aa92e",
                    8,
                    "Active",
                    targetExpiry,
                    '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#8B9095">Expires 2027-12-28</text><g font-weight="700"><text x="31" y="294" font-size="47" fill="#D2D4D7">nightowl</text><text x="31" y="348" font-size="36" fill="#8B9095">.xn--80ak6aa92e</text></g></g></svg>'
                )
            );
        }

        // 3: nightowl.harbor (Grace -> Expired in #CBA748)
        vm.warp(targetExpiry + 1 days);
        assertEq(uint8(registry.status(id1)), uint8(IShared.Status.Grace));
        assertEq(
            registry.tokenURI(id1),
            _expectedTokenUri(
                "nightowl.harbor",
                "harbor",
                8,
                "Grace",
                targetExpiry,
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390"><rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/><g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="#CBA748">Expired</text><g font-weight="700"><text x="31" y="294" font-size="47" fill="#D2D4D7">nightowl</text><text x="31" y="348" font-size="47" fill="#8B9095">.harbor</text></g></g></svg>'
            )
        );
    }

    // ------------------------------------------------------------------
    // 4. Seller door: every condition, auction flow, price 0 limit, epoch, reentrancy
    // ------------------------------------------------------------------

    function testSellerDoorAllRulesAndAuctionFlow() public {
        bytes32 tldA = _setupSalesTld("auctiona", 1500); // 15% platform, 85% payee
        bytes32 tldB = _setupSalesTld("auctionb", 1500);
        _fund(seller, 10_000e6);
        _fund(otherSeller, 10_000e6);

        // Only operator can call setSeller; zero address refused.
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSeller(tldA, seller, true);
        vm.prank(admin);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.setSeller(tldA, seller, true);
        vm.prank(op);
        vm.expectRevert(IShared.InvalidConfiguration.selector);
        registry.setSeller(tldA, address(0), true);

        vm.expectEmit(true, true, false, true, address(registry));
        emit SellerSet(tldA, seller, true);
        vm.prank(op);
        registry.setSeller(tldA, seller, true);
        assertTrue(registry.isSeller(tldA, seller));
        assertFalse(registry.isSeller(tldB, seller));

        vm.prank(op);
        registry.setSeller(tldB, otherSeller, true);

        // Stranger and seller of another TLD are refused.
        vm.prank(stranger);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.sell(tldA, "alpha", 1, winner, 100e6);

        vm.prank(otherSeller);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.sell(tldA, "alpha", 1, winner, 100e6);

        // Input validation: years 0/6, zero recipient, price > MAX_SELL_PRICE (5 * uint128.max).
        vm.startPrank(seller);
        vm.expectRevert(IShared.InvalidYears.selector);
        registry.sell(tldA, "alpha", 0, winner, 100e6);
        vm.expectRevert(IShared.InvalidYears.selector);
        registry.sell(tldA, "alpha", 6, winner, 100e6);
        vm.expectRevert(IShared.InvalidClaim.selector);
        registry.sell(tldA, "alpha", 1, address(0), 100e6);
        uint256 overMax = registry.MAX_SELL_PRICE() + 1;
        vm.expectRevert(IShared.InvalidPrices.selector);
        registry.sell(tldA, "alpha", 1, winner, overMax);
        vm.stopPrank();

        // Sales disabled refuses sell.
        vm.prank(op);
        registry.setSalesEnabled(tldA, false);
        vm.prank(seller);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.sell(tldA, "alpha", 1, winner, 100e6);
        vm.prank(op);
        registry.setSalesEnabled(tldA, true);

        // Authority disabled or expired refuses sell.
        vm.prank(tldController);
        registry.setNamespaceIssuance(tldA, false);
        vm.prank(seller);
        vm.expectRevert(IShared.AuthorityUnavailable.selector);
        registry.sell(tldA, "alpha", 1, winner, 100e6);
        vm.prank(tldController);
        registry.setNamespaceIssuance(tldA, true);

        // Auction pattern: close name with NOT_FOR_SALE, reserve for seller (auction contract), sell at winning bid!
        vm.startPrank(op);
        registry.setPremiumPrices(tldA, _onePrem("club", NFS, RENEWAL_PRICE)); // closed, not held
        registry.setPremiumPrices(tldA, _onePrem("vip", NFS, RENEWAL_PRICE)); // closed, held for winner (NOT seller)
        registry.setReservations(tldA, _oneStr("vip"), _oneAddr(winner));
        registry.setPremiumPrices(tldA, _onePrem("auction1", NFS, RENEWAL_PRICE)); // closed, held for seller!
        registry.setReservations(tldA, _oneStr("auction1"), _oneAddr(seller));
        registry.setReservations(tldA, _oneStr("heldwin"), _oneAddr(winner)); // open price, held for winner
        registry.setReservations(tldA, _oneStr("heldstr"), _oneAddr(stranger)); // open price, held for stranger
        vm.stopPrank();

        vm.startPrank(seller);
        // Closed NOT_FOR_SALE unheld -> NotForSale
        vm.expectRevert(IShared.NotForSale.selector);
        registry.sell(tldA, "club", 1, winner, 100e6);
        // Closed NOT_FOR_SALE held for recipient (not seller!) -> NotForSale
        vm.expectRevert(IShared.NotForSale.selector);
        registry.sell(tldA, "vip", 1, winner, 100e6);
        // Held for stranger -> Reserved(stranger)
        vm.expectRevert(abi.encodeWithSelector(IShared.Reserved.selector, stranger));
        registry.sell(tldA, "heldstr", 1, winner, 100e6);
        vm.stopPrank();

        // Held for recipient (without NOT_FOR_SALE) -> succeeds!
        vm.prank(seller);
        uint256 heldWinId = registry.sell(tldA, "heldwin", 1, winner, 40e6);
        assertEq(registry.ownerOf(heldWinId), winner);

        // Auction succeeds for closed NOT_FOR_SALE name held for seller: pays winning bid, splits 15/85, locks renewal, emits NameRegistered!
        _assertAuctionSell(tldA, seller, winner, payee, 1000e6);

        // Name closed by length tier (8+ visible chars -> NOT_FOR_SALE in tiers[7]) IS allowed through sell!
        // Active and Grace names MUST NEVER be touched by sell; Released name CAN be sold as gen 2!
        {
            vm.prank(seller);
            uint256 lengthClosedId = registry.sell(tldA, "longname1", 1, winner, 20e6);
            assertEq(registry.ownerOf(lengthClosedId), winner);

            vm.prank(seller);
            vm.expectRevert(IShared.Unavailable.selector);
            registry.sell(tldA, "longname1", 1, stranger, 50e6);

            // Advance into Grace and refresh authority so sell refuses strictly because of Grace!
            vm.warp(registry.expiresAt(lengthClosedId) + 1 days);
            _refresh(tldA, uint64(vm.getBlockTimestamp() + 30 days));
            assertEq(uint8(registry.status(lengthClosedId)), uint8(IShared.Status.Grace));
            vm.prank(seller);
            vm.expectRevert(IShared.Unavailable.selector);
            registry.sell(tldA, "longname1", 1, stranger, 50e6);

            // Advance past Grace into Released -> gen 2 sells cleanly and burns gen 1!
            vm.warp(uint256(registry.expiresAt(lengthClosedId)) + 30 days);
            _refresh(tldA, uint64(vm.getBlockTimestamp() + 30 days));
            assertEq(uint8(registry.status(lengthClosedId)), uint8(IShared.Status.Released));
            vm.prank(seller);
            uint256 gen2Id = registry.sell(tldA, "longname1", 1, stranger, 25e6);
            assertEq(registry.generationOf(gen2Id), 2);
            assertEq(registry.ownerOf(gen2Id), stranger);
        }

        // Price == 0: zero ERC-20 transfer (works with 0 balance & 0 allowance), counts toward TLD free claim limit!
        {
            _refresh(tldB, uint64(vm.getBlockTimestamp() + 30 days));
            address coinStore = makeAddr("coin-store-no-usdm");
            vm.prank(op);
            registry.setSeller(tldB, coinStore, true);
            vm.prank(tldController);
            registry.configurePolicy(tldB, 2, 8);
            assertEq(token.balanceOf(coinStore), 0);

            vm.startPrank(coinStore);
            uint256 c1 = registry.sell(tldB, "abc", 1, winner, 0); // 3-letter name sold for community coin (0 paymentToken)
            uint256 c2 = registry.sell(tldB, ONE_EMOJI, 1, winner, 0); // 1-emoji name sold for community coin
            assertEq(registry.ownerOf(c1), winner);
            assertEq(registry.ownerOf(c2), winner);
            assertEq(registry.policy(tldB).totalClaims, 2);
            vm.expectRevert(IShared.IssuanceLimit.selector);
            registry.sell(tldB, "def", 1, winner, 0);
            vm.stopPrank();
        }

        // Removing seller stops further sales immediately.
        vm.prank(op);
        registry.setSeller(tldA, seller, false);
        assertFalse(registry.isSeller(tldA, seller));
        vm.prank(seller);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.sell(tldA, "afterremove", 1, winner, 10e6);
    }

    function testSellerDoorOperatorReplacementAndEpoch() public {
        bytes32 id = _setupSalesTld("epochdoor", 1000);
        _fund(seller, 1000e6);
        address newOp = makeAddr("new-operator");

        vm.prank(op);
        registry.setSeller(id, seller, true);
        assertTrue(registry.isSeller(id, seller));

        // Replacing operator with retireOperatorPolicy = false keeps seller list, disables sales until newOp re-enables.
        vm.prank(tldController);
        registry.setNamespaceOperator(id, newOp, payee, 0, false);
        assertTrue(registry.isSeller(id, seller));
        vm.prank(seller);
        vm.expectRevert(IShared.SalesDisabled.selector);
        registry.sell(id, "kept1", 1, winner, 10e6);
        vm.prank(newOp);
        registry.setSalesEnabled(id, true);
        vm.prank(seller);
        uint256 keptId = registry.sell(id, "kept1", 1, winner, 10e6);
        assertEq(registry.ownerOf(keptId), winner);

        // Replacing operator with retireOperatorPolicy = true bumps epoch and immediately retires old sellers!
        vm.prank(tldController);
        registry.setNamespaceOperator(id, op, payee, RENEWAL_PRICE, true);
        assertFalse(registry.isSeller(id, seller));
        vm.prank(op);
        registry.setSalesEnabled(id, true);
        vm.prank(seller);
        vm.expectRevert(IShared.Unauthorized.selector);
        registry.sell(id, "retired1", 1, winner, 10e6);
    }

    function testSellerDoorReentrancyBlocked() public {
        bytes32 id = _setupSalesTld("reentdoor", 1000);
        ReentrantSellerRecipient attacker = new ReentrantSellerRecipient(registry, id, payee);
        _fund(address(attacker), 1000e6);
        vm.prank(op);
        registry.setSeller(id, address(attacker), true);

        // Re-entering sell() from onERC721Received must fail with ReentrancyGuardReentrantCall.
        attacker.setMode(1);
        vm.prank(address(attacker));
        registry.sell(id, "outer1", 1, address(attacker), 10e6);
        assertTrue(attacker.attempted());
        assertEq(
            attacker.revertData(),
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector)
        );

        // Re-entering register() from onERC721Received must fail with ReentrancyGuardReentrantCall.
        attacker.setMode(2);
        vm.prank(address(attacker));
        registry.sell(id, "outer2", 1, address(attacker), 10e6);
        assertTrue(attacker.attempted());
        assertEq(
            attacker.revertData(),
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector)
        );

        // Re-entering withdraw() from onERC721Received must fail with ReentrancyGuardReentrantCall.
        attacker.setMode(3);
        vm.prank(address(attacker));
        registry.sell(id, "outer3", 1, address(attacker), 10e6);
        assertTrue(attacker.attempted());
        assertEq(
            attacker.revertData(),
            abi.encodeWithSelector(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector)
        );
    }

    // ------------------------------------------------------------------
    // 5. 30-day authority lifetime ceiling enforced on open and refresh
    // ------------------------------------------------------------------

    function testAuthorityLifetimeCappedAt30Days() public {
        assertEq(registry.MAX_AUTHORITY_LIFETIME(), 30 days);

        bytes32 overId = registry.namespaceIdFor("over30");
        uint64 nowTs = uint64(vm.getBlockTimestamp());
        IShared.NamespaceAttestation memory badOpen = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Open,
            namespaceId: overId,
            controller: tldController,
            authorizationHash: keccak256("over-auth"),
            evidenceHash: keccak256("over-ev"),
            observedAt: nowTs,
            validUntil: nowTs + 30 days + 1,
            submitBy: nowTs + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: 0
        });
        IShared.OpenConfig memory cfg = IShared.OpenConfig({
            operator: op,
            payee: payee,
            maxPirateFeeBps: 0,
            royaltyBps: 0,
            totalClaimLimit: 10,
            minFreeLabelLength: 8,
            lengthPrices: _oneTier(NFS, RENEWAL_PRICE),
            premiumPrices: new IShared.LabelPrice[](0),
            reservations: new IShared.InitialReservation[](0),
            enableScope: false,
            initialScope: IShared.InitialScope({
                authorization: _authorization(overId, COMMUNITY),
                submitter: address(0),
                grantSigner: address(0),
                totalClaimLimit: 0
            }),
            issuanceEnabled: true,
            salesEnabled: false
        });
        bytes[] memory badSigs = _signAttestation1(badOpen);
        vm.prank(tldController);
        vm.expectRevert(IShared.InvalidAttestation.selector);
        registry.openNamespace("over30", badOpen, badSigs, cfg);

        bytes32 goodNs = _namespaceWith("thirtyok", tldController, op, payee, 1000, 30 days, 8);
        assertEq(registry.authority(goodNs).validUntil, nowTs + 30 days);

        // Refresh up to 30 days succeeds; 30 days + 1 fails.
        vm.warp(nowTs + 15 days);
        uint64 midTs = uint64(vm.getBlockTimestamp());
        IShared.Authority memory a = registry.authority(goodNs);
        IShared.NamespaceAttestation memory overRefresh = IShared.NamespaceAttestation({
            action: IShared.AttestationAction.Refresh,
            namespaceId: goodNs,
            controller: a.controller,
            authorizationHash: a.authorizationHash,
            evidenceHash: keccak256("p3-bad"),
            observedAt: midTs,
            validUntil: midTs + 30 days + 1,
            submitBy: midTs + 600,
            checkerEpoch: registry.checkerEpoch(),
            expectedRevision: a.bindingRevision
        });
        bytes[] memory overSigs = _signAttestation1(overRefresh);
        vm.expectRevert(IShared.InvalidAttestation.selector);
        registry.refreshNamespace(overRefresh, overSigs);

        _refresh(goodNs, midTs + 30 days);
        assertEq(registry.authority(goodNs).validUntil, midTs + 30 days);
    }

    // ------------------------------------------------------------------
    // 6. Gas table: claimFreeName, register, sell for plain, 1 emoji, longest emoji
    // ------------------------------------------------------------------

    function testGasTableV5() public {
        // Use separate TLDs so each measurement writes a fresh label cleanly.
        bytes32 claimNs = _namespaceWith("gasclaim", tldController, op, payee, 1000, 30 days, 1);
        bytes32 buyNs = _setupSalesTld("gasbuy", 1000);
        bytes32 sellNs = _setupSalesTld("gassell", 1000);
        vm.prank(op);
        registry.setLengthPrices(buyNs, _oneTier(10e6, RENEWAL_PRICE)); // make all lengths (1..63) buyable for register() measurement
        vm.prank(op);
        registry.setSeller(sellNs, seller, true);
        _fund(buyer, 10_000e6);
        _fund(seller, 10_000e6);

        // Warm namespace counters and recipient/payee slots once so all three rows are apples-to-apples.
        _submit(_claimFor(claimNs, COMMUNITY, "warmup01", holder));
        vm.prank(buyer);
        registry.register(buyNs, "warmup01", 1, buyer, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
        vm.prank(seller);
        registry.sell(sellNs, "warmup01", 1, winner, 10e6);

        string[3] memory labels = ["nightowl", ONE_EMOJI, LONGEST_EMOJI];
        string[3] memory names = ["plain (nightowl, 8B)", "1 emoji (xn--qg8h, 8B)", "longest emoji (63B, 19 vis)"];

        for (uint256 i; i < 3; ++i) {
            IShared.FreeClaim memory c = _claimFor(claimNs, COMMUNITY, labels[i], holder);
            bytes memory sig = _signGrant(c);
            vm.prank(submitter);
            uint256 gClaim = gasleft();
            registry.claimFreeName(c, sig);
            gClaim -= gasleft();

            vm.prank(buyer);
            uint256 gBuy = gasleft();
            registry.register(buyNs, labels[i], 1, buyer, 10e6, RENEWAL_PRICE, 0, vm.getBlockTimestamp());
            gBuy -= gasleft();

            vm.prank(seller);
            uint256 gSell = gasleft();
            registry.sell(sellNs, labels[i], 1, winner, 10e6);
            gSell -= gasleft();

            console2.log(names[i]);
            console2.log("  claimFreeName gas:", gClaim);
            console2.log("  register gas:     ", gBuy);
            console2.log("  sell gas:         ", gSell);
        }
    }

    function _assertAuctionSell(bytes32 tldA, address seller_, address winner_, address payee_, uint256 winningBid)
        private
    {
        uint256 expectedPirateBefore = registry.pirateOwed();
        uint256 expectedPayeeBefore = registry.owedBalance(payee_);
        bytes32 auctionKey = registry.nameKeyFor(tldA, "auction1");
        uint256 expectedTokenId = registry.tokenIdFor(auctionKey, 1);
        uint64 expectedExpiry = uint64(vm.getBlockTimestamp() + 2 * 365 days);

        _expectAuctionRegistered(tldA, auctionKey, expectedTokenId, winner_, seller_, expectedExpiry, winningBid);
        vm.prank(seller_);
        uint256 auctionTokenId = registry.sell(tldA, "auction1", 2, winner_, winningBid);
        assertEq(auctionTokenId, expectedTokenId);
        assertEq(registry.ownerOf(auctionTokenId), winner_);
        assertEq(registry.lockedRenewalPrice(auctionTokenId), RENEWAL_PRICE);
        assertEq(registry.expiresAt(auctionTokenId), expectedExpiry);
        assertEq(registry.pirateOwed() - expectedPirateBefore, 150e6);
        assertEq(registry.owedBalance(payee_) - expectedPayeeBefore, 850e6);
    }

    function _expectAuctionRegistered(
        bytes32 tldA,
        bytes32 auctionKey,
        uint256 expectedTokenId,
        address winner_,
        address seller_,
        uint64 expectedExpiry,
        uint256 winningBid
    ) private {
        vm.expectEmit(true, true, true, true, address(registry));
        emit NameRegistered(
            tldA,
            auctionKey,
            "auction1",
            expectedTokenId,
            1,
            winner_,
            seller_,
            expectedExpiry,
            winningBid,
            RENEWAL_PRICE,
            0,
            winningBid
        );
    }
}
