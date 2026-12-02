/**
 * Popup / fenêtre d'ouverture : ouverture du coffre et navigation des entrées.
 *
 * Le même document sert deux contextes, distingués par `?view=window` :
 *
 * - **popup** (barre d'outils) — un sélecteur de fichiers n'y est PAS utilisable :
 *   dès que la boîte de dialogue native prend le focus, le navigateur ferme le
 *   popup et détruit la page AVANT l'événement `change` → le fichier choisi
 *   n'arrive jamais (c'était le bug : « je choisis le fichier, le popup se
 *   ferme, et au retour c'est vide »). Le popup ne fait donc que :
 *     · déverrouiller un coffre mémorisé sans sélecteur (copie du fichier
 *       conservée, mot de passe maître redemandé — jamais stocké) ;
 *     · sinon proposer un bouton qui ouvre la fenêtre ci-dessous ;
 *     · afficher les entrées une fois le coffre ouvert.
 * - **fenêtre dédiée** (`popup.html?view=window`, `browser.windows.create`) —
 *   une page ordinaire : le formulaire fichier + mot de passe y fonctionne, et
 *   la liste des entrées s'y affiche après ouverture.
 *
 * Le travail crypto est délégué au background ; ce document n'est qu'une vue.
 *
 * Mémorisation (optionnelle, désactivée par défaut) : si l'utilisateur coche
 * « Mémoriser », une COPIE du fichier (chiffré) est conservée dans
 * `chrome.storage.local` → au prochain ouverture, plus de sélecteur de
 * fichiers : seul le mot de passe maître est redemandé. Le mot de passe n'est
 * JAMAIS persisté (stocké en clair sur disque, il annulerait le chiffrement du
 * coffre) ; les versions ≤ 0.6 qui le stockaient sont nettoyées au chargement.
 * « Actualiser » re-choisit le fichier pour rafraîchir la copie ; « Oublier »
 * efface tout.
 *
 * Presse-papiers : chaque copie d'un secret (mot de passe, code TOTP,
 * mot de passe généré) est signalée au background, qui l'efface après 45 s.
 *
 * Les libellés viennent de `_locales/<langue>/messages.json` (voir `i18n.ts`) : le
 * HTML porte les versions françaises (langue par défaut) et `applyI18n()` les
 * remplace par la langue du navigateur au démarrage.
 */

import {
  sendRequest,
  type GetEntriesResponse,
  type GetStateResponse,
  type OpenVaultResponse,
} from './messages.js';
import type { KdbxEntry } from './kdbx/parser.js';
import { applyI18n, t } from './i18n.js';
import { filterEntries } from './search.js';
import { entryTypeMeta } from './entry_type.js';
import { generatePassword } from './generate.js';
import { otpFromEntry, totpCodeAt, totpSecondsLeft } from './totp.js';
import browser from './browser.js';

// ─── Contexte d'exécution ────────────────────────────────────────────────────

/**
 * `true` quand ce document est ouvert dans la fenêtre dédiée
 * (`popup.html?view=window`) et non dans le popup de la barre d'outils.
 *
 * Seule la fenêtre peut ouvrir un sélecteur de fichiers sans être détruite.
 */
const IS_WINDOW = new URLSearchParams(location.search).get('view') === 'window';

/** URL (relative à l'extension) de la fenêtre d'ouverture du coffre. */
const WINDOW_PAGE = 'popup.html?view=window';

// ─── Références DOM ──────────────────────────────────────────────────────────

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

