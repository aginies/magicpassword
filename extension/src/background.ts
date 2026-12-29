/**
 * Service worker (MV3) : routeur de messages + ouverture du coffre.
 *
 * Seule instance à détenir les entrées déchiffrées. Elles vivent dans
 * `chrome.storage.session` (mémoire, purgée à la fermeture du navigateur)
 * avec un auto-lock par inactivité, **configurable (1–5 min)** : une alarme
 * `vault-lock` purge le coffre après N minutes sans activité **utilisateur**
 * (ouverture depuis le popup, remplissage effectif). L'activité passive d'une
 * page (mutations DOM → GET_ENTRIES) ne reporte jamais le verrouillage.
 *
 * Deux sources de coffre, au choix de l'utilisateur (`vaultSource`) :
 * - **local** : un fichier `.mpvault` chargé par le popup ; lecture seule.
 * - **online** : le serveur de synchronisation (login → jeton en
 *   `storage.session`, pull → blob chiffré, déchiffrement local). Le coffre
 *   est **modifiable** depuis le popup : sauvegarde immédiate sous verrou
 *   (`lock → pull → push → unlock`, voir le plan
 *   `plan/2026-12-08_extension-push.md`).
 *
 * Le mot de passe maître (et le mot de passe serveur, en ligne) ne sont
 * JAMAIS persistés : utilisés une fois, puis jetés. Seule la **clé KDF**
 * (dérivée du mot de passe, déjà exposée par les entrées en clair de la
 * session) est mise en cache en `storage.session` — elle permet de re-sceller
 * un blob frais sous verrou sans redemander le mot de passe. Les préférences
 * non sensibles (source, auto-lock, serveur, dernière entrée) restent en
 * `storage.local`.
 *
 * Exposition minimale : `GET_ENTRIES` venu d'un content script ne renvoie que
 * les entrées correspondant à l'URL de la frame émettrice (`sender.url`) ;
 * le raccourci clavier diffuse une offre sans secret (`FILL_OFFER`) et n'envoie
 * l'entrée qu'à la frame qui l'accepte, après revalidation de son URL.
 */

import {
  openEnvelope,
  openEnvelopeWithKey,
  VaultKeysChangedError,
  WrongPasswordError,
} from './crypto/vault_open.js';
import { CorruptVaultError, UnsupportedVaultError } from './crypto/envelope.js';
import { sealVault } from './crypto/vault_seal.js';
import { sha256 } from './crypto/hash.js';
import { parseKdbx, KdbxError } from './kdbx/parser.js';
import { patchKdbx, type VaultPatch } from './kdbx/serializer.js';
import type { KdbxEntry } from './kdbx/parser.js';
import type {
  RequestMsg,
  ResponseMsg,
  ContentMsg,
  ContentFormResponse,
  VaultSource,
  CapturedLogin,
} from './messages.js';
import { SyncClient } from './sync/sync_client.js';
import {
  SyncAuthError,
  SyncLockedError,
  SyncNetworkError,
  SyncPermissionError,
  SyncError,
} from './sync/types.js';
import { matchesUrl } from './url_match.js';
import { visibleEntries } from './entry_type.js';
import browser from './browser.js';
import type { Runtime } from 'webextension-polyfill';

// NB : le KDF (Argon2d) est en TypeScript pur (`crypto/argon2.ts`,
// `@noble/hashes`) — aucun WASM à charger, donc rien à bloquer en CSP et aucune
// dépendance au `fetch` interne d'un module compilé.

/** Durée d'inactivité avant verrouillage automatique (défaut, en minutes). */
const DEFAULT_AUTO_LOCK_MIN = 5;
/**
 * Durées d'auto-lock proposées (minutes), alignées sur les `<option>` de
 * `welcome.html` : de la minute au jour.
 *
 * C'est une liste fermée, pas un intervalle : une valeur arbitraire venue de
 * `storage.local` (écriture par une autre version, réglage bricolé) est
 * ignorée au profit du défaut. Sans cela, un « 0 » ou un « 100000 » stocké
 * allongerait la session déverrouillée hors de tout contrôle.
 */
const AUTO_LOCK_CHOICES: readonly number[] = [1, 2, 3, 4, 5, 10, 30, 60, 720, 1440];
const VAULT_KEY = 'vault';
/**
 * Timestamp d'activité du coffre, dans une clé **séparée**.
 *
 * `touchVault` est appelé à chaque action utilisateur ; réécrire l'objet
 * `vault` complet (toutes les entrées) à chaque fois coûtait un
 * structured-clone de plusieurs centaines de Ko. La date seule est un nombre.
 */
const VAULT_ACTIVITY_KEY = 'vaultActivity';
/** Alarme de verrouillage dur (purge même sans aucune requête). */
const LOCK_ALARM = 'vault-lock';
/** Alarme d'effacement du presse-papiers après copie d'un secret. */
const CLIPBOARD_ALARM = 'clipboard-clear';
/** Délai avant effacement du presse-papiers (assez long pour coller). */
const CLIPBOARD_CLEAR_MS = 45_000;
/** Offre de remplissage en attente (raccourci clavier), usage unique. */
const PENDING_FILL_KEY = 'pendingFill';
/** Durée de validité d'une offre de remplissage. */
const PENDING_FILL_TTL_MS = 10_000;

// ─── Réglages non sensibles (storage.local) ─────────────────────────────────
/** Clé `storage.local` de la source du coffre ('local' | 'online'). */
const VAULT_SOURCE_KEY = 'vaultSource';
/** Clé `storage.local` de l'auto-lock en minutes (voir [AUTO_LOCK_CHOICES]). */
const AUTO_LOCK_KEY = 'autoLockMinutes';
/** Clé `storage.local` de l'URL du serveur (mode online). */
const SERVER_URL_KEY = 'serverUrl';
/** Clé `storage.local` de l'email de connexion (mode online). */
const EMAIL_KEY = 'email';
/**
 * Clé `storage.local` de la copie mémorisée du fichier (versions ≤ 0.6.0).
 * La « mémorisation » a été retirée : on purge la clé orpheline à la mise à
 * jour ([cleanupRemembered]).
 */
const REMEMBERED_KEY = 'rememberedVault';

// ─── Session de synchronisation (storage.session, JAMAIS storage.local) ─────
/** Jeton serveur (effacé à la fermeture du navigateur). */
const SYNC_TOKEN_KEY = 'syncToken';
/**
 * « Rester connecté » n'existe plus : le jeton serveur ne vit que dans
 * `storage.session` (portée = la session du navigateur).
 *
 * Avant, il était aussi copié en clair dans `storage.local` pour éviter de
 * redemander le mot de passe serveur après un redémarrage. C'était un Bearer
 * de 24 h écrit en clair sur le disque : lisible par toute sauvegarde du
 * profil, tout autre profil mal isolé, et par un accès lecture au répertoire
 * du navigateur — pour un simple confort de saisie. Le jeton s'obtient en
 * quelques secondes avec le mot de passe serveur, redemandé une fois par
 * session de navigateur (voir `extension/README.md`, « Jeton de session »).
 */
const LAST_BLOB_KEY = 'lastBlob';

/** Clé `storage.local` de la dernière entrée utilisée (raccourci clavier). */
const LAST_USED_KEY = 'lastUsed';
/**
 * Clé `storage.local` de la dernière entrée utilisée **par site** (panneau +
 * remplissage automatique : sur un site à plusieurs comptes, la plus récente
 * d'abord). Distinct de [LAST_USED_KEY], qui sert au raccourci clavier et ne
 * retient qu'une seule entrée globale.
 */
