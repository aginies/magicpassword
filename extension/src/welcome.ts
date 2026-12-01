/**
 * Page d'accueil affichée une fois, à l'installation (`background.ts`).
 *
 * Son seul rôle : aider l'utilisateur à garder l'icône dans la barre d'outils.
 * Aucun navigateur n'autorise une extension à s'épingler elle-même :
 *
 * - **Firefox** — c'est le manifeste qui décide (`action.default_area:
 *   "navbar"`) : l'icône y est déjà, la page ne fait que le rappeler.
 * - **Chrome** (Edge/Brave/Opera) — l'API `chrome.action` n'expose ni
 *   propriété ni méthode d'épinglage ; après installation l'icône va dans le
 *   menu « extensions » (pièce de puzzle) et seul l'utilisateur peut l'épingler.
 *   On lui montre donc les 2 clics à faire.
 *
 * Seule l'icône peut être « épinglée par défaut » via une politique d'entreprise
 * (`ExtensionSettings` → `toolbar_pin`), ce qui ne s'applique qu'à un parc géré.
 */

import browser from './browser.js';
import { applyI18n } from './i18n.js';

/** Vrai sur Firefox (Gecko) — détecté par l'UA, aucun `chrome.*` ne le dit. */
const IS_FIREFOX = /Firefox\/|FxiOS\//.test(navigator.userAgent);

/** Même fenêtre dédiée que le bouton « Choisir un fichier » du popup. */
const WINDOW_PAGE = 'popup.html?view=window';

function show(sectionId: 'chromePin' | 'firefoxPin'): void {
  const section = document.getElementById(sectionId);
  if (section) section.hidden = false;
}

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
show(IS_FIREFOX ? 'firefoxPin' : 'chromePin');
