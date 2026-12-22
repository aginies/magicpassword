/**
 * Parseur KDBX4 (format KeePass 4).
 *
 * Correspondance avec `core/kdbx/lib/src/kdbx_format.dart` et
 * `core/kdbx/lib/src/kdbx_header.dart`.
 *
 * Structure du fichier KDBX4 :
 * ```
 * 1. Header externe (binaire) :
 *    - sig1 (u32 LE) : 0x9AA2D903
 *    - sig2 (u32 LE) : 0xB54BFB67
 *    - versionMinor (u16 LE) : 0
 *    - versionMajor (u16 LE) : 4
 *    - Champs (suite de u8 id + u32 taille + bytes) :
 *      - CipherID (2) : UUID 16 o (AES ou ChaCha20)
 *      - CompressionFlags (3) : u32 (0=aucun, 1=gzip)
 *      - MasterSeed (4) : 32 o
 *      - EncryptionIV (7) : 16 o (AES) ou 12 o (ChaCha20)
 *      - KdfParameters (11) : VarDictionary (binaire)
 *      - EndOfHeader (0)
 * 2. Hash du header (32 o) : SHA-256(header externe)
 * 3. HMAC du header (32 o) : HMAC-SHA256(SHA-512(0xFFFFFFFF×2 + hmacKey), header)
 * 4. Corps (transformé HMAC par blocs) :
 *    - Pour chaque bloc :
 *      - blockHash (32 o) : HMAC-SHA256(blockKey, idx(u64)+len(i32)+data)
 *      - blockLength (u32 LE)
 *      - blockData (blockLength o)
 *    - Dernier bloc : blockLength = 0
 * 5. Après dé-transformation HMAC : contenu chiffré
 * 6. Après déchiffrement (AES-CBC ou ChaCha20) : contenu compressé
 * 7. Après décompression gzip : header interne + XML
 *    - Header interne (binaire) :
 *      - InnerRandomStreamID (1) : u32 (2=Salsa20, 3=ChaCha20)
 *      - InnerRandomStreamKey (2) : 64 o
 *      - EndOfHeader (0)
 *    - XML (document DOM)
 * ```
 */

import { chacha20 } from '@noble/ciphers/chacha.js';
import { salsa20 } from '@noble/ciphers/salsa.js';
import { cbc } from '@noble/ciphers/aes.js';
import { sha256, sha512, hmacSha256, bytesEqual } from '../crypto/hash.js';

// ---------------------------------------------------------------------------
// Constantes
// ---------------------------------------------------------------------------

export const SIG1 = 0x9aa2d903;
export const SIG2 = 0xb54bfb67;

// IDs des champs du header externe (ordre de l'enum Dart HeaderFields).
export const HF = {
  EndOfHeader: 0,
  Comment: 1,
  CipherID: 2,
  CompressionFlags: 3,
  MasterSeed: 4,
  TransformSeed: 5,
  TransformRounds: 6,
  EncryptionIV: 7,
  ProtectedStreamKey: 8,
  StreamStartBytes: 9,
  InnerRandomStreamID: 10,
  KdfParameters: 11,
  PublicCustomData: 12,
} as const;

// IDs des champs du header interne (ordre de l'enum Dart InnerHeaderFields).
export const IHF = {
  EndOfHeader: 0,
  InnerRandomStreamID: 1,
  InnerRandomStreamKey: 2,
  Binary: 3,
} as const;

// UUIDs des chiffrements (16 o, format KeePass).
export const CIPHER_AES = new Uint8Array([
  0x31, 0xc1, 0xf2, 0xe6, 0xbf, 0x71, 0x43, 0x50,
  0xbe, 0x58, 0x05, 0x21, 0x6a, 0xfc, 0x5a, 0xff,
]);
export const CIPHER_CHACHA20 = new Uint8Array([
  0xd6, 0x03, 0x8a, 0x2b, 0x8b, 0x6f, 0x4c, 0xb5,
  0xa5, 0x24, 0x33, 0x9a, 0x31, 0xdb, 0xb5, 0x9a,
]);