const LAST_USED_SITE_KEY = 'lastUsedBySite';
/** Taille maximale de l'historique par site (les plus anciens sont évincés). */
const LAST_USED_SITE_MAX = 200;
const COMMAND_FILL_LAST = 'fill-last-used';

interface LastUsed {
  url: string;
  username: string;
}

/** Historique par site : URL d'entrée → identifiant + horodatage. */
type LastUsedBySiteMap = Record<string, { username: string; at: number }>;

/**
 * Retient la dernière entrée utilisée pour un site (panneau + autofill).
 *
 * Non bloquant : un échec de stockage n'empêche pas le remplissage, il ne
 * prive que de l'ordre « dernière utilisée d'abord ».
 */
async function noteUsedSite(url: string, username: string): Promise<void> {
  try {
    const stored = (await browser.storage.local.get(LAST_USED_SITE_KEY)) as Record<
      string,
      LastUsedBySiteMap | undefined
    >;
    const map: LastUsedBySiteMap = { ...(stored[LAST_USED_SITE_KEY] ?? {}) };
    map[url] = { username, at: Date.now() };
    // Plafond de taille : on évince les plus anciens (l'historique n'est pas
    // une donnée de valeur, pas de quota à faire exploser).
    const keys = Object.keys(map);
    if (keys.length > LAST_USED_SITE_MAX) {
      keys.sort((a, b) => map[a].at - map[b].at);
      for (const k of keys.slice(0, keys.length - LAST_USED_SITE_MAX)) delete map[k];
    }
    await browser.storage.local.set({ [LAST_USED_SITE_KEY]: map });
  } catch {
    /* non bloquant (voir plus haut) */
  }
}

/**
 * Décode une chaîne base64 en `Uint8Array` (inverse de `btoa`).
 *
 * Le popup envoie le fichier en base64 (JSON-safe) ; on le décode ici avant
 * de l'alimenter au parseur d'enveloppe.
 */
function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

/** Encode des octets en base64 (inverse de [b64ToBytes], JSON-safe). */
function bytesToB64(bytes: Uint8Array): string {
  const CHUNK = 0x8000;
  let bin = '';
  for (let i = 0; i < bytes.length; i += CHUNK) {
    bin += String.fromCharCode(...bytes.subarray(i, i + CHUNK));
  }
  return btoa(bin);
}

/** Hexadécimal minuscule des octets (checksums du contrat serveur). */
function toHex(bytes: Uint8Array): string {
  let hex = '';
  for (const b of bytes) hex += b.toString(16).padStart(2, '0');
  return hex;
}

interface StoredVault {
  name: string;
  entries: KdbxEntry[];
  openedAt: number;
  lastActivity: number;
}

/**
 * Durée d'inactivité avant verrouillage (ms), lue des réglages (1 min → 24 h).
 *
 * Non bloquant : un échec de lecture retombe sur le défaut (5 min).
 */
async function getLockMs(): Promise<number> {
  try {
    const stored = (await browser.storage.local.get(AUTO_LOCK_KEY)) as Record<
      string,
      number | undefined
    >;
    const min = stored[AUTO_LOCK_KEY];
    if (typeof min === 'number' && AUTO_LOCK_CHOICES.includes(min)) {
      return min * 60_000;
    }
  } catch {
    /* défaut */
  }
  return DEFAULT_AUTO_LOCK_MIN * 60_000;
}

/** (Re)programme le verrouillage dur selon la durée réglée. */
async function scheduleVaultLock(): Promise<void> {
  const ms = await getLockMs();
  await browser.alarms.create(LOCK_ALARM, { delayInMinutes: ms / 60_000 });
}

/**
 * Copie mémoire du coffre déchiffré (`null` = pas lu / verrouillé).
 *
 * `storage.session` reste la source de vérité — il survit à la suspension du
 * service worker (MV3), la mémoire non. Mais chaque lecture y coûte une IPC
 * **et** un structured-clone de toutes les entrées : sur le chemin chaud
 * (badge → `GET_ENTRIES` → panneau), c'est le poste le plus lourd d'un gros
 * coffre. L'objet est donc gardé en mémoire et n'est réécrit qu'aux
 * transitions ; [storeVault] et [clearVault] sont les seuls écrivains.
 */
let vaultCache: StoredVault | null = null;

/**
 * Login capturé depuis une page (content script), en attente de la proposition
 * « Enregistrer ce login ? » dans le popup.
 *
 * **Mémoire seule** : jamais écrit sur disque (contrairement au coffre), car
 * il contient un mot de passe tapé. Effacé au verrouillage ([clearVault]) et
 * périmé après [CAPTURE_TTL_MS]. Un seul slot : la capture la plus récente
 * écrase la précédente.
 */
let pendingCapture: { capture: CapturedLogin; at: number } | null = null;

/** Durée de vie d'une capture proposée (au-delà, on l'oublie). */
const CAPTURE_TTL_MS = 10 * 60_000;

/**
 * Validation de TOUS les champs d'un patch (typeof + bornes) — même logique
 * que la validation de `CAPTURED_LOGIN` ci-dessous : un message malformé doit
 * être rejeté proprement (`bad-patch`), jamais propager un TypeError dans le
 * catch global ni stocker un champ non-string qui partirait tel quel en
 * sérialiseur KDBX.
 */
function isValidPatch(p: unknown): boolean {
  if (typeof p !== 'object' || p === null) return false;
  const patch = p as Record<string, unknown>;
  switch (patch.op) {
    case 'set-credentials':
      // Une cible UUID connue ; mot de passe / utilisateur / titre optionnels
      // mais bornés si présents (au moins mot de passe ou utilisateur doit
      // être fourni). Le titre est validé comme les autres champs : le
      // serializer l'écrit tel quel dans le XML KDBX.
      return (
        typeof patch.uuid === 'string' &&
        patch.uuid.length > 0 &&
        patch.uuid.length <= 64 &&
        (patch.password !== undefined || patch.username !== undefined) &&
        (patch.password === undefined ||
          (typeof patch.password === 'string' && patch.password.length <= 4096)) &&
        (patch.username === undefined ||
          (typeof patch.username === 'string' && patch.username.length <= 1024)) &&
        (patch.title === undefined ||
          (typeof patch.title === 'string' && patch.title.length <= 512))
      );
    case 'add-login':
      return (
        typeof patch.title === 'string' &&
        patch.title.length > 0 &&
        patch.title.length <= 512 &&
        typeof patch.username === 'string' &&
        patch.username.length <= 1024 &&
        typeof patch.password === 'string' &&
        patch.password.length > 0 &&
        patch.password.length <= 4096 &&
        (patch.url === undefined ||
          (typeof patch.url === 'string' && patch.url.length <= 2048))
      );
    default:
      return false;
  }
}

/** Écrit le coffre (mémoire + `storage.session`). */
async function storeVault(vault: StoredVault): Promise<void> {
  // Les types masqués (clés GnuPG) ne sortent jamais du background : filtre
  // au chemin unique d'écriture, donc popup, panneau, remplissage et
  // raccourci voient la même liste. Purement affichage — le push re-patche
  // les octets KDBX du serveur, les entrées filtrées n'y retournent pas.
  vaultCache = { ...vault, entries: visibleEntries(vault.entries) };
  await browser.storage.session.set({
    [VAULT_KEY]: vaultCache,
    [VAULT_ACTIVITY_KEY]: vault.lastActivity,
  });
}

