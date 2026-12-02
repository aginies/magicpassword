/**
 * Test DOM du popup / fenêtre d'ouverture : exécute le VRAI bundle de
 * `src/popup.ts` dans un DOM (linkedom) construit depuis le VRAI `popup.html`,
 * avec des stubs d'API d'extension.
 *
 * Ce qui est couvert :
 * - le tableau des codes 2FA (rendu, code courant, compte à rebours,
 *   clic → copie) ;
 * - la liste d'entrées : icône de type, étoile favori, chemin de groupe ;
 * - le générateur de mot de passe (copie presse-papiers) ;
 * - le glisser-déposer du fichier `.mpvault` (mode fenêtre).
 *
 * Limite assumée : linkedom n'est pas un navigateur (pas de CSS, événements
 * simplifiés). Ce test couvre la logique DOM, pas le rendu.
 *
 * Usage : npx tsx test/popup_dom.test.ts
 */

import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';
import { parseHTML } from 'linkedom';

import type { KdbxEntry } from '../src/kdbx/parser.js';
import { parseOtp, totpCodeAt } from '../src/totp.js';

/** Même regroupement par trois chiffres que le popup (`src/popup.ts`). */
const groupCode = (code: string): string => code.replace(/(\d{3})(?=\d)/g, '$1 ');

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');

let failures = 0;
function check(name: string, ok: boolean, detail = ''): void {
  if (ok) console.log(`  ✓ ${name}`);
  else {
    console.error(`  ✗ ${name}${detail ? ` — ${detail}` : ''}`);
    failures++;
  }
}

/** Le vrai `popup.html`, sans la balise `<script>` (le bundle passe par vm). */
const POPUP_HTML = readFileSync(join(ROOT, 'popup.html'), 'utf8').replace(
  /<script\b[^>]*>[\s\S]*?<\/script>/g,
  '',
);

/** Secret de test de la RFC 6238 (SHA1, 6 chiffres, 30 s). */
const OTP_SECRET = 'JBSWY3DPEHPK3PXP';

const ENTRY_WEB: KdbxEntry = {
  title: 'Banque',
  username: 'moi@example.com',
  password: 's3cr3t!',
  url: 'https://banque.fr/login',
  notes: '',
  tags: '',
  groupPath: 'Sites web/Banque',
  favorite: true,
  entryType: 'web',
  otp: `otpauth://totp/Banque:moi@example.com?secret=${OTP_SECRET}&digits=6&period=30`,
};

const ENTRY_PLAIN: KdbxEntry = {
  title: 'GitHub',
  username: 'moi@github.com',
  password: 'gh-t0ken',
  url: 'https://github.com',
  notes: '',
  tags: 'dev',
  groupPath: '',
  favorite: false,
  entryType: '',
  otp: '',
};

/**
 * Stub d'API asynchrone compatible avec le polyfill (qui peut passer un
 * callback) et avec l'usage direct en Promesses.
 */
function asyncStub<T>(fn: (...args: unknown[]) => T) {
  return (...args: unknown[]): Promise<T> | undefined => {
    const maybeCb = args[args.length - 1];
    const cb = typeof maybeCb === 'function' ? (args.pop() as () => void) : null;
    const result = fn(...args);
    if (cb) {
      (cb as unknown as (v: T) => void)(result);
      return undefined;
    }
    return Promise.resolve(result);
  };
}

interface Env {
  window: any;
  document: any;
  /** Textes écrits dans le presse-papiers simulé. */
  clipboard: string[];
  /** Contenu de `storage.local` simulé (assertable après exécution). */
  storage: Record<string, unknown>;
  run(): void;
}

/**
 * Construit un contexte d'exécution « popup » pour un cas donné.
 *
 * @param opts.view `window` (`?view=window`, fenêtre dédiée) ou `popup`.
 * @param opts.open état du coffre côté background (`GET_STATE`).
 */