const lockedView = $('lockedView');
const unlockedView = $('unlockedView');
const lockBtn = $('lockBtn');
const forgetBtn = $('forgetBtn');
const fileInput = $('fileInput') as HTMLInputElement;
const fileRow = $('fileRow');
const fileName = $('fileName');
const passwordInput = $('passwordInput') as HTMLInputElement;
const openBtn = $('openBtn') as HTMLButtonElement;
const rememberChk = $('rememberChk') as HTMLInputElement;
const rememberedBox = $('rememberedBox');
const rememberedName = $('rememberedName');
const rememberedMeta = $('rememberedMeta');
const unlockBtn = $('unlockBtn') as HTMLButtonElement;
const unlockPasswordInput = $('unlockPasswordInput') as HTMLInputElement;
const refreshBtn = $('refreshBtn');
const forgetBtnLocked = $('forgetBtnLocked');
const openWindowBox = $('openWindowBox');
const openWindowBtn = $('openWindowBtn') as HTMLButtonElement;
const firstOpenBox = $('firstOpenBox');
const errorBox = $('error');
const vaultName = $('vaultName');
const searchInput = $('searchInput') as HTMLInputElement;
const entryList = $('entryList');
const favSection = $('favSection') as HTMLDetailsElement;
const favList = $('favList');
const generateBtn = $('generateBtn') as HTMLButtonElement;
const autofillChk = $('autofillChk') as HTMLInputElement;
const autofillQuickChk = $('autofillQuickChk') as HTMLInputElement;
const autofillWarning = $('autofillWarning');
const shortcutHint = $('shortcutHint');

let entries: KdbxEntry[] = [];
/**
 * Fichier choisi (fenêtre dédiée), en base64 + nom.
 *
 * Vit uniquement en mémoire de cette page : le sélecteur ne s'ouvre que dans
 * la fenêtre dédiée, donc le fichier n'a pas besoin de survivre à une fermeture
 * (pas de session storage, pas de copie persistée sans accord explicite).
 */
let pendingB64: string | null = null;
let pendingName: string | null = null;
let refreshingFile = false;
let remembered: RememberedVault | null = null;

/**
 * Coffre mémorisé dans `chrome.storage.local` : une copie du fichier chiffré,
 * JAMAIS le mot de passe maître (en clair sur disque, il annulerait le
 * chiffrement du coffre). Le déverrouillage redemande le mot de passe.
 */
type RememberedVault = {
  name: string;
  /** Copie du fichier chiffré (base64) pour le déverrouillage sans sélecteur. */
  bytesB64?: string;
  /** Horodatage de la copie (afin de savoir si elle est à jour). */
  savedAt?: number;
};

const STORAGE_KEY = 'rememberedVault';

/** Clé `storage.local` du remplissage automatique (lue aussi par `content.ts`). */
const AUTOFILL_KEY = 'autofillOnLoad';

// ─── Utilitaires base64 ──────────────────────────────────────────────────────

function bytesToB64(bytes: Uint8Array): string {
  let bin = '';
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) {
    bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  }
  return btoa(bin);
}

// ─── Rendu ───────────────────────────────────────────────────────────────────

function showError(msg: string): void {
  errorBox.textContent = msg;
  errorBox.hidden = false;
}

function clearError(): void {
  errorBox.hidden = true;
  errorBox.textContent = '';
}

function renderEntries(): void {
  // Même recherche que le panneau in-page (`src/search.ts`) : termes séparés par
  // des espaces, accents ignorés.
  const query = searchInput.value.trim();
  const filtered = filterEntries(entries, query);
  const q = query.length > 0;

  // Les codes 2FA à suivre sont reconstruits à chaque rendu : une même entrée
  // peut apparaître deux fois (liste principale + section Favoris).
  totpCodeEls = [];

  // Liste principale : toutes les entrées, filtrées par la recherche.
  entryList.innerHTML = '';
  for (const entry of filtered) {
    entryList.appendChild(makeEntryLi(entry));
  }
  if (filtered.length === 0) {
    const li = document.createElement('li');
    li.className = 'hint';
    li.textContent = q
      ? t('noResults', 'Aucun résultat.')
      : t('emptyVault', 'Coffre vide.');
    entryList.appendChild(li);
  }

  // Favoris : section repliée en haut. Tous les favoris (non filtrés) : c'est
  // un raccourci d'accès rapide, pas un second résultat de recherche.
  const favorites = entries.filter((e) => e.favorite);
  favList.innerHTML = '';
  for (const entry of favorites) {
    favList.appendChild(makeEntryLi(entry));
  }
  favSection.hidden = favorites.length === 0;

  // (Re)démarre le rafraîchissement des codes 2FA (une passe, sans reconstruire).
  paintTotpCodes();
  startTotpTicker();
}