/** Efface le coffre (mémoire + `storage.session`). */
async function clearVault(): Promise<void> {
  vaultCache = null;
  // Une capture en attente contient un mot de passe tapé : elle part avec le
  // coffre (verrouillage explicite, auto-lock, changement de coffre).
  pendingCapture = null;
  await browser.storage.session.remove([
    VAULT_KEY,
    VAULT_ACTIVITY_KEY,
    VAULT_KEYS_KEY,
  ]);
}

/** Lit le coffre stocké ; verrouille s'il est périmé (auto-lock). */
async function getVault(): Promise<StoredVault | null> {
  let vault = vaultCache;
  if (!vault) {
    // Chemin froid (service worker réveillé) : la session fait foi.
    const stored = (await browser.storage.session.get([
      VAULT_KEY,
      VAULT_ACTIVITY_KEY,
    ])) as Record<string, unknown>;
    vault = (stored[VAULT_KEY] as StoredVault | undefined) ?? null;
    const activity = stored[VAULT_ACTIVITY_KEY];
    if (vault && typeof activity === 'number' && activity > vault.lastActivity) {
      vault.lastActivity = activity;
    }
    vaultCache = vault;
  }
  if (!vault) return null;
  const lockMs = await getLockMs();
  if (Date.now() - vault.lastActivity > lockMs) {
    await clearVault();
    await browser.alarms.clear(LOCK_ALARM);
    return null;
  }
  return vault;
}

/**
 * Rafraîchit le timestamp d'activité (reporte l'auto-lock).
 *
 * Appelé uniquement sur activité **utilisateur** : lecture depuis le popup,
 * action explicite dans le panneau, remplissage effectif (`NOTE_USED`).
 * Jamais sur un simple `GET_ENTRIES` de content script : une page ne doit pas
 * pouvoir maintenir le coffre ouvert en mutant son DOM.
 */
async function touchVault(vault: StoredVault): Promise<void> {
  vault.lastActivity = Date.now();
  vaultCache = vault;
  // Seule la date est réécrite : inutile de re-sérialiser toutes les entrées.
  await browser.storage.session.set({ [VAULT_ACTIVITY_KEY]: vault.lastActivity });
  await scheduleVaultLock();
}

/**
 * Migration : la « mémorisation » du fichier (versions ≤ 0.6.0) a été retirée.
 * On purge la clé orpheline `rememberedVault` à la mise à jour : la copie du
 * fichier n'est plus utilisée (le mode local re-charge le fichier à chaque
 * session, le mode online le récupère du serveur).
 */
async function cleanupRemembered(): Promise<void> {
  try {
    await browser.storage.local.remove(REMEMBERED_KEY);
  } catch {
    /* non bloquant */
  }
}

// ─── Réglages non sensibles (storage.local) ─────────────────────────────────

/** Réglages non sensibles de l'extension. */
interface ExtensionSettings {
  vaultSource: VaultSource;
  autoLockMinutes: number;
  serverUrl: string;
  email: string;
}

/**
 * Lit les réglages (`storage.local`) avec leurs valeurs par défaut : source
 * `local`, auto-lock 5 min, serveur/email vides.
 */
let settingsCache: ExtensionSettings | null = null;

async function getSettings(): Promise<ExtensionSettings> {
  if (settingsCache) return settingsCache;
  const stored = (await browser.storage.local.get([
    VAULT_SOURCE_KEY,
    AUTO_LOCK_KEY,
    SERVER_URL_KEY,
    EMAIL_KEY,
  ])) as Record<string, unknown>;
  const storedLock = stored[AUTO_LOCK_KEY];
  settingsCache = {
    vaultSource: stored[VAULT_SOURCE_KEY] === 'online' ? 'online' : 'local',
    autoLockMinutes:
      typeof storedLock === 'number' && AUTO_LOCK_CHOICES.includes(storedLock)
        ? storedLock
        : DEFAULT_AUTO_LOCK_MIN,
    serverUrl:
      typeof stored[SERVER_URL_KEY] === 'string'
        ? (stored[SERVER_URL_KEY] as string)
        : '',
    email: typeof stored[EMAIL_KEY] === 'string' ? (stored[EMAIL_KEY] as string) : '',
  };
  return settingsCache;
}

/** Écrit les réglages fournis (les autres sont laissés tels quels). */
async function setSettings(partial: Partial<ExtensionSettings>): Promise<void> {
  const updates: Record<string, unknown> = {};
  if (partial.vaultSource !== undefined) updates[VAULT_SOURCE_KEY] = partial.vaultSource;
  if (partial.autoLockMinutes !== undefined) {
    // Hors liste (page modifiée, message forgé) : on retombe sur le défaut
    // plutôt que d'inventer une durée.
    const min = Math.round(partial.autoLockMinutes);
    updates[AUTO_LOCK_KEY] = AUTO_LOCK_CHOICES.includes(min) ? min : DEFAULT_AUTO_LOCK_MIN;
  }
  if (partial.serverUrl !== undefined) updates[SERVER_URL_KEY] = partial.serverUrl.trim();
  if (partial.email !== undefined) updates[EMAIL_KEY] = partial.email.trim();
  if (Object.keys(updates).length) await browser.storage.local.set(updates);
  // Le cache mémoire ne doit jamais masquer une écriture : on l'invalide (le
  // service worker va relire `storage.local`, seule source de vérité).
  settingsCache = null;
}

// ─── Synchronisation (serveur en ligne) ─────────────────────────────

/** Dernier blob chiffré récupéré (repli hors-ligne, dans la session). */
interface CachedBlob {
  blobB64: string;
  version: number;
  timestamp: number;
  checksum: string;
}

/**
 * Matériau de clés du coffre, mis en cache à l'unlock (**mode en ligne
 * uniquement**).
 *
 * `storage.session` = RAM seule, purgé au verrouillage / à la déconnexion,
 * JAMAIS sur disque. Suffit pour re-déchiffrer un blob frais tiré sous verrou
 * et le re-sceller, sans redemander le mot de passe maître (qui, lui, n'est
 * pas conservé). Le `kdfKey` reste valide aux pushes suivants car `save()`
 * conserve `outerSalt` / `kemPublicKey` / params KDF — même principe que
 * `VaultFile.save` côté Dart.
 */
interface VaultKeys {
  /** Clé KDF (32 o), base64. */
  kdfKeyB64: string;
  /** Sel externe de l'enveloppe, base64 (conservé par `save()`). */
  outerSaltB64: string;
  /** Clé publique KEM de l'enveloppe, base64 (conservée par `save()`). */
  kemPublicKeyB64: string;
  kdfMemoryKiB: number;
  kdfIterations: number;
  kdfParallelism: number;
  kdfVersion: number;
}

/** Clé `storage.session` du matériau de clés (voir [VaultKeys]). */
const VAULT_KEYS_KEY = 'vaultKeys';

/**
 * Clé `storage.local` de l'horodatage (ms, epoch) de la dernière
 * synchronisation réussie (pull, unlock ou push). Horodatage non sensible —
 * seul élément de sync persisté sur disque — affiché par le popup à côté du
 * bouton « Synchroniser », comme la date de dernière synchro de l'app.
 */
const LAST_SYNC_AT_KEY = 'lastSyncAt';

/** Note l'horodatage de dernière synchro (affiché par le popup). */
async function noteSyncedAt(): Promise<number> {
  const now = Date.now();
  await browser.storage.local.set({ [LAST_SYNC_AT_KEY]: now });
  return now;
}

/**
 * Attend `ms` millisecondes (nouvelle tentative de verrou après un 423).
 */
function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Une cible de patch n'existe plus sur le serveur (le coffre a changé depuis
 * l'affichage dans le popup) : « rafraîchissez » plutôt que « coffre corrompu ».
 */
class StalePatchError extends Error {}

