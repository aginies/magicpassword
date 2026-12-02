/**
 * Service worker (MV3) : routeur de messages + ouverture du coffre.
 *
 * Seule instance à détenir les entrées déchiffrées. Elles vivent dans
 * `chrome.storage.session` (mémoire, purgée à la fermeture du navigateur)
 * avec un auto-lock par inactivité.
 *
 * Le mot de passe maître n'est JAMAIS persisté : il est utilisé une fois
 * pour ouvrir l'enveloppe, puis jeté.
 */

import { openEnvelope, WrongPasswordError } from './crypto/vault_open.js';
import { parseKdbx, KdbxError } from './kdbx/parser.js';
import type { KdbxEntry } from './kdbx/parser.js';
import type {
  RequestMsg,
  ResponseMsg,
  ContentMsg,
  ContentFormResponse,
} from './messages.js';
import { matchesUrl } from './url_match.js';
import browser from './browser.js';
import type { Runtime } from 'webextension-polyfill';

// NB : le WASM d'argon2-browser est embarqué en base64 dans le bundle et servi
// au module via le hook `self.loadArgon2WasmBinary` (`crypto/argon2.ts`) : le
// service worker ne peut pas compter sur le fetch relatif interne du module.

/** Durée d'inactivité avant verrouillage automatique. */
const LOCK_MS = 5 * 60 * 1000; // 5 minutes
const VAULT_KEY = 'vault';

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

interface StoredVault {
  name: string;
  entries: KdbxEntry[];
  openedAt: number;
  lastActivity: number;
}

/** Lit le coffre stocké ; verrouille s'il est périmé (auto-lock). */
async function getVault(): Promise<StoredVault | null> {
  const stored = (await browser.storage.session.get(VAULT_KEY)) as Record<
    string,
    StoredVault | undefined
  >;
  const vault = stored[VAULT_KEY];
  if (!vault) return null;
  if (Date.now() - vault.lastActivity > LOCK_MS) {
    await browser.storage.session.remove(VAULT_KEY);
    return null;
  }
  return vault;
}

/** Rafraîchit le timestamp d'activité (reporte l'auto-lock). */
async function touchVault(vault: StoredVault): Promise<void> {
  vault.lastActivity = Date.now();
  await browser.storage.session.set({ [VAULT_KEY]: vault });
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
    if (details.reason !== 'install') return;
    void browser.tabs.create({ url: browser.runtime.getURL(WELCOME_PAGE) });
  },
);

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

/**
 * Raccourci clavier « remplir avec la dernière entrée utilisée ».
 *
 * Les identifiants ne quittent jamais le background : c'est lui qui retrouve
 * l'entrée dans le coffre de session et l'envoie remplir. Diffusé à toutes les
 * frames de l'onglet actif ; seule la frame principale remplit.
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

  try {
    await browser.tabs.sendMessage(tab.id, {
      type: 'FILL_ENTRY',
      entry,
    } satisfies ContentMsg);
  } catch {
    /* frame pas prête (navigation en cours) : rien à faire */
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
  (rawMsg: unknown, sender: Runtime.MessageSender): Promise<ResponseMsg> =>
    (async (): Promise<ResponseMsg> => {
      const msg = rawMsg as RequestMsg;
      try {
        switch (msg.type) {
          case 'OPEN_VAULT': {
            const bytes = b64ToBytes(msg.bytesB64);
            const { innerKdbx, kdfKey } = await openEnvelope(bytes, msg.password);
            const parsed = await parseKdbx(innerKdbx, kdfKey);
            const now = Date.now();
            await browser.storage.session.set({
              [VAULT_KEY]: {
                name: parsed.name,
                entries: parsed.entries,
                openedAt: now,
                lastActivity: now,
              } satisfies StoredVault,
            });
            return {
              ok: true,
              name: parsed.name,
              count: parsed.entries.length,
            };
          }

          case 'GET_STATE': {
            const vault = await getVault();
            return {
              open: !!vault,
              name: vault?.name ?? '',
              count: vault?.entries.length ?? 0,
            };
          }

          case 'GET_ENTRIES': {
            const vault = await getVault();
            if (vault) await touchVault(vault);
            return {
              entries: vault?.entries ?? [],
            };
          }

          case 'NOTE_USED': {
            await browser.storage.local.set({
              [LAST_USED_KEY]: {
                url: msg.url,
                username: msg.username,
              } satisfies LastUsed,
            });
            void noteUsedSite(msg.url, msg.username);
            return { ok: true };
          }

          case 'TOP_FRAME_HAS_FORM': {
            return { hasForm: await topFrameHasForm(sender.tab?.id) };
          }

          case 'LOCK': {
            await browser.storage.session.remove(VAULT_KEY);
            return { ok: true };
          }
        }
        return { ok: false, error: 'unknown message' };
      } catch (e) {
        // Message lisible pour l'UI ; le détail technique reste ici.
        let error = (e as Error).message ?? 'unknown error';
        if (e instanceof WrongPasswordError) error = 'wrong password';
        else if (e instanceof KdbxError) error = 'corrupt vault';
        return { ok: false, error };
      }
    })(),
);
