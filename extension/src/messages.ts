/**
 * Protocole de messages extension (popup / content ↔ background).
 *
 * Le background (service worker) est le seul à ouvrir le coffre et à
 * détenir les entrées déchiffrées (stockées dans `chrome.storage.session`,
 * mémoire seule, purgée à la fermeture du navigateur + auto-lock).
 */

import type { KdbxEntry } from './kdbx/parser.js';
import type { VaultPatch } from './kdbx/serializer.js';
import browser from './browser.js';

// ─── Requêtes ────────────────────────────────────────────────────────────────

/** Ouvrir le coffre (fichier + mot de passe maître). */
export interface OpenVaultMsg {
  type: 'OPEN_VAULT';
  /**
   * Contenu du fichier .mpvault, encodé en base64.
   *
   * Un `Uint8Array` n'est pas fiable à travers `runtime.sendMessage` (la
   * sérialisation des typed arrays varie selon le navigateur) : on passe une
   * chaîne base64, JSON-safe, qui survit à toute sérialisation.
   */
  bytesB64: string;
  password: string;
}

/** État du coffre (ouvert ? nom ? combien d'entrées ?). */
export interface GetStateMsg {
  type: 'GET_STATE';
}

/**
 * Entrées du coffre ouvert.
 *
 * Réponse **filtrée par le background** selon l'expéditeur :
 * - page d'extension (popup, fenêtre dédiée — URL sous l'origine de
 *   l'extension) : toutes les entrées ;
 * - content script : uniquement les entrées dont l'URL correspond à
 *   `sender.url` — l'URL de la frame émettrice, jamais celle de la page hôte.
 *   Une page (ou une iframe tierce) ne reçoit donc passivement que ce qui la
 *   concerne ; le reste du coffre n'est jamais transmis sans action explicite
 *   de l'utilisateur (voir [GetAllEntriesMsg]).
 *
 * La distinction se fait sur l'URL de l'expéditeur, pas sur `sender.tab` : la
 * fenêtre dédiée est une page d'extension ouverte dans un onglet (elle a un
 * `sender.tab`).
 */
export interface GetEntriesMsg {
  type: 'GET_ENTRIES';
}
/**
 * Toutes les entrées, sur **action explicite** de l'utilisateur uniquement :
 * clic sur « Afficher toutes les entrées » ou recherche dans le panneau.
 * Même réponse que [GetEntriesMsg], sans filtrage.
 */
export interface GetAllEntriesMsg {
  type: 'GET_ALL_ENTRIES';
}
/**
 * Mémorise la dernière entrée réellement utilisée (raccourci clavier).
 *
 * Seuls l'URL et l'identifiant sont conservés (`storage.local`) — jamais le
 * mot de passe, qui reste dans `storage.session` avec les entrées.
 */
export interface NoteUsedMsg {
  type: 'NOTE_USED';
  username: string;
  url: string;
}

/**
 * « La frame du haut a-t-elle déjà un formulaire ? »
 *
 * Posée par un content script de sous-frame avant d'afficher son badge : si la
 * frame principale en a déjà un, la sous-frame reste muette (pas de badge en
 * double). Le background interroge la frame 0, seule à pouvoir le savoir.
 */
export interface TopFrameHasFormMsg {
  type: 'TOP_FRAME_HAS_FORM';
}

/** Verrouiller (efface les entrées de la session). */
export interface LockMsg {
  type: 'LOCK';
}

/**
 * Réponse d'une frame à [FillOfferMsg] : « je suis la frame principale, j'ai
 * un formulaire, envoie-moi l'entrée ».
 *
 * Le background identifie la frame par `sender.frameId` et **revalide**
 * `sender.url` contre l'URL de l'entrée avant d'envoyer le mot de passe, ciblé
 * sur cette seule frame. Le nonce lie la réponse à l'offre en cours (usage
 * unique, expiration courte).
 */
export interface FillAcceptMsg {
  type: 'FILL_ACCEPT';
  nonce: string;
}