/**
 * Construit la ligne d'une entrée : icône de type, titre (+ étoile favori),
 * identifiant, chemin de groupe et boutons de copie en icône (utilisateur,
 * mot de passe) sur la ligne principale ; le code 2FA (si l'entrée en porte
 * un) sur une **ligne dédiée en dessous**, pleine largeur — jamais tronqué.
 */
function makeEntryLi(entry: KdbxEntry): HTMLLIElement {
  const li = document.createElement('li');
  li.className = 'entry';

  // Icône de type + étoile favori : même lecture que dans l'application.
  const meta = entryTypeMeta(entry.entryType);
  const icon = document.createElement('span');
  icon.className = 'type';
  icon.textContent = meta.icon;
  icon.title = t(meta.labelKey, meta.labelKey);

  const info = document.createElement('div');
  info.className = 'info';
  const title = document.createElement('div');
  title.className = 'title';
  title.textContent = entry.title || t('untitledEntry', '(sans titre)');
  if (entry.favorite) {
    const fav = document.createElement('span');
    fav.className = 'fav';
    fav.textContent = ' ★';
    fav.title = t('favorite', 'Favori');
    title.appendChild(fav);
  }
  const user = document.createElement('div');
  user.className = 'user';
  user.textContent = entry.username || entry.url || '—';
  info.append(title, user);
  // Chemin du groupe en ligne 3 (coffres organisés en groupes).
  if (entry.groupPath) {
    const group = document.createElement('div');
    group.className = 'group';
    group.textContent = entry.groupPath;
    info.appendChild(group);
  }

  const main = document.createElement('div');
  main.className = 'entry-main';
  main.append(icon, info);

  // Boutons de copie en icône (utilisateur, mot de passe) : moins de texte,
  // plus de place pour le titre et l'identifiant.
  main.append(
    makeCopyBtn(entry.username, t('copyUsername', 'Utilisateur'), userIcon(), false),
    makeCopyBtn(entry.password, t('copyPassword', 'Mot de passe'), keyIcon(), true),
  );
  li.appendChild(main);

  // Code 2FA : ligne dédiée sous les infos (pleine largeur, clic pour
  // copier). Enregistré pour la mise à jour par le ticker (1 s).
  if (otpFromEntry(entry)) {
    const codeEl = document.createElement('button');
    codeEl.type = 'button';
    codeEl.className = 'totp-code';
    codeEl.title = t('totpCopy', 'Copier le code');
    codeEl.addEventListener('click', () => void copyTotpCode(entry, codeEl));
    li.appendChild(codeEl);
    totpCodeEls.push({ entry, codeEl });
  }

  return li;
}

// ─── Codes 2FA (dans les entrées) ────────────────────────────────────────────

/**
 * Éléments code 2FA à mettre à jour (une entrée peut apparaître deux fois :
 * liste principale + section Favoris). Reconstruit à chaque `renderEntries()`.
 */
let totpCodeEls: Array<{ entry: KdbxEntry; codeEl: HTMLElement }> = [];
let totpTimer: number | null = null;

/** Code groupé par trois chiffres : `123 456` se lit plus vite que `123456`. */
function groupCode(code: string): string {
  return code.replace(/(\d{3})(?=\d)/g, '$1 ');
}

/** Réécrit les codes + comptes à rebours (une passe, sans reconstruire le DOM). */
function paintTotpCodes(): void {
  const now = Math.floor(Date.now() / 1000);
  for (const { entry, codeEl } of totpCodeEls) {
    const config = otpFromEntry(entry);
    if (!config) continue;
    codeEl.textContent = `${groupCode(totpCodeAt(config, now))} · ${totpSecondsLeft(config, now)} s`;
  }
}

/**
 * Démarre le rafraîchissement des codes (1 s). Le popup meurt avec la page
 * (perte de focus) : pas de nettoyage à prévoir, le timer meurt avec lui.
 */
function startTotpTicker(): void {
  stopTotpTicker();
  if (totpCodeEls.length === 0) return;
  totpTimer = window.setInterval(paintTotpCodes, 1000);
}

