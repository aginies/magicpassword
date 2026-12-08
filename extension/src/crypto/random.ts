/**
 * Aléa cryptographique (Web Crypto).
 *
 * `crypto.getRandomValues` est disponible dans le service worker comme dans
 * Node ≥ 19 — même source que `Random.secure()` côté Dart.
 */

/** Renvoie `n` octets uniformes. */
export function randomBytes(n: number): Uint8Array {
  const b = new Uint8Array(n);
  crypto.getRandomValues(b);
  return b;
}