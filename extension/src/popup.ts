/**
 * Popup / fenêtre d'ouverture : ouverture du coffre et navigation des entrées.
 *
 * Le même document sert deux contextes, distingués par `?view=window` :
 *
 * - **popup** (barre d'outils) — un sélecteur de fichiers n'y est PAS utilisable :
 *   dès que la boîte de dialogue native prend le focus, le navigateur ferme le
 *   popup et détruit la page AVANT l'événement `change` → le fichier choisi
 *   n'arrive jamais. Le popup ne fait donc que :
 *     · en mode **local**, proposer un bouton qui ouvre la fenêtre ci-dessous ;
 *     · en mode **en ligne**, afficher le formulaire de connexion (pas de
 *       sélecteur de fichiers) ;
 *     · afficher les entrées une fois le coffre ouvert.
 * - **fenêtre dédiée** (`popup.html?view=window`, `browser.windows.create`) —
 *   une page ordinaire : le formulaire fichier + mot de passe y fonctionne
 *   (mode local), et la liste des entrées s'y affiche après ouverture.
 *
 * **Deux sources de coffre**, au choix de l'utilisateur (`vaultSource`) :
 * - **local** : un fichier `.mpvault` chargé par le popup (re-choisi à chaque
 *   session — plus de « mémorisation » du fichier) ;
 * - **en ligne** : le serveur de synchronisation (login → jeton en
 *   `storage.session`, pull → blob chiffré, déchiffrement local). Le coffre
 *   s'y **pousse** depuis le popup (patch → protocole `lock → pull → push →
 *   unlock`, voir le plan `plan/2026-12-08_extension-push.md`) : nouvelle
 *   entrée, crayon d'édition, capture des logins tapés sur les pages.
 *   Le mot de passe serveur (si pas de jeton) et le mot de passe maître
 *   ne sont JAMAIS persistés.
 *
 * Le travail crypto est délégué au background ; ce document n'est qu'une vue.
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
  type CapturedLogin,
  type GetEntriesResponse,
  type GetStateResponse,
  type GetSettingsResponse,
  type OpenVaultResponse,
  type PendingCaptureResponse,
  type SavePatchResponse,
  type SyncNowResponse,
  type SyncUnlockResponse,
  type VaultSource,
} from './messages.js';
import type { VaultPatch } from './kdbx/serializer.js';
import type { KdbxEntry } from './kdbx/parser.js';
import { applyI18n, t } from './i18n.js';
import { filterEntries } from './search.js';
import { entryTypeMeta } from './entry_type.js';
import { generatePassword } from './generate.js';
import { otpFromEntry, totpCodeAt, totpSecondsLeft } from './totp.js';
import { parseUrl } from './url_match.js';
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

/** URL (relative à l'extension) de la page de configuration (accueil). */
const CONFIG_PAGE = 'welcome.html';

// ─── Références DOM ──────────────────────────────────────────────────────────

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

const lockedView = $('lockedView');
const unlockedView = $('unlockedView');
const lockBtn = $('lockBtn');
const headerConfigBtn = $('headerConfigBtn') as HTMLButtonElement;
const syncGroup = $('syncGroup');
const syncAt = $('syncAt');
const syncBtn = $('syncBtn') as HTMLButtonElement;
const fileInput = $('fileInput') as HTMLInputElement;
const fileRow = $('fileRow');
const fileName = $('fileName');
const passwordInput = $('passwordInput') as HTMLInputElement;
const openBtn = $('openBtn') as HTMLButtonElement;
const localBox = $('localBox');
const openWindowBox = $('openWindowBox');
const openWindowBtn = $('openWindowBtn') as HTMLButtonElement;
const modeLocalBtn = $('modeLocalBtn') as HTMLButtonElement;
const modeOnlineBtn = $('modeOnlineBtn') as HTMLButtonElement;
const onlineBox = $('onlineBox');
const onlineNotConfigured = $('onlineNotConfigured');
const onlineConfigured = $('onlineConfigured');
const onlineServerUrl = $('onlineServerUrl') as HTMLInputElement;
const onlineEmail = $('onlineEmail') as HTMLInputElement;
const onlineServerField = $('onlineServerField');
const onlineServerPassword = $('onlineServerPassword') as HTMLInputElement;
const onlineMasterPassword = $('onlineMasterPassword') as HTMLInputElement;
const onlineUnlockBtn = $('onlineUnlockBtn') as HTMLButtonElement;
const onlineConfigBtn = $('onlineConfigBtn') as HTMLButtonElement;
const configBtn = $('configBtn') as HTMLButtonElement;
const errorBox = $('error');
const vaultName = $('vaultName');
const searchInput = $('searchInput') as HTMLInputElement;
const searchClearBtn = $('searchClearBtn') as HTMLButtonElement;
const entryList = $('entryList');
const favSection = $('favSection') as HTMLDetailsElement;
const favList = $('favList');
const generateBtn = $('generateBtn') as HTMLButtonElement;
const autofillQuickChk = $('autofillQuickChk') as HTMLInputElement;
const autofillWarning = $('autofillWarning');
const shortcutHint = $('shortcutHint');
const captureBanner = $('captureBanner');
const captureText = $('captureText');
const captureSaveBtn = $('captureSaveBtn') as HTMLButtonElement;
const captureIgnoreBtn = $('captureIgnoreBtn') as HTMLButtonElement;
const addEntryBtn = $('addEntryBtn') as HTMLButtonElement;
const entryForm = $('entryForm') as HTMLFormElement;
const entryFormTitle = $('entryFormTitle');
const entryTitleInput = $('entryTitleInput') as HTMLInputElement;
const entryUserInput = $('entryUserInput') as HTMLInputElement;
const entryPassInput = $('entryPassInput') as HTMLInputElement;
const entryPassToggle = $('entryPassToggle') as HTMLButtonElement;
const entryUrlInput = $('entryUrlInput') as HTMLInputElement;
const entryCancelBtn = $('entryCancelBtn') as HTMLButtonElement;
const entrySaveBtn = $('entrySaveBtn') as HTMLButtonElement;
const pushStatus = $('pushStatus');
const pushMsg = $('pushMsg');
const pushRetryBtn = $('pushRetryBtn') as HTMLButtonElement;