/**
 * Vérifie que l'extension détient la permission hôte sur le serveur avant
 * toute requête réseau.
 *
 * Sans cette permission (l'utilisateur l'a refusée ou retirée — Firefox la
 * propose en option à l'installation), le `fetch` est bloqué par le
 * navigateur avec une erreur générique qui ressemblerait à un « serveur
 * injoignable » alors que le serveur, lui, répond. On vérifie donc d'abord,
 * on propose un `permissions.request` (une invite propre), et sinon on lève
 * une [SyncPermissionError] explicite.
 */
async function ensureHostPermission(serverUrl: string): Promise<void> {
  let origin: string;
  try {
    origin = new URL(serverUrl).origin;
  } catch {
    return; // URL invalide : [SyncClient] la refusera avec le bon message.
  }
  if (origin === 'null') return; // opaque — rien à vérifier.
  const permission = { origins: [`${origin}/*`] };
  if (await browser.permissions.contains(permission)) return;
  // Demande explicite : l'invite native du navigateur (gesture requis dans
  // certains contextes ; en cas d'échec, contains() restera faux ci-dessous).
  try {
    if (await browser.permissions.request(permission)) return;
  } catch {
    // request() peut rejeter (pas de gesture utilisateur, politique du
    // navigateur) : on tombe dans le message d'aide ci-dessous.
  }
  throw new SyncPermissionError(
    `permission requise : autoriser l'extension à joindre ${origin}`,
  );
}

/**
 * Déverrouillage en ligne : connexion (si [serverPassword]) + pull +
 * déchiffrement, puis mise en cache du coffre (même `StoredVault` que le mode
 * local). Lecture seule : aucun push.
 *
 * - Jeton : s'il est déjà en session et que [serverPassword] est absent, on le
 *   réutilise (pas de re-connexion) ; sinon on se reconnecte.
 * - Hors-ligne : si le pull échoue par une erreur réseau ET qu'un blob est en
 *   cache de session, on le réutilise (le coffre reste utilisable dans la
 *   session). Un jeton invalide (401/403) ne déclenche jamais le repli.
 *
 * Lève [WrongPasswordError] (mot de passe maître), [KdbxError] (blob corrompu),
 * [SyncAuthError] (connexion serveur), [SyncNetworkError] (serveur injoignable),
 * [SyncPermissionError] (permission hôte retirée — voir [ensureHostPermission]).
 */
async function syncUnlock(
  serverPassword: string | undefined,
  masterPassword: string,
): Promise<{ name: string; count: number }> {
  const settings = await getSettings();
  if (!settings.serverUrl || !settings.email) {
    throw new SyncError('serveur non configuré');
  }
  await ensureHostPermission(settings.serverUrl);

  const client = new SyncClient(settings.serverUrl);

  // 1) Jeton : re-connexion si mot de passe serveur fourni ; sinon le jeton de
  //    la session du navigateur (jamais persisté sur disque, voir
  //    `storage.session` ci-dessus).
  let token: string | undefined;
  if (serverPassword) {
    token = await client.login(settings.email, serverPassword);
    await browser.storage.session.set({ [SYNC_TOKEN_KEY]: token });
  } else {
    const stored = (await browser.storage.session.get(SYNC_TOKEN_KEY)) as Record<
      string,
      string | undefined
    >;
    token = stored[SYNC_TOKEN_KEY];
  }
  if (!token) throw new SyncAuthError('connexion requise');

  // 2) Pull : blob frais ; repli sur le dernier blob de session si hors-ligne.
  let blobB64: string;
  let checksum: string;
  try {
    const meta = await client.pull(token);
    if (!meta) throw new SyncError('aucun coffre sur le serveur');
    blobB64 = meta.blob;
    checksum = meta.checksum;
    await browser.storage.session.set({
      [LAST_BLOB_KEY]: {
        blobB64: meta.blob,
        version: meta.version,
        timestamp: meta.timestamp,
        checksum: meta.checksum,
      } satisfies CachedBlob,
    });
  } catch (e) {
    if (e instanceof SyncAuthError) {
      // Jeton refusé (expiré/révoqué) : la session est morte côté serveur, on
      // l'oublie localement. La prochaine connexion redemandera le mot de passe
      // serveur.
      await browser.storage.session.remove(SYNC_TOKEN_KEY);
      throw e;
    }
    // Seul un échec réseau (serveur injoignable) autorise le repli ; une
    // erreur HTTP ne doit pas masquer le problème.
    if (!(e instanceof SyncNetworkError)) throw e;
    const cached = (await browser.storage.session.get(LAST_BLOB_KEY)) as Record<
      string,
      CachedBlob | undefined
    >;
    const c = cached[LAST_BLOB_KEY];
    if (!c) throw e; // pas de cache de session → on propage
    blobB64 = c.blobB64;
    checksum = c.checksum;
  }

  // 3) Intégrité : le checksum du contrat serveur (SHA-256 hex des octets du
  // blob, même calcul que l'app) doit correspondre — avant tout déchiffrement.
  const bytes = b64ToBytes(blobB64);
  if (toHex(await sha256(bytes)) !== (checksum ?? '').toLowerCase()) {
    throw new SyncError('checksum du blob invalide');
  }

  // 4) Décryptage (même flux qu'OPEN_VAULT) + mise en cache du coffre.
  const opened = await openEnvelope(bytes, masterPassword);
  const parsed = await parseKdbx(opened.innerKdbx, opened.kdfKey);
  const now = Date.now();
  await storeVault({
    name: parsed.name,
    entries: parsed.entries,
    openedAt: now,
    lastActivity: now,
  });
  await scheduleVaultLock();

  // 5) Matériau de clés en cache (RAM seule) — pour re-sceller un blob frais
  // sous verrou sans redemander le mot de passe (push, voir [syncPush]).
  await browser.storage.session.set({
    [VAULT_KEYS_KEY]: {
      kdfKeyB64: bytesToB64(opened.kdfKey),
      outerSaltB64: bytesToB64(opened.header.outerSalt),
      kemPublicKeyB64: bytesToB64(opened.header.kemPublicKey),
      kdfMemoryKiB: opened.header.kdfMemoryKiB,
      kdfIterations: opened.header.kdfIterations,
      kdfParallelism: opened.header.kdfParallelism,
      kdfVersion: opened.header.kdfVersion,
    } satisfies VaultKeys,
  });
  await noteSyncedAt();
  return { name: parsed.name, count: visibleEntries(parsed.entries).length };
}

/** Lit le matériau de clés en cache ; `null` s'il n'y en a pas (verrouillé,
 * mode fichier local, ou session ouverte avant la mise à jour). */
async function getVaultKeys(): Promise<VaultKeys | null> {
  const stored = (await browser.storage.session.get(VAULT_KEYS_KEY)) as Record<
    string,
    VaultKeys | undefined
  >;
  return stored[VAULT_KEYS_KEY] ?? null;
}

/** Attente avant nouvelle tentative d'acquisition du verrou (423). */
const PUSH_LOCK_RETRY_MS = 2_000;
/** Nombre de tentatives d'acquisition du verrou avant abandon (423). */
const PUSH_LOCK_ATTEMPTS = 3;

/**
 * Push immédiat du coffre (mode en ligne) : `lock → pull → push → unlock`.
 *
 * Le tirage se fait **sous verrou** (étape 2) : le patch s'applique à la
 * dernière version — pas de merge, pas d'écrasement. Le verrou est libéré
 * automatiquement par le serveur au PUT réussi ; sur échec, il est libéré en
 * best effort (`finally`) pour ne pas bloquer les autres appareils.
 *
 * Le succès rafraîchit le cache local (entrées re-parsées + dernier blob).
 *
 * Lève [SyncLockedError] (verrou d'un autre appareil), [StalePatchError]
 * (cible du patch disparue), [VaultKeysChangedError] (mot de passe maître
 * changé ailleurs / clés en cache absentes), [SyncAuthError],
 * [SyncNetworkError] ou [SyncError].
 */
