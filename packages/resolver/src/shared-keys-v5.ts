import { encodeAbiParameters, keccak256, stringToHex, type Hex } from 'viem';
import { requireShared } from './shared-errors.ts';
import { requireSharedKey, SHARED_IDENTITY_DOMAINS, sharedTokenIdFor } from './shared-keys.ts';

export { requireSharedKey, SHARED_IDENTITY_DOMAINS };

const MAX_PUNYCODE = 0x7fffffff;

// Exact 18-page emoji bitmap table mirrored from src/NameLabel.sol.
const EMOJI_PAGES = new Map<number, bigint>([
  [0x0, 0x0000000000000000000042000000000000000000000000000000000000000000n],
  [0x21, 0x00000000000000000000060003f0000000000000000000000000000000000000n],
  [0x23, 0x070ffe000000800000000000000000000000000000000000000001000c000000n],
  [0x25, 0x780000000000000100400c000000000000000000000000000000000000000000n],
  [0x26, 0x27bf0600001ac13060030c831afc0000c8000169800fff050700c44d2132401fn],
  [0x27, 0x00000000000000008001000200e000000000001800b85090001801022054bf24n],
  [0x29, 0x0000000000000000000000000000000000000000000000000030000000000000n],
  [0x2b, 0x00000000000000000000000000000000000000000021000000000000180000e0n],
  [0x30, 0x0000000000000000000000000000000000000000000000002001000000000000n],
  [0x1f0, 0x0000000000008000000000000000000000000000000000000000000000000010n],
  [0x1f1, 0x00000000000000000000000007fe4000c0030000000000000000000000000000n],
  [0x1f3, 0x07b9ffffffffffffffffffffcecffffffffffffffffffffffffffff3ffffffffn],
  [0x1f4, 0xbfffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffn],
  [0x1f5, 0xfc08810a700e001c1006013000613c8007f980ffffff7e003fffffffffffffffn],
  [0x1f6, 0xfff9fa3fffe7f83fffffffffffffffff000000000000ffffffffffffffffffffn],
  [0x1f7, 0xffffffff00000000000000000000000000000000000000000000000000000000n],
  [0x1f9, 0xffffffffffffffffffffffffffffffffffffffffffffffbff7fffffffffff000n],
  [0x1fa, 0xffffffffffffffffffffffffffffffffffffc000ff0000000000000000000000n],
]);

const isTone = (c: number) => c >= 0x1f3fb && c <= 0x1f3ff;
const isFlag = (c: number) => c >= 0x1f1e6 && c <= 0x1f1ff;
const isEmojiSign = (c: number) => (((EMOJI_PAGES.get(c >> 8) ?? 0n) >> BigInt(c & 0xff)) & 1n) === 1n;

function decodePunycode(label: string): number[] | null {
  const len = label.length;
  const out: number[] = [];
  let d = len;
  while (d > 4 && label.charCodeAt(d - 1) !== 45) --d;
  let p = 4;
  if (d > 4) {
    for (let j = 4; j < d - 1; ++j) out.push(label.charCodeAt(j));
    p = out.length === 0 ? 4 : d;
  }
  let cur = 128;
  let at = 0;
  let bias = 72;
  let first = true;
  while (p < len) {
    const old = at;
    let w = 1;
    for (let k = 36; ; k += 36) {
      if (p >= len) return null;
      const c = label.charCodeAt(p++);
      const v = c >= 97 && c <= 122 ? c - 97 : c >= 48 && c <= 57 ? c - 22 : 99;
      if (v >= 36) return null;
      at += v * w;
      if (at > MAX_PUNYCODE) return null;
      const t = k <= bias ? 1 : k >= bias + 26 ? 26 : k - bias;
      if (v < t) break;
      w *= 36 - t;
      if (w > MAX_PUNYCODE) return null;
    }
    const n1 = out.length + 1;
    let delta = first ? Math.floor((at - old) / 700) : Math.floor((at - old) / 2);
    first = false;
    delta += Math.floor(delta / n1);
    let kk = 0;
    while (delta > 455) {
      delta = Math.floor(delta / 35);
      kk += 36;
    }
    bias = kk + Math.floor((36 * delta) / (delta + 38));
    cur += Math.floor(at / n1);
    at %= n1;
    if (cur > 0x10ffff || (cur >= 0xd800 && cur <= 0xdfff)) return null;
    out.splice(at++, 0, cur);
  }
  return out;
}

