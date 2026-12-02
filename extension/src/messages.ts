/**
 * Protocole de messages extension (popup / content ↔ background).
 *
 * Le background (service worker) est le seul à ouvrir le coffre et à
 * détenir les entrées déchiffrées (stockées dans `chrome.storage.session`,
 * mémoire seule, purgée à la fermeture du navigateur + auto-lock).
 */

import type { KdbxEntry } from './kdbx/parser.js';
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

/** Toutes les entrées (pour le popup et le remplissage). */
export interface GetEntriesMsg {
  type: 'GET_ENTRIES';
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

export type RequestMsg =
  | OpenVaultMsg
  | GetStateMsg
  | GetEntriesMsg
  | NoteUsedMsg
  | TopFrameHasFormMsg
  | LockMsg;

// ─── Messages background → content script ────────────────────────────────────

/** Sonde interne : la frame répond si elle contient un formulaire de connexion. */
export interface PingFormMsg {
  type: 'PING_FORM';
}

/**
 * Remplissage demandé par le background (raccourci clavier).
 *
 * Diffusé à toutes les frames de l'onglet ; seule la frame principale remplit
 * (voir `isPrimaryFrame` dans `content.ts`).
 */
export interface FillEntryMsg {
  type: 'FILL_ENTRY';
  entry: KdbxEntry;
}

export type ContentMsg = PingFormMsg | FillEntryMsg;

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
}

export interface GetEntriesResponse {
  /**
   * Entrées du coffre ouvert.
   *
   * Pas d'URL de page dans la réponse : chaque frame fait la correspondance
   * avec **sa** propre URL (voir `PAGE_URL` dans `content.ts`). Renvoyer l'URL de
   * l'onglet amènerait une iframe tierce à se servir dans les identifiants du
   * site qui l'héberge.
   */
  entries: KdbxEntry[];
}

/** Réponse à [TopFrameHasFormMsg]. */
export interface TopFrameHasFormResponse {
  hasForm: boolean;
}

/** Réponse à [PingFormMsg] / [FillEntryMsg]. */
export interface ContentFormResponse {
  hasForm?: boolean;
  filled?: boolean;
}

export interface LockResponse {
  ok: boolean;
}

export type ResponseMsg =
  | OpenVaultResponse
  | GetStateResponse
  | GetEntriesResponse
  | TopFrameHasFormResponse
  | LockResponse;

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
