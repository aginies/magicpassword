/**
 * Test DOM du popup / fenêtre d'ouverture : exécute le VRAI bundle de
 * `src/popup.ts` dans un DOM (linkedom) construit depuis le VRAI `popup.html`,
 * avec des stubs d'API d'extension.
 *
 * Ce qui est couvert :
 * - le code 2FA dans l'entrée (rendu, code courant, compte à rebours,
 *   clic → copie) ;
 * - la section Favoris repliée en haut ;
 * - la liste d'entrées : icône de type, étoile favori (pas de chemin de groupe),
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
  /** URLs passées à `windows.create` (assertable : page de configuration). */
  windowsCreated: string[];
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
  /** Contenu initial de `storage.local` (réglages…). */
  storage?: Record<string, unknown>;
  /** Réglages renvoyés par `GET_SETTINGS` (source, serveur, jeton). */
  vaultSource?: 'local' | 'online';
  serverUrl?: string;
  email?: string;
  hasToken?: boolean;
  /** `SYNC_UNLOCK` renvoie une erreur 'auth' (jeton expiré/révoqué). */
  syncAuthFails?: boolean;
}): Env {
  const { window, document } = parseHTML(POPUP_HTML);
  const clipboard: string[] = [];
  const storage: Record<string, unknown> = { ...(opts.storage ?? {}) };
  const sent: Array<{ type: string }> = [];
  const windowsCreated: string[] = [];
  const noop = () => {};
  // État du coffre côté background : OPEN_VAULT le fait passer à ouvert.
  let open = opts.open;

  const api = {
    runtime: {
      id: 'test',
      getManifest: () => ({ version: '0.0.0-test' }),
      sendMessage: asyncStub((msgRaw: unknown) => {
        const msg = msgRaw as { type: string };
        sent.push(msg);
        switch (msg.type) {
          case 'GET_STATE':
            return { open, name: 'Test', count: opts.entries.length };
          case 'GET_ENTRIES':
            return { entries: opts.entries };
          case 'GET_SETTINGS':
            return {
              vaultSource: opts.vaultSource ?? 'local',
              autoLockMin: 5,
              serverUrl: opts.serverUrl ?? '',
              email: opts.email ?? '',
              hasToken: opts.hasToken ?? false,
            };
          case 'SET_SETTINGS':
            return { ok: true };
          case 'SYNC_UNLOCK':
            return opts.syncAuthFails
              ? { ok: false, error: 'auth' }
              : { ok: true, name: 'Test', count: opts.entries.length };
          case 'OPEN_VAULT':
            open = true;
            return { ok: true, name: 'Test', count: opts.entries.length };
          case 'SYNC_UNLOCK':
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
    windows: { create: asyncStub((o: unknown) => { windowsCreated.push((o as { url?: string })?.url ?? ''); }) },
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
    windowsCreated,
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

  // ── 0. En-tête de la vue verrouillée : orange, pas bleu nuit ────────────
  // linkedom ne calcule pas les styles : on vérifie les règles dans la feuille
  // de style réelle, et l'état par la classe `locked` sur `<body>`.
  console.log('en-tête verrouillé :');
  {
    check('couleur orange déclarée', /--locked:\s*#f97316/i.test(POPUP_HTML));
    check(
      'règle `body.locked header` en orange',
      /body\.locked header\s*\{[^}]*background:\s*var\(--locked\)/.test(POPUP_HTML),
    );
    check(
      'texte de l’en-tête lisible sur l’orange',
      /body\.locked header h1\s*\{[^}]*color:\s*var\(--locked-ink\)/.test(POPUP_HTML),
    );
    check('le HTML démarre verrouillé', /<body class="locked">/.test(POPUP_HTML));
  }

  // ── 1. Déverrouillé : code 2FA dans l'entrée ────────────────────────────
  console.log('codes 2FA (dans l’entrée) :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    // Coffre ouvert : en-tête bleu nuit (pas de classe `locked`).
    check(
      'en-tête bleu nuit une fois déverrouillé',
      env.document.body.classList.contains('locked') === false,
    );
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

  // ── 2. Déverrouillé : liste d'entrées (type, favori) ──────────────────
  console.log('liste d’entrées :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const items = env.document.querySelectorAll('#entryList .entry');
    check('deux entrées', items.length === 2, `items=${items.length}`);
    // ENTRY_WEB : icône web, étoile favori ; pas de chemin de groupe affiché.
    check('icône de type 🌐', items[0]?.querySelector('.type')?.textContent === '🌐');
    check('étoile favori', (items[0]?.querySelector('.fav')?.textContent ?? '').includes('★'));
    check('pas de chemin de groupe affiché', items[0]?.querySelector('.group') === null);
    // ENTRY_PLAIN : ni étoile ni groupe.
    check('pas d’étoile si non favori', items[1]?.querySelector('.fav') === null);
    check('pas de groupe non plus', items[1]?.querySelector('.group') === null);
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
    check(
      'en-tête orange : mot de passe maître à ressaisir',
      env.document.body.classList.contains('locked'),
    );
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

  // ── 5. Mode local (fenêtre) : fichier en mémoire, rien n'est persisté ──
  console.log('mode local (fenêtre) :');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false, vaultSource: 'local' });
    env.run();
    await tick();

    // Le formulaire local est affiché (fenêtre dédiée), l'en ligne masqué.
    check('formulaire local affiché', env.document.getElementById('localBox').hidden === false);
    check('formulaire en ligne masqué', env.document.getElementById('onlineBox').hidden === true);

    // Dépôt du fichier, saisie du mot de passe, ouverture.
    const file = {
      name: 'coffre.mpvault',
      arrayBuffer: async () => new Uint8Array([1, 2, 3]).buffer,
    };
    const drop = new env.window.Event('drop', { bubbles: true, cancelable: true });
    drop.dataTransfer = { files: [file] };
    env.document.dispatchEvent(drop);
    await tick();
    env.document.getElementById('passwordInput').value = 'mot-de-passe-maître';
    env.document.getElementById('openBtn').dispatchEvent(new env.window.Event('click'));
    await tick();

    // Rien n'est persisté en storage.local (plus de « Mémoriser »).
    check(
      'aucune copie du fichier persistée',
      !('rememberedVault' in env.storage) && !JSON.stringify(env.storage).includes('bytesB64'),
      JSON.stringify(env.storage),
    );
    check('champ mot de passe vidé après ouverture', env.document.getElementById('passwordInput').value === '');
  }

  // ── 6. Mode en ligne (popup) : formulaire de connexion, pas de fichier ──
  console.log('mode en ligne (popup) :');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: false,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'moi@example.com',
      hasToken: false,
    });
    env.run();
    await tick();

    // Le formulaire en ligne est affiché (popup ET fenêtre), le local masqué.
    check('formulaire en ligne affiché', env.document.getElementById('onlineBox').hidden === false);
    check('formulaire local masqué', env.document.getElementById('localBox').hidden === true);
    check('bouton fenêtre masqué', env.document.getElementById('openWindowBox').hidden === true);
    // Serveur configuré : le bloc « non configuré » est masqué, le formulaire visible.
    check('serveur configuré → formulaire visible', env.document.getElementById('onlineConfigured').hidden === false);
    check('URL du serveur affichée', env.document.getElementById('onlineServerUrl').value === 'https://vault.example.com');
    check('email affiché', env.document.getElementById('onlineEmail').value === 'moi@example.com');
    // Pas de jeton : le mot de passe serveur est demandé.
    check('sans jeton → mot de passe serveur demandé', env.document.getElementById('onlineServerField').hidden === false);

    // Saisie des deux mots de passe, connexion.
    env.document.getElementById('onlineServerPassword').value = 'pw-serveur';
    env.document.getElementById('onlineMasterPassword').value = 'pw-maître';
    env.document.getElementById('onlineUnlockBtn').dispatchEvent(new env.window.Event('click'));
    await tick();
    check('SYNC_UNLOCK envoyé', env.sent.some((m) => m.type === 'SYNC_UNLOCK'));
    check('champs vidés après connexion', env.document.getElementById('onlineMasterPassword').value === '');
  }

  // ── 6b. Mode en ligne non configuré : message + bouton configuration ──
  console.log('mode en ligne non configuré :');
  {
    const env = makeEnv({ view: 'popup', entries: [], open: false, vaultSource: 'online' });
    env.run();
    await tick();
    check('message « non configuré » affiché', env.document.getElementById('onlineNotConfigured').hidden === false);
    check('formulaire masqué', env.document.getElementById('onlineConfigured').hidden === true);
    check('bouton configuration présent', !!env.document.getElementById('configBtn'));
  }

  // ── 6c. Bascule de mode : SET_SETTINGS envoyé, formulaire bascule ──
  console.log('bascule de mode :');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false, vaultSource: 'local' });
    env.run();
    await tick();
    check('au départ, local actif', env.document.getElementById('modeLocalBtn').classList.contains('active'));
    // Clic sur « Serveur en ligne ».
    env.document.getElementById('modeOnlineBtn').dispatchEvent(new env.window.Event('click'));
    await tick();
    check('SET_SETTINGS envoyé', env.sent.some((m) => m.type === 'SET_SETTINGS'));
    check('en ligne actif', env.document.getElementById('modeOnlineBtn').classList.contains('active'));
    check('formulaire local masqué', env.document.getElementById('localBox').hidden === true);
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
    check('case rapide présente à côté du nom du coffre', !!quick && quick.closest('.vault-name') !== null);
    check('plus de case en double dans les réglages', env.document.getElementById('autofillChk') === null);
    check('désactivée par défaut', quick.checked === false);

    // Cocher la case rapide → réglage persisté + avertissement affiché.
    quick.checked = true;
    quick.dispatchEvent(new env.window.Event('change', { bubbles: true }));
    await tick();
    check('cocher → autofillOnLoad = true', env.storage.autofillOnLoad === true, JSON.stringify(env.storage.autofillOnLoad));
    check('avertissement affiché', env.document.getElementById('autofillWarning').hidden === false);

    // Décocher → réglage retiré, avertissement masqué.
    quick.checked = false;
    quick.dispatchEvent(new env.window.Event('change', { bubbles: true }));
    await tick();
    check('décocher → autofillOnLoad = false', env.storage.autofillOnLoad === false);
    check('avertissement masqué', env.document.getElementById('autofillWarning').hidden === true);
  }

  // ── 9. Bouton « X » d'effacement de la recherche ────────────────────────
  console.log('effacement de la recherche :');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();

    const input = env.document.getElementById('searchInput');
    const clearBtn = env.document.getElementById('searchClearBtn');
    check('bouton X présent', !!clearBtn);
    check('masqué sans texte', clearBtn.hidden === true);

    // Saisir du texte → le bouton X apparaît, la liste principale est filtrée.
    input.value = 'Banque';
    input.dispatchEvent(new env.window.Event('input', { bubbles: true }));
    await tick();
    check('visible avec texte', clearBtn.hidden === false);
    check(
      'liste principale filtrée (1 entrée)',
      env.document.querySelectorAll('#entryList .entry').length === 1,
    );

    // Clic sur X → champ vidé, bouton masqué, liste complète restaurée.
    clearBtn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('champ vidé', input.value === '');
    check('bouton masqué de nouveau', clearBtn.hidden === true);
    check(
      'liste principale complète (2 entrées)',
      env.document.querySelectorAll('#entryList .entry').length === 2,
    );
  }

  // ── 9. Mode en ligne non configuré : configuration accessible au verrouillage ──
  console.log('mode en ligne non configuré :');
  {
    const env = makeEnv({ view: 'popup', entries: [], open: false, vaultSource: 'online' });
    env.run();
    await tick();
    check('formulaire en ligne affiché', env.document.getElementById('onlineBox').hidden === false);
    check(
      'version du bundle affichée (diagnostic build)',
      env.document.getElementById('versionHint').textContent === 'v0.0.0-test',
    );
    check('hint « non configuré » visible', env.document.getElementById('onlineNotConfigured').hidden === false);
    const btn = env.document.getElementById('onlineConfigBtn');
    check(
      'bouton de configuration présent dans la vue verrouillée',
      !!btn && btn.closest('#onlineNotConfigured') !== null,
    );
    btn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'clic → ouvre la page de configuration',
      env.windowsCreated.some((u) => u.includes('welcome.html')),
      JSON.stringify(env.windowsCreated),
    );
  }

  // ── 9b. Engrenage de configuration dans l'en-tête (vue verrouillée) ──
  console.log('engrenage de configuration (en-tête) :');
  {
    const locked = makeEnv({ view: 'popup', entries: [], open: false, vaultSource: 'local' });
    locked.run();
    await tick();
    const gear = locked.document.getElementById('headerConfigBtn');
    check('engrenage présent dans l’en-tête', !!gear);
    check('engrenage visible au verrouillage', gear.hidden === false);
    gear.dispatchEvent(new locked.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'clic → ouvre la page de configuration',
      locked.windowsCreated.some((u) => u.includes('welcome.html')),
      JSON.stringify(locked.windowsCreated),
    );

    const unlocked = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true, vaultSource: 'local' });
    unlocked.run();
    await tick();
    check(
      'engrenage de l’en-tête masqué une fois déverrouillé',
      unlocked.document.getElementById('headerConfigBtn').hidden === true,
    );
    check(
      'engrenage de la barre du coffre toujours là',
      !!unlocked.document.getElementById('configBtn'),
    );
  }

  // ── 10. Verrouillage explicite : « rester connecté » (jeton persisté) ───
  console.log('verrouillage explicite (en ligne) :');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_PLAIN],
      open: true,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'moi@example.com',
      hasToken: true,
    });
    env.run();
    await tick();
    env.document.getElementById('lockBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('LOCK envoyé', env.sent.some((m) => m.type === 'LOCK'));
    check(
      'reverrouillage → en-tête orange',
      env.document.body.classList.contains('locked'),
    );
    check(
      'stay connected : le champ serveur reste masqué après verrouillage (jeton persisté)',
      env.document.getElementById('onlineServerField').hidden === true,
    );
  }

  // ── 11. Jeton refusé (auth) : le mot de passe serveur redevient nécessaire ──
  console.log('jeton serveur refusé :');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: false,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'moi@example.com',
      hasToken: true,
      syncAuthFails: true,
    });
    env.run();
    await tick();
    check('champ serveur masqué au départ (jeton)', env.document.getElementById('onlineServerField').hidden === true);
    env.document.getElementById('onlineMasterPassword').value = 'maître';
    env.document.getElementById('onlineUnlockBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'erreur auth → le champ mot de passe serveur réapparaît',
      env.document.getElementById('onlineServerField').hidden === false,
    );
    check('erreur affichée', env.document.getElementById('error').hidden === false);
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ popup : comportement DOM OK');
}

void main();