function stopTotpTicker(): void {
  if (totpTimer !== null) {
    window.clearInterval(totpTimer);
    totpTimer = null;
  }
}

/** Copie le code courant de l'entrée (retour visuel : fond vert). */
async function copyTotpCode(entry: KdbxEntry, codeEl: HTMLElement): Promise<void> {
  const config = otpFromEntry(entry);
  if (!config) return;
  const code = totpCodeAt(config, Math.floor(Date.now() / 1000));
  const ok = await copyToClipboard(code, true);
  codeEl.classList.toggle('copied', ok);
  setTimeout(() => codeEl.classList.remove('copied'), 1200);
}

/**
 * Copie dans le presse-papiers. `navigator.clipboard` peut être bloqué
 * (contexte non sécurisé, permissions) : on retombe sur un textarea
 * temporaire + `execCommand('copy')`.
 */
async function copyToClipboard(text: string, isSecret = false): Promise<boolean> {
  let ok = false;
  try {
    await navigator.clipboard.writeText(text);
    ok = true;
  } catch {
    try {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.style.cssText = 'position:fixed;opacity:0;pointer-events:none';
      document.body.appendChild(ta);
      ta.select();
      ok = document.execCommand('copy');
      document.body.removeChild(ta);
    } catch {
      ok = false;
    }
  }
  // Secret copié : le background programme l'effacement du presse-papiers
  // (45 s). Le popup meurt à la perte de focus : le timer doit vivre ailleurs.
  if (ok && isSecret) void sendRequest({ type: 'CLIPBOARD_COPIED' });
  return ok;
}

// ─── Icônes (SVG) des boutons de copie ───────────────────────────────────────

const SVG_NS = 'http://www.w3.org/2000/svg';

/**
 * Construit une icône SVG (24×24, tracé Material Design) en `currentColor` :
 * elle suit la couleur du bouton (texte par défaut, foncée sur fond vert).
 */