function countEmojiCodePoints(cp: number[]): number {
  const n = cp.length;
  if (n === 0 || cp[0] === 45 || cp[n - 1] === 45 || (n > 3 && cp[2] === 45 && cp[3] === 45)) return 0;
  let count = 0;
  let emoji = false;
  for (let i = 0; i < n; ++i) {
    const c = cp[i]!;
    ++count;
    if (c < 0x80) {
      if (c >= 48 && c <= 57 && i + 1 < n && cp[i + 1] === 0x20e3) {
        ++i;
        emoji = true;
      }
      continue;
    }
    emoji = true;
    if (isFlag(c)) {
      if (i + 1 >= n || !isFlag(cp[i + 1]!)) return 0;
      ++i;
      continue;
    }
    if (!isEmojiSign(c)) return 0;
    if (i + 1 < n && isTone(cp[i + 1]!)) ++i;
  }
  return emoji ? count : 0;
}

/** Validate a V5 TLD: canonical lowercase ASCII LDH or any `xn--` TLD up to 63 chars. */
export function isValidSharedTldV5(tld: string): boolean {
  if (typeof tld !== 'string' || tld.length < 1 || tld.length > 63) return false;
  if (/[^a-z0-9-]/.test(tld) || tld.startsWith('-') || tld.endsWith('-')) return false;
  if (tld.length < 4 || tld[2] !== '-' || tld[3] !== '-') return true;
  return tld.startsWith('xn--') && tld.length > 4;
}

/** Mirror of `NameLabel.visibleLength`: returns visible character count, or 0 if refused. */
export function visibleLengthV5(label: string): number {
  if (typeof label !== 'string' || label.length < 1 || label.length > 63) return 0;
  if (/[^a-z0-9-]/.test(label) || label.startsWith('-') || label.endsWith('-')) return 0;
  if (label.length < 4 || label[2] !== '-' || label[3] !== '-') return label.length;
  if (!label.startsWith('xn--') || label.length === 4) return 0;
  const cp = decodePunycode(label);
  return cp ? countEmojiCodePoints(cp) : 0;
}

/** Mirror of `NameLabel.display`: display form with U+FE0F colour restored, or "" if refused. */
export function displayNameLabelV5(label: string): string {
  const vis = visibleLengthV5(label);
  if (vis === 0) return '';
  if (!label.startsWith('xn--')) return label;
  const cp = decodePunycode(label)!;
  let out = '';
  for (let i = 0; i < cp.length; ++i) {
    const c = cp[i]!;
    if (c === 0x20e3) {
      out += '\ufe0f\u20e3';
      continue;
    }
    out += String.fromCodePoint(c);
    if (c > 0x7f && !isFlag(c) && !isTone(c) && !(i + 1 < cp.length && isTone(cp[i + 1]!))) {
      out += '\ufe0f';
    }
  }
  return out;
}

export function requireCanonicalSharedTldV5(tld: string): void {
  requireShared(isValidSharedTldV5(tld), 'label_invalid', 'expected canonical V5 TLD (plain LDH or xn--*)');
}

export function requireCanonicalSharedLabelV5(label: string): number {
  const len = visibleLengthV5(label);
  requireShared(len > 0, 'label_invalid', 'expected canonical V5 label (plain LDH or xn-- emoji)');
  return len;
}

export function sharedNamespaceIdForV5(tld: string): Hex {
  requireCanonicalSharedTldV5(tld);
  return keccak256(encodeAbiParameters([{ type: 'bytes32' }, { type: 'bytes32' }],
    [SHARED_IDENTITY_DOMAINS.namespace, keccak256(stringToHex(tld))]));
}

export function sharedNameKeyForV5(namespaceId: Hex, label: string): Hex {
  requireSharedKey(namespaceId);
  requireCanonicalSharedLabelV5(label);
  return keccak256(encodeAbiParameters([{ type: 'bytes32' }, { type: 'bytes32' }, { type: 'bytes32' }],
    [SHARED_IDENTITY_DOMAINS.name, namespaceId, keccak256(stringToHex(label))]));
}

export const sharedTokenIdForV5 = sharedTokenIdFor;
