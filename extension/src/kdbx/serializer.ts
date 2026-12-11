/**
 * Serializer KDBX4 : applique des patches à un coffre ouvert et le re-scelle.
 *
 * Correspondance avec l'écrivain Dart (`core/kdbx/lib/src/kdbx_format.dart`) :
 *
 * ```
 * [en-tête externe]  ← IV régénéré (taille conservée), tout le reste identique
 * [hash SHA-256]     ← recalculé sur l'en-tête
 * [HMAC en-tête]     ← recalculé (clé HMAC dérivée du MasterSeed)
 * [corps]            ← HMAC par blocs (re-chiffré) :
 *     gzip(content) → AES-CBC+PKCS#7 (IV neuf) | ChaCha20 (nonce neuf)
 * [content]          ← en-tête interne (InnerRandomStreamKey NEUF) + XML
 * ```
 *
 * Le XML est rechargé dans un DOM, les `<Value Protected="True">` sont
 * décrptées (ancien stream, ordre du document — l'état avance par
 * ciphertext), les patches appliqués, puis tout est re-chiffré avec un
 * **nouveau stream** et re-sérialisé. C'est le miroir exact de la lecture
 * (`parseKdbx`) : même traversée, même ordre, même padding.
 *
 * Pourquoi re-chiffrer TOUT : le stream cipher des ProtectedString est à
 * état — insérer/retirer un ciphertext décale l'état de tous les suivants.
 * On repart donc d'un stream neuf (comme une sauvegarde Dart).
 */

import { cbc } from '@noble/ciphers/aes.js';
import { chacha20 } from '@noble/ciphers/chacha.js';

import { bytesEqual, sha256 } from '../crypto/hash.js';
import { randomBytes } from '../crypto/random.js';
import {
  CIPHER_AES,
  CIPHER_CHACHA20,
  HF,
  IHF,
  KdbxError,
  SIG1,
  SIG2,
  base64Decode,
  base64Encode,
  child,
  children,
  computeHeaderHmac,
  computeKeys,
  concat,
  findAllInOrder,
  gzipDecompress,
  hmacBlockTransform,
  hmacHashForBlock,
  makeInnerStream,
  makeReader,
  parseDom,
  u32le,
} from './parser.js';

/**
 * Modification à appliquer à un coffre ouvert.
 *
 * - `set-credentials` : remplace (ou crée) le `Password` / `UserName` d'une
 *   entrée existante, identifiée par son UUID (base64, comme le renvoie le
 *   parser). Le `Password` est toujours écrit protégé.
 * - `add-login` : ajoute une entrée de type login à la racine du coffre.
 */
export type VaultPatch =
  | { op: 'set-credentials'; uuid: string; password?: string; username?: string; title?: string }
  | { op: 'add-login'; title: string; username: string; password: string; url?: string };

/** Taille de bloc du HMAC (1 MiB, constante du format KDBX). */
const HMAC_BLOCK_SIZE = 1024 * 1024;

// ---------------------------------------------------------------------------
// En-tête externe
// ---------------------------------------------------------------------------

interface OuterForWrite {
  masterSeed: Uint8Array;
  cipher: 'aes' | 'chacha20';
  compression: number;
  /** IV d'origine (la taille est conservée pour le IV neuf). */
  encryptionIV: Uint8Array;
  /** Position absolue de la valeur IV dans `bytes` (pour substitution). */
  ivOffset: number;
  /** Octets de l'en-tête externe complet (fin du EndOfHeader incluse). */
  headerBytes: Uint8Array;
  /** Position absolue du hash de fin d'en-tête (= fin de headerBytes). */
  headerEnd: number;
}