// Nonce fixe Salsa20 (ProtectedString).
const SALSA_NONCE = new Uint8Array([
  0xe8, 0x30, 0x09, 0x4b, 0x97, 0x20, 0x5d, 0x2a,
]);

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

export interface KdbxHeader {
  masterSeed: Uint8Array;
  encryptionIV: Uint8Array;
  cipher: 'aes' | 'chacha20';
  compression: number; // 0 = aucun, 1 = gzip
}

export interface KdbxInnerHeader {
  innerRandomStreamId: number; // 2 = Salsa20, 3 = ChaCha20
  innerRandomStreamKey: Uint8Array; // 64 o
}

export interface KdbxEntry {
  title: string;
  username: string;
  password: string;
  url: string;
  notes: string;
  tags: string;
  /**
   * Chemin du groupe (ex. "Sites web/Example").
   *
   * Affiché en ligne 2 du popup et du panneau : utile quand le coffre est
   * organisé en groupes et que plusieurs entrées portent le même titre.
   */
  groupPath: string;
  /**
   * Favori (champ MagicPassword `Favorite` = `true`).
   *
   * Les favoris sont gérés par l'application ; l'extension n'en fait que
   * l'affichage (étoile dans la liste) — elle ne les réordonne pas.
   */
  favorite: boolean;
  /**
   * Type d'entrée (champ MagicPassword `EntryType` : `web`, `card`,
   * `identity`, `bankAccount`, `server`, `database`, `apiKey`, `other`).
   *
   * Vide si l'entrée n'en a pas (importée depuis KeePassXC, par exemple) :
   * l'affichage retombe sur « autre » (voir `src/entry_type.ts`).
   */
  entryType: string;
  /**
   * Secret TOTP de l'entrée : URI `otpauth://totp/…` (champ `OTPAuth` de
   * MagicPassword, `otp` de KeePassXC ≥ 2.6) ou secret Base32 nu (champ
   * historique `TOTP Seed` + `TOTP Settings`). Vide si l'entrée n'a pas de 2FA.
   *
   * Transmis tel quel au content script, qui en calcule le code au moment du
   * remplissage (`src/totp.ts`) : aucun code n'est stocké.
   */
  otp: string;
  /**
   * UUID de l'entrée (16 octets en base64 — convention du fork : l'élément
   * enfant `<UUID>`, pas l'attribut `uuid` de KeePass).
   *
   * Sert à cibler l'entrée pour un patch (`set-credentials` du serializer).
   * Vide/absent si l'entrée n'en a pas (fichier fabriqué à la main) : elle
   * n'est alors pas ciblable.
   */
  uuid?: string;
}

export interface ParsedKdbx {
  name: string;
  entries: KdbxEntry[];
}

export class KdbxError extends Error {}

// ---------------------------------------------------------------------------
// Helpers cryptographiques
// ---------------------------------------------------------------------------

export function concat(...arrays: Uint8Array[]): Uint8Array {
  const total = arrays.reduce((sum, a) => sum + a.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const a of arrays) {
    out.set(a, off);
    off += a.length;
  }
  return out;
}

export function u32le(n: number): Uint8Array {
  const b = new Uint8Array(4);
  new DataView(b.buffer).setUint32(0, n, true);
  return b;
}

function u64le(n: number): Uint8Array {
  const b = new Uint8Array(8);
  new DataView(b.buffer).setBigUint64(0, BigInt(n), true);
  return b;
}

/** Déchiffrement AES-CBC (le format KDBX4 n'utilise pas de padding PKCS7). */
function aesCbcDecrypt(key: Uint8Array, iv: Uint8Array, data: Uint8Array): Uint8Array {
  const decrypted = cbc(key, iv).decrypt(data);
  return decrypted;
}

/** Déchiffrement ChaCha20 (stream cipher, XOR). */
function chacha20Decrypt(
  key: Uint8Array,
  nonce: Uint8Array,
  data: Uint8Array,
): Uint8Array {
  return chacha20(key, nonce, data);
}

/**
 * Stream cipher à état (spéc. KeePass) : une seule instance pour tout le
 * fichier, l'état avance de la longueur de chaque ciphertext, dans l'ordre
 * du document. Implémenté via le compteur de bloc explicite de noble.
 */
