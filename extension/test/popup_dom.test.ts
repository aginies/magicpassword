/**
 * Test DOM du popup / fenêtre d'ouverture : exécute le VRAI bundle de
 * `src/popup.ts` dans un DOM (linkedom) construit depuis le VRAI `popup.html`,
 * avec des stubs d'API d'extension.
 *
 * Ce qui est couvert :
 * - le code 2FA dans l'entrée (rendu, code courant, compte à rebours,
 *   clic → copie) ;
 * - la section Favoris repliée en haut ;
 * - la liste d'entrées : icône de type, étoile favori, chemin de groupe,
 *   boutons de copie en icône ;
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
  /** Messages envoyés au background (assertable : CLIPBOARD_COPIED…). */
  sent: Array<{ type: string }>;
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
  /** Contenu initial de `storage.local` (migration, coffre mémorisé…). */
  storage?: Record<string, unknown>;
}): Env {
  const { window, document } = parseHTML(POPUP_HTML);
  const clipboard: string[] = [];
  const storage: Record<string, unknown> = { ...(opts.storage ?? {}) };
  const sent: Array<{ type: string }> = [];
  const noop = () => {};
  // État du coffre côté background : OPEN_VAULT le fait passer à ouvert.
  let open = opts.open;

  const api = {
    runtime: {
      id: 'test',
      sendMessage: asyncStub((msgRaw: unknown) => {
        const msg = msgRaw as { type: string };
        sent.push(msg);
        switch (msg.type) {
          case 'GET_STATE':
            return { open, name: 'Test', count: opts.entries.length };
          case 'GET_ENTRIES':
            return { entries: opts.entries };
          case 'OPEN_VAULT':
            open = true;
            return { ok: true, name: 'Test', count: opts.entries.length };
          case 'LOCK':
            open = false;
            return { ok: true };
          case 'CLIPBOARD_COPIED':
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
    sent,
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

  // ── 1. Déverrouillé : code 2FA dans l'entrée ────────────────────────────
  console.log('codes 2FA (dans l’entrée) :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    // Le code 2FA n'est plus dans un tableau en tête : il vit dans l'entrée
    // qui le porte (ENTRY_WEB). ENTRY_PLAIN n'en a pas.
    const codes = env.document.querySelectorAll('#entryList .entry .totp-code');
    check('un code 2FA par entrée qui en porte un', codes.length === 1, `codes=${codes.length}`);
    // Le code vit sur une ligne dédiée : dernier enfant de l'entrée, après
    // la ligne principale (infos + boutons) — jamais coincé/tronqué.
    const codeLi = codes[0]?.parentElement;
    check(
      'code sur une ligne dédiée sous les infos',
      codeLi?.classList.contains('entry') === true &&
        codeLi?.firstElementChild?.classList.contains('entry-main') === true &&
        codeLi?.lastElementChild === codes[0],
    );
    check(
      'le code est dans l’entrée « Banque »',
      /Banque/.test(codes[0]?.parentElement?.textContent ?? ''),
    );

    // Code courant : recalculé ici avec le même module (vérification croisée
    // du rendu, pas de la crypto).
    const config = parseOtp(ENTRY_WEB.otp);
    const now = Math.floor(Date.now() / 1000);
    const code = totpCodeAt(config!, now);
    const codeText = codes[0]?.textContent ?? '';
    // Le code est groupé par trois chiffres (« 704 502 ») pour la lecture.
    check('code courant affiché', codeText.includes(groupCode(code)), `code=${code} affiché=${codeText}`);
    check('compte à rebours affiché', /\d+ s/.test(codeText), codeText);

    // Clic sur le code → copie.
    codes[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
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

  // ── 2b. Déverrouillé : section Favoris (repliée en haut) ────────────────
  console.log('section Favoris :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const section = env.document.getElementById('favSection');
    check('section visible (une entrée est favorite)', section.hidden === false);
    check('repliée par défaut', section.open === false);
    const favs = env.document.querySelectorAll('#favList .entry');
    // Fond distinct des entrées classiques : la règle CSS existe (linkedom
    // ne calcule pas les styles, on vérifie la feuille).
    check(
      'fond dédié aux favoris dépliés',
      /\.fav-section \.entry \{ background: #2b2a20; \}/.test(POPUP_HTML),
    );
    check('un favori listé (ENTRY_WEB)', favs.length === 1, `favs=${favs.length}`);
    check('le favori est « Banque »', /Banque/.test(favs[0]?.textContent ?? ''));

    // Aucun favori → section masquée.
    const env2 = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true });
    env2.run();
    await tick();
    check('masquée sans favori', env2.document.getElementById('favSection').hidden === true);
  }

  // ── 3. Déverrouillé : générateur de mot de passe ───────────────────────
  console.log('générateur :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB], open: true });
    env.run();
    await tick();
    const btn = env.document.getElementById('generateBtn');
    check('bouton présent', !!btn);
    check(
      'icône à gauche de la case « Remplissage auto »',
      btn.closest('.vault-name') !== null &&
        btn.nextElementSibling?.classList.contains('autofill-quick') === true,
    );
    btn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'mot de passe de 20 caractères copié',
      env.clipboard.length === 1 && env.clipboard[0].length === 20,
      `len=${env.clipboard[0]?.length}`,
    );
    check(
      'retour visuel « ✓ Copié » (fond vert + infobulle)',
      btn.classList.contains('copied') && btn.title === '✓ Copié',
      btn.title,
    );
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

  // ── 5. Mémorisation : copie du fichier, JAMAIS le mot de passe ─────────
  console.log('mémorisation (fenêtre) :');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false });
    env.run();
    await tick();

    // Dépôt du fichier, saisie du mot de passe, case « Mémoriser » cochée.
    const file = {
      name: 'coffre.mpvault',
      arrayBuffer: async () => new Uint8Array([1, 2, 3]).buffer,
    };
    const drop = new env.window.Event('drop', { bubbles: true, cancelable: true });
    drop.dataTransfer = { files: [file] };
    env.document.dispatchEvent(drop);
    await tick();
    env.document.getElementById('passwordInput').value = 'mot-de-passe-maître';
    env.document.getElementById('rememberChk').checked = true;
    env.document.getElementById('openBtn').dispatchEvent(new env.window.Event('click'));
    await tick();

    const v = env.storage.rememberedVault as
      | { name?: string; bytesB64?: string; password?: string }
      | undefined;
    check('copie du fichier mémorisée', !!v?.bytesB64, JSON.stringify(v));
    check(
      'mot de passe JAMAIS persisté',
      !!v && !('password' in v) && !JSON.stringify(env.storage).includes('mot-de-passe-maître'),
      JSON.stringify(env.storage),
    );
    check('champ mot de passe vidé après ouverture', env.document.getElementById('passwordInput').value === '');
  }

  // ── 6. Migration : un mot de passe persisté par ≤ 0.6 est effacé ────────
  console.log('migration de la mémorisation :');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: false,
      storage: {
        rememberedVault: { name: 'v', password: 'secret-clair', bytesB64: 'AAEC' },
      },
    });
    env.run();
    await tick();
    const v = env.storage.rememberedVault as { password?: string; bytesB64?: string };
    check('mot de passe hérité effacé', !!v && !('password' in v), JSON.stringify(v));
    check('copie du fichier conservée', v?.bytesB64 === 'AAEC');
    check('déverrouillage mémorisé proposé', env.document.getElementById('rememberedBox').hidden === false);
    // Sans mot de passe saisi, pas d'ouverture.
    env.document.getElementById('unlockBtn').dispatchEvent(new env.window.Event('click'));
    await tick();
    check(
      'déverrouillage sans mot de passe → erreur',
      env.document.getElementById('error').hidden === false,
    );
    check(
      'aucun OPEN_VAULT sans mot de passe',
      !env.sent.some((m) => m.type === 'OPEN_VAULT'),
    );
  }
  {
    // Mot de passe seul (quota, ≤ 0.6) : rien à conserver, entrée supprimée.
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: false,
      storage: { rememberedVault: { name: 'v', password: 'secret-clair' } },
    });
    env.run();
    await tick();
    check('mémorisation sans fichier supprimée', !('rememberedVault' in env.storage));
  }

  // ── 7. Copie d'un secret → effacement différé programmé ────────────────
  console.log('presse-papiers :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const copyBtns = env.document.querySelectorAll('#entryList .copy-btn');
    // Boutons : [utilisateur, mot de passe]. L'utilisateur n'est pas un secret.
    copyBtns[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'copie de l’identifiant → pas d’effacement programmé',
      !env.sent.some((m) => m.type === 'CLIPBOARD_COPIED'),
    );
    copyBtns[1].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'copie du mot de passe → CLIPBOARD_COPIED envoyé',
      env.sent.some((m) => m.type === 'CLIPBOARD_COPIED'),
      JSON.stringify(env.sent),
    );
  }

  // ── 8. Case « remplissage auto » en tête de liste (accès rapide) ───────
  console.log('remplissage auto (accès rapide) :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const quick = env.document.getElementById('autofillQuickChk');
    const settings = env.document.getElementById('autofillChk');
    check('case rapide présente à côté du nom du coffre', !!quick && quick.closest('.vault-name') !== null);
    check('désactivée par défaut', quick.checked === false && settings.checked === false);

    // Cocher la case rapide → réglage persisté + case des réglages synchronisée.
    quick.checked = true;
    quick.dispatchEvent(new env.window.Event('change', { bubbles: true }));
    await tick();
    check('cocher → autofillOnLoad = true', env.storage.autofillOnLoad === true, JSON.stringify(env.storage.autofillOnLoad));
    check('case des réglages synchronisée', settings.checked === true);
    check('avertissement affiché', env.document.getElementById('autofillWarning').hidden === false);

    // Décocher depuis la case des réglages → la case rapide suit.
    settings.checked = false;
    settings.dispatchEvent(new env.window.Event('change', { bubbles: true }));
    await tick();
    check('décocher → autofillOnLoad = false', env.storage.autofillOnLoad === false);
    check('case rapide synchronisée', quick.checked === false);
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ popup : comportement DOM OK');
}

void main();
