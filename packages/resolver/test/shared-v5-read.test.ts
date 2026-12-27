import assert from 'node:assert/strict';
import { test } from 'node:test';
import { sharedNameKeyFor, sharedNamespaceIdFor, sharedTokenIdFor } from '../src/shared-keys.ts';
import {
  displayNameLabelV5, isValidSharedTldV5, requireCanonicalSharedLabelV5, requireCanonicalSharedTldV5,
  sharedNameKeyForV5, sharedNamespaceIdForV5, sharedTokenIdForV5, visibleLengthV5,
} from '../src/shared-keys-v5.ts';
import {
  sharedRegistryV5Abi, sharedRegistryV5Build, sharedRegistryV5Immutables, sharedRegistryV5Sizes,
} from '../src/shared-v5-build.ts';
import { parseSharedRegistrySourceV5, sharedSourceSha256V5 } from '../src/shared-v5-source.ts';

test('V5 identity keys preserve V4 values for plain names and allow emoji labels and xn-- TLDs', () => {
  assert.equal(sharedNamespaceIdForV5('pirate'), sharedNamespaceIdFor('pirate'));
  const pirateNs = sharedNamespaceIdForV5('pirate');
  assert.equal(sharedNameKeyForV5(pirateNs, 'nightowl'), sharedNameKeyFor(pirateNs, 'nightowl'));
  assert.equal(
    sharedTokenIdForV5(sharedNameKeyForV5(pirateNs, 'nightowl'), 1n),
    sharedTokenIdFor(sharedNameKeyFor(pirateNs, 'nightowl'), 1n),
  );

  // Emoji names: visibleLength counts visible glyphs, not ASCII bytes.
  assert.equal(visibleLengthV5('nightowl'), 8);
  assert.equal(visibleLengthV5('xn--qg8h'), 1);
  assert.equal(displayNameLabelV5('xn--qg8h'), '🌊\ufe0f');
  assert.equal(visibleLengthV5('xn--r7hz259nkba10bxc02ir9c'), 7);
  assert.equal(visibleLengthV5('xn--r7hz259nkba10bxcg75wozd'), 8);
  assert.equal(visibleLengthV5('xn--1-2sn360a5p05cja68nfd94cbwhy35e'), 8);
  assert.equal(displayNameLabelV5('xn--1-2sn360a5p05cja68nfd94cbwhy35e'), '🌊\ufe0f🔥\ufe0f❤️🇳🇱👍🏽1️⃣🎧\ufe0f🌙\ufe0f');
  assert.equal(visibleLengthV5('xn--1-2sn79w2xa4388nla07qpdx1dncvem88f85a00gzshxprzhai6gta8d13c'), 19);

  // Refused labels: non-emoji punycode, empty xn--, non-xn double hyphen, hyphens at ends.
  for (const bad of ['', '-', 'a-', '-a', 'ab--cd', 'xn--', 'xn--80ak6aa92e', 'xn--a', 'xn--qg8h-', 'UPPER']) {
    assert.equal(visibleLengthV5(bad), 0, `expected refusal for ${bad}`);
    assert.equal(displayNameLabelV5(bad), '');
    assert.throws(() => requireCanonicalSharedLabelV5(bad), /label_invalid/);
  }

  // TLDs: any xn--* TLD up to 63 chars allowed (emoji or other scripts), other `--` at 3-4 refused.
  assert.equal(isValidSharedTldV5('harbor'), true);
  assert.equal(isValidSharedTldV5('xn--qg8h'), true);
  assert.equal(isValidSharedTldV5('xn--80ak6aa92e'), true);
  assert.equal(isValidSharedTldV5('xn--'), false);
  assert.equal(isValidSharedTldV5('ab--cd'), false);
  assert.doesNotThrow(() => requireCanonicalSharedTldV5('xn--80ak6aa92e'));
  assert.throws(() => requireCanonicalSharedTldV5('ab--cd'), /label_invalid/);
});

test('V5 compiled ABI bundle, sizes, immutables, and source parser validate cleanly', () => {
  assert.ok(sharedRegistryV5Abi.length > 50);
  assert.ok(sharedRegistryV5Sizes.runtimeBytes <= 524_288);
  assert.ok(sharedRegistryV5Sizes.completeInitCodeBytes <= 548_864);
  assert.ok(sharedRegistryV5Immutables.paymentTokenOffsets.length >= 1);

  const source = {
    schema: 'pirate.shared-registry-source/5',
    protocolVersion: 5,
    sourceCommit: '491fc951020cfc4d83d860e982bf73c50f9e0112',
    sourceSha256: sharedRegistryV5Build.sourceSha256,
    abiSha256: sharedRegistryV5Build.abiSha256,
    chainId: 4326,
    registry: '0x1111111111111111111111111111111111111111',
    runtimeCodeHash: '0x' + 'aa'.repeat(32),
    deployment: {
      blockNumber: '1',
      blockHash: '0x' + '11'.repeat(32),
      transactionHash: '0x' + '22'.repeat(32),
    },
    constructor: {
      admin: '0x2222222222222222222222222222222222222222',
      paymentToken: '0x3333333333333333333333333333333333333333',
      treasury: '0x4444444444444444444444444444444444444444',
    },
  };
  const parsed = parseSharedRegistrySourceV5(source);
  assert.equal(parsed.protocolVersion, 5);
  assert.equal(sharedSourceSha256V5(source).length, 64);

  // V4 schema is rejected by V5 parser.
  assert.throws(() => parseSharedRegistrySourceV5({ ...source, schema: 'pirate.shared-registry-source/4', protocolVersion: 4 }));
});
