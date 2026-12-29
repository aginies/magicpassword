/**
 * i18n : accès à `_locales/<langue>/messages.json` via `browser.i18n`.
 *
 * - Français = langue par défaut (`default_locale` du manifeste) ; anglais et
 *   allemand sont des traductions complètes (`_locales/en`, `_locales/de`).
 * - La langue retenue est celle du navigateur (`browser.i18n.getUILanguage()`),
 *   pas celle du coffre : c'est de l'UI d'extension.
 * - Le popup est du HTML statique : il porte des attributs `data-i18n*`
 *   appliqués au chargement par [applyI18n] (seul le manifeste accepte les
 *   substitutions `__MSG_…__`).
 */

import browser from './browser.js';

/**
 * Traduit une clé de `messages.json` (repli : [fallback], puis la clé).
 *
 * [substitutions] alimente les placeholders `$NOM$` du message (voir
 * `placeholders` dans `messages.json`) ; le fallback, lui, doit déjà être
 * interpolé par l'appelant (il sert quand la clé est absente).
 */
export function t(
  key: string,
  fallback?: string,
  substitutions?: string | string[],
): string {
  const msg = browser.i18n.getMessage(key, substitutions);
  return msg || fallback || key;
}

/**
 * Applique les traductions au DOM statique du popup.
 *
 * Attributs reconnus :
 * - `data-i18n` → `textContent` ;
 * - `data-i18n-placeholder` → attribut `placeholder` ;
 * - `data-i18n-title` → attribut `title`.
 *
 * Une clé absente laisse le texte déjà présent dans le HTML (le français sert
 * de repli), donc un `messages.json` incomplet ne casse jamais l'UI.
 */
export function applyI18n(root: ParentNode = document): void {
  for (const el of root.querySelectorAll<HTMLElement>('[data-i18n]')) {
    const msg = browser.i18n.getMessage(el.dataset.i18n as string);
    if (msg) el.textContent = msg;
  }
  for (const el of root.querySelectorAll<HTMLElement>('[data-i18n-placeholder]')) {
    const msg = browser.i18n.getMessage(el.dataset.i18nPlaceholder as string);
    if (msg) el.setAttribute('placeholder', msg);
  }
  for (const el of root.querySelectorAll<HTMLElement>('[data-i18n-title]')) {
    const msg = browser.i18n.getMessage(el.dataset.i18nTitle as string);
    if (msg) el.setAttribute('title', msg);
  }
  // Langue du document = langue réellement servie (accessibilité / lecteurs).
  const lang = (browser.i18n.getUILanguage() || 'fr').split('-')[0];
  document.documentElement.lang = lang;
}
