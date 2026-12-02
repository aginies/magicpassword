/**
 * TOTP (RFC 6238) : lecture d'une URI `otpauth://` et calcul du code courant.
 *
 * Module **pur** (aucun DOM, aucune API navigateur, aucun `crypto.subtle`) :
 * il est testé dans Node (`test/totp.test.ts`) et utilisé par le content
 * script pour remplir un champ `autocomplete="one-time-code"`.
 *
 * Pourquoi pas `crypto.subtle` : il n'existe que dans un contexte sécurisé
 * (`https:`, `localhost`). Un content script hérite du contexte de la page —
 * sur un site en `http:`, `crypto.subtle` est `undefined` et le champ de code
 * resterait vide. HMAC-SHA1/256/512 vient donc de `@noble/hashes` (déjà
 * présent via `@noble/ciphers`, audité, sans dépendance).
 *
 * Ce que le coffre peut contenir (tous ramenés à une même forme par
 * `src/kdbx/parser.ts`) :
 * - une URI `otpauth://totp/…?secret=…` (convention MagicPassword `OTPAuth`,
 *   KeePassXC ≥ 2.6 `otp`) ;
 * - un secret Base32 nu (KeePassXC `TOTP Seed` + `TOTP Settings` historique).
 */

import { hmac } from '@noble/hashes/hmac.js';
import { sha1 } from '@noble/hashes/legacy.js';
import { sha256, sha512 } from '@noble/hashes/sha2.js';

/** Algorithmes de HMAC acceptés par `otpauth://` (RFC 6238). */
export type OtpAlgorithm = 'SHA1' | 'SHA256' | 'SHA512';

/** Paramètres d'un code TOTP, prêts à calculer. */
export interface OtpConfig {
  algorithm: OtpAlgorithm;
  /** Nombre de chiffres du code (6 par défaut). */
  digits: number;
  /** Durée de validité d'un code, en secondes (30 par défaut). */
  period: number;
  /** Secret déjà décodé (Base32 → octets). */
  secret: Uint8Array;
  /** Libellé de l'URI (`Émetteur:compte`), vide si absent. */
  label: string;
}

/** Alphabet Base32 de la RFC 4648 (sans `0`, `1`, `8`, `9`). */
const BASE32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/**
 * Décode du Base32 (RFC 4648), tolérant comme les coffres réels : casse
 * indifférente, espaces et `=` ignorés. Renvoie `null` sur un caractère hors
 * alphabet ou si le secret est vide — mieux vaut ne rien remplir que remplir
 * un code faux.
 */
export function base32Decode(input: string): Uint8Array | null {
  const cleaned = input.toUpperCase().replace(/[\s=]/g, '');
  if (cleaned.length === 0) return null;

  const out: number[] = [];
  let buffer = 0;
  let bits = 0;
  for (const ch of cleaned) {
    const idx = BASE32.indexOf(ch);
    if (idx < 0) return null;
    buffer = (buffer << 5) | idx;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.push((buffer >> bits) & 0xff);
    }
  }
  return out.length > 0 ? new Uint8Array(out) : null;
}

/** Le texte ressemble-t-il à un secret Base32 nu (et non à une phrase) ? */
function looksLikeBase32(raw: string): boolean {
  return /^[A-Za-z2-7\s=]+$/.test(raw) && raw.replace(/[\s=]/g, '').length >= 8;
}

/** Entier borné, avec repli sur la valeur par défaut si l'URI est fantaisiste. */
function bounded(raw: string | null, fallback: number, min: number, max: number): number {
  const value = Number.parseInt(raw ?? '', 10);
  if (!Number.isFinite(value) || value < min || value > max) return fallback;
  return value;
}

/** Algorithme de l'URI ; `SHA1` par défaut (défaut de l'écosystème). */
function algorithmOf(raw: string | null): OtpAlgorithm {
  switch ((raw ?? '').toUpperCase()) {
    case 'SHA256':
      return 'SHA256';
    case 'SHA512':
      return 'SHA512';
    default:
      return 'SHA1';
  }
}

