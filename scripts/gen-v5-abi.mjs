// Regenerates V5 compiled ABI, build fingerprints, immutable offsets and
// MegaETH size verification from actual solc 0.8.30 artifacts.
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { encodeAbiParameters } from 'viem';
import { requireSharedCompilerProfile } from './verify-shared-release.ts';

const MEGAETH_MAX_RUNTIME_BYTES = 524_288;
const MEGAETH_MAX_INITCODE_BYTES = 548_864;
const ETHEREUM_EIP170_BYTES = 24_576;

const sha256 = bytes => createHash('sha256').update(bytes).digest('hex');
const load = path => JSON.parse(readFileSync(new URL(`../out/${path}`, import.meta.url), 'utf8'));

const implementation = load('SharedNameRegistryV5.sol/SharedNameRegistryV5.json');
const contractInterface = load('ISharedNameRegistryV5.sol/ISharedNameRegistryV5.json');
const metadata = typeof implementation.metadata === 'string'
  ? JSON.parse(implementation.metadata) : implementation.metadata;
requireSharedCompilerProfile(metadata);

const normalize = value => {
  if (Array.isArray(value)) return value.map(normalize);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.entries(value)
      .filter(([key]) => key !== 'internalType' && key !== 'name')
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([key, child]) => [key, normalize(child)]));
  }
  return value;
};
for (const entry of contractInterface.abi) {
  const match = implementation.abi.find(candidate => candidate.type === entry.type && candidate.name === entry.name
    && JSON.stringify(normalize(candidate)) === JSON.stringify(normalize(entry)));
  if (!match) throw new Error(`V5 interface entry absent or mismatched: ${entry.type} ${entry.name}`);
}

const sourceBytes = readFileSync(new URL('../src/SharedNameRegistryV5.sol', import.meta.url));
const abi = implementation.abi;
const initCodeHex = implementation.bytecode.object;
const runtimeHex = implementation.deployedBytecode.object;
const initCodeBytes = Buffer.from(initCodeHex.slice(2), 'hex');
const runtimeBytes = Buffer.from(runtimeHex.slice(2), 'hex');

// Complete deployment initcode includes the constructor args (admin, paymentToken, treasury, 3 checkers, threshold).
const constructorArgsHex = encodeAbiParameters(
  [{ type: 'address' }, { type: 'address' }, { type: 'address' }, { type: 'address[]' }, { type: 'uint8' }],
  [
    '0x0000000000000000000000000000000000000001',
    '0x0000000000000000000000000000000000000002',
    '0x0000000000000000000000000000000000000003',
    [
      '0x0000000000000000000000000000000000000004',
      '0x0000000000000000000000000000000000000005',
      '0x0000000000000000000000000000000000000006',
    ],
    2,
  ],
);
const constructorArgsBytes = (constructorArgsHex.length - 2) / 2;
const completeInitCodeBytes = initCodeBytes.length + constructorArgsBytes;

if (runtimeBytes.length > MEGAETH_MAX_RUNTIME_BYTES) {
  throw new Error(`V5 runtime ${runtimeBytes.length} exceeds MegaETH limit ${MEGAETH_MAX_RUNTIME_BYTES}`);
}
if (completeInitCodeBytes > MEGAETH_MAX_INITCODE_BYTES) {
  throw new Error(`V5 complete initcode ${completeInitCodeBytes} exceeds MegaETH limit ${MEGAETH_MAX_INITCODE_BYTES}`);
}

const refs = implementation.deployedBytecode.immutableReferences ?? {};
const entries = Object.entries(refs)
  .map(([id, slots]) => ({ id: Number(id), slots }))
  .sort((a, b) => a.id - b.id);