/**
 * Un secret (mot de passe, code TOTP) vient d'être copié dans le
 * presse-papiers : le background programme son effacement différé.
 */
export interface ClipboardCopiedMsg {
  type: 'CLIPBOARD_COPIED';
}

/**
 * Coffre verrouillé : l'utilisateur a cliqué le badge flottant — ouvrir la
 * fenêtre dédiée de déverrouillage (saisie du mot de passe maître). Envoyé
 * par le content script ; seul le background peut créer la fenêtre.
 */
export interface OpenUnlockWindowMsg {
  type: 'OPEN_UNLOCK_WINDOW';
}

// ─── Réglages (source du coffre, auto-lock, serveur) ───────────────────────

/** Source du coffre : fichier local (`.mpvault`) ou serveur en ligne. */
export type VaultSource = 'local' | 'online';

/**
 * Récupère les réglages non sensibles (`storage.local`) + l'état de session
 * (un jeton de synchronisation est-il présent ?).
 */
export interface GetSettingsMsg {
  type: 'GET_SETTINGS';
}

/**
 * Met à jour les réglages non sensibles (`storage.local`) : seuls les champs
 * fournis sont écrits. Le mot de passe serveur n'est JAMAIS pris ici (il est
 * saisi au déverrouillage, jamais persisté).
 */
export interface SetSettingsMsg {
  type: 'SET_SETTINGS';
  vaultSource?: VaultSource;
  /** Durée d'inactivité avant verrouillage, en minutes (1 min → 24 h). */
  autoLockMinutes?: number;
  serverUrl?: string;
  email?: string;
}

// ─── Synchronisation (serveur en ligne, lecture seule) ─────────────────────

/**
 * Déverrouillage en ligne : connexion (si [serverPassword]) + pull +
 * déchiffrement.
 *
 * - Le jeton de session vit en `storage.session` (effacé à la fermeture du
 *   navigateur). S'il est déjà présent et que [serverPassword] est absent, on
 *   le réutilise (pas de re-connexion) — pratique après un auto-lock.
 * - Le mot de passe serveur ET le mot de passe maître ne sont JAMAIS
 *   persistés : utilisés une fois, puis jetés.
 */
export interface SyncUnlockMsg {
  type: 'SYNC_UNLOCK';
  /** Mot de passe serveur (si absent, on réutilise le jeton de session). */
  serverPassword?: string;
  /** Mot de passe maître (déchiffre le blob). */
  masterPassword: string;
}

/**
 * Sauvegarde depuis le popup : applique des patches au coffre **en ligne**
 * et pousse immédiatement (protocole `lock → pull → push → unlock`, voir le
 * plan `plan/2026-12-08_extension-push.md`).
 *
 * En mode fichier local, le push est refusé (`local` : aucune écriture
 * réseau possible) — le message ne doit être envoyé qu'en mode en ligne.
 */
export interface SavePatchMsg {
  type: 'SAVE_PATCH';
  patches: VaultPatch[];
}

/**
 * Popup : synchronisation manuelle (bouton de la barre supérieure, mode en
 * ligne uniquement) — pull du dernier blob serveur, sans verrou (lecture
 * seule) : le déchiffrement utilise le matériau de clés en cache RAM, le
 * mot de passe maître n'est jamais redemandé ni persisté.
 */
export interface SyncNowMsg {
  type: 'SYNC_NOW';
}

/**
 * Login tapé dans un formulaire d'une page web, proposé à l'enregistrement
 * (bandeau du popup). Envoyé par le content script à la soumission d'un
 * formulaire dont l'identifiant ne figure pas dans le coffre.
 *
 * Le mot de passe tapé voyage en clair jusqu'au background, qui ne le garde
 * **qu'en mémoire** (jamais sur disque), l'efface au verrouillage du coffre
 * et après un TTL ; le popup l'efface dès que l'offre est ignorée ou
 * consommée.
 */
export interface CapturedLogin {
  /** Titre de la page (ou hostname si titre vide). */
  siteTitle: string;
  username: string;
  password: string;
  /** Origine du site (`location.origin`). */
  url: string;
}

