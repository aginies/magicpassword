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
 *     · déverrouiller en un clic si le coffre est mémorisé (aucun sélecteur) ;
 *     · sinon proposer un bouton qui ouvre la fenêtre ci-dessous ;
 *     · afficher les entrées une fois le coffre ouvert.
 * - **fenêtre dédiée** (`popup.html?view=window`, `browser.windows.create`) —
 *   une page ordinaire : le formulaire fichier + mot de passe y fonctionne, et
 *   la liste des entrées s'y affiche après ouverture.
 *
 * Le travail crypto est délégué au background ; ce document n'est qu'une vue.
 *
 * Mémorisation (optionnelle, désactivée par défaut) : si l'utilisateur coche
 * « Mémoriser », une COPIE du fichier (chiffré) + le mot de passe sont conservés
 * dans `chrome.storage.local` → au prochain ouverture, un clic rouvre sans
 * ressaisir. « Actualiser » re-choisit le fichier pour rafraîchir la copie ;
 * « Oublier » efface tout.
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
const refreshBtn = $('refreshBtn');
const forgetBtnLocked = $('forgetBtnLocked');
const openWindowBox = $('openWindowBox');
const openWindowBtn = $('openWindowBtn') as HTMLButtonElement;
const firstOpenBox = $('firstOpenBox');
const errorBox = $('error');
const vaultName = $('vaultName');
const searchInput = $('searchInput') as HTMLInputElement;
const entryList = $('entryList');
const generateBtn = $('generateBtn') as HTMLButtonElement;
const totpSection = $('totpSection');
const totpList = $('totpList');
const autofillChk = $('autofillChk') as HTMLInputElement;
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

/** Coffre mémorisé dans `chrome.storage.local`. */
type RememberedVault = {
  name: string;
  password: string;
  /** Copie du fichier chiffré (base64) pour le déverrouillage en un clic. */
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

  entryList.innerHTML = '';
  for (const entry of filtered) {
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

    const copyUser = makeCopyBtn(entry.username, t('copyUsername', 'Utilisateur'));
    const copyPass = makeCopyBtn(entry.password, t('copyPassword', 'Mot de passe'));

    li.append(icon, info, copyUser, copyPass);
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
}

// ─── Tableau des codes 2FA ───────────────────────────────────────────────────

/** Lignes du tableau 2FA : entrée + élément code (mis à jour par le ticker). */
let totpRows: Array<{ entry: KdbxEntry; codeEl: HTMLElement }> = [];
let totpTimer: number | null = null;

/** Code groupé par trois chiffres : `123 456` se lit plus vite que `123456`. */
function groupCode(code: string): string {
  return code.replace(/(\d{3})(?=\d)/g, '$1 ');
}

/**
 * Construit le tableau des codes 2FA : une ligne par entrée portant un secret
 * TOTP, code courant + compte à rebours. Le clic sur une ligne copie le code.
 */
function renderTotpSection(): void {
  totpRows = [];
  totpList.innerHTML = '';
  for (const entry of entries) {
    if (!otpFromEntry(entry)) continue;
    const li = document.createElement('li');
    li.className = 'totp';
    li.title = t('totpCopy', 'Copier le code');
    const info = document.createElement('div');
    info.className = 'info';
    const title = document.createElement('div');
    title.className = 'title';
    title.textContent = entry.title || t('untitledEntry', '(sans titre)');
    info.appendChild(title);
    const codeEl = document.createElement('div');
    codeEl.className = 'code';
    li.append(info, codeEl);
    li.addEventListener('click', () => void copyTotpCode(entry, codeEl));
    totpList.appendChild(li);
    totpRows.push({ entry, codeEl });
  }
  totpSection.hidden = totpRows.length === 0;
  paintTotpCodes();
}

/** Réécrit les codes + comptes à rebours (une passe, sans reconstruire le DOM). */
function paintTotpCodes(): void {
  const now = Math.floor(Date.now() / 1000);
  for (const row of totpRows) {
    const config = otpFromEntry(row.entry);
    if (!config) continue;
    row.codeEl.textContent = `${groupCode(totpCodeAt(config, now))} · ${totpSecondsLeft(config, now)} s`;
  }
}

/**
 * Démarre le rafraîchissement des codes (1 s). Le popup meurt avec la page
 * (perte de focus) : pas de nettoyage à prévoir, le timer meurt avec lui.
 */
function startTotpTicker(): void {
  stopTotpTicker();
  if (totpRows.length === 0) return;
  totpTimer = window.setInterval(paintTotpCodes, 1000);
}

function stopTotpTicker(): void {
  if (totpTimer !== null) {
    window.clearInterval(totpTimer);
    totpTimer = null;
  }
}

/** Copie le code courant de l'entrée (retour visuel sur la ligne). */
async function copyTotpCode(entry: KdbxEntry, codeEl: HTMLElement): Promise<void> {
  const config = otpFromEntry(entry);
  if (!config) return;
  const code = totpCodeAt(config, Math.floor(Date.now() / 1000));
  const ok = await copyToClipboard(code);
  const original = codeEl.textContent;
  codeEl.textContent = ok ? t('copied', '✓ Copié') : t('copyFailed', 'Erreur');
  codeEl.classList.toggle('copied', ok);
  setTimeout(() => {
    codeEl.textContent = original;
    codeEl.classList.remove('copied');
  }, 1200);
}

/**
 * Copie dans le presse-papiers. `navigator.clipboard` peut être bloqué
 * (contexte non sécurisé, permissions) : on retombe sur un textarea
 * temporaire + `execCommand('copy')`.
 */
async function copyToClipboard(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    try {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.style.cssText = 'position:fixed;opacity:0;pointer-events:none';
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand('copy');
      document.body.removeChild(ta);
      return ok;
    } catch {
      return false;
    }
  }
}

