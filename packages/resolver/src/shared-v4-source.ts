import { createHash } from 'node:crypto';
import {
  bytesToHex, encodeAbiParameters, encodeDeployData, getAddress, getContractAddress, hexToBytes, keccak256, stringToHex,
  type Abi, type Address, type Hex,
} from 'viem';
import { PinnedReader } from './evm.ts';
import { requireShared } from './shared-errors.ts';

/** Release fingerprints from the qualified solc 0.8.30 artifact at 06606e5.
 * The template contains immutable slots and is distinct from deployed code. */
export const sharedRegistryV4Build = Object.freeze({
  sourceCommit: '06606e5489a37bd41b67abbd5554bb183682d4c7',
  sourceSha256: 'c4e5c6f247255dcd11575ed59d16ce2fa53408aba2aa132642ca0679982c3302',
  abiSha256: '101acd9f82834c63c1a20310d40f5bda86391399bb18f6218c8c9b55949472b4',
  initCodeSha256: 'd420ea468678c784a833b2229f9550fd17cbc92f7211cedd0f28463772bd817e',
  runtimeTemplateSha256: '01fde05c6eca834ff85f7aa82a5ec44dee852937a25e03b9b489ba253a2a2957',
});
// Compiler immutable references grouped by the production declarations.
const paymentTokenOffsets = [1547, 3563, 3764, 5045, 11173];
const sha = (bytes: string | Uint8Array) => createHash('sha256').update(bytes).digest('hex');

export interface SharedRegistrySourceV4 {
  schema: 'pirate.shared-registry-source/4';
  protocolVersion: 4;
  sourceCommit: string;
  sourceSha256: string;
  abiSha256: string;
  chainId: 31337 | 6343;
  registry: Address;
  runtimeCodeHash: Hex;
  deployment: { blockNumber: string; blockHash: Hex; transactionHash: Hex };
  constructor: { admin: Address; paymentToken: Address; treasury: Address };
}

export interface SharedV4SourceOptions {
  source: unknown;
  /** Supplied by the owning release selection, independent of the RPC and request. */
  expectedSourceSha256: string;
  abi: Abi;
  initCode: Hex;
  rpcUrl: string;
  maxAgeSeconds: number;
  now?: () => bigint;
}

function fields(value: unknown, expected: string[]) {
  requireShared(value !== null && typeof value === 'object' && !Array.isArray(value),
    'source_invalid', 'expected V4 source object');
  const row = value as Record<string, unknown>;
  const keys = Object.keys(row);
  requireShared(keys.length === expected.length && expected.every(key => Object.hasOwn(row, key)),
    'source_invalid', 'unexpected or missing V4 source field');
  return row;
}

function digest(value: unknown): Hex {
  requireShared(typeof value === 'string' && /^0x[0-9a-f]{64}(?![\s\S])/.test(value)
    && BigInt(value) !== 0n, 'source_invalid', 'expected nonzero canonical digest');
  return value as Hex;
}

function address(value: unknown): Address {
  requireShared(typeof value === 'string' && /^0x[0-9a-fA-F]{40}(?![\s\S])/.test(value)
    && BigInt(value) !== 0n, 'source_invalid', 'expected nonzero address');
  const canonical = getAddress(value);
  requireShared(value === value.toLowerCase() || value === canonical, 'source_invalid', 'wrong address checksum');
  return canonical;
}

