/**
 * KEM hybride ML-KEM-768 + X25519 (composant classique).
 *
 * Correspondance bit-à-bit avec `core/lib/pqc/hybrid_kem.dart` et
 * `core/lib/vault/vault_file.dart` (dérivation de la paire de clés).
 *
 * - Paire de clés : `(ek, dk)` ML-KEM-768 + `(xpk, xsk)` X25519,
 *   concaténées : `PK = ek || xpk` (1216 o), `SK = dk || xsk` (2432 o).
 * - Décapsulation : ML-KEM.Decaps + X25519,
 *   `ss = HKDF-SHA256(ikm = k1 || k2, salt = epk, info = INFO)`.
 *
 * Tailles ML-KEM-768 (FIPS 203) : ek = 1184, dk = 2400, ct = 1088.
 */

import { ml_kem768 } from '@noble/post-quantum/ml-kem.js';
import {
  generateKeyPair,
  scalarMultBase,
  sharedKey,
} from '@stablelib/x25519';

import { hkdf, ZERO_SALT32, KEM_SEED_INFO, X25519_INFO } from './kdf.js';

export const EK_LEN = 1184;
export const DK_LEN = 2400;
export const KEM_CT_LEN = 1088;
export const X25519_LEN = 32;

export const PUBLIC_KEY_LEN = EK_LEN + X25519_LEN; // 1216
export const SECRET_KEY_LEN = DK_LEN + X25519_LEN; // 2432
export const CIPHERTEXT_LEN = X25519_LEN + KEM_CT_LEN; // 1120
export const SHARED_KEY_LEN = 32;

/** Contexte HKDF (doit rester stable pour l'interopérabilité). */
export const INFO = new TextEncoder().encode('magicpassword-hybrid-kem-v1');

/**
 * Dérive la paire de clés KEM hybride de la clé KDF (déterministe).
 *
 * @param argon sortie Argon2d (32 o)
 * @returns `(pk, sk)` — pk = ek || xpk (1216 o), sk = dk || xsk (2432 o)
 */
export async function deriveKemKeyPair(
  argon: Uint8Array,
): Promise<{ pk: Uint8Array; sk: Uint8Array }> {
  const seed64 = await hkdf(argon, ZERO_SALT32, KEM_SEED_INFO, 64);
  const { publicKey: ek, secretKey: dk } = ml_kem768.keygen(seed64);
  const xsk = await hkdf(argon, ZERO_SALT32, X25519_INFO, 32);
  const xpk = scalarMultBase(xsk);

  const pk = new Uint8Array(PUBLIC_KEY_LEN);
  pk.set(ek, 0);
  pk.set(xpk, EK_LEN);

  const sk = new Uint8Array(SECRET_KEY_LEN);
  sk.set(dk, 0);
  sk.set(xsk, DK_LEN);

  return { pk, sk };
}

/**
 * Décapsule `ct` avec `sk` : renvoie le sharedSecret (32 o).
 *
 * Ciphertext altéré → secret différent (rejet implicite FO), jamais
 * d'exception : le détecteur de tamponnement est la comparaison de la
 * clé dérivée en aval (AES-GCM).
 */
export async function decapsulate(
  sk: Uint8Array,
  ct: Uint8Array,
): Promise<Uint8Array> {
  if (sk.length !== SECRET_KEY_LEN) {
    throw new Error(`sk must be ${SECRET_KEY_LEN} bytes`);
  }
  if (ct.length !== CIPHERTEXT_LEN) {
    throw new Error(`ct must be ${CIPHERTEXT_LEN} bytes`);
  }
  const dk = sk.slice(0, DK_LEN);
  const xsk = sk.slice(DK_LEN, SECRET_KEY_LEN);
  const epk = ct.slice(0, X25519_LEN);
  const ctKem = ct.slice(X25519_LEN, CIPHERTEXT_LEN);

  const k1 = ml_kem768.decapsulate(ctKem, dk);
  const k2 = sharedKey(xsk, epk);

  const ikm = new Uint8Array(64);
  ikm.set(k1, 0);
  ikm.set(k2, 32);
  return hkdf(ikm, epk, INFO, SHARED_KEY_LEN);
}

/**
 * encapsule un secret pour `pk` : renvoie `(ct, sharedKey)`.
 *
 * Miroir de `HybridKem.encapsulate` (Dart) : paire X25519 éphémère
 * fraîche, `k2 = X25519(xsk, xpk)`, `ss = HKDF(k1 || k2, salt = epk,
 * INFO)`, `ct = epk || ct_kem`. Rejet du secret partagé tout-zéro
 * (RFC 7748) comme la Dart (`ArgumentError`).
 */
export async function encapsulate(
  pk: Uint8Array,
): Promise<{ ct: Uint8Array; sharedKey: Uint8Array }> {
  if (pk.length !== PUBLIC_KEY_LEN) {
    throw new Error(`pk must be ${PUBLIC_KEY_LEN} bytes`);
  }
  const ek = pk.slice(0, EK_LEN);
  const xpk = pk.slice(EK_LEN, PUBLIC_KEY_LEN);

  const { cipherText: ctKem, sharedSecret: k1 } = ml_kem768.encapsulate(ek);
  const { publicKey: epk, secretKey: xsk } = generateKeyPair();
  const k2 = sharedKey(xsk, xpk);
  if (k2.every((b) => b === 0)) {
    throw new Error(
      'invalid X25519 public key: all-zero shared secret (RFC 7748)',
    );
  }

  const ikm = new Uint8Array(64);
  ikm.set(k1, 0);
  ikm.set(k2, 32);
  const ss = await hkdf(ikm, epk, INFO, SHARED_KEY_LEN);

  const ct = new Uint8Array(CIPHERTEXT_LEN);
  ct.set(epk, 0);
  ct.set(ctKem, X25519_LEN);
  return { ct, sharedKey: ss };
}
