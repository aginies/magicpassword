/**
 * Ouverture du coffre : orchestre l'enveloppe PQC.
 *
 * Correspondance avec `core/lib/vault/vault_file.dart` → `open()`.
 *
 * ```
 * mot de passe
 *   └─ SHA-256(SHA-256) → Argon2d (1×) ──► clé KDF (32 o)
 *        ├─ vérification : pk dérivée == pk stockée
 *        └─ KEM hybride : decaps → sessionKey (32 o)
 *             └─ AES-256-GCM(sessionKey) ──► KDBX4 interne
 * ```
 */

import { parseEnvelope, type EnvelopeHeader, type ParsedEnvelope } from './envelope.js';
import { compositeKey, deriveKdf, type KdfParams } from './kdf.js';
import { bytesEqual } from './hash.js';
import { deriveKemKeyPair, decapsulate } from './hybrid_kem.js';
import { aesGcmDecrypt } from './aes_gcm.js';

export class WrongPasswordError extends Error {}

/**
 * Les clés de l'enveloppe ont changé depuis la mise en cache du `kdfKey`
 * (mot de passe maître ou paramètres KDF modifiés sur un autre appareil).
 * Le cache de session ne s'applique plus : il faut re-déverrouiller avec le
 * mot de passe.
 */
export class VaultKeysChangedError extends Error {}

export interface OpenedEnvelope {
  /** KDBX4 interne (non encore parsé). */
  innerKdbx: Uint8Array;
  /** Clé KDF en cache (32 o) — pour ouvrir le KDBX4 sans 2ᵉ KDF. */
  kdfKey: Uint8Array;
  /**
   * En-tête de l'enveloppe (params KDF, sel, pk KEM) — conservé à l'unlock
   * pour re-sceller un blob frais sous verrou sans redemander le mot de
   * passe (le sel et la pk étant conservés par `save()`, voir `vault_seal`).
   */
  header: EnvelopeHeader;
}

/**
 * Ouvre l'enveloppe PQC et renvoie le KDBX4 interne + la clé KDF.
 *
 * @param bytes  contenu du fichier .mpvault
 * @param password mot de passe maître
 * @throws {WrongPasswordError} si le mot de passe est incorrect
 * @throws {CorruptVaultError} si le fichier est illisible
 * @throws {UnsupportedVaultError} si le format est inconnu
 */
export async function openEnvelope(
  bytes: Uint8Array,
  password: string,
): Promise<OpenedEnvelope> {
  const { header, kemCt, nonce, ciphertext, aad }: ParsedEnvelope =
    parseEnvelope(bytes);

  // 1) Le seul KDF de l'ouverture.
  const input = await compositeKey(password);
  const kdfParams: KdfParams = {
    kdfMemoryKiB: header.kdfMemoryKiB,
    kdfIterations: header.kdfIterations,
    kdfParallelism: header.kdfParallelism,
    kdfVersion: header.kdfVersion,
  };
  const argon = await deriveKdf(input, header.outerSalt, kdfParams);

  // 2) Vérification du mot de passe : les clés publiques dérivées doivent
  //    correspondre à celles stockées dans l'enveloppe.
  const { pk, sk } = await deriveKemKeyPair(argon);
  if (!bytesEqual(pk, header.kemPublicKey)) {
    throw new WrongPasswordError('wrong password');
  }

  // 3) Décapsulation KEM → session key.
  const ss = await decapsulate(sk, kemCt);

  // 4) Déchiffrement AES-GCM du KDBX4 interne (tag = détecteur de
  //    tamponnement, y compris sur l'en-tête lié via AAD).
  let inner: Uint8Array;
  try {
    inner = await aesGcmDecrypt(ss, nonce, ciphertext, aad);
  } catch {
    throw new WrongPasswordError(
      'authentication failed (wrong password or tampered vault)',
    );
  }

  return { innerKdbx: inner, kdfKey: argon, header };
}

/**
 * Ouvre une enveloppe avec un `kdfKey` **mis en cache à l'unlock** (pas de
 * mot de passe maître) — chemin du push sous verrou.
 *
 * Le blob a été tiré juste avant, sous verrou : mêmes `outerSalt` /
 * `kemPublicKey` qu'à l'unlock (`save()` les conserve, voir `vault_seal`),
 * donc la clé en cache s'applique toujours. Si ce n'est plus le cas (mot de
 * passe maître changé sur un autre appareil), lève
 * [VaultKeysChangedError] — l'utilisateur devra re-déverrouiller.
 *
 * Le checksum du blob étant vérifié **avant** l'appel (contrat serveur), un
 * échec GCM ici signifie obligatoirement un décalage de clés, pas une
 * corruption.
 */
export async function openEnvelopeWithKey(
  bytes: Uint8Array,
  kdfKey: Uint8Array,
): Promise<OpenedEnvelope> {
  const { header, kemCt, nonce, ciphertext, aad }: ParsedEnvelope =
    parseEnvelope(bytes);

  // La pk dérivée de la clé en cache doit correspondre à l'enveloppe — sinon
  // les clés ont changé (mot de passe maître modifié ailleurs).
  const { pk, sk } = await deriveKemKeyPair(kdfKey);
  if (!bytesEqual(pk, header.kemPublicKey)) {
    throw new VaultKeysChangedError('vault keys changed');
  }

  const ss = await decapsulate(sk, kemCt);
  let inner: Uint8Array;
  try {
    inner = await aesGcmDecrypt(ss, nonce, ciphertext, aad);
  } catch {
    throw new VaultKeysChangedError(
      'authentication failed (vault keys changed?)',
    );
  }
  return { innerKdbx: inner, kdfKey, header };
}
