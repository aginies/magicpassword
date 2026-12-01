/**
 * Couche d'adaptation navigateur : l'objet `browser` (API WebExtension,
 * basée sur les Promesses).
 *
 * - Firefox : `browser` est natif — le polyfill le détecte et le renvoie tel
 *   quel.
 * - Chrome : le polyfill enveloppe `chrome.*` (callbacks) en Promesses.
 *
 * Importer ce module (et non `chrome.*` directement) rend le code
 * multi-navigateurs.
 */

import browser from 'webextension-polyfill';

export default browser;