function makeStatefulStream(
  cipher: (
    key: Uint8Array,
    nonce: Uint8Array,
    data: Uint8Array,
    output?: Uint8Array,
    counter?: number,
  ) => Uint8Array,
  key: Uint8Array,
  nonce: Uint8Array,
): (data: Uint8Array) => Uint8Array {
  const BLOCK = 64;
  let counter = 0;
  let offset = BLOCK; // force le premier refill
  let block: Uint8Array = new Uint8Array(BLOCK);
  return (data: Uint8Array): Uint8Array => {
    const out = new Uint8Array(data.length);
    for (let i = 0; i < data.length; i++) {
      if (offset >= BLOCK) {
        block = cipher(key, nonce, new Uint8Array(BLOCK), undefined, counter);
        counter++;
        offset = 0;
      }
      out[i] = data[i] ^ block[offset++];
    }
    return out;
  };
}

/** Taille maximale après décompression (garde-fou « gzip bomb ») : un coffre
 * authentifié n'en approche jamais légitimement ; au-delà, on refuse plutôt
 * que d'épuiser la mémoire du service worker. */
const MAX_INFLATED_BYTES = 64 * 1024 * 1024;

/** Décompression gzip via DecompressionStream (natif). */
export async function gzipDecompress(data: Uint8Array): Promise<Uint8Array> {
  const ds = new DecompressionStream('gzip');
  const writer = ds.writable.getWriter();
  // Une erreur d'écriture remonte de toute façon par `reader.read()` ; ces
  // catch évitent une rejection non gérée quand le flux est annulé en cours
  // d'écriture (gzip bomb ci-dessous).
  writer.write(data as BufferSource).catch(() => {});
  writer.close().catch(() => {});
  const reader = ds.readable.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (value) {
      total += value.length;
      if (total > MAX_INFLATED_BYTES) {
        // Annulation sans attente : selon les moteurs, `cancel()` rejette
        // quand le flux est déjà en erreur (AbortError sous Node) — le but
        // est seulement d'arrêter la pompe, l'erreur utile est le KdbxError.
        void reader.cancel().catch(() => {});
        throw new KdbxError('decompressed vault too large (> 64 MiB)');
      }
      chunks.push(value);
    }
  }
  return concat(...chunks);
}

// ---------------------------------------------------------------------------
// Parsing du header externe
// ---------------------------------------------------------------------------

interface Reader {
  data: Uint8Array;
  pos: number;
  u8(): number;
  u16(): number;
  u32(): number;
  bytes(n: number): Uint8Array;
  remaining(): Uint8Array;
}

export function makeReader(data: Uint8Array): Reader {
  const r: Reader = {
    data,
    pos: 0,
    u8() {
      const v = this.data[this.pos];
      this.pos++;
      return v;
    },
    u16() {
      const v = new DataView(this.data.buffer, this.data.byteOffset + this.pos, 2).getUint16(0, true);
      this.pos += 2;
      return v;
    },
    u32() {
      const v = new DataView(this.data.buffer, this.data.byteOffset + this.pos, 4).getUint32(0, true);
      this.pos += 4;
      return v;
    },
    bytes(n: number) {
      const v = this.data.slice(this.pos, this.pos + n);
      this.pos += n;
      return v;
    },
    remaining() {
      return this.data.slice(this.pos);
    },
  };
  return r;
}

