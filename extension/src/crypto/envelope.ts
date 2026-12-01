/**
 * Parse de l'enveloppe MagicPassword (format MP21, v1).
 *
 * Correspondance bit-à-bit avec `core/lib/vault/envelope.dart`.
 *
 * ```
 * offset  taille  champ
 * 0       4       magic "MPQ1"
 * 4       1       version (1)
 * 5       1       réservé (0)
 * 6       4       kdfMemoryKiB (u32 BE)
 * 10      2       kdfIterations (u16 BE)
 * 12      1       kdfParallelism (u8)
 * 13      1       kdfVersion (u8)
 * 14      32      outerSalt
 * 46      2       kemPkLen (u16 BE)
 * 48      kemPkLen  kemPublicKey (ek || xpk)
 * 48+kemPkLen  2  kemCtLen (u16 BE)
 * ...     kemCtLen  kemCiphertext (epk || ct_kem — capsule KEM hybride)
 * ...      2       nonceLen (u16 BE)
 * ...     nonceLen nonce
 * ...      reste   ciphertext (AES-256-GCM du KDBX4 interne, tag en fin)
 * ```
 */

export const MAGIC = [0x4d, 0x50, 0x51, 0x31]; // "MPQ1"
export const CURRENT_VERSION = 1;
export const SALT_LENGTH = 32;

export const EXPECTED_KEM_PK_LEN = 1216; // HybridKem.publicKeyLen
export const EXPECTED_KEM_CT_LEN = 1120; // HybridKem.ciphertextLen
export const EXPECTED_NONCE_LEN = 12; // AES-GCM 96-bit nonce
export const MIN_CIPHERTEXT_LEN = 16; // AES-GCM tag length

export const MIN_KDF_MEMORY_KIB = 8 * 1024;
export const MAX_KDF_MEMORY_KIB = 1024 * 1024;
export const MIN_KDF_ITERATIONS = 1;
export const MAX_KDF_ITERATIONS = 100;
export const MIN_KDF_PARALLELISM = 1;
export const MAX_KDF_PARALLELISM = 64;

export class CorruptVaultError extends Error {}
export class UnsupportedVaultError extends Error {}

export interface EnvelopeHeader {
  version: number;
  kdfMemoryKiB: number;
  kdfIterations: number;
  kdfParallelism: number;
  kdfVersion: number;
  outerSalt: Uint8Array;
  kemPublicKey: Uint8Array;
}

export interface ParsedEnvelope {
  header: EnvelopeHeader;
  kemCt: Uint8Array;
  nonce: Uint8Array;
  ciphertext: Uint8Array;
  /** Préfixe complet de l'enveloppe authentifié par AES-GCM (AAD). */
  aad: Uint8Array;
}

/** Décompose `bytes` en (header, kemCt, nonce, ciphertext, aad). */
export function parseEnvelope(bytes: Uint8Array): ParsedEnvelope {
  if (bytes.length < 14 + SALT_LENGTH + 2) {
    throw new CorruptVaultError('envelope too short');
  }
  for (let i = 0; i < MAGIC.length; i++) {
    if (bytes[i] !== MAGIC[i]) {
      throw new UnsupportedVaultError(
        'bad magic (expected "MPQ1") — is this a MagicPassword vault?',
      );
    }
  }
  const version = bytes[4];
  if (version !== CURRENT_VERSION) {
    throw new UnsupportedVaultError(`envelope version ${version}`);
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const kdfMemoryKiB = view.getUint32(6, false); // BE
  if (kdfMemoryKiB < MIN_KDF_MEMORY_KIB || kdfMemoryKiB > MAX_KDF_MEMORY_KIB) {
    throw new CorruptVaultError(
      `invalid kdfMemoryKiB: ${kdfMemoryKiB} (allowed: ${MIN_KDF_MEMORY_KIB}..${MAX_KDF_MEMORY_KIB})`,
    );
  }
  const kdfIterations = view.getUint16(10, false);
  if (kdfIterations < MIN_KDF_ITERATIONS || kdfIterations > MAX_KDF_ITERATIONS) {
    throw new CorruptVaultError(
      `invalid kdfIterations: ${kdfIterations} (allowed: ${MIN_KDF_ITERATIONS}..${MAX_KDF_ITERATIONS})`,
    );
  }
  const kdfParallelism = bytes[12];
  if (kdfParallelism < MIN_KDF_PARALLELISM || kdfParallelism > MAX_KDF_PARALLELISM) {
    throw new CorruptVaultError(
      `invalid kdfParallelism: ${kdfParallelism} (allowed: ${MIN_KDF_PARALLELISM}..${MAX_KDF_PARALLELISM})`,
    );
  }
  const kdfVersion = bytes[13];
  if (kdfVersion !== 0x10 && kdfVersion !== 0x13) {
    throw new CorruptVaultError(`invalid kdfVersion: 0x${kdfVersion.toString(16)}`);
  }

  let off = 14 + SALT_LENGTH;
  const kemPkLen = view.getUint16(off, false);
  off += 2;
  if (kemPkLen !== EXPECTED_KEM_PK_LEN) {
    throw new CorruptVaultError(
      `invalid kemPkLen: expected ${EXPECTED_KEM_PK_LEN}, got ${kemPkLen}`,
    );
  }
  if (bytes.length < off + kemPkLen + 2) {
    throw new CorruptVaultError('envelope kem public key truncated');
  }
  const kemPk = bytes.slice(off, off + kemPkLen);
  off += kemPkLen;

  const kemCtLen = view.getUint16(off, false);
  off += 2;
  if (kemCtLen !== EXPECTED_KEM_CT_LEN) {
    throw new CorruptVaultError(
      `invalid kemCtLen: expected ${EXPECTED_KEM_CT_LEN}, got ${kemCtLen}`,
    );
  }
  if (bytes.length < off + kemCtLen + 2) {
    throw new CorruptVaultError('envelope kem ciphertext truncated');
  }
  const kemCt = bytes.slice(off, off + kemCtLen);
  off += kemCtLen;

  const nonceLen = view.getUint16(off, false);
  off += 2;
  if (nonceLen !== EXPECTED_NONCE_LEN) {
    throw new CorruptVaultError(
      `invalid nonceLen: expected ${EXPECTED_NONCE_LEN}, got ${nonceLen}`,
    );
  }
  if (bytes.length < off + nonceLen + MIN_CIPHERTEXT_LEN) {
    throw new CorruptVaultError('envelope nonce or ciphertext truncated');
  }
  const nonce = bytes.slice(off, off + nonceLen);
  off += nonceLen;

  const aad = bytes.slice(0, off);
  const ciphertext = bytes.slice(off);
  if (ciphertext.length < MIN_CIPHERTEXT_LEN) {
    throw new CorruptVaultError('envelope ciphertext too short');
  }

  const header: EnvelopeHeader = {
    version,
    kdfMemoryKiB,
    kdfIterations,
    kdfParallelism,
    kdfVersion,
    outerSalt: bytes.slice(14, 14 + SALT_LENGTH),
    kemPublicKey: kemPk,
  };
  return { header, kemCt, nonce, ciphertext, aad };
}