export function parseSharedRegistrySourceV4(value: unknown): SharedRegistrySourceV4 {
  const row = fields(value, ['schema', 'protocolVersion', 'sourceCommit', 'sourceSha256', 'abiSha256',
    'chainId', 'registry', 'runtimeCodeHash', 'deployment', 'constructor']);
  const { sourceCommit, sourceSha256, abiSha256 } = sharedRegistryV4Build;
  requireShared(row.schema === 'pirate.shared-registry-source/4' && row.protocolVersion === 4
    && row.sourceCommit === sourceCommit && row.sourceSha256 === sourceSha256 && row.abiSha256 === abiSha256,
    'source_invalid', 'unselected V4 release');
  requireShared(row.chainId === 31337 || row.chainId === 6343, 'chain_not_allowed', 'unsupported V4 chain');
  const deployment = fields(row.deployment, ['blockNumber', 'blockHash', 'transactionHash']);
  const blockNumber = deployment.blockNumber;
  requireShared(typeof blockNumber === 'string' && /^(0|[1-9][0-9]{0,19})(?![\s\S])/.test(blockNumber)
    && BigInt(blockNumber) <= 0xffffffffffffffffn, 'source_invalid', 'invalid deployment block');
  const constructor = fields(row.constructor, ['admin', 'paymentToken', 'treasury']);
  return { schema: row.schema, protocolVersion: 4, sourceCommit, sourceSha256, abiSha256,
    chainId: row.chainId, registry: address(row.registry), runtimeCodeHash: digest(row.runtimeCodeHash),
    deployment: { blockNumber, blockHash: digest(deployment.blockHash), transactionHash: digest(deployment.transactionHash) },
    constructor: { admin: address(constructor.admin), paymentToken: address(constructor.paymentToken),
      treasury: address(constructor.treasury) } };
}

export function sharedSourceSha256V4(value: unknown) {
  return sha(JSON.stringify(parseSharedRegistrySourceV4(value)));
}

function verifyRuntime(code: Hex, source: SharedRegistrySourceV4) {
  requireShared(typeof code === 'string' && code.length === 2 + 2 * 24545 && /^0x[0-9a-fA-F]+$/.test(code)
    && keccak256(code) === source.runtimeCodeHash, 'code_mismatch', 'V4 deployed runtime differs');
  const data = hexToBytes(code);
  const addressWord = (value: Address) => encodeAbiParameters([{ type: 'address' }], [value]);
  const chainWord = encodeAbiParameters([{ type: 'uint256' }], [BigInt(source.chainId)]);
  const nameHash = keccak256(stringToHex('PirateSharedNames'));
  const versionHash = keccak256(stringToHex('4'));
  const domainHash = keccak256(encodeAbiParameters(
    [{ type: 'bytes32' }, { type: 'bytes32' }, { type: 'bytes32' }, { type: 'uint256' }, { type: 'address' }],
    [keccak256(stringToHex('EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)')),
      nameHash, versionHash, BigInt(source.chainId), source.registry],
  ));
  const word = (offset: number, expected: Hex) => {
    requireShared(bytesToHex(data.subarray(offset, offset + 32)) === expected.toLowerCase(),
      'code_mismatch', 'V4 immutable value differs from deployment');
    data.fill(0, offset, offset + 32);
  };
  for (const offset of paymentTokenOffsets) word(offset, addressWord(source.constructor.paymentToken));
  word(19068, addressWord(source.registry));
  word(19110, chainWord);
  word(19152, domainHash);
  word(19233, nameHash);
  word(19273, versionHash);
  requireShared(sha(data) === sharedRegistryV4Build.runtimeTemplateSha256,
    'code_mismatch', 'runtime differs outside V4 immutables');
}

