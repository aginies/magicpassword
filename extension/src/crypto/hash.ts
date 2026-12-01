/**
 * Helpers cryptographiques WebCrypto, partagés entre l'enveloppe PQC
 * (`crypto/`) et le parseur KDBX4 (`kdbx/`).
 *
 * Centralisés ici pour éviter la duplication (sha256/sha512/hmac étaient
 * redéfinis dans deux modules).
 */

/** SHA-256. */
export async function sha256(data: Uint8Array): Promise<Uint8Array> {
  const d = await crypto.subtle.digest('SHA-256', data as BufferSource);
  return new Uint8Array(d);
}

/** SHA-512. */
export async function sha512(data: Uint8Array): Promise<Uint8Array> {
  const d = await crypto.subtle.digest('SHA-512', data as BufferSource);
  return new Uint8Array(d);
}

/** HMAC-SHA256. */
export async function hmacSha256(
  key: Uint8Array,
  data: Uint8Array,
): Promise<Uint8Array> {
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    key as BufferSource,
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const sig = await crypto.subtle.sign('HMAC', cryptoKey, data as BufferSource);
  return new Uint8Array(sig);
}

/**
 * Comparaison d'octets en **temps constant** (pas de court-circuit) :
 * indispensable pour la vérification du mot de passe (clé publique dérivée)
 * afin de ne pas divulguer l'index du premier octet différent.
 *
 * Utilisable aussi pour les vérifications de hash (32 o) — le surcoût est
 * négligeable et garde un seul comportement.
 */
export function bytesEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff === 0;
}