function makeCopyBtn(value: string, label: string): HTMLButtonElement {
  const btn = document.createElement('button');
  btn.className = 'copy-btn';
  btn.textContent = label;
  btn.addEventListener('click', async () => {
    const ok = await copyToClipboard(value);
    const original = btn.textContent;
    btn.textContent = ok ? t('copied', '✓ Copié') : t('copyFailed', 'Erreur');
    btn.classList.toggle('copied', ok);
    setTimeout(() => {
      btn.textContent = original;
      btn.classList.remove('copied');
    }, 1200);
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

  if (remembered) {
    if (canAutoUnlock) {
      rememberedName.textContent = remembered.name;
      rememberedMeta.textContent = remembered.savedAt
        ? new Date(remembered.savedAt).toLocaleString()
        : '';
    } else {
      // Copie du fichier absente (quota) : on pré-remplit le mot de passe
      // (masqué) dans la fenêtre, l'utilisateur re-sélectionne le fichier.
      passwordInput.value = remembered.password;
    }
  }
}

function showUnlocked(name: string): void {
  lockedView.hidden = true;
  unlockedView.hidden = false;
  lockBtn.hidden = false;
  forgetBtn.hidden = !remembered; // « Oublier » seulement si le coffre est mémorisé
  vaultName.textContent = `${name} (${entries.length})`;
  renderEntries();
  renderTotpSection();
  startTotpTicker();
}

// ─── Mémorisation (chrome.storage.local) ─────────────────────────────────────

async function loadRemembered(): Promise<RememberedVault | null> {
  try {
    const { rememberedVault } = await browser.storage.local.get(STORAGE_KEY);
    return (rememberedVault as RememberedVault) ?? null;
  } catch {
    return null;
  }
}

/**
 * Stocke la mémorisation. Si le coffre est trop grand pour la copie (quota),
 * on ne garde que le mot de passe. Renvoie `true` si la copie du fichier est
 * bien stockée.
 */
async function saveRemembered(v: RememberedVault): Promise<boolean> {
  try {
    await browser.storage.local.set({ [STORAGE_KEY]: v });
    return true;
  } catch {
    if (v.bytesB64) {
      try {
        await browser.storage.local.set({
          [STORAGE_KEY]: { name: v.name, password: v.password },
        });
      } catch {
        /* échec total : rien stocké */
      }
    }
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
  try {
    const stored = await browser.storage.local.get(AUTOFILL_KEY);
    autofillChk.checked = stored[AUTOFILL_KEY] === true;
  } catch {
    autofillChk.checked = false;
  }
  autofillWarning.hidden = !autofillChk.checked;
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
      width: 400,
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
        password: remembered.password,
        bytesB64: b64,
        savedAt: Date.now(),
      };
      const stored = await saveRemembered(v);
      remembered = stored ? v : { name: v.name, password: v.password };
      await openWithBytes(b64, v.password);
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
        const v: RememberedVault = {
          name: pendingName ?? '',
          password,
          bytesB64: pendingB64,
          savedAt: Date.now(),
        };
        const stored = await saveRemembered(v);
        remembered = stored ? v : { name: v.name, password: v.password };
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

/** Déverrouillage en un clic à partir de la copie stockée du fichier. */
async function unlockRemembered(): Promise<void> {
  if (!remembered?.bytesB64) {
    showLocked();
    return;
  }
  clearError();
  unlockBtn.disabled = true;
  const original = unlockBtn.textContent;
  unlockBtn.textContent = t('openingVault', 'Ouverture…');
  try {
    await openWithBytes(remembered.bytesB64, remembered.password);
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

/** Efface la mémorisation (fichier + mot de passe) et repasse en saisie manuelle. */
async function forgetVault(): Promise<void> {
  await clearRemembered();
  remembered = null;
  pendingB64 = null;
  pendingName = null;
  refreshingFile = false;
  fileName.textContent = t('chooseVaultFile', 'Choisir un fichier .mpvault…');
  fileInput.value = '';
  passwordInput.value = '';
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
lockBtn.addEventListener('click', async () => {
  await sendRequest({ type: 'LOCK' });
  entries = [];
  refreshingFile = false;
  passwordInput.value = '';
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
  // copié, jamais stocké ni transmis.
  const pw = generatePassword();
  const ok = await copyToClipboard(pw);
  const original = generateBtn.textContent;
  generateBtn.textContent = ok ? t('copied', '✓ Copié') : t('copyFailed', 'Erreur');
  generateBtn.classList.toggle('copied', ok);
  setTimeout(() => {
    generateBtn.textContent = original;
    generateBtn.classList.remove('copied');
  }, 1200);
});
autofillChk.addEventListener('change', () => {
  autofillWarning.hidden = !autofillChk.checked;
  void browser.storage.local.set({ [AUTOFILL_KEY]: autofillChk.checked });
});

// ─── Démarrage ───────────────────────────────────────────────────────────────

// Fenêtre dédiée : le corps occupe toute la largeur (le popup, lui, est
// dimensionné à 380px par le CSS).
document.documentElement.classList.toggle('window-mode', IS_WINDOW);

applyI18n();
void (async () => {
  remembered = await loadRemembered();
  await loadAutofillSetting();
  void renderShortcutHint();
  await refresh();
})();