if (entries.length !== 6) throw new Error(`expected 6 V5 immutable reference groups, found ${entries.length}`);
for (const group of entries) {
  for (const slot of group.slots) {
    if (slot.length !== 32 || slot.start < 0 || slot.start + 32 > runtimeBytes.length) {
      throw new Error(`unexpected immutable slot in group ${group.id}: ${JSON.stringify(slot)}`);
    }
  }
}
const singleGroups = entries.slice(0, 5);
const paymentGroup = entries[5];
if (!singleGroups.every(g => g.slots.length === 1) || paymentGroup.slots.length < 1) {
  throw new Error('unexpected V5 immutable layout');
}
// OpenZeppelin EIP712 declares immutables in exact AST order:
// _cachedDomainSeparator, _cachedChainId, _cachedThis, _hashedName, _hashedVersion.
const immutables = {
  paymentTokenOffsets: paymentGroup.slots.map(s => s.start),
  domainSeparatorOffset: singleGroups[0].slots[0].start,
  chainIdOffset: singleGroups[1].slots[0].start,
  verifyingContractOffset: singleGroups[2].slots[0].start,
  hashedNameOffset: singleGroups[3].slots[0].start,
  hashedVersionOffset: singleGroups[4].slots[0].start,
};

const template = Buffer.from(runtimeBytes);
for (const group of entries) {
  for (const { start, length } of group.slots) template.fill(0, start, start + length);
}

const build = {
  sourceSha256: sha256(sourceBytes),
  abiSha256: sha256(JSON.stringify(abi)),
  initCodeSha256: sha256(initCodeBytes),
  runtimeTemplateSha256: sha256(template),
  initCodeBytes: initCodeBytes.length,
  constructorArgsBytes,
  completeInitCodeBytes,
  runtimeBytes: runtimeBytes.length,
};

const sizes = {
  runtimeBytes: runtimeBytes.length,
  megaEthMaxRuntimeBytes: MEGAETH_MAX_RUNTIME_BYTES,
  runtimeMarginBytes: MEGAETH_MAX_RUNTIME_BYTES - runtimeBytes.length,
  creationCodeBytes: initCodeBytes.length,
  constructorArgsBytes,
  completeInitCodeBytes,
  megaEthMaxInitCodeBytes: MEGAETH_MAX_INITCODE_BYTES,
  initCodeMarginBytes: MEGAETH_MAX_INITCODE_BYTES - completeInitCodeBytes,
  ethereumEip170Bytes: ETHEREUM_EIP170_BYTES,
  exceedsEthereumEip170: runtimeBytes.length > ETHEREUM_EIP170_BYTES,
  deltaVsEthereumEip170Bytes: runtimeBytes.length - ETHEREUM_EIP170_BYTES,
};

const bundle = {
  schema: 'pirate.shared-registry-v5-abi/1',
  protocolVersion: 5,
  ...build,
  immutables,
  sizes,
  abi,
};

mkdirSync(new URL('../packages/resolver/abi/', import.meta.url), { recursive: true });
writeFileSync(
  new URL('../packages/resolver/abi/shared-name-registry-v5.json', import.meta.url),
  `${JSON.stringify(bundle, null, 2)}\n`,
);
writeFileSync(
  new URL('../packages/resolver/src/shared-v5-build.ts', import.meta.url),
  `// Generated by scripts/gen-v5-abi.mjs from actual solc 0.8.30 artifacts. Do not edit.\n`
  + `export const sharedRegistryV5Build = Object.freeze(${JSON.stringify(build, null, 2)});\n`
  + `export const sharedRegistryV5Immutables = Object.freeze({\n`
  + `  paymentTokenOffsets: Object.freeze(${JSON.stringify(immutables.paymentTokenOffsets)}),\n`
  + `  domainSeparatorOffset: ${immutables.domainSeparatorOffset},\n`
  + `  chainIdOffset: ${immutables.chainIdOffset},\n`
  + `  verifyingContractOffset: ${immutables.verifyingContractOffset},\n`
  + `  hashedNameOffset: ${immutables.hashedNameOffset},\n`
  + `  hashedVersionOffset: ${immutables.hashedVersionOffset},\n`
  + `});\n`
  + `export const sharedRegistryV5Sizes = Object.freeze(${JSON.stringify(sizes, null, 2)});\n`
  + `export const sharedRegistryV5Abi = ${JSON.stringify(abi, null, 2)} as const;\n`,
);
console.log(JSON.stringify({ entries: abi.length, ...build, sizes }, null, 2));
