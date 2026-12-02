/**
 * Service worker (MV3) : routeur de messages + ouverture du coffre.
 *
 * Seule instance à détenir les entrées déchiffrées. Elles vivent dans
 * `chrome.storage.session` (mémoire, purgée à la fermeture du navigateur)
 * avec un auto-lock par inactivité : une alarme `vault-lock` purge le coffre
 * après 5 minutes sans activité **utilisateur** (ouverture depuis le popup,
 * remplissage effectif). L'activité passive d'une page (mutations DOM →
 * GET_ENTRIES) ne reporte jamais le verrouillage.
 *
 * Le mot de passe maître n'est JAMAIS persisté : il est utilisé une fois
 * pour ouvrir l'enveloppe, puis jeté. La « mémorisation » du popup ne conserve
 * qu'une copie du fichier chiffré ; les mots de passe persistés par les
 * versions ≤ 0.6 sont effacés à la mise à jour ([sanitizeRemembered]).
 *
 * Exposition minimale : `GET_ENTRIES` venu d'un content script ne renvoie que
 * les entrées correspondant à l'URL de la frame émettrice (`sender.url`) ;
 * le raccourci clavier diffuse une offre sans secret (`FILL_OFFER`) et n'envoie
 * l'entrée qu'à la frame qui l'accepte, après revalidation de son URL.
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
/** Clé `storage.local` de la copie mémorisée du fichier (jamais du mot de passe). */
const REMEMBERED_KEY = 'rememberedVault';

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

/** (Re)programme le verrouillage dur dans `LOCK_MS`. */
async function scheduleVaultLock(): Promise<void> {
  await browser.alarms.create(LOCK_ALARM, { delayInMinutes: LOCK_MS / 60_000 });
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
  await browser.storage.session.set({ [VAULT_KEY]: vault });
  await scheduleVaultLock();
}

/**
 * Migration : les versions ≤ 0.6 stockaient le mot de passe maître en clair
 * dans `storage.local` (option « Mémoriser »). On l'efface à la mise à jour :
 * seule la copie du fichier chiffré est conservée. Sans copie de fichier,
 * l'entrée ne servait à rien : on la supprime entièrement.
 */
async function sanitizeRemembered(): Promise<void> {
  try {
    const stored = (await browser.storage.local.get(REMEMBERED_KEY)) as Record<
      string,
      { name?: string; password?: string; bytesB64?: string; savedAt?: number } | undefined
    >;
    const v = stored[REMEMBERED_KEY];
    if (!v || !('password' in v)) return;
    if (v.bytesB64) {
      await browser.storage.local.set({
        [REMEMBERED_KEY]: { name: v.name ?? '', bytesB64: v.bytesB64, savedAt: v.savedAt },
      });
    } else {
      await browser.storage.local.remove(REMEMBERED_KEY);
    }
  } catch {
    /* non bloquant : le popup re-nettoie à la lecture */
  }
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
    // Toutes raisons confondues (install, update, browser_update) : purge un
    // éventuel mot de passe persisté par une version antérieure.
    void sanitizeRemembered();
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
    void browser.storage.session.remove(VAULT_KEY);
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
            await scheduleVaultLock();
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
            const fromExtensionPage = (sender.url ?? '').startsWith(
              browser.runtime.getURL(''),
            );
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
            // les entrées » ou recherche) : liste complète, et l'activité
            // reporte le verrouillage.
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

          case 'NOTE_USED': {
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
            await browser.storage.session.remove(VAULT_KEY);
            await browser.alarms.clear(LOCK_ALARM);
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