async function syncPush(
  patches: readonly VaultPatch[],
): Promise<{ version: number }> {
  const settings = await getSettings();
  if (settings.vaultSource !== 'online' || !settings.serverUrl) {
    throw new SyncError('mode fichier local : écriture désactivée');
  }
  await ensureHostPermission(settings.serverUrl);

  const stored = (await browser.storage.session.get(SYNC_TOKEN_KEY)) as Record<
    string,
    string | undefined
  >;
  const token = stored[SYNC_TOKEN_KEY];
  if (!token) throw new SyncAuthError('connexion requise');

  const keys = await getVaultKeys();
  if (!keys) {
    throw new VaultKeysChangedError('coffre verrouillé ou clés en cache absentes');
  }
  const kdfKey = b64ToBytes(keys.kdfKeyB64);
  const client = new SyncClient(settings.serverUrl);

  // 1) Verrou de push — 423 : attendre puis réessayer (borné).
  let locked = false;
  let pushed = false;
  let lockError: SyncLockedError | null = null;
  for (let attempt = 0; attempt < PUSH_LOCK_ATTEMPTS; attempt++) {
    try {
      await client.lock(token);
      locked = true;
      break;
    } catch (e) {
      if (!(e instanceof SyncLockedError)) throw e;
      lockError = e;
      if (attempt < PUSH_LOCK_ATTEMPTS - 1) await sleep(PUSH_LOCK_RETRY_MS);
    }
  }
  if (!locked) throw lockError as SyncLockedError;

  try {
    // 2) Pull du blob LE PLUS RÉCENT — sous verrou (décision 2 du plan).
    const meta = await client.pull(token);
    if (!meta) throw new SyncError('aucun coffre sur le serveur');

    // 3) Intégrité : checksum avant tout déchiffrement.
    const bytes = b64ToBytes(meta.blob);
    if (toHex(await sha256(bytes)) !== (meta.checksum ?? '').toLowerCase()) {
      throw new SyncError('checksum du blob invalide');
    }

    // 4) Déchiffrement avec le kdfKey en cache (pas de mot de passe maître).
    const { innerKdbx } = await openEnvelopeWithKey(bytes, kdfKey);

    // 4bis) Les cibles des patches doivent exister sur la version fraîche —
    // sinon le coffre a changé depuis l'affichage : « rafraîchissez ».
    if (patches.some((p) => p.op === 'set-credentials')) {
      const fresh = await parseKdbx(innerKdbx, kdfKey);
      const uuids = new Set(
        fresh.entries.map((e) => e.uuid).filter((u): u is string => !!u),
      );
      for (const p of patches) {
        if (p.op === 'set-credentials' && !uuids.has(p.uuid)) {
          throw new StalePatchError("la cible du patch n'existe plus sur le serveur");
        }
      }
    }

    // 5) Rechiffrement : KDBX4 patché + seal MPQ1 (sel/pk/params conservés).
    const patched = await patchKdbx(innerKdbx, kdfKey, patches);
    const sealed = await sealVault({
      params: {
        kdfMemoryKiB: keys.kdfMemoryKiB,
        kdfIterations: keys.kdfIterations,
        kdfParallelism: keys.kdfParallelism,
        kdfVersion: keys.kdfVersion,
        outerSalt: b64ToBytes(keys.outerSaltB64),
        kemPublicKey: b64ToBytes(keys.kemPublicKeyB64),
      },
      kdbxBytes: patched,
    });

    // 6) Push (version = version servie + 1) — le PUT libère notre verrou.
    const sealedB64 = bytesToB64(sealed);
    const res = await client.push(
      token,
      sealedB64,
      meta.version + 1,
      toHex(await sha256(sealed)),
    );

    // 7) Cache local : entrées re-parsées depuis ce qu'on vient de pousser +
    // dernier blob. `lastActivity` conservé (ce n'est pas une nouvelle
    // activité — le coffre reste ouvert depuis l'édition).
    const vault = await getVault();
    const parsed = await parseKdbx(patched, kdfKey);
    await storeVault({
      name: parsed.name,
      entries: parsed.entries,
      openedAt: vault?.openedAt ?? Date.now(),
      lastActivity: vault?.lastActivity ?? Date.now(),
    });
    await scheduleVaultLock();
    await browser.storage.session.set({
      [LAST_BLOB_KEY]: {
        blobB64: sealedB64,
        version: res.version,
        timestamp: res.timestamp,
        checksum: res.checksum,
      } satisfies CachedBlob,
    });
    await noteSyncedAt();
    // Le PUT réussi a libéré le verrou côté serveur : pas besoin d'un unlock
    // de confirmation — on saute la requête de plus (le `finally` ne fait
    // qu'un no-op puisque `pushed` est vrai).
    pushed = true;
    return { version: res.version };
  } finally {
    // Libération best effort sur les chemins d'échec. Au succès (`pushed`),
    // le PUT l'a déjà faite — inutile de repayer un aller-retour (et le
    // serveur ne libère jamais que le verrou de la session appelante :
    // un second appel serait de toute façon idempotent).
    if (locked && !pushed) {
      try {
        await client.unlock(token);
      } catch {
        /* le TTL libérera */
      }
    }
  }
}

/**
 * Synchronisation manuelle (bouton de la barre supérieure du popup, mode en
 * ligne uniquement) : tire le dernier blob serveur et rafraîchit la copie
 * locale — **lecture seule, sans verrou** (aucune écriture : si un autre
 * appareil pousse en ce moment, notre prochain push repartira de sa version).
 *
 * Le déchiffrement utilise le matériau de clés en cache (RAM seule) : le mot
 * de passe maître n'est jamais redemandé ni persisté.
 *
 * Lève [SyncAuthError], [SyncNetworkError], [VaultKeysChangedError] ou
 * [SyncError].
 */
async function syncNow(): Promise<{
  name: string;
  count: number;
  version: number;
  syncedAt: number;
}> {
  const settings = await getSettings();
  if (settings.vaultSource !== 'online' || !settings.serverUrl) {
    throw new SyncError('mode fichier local : synchronisation désactivée');
  }
  await ensureHostPermission(settings.serverUrl);

  const stored = (await browser.storage.session.get(SYNC_TOKEN_KEY)) as Record<
    string,
    string | undefined
  >;
  const token = stored[SYNC_TOKEN_KEY];
  if (!token) throw new SyncAuthError('connexion requise');

  const keys = await getVaultKeys();
  if (!keys) {
    throw new VaultKeysChangedError('coffre verrouillé ou clés en cache absentes');
  }
  const kdfKey = b64ToBytes(keys.kdfKeyB64);

  const client = new SyncClient(settings.serverUrl);
  const meta = await client.pull(token);
  if (!meta) throw new SyncError('aucun coffre sur le serveur');

  // Intégrité : checksum avant tout déchiffrement (même calcul que [syncPush]).
  const bytes = b64ToBytes(meta.blob);
  if (toHex(await sha256(bytes)) !== (meta.checksum ?? '').toLowerCase()) {
    throw new SyncError('checksum du blob invalide');
  }

  // Déchiffrement avec le kdfKey en cache + re-parse → la copie locale devient
  // la version serveur. `lastActivity` conservé (ce n'est pas une nouvelle
  // activité utilisateur — le coffre reste ouvert).
  const { innerKdbx } = await openEnvelopeWithKey(bytes, kdfKey);
  const vault = await getVault();
  const parsed = await parseKdbx(innerKdbx, kdfKey);
  await storeVault({
    name: parsed.name,
    entries: parsed.entries,
    openedAt: vault?.openedAt ?? Date.now(),
    lastActivity: vault?.lastActivity ?? Date.now(),
  });
  await scheduleVaultLock();
  await browser.storage.session.set({
    [LAST_BLOB_KEY]: {
      blobB64: meta.blob,
      version: meta.version,
      timestamp: meta.timestamp,
      checksum: meta.checksum,
    } satisfies CachedBlob,
  });
  return {
    name: parsed.name,
    count: visibleEntries(parsed.entries).length,
    version: meta.version,
    syncedAt: await noteSyncedAt(),
  };
}