function svgIcon(path: string): SVGSVGElement {
  const svg = document.createElementNS(SVG_NS, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('width', '16');
  svg.setAttribute('height', '16');
  svg.setAttribute('fill', 'currentColor');
  const pathEl = document.createElementNS(SVG_NS, 'path');
  pathEl.setAttribute('d', path);
  svg.appendChild(pathEl);
  return svg;
}

/** Icône « utilisateur » (silhouette). */
function userIcon(): SVGSVGElement {
  return svgIcon(
    'M12 12c2.21 0 4-1.79 4-4s-1.79-4-4-4-4 1.79-4 4 1.79 4 4 4zm0 2c-2.67 0-8 1.34-8 4v2h16v-2c0-2.66-5.33-4-8-4z',
  );
}

/** Icône « mot de passe » (clé). */
function keyIcon(): SVGSVGElement {
  return svgIcon(
    'M12.65 10C11.83 7.67 9.61 6 7 6c-3.31 0-6 2.69-6 6s2.69 6 6 6c2.61 0 4.83-1.67 5.65-4H17v4h4v-4h2v-4H12.65zM7 14c-1.1 0-2-.9-2-2s.9-2 2-2 2 .9 2 2-.9 2-2 2z',
  );
}

/**
 * Bouton de copie en icône (utilisateur, mot de passe). Le libellé sert de
 * nom accessible (`aria-label`) et d'infobulle ; l'icône est décorative.
 */
function makeCopyBtn(value: string, label: string, icon: SVGElement, isSecret = false): HTMLButtonElement {
  const btn = document.createElement('button');
  btn.type = 'button';
  btn.className = 'copy-btn icon-btn';
  btn.title = label;
  btn.setAttribute('aria-label', label);
  icon.setAttribute('aria-hidden', 'true');
  btn.appendChild(icon);
  btn.addEventListener('click', async () => {
    const ok = await copyToClipboard(value, isSecret);
    btn.classList.toggle('copied', ok);
    setTimeout(() => btn.classList.remove('copied'), 1200);
  });
  return btn;
}

function showLocked(): void {
  lockedView.hidden = false;
  unlockedView.hidden = true;
  lockBtn.hidden = true;
  forgetBtn.hidden = !remembered; // « Oublier » dès qu'un coffre est mémorisé
  stopTotpTicker();

  const canAutoUnlock = !!(remembered && remembered.bytesB64);
  rememberedBox.hidden = !canAutoUnlock;
  // Le formulaire fichier + mot de passe n'est utilisable QUE dans la fenêtre
  // dédiée : dans le popup, le sélecteur ferme le popup avant la lecture du
  // fichier. Le popup propose donc un bouton qui ouvre cette fenêtre.
  firstOpenBox.hidden = !IS_WINDOW;
  openWindowBox.hidden = IS_WINDOW || canAutoUnlock;

  unlockPasswordInput.value = '';
  if (canAutoUnlock && remembered) {
    rememberedName.textContent = remembered.name;
    rememberedMeta.textContent = remembered.savedAt
      ? new Date(remembered.savedAt).toLocaleString()
      : '';
  }
}

function showUnlocked(name: string): void {
  lockedView.hidden = true;
  unlockedView.hidden = false;
  lockBtn.hidden = false;
  forgetBtn.hidden = !remembered; // « Oublier » seulement si le coffre est mémorisé
  vaultName.textContent = `${name} (${entries.length})`;
  // Section Favoris repliée à chaque ouverture du coffre.
  favSection.open = false;
  renderEntries();
}

// ─── Mémorisation (chrome.storage.local) ─────────────────────────────────────

async function loadRemembered(): Promise<RememberedVault | null> {
  try {
    const { rememberedVault } = await browser.storage.local.get(STORAGE_KEY);
    const v = rememberedVault as
      | (RememberedVault & { password?: string })
      | undefined;
    if (!v) return null;
    // Migration défensive (le background nettoie aussi à la mise à jour) :
    // une version ≤ 0.6 a pu laisser le mot de passe en clair sur disque.
    if ('password' in v) {
      delete v.password;
      if (v.bytesB64) await browser.storage.local.set({ [STORAGE_KEY]: v });
      else await browser.storage.local.remove(STORAGE_KEY);
    }
    // Sans copie du fichier, la mémorisation n'apporte rien.
    return v.bytesB64 ? v : null;
  } catch {
    return null;
  }
}

/**
 * Stocke la mémorisation (copie du fichier chiffré uniquement). Si le coffre
 * est trop grand pour le quota, rien n'est mémorisé — jamais de repli qui
 * persisterait un secret. Renvoie `true` si la copie est bien stockée.
 */
async function saveRemembered(v: RememberedVault): Promise<boolean> {
  try {
    await browser.storage.local.set({ [STORAGE_KEY]: v });
    return true;
  } catch {
    return false;
  }
}

async function clearRemembered(): Promise<void> {
  await browser.storage.local.remove(STORAGE_KEY);
}

// ─── Réglages : remplissage automatique + raccourci ─────────────────────────

/**
 * Charge le réglage `autofillOnLoad` (désactivé par défaut).
 *
 * Le réglage vit dans `storage.local` et non dans les messages : le content
 * script le lit directement et réagit à `storage.onChanged`, donc cocher la
 * case s'applique sans recharger les pages déjà ouvertes.
 */
async function loadAutofillSetting(): Promise<void> {
  let enabled = false;
  try {
    const stored = await browser.storage.local.get(AUTOFILL_KEY);
    enabled = stored[AUTOFILL_KEY] === true;
  } catch {
    enabled = false;
  }
  autofillChk.checked = enabled;
  autofillQuickChk.checked = enabled;
  autofillWarning.hidden = !enabled;
}

/** Affiche le raccourci réellement affecté (l'utilisateur peut le changer). */
async function renderShortcutHint(): Promise<void> {
  try {
    const commands = await browser.commands.getAll();
    const shortcut = commands.find((c) => c.name === 'fill-last-used')?.shortcut;
    if (!shortcut) return; // aucun raccourci affecté → pas de ligne
    shortcutHint.textContent = `${t('shortcutFillLastUsed', 'Remplir avec la dernière entrée')} — ${shortcut}`;
    shortcutHint.hidden = false;
  } catch {
    /* API `commands` indisponible : on n'affiche rien */
  }
}

// ─── Fenêtre d'ouverture ────────────────────────────────────────────────────

/**
 * Ouvre la fenêtre dédiée (`popup.html?view=window`) où le formulaire
 * fichier + mot de passe est utilisable.
 *
 * Appelée depuis le popup : un sélecteur de fichiers y est impossible, le
 * navigateur ferme le popup dès que la boîte de dialogue native a le focus.
 */
async function openVaultWindow(): Promise<void> {
  clearError();
  try {
    await browser.windows.create({
      url: browser.runtime.getURL(WINDOW_PAGE),
      type: 'popup',
      width: 440,
      height: 620,
    });
  } catch (e) {
    showError((e as Error).message);
    return;
  }
  // Le navigateur ferme le popup de lui-même (la fenêtre prend le focus) ;
  // l'appel explicite couvre les navigateurs qui le laisseraient ouvert.
  window.close();
}

// ─── Choix du fichier ────────────────────────────────────────────────────────

/** Ouvre le sélecteur via l'`<input type="file">` (fenêtre dédiée uniquement). */
function pickFile(): void {
  if (!IS_WINDOW) {
    // Popup : le sélecteur le refermerait avant la lecture du fichier.
    void openVaultWindow();
    return;
  }
  fileInput.click();
}

/**
 * Lit un fichier `.mpvault` choisi (sélecteur) ou déposé (glisser-déposer).
 *
 * Deux cas : rafraîchissement de la copie mémorisée (le mot de passe connu est
 * réutilisé) ou première ouverture (le fichier reste en mémoire de la page,
 * prêt pour « Ouvrir le coffre »).
 */
async function handleFile(file: File): Promise<void> {
  if (refreshingFile) {
    refreshingFile = false;
    if (!remembered) return;
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      const b64 = bytesToB64(bytes);
      const v: RememberedVault = {
        name: file.name,
        bytesB64: b64,
        savedAt: Date.now(),
      };
      const stored = await saveRemembered(v);
      if (stored) {
        // Copie rafraîchie : il ne reste qu'à saisir le mot de passe maître
        // (jamais stocké) pour ouvrir la nouvelle version du fichier.
        remembered = v;
        showLocked();
        unlockPasswordInput.focus();
      } else {
        // Quota : pas de mémorisation possible, on bascule sur le flux
        // « première ouverture » avec le fichier déjà chargé.
        remembered = null;
        pendingB64 = b64;
        pendingName = file.name;
        fileName.textContent = file.name;
        showLocked();
      }
    } catch (e) {
      showError((e as Error).message);
      showLocked();
    }
    return;
  }

  // Première ouverture (fenêtre dédiée) : le fichier reste en mémoire de la
  // page, prêt pour « Ouvrir le coffre ».
  try {
    const bytes = new Uint8Array(await file.arrayBuffer());
    pendingB64 = bytesToB64(bytes);
    pendingName = file.name;
    fileName.textContent = file.name;
  } catch (e) {
    showError((e as Error).message);
  }
}

