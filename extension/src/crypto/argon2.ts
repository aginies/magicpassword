/**
 * KDF Argon2d du coffre, en TypeScript pur (`@noble/hashes`).
 *
 * Historique : ce module encapsulait `argon2-browser` (WASM, dernière version
 * en 2020). Ce choix coûtait cher :
 *   - le binaire devait être embarqué en base64 dans le bundle (33,7 Ko
 *     générés à chaque build) parce que son chemin `fetch` par défaut ne
 *     résout rien dans une extension ;
 *   - sa branche Node (`require('fs')`, `require('path')`, `require('*.wasm')`)
 *     devait être neutralisée par un plugin esbuild ;
 *   - la CSP MV3 devait autoriser `'wasm-unsafe-eval'`.
 *
 * `@noble/hashes` (déjà utilisé pour SHA-2/HMAC/HKDF) expose `argon2d` /
 * `argon2dAsync` depuis la version 2 : **même sortie**, aucun WASM, aucune
 * entorse à la CSP, plus de dépendance non maintenue. Mesuré sur les
 * paramètres réels du coffre (128 Mio, t = 2, p = 1, sortie 32 o) :
 * 860 ms en JS pur contre 405 ms en WASM (×2,1) — pour un KDF qui tourne une
 * fois par déverrouillage, c'est absorbable.
 *
 * La variante `async` rend la main entre deux tranches (`asyncTick`) : le
 * service worker de l'extension reste réactif (pas de « page ne répond pas »
 * côté Firefox qui impose un timeout aux handlers de messages).
 */

import { argon2dAsync } from '@noble/hashes/argon2.js';

export interface Argon2Params {
  /** Nombre d'itérations (tCost). */
  time: number;
  /** Mémoire en KiB (mCost). */
  mem: number;
  /** Longueur du hash en octets. */
  hashLen: number;
  /** Parallélisme (p). */
  parallelism: number;
  /** Version d'Argon2 (0x10 = 1.0, 0x13 = 1.3) — 1.3 par défaut. */
  version?: number;
}

/** Entrée du KDF : octets (clé composite 32 o) ou chaîne (UTF-8). */
function toBytes(value: Uint8Array | string): Uint8Array {
  return typeof value === 'string' ? new TextEncoder().encode(value) : value;
}

/**
 * Argon2d (variante d — celle du format KDBX4).
 *
 * @param pass   mot de passe / clé composite (string ou Uint8Array)
 * @param salt   sel (string ou Uint8Array)
 * @param params paramètres de coût et version
 * @returns hash (`params.hashLen` octets)
 */
export async function argon2dHash(
  pass: Uint8Array | string,
  salt: Uint8Array | string,
  params: Argon2Params,
): Promise<Uint8Array> {
  return argon2dAsync(toBytes(pass), toBytes(salt), {
    t: params.time,
    m: params.mem,
    p: params.parallelism,
    dkLen: params.hashLen,
    version: params.version ?? 0x13,
  });
}