/** URL (relative à l'extension) de la page d'accueil de première installation. */
const WELCOME_PAGE = 'welcome.html';

/**
 * Première installation : ouvre `welcome.html` dans un onglet.
 *
 * L'épinglage de l'icône n'étant programmable dans aucun navigateur (Firefox
 * via `action.default_area` du manifeste, Chrome uniquement à la main), cette
 * page explique les 2 clics à faire. Les mises à jour ne rouvrent rien.
 */
browser.runtime.onInstalled.addListener(
  (details: { reason: string }): void => {
    // Toutes raisons confondues (install, update, browser_update) : purge la
    // clé orpheline de la « mémorisation » (retirée en 0.7.0).
    void cleanupRemembered();
    if (details.reason !== 'install') return;
    void browser.tabs.create({ url: browser.runtime.getURL(WELCOME_PAGE) });
  },
);

/**
 * Alarmes : verrouillage dur du coffre et effacement du presse-papiers.
 * Les alarmes survivent à l'arrêt du service worker (contrairement à
 * `setTimeout`), d'où leur usage ici.
 */
browser.alarms.onAlarm.addListener((alarm: { name: string }): void => {
  if (alarm.name === LOCK_ALARM) {
    void clearVault();
  } else if (alarm.name === CLIPBOARD_ALARM) {
    void clearClipboard();
  }
});

/**
 * Efface le presse-papiers (secret copié il y a `CLIPBOARD_CLEAR_MS`).
 *
 * - Firefox : le background est une page d'événements (DOM disponible) →
 *   `navigator.clipboard`, repli `execCommand('copy')` (permission
 *   `clipboardWrite`). Un espace remplace le secret : une sélection vide ne
 *   se copie pas.
 * - Chrome : le service worker n'a pas de DOM et `navigator.clipboard` y
 *   exige le focus → document offscreen (raison CLIPBOARD), seule API
 *   presse-papiers disponible en MV3 sans focus.
 */
async function clearClipboard(): Promise<void> {
  if (typeof document !== 'undefined') {
    try {
      await navigator.clipboard.writeText('');
      return;
    } catch {
      /* pas le focus : repli execCommand */
    }
    try {
      const ta = document.createElement('textarea');
      ta.value = ' ';
      ta.style.cssText = 'position:fixed;opacity:0;pointer-events:none';
      document.body.appendChild(ta);
      ta.select();
      document.execCommand('copy');
      document.body.removeChild(ta);
    } catch {
      /* aucun moyen d'effacer : tant pis, pas de boucle */
    }
    return;
  }
  const offscreen = (
    browser as unknown as {
      offscreen?: {
        createDocument(o: {
          url: string;
          reasons: string[];
          justification: string;
        }): Promise<void>;
        closeDocument(): Promise<void>;
      };
    }
  ).offscreen;
  if (!offscreen) return;
  try {
    await offscreen.createDocument({
      url: 'offscreen.html',
      reasons: ['CLIPBOARD'],
      justification: 'Effacer le presse-papiers après la copie d’un secret',
    });
  } catch {
    /* un document offscreen existe déjà : on le réutilise */
  }
  try {
    await browser.runtime.sendMessage({ type: 'CLEAR_CLIPBOARD' });
  } catch {
    /* document indisponible */
  }
  try {
    await offscreen.closeDocument();
  } catch {
    /* déjà fermé */
  }
}

/**
 * Demande à la frame du haut de l'onglet si elle contient un formulaire.
 *
 * Sert aux sous-frames : elles n'affichent leur badge que si la frame
 * principale n'en a pas, pour éviter deux badges sur la même page.
 *
 * `frameId: 0` cible la frame du haut sans avoir besoin de la permission
 * `webNavigation`. Un onglet sans content script (page `chrome://`, PDF…) ou
 * une frame pas encore prête rejette : on répond alors `false`.
 */
async function topFrameHasForm(
  tabId: number | undefined,
): Promise<boolean> {
  if (tabId === undefined) return false;
  try {
    const resp = (await browser.tabs.sendMessage(
      tabId,
      { type: 'PING_FORM' } satisfies ContentMsg,
      { frameId: 0 },
    )) as ContentFormResponse | undefined;
    return !!resp?.hasForm;
  } catch {
    return false;
  }
}

/** Offre de remplissage en attente d'acceptation (usage unique, expirant). */
interface PendingFill {
  tabId: number;
  nonce: string;
  entry: KdbxEntry;
  at: number;
}

/**
 * Une frame accepte l'offre de remplissage : le background **revalide** son
 * identité (onglet visé, nonce frais) et son URL (`sender.url`, l'URL de la
 * frame — jamais celle de la page hôte) contre l'URL de l'entrée, puis envoie
 * l'entrée à **cette seule frame** (`sender.frameId`). L'offre est consommée
 * quoi qu'il arrive : une deuxième frame ne peut pas se servir.
 */
async function acceptFillOffer(
  nonce: string,
  sender: Runtime.MessageSender,
): Promise<boolean> {
  const stored = (await browser.storage.session.get(PENDING_FILL_KEY)) as Record<
    string,
    PendingFill | undefined
  >;
  await browser.storage.session.remove(PENDING_FILL_KEY);
  const pending = stored[PENDING_FILL_KEY];
  if (!pending || pending.nonce !== nonce) return false;
  if (Date.now() - pending.at > PENDING_FILL_TTL_MS) return false;
  if (sender.tab?.id !== pending.tabId) return false;
  if (sender.frameId === undefined) return false;
  if (!matchesUrl(pending.entry.url, sender.url ?? '')) return false;
  try {
    await browser.tabs.sendMessage(
      pending.tabId,
      { type: 'FILL_ENTRY', entry: pending.entry } satisfies ContentMsg,
      { frameId: sender.frameId },
    );
  } catch {
    return false; // frame partie entre-temps (navigation)
  }
  return true;
}

/**
 * Raccourci clavier « remplir avec la dernière entrée utilisée ».
 *
 * Les identifiants ne quittent jamais le background sans destination validée :
 * il retrouve l'entrée dans le coffre de session, diffuse une **offre sans
 * secret** (`FILL_OFFER`) aux frames de l'onglet actif, et n'envoie l'entrée
 * qu'à la frame principale qui l'accepte (voir [acceptFillOffer]).
 */