function makeEnv(opts: {
  view: 'window' | 'popup';
  entries: KdbxEntry[];
  open: boolean;
}): Env {
  const { window, document } = parseHTML(POPUP_HTML);
  const clipboard: string[] = [];
  const storage: Record<string, unknown> = {};
  const noop = () => {};

  const api = {
    runtime: {
      id: 'test',
      sendMessage: asyncStub((msgRaw: unknown) => {
        const msg = msgRaw as { type: string };
        switch (msg.type) {
          case 'GET_STATE':
            return { open: opts.open, name: 'Test', count: opts.entries.length };
          case 'GET_ENTRIES':
            return { entries: opts.entries };
          case 'LOCK':
            return { ok: true };
          default:
            return { ok: false, error: 'unknown message' };
        }
      }),
      getURL: (p: string) => `chrome-extension://test/${p}`,
    },
    storage: {
      local: {
        get: asyncStub((keys?: unknown) => {
          // `get()` = tout, `get('k')` / `get(['a','b'])` = les clés demandées.
          if (keys == null) return { ...storage };
          if (Array.isArray(keys)) {
            const out: Record<string, unknown> = {};
            for (const k of keys as string[]) if (k in storage) out[k] = storage[k];
            return out;
          }
          return typeof keys === 'string' && keys in storage
            ? { [keys]: storage[keys] }
            : {};
        }),
        set: asyncStub((obj: unknown) => {
          Object.assign(storage, obj as Record<string, unknown>);
        }),
        remove: asyncStub((key: unknown) => {
          if (typeof key === 'string') delete storage[key];
          else if (Array.isArray(key)) for (const k of key as string[]) delete storage[k];
        }),
      },
      onChanged: { addListener: noop },
    },
    windows: { create: asyncStub(() => undefined) },
    commands: { getAll: asyncStub(() => []) },
    i18n: {
      getMessage: () => '',
      getUILanguage: () => 'fr-FR',
    },
  };

  // Les timers sont `unref` : le ticker 2FA (1 s) et les retours visuels
  // (1,2 s) ne doivent pas empêcher le processus de test de se terminer.
  const keepAlive = <T extends { unref?: () => void }>(handle: T): T => {
    handle.unref?.();
    return handle;
  };
  const windowStub = {
    setTimeout: (fn: () => void, ms: number) => keepAlive(setTimeout(fn, ms)),
    clearTimeout: (h: number) => clearTimeout(h),
    setInterval: (fn: () => void, ms: number) => keepAlive(setInterval(fn, ms)),
    clearInterval: (h: number) => clearInterval(h),
    innerWidth: 1024,
    innerHeight: 768,
    addEventListener: window.addEventListener.bind(window),
    removeEventListener: window.removeEventListener.bind(window),
    close: noop,
    location: { search: opts.view === 'window' ? '?view=window' : '' },
  };

  return {
    window,
    document,
    clipboard,
    storage,
    run(): void {
      const sandbox: Record<string, unknown> = {
        window: windowStub,
        self: windowStub,
        document,
        browser: api,
        // Le polyfill exige `chrome.runtime.id` pour se charger, puis utilise
        // `browser` tel quel (chemin Firefox) : aucune enveloppe callback.
        chrome: { runtime: { id: 'test' } },
        location: windowStub.location,
        navigator: {
          userAgent: 'node',
          clipboard: {
            writeText: (s: string) => {
              clipboard.push(s);
              return Promise.resolve();
            },
          },
        },
        // `URLSearchParams` / `URL` : APIs web absentes d'un contexte vm vierge.
        URL,
        URLSearchParams,
        btoa,
        atob,
        // Le générateur utilise `crypto.getRandomValues` (Web Crypto).
        crypto: globalThis.crypto,
        Event: window.Event,
        setTimeout: (fn: () => void, ms: number) => keepAlive(setTimeout(fn, ms)),
        clearTimeout: (h: number) => clearTimeout(h),
        setInterval: (fn: () => void, ms: number) => keepAlive(setInterval(fn, ms)),
        clearInterval: (h: number) => clearInterval(h),
        console,
      };
      sandbox.globalThis = sandbox;
      vm.createContext(sandbox);
      vm.runInContext(POPUP_BUNDLE, sandbox, { filename: 'popup.js' });
    },
  };
}

/** Laisse les Promesses du script se résoudre. */
const tick = (): Promise<void> => new Promise((r) => setTimeout(r, 50));

let POPUP_BUNDLE = '';

async function bundlePopup(): Promise<string> {
  const result = await esbuild.build({
    stdin: {
      contents: `import './src/popup.js';`,
      resolveDir: ROOT,
      loader: 'ts',
      sourcefile: 'popup-test-entry.ts',
    },
    bundle: true,
    format: 'iife',
    target: 'es2022',
    platform: 'browser',
    write: false,
    logLevel: 'silent',
  });
  return result.outputFiles[0].text;
}

