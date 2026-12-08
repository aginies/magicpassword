/**
 * Re-scellement du coffre : KDBX4 patché → nouvelle enveloppe MPQ1.
 *
 * Correspondance avec `core/lib/vault/vault_file.dart` → `save()` / `_wrap` :
 * les paramètres KDF, le sel externe et la clé publique KEM sont **conservés**
 * (recopiés tels quels) ; seule l'encapsulation KEM est refaite — clé
 * éphémère neuve → session key neuve → nonce neuf. Le résultat est un
 * `.mpvault` complet, ré-ouvrable par l'application et les autres extensions,
 * et le `kdfKey` mis en cache à l'unlock reste valide pour les pushes
 * suivants (c'est pourquoi le sel ne change pas — même principe que la Dart).
 *
 * ```
 * encapsulate(pk conservée) ─► (ct_kem, sessionKey neuve)
 * nonce neuf ─► AES-256-GCM(sessionKey, nonce, KDBX4 patché, AAD = en-tête)
 * ```
 */

import {
  EXPECTED_NONCE_LEN,
  sealEnvelope,
  type SealEnvelopeParams,
} from './envelope.js';
import { encapsulate } from './hybrid_kem.js';
import { randomBytes } from './random.js';

export interface SealVaultInput {
  /** Paramètres KDF + sel + clé publique KEM de l'enveloppe d'origine. */
  params: SealEnvelopeParams;
  /** KDBX4 interne (patché ou non). */
  kdbxBytes: Uint8Array;
}

/**
 * Re-scelle un coffre complet (miroir de `VaultFile.save` → `_wrap`).
 *
 * @returns la nouvelle enveloppe MPQ1 complète
 * @throws {CorruptVaultError} si les paramètres d'enveloppe sont invalides
 */
export async function sealVault(input: SealVaultInput): Promise<Uint8Array> {
  // Encapsulation éphémère vers la pk conservée → session key neuve.
  const { ct: kemCt, sharedKey: sessionKey } = await encapsulate(
    input.params.kemPublicKey,
  );
  const nonce = randomBytes(EXPECTED_NONCE_LEN);
  return sealEnvelope(
    input.params,
    kemCt,
    nonce,
    sessionKey,
    input.kdbxBytes,
  );
}