// ─── Actions ─────────────────────────────────────────────────────────────────

async function refresh(): Promise<void> {
  const state = await sendRequest<GetStateResponse>({ type: 'GET_STATE' });
  if (state?.open) {
    const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ENTRIES' });
    entries = resp?.entries ?? [];
    showUnlocked(state.name || t('vaultDefaultName', 'Coffre'));
  } else {
    entries = [];
    showLocked();
  }
}

async function openWithBytes(bytesB64: string, password: string): Promise<boolean> {
  const resp = await sendRequest<OpenVaultResponse>({ type: 'OPEN_VAULT', bytesB64, password });
  if (resp?.ok) {
    await refresh();
    return true;
  }
  showError(mapError(resp?.error));
  return false;
}

async function openVault(): Promise<void> {
  clearError();
  if (!pendingB64) {
    showError(t('errorChooseFile', 'Choisissez d’abord le fichier du coffre.'));
    return;
  }
  const password = passwordInput.value;
  if (!password) {
    showError(t('errorEnterPassword', 'Saisissez le mot de passe maître.'));
    return;
  }

  openBtn.disabled = true;
  openBtn.textContent = t('openingVault', 'Ouverture…');
  try {
    const resp = await sendRequest<OpenVaultResponse>({
      type: 'OPEN_VAULT',
      bytesB64: pendingB64,
      password,
    });
    if (resp?.ok) {
      if (rememberChk.checked) {
        // Mémorisation = copie du fichier chiffré uniquement. Le mot de passe
        // n'est jamais persisté ; en cas d'échec (quota), rien n'est gardé.
        const v: RememberedVault = {
          name: pendingName ?? '',
          bytesB64: pendingB64,
          savedAt: Date.now(),
        };
        remembered = (await saveRemembered(v)) ? v : null;
      }
      passwordInput.value = ''; // on ne laisse pas le mot de passe affiché
      await refresh();
    } else {
      showError(mapError(resp?.error));
    }
  } catch (e) {
    showError((e as Error).message);
  } finally {
    openBtn.disabled = false;
    openBtn.textContent = t('openVault', 'Ouvrir le coffre');
  }
}