async function fillLastUsedInActiveTab(): Promise<void> {
  const [tab] = await browser.tabs.query({
    active: true,
    currentWindow: true,
  });
  if (tab?.id === undefined) return;

  const vault = await getVault();
  if (!vault) return; // verrouillé : le raccourci n'a rien à remplir

  const stored = (await browser.storage.local.get(LAST_USED_KEY)) as Record<
    string,
    LastUsed | undefined
  >;
  const last = stored[LAST_USED_KEY];
  if (!last) return;

  const tabUrl = tab.url ?? '';
  const entry =
    vault.entries.find(
      (e) => e.username === last.username && e.url === last.url,
    ) ??
    // L'entrée a pu être renommée depuis : on retombe sur la même URL d'entrée.
    vault.entries.find(
      (e) => e.username === last.username && e.url && matchesUrl(e.url, last.url),
    );
  if (!entry) return;

  // Le raccourci ne remplit que sur un site qui correspond à l'entrée :
  // jamais les identifiants de la banque sur la page d'à côté.
  if (!matchesUrl(entry.url, tabUrl)) return;

  const nonce = crypto.randomUUID();
  await browser.storage.session.set({
    [PENDING_FILL_KEY]: {
      tabId: tab.id,
      nonce,
      entry,
      at: Date.now(),
    } satisfies PendingFill,
  });
  try {
    // Aucun secret dans l'offre : les iframes tierces ne voient qu'un nonce.
    await browser.tabs.sendMessage(tab.id, {
      type: 'FILL_OFFER',
      nonce,
    } satisfies ContentMsg);
  } catch {
    /* aucune frame prête à remplir (navigation en cours) : on retire l'offre */
    await browser.storage.session.remove(PENDING_FILL_KEY);
  }
}

browser.commands.onCommand.addListener((command: string): void => {
  if (command !== COMMAND_FILL_LAST) return;
  void fillLastUsedInActiveTab();
});

/**
 * Routeur de messages. Le listener est asynchrone : le polyfill (et Firefox
 * natif) attend la Promesse et renvoie sa résolution comme réponse.
 *
 * `sender` fournit l'onglet (`sender.tab.id`) : seule la sonde
 * `TOP_FRAME_HAS_FORM` en a besoin, pour interroger la frame 0. La
 * correspondance d'URL, elle, se fait dans chaque frame avec sa propre URL
 * (jamais celle de la page hôte).
 */