/** Content script → background : un login vient d'être tapé. */
export interface CapturedLoginMsg {
  type: 'CAPTURED_LOGIN';
  capture: CapturedLogin;
}

/** Popup : y a-t-il un login capturé à proposer ? */
export interface GetPendingCaptureMsg {
  type: 'GET_PENDING_CAPTURE';
}

/** Popup : l'offre est ignorée (ou consommée) — oublier la capture. */
export interface ClearPendingCaptureMsg {
  type: 'CLEAR_PENDING_CAPTURE';
}

export type RequestMsg =
  | OpenVaultMsg
  | GetStateMsg
  | GetEntriesMsg
  | GetAllEntriesMsg
  | NoteUsedMsg
  | TopFrameHasFormMsg
  | LockMsg
  | FillAcceptMsg
  | ClipboardCopiedMsg
  | GetSettingsMsg
  | SetSettingsMsg
  | SyncUnlockMsg
  | SavePatchMsg
  | SyncNowMsg
  | CapturedLoginMsg
  | GetPendingCaptureMsg
  | ClearPendingCaptureMsg
  | OpenUnlockWindowMsg;

// ─── Messages background → content script ────────────────────────────────────

/** Sonde interne : la frame répond si elle contient un formulaire de connexion. */
export interface PingFormMsg {
  type: 'PING_FORM';
}

/**
 * Remplissage demandé par le background (raccourci clavier).
 *
 * Envoyé **à une seule frame** — celle qui a répondu [FillAcceptMsg] — après
 * revalidation de son URL côté background. Le content script revérifie en
 * plus `isPrimaryFrame` et la correspondance d'URL (défense en profondeur).
 */
export interface FillEntryMsg {
  type: 'FILL_ENTRY';
  entry: KdbxEntry;
}

/**
 * Offre de remplissage (raccourci clavier), diffusée à toutes les frames :
 * **ne contient aucun secret** (juste un nonce). Seule la frame principale
 * avec un formulaire y répond ([FillAcceptMsg]) ; le background lui envoie
 * alors l'entrée, ciblée. Évite de diffuser le mot de passe aux iframes
 * tierces qui n'en ont rien à faire.
 */
export interface FillOfferMsg {
  type: 'FILL_OFFER';
  nonce: string;
}

export type ContentMsg = PingFormMsg | FillEntryMsg | FillOfferMsg;

/**
 * Message background → document offscreen (Chrome) : effacer le
 * presse-papiers. Canal séparé du protocole extension (le document offscreen
 * n'a accès qu'à `chrome.runtime`).
 */
export interface ClearClipboardMsg {
  type: 'CLEAR_CLIPBOARD';
}

// ─── Réponses ────────────────────────────────────────────────────────────────

export interface OpenVaultResponse {
  ok: boolean;
  error?: string;
  name?: string;
  count?: number;
}

export interface GetStateResponse {
  open: boolean;
  name: string;
  count: number;
  /**
   * Horodatage (ms, epoch) de la dernière synchronisation réussie — présent
   * uniquement pour le popup (mode en ligne) ; affiché à côté du bouton
   * « Synchroniser » comme dans l'app. Jamais envoyé aux content scripts.
   */
  lastSyncAt?: number;
}

/** Réponse à [SyncNowMsg] : succès = coffre rafraîchi depuis le serveur. */
export interface SyncNowResponse {
  ok: boolean;
  /** Code d'erreur lisible par [mapSyncError] (échec). */
  error?: string;
  /** `error: 'locked'` : label de session de l'autre appareil (rare : pull seul). */
  lockedBy?: string;
  name?: string;
  count?: number;
  /** Version du blob tirée du serveur. */
  version?: number;
  /** Horodatage (ms) de la synchronisation — affiché dans la barre supérieure. */
  syncedAt?: number;
}