function parseOuterHeader(reader: Reader): KdbxHeader {
  const sig1 = reader.u32();
  const sig2 = reader.u32();
  if (sig1 !== SIG1 || sig2 !== SIG2) {
    throw new KdbxError(`bad KDBX signature: 0x${sig1.toString(16)}, 0x${sig2.toString(16)}`);
  }
  const versionMinor = reader.u16();
  const versionMajor = reader.u16();
  if (versionMajor !== 4) {
    throw new KdbxError(`unsupported KDBX version: ${versionMajor}.${versionMinor}`);
  }

  let masterSeed: Uint8Array | null = null;
  let encryptionIV: Uint8Array | null = null;
  let cipherBytes: Uint8Array | null = null;
  let compression = 0;

  while (true) {
    const fieldId = reader.u8();
    if (fieldId === HF.EndOfHeader) {
      // EndOfHeader est un champ complet : id (1 o) + taille (4 o) + 0 o.
      reader.u32(); // taille (0)
      break;
    }
    const size = reader.u32();
    const value = reader.bytes(size);
    switch (fieldId) {
      case HF.CipherID:
        cipherBytes = value;
        break;
      case HF.CompressionFlags: {
        compression = new DataView(value.buffer, value.byteOffset, 4).getUint32(0, true);
        break;
      }
      case HF.MasterSeed:
        masterSeed = value;
        break;
      case HF.EncryptionIV:
        encryptionIV = value;
        break;
      // KdfParameters (11), Comment (1), PublicCustomData (12) : ignorés.
      default:
        break;
    }
  }

  if (!masterSeed || masterSeed.length !== 32) {
    throw new KdbxError('missing or invalid MasterSeed');
  }
  if (!encryptionIV) {
    throw new KdbxError('missing EncryptionIV');
  }
  if (!cipherBytes || cipherBytes.length !== 16) {
    throw new KdbxError('missing or invalid CipherID');
  }
  const cipher = bytesEqual(cipherBytes, CIPHER_AES)
    ? 'aes'
    : bytesEqual(cipherBytes, CIPHER_CHACHA20)
      ? 'chacha20'
      : (() => {
          throw new KdbxError('unsupported cipher');
        })();

  return { masterSeed, encryptionIV, cipher, compression };
}

// ---------------------------------------------------------------------------
// Clés
// ---------------------------------------------------------------------------

interface KdbxKeys {
  cipherKey: Uint8Array; // 32 o
  hmacKey: Uint8Array; // 64 o
}

export async function computeKeys(
  masterSeed: Uint8Array,
  transformedKey: Uint8Array,
): Promise<KdbxKeys> {
  // keyWithSeed = masterSeed (32) + key (32) + [1] (1) = 65 o
  const keyWithSeed = concat(masterSeed, transformedKey, new Uint8Array([1]));
  // cipherKey = SHA-256(masterSeed + key) [64 premiers octets]
  const cipherKey = await sha256(keyWithSeed.slice(0, 64));
  // hmacKey = SHA-512(masterSeed + key + [1]) [65 octets]
  const hmacKey = await sha512(keyWithSeed);
  return { cipherKey, hmacKey };
}

// ---------------------------------------------------------------------------
// HMAC du header
// ---------------------------------------------------------------------------

export async function computeHeaderHmac(
  headerBytes: Uint8Array,
  hmacKey: Uint8Array,
): Promise<Uint8Array> {
  // hmacKeyForHeader = SHA-512(0xFFFFFFFF + 0xFFFFFFFF + hmacKey)
  const hmacKeyForHeader = await sha512(
    concat(u32le(0xffffffff), u32le(0xffffffff), hmacKey),
  );
  return hmacSha256(hmacKeyForHeader, headerBytes);
}

// ---------------------------------------------------------------------------
// Transformation HMAC par blocs
// ---------------------------------------------------------------------------

async function hmacKeyForBlockIndex(
  hmacKey: Uint8Array,
  blockIndex: number,
): Promise<Uint8Array> {
  return sha512(concat(u64le(blockIndex), hmacKey));
}

export async function hmacHashForBlock(
  hmacKey: Uint8Array,
  blockIndex: number,
  blockData: Uint8Array,
): Promise<Uint8Array> {
  const blockKey = await hmacKeyForBlockIndex(hmacKey, blockIndex);
  const tmp = concat(u64le(blockIndex), u32le(blockData.length), blockData);
  return hmacSha256(blockKey, tmp);
}

/**
 * Dé-transforme le corps (HMAC par blocs) → contenu chiffré.
 */