/**
 * Déverrouillage à partir de la copie stockée du fichier : plus de sélecteur,
 * mais le mot de passe maître est redemandé (il n'est jamais stocké).
 */
async function unlockRemembered(): Promise<void> {
  if (!remembered?.bytesB64) {
    showLocked();
    return;
  }
  clearError();
  const password = unlockPasswordInput.value;
  if (!password) {
    showError(t('errorEnterPassword', 'Saisissez le mot de passe maître.'));
    return;
  }
  unlockBtn.disabled = true;
  const original = unlockBtn.textContent;
  unlockBtn.textContent = t('openingVault', 'Ouverture…');
  try {
    const opened = await openWithBytes(remembered.bytesB64, password);
    if (opened) unlockPasswordInput.value = '';
  } catch (e) {
    showError((e as Error).message);
  } finally {
    unlockBtn.disabled = false;
    unlockBtn.textContent = original;
  }
}

/** Re-choisit le fichier pour rafraîchir la copie stockée (coffre modifié). */
function refreshFile(): void {
  if (!remembered) return;
  if (!IS_WINDOW) {
    // Popup : impossible de lire un fichier ici → on passe par la fenêtre.
    void openVaultWindow();
    return;
  }
  refreshingFile = true;
  fileInput.click();
}

/** Efface la mémorisation (copie du fichier) et repasse en saisie manuelle. */
async function forgetVault(): Promise<void> {
  await clearRemembered();
  remembered = null;
  pendingB64 = null;
  pendingName = null;
  refreshingFile = false;
  fileName.textContent = t('chooseVaultFile', 'Choisir un fichier .mpvault…');
  fileInput.value = '';
  passwordInput.value = '';
  unlockPasswordInput.value = '';
  rememberChk.checked = false;
  clearError();
  showLocked();
}

function mapError(code?: string): string {
  switch (code) {
    case 'wrong password':
      return t('errorWrongPassword', 'Mot de passe incorrect.');
    case 'corrupt vault':
      return t('errorCorruptVault', 'Fichier de coffre illisible ou corrompu.');
    default:
      return code ?? t('errorUnknown', 'Erreur inconnue.');
  }
}

// ─── Événements ──────────────────────────────────────────────────────────────

fileRow.addEventListener('click', pickFile);
fileRow.addEventListener('keydown', (e) => {
  if (e.key === 'Enter' || e.key === ' ') {
    e.preventDefault();
    pickFile();
  }
});
fileInput.addEventListener('change', async () => {
  const file = fileInput.files?.[0] ?? null;
  if (file) fileInput.value = ''; // permet de re-choisir le même fichier
  if (!file) {
    refreshingFile = false; // annulé
    return;
  }
  await handleFile(file);
});

