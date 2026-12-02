/**
 * Test DOM du content script : exécute le VRAI bundle de `src/content.ts` dans
 * un DOM (linkedom) avec des stubs d'API d'extension.
 *
 * Pourquoi ce test : `test/autofill.test.ts` vérifie la logique pure et le
 * câblage par lecture de source, mais ne prouve pas que le script fonctionne —
 * badge affiché, champs remplis, panneau filtré. Ce test-ci exécute le code.
 *
 * Ce qui est simulé :
 * - `browser` (storage/runtime/i18n) façon extension, le polyfill le prend tel
 *   quel quand `browser.runtime.id` existe (chemin Firefox) ;
 * - le DOM de la page de connexion, `MutationObserver` (no-op : la détection
 *   initiale suffit) et un `attachShadow` forcé en `open` pour inspecter le
 *   widget (la prod utilise `closed`, comportement identique).
 *
 * Limite assumée : linkedom n'est pas un navigateur (pas de CSS, événements
 * simplifiés). Ce test couvre la logique DOM, pas le rendu.
 *
 * Usage : npx tsx test/content_dom.test.ts
 */

import vm from 'node:vm';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';
import { parseHTML } from 'linkedom';

import type { KdbxEntry } from '../src/kdbx/parser.js';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');

let failures = 0;
function check(name: string, ok: boolean, detail = ''): void {
  if (ok) console.log(`  ✓ ${name}`);
  else {
    console.error(`  ✗ ${name}${detail ? ` — ${detail}` : ''}`);
    failures++;
  }
}

const ENTRY: KdbxEntry = {
  title: 'Banque',
  username: 'moi@example.com',
  password: 's3cr3t!',
  url: 'https://banque.fr/login',
  notes: '',
  tags: '',
  groupPath: '',
};

const LOGIN_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="text" name="username">
    <input type="password" name="password">
    <button type="submit">Connexion</button>
  </form>
