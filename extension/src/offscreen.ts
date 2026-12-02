/**
 * Document offscreen (Chrome MV3) : effacement du presse-papiers.
 *
 * Le service worker ne peut pas écrire dans le presse-papiers (pas de DOM,
 * `navigator.clipboard` exige le focus). Le background crée ce document avec
 * la raison CLIPBOARD, lui envoie `CLEAR_CLIPBOARD`, puis le referme.
 *
 * Un document offscreen n'a accès qu'à `chrome.runtime` (messages, getURL) :
 * tout le reste passe par le background. Firefox n'a pas d'API offscreen —
 * son background est une page d'événements avec DOM, qui efface directement
 * (voir `clearClipboard()` dans `src/background.ts`).
 */

import browser from './browser.js';
import type { ClearClipboardMsg } from './messages.js';

browser.runtime.onMessage.addListener(
  (rawMsg: unknown): Promise<{ ok: boolean }> | undefined => {
    if ((rawMsg as ClearClipboardMsg)?.type !== 'CLEAR_CLIPBOARD') return undefined;
    return navigator.clipboard.writeText('').then(
      () => ({ ok: true }),
      () => ({ ok: false }),
    );
  },
);