// ─── État ────────────────────────────────────────────────────────────────────

let entries: KdbxEntry[] = [];
/**
 * Fichier choisi (fenêtre dédiée, mode local), en base64 + nom.
 *
 * Vit uniquement en mémoire de cette page : le sélecteur ne s'ouvre que dans
 * la fenêtre dédiée, donc le fichier n'a pas besoin de survivre à une
 * fermeture (pas de session storage, pas de copie persistée).
 */
let pendingB64: string | null = null;
/** Source du coffre courante (synchronisée au chargement depuis les réglages). */
let mode: VaultSource = 'local';

/**
 * Horodatage (ms) de la dernière synchro réussie — renvoyé par `GET_STATE`
 * (mode en ligne) et affiché à gauche du bouton 🔄 de la barre supérieure.
 */
let lastSyncAt: number | null = null;
/** Un jeton de synchronisation est-il en session (pas de re-connexion) ? */
let hasToken = false;
/** Coordonnées du serveur (mode en ligne, non sensibles). */
let serverUrl = '';
let email = '';

// ─── État d'édition (mode en ligne) ─────────────────────────────────────────

/**
 * `true` quand l'écriture est possible : mode serveur (le coffre ouvert est
 * forcément dans ce mode — le commutateur vit dans la vue verrouillée).
 * En mode fichier local, aucune écriture réseau n'existe : le bouton
 * « Nouvelle entrée », les crayons et le bandeau de capture restent masqués.
 */
let canWrite = false;
/** Login capturé depuis une page web, proposé au bandeau (voir `content.ts`). */
let pendingCapture: CapturedLogin | null = null;
/** UUID (base64) de l'entrée éditée par le formulaire ; `null` = création. */
let editingUuid: string | null = null;
/** Dernier patch poussé sans succès — gardé pour « Réessayer » (mémoire seule). */
let lastPatches: VaultPatch[] | null = null;
/** Timer d'effacement du statut « poussé ». */
let pushOkTimer: number | null = null;

/** Clé `storage.local` du remplissage automatique (lue aussi par `content.ts`). */
const AUTOFILL_KEY = 'autofillOnLoad';

/**
 * Nombre maximal de lignes rendues dans la liste principale du popup.
 *
 * Le popup s'ouvre sur **tout** le coffre : 2000 entrées = 2000 `<li>` et leurs
 * boutons, à chaque frappe. Au-delà du plafond, on invite à affiner — le
 * filtrage, lui, reste complet (le total cherché ne change pas).
 */
const MAX_ROWS = 50;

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

  // Liste principale : les entrées filtrées, plafonnées. Un coffre de plusieurs
  // milliers d'entrées reconstruisait autant de lignes DOM à chaque frappe ;
  // au-delà de [MAX_ROWS], on invite à affiner (la recherche, elle, porte sur
  // tout le coffre).
  entryList.innerHTML = '';
  const shown = filtered.slice(0, MAX_ROWS);
  for (const entry of shown) {
    entryList.appendChild(makeEntryLi(entry));
  }
  if (filtered.length > shown.length) {
    const li = document.createElement('li');
    li.className = 'hint';
    li.textContent = t(
      'moreResults',
      'Affinez la recherche pour voir les autres entrées.',
    );
    entryList.appendChild(li);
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
  // Rien à peindre pour un coffre sans OTP : on ne lance ni la passe ni le timer.
  if (totpCodeEls.length > 0) {
    paintTotpCodes();
    startTotpTicker();
  } else {
    stopTotpTicker();
  }
}

