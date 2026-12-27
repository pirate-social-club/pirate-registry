// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {NameLabel} from "./NameLabel.sol";
import {ISharedNameRegistryV5} from "./interfaces/ISharedNameRegistryV5.sol";

/// @notice Self-contained on-chain ERC-721 JSON and SVG metadata renderer for
/// SharedNameRegistryV5. Renders emoji names with restored U+FE0F colour
/// presentation; non-emoji punycode TLDs keep their ASCII address form so
/// rendered JSON and SVG never contain unescaped markup or control characters.
library SharedNameMetadataV5 {
    struct RenderData {
        string shownLabel;
        uint256 labelVisLen;
        uint256 labelUnits;
        string shownTld;
        uint256 dotTldUnits;
    }

    function render(string memory label, string memory tld, uint64 expiry, ISharedNameRegistryV5.Status state)
        internal
        pure
        returns (string memory)
    {
        RenderData memory d = _prepare(label, tld);
        string memory fullName = string.concat(d.shownLabel, ".", d.shownTld);
        string memory image =
            string.concat("data:image/svg+xml;base64,", Base64.encode(bytes(_svg(d, state, _formatUtcDate(expiry)))));
        string memory attrs = _attributes(d.shownTld, d.labelVisLen, _statusText(state), expiry);
        string memory json = string.concat(
            '{"name":"',
            fullName,
            '","description":"',
            fullName,
            ' on Handshake.","image":"',
            image,
            '","attributes":[',
            attrs,
            "]}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(bytes(json)));
    }

    function _prepare(string memory label, string memory tld) private pure returns (RenderData memory d) {
        (d.shownLabel, d.labelVisLen, d.labelUnits) = NameLabel.displayAndMetrics(bytes(label));
        if (d.labelVisLen == 0) {
            d.shownLabel = label;
            d.labelVisLen = bytes(label).length;
            d.labelUnits = d.labelVisLen;
        }
        uint256 tldVisLen;
        uint256 tldUnits;
        (d.shownTld, tldVisLen, tldUnits) = NameLabel.displayAndMetrics(bytes(tld));
        if (tldVisLen == 0) {
            d.shownTld = tld;
            tldUnits = bytes(tld).length;
        }
        d.dotTldUnits = 1 + tldUnits;
    }

    function _attributes(string memory shownTld, uint256 visLen, string memory statusText, uint64 expiry)
        private
        pure
        returns (string memory)
    {
        return string.concat(
            '{"trait_type":"TLD","value":"',
            shownTld,
            '"},{"display_type":"number","trait_type":"Length","value":',
            Strings.toString(visLen),
            '},{"trait_type":"Status","value":"',
            statusText,
            '"},{"display_type":"date","trait_type":"Expires","value":',
            Strings.toString(expiry),
            "}"
        );
    }

    function _svg(RenderData memory d, ISharedNameRegistryV5.Status state, string memory dateText)
        private
        pure
        returns (string memory)
    {
        string memory topText =
            state == ISharedNameRegistryV5.Status.Active ? string.concat("Expires ", dateText) : "Expired";
        string memory topColor = state == ISharedNameRegistryV5.Status.Active ? "#8B9095" : "#CBA748";
        return string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 390 390" width="390" height="390">',
            '<rect x=".5" y=".5" width="389" height="389" fill="#0A0A0A" stroke="#242424"/>',
            '<g font-family="ui-monospace,SFMono-Regular,Menlo,monospace"><text x="31" y="44" font-size="12" fill="',
            topColor,
            '">',
            topText,
            '</text><g font-weight="700"><text x="31" y="294" font-size="',
            Strings.toString(_fontSize(d.labelUnits)),
            '" fill="#D2D4D7">',
            d.shownLabel,
            '</text><text x="31" y="348" font-size="',
            Strings.toString(_fontSize(d.dotTldUnits)),
            '" fill="#8B9095">.',
            d.shownTld,
            "</text></g></g></svg>"
        );
    }

    function _fontSize(uint256 units) private pure returns (uint256) {
        return units <= 11 ? 47 : 546 / units;
    }

    function _statusText(ISharedNameRegistryV5.Status state) private pure returns (string memory) {
        if (state == ISharedNameRegistryV5.Status.Active) return "Active";
        if (state == ISharedNameRegistryV5.Status.Grace) return "Grace";
        if (state == ISharedNameRegistryV5.Status.Released) return "Released";
        return "Unknown";
    }

    /// @dev Civil-from-days proleptic Gregorian calendar conversion to `YYYY-MM-DD`.
    function _formatUtcDate(uint64 timestamp) private pure returns (string memory) {
        uint256 z = uint256(timestamp) / 86400 + 719468;
        uint256 era = z / 146097;
        uint256 doe = z - era * 146097;
        uint256 yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
        uint256 y = yoe + era * 400;
        uint256 doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        uint256 mp = (5 * doy + 2) / 153;
        uint256 d = doy - (153 * mp + 2) / 5 + 1;
        uint256 m = mp < 10 ? mp + 3 : mp - 9;
        if (m <= 2) y += 1;
        return string.concat(Strings.toString(y), "-", _twoDigits(m), "-", _twoDigits(d));
    }

    function _twoDigits(uint256 value) private pure returns (string memory) {
        return value < 10 ? string.concat("0", Strings.toString(value)) : Strings.toString(value);
    }
}
