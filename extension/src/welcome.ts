/**
 * Page d'accueil affichée une fois, à l'installation (`background.ts`).
 *
 * Deux rôles :
 * 1. **Aider à garder l'icône dans la barre d'outils** — aucun navigateur
 *    n'autorise une extension à s'épingler elle-même :
 *    - **Firefox** — c'est le manifeste qui décide (`action.default_area:
 *      "navbar"`) : l'icône y est déjà, la page ne fait que le rappeler.
 *    - **Chrome** (Edge/Brave/Opera) — l'API `chrome.action` n'expose ni
 *      propriété ni méthode d'épinglage ; après installation l'icône va dans
 *      le menu « extensions » (pièce de puzzle) et seul l'utilisateur peut
 *      l'épingler. On lui montre donc les 2 clics à faire.
 * 2. **Configurer l'extension** — la source du coffre (fichier local ou
 *    serveur en ligne), l'auto-lock (1–5 min) et, en ligne, l'URL du serveur
 *    + l'email. Ces réglages non sensibles vivent en `storage.local` ; le
 *    mot de passe serveur n'est JAMAIS pris ici (saisi à la connexion).
 */

import browser from './browser.js';
import { applyI18n } from './i18n.js';
import { sendRequest, type GetSettingsResponse } from './messages.js';
import { isAllowedServerUrl } from './sync/sync_client.js';

/** Vrai sur Firefox (Gecko) — détecté par l'UA, aucun `chrome.*` ne le dit. */
const IS_FIREFOX = /Firefox\/|FxiOS\//.test(navigator.userAgent);

/** Même fenêtre dédiée que le bouton « Ouvrir mon coffre ». */
const WINDOW_PAGE = 'popup.html?view=window';

function show(sectionId: 'chromePin' | 'firefoxPin'): void {
  const section = document.getElementById(sectionId);
  if (section) section.hidden = false;
}

// ─── Configuration (source du coffre + auto-lock + serveur) ────────────────

const sourceLocal = document.getElementById('sourceLocal') as HTMLInputElement | null;
const sourceOnline = document.getElementById('sourceOnline') as HTMLInputElement | null;
const serverConfig = document.getElementById('serverConfig');
const serverUrlInput = document.getElementById('serverUrlInput') as HTMLInputElement | null;
const serverUrlError = document.getElementById('serverUrlError');
const emailInput = document.getElementById('emailInput') as HTMLInputElement | null;
const autoLockSelect = document.getElementById('autoLockSelect') as HTMLSelectElement | null;

/** Source courante du formulaire ('local' par défaut). */
function currentSource(): 'local' | 'online' {
  return sourceOnline?.checked ? 'online' : 'local';
}

/** N'affiche les champs serveur qu'en mode en ligne. */
function applyServerVisibility(): void {
  if (serverConfig) serverConfig.hidden = currentSource() !== 'online';
}

/** Charge les réglages et remplit le formulaire. */
async function loadConfig(): Promise<void> {
  const s = await sendRequest<GetSettingsResponse>({ type: 'GET_SETTINGS' });
  if (!s) return;
  if (sourceLocal) sourceLocal.checked = s.vaultSource !== 'online';
  if (sourceOnline) sourceOnline.checked = s.vaultSource === 'online';
  if (serverUrlInput) serverUrlInput.value = s.serverUrl;
  if (emailInput) emailInput.value = s.email;
  if (autoLockSelect) autoLockSelect.value = String(s.autoLockMinutes);
  applyServerVisibility();
}

// Sauvegarde immédiate (comme le réglage « remplissage auto » du popup) :
// chaque changement est persisté dans `storage.local` via le background.
sourceLocal?.addEventListener('change', () => {
  applyServerVisibility();
  void sendRequest({ type: 'SET_SETTINGS', vaultSource: 'local' });
});
sourceOnline?.addEventListener('change', () => {
  applyServerVisibility();
  void sendRequest({ type: 'SET_SETTINGS', vaultSource: 'online' });
});
serverUrlInput?.addEventListener('change', () => {
  const value = serverUrlInput.value.trim();
  // https obligatoire (http toléré sur localhost) : le mot de passe serveur
  // et le jeton ne doivent jamais transiter en clair. Une URL refusée n'est
  // pas enregistrée ; le hint explique pourquoi.
  const invalid = value !== '' && !isAllowedServerUrl(value);
  if (serverUrlError) serverUrlError.hidden = !invalid;
  if (invalid) return;
  void sendRequest({ type: 'SET_SETTINGS', serverUrl: value });
  // Permission hôte pour CE serveur : le manifeste ne la déclare plus en
  // dur (« Accéder à vos données sur tous les sites »), on la demande ici —
  // au geste de saisie de l'URL, contexte fiable pour permissions.request().
  void requestServerPermission(value);
});

/**
 * Demande la permission hôte optionnelle sur l'origine du serveur saisi.
 *
 * Sans elle, le `fetch` de synchronisation est bloqué par le navigateur (le
 * serveur ne renvoie pas d'en-têtes CORS) — ce qui ressemblait au faux
 * « serveur injoignable ». La permission est demandée par origine
 * (`https://mont-serveur/*`), pas pour « tous les sites ».
 */
async function requestServerPermission(serverUrl: string): Promise<void> {
  if (!serverUrl) return;
  let origin: string;
  try {
    origin = new URL(serverUrl).origin;
  } catch {
    return; // URL invalide déjà signalée par le hint.
  }
  const permission = { origins: [`${origin}/*`] };
  try {
    if (await browser.permissions.contains(permission)) return;
    await browser.permissions.request(permission);
  } catch {
    // request() peut rejeter (politique du navigateur, pas de gesture) :
    // ensureHostPermission() du background re-tentera à la connexion.
  }
}
emailInput?.addEventListener('change', () => {
  void sendRequest({ type: 'SET_SETTINGS', email: emailInput.value });
});
autoLockSelect?.addEventListener('change', () => {
  void sendRequest({ type: 'SET_SETTINGS', autoLockMinutes: Number(autoLockSelect.value) });
});

document.getElementById('openVault')?.addEventListener('click', async () => {
  try {
    await browser.windows.create({
      url: browser.runtime.getURL(WINDOW_PAGE),
      type: 'popup',
      width: 420,
      height: 640,
    });
    window.close();
  } catch {
    // `windows.create` peut être refusé selon le contexte : repli sur un onglet.
    await browser.tabs.create({ url: browser.runtime.getURL(WINDOW_PAGE) });
    window.close();
  }
});

document.getElementById('close')?.addEventListener('click', () => {
  window.close();
});

applyI18n();
// Version du bundle chargé (diagnostic « est-ce le bon build ? »).
const footer = document.querySelector('footer');
if (footer) footer.textContent += ` — v${browser.runtime.getManifest().version}`;
show(IS_FIREFOX ? 'firefoxPin' : 'chromePin');
void loadConfig();
