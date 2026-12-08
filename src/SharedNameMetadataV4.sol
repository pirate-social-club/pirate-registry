// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";
import {Strings} from "@openzeppelin/contracts/utils/Strings.sol";
import {ISharedNameRegistryV4} from "./interfaces/ISharedNameRegistryV4.sol";

/// @notice Self-contained on-chain ERC-721 JSON and SVG metadata renderer for
/// SharedNameRegistryV4. Labels and TLDs are restricted to canonical lowercase
/// ASCII `[a-z0-9-]`, so rendered JSON and SVG contain no untrusted markup or
/// external DNS/HTTP dependencies.
library SharedNameMetadataV4 {
    function render(
        string memory label,
        string memory tld,
        uint64 generation,
        uint64 expiry,
        ISharedNameRegistryV4.Status state
    ) internal pure returns (string memory) {
        string memory fullName = string.concat(label, ".", tld);
        string memory statusText = _statusText(state);
        string memory image = string.concat(
            "data:image/svg+xml;base64,",
            Base64.encode(bytes(_svg(label, tld, fullName, statusText, state, _formatUtcDate(expiry))))
        );
        string memory attrs = _attributes(tld, label, statusText, expiry, generation);
        string memory json = string.concat(
            '{"name":"',
            fullName,
            '","description":"Pirate Shared Names ERC-721 registration for ',
            fullName,
            '.","image":"',
            image,
            '","attributes":[',
            attrs,
            "]}"
        );
        return string.concat("data:application/json;base64,", Base64.encode(bytes(json)));
    }

    function _attributes(
        string memory tld,
        string memory label,
        string memory statusText,
        uint64 expiry,
        uint64 generation
    ) private pure returns (string memory) {
        return string.concat(
            '{"trait_type":"TLD","value":"',
            tld,
            '"},{"trait_type":"Label","value":"',
            label,
            '"},{"trait_type":"Status","value":"',
            statusText,
            '"},{"display_type":"date","trait_type":"Expires","value":',
            Strings.toString(expiry),
            '},{"display_type":"number","trait_type":"Generation","value":',
            Strings.toString(generation),
            "}"
        );
    }

    function _svg(
        string memory label,
        string memory tld,
        string memory fullName,
        string memory statusText,
        ISharedNameRegistryV4.Status state,
        string memory dateText
    ) private pure returns (string memory) {
        string memory accent = _statusColor(state);
        string memory nameMarkup = _nameMarkup(label, tld, fullName);
        return string.concat(
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 600 600" width="600" height="600">',
            '<rect width="600" height="600" rx="28" fill="#0b0d12"/>',
            '<rect x="20" y="20" width="560" height="560" rx="20" fill="none" stroke="#242936" stroke-width="2"/>',
            '<text x="48" y="76" fill="#8b949e" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="18" letter-spacing="2">PIRATE SHARED NAMES</text>',
            '<text x="552" y="76" text-anchor="end" fill="',
            accent,
            '" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="18">',
            statusText,
            "</text>",
            nameMarkup,
            '<text x="300" y="536" text-anchor="middle" fill="#8b949e" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="18">Expires ',
            dateText,
            "</text></svg>"
        );
    }

    /// @dev Fits any valid canonical name (up to 63-byte label + "." + 63-byte TLD)
    /// inside the 504 px inner width of the 600 px viewBox without clipping.
    function _nameMarkup(string memory label, string memory tld, string memory fullName)
        private
        pure
        returns (string memory)
    {
        uint256 fullLen = bytes(fullName).length;
        if (fullLen <= 28) {
            return string.concat(
                '<text x="300" y="312" text-anchor="middle" fill="#f0f6fc" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="',
                _singleLineFontSize(fullLen),
                '" font-weight="700">',
                fullName,
                "</text>"
            );
        }
        string memory dotTld = string.concat(".", tld);
        return string.concat(
            '<text x="300" y="292" text-anchor="middle" fill="#f0f6fc" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="',
            _splitLineFontSize(bytes(label).length),
            '" font-weight="700">',
            label,
            '</text><text x="300" y="336" text-anchor="middle" fill="#c9d1d9" font-family="ui-monospace,SFMono-Regular,Menlo,monospace" font-size="',
            _splitLineFontSize(bytes(dotTld).length),
            '" font-weight="700">',
            dotTld,
            "</text>"
        );
    }

    function _singleLineFontSize(uint256 len) private pure returns (string memory) {
        if (len <= 14) return "42";
        if (len <= 22) return "30";
        return "24";
    }

    function _splitLineFontSize(uint256 len) private pure returns (string memory) {
        if (len <= 16) return "36";
        if (len <= 24) return "26";
        if (len <= 36) return "18";
        if (len <= 48) return "14";
        return "11";
    }

    function _statusText(ISharedNameRegistryV4.Status state) private pure returns (string memory) {
        if (state == ISharedNameRegistryV4.Status.Active) return "Active";
        if (state == ISharedNameRegistryV4.Status.Grace) return "Grace";
        if (state == ISharedNameRegistryV4.Status.Released) return "Released";
        return "Unknown";
    }

    function _statusColor(ISharedNameRegistryV4.Status state) private pure returns (string memory) {
        if (state == ISharedNameRegistryV4.Status.Active) return "#58a6ff";
        if (state == ISharedNameRegistryV4.Status.Grace) return "#d29922";
        return "#f85149";
    }

    /// @dev Civil-from-days proleptic Gregorian calendar conversion to `YYYY-MM-DD UTC`.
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
        return string.concat(Strings.toString(y), "-", _twoDigits(m), "-", _twoDigits(d), " UTC");
    }

    function _twoDigits(uint256 value) private pure returns (string memory) {
        return value < 10 ? string.concat("0", Strings.toString(value)) : Strings.toString(value);
    }
}
