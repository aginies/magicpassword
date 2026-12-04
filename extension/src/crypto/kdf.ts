/**
 * KDF du coffre : Argon2d + HKDF-SHA256.
 *
 * Correspondance avec `core/lib/vault/vault_file.dart` :
 * - entrée du KDF : `SHA-256(SHA-256(UTF-8(mot de passe)))` (clé composite KDBX4)
 * - Argon2d (pointycastle côté Dart) avec le sel et les paramètres de l'enveloppe
 * - HKDF pour dériver les clés KEM
 */

import { argon2dHash } from './argon2.js';
import { sha256 } from './hash.js';

/** UTF-8 encode. */
export function utf8Encode(s: string): Uint8Array {
  return new TextEncoder().encode(s);
}

/**
 * Clé composite KDBX4 : `SHA-256(SHA-256(UTF-8(password)))`.
 * Identique à `Credentials.composite(...).compositeKey()` du fork kdbx.
 */
export async function compositeKey(password: string): Promise<Uint8Array> {
  const keyData = await sha256(utf8Encode(password));
  return sha256(keyData);
}

export interface KdfParams {
  kdfMemoryKiB: number;
  kdfIterations: number;
  kdfParallelism: number;
  kdfVersion: number; // 0x10 (1.0) ou 0x13 (1.3)
}

/**
 * Argon2d (l'unique KDF du coffre).
 *
 * @param input  clé composite KDBX4 (32 o)
 * @param salt   sel externe (32 o)
 * @param params paramètres de durcissement
 * @returns 32 octets
 */
export async function deriveKdf(
  input: Uint8Array,
  salt: Uint8Array,
  params: KdfParams,
): Promise<Uint8Array> {
  return argon2dHash(input, salt, {
    time: params.kdfIterations,
    mem: params.kdfMemoryKiB,
    hashLen: 32,
    parallelism: params.kdfParallelism,
    version: params.kdfVersion,
  });
}

/**
 * HKDF-SHA256 via WebCrypto.
 *
 * @param ikm   matériel de clé
 * @param salt  sel (peut être vide)
 * @param info  contexte
 * @param length longueur de sortie en octets
 */
export async function hkdf(
  ikm: Uint8Array,
  salt: Uint8Array,
  info: Uint8Array,
  length: number,
): Promise<Uint8Array> {
  const keyMaterial = await crypto.subtle.importKey(
    'raw',
    ikm as BufferSource,
    'HKDF',
    false,
    ['deriveBits'],
  );
  const bits = await crypto.subtle.deriveBits(
    {
      name: 'HKDF',
      hash: 'SHA-256',
      salt: salt as BufferSource,
      info: info as BufferSource,
    },
    keyMaterial,
    length * 8,
  );
  return new Uint8Array(bits);
}

/** 32 octets à zéro (sel HKDF par défaut). */
export const ZERO_SALT32 = new Uint8Array(32);

/** Contextes HKDF (stables, versionnés avec le format). */
export const KEM_SEED_INFO = utf8Encode('mpq1-kem-seed');
export const X25519_INFO = utf8Encode('mpq1-x25519');