</body></html>`;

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
  listeners: Array<(msg: unknown) => Promise<unknown> | undefined>;
  shadowRoots: any[];
  run(): void;
}

/** Construit un contexte d'exécution « content script » pour un cas donné. */
function makeEnv(opts: {
  html: string;
  pageUrl: string;
  entries: KdbxEntry[];
  autofill: boolean;
  /** Simule une iframe : `window.top !== window.self`. */
  subFrame?: boolean;
}): Env {
  const { window, document } = parseHTML(opts.html);

  /** Bundle `src/content.ts` en IIFE (en mémoire, comme le build réel). */
  const listeners: Array<(msg: unknown) => Promise<unknown> | undefined> = [];
  const shadowRoots: any[] = [];

  // `attachShadow({mode:'closed'})` n'est pas inspectable : on force `open`.
  const proto = document.createElement('div').constructor.prototype;
  const origAttach = proto.attachShadow;
  proto.attachShadow = function (init: { mode: 'open' | 'closed' }) {
    const root = origAttach.call(this, { ...init, mode: 'open' });
    shadowRoots.push(root);
    return root;
  };

  const noop = () => {};
  const api = {
    runtime: {
      id: 'test',
      onMessage: { addListener: (fn: (msg: unknown) => never) => listeners.push(fn) },
      sendMessage: asyncStub((msgRaw: unknown) => {
        const msg = msgRaw as { type: string };
        switch (msg.type) {
          case 'GET_ENTRIES':
            return { entries: opts.entries };
          case 'GET_STATE':
            return { open: true, name: 'Test', count: opts.entries.length };
          case 'TOP_FRAME_HAS_FORM':
            return { hasForm: false };
          case 'NOTE_USED':
            return { ok: true };
          default:
            return { ok: false, error: 'unknown message' };
        }
      }),
    },
    storage: {
      local: {
        get: asyncStub(() => ({ autofillOnLoad: opts.autofill })),
        set: asyncStub(() => undefined),
      },
      onChanged: { addListener: noop },
    },
    i18n: {
      getMessage: () => '',
      getUILanguage: () => 'fr-FR',
    },
  };

  // `window` du script : `top === self` en frame principale, `top` distinct
  // dans une iframe (comme dans un vrai navigateur).
  const windowStub = {
    top: opts.subFrame ? {} : window,
    self: window,
    setTimeout: (fn: () => void, ms: number) => setTimeout(fn, ms),
    clearTimeout: (h: number) => clearTimeout(h),
  };

  return {
    window,
    document,
    listeners,
    shadowRoots,
    run(): void {
      const sandbox: Record<string, unknown> = {
        window: windowStub,
        self: windowStub,
        document,
        browser: api,
        // Le polyfill exige `chrome.runtime.id` pour se charger, puis utilise
        // `browser` tel quel (chemin Firefox) : aucune enveloppe callback.
        chrome: { runtime: { id: 'test' } },
        location: { href: opts.pageUrl },
        navigator: { userAgent: 'node' },
        MutationObserver: class {
          observe(): void {}
          disconnect(): void {}
        },
        setTimeout,
        clearTimeout,
        console,
        URL,
        Event: window.Event,
        Node: { DOCUMENT_POSITION_FOLLOWING: 4 },
        HTMLInputElement: window.HTMLInputElement,
        HTMLTextAreaElement: window.HTMLTextAreaElement,
      };
      sandbox.globalThis = sandbox;
      vm.createContext(sandbox);
      vm.runInContext(CONTENT_BUNDLE, sandbox, { filename: 'content.js' });
    },
  };
}

/** Laisse les Promesses du script se résoudre. */
const tick = (): Promise<void> => new Promise((r) => setTimeout(r, 50));

let CONTENT_BUNDLE = '';

async function bundleContent(): Promise<string> {
  const result = await esbuild.build({
    stdin: {
      contents: `import './src/content.js';`,
      resolveDir: ROOT,
      loader: 'ts',
      sourcefile: 'content-test-entry.ts',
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

const click = (env: Env, el: any): void =>
  el.dispatchEvent(new env.window.Event('click'));

async function main(): Promise<void> {
  CONTENT_BUNDLE = await bundleContent();

  // ── 1. Remplissage automatique activé, URL correspondante ────────────────
  console.log('autofill activé, URL correspondante :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    const user = env.document.querySelector('input[name=username]');
    check('mot de passe rempli', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
    check('identifiant rempli', user.value === 'moi@example.com', `value=${JSON.stringify(user.value)}`);

    const host = env.document.querySelector('mp-autofill-host');
    check('badge monté', !!host && host.style.display === 'block');
    const label = env.shadowRoots[0]?.querySelector('.badge')?.textContent ?? '';
    check('badge indique « Rempli »', /Rempli/.test(label), `label=${JSON.stringify(label)}`);

    // Raccourci clavier : le background diffuse FILL_ENTRY à toutes les frames.
    pass.value = '';
    user.value = '';
    const res = (await env.listeners[0]?.({ type: 'FILL_ENTRY', entry: ENTRY })) as {
      filled?: boolean;
    };
    check('FILL_ENTRY remplit', res?.filled === true && pass.value === 's3cr3t!', JSON.stringify(res));

    const ping = (await env.listeners[0]?.({ type: 'PING_FORM' })) as { hasForm?: boolean };
    check('PING_FORM répond hasForm', ping?.hasForm === true, JSON.stringify(ping));
  }

  // ── 2. Remplissage automatique activé, site inconnu ──────────────────────
  console.log('autofill activé, URL non correspondante :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://site-inconnu.test/',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    check('aucun remplissage', pass.value === '', `value=${JSON.stringify(pass.value)}`);

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();

    const panel = shadow.querySelector('.panel');
    check('panneau ouvert', panel.style.display === 'block');
    const empty = panel.querySelector('.empty')?.textContent ?? '';
    check('message « aucune entrée pour ce site »', /Aucune entrée/.test(empty), JSON.stringify(empty));

    const more = panel.querySelector('.more');
    check(
      'bouton « Afficher toutes les entrées » avec le compte',
      !!more && /\(1\)/.test(more.textContent),
      more?.textContent,
    );
    click(env, more);
    await tick();
    const items = panel.querySelectorAll('.item');
    check(
      'les autres entrées apparaissent après le clic',
      items.length === 1 && !panel.querySelector('.more'),
      `items=${items.length}`,
    );
  }

  // ── 3. Remplissage automatique désactivé (défaut) ────────────────────────
  console.log('autofill désactivé (défaut) :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: false,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    check('rien n’est rempli sans clic', pass.value === '', `value=${JSON.stringify(pass.value)}`);

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const items = shadow.querySelectorAll('.panel .item');
    check('le panneau liste l’entrée correspondante', items.length === 1, `items=${items.length}`);
    click(env, items[0]);
    await tick();
    check('clic sur l’entrée → champs remplis', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
  }

  // ── 4. Une saisie en cours n'est jamais écrasée ──────────────────────────
  console.log('saisie en cours + autofill activé :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.document.querySelector('input[type=password]').value = 'tapé-main';
    env.run();
    await tick();
    const pass = env.document.querySelector('input[type=password]');
    check(
      'la saisie de l’utilisateur est préservée',
      pass.value === 'tapé-main',
      `value=${JSON.stringify(pass.value)}`,
    );
  }

  // ── 5. Sous-frame tierce : jamais les identifiants du site hébergeur ─────
  console.log('iframe tierce sur le site de la banque :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      // Frame principale = banque.fr, iframe = attaquant.test (c'est elle qui a
      // un formulaire, donc elle est « principale » et affiche le badge).
      pageUrl: 'https://attaquant.test/capture',
      entries: [ENTRY], // entrée pour banque.fr
      autofill: true,
      subFrame: true,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    check(
      'aucun remplissage automatique dans l’iframe',
      pass.value === '',
      `value=${JSON.stringify(pass.value)}`,
    );

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const panel = shadow.querySelector('.panel');
    const items = panel.querySelectorAll('.item');
    check(
      'l’entrée du site hébergeur n’est pas proposée en premier',
      items.length === 0 && /Aucune entrée/.test(panel.querySelector('.empty')?.textContent ?? ''),
      `items=${items.length}`,
    );

    const res = (await env.listeners[0]?.({ type: 'FILL_ENTRY', entry: ENTRY })) as {
      filled?: boolean;
    };
    check(
      'FILL_ENTRY refuse une entrée d’un autre site',
      res?.filled === false && pass.value === '',
      JSON.stringify(res),
    );
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ content script : comportement DOM OK');
}

void main();