export async function hmacBlockTransform(
  hmacKey: Uint8Array,
  reader: Reader,
): Promise<Uint8Array> {
  const blocks: Uint8Array[] = [];
  let blockIndex = 0;
  for (;;) {
    const blockHash = reader.bytes(32);
    const blockLength = reader.u32();
    const blockData = reader.bytes(blockLength);
    const calculatedHash = await hmacHashForBlock(hmacKey, blockIndex, blockData);
    if (!bytesEqual(blockHash, calculatedHash)) {
      throw new KdbxError(`invalid hash block ${blockIndex}`);
    }
    if (blockLength < 1) break;
    blocks.push(blockData);
    blockIndex++;
  }
  return concat(...blocks);
}

// ---------------------------------------------------------------------------
// Header interne
// ---------------------------------------------------------------------------

function parseInnerHeader(reader: Reader): KdbxInnerHeader {
  let innerRandomStreamId = 0;
  let innerRandomStreamKey: Uint8Array | null = null;

  while (true) {
    const fieldId = reader.u8();
    if (fieldId === IHF.EndOfHeader) {
      // EndOfHeader est un champ complet : id (1 o) + taille (4 o) + 0 o.
      reader.u32(); // taille (0)
      break;
    }
    const size = reader.u32();
    const value = reader.bytes(size);
    switch (fieldId) {
      case IHF.InnerRandomStreamID:
        innerRandomStreamId = new DataView(value.buffer, value.byteOffset, 4).getUint32(0, true);
        break;
      case IHF.InnerRandomStreamKey:
        innerRandomStreamKey = value;
        break;
      // Binary (3) : ignoré.
      default:
        break;
    }
  }

  if (!innerRandomStreamKey || innerRandomStreamKey.length !== 64) {
    throw new KdbxError('missing or invalid InnerRandomStreamKey');
  }
  return { innerRandomStreamId, innerRandomStreamKey };
}

// ---------------------------------------------------------------------------
// Chiffrement des ProtectedString
// ---------------------------------------------------------------------------

async function makeProtectedValueDecrypter(inner: KdbxInnerHeader) {
  const stream = await makeInnerStream(inner);
  return (b64: string): string => {
    const bytes = base64Decode(b64);
    return new TextDecoder().decode(stream(bytes));
  };
}

/**
 * Stream cipher à état des ProtectedString (spéc. KeePass : une seule
 * instance pour tout le fichier, l'état avance de la longueur de chaque
 * ciphertext, dans l'ordre du document).
 *
 * - Salsa20 (id 2) : clé = SHA-256(streamKey), nonce fixe ;
 * - ChaCha20 (id 3) : clé = 32 premiers octets de SHA-512(streamKey),
 *   nonce = 12 octets suivants.
 *
 * Sert au déchiffrement (parser) comme au chiffrement (serializer) : la
 * transformation est un XOR pur, donc symétrique.
 */
export async function makeInnerStream(
  inner: KdbxInnerHeader,
): Promise<(data: Uint8Array) => Uint8Array> {
  if (inner.innerRandomStreamId === 2) {
    // Salsa20
    const key = await sha256(inner.innerRandomStreamKey);
    return makeStatefulStream(salsa20, key, SALSA_NONCE);
  }
  if (inner.innerRandomStreamId === 3) {
    // ChaCha20
    const hash = await sha512(inner.innerRandomStreamKey);
    return makeStatefulStream(chacha20, hash.slice(0, 32), hash.slice(32, 44));
  }
  throw new KdbxError(`unsupported inner random stream: ${inner.innerRandomStreamId}`);
}

// ---------------------------------------------------------------------------
// Base64
// ---------------------------------------------------------------------------

export function base64Decode(b64: string): Uint8Array {
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

/** Encodage base64 (miroir de `base64Decode` ; utilisé par le serializer). */
export function base64Encode(bytes: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) {
    binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  }
  return btoa(binary);
}

// ---------------------------------------------------------------------------
// Parsing XML
// ---------------------------------------------------------------------------

/**
 * Parse le XML du document DOM et extrait les entrées.
 *
 * Utilise une traversée manuelle du DOM (compatible avec le DOMParser natif
 * du navigateur et @xmldom/xmldom en Node pour les tests).
 */