/**
 * Construit la ligne d'une entrée : icône de type, titre (+ étoile favori),
 * identifiant et boutons de copie en icône (utilisateur, mot de passe) sur
 * la ligne principale ; le code 2FA (si l'entrée en porte un) sur une
 * **ligne dédiée en dessous**, pleine largeur — jamais tronqué.
 * Le chemin de groupe n'est pas affiché (bruit visuel : « Browser import … ») ;
 * il reste cherchable via la recherche (`src/search.ts`).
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

  const main = document.createElement('div');
  main.className = 'entry-main';
  main.append(icon, info);

  // Boutons de copie en icône (utilisateur, mot de passe) : moins de texte,
  // plus de place pour le titre et l'identifiant.
  main.append(
    makeCopyBtn(entry.username, t('copyUsername', 'Utilisateur'), userIcon(), false),
    makeCopyBtn(entry.password, t('copyPassword', 'Mot de passe'), keyIcon(), true),
  );

  // Crayon d'édition (mode en ligne, entrée ciblable par UUID) : édite le
  // titre, l'identifiant et le mot de passe ; l'URL reste en lecture seule
  // (clé de correspondance de l'autofill — sa modification est réservée à l'app).
  if (canWrite && entry.uuid) {
    const editBtn = document.createElement('button');
    editBtn.type = 'button';
    editBtn.className = 'copy-btn icon-btn edit-btn';
    editBtn.title = t('editEntry', 'Modifier l’identifiant / le mot de passe');
    editBtn.setAttribute('aria-label', editBtn.title);
    editBtn.appendChild(pencilIcon());
    editBtn.addEventListener('click', () => openEditForm(entry));
    main.appendChild(editBtn);
  }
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

/** Icône « crayon » (édition d'une entrée). */
function pencilIcon(): SVGSVGElement {
  return svgIcon(
    'M3 17.25V21h3.75L17.81 9.94l-3.75-3.75L3 17.25zM20.71 7.04c.39-.39.39-1.02 0-1.41l-2.34-2.34a.996.996 0 0 0-1.41 0l-1.83 1.83 3.75 3.75 1.83-1.83z',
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

// ─── Vues ────────────────────────────────────────────────────────────────────

function showLocked(): void {
  // En-tête orange : le coffre est verrouillé, il faut ressaisir le mot de
  // passe maître. Le HTML part déjà avec `body.locked` (pas de clignotement
  // bleu avant le premier `refresh()`).
  document.body.classList.add('locked');
  lockedView.hidden = false;
  unlockedView.hidden = true;
  lockBtn.hidden = true;
  // L'engrenage reste accessible ici : c'est la seule façon de changer de
  // serveur (ou d'URL/email) sans déverrouiller un coffre d'abord.
  headerConfigBtn.hidden = false;
  stopTotpTicker();
  renderMode();
}

function showUnlocked(name: string): void {
  // En-tête bleu nuit : état normal, coffre ouvert.
  document.body.classList.remove('locked');
  lockedView.hidden = true;
  unlockedView.hidden = false;
  lockBtn.hidden = false;
  // Déverrouillé, l'engrenage vit dans la barre du coffre (à côté du nom) :
  // pas de doublon dans l'en-tête.
  headerConfigBtn.hidden = true;
  vaultName.textContent = `${name} (${entries.length})`;
  // Section Favoris repliée à chaque ouverture du coffre.
  favSection.open = false;
  renderEntries();
}

/**
 * Affiche le formulaire correspondant à la source courante (local / en ligne)
 * et au contexte (popup / fenêtre dédiée).
 *
 * - local + fenêtre : sélecteur de fichier + mot de passe ;
 * - local + popup : bouton « ouvrir la fenêtre » (pas de sélecteur possible) ;
 * - en ligne : formulaire de connexion (popup ET fenêtre, pas de fichier).
 */
function renderMode(): void {
  modeLocalBtn.classList.toggle('active', mode === 'local');
  modeOnlineBtn.classList.toggle('active', mode === 'online');
  modeLocalBtn.setAttribute('aria-selected', String(mode === 'local'));
  modeOnlineBtn.setAttribute('aria-selected', String(mode === 'online'));

  const localActive = mode === 'local';
  localBox.hidden = !(localActive && IS_WINDOW);
  openWindowBox.hidden = !(localActive && !IS_WINDOW);
  onlineBox.hidden = mode !== 'online';

  if (mode === 'online') {
    const configured = !!(serverUrl && email);
    onlineNotConfigured.hidden = configured;
    onlineConfigured.hidden = !configured;
    onlineServerUrl.value = serverUrl;
    onlineEmail.value = email;
    // Le mot de passe serveur n'est demandé que s'il n'y a pas de jeton en
    // session (re-connexion après un auto-lock n'en a pas besoin).
    onlineServerField.hidden = hasToken;
    onlineServerPassword.value = '';
    onlineMasterPassword.value = '';
  }
}

// ─── Réglages (source, auto-lock, serveur) ───────────────────────────────────

/** Charge les réglages non sensibles + l'état de session (jeton). */
async function loadSettings(): Promise<void> {
  const s = await sendRequest<GetSettingsResponse>({ type: 'GET_SETTINGS' });
  if (!s) return;
  mode = s.vaultSource;
  hasToken = s.hasToken;
  serverUrl = s.serverUrl;
  email = s.email;
}

/** Bascule la source du coffre (persistée en `storage.local`). */
async function setMode(newMode: VaultSource): Promise<void> {
  if (newMode === mode) return;
  mode = newMode;
  clearError();
  await sendRequest({ type: 'SET_SETTINGS', vaultSource: newMode });
  renderMode();
}

// ─── Mode en ligne (connexion au serveur) ────────────────────────────────────

/**
 * Déverrouillage en ligne : le background se connecte (si pas de jeton),
 * récupère le blob chiffré et le déchiffre avec le mot de passe maître.
 */
async function onlineUnlock(): Promise<void> {
  clearError();
  const master = onlineMasterPassword.value;
  if (!master) {
    showError(t('errorEnterPassword', 'Saisissez le mot de passe maître.'));
    return;
  }
  const needServerPw = !onlineServerField.hidden;
  const serverPw = needServerPw ? onlineServerPassword.value : undefined;
  if (needServerPw && !serverPw) {
    showError(t('errorEnterServerPassword', 'Saisissez le mot de passe serveur.'));
    return;
  }
  onlineUnlockBtn.disabled = true;
  const original = onlineUnlockBtn.textContent;
  onlineUnlockBtn.textContent = t('openingVault', 'Ouverture…');
  try {
    const resp = await sendRequest<SyncUnlockResponse>({
      type: 'SYNC_UNLOCK',
      serverPassword: serverPw,
      masterPassword: master,
    });
    if (resp?.ok) {
      hasToken = true; // un jeton est maintenant en session
      onlineServerPassword.value = '';
      onlineMasterPassword.value = '';
      await refresh();
    } else {
      if (resp?.error === 'auth') {
        // Jeton refusé (expiré/révoqué) : le background l'a effacé — le
        // mot de passe serveur redevient nécessaire.
        hasToken = false;
        renderMode();
      }
      showError(mapSyncError(resp?.error));
    }
  } catch (e) {
    showError((e as Error).message);
  } finally {
    onlineUnlockBtn.disabled = false;
    onlineUnlockBtn.textContent = original;
  }
}

/** Traduit les codes d'erreur du background en message lisible. */
function mapSyncError(code?: string): string {
  switch (code) {
    case 'wrong password':
      return t('errorWrongPassword', 'Mot de passe incorrect.');
    case 'auth':
      return t('errorServerAuth', 'Identifiants serveur incorrects.');
    case 'network':
      return t('errorServerUnreachable', 'Serveur injoignable.');
    case 'permission':
      return t(
        'errorServerPermission',
        'Autorisation requise : autorisez l’extension à joindre votre serveur (réglages → adresse du serveur).',
      );
    case 'sync':
      return t('errorSync', 'Erreur de synchronisation.');
    case 'corrupt vault':
      return t('errorCorruptVault', 'Fichier de coffre illisible ou corrompu.');
    default:
      return code ?? t('errorUnknown', 'Erreur inconnue.');
  }
}

/** Ouvre la page de configuration (source, auto-lock, serveur). */
async function openConfig(): Promise<void> {
  try {
    await browser.windows.create({
      url: browser.runtime.getURL(CONFIG_PAGE),
      type: 'popup',
      width: 680,
      height: 760,
    });
  } catch {
    await browser.tabs.create({ url: browser.runtime.getURL(CONFIG_PAGE) });
  }
}

// ─── Édition en ligne : statut du push, formulaire, capture ─────────────────

/** Statut « ✓ Poussé » : vert, effacé après 4 s. */
function showPushOk(): void {
  if (pushOkTimer !== null) window.clearTimeout(pushOkTimer);
  pushStatus.hidden = false;
  pushStatus.className = 'push-status ok';
  pushMsg.textContent = t('pushed', '✓ Poussé sur le serveur');
  pushRetryBtn.hidden = true;
  pushOkTimer = window.setTimeout(hidePushStatus, 4000);
}

/** Statut d'échec : rouge, persistant, avec « Réessayer » si transitoire. */
function showPushError(msg: string, allowRetry: boolean): void {
  if (pushOkTimer !== null) {
    window.clearTimeout(pushOkTimer);
    pushOkTimer = null;
  }
  pushStatus.hidden = false;
  pushStatus.className = 'push-status err';
  pushMsg.textContent = `⚠ ${msg}`;
  pushRetryBtn.hidden = !allowRetry;
}

function hidePushStatus(): void {
  if (pushOkTimer !== null) {
    window.clearTimeout(pushOkTimer);
    pushOkTimer = null;
  }
  pushStatus.hidden = true;
  pushMsg.textContent = '';
  pushRetryBtn.hidden = true;
}

/**
 * Traduit les codes d'erreur du push ([SavePatchResponse]) en message lisible.
 * Le second résultat vaut pour le bouton « Réessayer » : masqué quand le même
 * patch ne peut pas aboutir (cible disparue, coffre rouvert ailleurs…).
 */
function mapSaveError(code?: string, lockedBy?: string): { msg: string; retry: boolean } {
  switch (code) {
    case 'locked':
      return {
        msg: lockedBy
          ? `${t('errorLockedBy', 'Un autre appareil synchronise le coffre — réessayez plus tard.')} (${lockedBy})`
          : t('errorLockedBy', 'Un autre appareil synchronise le coffre — réessayez plus tard.'),
        retry: true,
      };
    case 'stale':
      return {
        msg: t('errorStale', 'Le coffre a changé depuis l’affichage — rafraîchissez puis réessayez.'),
        retry: false,
      };
    case 'keys-changed':
      return {
        msg: t('errorKeysChanged', 'Le mot de passe maître a changé sur un autre appareil — rouvrez le coffre.'),
        retry: false,
      };
    case 'locked-vault':
      return {
        msg: t('errorVaultLocked', 'Coffre verrouillé — rouvrez-le pour enregistrer.'),
        retry: false,
      };
    case 'local-mode':
      return {
        msg: t('errorLocalMode', 'Mode fichier local : l’écriture réseau est impossible.'),
        retry: false,
      };
    case 'bad-patch':
      // Rejeté par le background (contenu malformé) : réessayer à l'identique
      // ne change rien — il faut rouvrir le coffre.
      return {
        msg: t('errorBadPatch', 'Modification invalide — rouvrez le coffre puis réessayez.'),
        retry: false,
      };
    default:
      // 'auth' / 'network' / 'sync' / 'permission' / … : transitoires.
      return { msg: mapSyncError(code), retry: true };
  }
}

/**
 * Pousse des patches (protocole `lock → pull → push → unlock` côté
 * background) puis recharge la liste. Succès → statut vert éphémère ; échec
 * → statut rouge + « Réessayer » si l'erreur est transitoire. Le patch gardé
 * pour le réessai vit en mémoire de la page, jamais sur disque.
 */
async function savePatches(patches: VaultPatch[]): Promise<boolean> {
  if (!canWrite || patches.length === 0) return false;
  hidePushStatus();
  entrySaveBtn.disabled = true;
  captureSaveBtn.disabled = true;
  const original = entrySaveBtn.textContent;
  entrySaveBtn.textContent = t('saving', 'Enregistrement…');
  try {
    const resp = await sendRequest<SavePatchResponse>({ type: 'SAVE_PATCH', patches });
    if (resp?.ok) {
      lastPatches = null;
      showPushOk();
      await refresh();
      return true;
    }
    lastPatches = patches;
    const { msg, retry } = mapSaveError(resp?.error, resp?.lockedBy);
    showPushError(msg, retry);
    return false;
  } catch {
    // Worker injoignable (rechargement de l'extension…) : transitoire.
    lastPatches = patches;
    showPushError(t('errorServerUnreachable', 'Serveur injoignable.'), true);
    return false;
  } finally {
    entrySaveBtn.disabled = false;
    captureSaveBtn.disabled = false;
    entrySaveBtn.textContent = original;
  }
}

// ── Capture des logins tapés (bandeau « Enregistrer ce login ? ») ──────────

/** Demande au background la capture éventuelle et dessine le bandeau. */
async function loadPendingCapture(): Promise<void> {
  const resp = await sendRequest<PendingCaptureResponse>({ type: 'GET_PENDING_CAPTURE' });
  pendingCapture = resp?.capture ?? null;
  renderCaptureBanner();
}

function renderCaptureBanner(): void {
  const c = pendingCapture;
  captureBanner.hidden = !c || !canWrite;
  if (!c) return;
  const who = c.username ? ` — ${c.username}` : '';
  captureText.textContent = `${t('captureLogin', 'Enregistrer ce login ?')} ${c.siteTitle}${who}`;
}

/** Oublie la capture côté background (mémoire seule) et masque le bandeau. */
async function dismissCapture(): Promise<void> {
  pendingCapture = null;
  renderCaptureBanner();
  await sendRequest({ type: 'CLEAR_PENDING_CAPTURE' });
}

// ── Formulaire Nouvelle entrée / édition ───────────────────────────────────

function openAddForm(): void {
  editingUuid = null;
  entryFormTitle.textContent = t('entryFormNew', 'Nouvelle entrée');
  entryTitleInput.value = '';
  entryUserInput.value = '';
  entryPassInput.value = '';
  entryUrlInput.value = '';
  resetPassVisibility();
  entryTitleInput.readOnly = false;
  entryUrlInput.readOnly = false;
  entryTitleInput.classList.remove('readonly');
  entryUrlInput.classList.remove('readonly');
  entryUrlInput.classList.remove('url-readonly');
  entryUrlInput.title = '';
  entryForm.hidden = false;
  hidePushStatus();
  entryTitleInput.focus();
}

function openEditForm(entry: KdbxEntry): void {
  editingUuid = entry.uuid ?? null;
  entryFormTitle.textContent = t('entryFormEdit', 'Modifier l’entrée');
  entryTitleInput.value = entry.title;
  entryUserInput.value = entry.username;
  entryPassInput.value = entry.password;
  entryUrlInput.value = entry.url;
  resetPassVisibility();
  // Titre éditable (simple étiquette, sans effet sur l'autofill). URL en
  // lecture seule, affichée comme une valeur : c'est la clé de
  // correspondance de l'autofill, la modifier ici changerait sur quels
  // sites l'entrée se remplit — réservé à l'app.
  entryTitleInput.readOnly = false;
  entryTitleInput.classList.remove('readonly');
  entryUrlInput.readOnly = true;
  entryUrlInput.classList.remove('readonly');
  entryUrlInput.classList.add('url-readonly');
  entryUrlInput.title = t(
    'urlReadonlyHint',
    "L'URL n'est pas modifiable ici — pour la changer, utilisez l'application.",
  );
  entryForm.hidden = false;
  hidePushStatus();
  entryPassInput.focus();
}

function closeEntryForm(): void {
  entryForm.hidden = true;
  editingUuid = null;
  entryPassInput.value = '';
  resetPassVisibility();
}

/** L'œil du champ mot de passe revient à « masqué » à chaque ouverture/fermeture
 * du formulaire (le mot de passe ne reste jamais affiché trop longtemps). */
function resetPassVisibility(): void {
  entryPassInput.type = 'password';
  entryPassToggle.textContent = '👁️';
  entryPassToggle.title = t('showPassword', 'Afficher le mot de passe');
  entryPassToggle.setAttribute('aria-label', entryPassToggle.title);
}

/** Bascule afficher/masquer du mot de passe du formulaire d'entrée. */
function togglePassVisibility(): void {
  const show = entryPassInput.type === 'password';
  entryPassInput.type = show ? 'text' : 'password';
  entryPassToggle.textContent = show ? '🙈' : '👁️';
  entryPassToggle.title = t(
    show ? 'hidePassword' : 'showPassword',
    show ? 'Masquer le mot de passe' : 'Afficher le mot de passe',
  );
  entryPassToggle.setAttribute('aria-label', entryPassToggle.title);
}

/** Nettoyage complet à la fermeture d'une vue (verrouillage…). */
function resetEditState(): void {
  canWrite = false;
  lastPatches = null;
  pendingCapture = null;
  closeEntryForm();
  hidePushStatus();
  renderCaptureBanner();
}

/**
 * Titre par défaut d'une nouvelle entrée dont le titre est laissé vide :
 * l'hôte de l'URL, à défaut l'identifiant, à défaut un libellé générique.
 * Le background refuse les titres vides (`add-login`) : on ne lui en envoie
 * jamais — sans ce repli, créer une entrée sans titre échouait en « bad-patch ».
 */
function defaultEntryTitle(url: string, username: string): string {
  return parseUrl(url)?.hostname || username || t('untitledEntry', '(sans titre)');
}

entryForm.addEventListener('submit', (e) => {
  e.preventDefault();
  const password = entryPassInput.value;
  if (!password) {
    showPushError(t('errorFieldPassword', 'Saisissez un mot de passe.'), false);
    entryPassInput.focus();
    return;
  }
  const username = entryUserInput.value.trim();
  const title = entryTitleInput.value.trim();
  const patch: VaultPatch = editingUuid
    ? {
        op: 'set-credentials',
        uuid: editingUuid,
        password,
        ...(username ? { username } : {}),
        ...(title ? { title } : {}),
      }
    : {
        op: 'add-login',
        title: title || defaultEntryTitle(entryUrlInput.value.trim(), username),
        username,
        password,
        url: entryUrlInput.value.trim() || undefined,
      };
  void savePatches([patch]).then((ok) => {
    if (ok) closeEntryForm();
  });
});
entryCancelBtn.addEventListener('click', closeEntryForm);
entryPassToggle.addEventListener('click', togglePassVisibility);
addEntryBtn.addEventListener('click', () => {
  if (entryForm.hidden) openAddForm();
  else closeEntryForm();
});
pushRetryBtn.addEventListener('click', () => {
  if (lastPatches) void savePatches(lastPatches);
});
captureSaveBtn.addEventListener('click', () => {
  const c = pendingCapture;
  if (!c) return;
  // Consommée avant le push : en cas d'échec, le bandeau disparaît mais le
  // « Réessayer » du statut repousse le même patch.
  void dismissCapture().then(() =>
    savePatches([
      {
        op: 'add-login',
        title: c.siteTitle,
        username: c.username,
        password: c.password,
        url: c.url,
      },
    ]),
  );
});
captureIgnoreBtn.addEventListener('click', () => void dismissCapture());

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
 * fichier + mot de passe est utilisable (mode local).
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

// ─── Choix du fichier (mode local, fenêtre dédiée) ───────────────────────────

/** Ouvre le sélecteur via l'`<input type="file">` (fenêtre dédiée uniquement). */
function pickFile(): void {
  if (!IS_WINDOW) {
    // Popup : le sélecteur le refermerait avant la lecture du fichier.
    void openVaultWindow();
    return;
  }
  fileInput.click();
}

/** Lit un fichier `.mpvault` choisi (sélecteur) ou déposé (glisser-déposer). */
async function handleFile(file: File): Promise<void> {
  // Le fichier reste en mémoire de la page, prêt pour « Ouvrir le coffre ».
  try {
    const bytes = new Uint8Array(await file.arrayBuffer());
    pendingB64 = bytesToB64(bytes);
    fileName.textContent = file.name;
  } catch (e) {
    showError((e as Error).message);
  }
}

// ─── Actions ─────────────────────────────────────────────────────────────────

/**
 * Label « dernière synchro » (barre supérieure) : compact `jj/MM hh:mm`,
 * date complète en infobulle — comme la date de dernière synchro de l'app.
 */
function renderSyncLabel(): void {
  syncGroup.classList.remove('error');
  if (!lastSyncAt) {
    syncAt.textContent = '—';
    syncAt.title = t('neverSynced', 'Jamais synchronisé');
    return;
  }
  const d = new Date(lastSyncAt);
  syncAt.textContent = new Intl.DateTimeFormat(undefined, {
    day: '2-digit',
    month: '2-digit',
    hour: '2-digit',
    minute: '2-digit',
    hour12: false,
  }).format(d);
  syncAt.title =
    t('lastSyncTitle', 'Dernière synchro : ') +
    new Intl.DateTimeFormat(undefined, {
      dateStyle: 'short',
      timeStyle: 'short',
      hour12: false,
    }).format(d);
}

/** Affiche le groupe « Synchroniser » uniquement en mode en ligne (déverrouillé). */
function renderSync(): void {
  syncGroup.hidden = !canWrite;
  if (canWrite) renderSyncLabel();
}

/**
 * Synchronisation manuelle : tire le dernier blob serveur et rafraîchit la
 * liste (le background note l'horodatage, renvoyé par `GET_STATE`).
 */
async function syncNow(): Promise<void> {
  if (syncGroup.classList.contains('busy')) return;
  syncGroup.classList.add('busy');
  try {
    const resp = await sendRequest<SyncNowResponse>({ type: 'SYNC_NOW' });
    if (resp?.ok) {
      await refresh(); // liste + label re-rendus (lastSyncAt via GET_STATE)
      return;
    }
    syncGroup.classList.add('error');
    syncAt.textContent = `⚠ ${t('syncFailed', 'Échec de synchro')}`;
    syncAt.title = mapSyncError(resp?.error);
  } catch {
    // Worker injoignable (rechargement de l'extension…) : transitoire.
    syncGroup.classList.add('error');
    syncAt.textContent = `⚠ ${t('syncFailed', 'Échec de synchro')}`;
    syncAt.title = t('errorServerUnreachable', 'Serveur injoignable.');
  } finally {
    syncGroup.classList.remove('busy');
  }
}

async function refresh(): Promise<void> {
  const state = await sendRequest<GetStateResponse>({ type: 'GET_STATE' });
  if (state?.open) {
    const resp = await sendRequest<GetEntriesResponse>({ type: 'GET_ENTRIES' });
    entries = resp?.entries ?? [];
    // Écriture = mode serveur uniquement (le mode fichier local n'a aucune
    // écriture réseau : bouton, crayons et bandeau masqués).
    canWrite = mode === 'online';
    lastSyncAt = state?.lastSyncAt ?? null;
    addEntryBtn.hidden = !canWrite;
    showUnlocked(state.name || t('vaultDefaultName', 'Coffre'));
    renderSync();
    if (canWrite) {
      await loadPendingCapture();
    } else {
      pendingCapture = null;
      renderCaptureBanner();
    }
  } else {
    entries = [];
    resetEditState();
    showLocked();
    syncGroup.hidden = true;
  }
}

/** Ouverture d'un coffre local (fichier + mot de passe maître). */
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
      passwordInput.value = ''; // on ne laisse pas le mot de passe affiché
      await refresh();
    } else {
      showError(mapSyncError(resp?.error));
    }
  } catch (e) {
    showError((e as Error).message);
  } finally {
    openBtn.disabled = false;
    openBtn.textContent = t('openVault', 'Ouvrir le coffre');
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
  if (!file) return;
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

// Bascule de la source du coffre (local / en ligne).
modeLocalBtn.addEventListener('click', () => void setMode('local'));
modeOnlineBtn.addEventListener('click', () => void setMode('online'));

openBtn.addEventListener('click', openVault);
openWindowBtn.addEventListener('click', () => void openVaultWindow());
onlineUnlockBtn.addEventListener('click', onlineUnlock);
// Configuration accessible aussi VERROUILLÉ (en-tête) : changer de serveur,
// d'URL/email ou d'auto-lock ne doit pas exiger un coffre déverrouillé.
headerConfigBtn.addEventListener('click', () => void openConfig());
syncBtn.addEventListener('click', () => void syncNow());
// Serveur non configuré : le message de la vue verrouillée renvoie aussi ici.
onlineConfigBtn.addEventListener('click', () => void openConfig());
configBtn.addEventListener('click', () => void openConfig());
passwordInput.addEventListener('keydown', (e) => {
  if (e.key === 'Enter') void openVault();
});
onlineMasterPassword.addEventListener('keydown', (e) => {
  if (e.key === 'Enter') void onlineUnlock();
});
onlineServerPassword.addEventListener('keydown', (e) => {
  if (e.key === 'Enter') onlineMasterPassword.focus();
});
lockBtn.addEventListener('click', async () => {
  await sendRequest({ type: 'LOCK' });
  entries = [];
  pendingB64 = null;
  resetEditState();
  // Le verrouillage purge le jeton de session, et il n'existe aucune copie
  // persistée : on recharge donc l'état réel et le mot de passe serveur sera
  // redemandé à la prochaine ouverture (seul le mot de passe maître était
  // demandé auparavant, au prix d'un Bearer de 24 h écrit en clair).
  await loadSettings();
  passwordInput.value = '';
  onlineServerPassword.value = '';
  onlineMasterPassword.value = '';
  stopTotpTicker();
  // Dans la fenêtre, on garde le fichier choisi : re-déverrouiller ne demande
  // alors que le mot de passe.
  if (!IS_WINDOW) {
    pendingB64 = null;
    fileInput.value = '';
    fileName.textContent = t('chooseVaultFile', 'Choisir un fichier .mpvault…');
  }
  showLocked();
});
/**
 * Debounce de la recherche (150 ms, comme le rafraîchissement du badge in-page).
 *
 * `renderEntries` jette et reconstruit toutes les lignes : le faire par frappe
 * rendait la saisie saccadée sur un gros coffre, pour un résultat intermédiaire
 * que personne n'a le temps de lire.
 */
let searchTimer: number | null = null;

function renderEntriesSoon(): void {
  if (searchTimer !== null) window.clearTimeout(searchTimer);
  searchTimer = window.setTimeout(() => {
    searchTimer = null;
    renderEntries();
  }, 150);
}

/** Rend immédiatement (effacement de la recherche : action explicite). */
function renderEntriesNow(): void {
  if (searchTimer !== null) {
    window.clearTimeout(searchTimer);
    searchTimer = null;
  }
  renderEntries();
}

searchInput.addEventListener('input', () => {
  updateSearchClear();
  renderEntriesSoon();
});
searchClearBtn.addEventListener('click', () => {
  searchInput.value = '';
  updateSearchClear();
  renderEntriesNow();
  searchInput.focus();
});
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
 * Affiche le bouton « X » d'effacement uniquement si la recherche contient du
 * texte (comme les cases de recherche des navigateurs).
 */
function updateSearchClear(): void {
  searchClearBtn.hidden = searchInput.value.length === 0;
}

/**
 * Applique le réglage à la case d'accès rapide (tête de liste — seule case
 * désormais) et le persiste. Le content script lit `storage.local` et réagit
 * à `storage.onChanged` : l'effet est immédiat sur les pages ouvertes.
 */
function applyAutofillSetting(enabled: boolean): void {
  autofillQuickChk.checked = enabled;
  autofillWarning.hidden = !enabled;
  void browser.storage.local.set({ [AUTOFILL_KEY]: enabled });
}
autofillQuickChk.addEventListener('change', () => applyAutofillSetting(autofillQuickChk.checked));
// Changement depuis une autre vue (fenêtre dédiée, autre popup) : on suit.
browser.storage.onChanged.addListener((changes, area) => {
  if (area !== 'local' || !(AUTOFILL_KEY in changes)) return;
  const enabled = changes[AUTOFILL_KEY]?.newValue === true;
  autofillQuickChk.checked = enabled;
  autofillWarning.hidden = !enabled;
});

// ─── Démarrage ───────────────────────────────────────────────────────────────

// Fenêtre dédiée : le corps occupe toute la largeur (le popup, lui, est
// dimensionné à 380px par le CSS).
document.documentElement.classList.toggle('window-mode', IS_WINDOW);

applyI18n();
// Version du manifeste chargé : visible en bas du popup pour vérifier d'un
// coup d'œil que le bon build tourne (rechargement de l'extension oublié).
$('versionHint').textContent = `v${browser.runtime.getManifest().version}`;
// Bouton icône sans texte visible : libellés accessibles localisés.
generateBtn.setAttribute('aria-label', t('generatePassword', 'Générer un mot de passe'));
configBtn.setAttribute('aria-label', t('openConfig', 'Configuration'));
void (async () => {
  await loadSettings();
  await loadAutofillSetting();
  void renderShortcutHint();
  updateSearchClear();
  await refresh();
})();