async function main(): Promise<void> {
  POPUP_BUNDLE = await bundlePopup();

  // ── 1. Déverrouillé : tableau des codes 2FA ────────────────────────────
  console.log('codes 2FA :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const section = env.document.getElementById('totpSection');
    check('section visible (une entrée porte un TOTP)', section.hidden === false);
    const rows = env.document.querySelectorAll('#totpList .totp');
    check('une ligne par entrée TOTP', rows.length === 1, `rows=${rows.length}`);
    check('titre de la ligne', /Banque/.test(rows[0]?.textContent ?? ''));

    // Code courant : recalculé ici avec le même module (vérification croisée
    // du rendu, pas de la crypto).
    const config = parseOtp(ENTRY_WEB.otp);
    const now = Math.floor(Date.now() / 1000);
    const code = totpCodeAt(config!, now);
    const codeText = rows[0]?.querySelector('.code')?.textContent ?? '';
    // Le code est groupé par trois chiffres (« 704 502 ») pour la lecture.
    check('code courant affiché', codeText.includes(groupCode(code)), `code=${code} affiché=${codeText}`);
    check('compte à rebours affiché', /\d+ s/.test(codeText), codeText);

    // Clic sur la ligne → copie du code.
    rows[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('clic → code copié', env.clipboard[0] === code, `clipboard=${env.clipboard[0]}`);
  }

  // ── 2. Déverrouillé : liste d'entrées (type, favori, groupe) ───────────
  console.log('liste d’entrées :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const items = env.document.querySelectorAll('#entryList .entry');
    check('deux entrées', items.length === 2, `items=${items.length}`);
    // ENTRY_WEB : icône web, étoile favori, chemin de groupe.
    check('icône de type 🌐', items[0]?.querySelector('.type')?.textContent === '🌐');
    check('étoile favori', (items[0]?.querySelector('.fav')?.textContent ?? '').includes('★'));
    check('chemin de groupe', items[0]?.querySelector('.group')?.textContent === 'Sites web/Banque');
    // ENTRY_PLAIN : ni étoile ni groupe.
    check('pas d’étoile si non favori', items[1]?.querySelector('.fav') === null);
    check('pas de groupe si vide', items[1]?.querySelector('.group') === null);
  }

  // ── 3. Déverrouillé : générateur de mot de passe ───────────────────────
  console.log('générateur :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB], open: true });
    env.run();
    await tick();
    const btn = env.document.getElementById('generateBtn');
    check('bouton présent', !!btn);
    btn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'mot de passe de 20 caractères copié',
      env.clipboard.length === 1 && env.clipboard[0].length === 20,
      `len=${env.clipboard[0]?.length}`,
    );
    check('retour visuel « ✓ Copié »', btn.textContent === '✓ Copié', btn.textContent);
  }

  // ── 4. Fenêtre verrouillée : glisser-déposer du fichier ────────────────
  console.log('glisser-déposer (mode fenêtre) :');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false });
    env.run();
    await tick();
    check('vue verrouillée affichée', env.document.getElementById('lockedView').hidden === false);
    check('indice de dépôt présent', env.document.querySelector('.drop-hint') !== null);

    // Survol : surbrillance du bloc fichier.
    const over = new env.window.Event('dragover', { bubbles: true, cancelable: true });
    env.document.dispatchEvent(over);
    check('surbrillance pendant le survol', env.document.body.classList.contains('dragover'));

    // Dépôt du fichier.
    const file = {
      name: 'coffre.mpvault',
      arrayBuffer: async () => new Uint8Array([1, 2, 3]).buffer,
    };
    const drop = new env.window.Event('drop', { bubbles: true, cancelable: true });
    drop.dataTransfer = { files: [file] };
    env.document.dispatchEvent(drop);
    await tick();
    check(
      'nom du fichier affiché',
      env.document.getElementById('fileName').textContent === 'coffre.mpvault',
      env.document.getElementById('fileName').textContent,
    );
    check('surbrillance retirée', !env.document.body.classList.contains('dragover'));
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ popup : comportement DOM OK');
}

void main();