async function parseXml(
  xml: string,
  decryptProtected: (b64: string) => string,
): Promise<ParsedKdbx> {
  const doc = await parseDom(xml);
  const root = doc.documentElement;

  // 1. Décryptage de TOUS les <Value Protected="True"> dans l'ordre du
  //    document, avec le stream cipher à état (spéc. KeePass : une seule
  //    instance pour tout le fichier, l'état avance par ciphertext).
  const decryptedValues = new Map<any, string>();
  for (const el of findAllInOrder(root, 'Value')) {
    if (el.getAttribute('Protected') === 'True') {
      const text = (el.textContent ?? '').trim();
      if (text) {
        decryptedValues.set(el, decryptProtected(text));
      }
    }
  }

  // Nom du coffre : Meta/DatabaseName.
  const meta = child(root, 'Meta');
  const nameEl = meta ? child(meta, 'DatabaseName') : null;
  const name = nameEl?.textContent ?? '';

  const entries: KdbxEntry[] = [];

  // Traversée récursive des groupes.
  function processGroup(groupEl: any, path: string) {
    // Les entrées de ce groupe.
    for (const entryEl of children(groupEl, 'Entry')) {
      entries.push(parseEntry(entryEl, path));
    }
    // Les sous-groupes.
    for (const subGroupEl of children(groupEl, 'Group')) {
      const nameEl = child(subGroupEl, 'Name');
      const subName = nameEl?.textContent ?? '';
      processGroup(subGroupEl, path ? `${path}/${subName}` : subName);
    }
  }

  function parseEntry(
    entryEl: any,
    path: string,
  ): KdbxEntry {
    function getStr(field: string): string {
      for (const el of children(entryEl, 'String')) {
        const keyEl = child(el, 'Key');
        if (keyEl?.textContent === field) {
          const valueEl = child(el, 'Value');
          const isProtected = valueEl?.getAttribute('Protected') === 'True';
          const text = (valueEl?.textContent ?? '').trim();
          if (isProtected && text) {
            return decryptedValues.get(valueEl) ?? '';
          }
          return text;
        }
      }
      return '';
    }

    return {
      title: getStr('Title'),
      username: getStr('UserName'),
      password: getStr('Password'),
      url: getStr('URL'),
      notes: getStr('Notes'),
      tags: getStr('Tags'),
      groupPath: path,
      favorite: getStr('Favorite') === 'true',
      entryType: getStr('EntryType'),
      otp: readOtp(getStr),
      uuid: child(entryEl, 'UUID')?.textContent?.trim() ?? '',
    };
  }

  const rootGroup = child(root, 'Root') ? child(child(root, 'Root'), 'Group') : null;
  if (rootGroup) {
    processGroup(rootGroup, '');
  }

  return { name, entries };
}

/**
 * Champ TOTP d'une entrée, ramené à une valeur que `src/totp.ts` sait lire.
 *
 * KDBX4 ne normalise pas le 2FA : trois conventions coexistent, toutes lues
 * ici, sans jamais réécrire le coffre (l'extension est en lecture seule).
 *
 * 1. `OTPAuth` — convention MagicPassword (voir `core/lib/vault/entry.dart`) ;
 * 2. `otp` — convention KeePassXC ≥ 2.6 et KeeWeb : URI `otpauth://` complète ;
 * 3. `TOTP Seed` + `TOTP Settings` — convention historique (secret Base32 nu,
 *    réglages dans une chaîne `période;chiffres` voire `période;chiffres;algo`).
 *    Recomposée en URI pour n'avoir qu'un seul format en aval.
 */
function readOtp(getStr: (field: string) => string): string {
  for (const key of ['OTPAuth', 'otp', 'OTP']) {
    const value = getStr(key);
    if (value) return value;
  }

  const seed = getStr('TOTP Seed');
  if (!seed) return '';
  const [rawPeriod, rawDigits, rawAlgorithm] = (getStr('TOTP Settings') || '30;6').split(';');
  const period = Number.parseInt(rawPeriod, 10) || 30;
  const digits = Number.parseInt(rawDigits, 10) || 6;
  const algorithm = (rawAlgorithm || 'SHA1').toUpperCase();
  return (
    `otpauth://totp/?secret=${encodeURIComponent(seed)}` +
    `&period=${period}&digits=${digits}&algorithm=${algorithm}`
  );
}