// Glisser-déposer du fichier `.mpvault` (fenêtre dédiée uniquement : le popup
// de la barre d'outils se fermerait, et le glisser s'y fait rarement).
document.addEventListener('dragover', (e) => {
  if (!IS_WINDOW || lockedView.hidden) return;
  e.preventDefault();
  document.body.classList.add('dragover');
});
document.addEventListener('dragleave', (e) => {
  // `relatedTarget` null = le curseur quitte la fenêtre (pas juste un enfant).
  if (!e.relatedTarget) document.body.classList.remove('dragover');
});
document.addEventListener('drop', (e) => {
  if (!IS_WINDOW || lockedView.hidden) return;
  e.preventDefault();
  document.body.classList.remove('dragover');
  const file = e.dataTransfer?.files?.[0];
  if (file) void handleFile(file);
});
openBtn.addEventListener('click', openVault);
unlockBtn.addEventListener('click', unlockRemembered);
openWindowBtn.addEventListener('click', () => void openVaultWindow());
refreshBtn.addEventListener('click', refreshFile);
forgetBtn.addEventListener('click', forgetVault);
forgetBtnLocked.addEventListener('click', forgetVault);
passwordInput.addEventListener('keydown', (e) => {
  if (e.key === 'Enter') void openVault();
});
unlockPasswordInput.addEventListener('keydown', (e) => {
  if (e.key === 'Enter') void unlockRemembered();
});
lockBtn.addEventListener('click', async () => {
  await sendRequest({ type: 'LOCK' });
  entries = [];
  refreshingFile = false;
  passwordInput.value = '';
  unlockPasswordInput.value = '';
  stopTotpTicker();
  // Dans la fenêtre, on garde le fichier choisi : re-déverrouiller ne demande
  // alors que le mot de passe.
  if (!IS_WINDOW) {
    pendingB64 = null;
    pendingName = null;
    fileInput.value = '';
    fileName.textContent = t('chooseVaultFile', 'Choisir un fichier .mpvault…');
  }
  showLocked();
});
searchInput.addEventListener('input', renderEntries);
generateBtn.addEventListener('click', async () => {
  // Générateur local (même famille que l'application) : le mot de passe est
  // copié (effacé du presse-papiers après 45 s), jamais stocké ni transmis.
  const pw = generatePassword();
  const ok = await copyToClipboard(pw, true);
  // Bouton icône : retour visuel par fond vert + infobulle (le texte
  // remplacerait l'icône).
  generateBtn.classList.toggle('copied', ok);
  generateBtn.title = ok ? t('copied', '✓ Copié') : t('copyFailed', 'Erreur');
  setTimeout(() => {
    generateBtn.classList.remove('copied');
    generateBtn.title = t('generatePassword', 'Générer un mot de passe');
  }, 1200);
});
/**
 * Applique le réglage aux deux cases (accès rapide en tête de liste +
 * réglages) et le persiste. Le content script lit `storage.local` et réagit
 * à `storage.onChanged` : l'effet est immédiat sur les pages ouvertes.
 */
function applyAutofillSetting(enabled: boolean): void {
  autofillChk.checked = enabled;
  autofillQuickChk.checked = enabled;
  autofillWarning.hidden = !enabled;
  void browser.storage.local.set({ [AUTOFILL_KEY]: enabled });
}
autofillChk.addEventListener('change', () => applyAutofillSetting(autofillChk.checked));
autofillQuickChk.addEventListener('change', () => applyAutofillSetting(autofillQuickChk.checked));
// Changement depuis une autre vue (fenêtre dédiée, autre popup) : on suit.
browser.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !(AUTOFILL_KEY in changes)) return;
  const enabled = changes[AUTOFILL_KEY]?.newValue === true;
  autofillChk.checked = enabled;
  autofillQuickChk.checked = enabled;
  autofillWarning.hidden = !enabled;
});

// ─── Démarrage ───────────────────────────────────────────────────────────────

// Fenêtre dédiée : le corps occupe toute la largeur (le popup, lui, est
// dimensionné à 380px par le CSS).
document.documentElement.classList.toggle('window-mode', IS_WINDOW);

applyI18n();
// Bouton icône sans texte visible : libellé accessible localisé.
generateBtn.setAttribute('aria-label', t('generatePassword', 'Générer un mot de passe'));
void (async () => {
  remembered = await loadRemembered();
  await loadAutofillSetting();
  void renderShortcutHint();
  await refresh();
})();
