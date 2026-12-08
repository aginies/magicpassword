/**
 * AES-256-GCM via WebCrypto.
 *
 * Correspondance avec `core/lib/pqc/aes_gcm.dart`.
 */

/**
 * Déchiffre AES-256-GCM.
 *
 * @param key  clé de session (32 o)
 * @param iv   nonce (12 o)
 * @param ct   ciphertext (tag en fin)
 * @param aad  données authentifiées (en-tête de l'enveloppe)
 * @throws si le tag ne correspond pas (mauvaise clé ou tamponnement)
 */
export async function aesGcmDecrypt(
  key: Uint8Array,
  iv: Uint8Array,
  ct: Uint8Array,
  aad?: Uint8Array,
): Promise<Uint8Array> {
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    key as BufferSource,
    { name: 'AES-GCM' },
    false,
    ['decrypt'],
  );
  const plain = await crypto.subtle.decrypt(
    {
      name: 'AES-GCM',
      iv: iv as BufferSource,
      additionalData: (aad ?? new Uint8Array(0)) as BufferSource,
    },
    cryptoKey,
    ct as BufferSource,
  );
  return new Uint8Array(plain);
}

/**
 * Chiffre AES-256-GCM (miroir de `aesGcmEncrypt` de la Dart).
 *
 * @param key  clé de session (32 o)
 * @param iv   nonce (12 o)
 * @param pt   plaintext
 * @param aad  données authentifiées (en-tête de l'enveloppe)
 * @returns ciphertext avec le tag de 16 o en fin (format WebCrypto)
 */
export async function aesGcmEncrypt(
  key: Uint8Array,
  iv: Uint8Array,
  pt: Uint8Array,
  aad?: Uint8Array,
): Promise<Uint8Array> {
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    key as BufferSource,
    { name: 'AES-GCM' },
    false,
    ['encrypt'],
  );
  const ct = await crypto.subtle.encrypt(
    {
      name: 'AES-GCM',
      iv: iv as BufferSource,
      additionalData: (aad ?? new Uint8Array(0)) as BufferSource,
    },
    cryptoKey,
    pt as BufferSource,
  );
  return new Uint8Array(ct);
}