// ---------------------------------------------------------------------------
// Abstraction DOM (navigateur : DOMParser natif, Node : @xmldom/xmldom)
// ---------------------------------------------------------------------------

export async function parseDom(xml: string): Promise<any> {
  if (typeof DOMParser !== 'undefined') {
    return new DOMParser().parseFromString(xml, 'application/xml');
  }
  // Node (tests) : @xmldom/xmldom.
  const { DOMParser: NodeDOMParser } = await import('@xmldom/xmldom');
  return new NodeDOMParser().parseFromString(xml, 'application/xml');
}

/** Tous les éléments avec le tagName donné, dans l'ordre du document. */
export function findAllInOrder(el: any, tagName: string, out: any[] = []): any[] {
  const nodes = el.childNodes ?? [];
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i];
    if (n.nodeType !== 1) continue;
    if (n.tagName === tagName) out.push(n);
    findAllInOrder(n, tagName, out);
  }
  return out;
}

/** Premier enfant avec le tagName donné. */
export function child(el: any, tagName: string): any | null {
  if (!el) return null;
  const nodes = el.childNodes ?? [];
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i];
    if (n.nodeType === 1 && n.tagName === tagName) return n;
  }
  return null;
}

/** Tous les enfants avec le tagName donné. */
export function children(el: any, tagName: string): any[] {
  const result: any[] = [];
  if (!el) return result;
  const nodes = el.childNodes ?? [];
  for (let i = 0; i < nodes.length; i++) {
    const n = nodes[i];
    if (n.nodeType === 1 && n.tagName === tagName) result.push(n);
  }
  return result;
}

// ---------------------------------------------------------------------------
// API principale
// ---------------------------------------------------------------------------

/**
 * Parse un fichier KDBX4 et renvoie les entrées.
 *
 * @param bytes  contenu du fichier KDBX4 (non enveloppé)
 * @param transformedKey clé KDF en cache (32 o) — sortie de l'enveloppe
 * @returns nom du coffre + liste des entrées
 */
export async function parseKdbx(
  bytes: Uint8Array,
  transformedKey: Uint8Array,
): Promise<ParsedKdbx> {
  const reader = makeReader(bytes);

  // 1. Header externe.
  const header = parseOuterHeader(reader);
  const headerBytes = reader.data.slice(0, reader.pos);

  // 2. Vérification du hash du header.
  const storedHash = reader.bytes(32);
  const calculatedHash = await sha256(headerBytes);
  if (!bytesEqual(storedHash, calculatedHash)) {
    throw new KdbxError('header hash does not match');
  }

  // 3. Clés.
  const keys = await computeKeys(header.masterSeed, transformedKey);

  // 4. Vérification du HMAC du header.
  const storedHmac = reader.bytes(32);
  const calculatedHmac = await computeHeaderHmac(headerBytes, keys.hmacKey);
  if (!bytesEqual(storedHmac, calculatedHmac)) {
    throw new KdbxError('header HMAC does not match (wrong password?)');
  }

  // 5. Corps (HMAC par blocs) → contenu chiffré.
  const encrypted = await hmacBlockTransform(keys.hmacKey, reader);

  // 6. Déchiffrement.
  let decrypted: Uint8Array;
  if (header.cipher === 'aes') {
    decrypted = aesCbcDecrypt(keys.cipherKey, header.encryptionIV, encrypted);
  } else {
    decrypted = chacha20Decrypt(keys.cipherKey, header.encryptionIV, encrypted);
  }

  // 7. Décompression.
  let content: Uint8Array;
  if (header.compression === 1) {
    content = await gzipDecompress(decrypted);
  } else {
    content = decrypted;
  }

  // 8. Header interne.
  const contentReader = makeReader(content);
  const innerHeader = parseInnerHeader(contentReader);

  // 9. XML.
  const xml = new TextDecoder().decode(contentReader.remaining());

  // 10. Déchiffrement des ProtectedString.
  const decryptProtected = await makeProtectedValueDecrypter(innerHeader);

  // 11. Parsing XML.
  return await parseXml(xml, decryptProtected);
}