/** Traverse l'en-tête externe en consignant l'offset de l'IV. */
function walkOuterHeader(bytes: Uint8Array): OuterForWrite {
  const reader = makeReader(bytes);
  const sig1 = reader.u32();
  const sig2 = reader.u32();
  if (sig1 !== SIG1 || sig2 !== SIG2) {
    throw new KdbxError('bad KDBX signature');
  }
  const versionMinor = reader.u16();
  const versionMajor = reader.u16();
  if (versionMajor !== 4) {
    throw new KdbxError(`unsupported KDBX version: ${versionMajor}.${versionMinor}`);
  }

  let masterSeed: Uint8Array | null = null;
  let encryptionIV: Uint8Array | null = null;
  let ivOffset = -1;
  let cipherBytes: Uint8Array | null = null;
  let compression = 0;

  for (;;) {
    const fieldPos = reader.pos;
    const fieldId = reader.u8();
    if (fieldId === HF.EndOfHeader) {
      reader.u32(); // taille (0)
      break;
    }
    const size = reader.u32();
    const value = reader.bytes(size);
    switch (fieldId) {
      case HF.CipherID:
        cipherBytes = value;
        break;
      case HF.CompressionFlags:
        compression = new DataView(value.buffer, value.byteOffset, 4).getUint32(0, true);
        break;
      case HF.MasterSeed:
        masterSeed = value;
        break;
      case HF.EncryptionIV:
        encryptionIV = value;
        // Valeur IV : id (1 o) + taille (4 o) avant les octets.
        ivOffset = fieldPos + 5;
        break;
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
  let cipher: 'aes' | 'chacha20';
  if (bytesEqual(cipherBytes, CIPHER_AES)) cipher = 'aes';
  else if (bytesEqual(cipherBytes, CIPHER_CHACHA20)) cipher = 'chacha20';
  else throw new KdbxError('unsupported cipher');

  const headerEnd = reader.pos;
  return {
    masterSeed,
    cipher,
    compression,
    encryptionIV,
    ivOffset,
    headerBytes: bytes.slice(0, headerEnd),
    headerEnd,
  };
}

// ---------------------------------------------------------------------------
// En-tête interne
// ---------------------------------------------------------------------------

interface InnerForWrite {
  streamId: number;
  /** Clé du stream d'origine (64 o) — sert au déchiffrement des valeurs. */
  streamKey: Uint8Array;
  /** Position absolue de la clé dans `content` (pour substitution). */
  keyOffset: number;
  /** Position où commence le XML dans `content`. */
  xmlStart: number;
}

/** Traverse l'en-tête interne (après décompression) en consignant la clé. */
function walkInnerHeader(content: Uint8Array): InnerForWrite {
  const view = new DataView(content.buffer, content.byteOffset, content.byteLength);
  let pos = 0;
  let streamId = 0;
  let streamKey: Uint8Array | null = null;
  let keyOffset = -1;

  for (;;) {
    if (pos >= content.length) throw new KdbxError('inner header truncated');
    const fieldId = content[pos];
    pos += 1;
    if (fieldId === IHF.EndOfHeader) {
      pos += 4; // taille (0)
      break;
    }
    if (pos + 4 > content.length) throw new KdbxError('inner header field truncated');
    const size = view.getUint32(pos, true);
    pos += 4;
    if (pos + size > content.length) throw new KdbxError('inner header field truncated');
    if (fieldId === IHF.InnerRandomStreamID) {
      streamId = view.getUint32(pos, true);
    } else if (fieldId === IHF.InnerRandomStreamKey) {
      streamKey = content.slice(pos, pos + size);
      keyOffset = pos;
    }
    pos += size;
  }

  if (!streamKey || streamKey.length !== 64) {
    throw new KdbxError('missing or invalid InnerRandomStreamKey');
  }
  return { streamId, streamKey, keyOffset, xmlStart: pos };
}

// ---------------------------------------------------------------------------
// Corps chiffré
// ---------------------------------------------------------------------------

/** Transforme (chiffre) le corps en blocs HMAC — miroir de `hmacBlockTransform`. */
async function hmacBlockEncrypt(hmacKey: Uint8Array, data: Uint8Array): Promise<Uint8Array> {
  const parts: Uint8Array[] = [];
  let blockIndex = 0;
  let offset = 0;
  for (;;) {
    const block = data.slice(offset, offset + HMAC_BLOCK_SIZE);
    parts.push(await hmacHashForBlock(hmacKey, blockIndex, block));
    parts.push(u32le(block.length));
    if (block.length < 1) break; // bloc vide final : hash + longueur, puis fin
    parts.push(block);
    offset += block.length;
    blockIndex++;
  }
  return concat(...parts);
}

/** Compression gzip via CompressionStream (natif ; miroir de gzipDecompress). */
async function gzipCompress(data: Uint8Array): Promise<Uint8Array> {
  const cs = new CompressionStream('gzip');
  const writer = cs.writable.getWriter();
  const writePromise = writer.write(data as BufferSource);
  writer.close();
  const chunks: Uint8Array[] = [];
  const reader = cs.readable.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (value && value.length > 0) chunks.push(value);
  }
  await writePromise;
  return concat(...chunks);
}

// ---------------------------------------------------------------------------
// DOM : sérialisation + patches
// ---------------------------------------------------------------------------

/** Sérialise le DOM (XMLSerializer natif, @xmldom/xmldom en Node). */
async function serializeDom(doc: any): Promise<string> {
  if (typeof XMLSerializer !== 'undefined') {
    return new XMLSerializer().serializeToString(doc);
  }
  const { XMLSerializer: NodeXMLSerializer } = await import('@xmldom/xmldom');
  return new NodeXMLSerializer().serializeToString(doc);
}

/**
 * Crée `<String><Key>k</Key><Value[v]>v</Value></String>`, inséré avant
 * `<History>` si présent (sinus : appended) — comme le fait l'écrivain Dart.
 */
function addString(
  doc: any,
  entryEl: any,
  key: string,
  value: string,
  protectedValue: boolean,
): void {
  const stringEl = doc.createElement('String');
  const keyEl = doc.createElement('Key');
  keyEl.textContent = key;
  const valueEl = doc.createElement('Value');
  if (protectedValue) valueEl.setAttribute('Protected', 'True');
  valueEl.textContent = value;
  stringEl.appendChild(keyEl);
  stringEl.appendChild(valueEl);
  const historyEl = child(entryEl, 'History');
  if (historyEl) entryEl.insertBefore(stringEl, historyEl);
  else entryEl.appendChild(stringEl);
}

/** Remplace la `<Value>` d'un String existant ; le crée sinon. */
function setString(
  doc: any,
  entryEl: any,
  key: string,
  value: string,
  opts: { makeProtected?: boolean },
): void {
  let stringEl: any = null;
  for (const s of children(entryEl, 'String')) {
    const keyEl = child(s, 'Key');
    if (keyEl && keyEl.textContent === key) {
      stringEl = s;
      break;
    }
  }
  if (!stringEl) {
    addString(doc, entryEl, key, value, opts.makeProtected === true);
    return;
  }
  let valueEl = child(stringEl, 'Value');
  if (!valueEl) {
    valueEl = doc.createElement('Value');
    stringEl.appendChild(valueEl);
  }
  valueEl.textContent = value;
  if (opts.makeProtected) valueEl.setAttribute('Protected', 'True');
}

/** `set-credentials` : mot de passe / utilisateur / titre d'une entrée existante.
 *
 * L'URL est volontairement exclue : c'est la clé de correspondance de
 * l'autofill, la modifier changerait sur quels sites l'entrée se remplit —
 * réservé à l'app. */
function applySetCredentials(
  doc: any,
  patch: Extract<VaultPatch, { op: 'set-credentials' }>,
): void {
  const liveEntries = findAllInOrder(doc.documentElement, 'Entry').filter(
    (el) => el.parentNode?.localName !== 'History',
  );
  const target = liveEntries.find(
    (el) => (child(el, 'UUID')?.textContent ?? '').trim() === patch.uuid,
  );
  if (!target) {
    throw new KdbxError(`no entry with UUID ${patch.uuid}`);
  }
  if (patch.password !== undefined) {
    setString(doc, target, 'Password', patch.password, { makeProtected: true });
  }
  if (patch.username !== undefined) {
    setString(doc, target, 'UserName', patch.username, {});
  }
  if (patch.title !== undefined) {
    setString(doc, target, 'Title', patch.title, {});
  }
}

/**
 * Date KDBX4 : secondes depuis l'an 1 (uint64 LE) en base64 — le format que
 * le fork Dart écrit (`DateTimeUtcNode.encode`, EpochSeconds).
 */
function kdbx4DateBase64(date: Date): string {
  const seconds = Math.floor(date.getTime() / 1000) + 62135596800;
  const buf = new Uint8Array(8);
  new DataView(buf.buffer).setBigUint64(0, BigInt(seconds), true);
  return base64Encode(buf);
}

/**
 * Nœud `<Times>` d'une entrée ajoutée — exigé par tout lecteur KDBX4 sérieux
 * (le fork Dart le lis en `.single`). Écrit dans le même ordre et avec les
 * mêmes valeurs que `KdbxTimes.create` du fork (maintenant, sans expiration).
 * Inséré juste après l'`<UUID>`, avant les `<String>` (ordre du schéma).
 */
function addTimes(doc: any, entryEl: any): void {
  const now = kdbx4DateBase64(new Date());
  const timesEl = doc.createElement('Times');
  const fields: ReadonlyArray<readonly [string, string]> = [
    ['CreationTime', now],
    ['LastModificationTime', now],
    ['LastAccessTime', now],
    ['ExpiryTime', now],
    ['Expires', 'false'],
    ['UsageCount', '0'],
    ['LocationChanged', now],
  ];
  for (const [name, value] of fields) {
    const el = doc.createElement(name);
    el.textContent = value;
    timesEl.appendChild(el);
  }
  const uuidEl = child(entryEl, 'UUID');
  if (uuidEl?.nextSibling) {
    entryEl.insertBefore(timesEl, uuidEl.nextSibling);
  } else {
    entryEl.appendChild(timesEl);
  }
}

/** `add-login` : nouvelle entrée de login dans le groupe racine. */
function applyAddLogin(doc: any, patch: Extract<VaultPatch, { op: 'add-login' }>): void {
  const rootNode = child(doc.documentElement, 'Root');
  const rootGroup = rootNode ? child(rootNode, 'Group') : null;
  if (!rootGroup) {
    throw new KdbxError('vault has no Root/Group — cannot add an entry');
  }
  const entryEl = doc.createElement('Entry');
  const uuidEl = doc.createElement('UUID');
  uuidEl.textContent = base64Encode(randomBytes(16));
  entryEl.appendChild(uuidEl);
  addTimes(doc, entryEl);
  addString(doc, entryEl, 'Title', patch.title, false);
  addString(doc, entryEl, 'UserName', patch.username, false);
  addString(doc, entryEl, 'Password', patch.password, true);
  if (patch.url) {
    addString(doc, entryEl, 'URL', patch.url, false);
  }
  addString(doc, entryEl, 'EntryType', 'web', false);
  rootGroup.appendChild(entryEl);
}

// ---------------------------------------------------------------------------
// Point d'entrée
// ---------------------------------------------------------------------------

/**
 * Patche un KDBX4 ouvert et le re-scelle (tout ré-chiffré, streams neufs).
 *
 * @param bytes          KDBX4 complet tel que lu (`openEnvelope` → ciphertext)
 * @param transformedKey clé KDF transformée (32 o) — celle de l'ouverture
 * @param patches        modifications à appliquer (dans l'ordre)
 * @returns              KDBX4 re-scellé, prêt à être enveloppé (`sealVault`)
 * @throws {KdbxError}   en-tête incohérent, HMAC invalide (mauvaise clé),
 *                       UUID introuvable, chiffrement non supporté
 */
export async function patchKdbx(
  bytes: Uint8Array,
  transformedKey: Uint8Array,
  patches: readonly VaultPatch[],
): Promise<Uint8Array> {
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();

  // 1. En-tête externe.
  const outer = walkOuterHeader(bytes);

  // 2. Hash + HMAC de l'en-tête (détecte une transformedKey erronée).
  const hashOffset = outer.headerEnd;
  const storedHash = bytes.slice(hashOffset, hashOffset + 32);
  if (!bytesEqual(storedHash, await sha256(outer.headerBytes))) {
    throw new KdbxError('header hash does not match');
  }
  const keys = await computeKeys(outer.masterSeed, transformedKey);
  const storedHmac = bytes.slice(hashOffset + 32, hashOffset + 64);
  if (!bytesEqual(storedHmac, await computeHeaderHmac(outer.headerBytes, keys.hmacKey))) {
    throw new KdbxError('header HMAC does not match (wrong transformed key?)');
  }

  // 3. Corps : dé-transforme (HMAC), déchiffre, décompresse.
  const encrypted = await hmacBlockTransform(
    keys.hmacKey,
    makeReader(bytes.slice(hashOffset + 64)),
  );
  let decrypted: Uint8Array;
  if (outer.cipher === 'aes') {
    // noble v2 : PKCS#7 activé par défaut (dépadding à la lecture).
    decrypted = cbc(keys.cipherKey, outer.encryptionIV).decrypt(encrypted);
  } else {
    decrypted = chacha20(keys.cipherKey, outer.encryptionIV, encrypted);
  }
  const content = outer.compression === 1 ? await gzipDecompress(decrypted) : decrypted;

  // 4. En-tête interne : clé de stream NEUVE (le reste est conservé).
  const inner = walkInnerHeader(content);
  const newStreamKey = randomBytes(64);

  // 5. XML → DOM.
  const doc = await parseDom(decoder.decode(content.slice(inner.xmlStart)));

  // 6. Déchiffrement des ProtectedString (ancien stream, ordre du document).
  //    Le stream est à état : il faut consommer TOUS les ciphertexts dans
  //    l'ordre, y compris ceux que les patches ne toucheront pas.
  const oldStream = await makeInnerStream({
    innerRandomStreamId: inner.streamId,
    innerRandomStreamKey: inner.streamKey,
  });
  for (const valueEl of findAllInOrder(doc.documentElement, 'Value')) {
    if (valueEl.getAttribute('Protected') !== 'True') continue;
    const text = (valueEl.textContent ?? '').trim();
    if (!text) {
      valueEl.textContent = ''; // vide d'origine : normalisé
      continue;
    }
    valueEl.textContent = decoder.decode(oldStream(base64Decode(text)));
  }

  // 7. Patches (sur valeurs en clair).
  for (const patch of patches) {
    switch (patch.op) {
      case 'set-credentials':
        applySetCredentials(doc, patch);
        break;
      case 'add-login':
        applyAddLogin(doc, patch);
        break;
      default: {
        const exhaustive: never = patch;
        throw new KdbxError(`unknown patch op: ${JSON.stringify(exhaustive)}`);
      }
    }
  }

  // 8. Re-chiffrement des ProtectedString (nouveau stream) + sérialisation.
  //    Pas de trim ici : le texte clair peut légitimement contenir des
  //    espaces en début/fin (mot de passe) ; seul le vide est laissé tel quel.
  const newStream = await makeInnerStream({
    innerRandomStreamId: inner.streamId,
    innerRandomStreamKey: newStreamKey,
  });
  for (const valueEl of findAllInOrder(doc.documentElement, 'Value')) {
    if (valueEl.getAttribute('Protected') !== 'True') continue;
    const text = valueEl.textContent ?? '';
    if (text === '') continue;
    valueEl.textContent = base64Encode(newStream(encoder.encode(text)));
  }
  let xmlOut = await serializeDom(doc);
  if (!xmlOut.startsWith('<?xml')) {
    xmlOut = '<?xml version="1.0" encoding="utf-8" standalone="yes"?>' + xmlOut;
  }
  const xmlBytes = encoder.encode(xmlOut);

  // 9. Repli du content : en-tête interne (clé neuve) + XML.
  const contentOut = concat(
    content.slice(0, inner.keyOffset),
    newStreamKey,
    content.slice(inner.keyOffset + inner.streamKey.length, inner.xmlStart),
    xmlBytes,
  );

  // 10. Compression → chiffrement (IV/nonce neuf) → blocs HMAC.
  let body = outer.compression === 1 ? await gzipCompress(contentOut) : contentOut;
  const newIv = randomBytes(outer.encryptionIV.length);
  if (outer.cipher === 'aes') {
    // noble v2 : PKCS#7 automatique à l'écriture (comme la Dart).
    body = cbc(keys.cipherKey, newIv).encrypt(body);
  } else {
    body = chacha20(keys.cipherKey, newIv, body);
  }
  const transformed = await hmacBlockEncrypt(keys.hmacKey, body);

  // 11. En-tête neuf : IV substitué sur place (même taille), hash + HMAC
  //     recalculés sur l'en-tête complet.
  const headerOut = concat(
    outer.headerBytes.slice(0, outer.ivOffset),
    newIv,
    outer.headerBytes.slice(outer.ivOffset + outer.encryptionIV.length),
  );
  return concat(
    headerOut,
    await sha256(headerOut),
    await computeHeaderHmac(headerOut, keys.hmacKey),
    transformed,
  );
}