browser.runtime.onMessage.addListener(
  (
    rawMsg: unknown,
    sender: Runtime.MessageSender,
  ): Promise<ResponseMsg> | undefined => {
    // CLEAR_CLIPBOARD est adressé au seul document offscreen : le routeur ne
    // doit pas y répondre, sinon sa réponse « unknown message » (résolue
    // immédiatement) devancerait celle, asynchrone, du document offscreen.
    if ((rawMsg as { type?: string } | null)?.type === 'CLEAR_CLIPBOARD') {
      return undefined;
    }
    return (async (): Promise<ResponseMsg> => {
      const msg = rawMsg as RequestMsg;
      // Les opérations sensibles (ouverture, verrouillage, réglages, sync) ne
      // sont acceptées que depuis les pages de l'extension : un content script
      // (donc potentiellement une page compromise) ne doit pas pouvoir
      // reconfigurer le serveur, ouvrir un coffre ou verrouiller la session.
      const fromExtensionPage = (sender.url ?? '').startsWith(
        browser.runtime.getURL(''),
      );
      try {
        switch (msg.type) {
          case 'OPEN_VAULT': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            const bytes = b64ToBytes(msg.bytesB64);
            const { innerKdbx, kdfKey } = await openEnvelope(bytes, msg.password);
            const parsed = await parseKdbx(innerKdbx, kdfKey);
            const now = Date.now();
            await storeVault({
              name: parsed.name,
              entries: parsed.entries,
              openedAt: now,
              lastActivity: now,
            });
            await scheduleVaultLock();
            return {
              ok: true,
              name: parsed.name,
              count: visibleEntries(parsed.entries).length,
            };
          }

          case 'GET_STATE': {
            const vault = await getVault();
            // Content script : ne renvoie que l'état booléen (ouvert/fermé)
            // sans le nom du coffre ni le nombre d'entrées (anti-fingerprinting
            // et protection contre la fuite de métadonnées vers les pages web).
            if (!fromExtensionPage) {
              return {
                open: !!vault,
                name: '',
                count: 0,
              };
            }
            const synced = (await browser.storage.local.get(LAST_SYNC_AT_KEY)) as Record<
              string,
              number | undefined
            >;
            return {
              open: !!vault,
              name: vault?.name ?? '',
              count: vault?.entries.length ?? 0,
              lastSyncAt: synced[LAST_SYNC_AT_KEY],
            };
          }

          case 'GET_ENTRIES': {
            const vault = await getVault();
            if (!vault) return { entries: [], othersCount: 0 };
            // Content script : uniquement les entrées de la frame émettrice
            // (`sender.url` = URL de la frame, jamais celle de la page hôte).
            // Pas de `touchVault` : l'activité passive d'une page ne reporte
            // pas le verrouillage.
            //
            // On distingue par l'URL de l'expéditeur, PAS par `sender.tab` :
            // la fenêtre dédiée (popup.html?view=window) est une page
            // d'extension ouverte dans un onglet — elle a un sender.tab, et
            // la filtrer sur son URL moz-extension:// ne renverrait rien
            // (« Coffre vide » après déverrouillage).
            if (!fromExtensionPage) {
              const frameUrl = sender.url ?? '';
              const matched = vault.entries.filter((e) => matchesUrl(e.url, frameUrl));
              return {
                entries: matched,
                othersCount: vault.entries.length - matched.length,
              };
            }
            // Popup / fenêtre dédiée : liste complète (recherche, copie).
            await touchVault(vault);
            return { entries: vault.entries, othersCount: 0 };
          }

          case 'GET_ALL_ENTRIES': {
            // Action explicite de l'utilisateur (panneau : « Afficher toutes
            // les entrées » ou recherche) dans la frame principale (frame 0)
            // ou depuis une page d'extension (popup/fenêtre dédiée).
            // Les sous-frames (iframes tierces, pub, widgets) sont formellement
            // exclues pour éviter qu'une iframe compromise/tierce ne puisse
            // siphonner la totalité du coffre.
            if (!fromExtensionPage && (sender.frameId ?? 0) !== 0) {
              return { entries: [], othersCount: 0 };
            }
            const vault = await getVault();
            if (vault) await touchVault(vault);
            return { entries: vault?.entries ?? [], othersCount: 0 };
          }

          case 'FILL_ACCEPT': {
            return { ok: await acceptFillOffer(msg.nonce, sender) };
          }

          case 'CLIPBOARD_COPIED': {
            // Chaque copie reprogramme l'effacement (le délai repart).
            await browser.alarms.create(CLIPBOARD_ALARM, {
              delayInMinutes: CLIPBOARD_CLEAR_MS / 60_000,
            });
            return { ok: true };
          }

          case 'OPEN_UNLOCK_WINDOW': {
            // Clic sur le badge alors que le coffre est verrouillé : ouvrir
            // la fenêtre dédiée (popup.html?view=window) pour saisir le mot
            // de passe maître — un clic ne doit jamais rester sans réponse.
            // Si le coffre est déjà ouvert (course), la fenêtre l'affichera.
            await browser.windows.create({
              url: browser.runtime.getURL('popup.html?view=window'),
              type: 'popup',
              width: 400,
              height: 620,
            });
            return { ok: true };
          }

          case 'NOTE_USED': {
            // Validation comme CAPTURED_LOGIN : une page (frame compromise)
            // ne doit pas pouvoir écrire des champs non-string ou sans borne
            // dans storage.local.
            if (
              typeof msg.url !== 'string' ||
              msg.url.length > 2048 ||
              typeof msg.username !== 'string' ||
              msg.username.length > 1024
            ) {
              return { ok: false, error: 'bad-note' };
            }
            await browser.storage.local.set({
              [LAST_USED_KEY]: {
                url: msg.url,
                username: msg.username,
              } satisfies LastUsed,
            });
            void noteUsedSite(msg.url, msg.username);
            // Remplissage effectif = activité utilisateur : reporte le lock.
            const vault = await getVault();
            if (vault) await touchVault(vault);
            return { ok: true };
          }

          case 'TOP_FRAME_HAS_FORM': {
            return { hasForm: await topFrameHasForm(sender.tab?.id) };
          }

          case 'LOCK': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            // Verrouillage explicite : le coffre, le jeton de session et le
            // blob caché partent. Le mot de passe maître redevient nécessaire,
            // et le mot de passe serveur aussi (le jeton n'est pas persisté).
            await clearVault();
            await browser.storage.session.remove([
              SYNC_TOKEN_KEY,
              LAST_BLOB_KEY,
              VAULT_KEYS_KEY,
            ]);
            await browser.alarms.clear(LOCK_ALARM);
            return { ok: true };
          }

          case 'CAPTURED_LOGIN': {
            // Content script (page web) → frame principale uniquement. Le
            // coffre doit être ouvert **en ligne** : sinon rien à proposer.
            // Le mot de passe tapé reste en mémoire (jamais sur disque).
            if (!fromExtensionPage && (sender.frameId ?? 0) !== 0) {
              return { ok: false };
            }
            const vault = await getVault();
            const settings = await getSettings();
            const c = msg.capture;
            // Validation de TOUS les champs (typeof + bornes) : un message
            // malformé (page compromise, extension tierce) doit être rejeté
            // proprement — jamais propager un TypeError dans le catch global,
            // ni stocker un champ non-string qui partirait tel quel en patch.
            if (
              !vault ||
              settings.vaultSource !== 'online' ||
              !c ||
              typeof c.siteTitle !== 'string' ||
              c.siteTitle.length === 0 ||
              c.siteTitle.length > 512 ||
              typeof c.username !== 'string' ||
              c.username.length > 1024 ||
              typeof c.url !== 'string' ||
              c.url.length > 2048 ||
              typeof c.password !== 'string' ||
              !c.password ||
              c.password.length > 4096
            ) {
              return { ok: false };
            }
            pendingCapture = { capture: c, at: Date.now() };
            return { ok: true };
          }

          case 'GET_PENDING_CAPTURE': {
            if (!fromExtensionPage) return { ok: false };
            const vault = await getVault();
            const settings = await getSettings();
            const pending = pendingCapture;
            const fresh = !!pending && Date.now() - pending.at < CAPTURE_TTL_MS;
            if (!vault || settings.vaultSource !== 'online' || !fresh || !pending) {
              pendingCapture = null;
              return { ok: true };
            }
            return { ok: true, capture: pending.capture };
          }

          case 'CLEAR_PENDING_CAPTURE': {
            if (!fromExtensionPage) return { ok: false };
            pendingCapture = null;
            return { ok: true };
          }

          case 'GET_SETTINGS': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            const settings = await getSettings();
            const stored = (await browser.storage.session.get(SYNC_TOKEN_KEY)) as Record<
              string,
              string | undefined
            >;
            return {
              vaultSource: settings.vaultSource,
              autoLockMinutes: settings.autoLockMinutes,
              serverUrl: settings.serverUrl,
              email: settings.email,
              hasToken: !!stored[SYNC_TOKEN_KEY],
            };
          }

          case 'SET_SETTINGS': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            const before = await getSettings();
            await setSettings({
              vaultSource: msg.vaultSource,
              autoLockMinutes: msg.autoLockMinutes,
              serverUrl: msg.serverUrl,
              email: msg.email,
            });
            // Serveur/email changé : les jetons de l'ancien compte ne doivent
            // JAMAIS partir vers un autre serveur — on révoque la session
            // côté serveur puis on les efface.
            const accountChanged =
              (msg.serverUrl !== undefined && msg.serverUrl.trim() !== before.serverUrl) ||
              (msg.email !== undefined && msg.email.trim() !== before.email);
            if (accountChanged) {
              const stored = (await browser.storage.session.get(SYNC_TOKEN_KEY)) as Record<
                string,
                string | undefined
              >;
              const oldToken = stored[SYNC_TOKEN_KEY];
              // Déconnexion : la session meurt côté serveur, pas seulement
              // localement — une copie du jeton resterait sinon valide 24 h.
              if (oldToken && before.serverUrl) {
                try {
                  await new SyncClient(before.serverUrl).logout(oldToken);
                } catch {
                  // Serveur injoignable : la session expirera d'elle-même.
                  // Bloquer la déconnexion locale serait pire que le délai.
                }
              }
              await browser.storage.session.remove(SYNC_TOKEN_KEY);
            }
            return { ok: true };
          }

          case 'SYNC_UNLOCK': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            const { name, count } = await syncUnlock(
              msg.serverPassword,
              msg.masterPassword,
            );
            return { ok: true, name, count };
          }

          case 'SAVE_PATCH': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            // Mode fichier local : aucune écriture réseau possible (décision
            // du plan — l'édition en ligne est réservée au mode serveur).
            const settings = await getSettings();
            if (settings.vaultSource !== 'online') {
              return { ok: false, error: 'local-mode' };
            }
            const vault = await getVault();
            if (!vault) return { ok: false, error: 'locked-vault' };
            // Validation de TOUS les patches (typeof + bornes, voir
            // [isValidPatch]) : un message malformé doit être rejeté
            // proprement, jamais propager un TypeError dans le catch global
            // ni laisser passer un champ non-string jusqu'au sérialiseur.
            const patches = msg.patches;
            if (
              !Array.isArray(patches) ||
              patches.length === 0 ||
              patches.length > 64 ||
              !patches.every(isValidPatch)
            ) {
              return { ok: false, error: 'bad-patch' };
            }
            const { version } = await syncPush(patches);
            return { ok: true, version };
          }

          case 'SYNC_NOW': {
            if (!fromExtensionPage) return { ok: false, error: 'forbidden' };
            // Mode fichier local : aucune lecture réseau possible (même
            // décision que pour SAVE_PATCH).
            const settings = await getSettings();
            if (settings.vaultSource !== 'online') {
              return { ok: false, error: 'local-mode' };
            }
            const vault = await getVault();
            if (!vault) return { ok: false, error: 'locked-vault' };
            const r = await syncNow();
            return { ok: true, ...r };
          }
        }
        return { ok: false, error: 'unknown message' };
      } catch (e) {
        // 423 : l'autre appareil détient le verrou — son label part à l'UI
        // (« un autre appareil (X) synchronize… »).
        if (e instanceof SyncLockedError) {
          return { ok: false, error: 'locked', lockedBy: e.lockedBy };
        }
        // Message lisible pour l'UI ; le détail technique reste ici.
        let error = (e as Error).message ?? 'unknown error';
        if (e instanceof WrongPasswordError) error = 'wrong password';
        else if (e instanceof VaultKeysChangedError) error = 'keys-changed';
        else if (e instanceof StalePatchError) error = 'stale';
        else if (e instanceof KdbxError) error = 'corrupt vault';
        else if (e instanceof CorruptVaultError || e instanceof UnsupportedVaultError)
          error = 'corrupt vault';
        else if (e instanceof SyncPermissionError) error = 'permission';
        else if (e instanceof SyncAuthError) error = 'auth';
        else if (e instanceof SyncNetworkError) error = 'network';
        else if (e instanceof SyncError) error = 'sync';
        return { ok: false, error };
      }
    })();
  },
);
