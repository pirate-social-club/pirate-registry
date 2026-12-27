// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @notice Counts visible characters and renders display text for V5 names.
/// Plain names use canonical lowercase ASCII LDH without `--` at positions 3-4.
/// `xn--` names are decoded per RFC 3492 and restricted to ASCII a-z, 0-9,
/// hyphen, and emoji (with at least one emoji, skin-tone modifiers, two-letter
/// regional flags, and keycap digits 0-9 + U+20E3). Returns 0 for refused names.
library NameLabel {
    uint256 private constant MAX = 0x7fffffff;

    /// @notice Validate a TLD label: canonical lowercase ASCII LDH (1..63 bytes)
    /// or any `xn--` label up to 63 bytes in any script. All other `--` at
    /// positions 3 and 4 are refused.
    function isValidTld(bytes memory tld) internal pure returns (bool) {
        uint256 len = tld.length;
        if (len == 0 || len > 63 || tld[0] == "-" || tld[len - 1] == "-") return false;
        for (uint256 i; i < len; ++i) {
            bytes1 c = tld[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "-")) return false;
        }
        if (len < 4 || tld[2] != "-" || tld[3] != "-") return true;
        return tld[0] == "x" && tld[1] == "n" && len > 4;
    }

    function visibleLength(bytes memory label) internal pure returns (uint256) {
        (uint256[] memory cp, uint256 n, bool encoded) = parse(label);
        if (!encoded) return n;
        (uint256 count,) = _count(cp, n);
        return count;
    }

    /// @notice The form people see, with U+FE0F restored so every emoji renders
    /// in colour. Empty when the name is refused.
    function display(bytes memory label) internal pure returns (string memory) {
        (string memory disp,,) = displayAndMetrics(label);
        return disp;
    }

    /// @notice Decode once to obtain display text (U+FE0F restored), visible
    /// character count, and SVG width units (1 per ASCII character, 2 per emoji).
    /// Returns ("", 0, 0) when the label is refused or not a plain/emoji name.
    function displayAndMetrics(bytes memory label)
        internal
        pure
        returns (string memory disp, uint256 visLen, uint256 widthUnits)
    {
        (uint256[] memory cp, uint256 n, bool encoded) = parse(label);
        if (!encoded) {
            if (n == 0) return ("", 0, 0);
            return (string(label), n, n);
        }
        (visLen, widthUnits) = _count(cp, n);
        if (visLen == 0) return ("", 0, 0);
        bytes memory out = new bytes(n * 7);
        uint256 o;
        for (uint256 i; i < n; ++i) {
            uint256 c = cp[i];
            if (c == 0x20e3) {
                o = _utf8(out, o, 0xfe0f);
                o = _utf8(out, o, c);
                continue;
            }
            o = _utf8(out, o, c);
            if (c > 0x7f && !_flag(c) && !_tone(c) && !(i + 1 < n && _tone(cp[i + 1]))) {
                o = _utf8(out, o, 0xfe0f);
            }
        }
        assembly ("memory-safe") {
            mstore(out, o)
        }
        disp = string(out);
    }

    function parse(bytes memory label) internal pure returns (uint256[] memory cp, uint256 n, bool encoded) {
        uint256 len = label.length;
        if (len == 0 || len > 63 || label[0] == "-" || label[len - 1] == "-") return (cp, 0, false);
        for (uint256 i; i < len; ++i) {
            bytes1 c = label[i];
            if (!((c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "-")) return (cp, 0, false);
        }
        if (len < 4 || label[2] != "-" || label[3] != "-") return (cp, len, false);
        if (label[0] != "x" || label[1] != "n" || len == 4) return (cp, 0, false);
        (cp, n) = _decode(label);
        encoded = true;
    }

    function _decode(bytes memory b) private pure returns (uint256[] memory cp, uint256 count) {
        uint256 len = b.length;
        cp = new uint256[](len - 4);
        uint256 d = len;
        while (d > 4 && b[d - 1] != "-") --d; // d - 1 is the last hyphen after the prefix, or d is 4
        uint256 p = 4;
        if (d > 4) {
            for (uint256 j = 4; j < d - 1; ++j) {
                cp[count++] = uint8(b[j]);
            }
            p = count == 0 ? 4 : d;
        }
        uint256 cur = 128;
        uint256 at;
        uint256 bias = 72;
        bool first = true;
        while (p < len) {
            uint256 old = at;
            uint256 w = 1;
            for (uint256 k = 36;; k += 36) {
                if (p >= len) return (cp, 0);
                uint256 c = uint8(b[p++]);
                uint256 v;
                if (c >= 97) v = c - 97;
                else if (c >= 48) v = c - 22;
                else return (cp, 0);
                at += v * w;
                if (at > MAX) return (cp, 0);
                uint256 t = k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias;
                if (v < t) break;
                w *= 36 - t;
                if (w > MAX) return (cp, 0);
            }
            uint256 n1 = count + 1;
            uint256 delta = first ? (at - old) / 700 : (at - old) / 2;
            first = false;
            delta += delta / n1;
            uint256 kk;
            while (delta > 455) {
                delta /= 35;
                kk += 36;
            }
            bias = kk + (36 * delta) / (delta + 38);
            cur += at / n1;
            at %= n1;
            if (cur > 0x10ffff || (cur >= 0xd800 && cur <= 0xdfff)) return (cp, 0);
            for (uint256 j = count; j > at; --j) {
                cp[j] = cp[j - 1];
            }
            cp[at++] = cur;
            ++count;
        }
    }

    function _count(uint256[] memory cp, uint256 n) private pure returns (uint256 count, uint256 units) {
        if (n == 0 || cp[0] == 45 || cp[n - 1] == 45 || (n > 3 && cp[2] == 45 && cp[3] == 45)) return (0, 0);
        bool emoji;
        for (uint256 i; i < n; ++i) {
            uint256 c = cp[i];
            ++count;
            if (c < 0x80) {
                if (c >= 48 && c <= 57 && i + 1 < n && cp[i + 1] == 0x20e3) {
                    ++i;
                    emoji = true;
                    units += 2;
                } else {
                    ++units;
                }
                continue;
            }
            emoji = true;
            units += 2;
            if (_flag(c)) {
                if (i + 1 >= n || !_flag(cp[i + 1])) return (0, 0);
                ++i;
                continue;
            }
            if (!_sign(c)) return (0, 0);
            if (i + 1 < n && _tone(cp[i + 1])) ++i;
        }
        if (!emoji) return (0, 0);
    }

    function _tone(uint256 c) private pure returns (bool) {
        return c >= 0x1f3fb && c <= 0x1f3ff;
    }

    function _flag(uint256 c) private pure returns (bool) {
        return c >= 0x1f1e6 && c <= 0x1f1ff;
    }

    function _sign(uint256 c) private pure returns (bool) {
        uint256 page = c >> 8;
        uint256 word;
        if (page == 0x0) word = 0x0000000000000000000042000000000000000000000000000000000000000000;
        else if (page == 0x21) word = 0x00000000000000000000060003f0000000000000000000000000000000000000;
        else if (page == 0x23) word = 0x070ffe000000800000000000000000000000000000000000000001000c000000;
        else if (page == 0x25) word = 0x780000000000000100400c000000000000000000000000000000000000000000;
        else if (page == 0x26) word = 0x27bf0600001ac13060030c831afc0000c8000169800fff050700c44d2132401f;
        else if (page == 0x27) word = 0x00000000000000008001000200e000000000001800b85090001801022054bf24;
        else if (page == 0x29) word = 0x0000000000000000000000000000000000000000000000000030000000000000;
        else if (page == 0x2b) word = 0x00000000000000000000000000000000000000000021000000000000180000e0;
        else if (page == 0x30) word = 0x0000000000000000000000000000000000000000000000002001000000000000;
        else if (page == 0x1f0) word = 0x0000000000008000000000000000000000000000000000000000000000000010;
        else if (page == 0x1f1) word = 0x00000000000000000000000007fe4000c0030000000000000000000000000000;
        else if (page == 0x1f3) word = 0x07b9ffffffffffffffffffffcecffffffffffffffffffffffffffff3ffffffff;
        else if (page == 0x1f4) word = 0xbfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff;
        else if (page == 0x1f5) word = 0xfc08810a700e001c1006013000613c8007f980ffffff7e003fffffffffffffff;
        else if (page == 0x1f6) word = 0xfff9fa3fffe7f83fffffffffffffffff000000000000ffffffffffffffffffff;
        else if (page == 0x1f7) word = 0xffffffff00000000000000000000000000000000000000000000000000000000;
        else if (page == 0x1f9) word = 0xffffffffffffffffffffffffffffffffffffffffffffffbff7fffffffffff000;
        else if (page == 0x1fa) word = 0xffffffffffffffffffffffffffffffffffffc000ff0000000000000000000000;
        return (word >> (c & 0xff)) & 1 == 1;
    }

    function _utf8(bytes memory out, uint256 o, uint256 c) private pure returns (uint256) {
        if (c < 0x80) {
            out[o++] = bytes1(uint8(c));
            return o;
        }
        if (c < 0x800) {
            out[o++] = bytes1(uint8(0xc0 | (c >> 6)));
        } else if (c < 0x10000) {
            out[o++] = bytes1(uint8(0xe0 | (c >> 12)));
            out[o++] = bytes1(uint8(0x80 | ((c >> 6) & 0x3f)));
        } else {
            out[o++] = bytes1(uint8(0xf0 | (c >> 18)));
            out[o++] = bytes1(uint8(0x80 | ((c >> 12) & 0x3f)));
            out[o++] = bytes1(uint8(0x80 | ((c >> 6) & 0x3f)));
        }
        out[o++] = bytes1(uint8(0x80 | (c & 0x3f)));
        return o;
    }
}