/**
 * Lit un champ TOTP du coffre.
 *
 * Accepte une URI `otpauth://totp/…` (le cas normal) ou un secret Base32 nu
 * (entrées KeePassXC historique, où période et chiffres vivent dans un champ
 * voisin — le parser les recompose en URI). Renvoie `null` si la valeur n'est
 * pas exploitable : un champ de code rempli avec autre chose qu'un code serait
 * pire que vide.
 *
 * `hotp://`/`otpauth://hotp/` (codes à compteur) ne sont **pas** supportés :
 * un HOTP incrémente son compteur à chaque usage, ce qu'un remplissage
 * répété du même code ne peut pas faire.
 */
export function parseOtp(raw: string | null | undefined): OtpConfig | null {
  const text = (raw ?? '').trim();
  if (!text) return null;

  if (/^otpauth:/i.test(text)) {
    let url: URL;
    try {
      url = new URL(text);
    } catch {
      return null;
    }
    if (url.hostname.toLowerCase() !== 'totp') return null;
    const secret = base32Decode(url.searchParams.get('secret') ?? '');
    if (!secret) return null;
    return {
      algorithm: algorithmOf(url.searchParams.get('algorithm')),
      digits: bounded(url.searchParams.get('digits'), 6, 4, 10),
      period: bounded(url.searchParams.get('period'), 30, 1, 3600),
      secret,
      label: safeDecode(url.pathname.replace(/^\/+/, '')),
    };
  }

  // Secret nu : seuls les caractères Base32 passent (sinon « otpauth cassé »
  // ou champ détourné produirait un code faux).
  if (!looksLikeBase32(text)) return null;
  const secret = base32Decode(text);
  return secret
    ? { algorithm: 'SHA1', digits: 6, period: 30, secret, label: '' }
    : null;
}

function safeDecode(value: string): string {
  try {
    return decodeURIComponent(value);
  } catch {
    return value;
  }
}

/** HMAC du compteur avec le secret, selon l'algorithme de l'entrée. */
function hmacDigest(
  algorithm: OtpAlgorithm,
  secret: Uint8Array,
  message: Uint8Array,
): Uint8Array {
  switch (algorithm) {
    case 'SHA256':
      return hmac(sha256, secret, message);
    case 'SHA512':
      return hmac(sha512, secret, message);
    default:
      return hmac(sha1, secret, message);
  }
}

/**
 * Code TOTP valable à l'instant donné (RFC 6238 / RFC 4226 §5.3).
 *
 * `unixSeconds` est passé explicitement plutôt que lu de l'horloge : c'est ce
 * qui rend le calcul testable contre les vecteurs de la RFC.
 */
export function totpCodeAt(config: OtpConfig, unixSeconds: number): string {
  const counter = Math.floor(unixSeconds / config.period);
  const message = new Uint8Array(8);
  // Compteur 64 bits big-endian (au-delà de 2^53, `Number` ne suffit plus :
  // on n'y arrivera pas avant l'an 100 000, mais l'écriture reste exacte).
  let rest = counter;
  for (let i = 7; i >= 0; i--) {
    message[i] = rest % 256;
    rest = Math.floor(rest / 256);
  }

  const digest = hmacDigest(config.algorithm, config.secret, message);
  // Troncature dynamique : les 4 bits de poids faible du dernier octet donnent
  // l'offset des 4 octets dont on garde les 31 bits de poids faible.
  const offset = digest[digest.length - 1] & 0x0f;
  const truncated =
    ((digest[offset] & 0x7f) << 24) |
    ((digest[offset + 1] & 0xff) << 16) |
    ((digest[offset + 2] & 0xff) << 8) |
    (digest[offset + 3] & 0xff);

  return String(truncated % 10 ** config.digits).padStart(config.digits, '0');
}

/** Secondes restantes avant le renouvellement du code (affichage du compte à rebours). */
export function totpSecondsLeft(config: OtpConfig, unixSeconds: number): number {
  const elapsed = unixSeconds % config.period;
  return config.period - elapsed;
}

/** Config TOTP d'une entrée du coffre (`null` si elle n'en a pas d'exploitable). */
export function otpFromEntry(entry: { otp?: string | null } | null | undefined): OtpConfig | null {
  if (!entry) return null;
  return parseOtp(entry.otp);
}