export async function verifySharedSourceV4(options: SharedV4SourceOptions) {
  const source = parseSharedRegistrySourceV4(options.source);
  Object.freeze(source.deployment);
  Object.freeze(source.constructor);
  Object.freeze(source);
  const selectionSha256 = sha(JSON.stringify(source));
  requireShared(selectionSha256 === options.expectedSourceSha256, 'source_mismatch', 'selected V4 profile differs');
  const abi = structuredClone(options.abi);
  requireShared(sha(JSON.stringify(abi)) === source.abiSha256, 'abi_mismatch', 'compiled V4 ABI differs');
  const initCode = options.initCode;
  requireShared(typeof initCode === 'string' && initCode.length === 2 + 2 * 26050 && /^0x[0-9a-f]+$/.test(initCode)
    && sha(hexToBytes(initCode)) === sharedRegistryV4Build.initCodeSha256,
    'source_mismatch', 'compiled V4 creation code differs');
  const calldata = encodeDeployData({ abi, bytecode: initCode,
    args: [source.constructor.admin, source.constructor.paymentToken, source.constructor.treasury] });
  const maxAge = options.maxAgeSeconds;
  requireShared(Number.isSafeInteger(maxAge) && maxAge > 0 && maxAge <= 5400,
    'source_invalid', 'invalid explicit V4 safe-block age');
  const now = options.now ?? (() => BigInt(Math.floor(Date.now() / 1000)));
  const reader = await PinnedReader.open(options.rpcUrl, 'safe', BigInt(source.chainId));
  Object.freeze(reader.block);
  digest(reader.block.hash);
  requireShared(reader.block.number >= 0n && reader.block.timestamp >= 0n,
    'source_unconfirmed', 'invalid V4 safe block');
  let last = reader.block.timestamp;
  const checkTime = () => {
    const current = now();
    requireShared(typeof current === 'bigint' && current >= last, 'clock_skew', 'clock precedes the selected V4 block or prior read');
    requireShared(current - reader.block.timestamp <= BigInt(maxAge), 'stale_state', 'V4 safe block expired');
    last = current;
    return current;
  };
  checkTime();
  const blockNumber = BigInt(source.deployment.blockNumber);
  requireShared(blockNumber <= reader.block.number, 'source_unconfirmed', 'V4 deployment is newer than the safe block');
  const { registry, deployment } = source;
  const [code, version, token, block, tx, receipt] = await Promise.all([
    reader.getCode(registry),
    reader.read(registry, abi, 'PROTOCOL_VERSION'),
    reader.read(registry, abi, 'paymentToken'),
    reader.client.getBlock({ blockNumber }),
    reader.client.getTransaction({ hash: deployment.transactionHash }),
    reader.client.getTransactionReceipt({ hash: deployment.transactionHash }),
  ]);
  checkTime();
  verifyRuntime(code, source);
  requireShared(version === 4 && typeof token === 'string' && getAddress(token) === source.constructor.paymentToken,
    'source_mismatch', 'V4 protocol or renewal currency differs');
  requireShared(block.number === blockNumber && block.hash === deployment.blockHash
    && tx.hash === deployment.transactionHash && tx.blockHash === block.hash && tx.blockNumber === blockNumber
    && tx.to === null && tx.value === 0n && tx.input === calldata
    && typeof tx.from === 'string' && Number.isSafeInteger(tx.nonce) && tx.nonce >= 0
    && getContractAddress({ from: tx.from, nonce: BigInt(tx.nonce) }) === registry
    && receipt.status === 'success' && receipt.transactionHash === deployment.transactionHash
    && receipt.blockNumber === blockNumber && receipt.blockHash === block.hash
    && typeof receipt.contractAddress === 'string' && getAddress(receipt.contractAddress) === registry,
    'deployment_mismatch', 'V4 constructor and canonical receipt differ');
  const finish = async () => {
    checkTime();
    const [chainId, safe, confirmed, creation, currentCode] = await Promise.all([
      reader.client.getChainId(), reader.client.getBlock({ blockNumber: reader.block.number }),
      reader.client.getBlock({ blockTag: 'safe' }),
      reader.client.getBlock({ blockNumber }), reader.getCode(registry),
    ]);
    requireShared(chainId === source.chainId && safe.number === reader.block.number && safe.hash === reader.block.hash
      && safe.timestamp === reader.block.timestamp && confirmed.number !== null && confirmed.hash !== null
      && confirmed.number >= safe.number && confirmed.timestamp >= safe.timestamp
      && (confirmed.number !== safe.number || (confirmed.hash === safe.hash && confirmed.timestamp === safe.timestamp))
      && creation.number === blockNumber && creation.hash === deployment.blockHash,
      'source_unconfirmed', 'V4 source block is no longer canonical');
    requireShared(keccak256(currentCode) === source.runtimeCodeHash, 'code_mismatch', 'V4 code changed');
    checkTime();
  };
  await finish();
  return { source, abi, reader, selectionSha256, checkTime, finish,
    preparationSource: Object.freeze({ schema: 'pirate.shared-registry-v4-preparation/1' as const,
      protocolVersion: 4 as const, chainId: source.chainId, registry, sourceCommit: source.sourceCommit,
      sourceSha256: source.sourceSha256, abiSha256: source.abiSha256, runtimeCodeHash: source.runtimeCodeHash }) };
}