export interface GetEntriesResponse {
  /**
   * Entrées du coffre ouvert — filtrées par `sender.url` pour un content
   * script (voir [GetEntriesMsg]), complètes pour le popup ou sur
   * [GetAllEntriesMsg].
   *
   * Pas d'URL de page dans la réponse : le background filtre sur l'URL de la
   * frame émettrice (`sender.url`) et chaque frame revérifie avec **sa** propre
   * URL (voir `PAGE_URL` dans `content.ts`). Renvoyer l'URL de l'onglet amènerait
   * une iframe tierce à se servir dans les identifiants du site qui l'héberge.
   */
  entries: KdbxEntry[];
  /**
   * Nombre d'entrées **non** correspondantes, non incluses dans `entries`
   * (réponse filtrée d'un content script). Sert au bouton « Afficher toutes
   * les entrées (N) » sans exposer les entrées elles-mêmes.
   */
  othersCount?: number;
}

/** Réponse à [TopFrameHasFormMsg]. */
export interface TopFrameHasFormResponse {
  hasForm: boolean;
}

/** Réponse à [PingFormMsg] / [FillEntryMsg] / [FillOfferMsg]. */
export interface ContentFormResponse {
  hasForm?: boolean;
  filled?: boolean;
  accepted?: boolean;
}

export interface LockResponse {
  ok: boolean;
}

/** Réponse à [FillAcceptMsg] / [ClipboardCopiedMsg]. */
export interface OkResponse {
  ok: boolean;
}

/** Réponse à [GetSettingsMsg]. */
export interface GetSettingsResponse {
  vaultSource: VaultSource;
  autoLockMinutes: number;
  serverUrl: string;
  email: string;
  /** Un jeton de synchronisation est-il présent en session ? */
  hasToken: boolean;
}

/** Réponse à [SyncUnlockMsg]. */
export interface SyncUnlockResponse {
  ok: boolean;
  error?: string;
  name?: string;
  count?: number;
}

/**
 * Réponse à [SavePatchMsg].
 *
 * `error` : `'locked'` (423 — un autre appareil détient le verrou ;
 * [lockedBy] est son label), `'stale'` (une cible du patch n'existe plus sur
 * le serveur — le coffre a changé, rafraîchir), `'auth'` / `'network'` /
 * `'sync'` (erreurs du serveur), `'corrupt-vault'`, `'locked-vault'` (coffre
 * local verrouillé), `'local-mode'` (mode fichier : écriture refusée),
 * `'bad-patch'` (liste de patches malformée : vide, trop longue, ou un champ
 * au mauvais type / hors bornes — voir [VaultPatch]).
 */
export interface SavePatchResponse {
  ok: boolean;
  error?: string;
  /** Uniquement avec `error: 'locked'` : label de session de l'autre appareil. */
  lockedBy?: string;
  /** Version stockée par le serveur (succès). */
  version?: number;
}

/**
 * Réponse à [GetPendingCaptureMsg] : `capture` absent = rien à proposer
 * (aucune capture fraîche, coffre verrouillé ou mode fichier).
 */
export interface PendingCaptureResponse {
  ok: boolean;
  capture?: CapturedLogin;
}

export type ResponseMsg =
  | OpenVaultResponse
  | GetStateResponse
  | GetEntriesResponse
  | TopFrameHasFormResponse
  | LockResponse
  | OkResponse
  | GetSettingsResponse
  | SyncUnlockResponse
  | SavePatchResponse
  | SyncNowResponse
  | PendingCaptureResponse;

// ─── Helpers d'envoi ─────────────────────────────────────────────────────────

/**
 * Envoie un message au background et attend la réponse.
 *
 * `browser.runtime.sendMessage` est basé sur les Promesses (polyfill) : il
 * résout avec la réponse, ou rejette si le worker est indisponible.
 */
export async function sendRequest<T>(msg: RequestMsg): Promise<T> {
  try {
    return (await browser.runtime.sendMessage(msg)) as T;
  } catch {
    // Worker en démarrage / extension rechargée : on renvoie undefined,
    // l'appelant gère le cas manquant.
    return undefined as unknown as T;
  }
}
