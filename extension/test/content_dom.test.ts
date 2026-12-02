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
import { parseOtp, totpCodeAt } from '../src/totp.js';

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
  favorite: false,
  entryType: 'web',
  otp: '',
};

/** Deuxième compte du même site (test « dernière entrée par site »). */
const ENTRY2: KdbxEntry = {
  title: 'Banque pro',
  username: 'pro@example.com',
  password: 'pr0-s3cr3t!',
  url: 'https://banque.fr/login',
  notes: '',
  tags: '',
  groupPath: '',
  favorite: true,
  entryType: 'bankAccount',
  otp: '',
};

const LOGIN_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="text" name="username">
    <input type="password" name="password">
    <button type="submit">Connexion</button>
  </form>
</body></html>`;

/** Étape 1 d'une connexion en deux temps : identifiant seul, pas de mot de passe. */
const LOGIN_STEP1_HTML = `<!DOCTYPE html><html><body>
  <section class="popover--visible">
    <h2>Connexion ou inscription</h2>
    <input type="email" name="identity" autocomplete="username" placeholder="dealabs@exemple.fr">
    <button type="submit">Continuer</button>
  </section>
</body></html>`;

/** Formulaire d'inscription : `autocomplete=email`, pas un identifiant de connexion. */
const NEWSLETTER_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="email" name="email" autocomplete="email" placeholder="vous@exemple.fr">
    <button type="submit">S’inscrire</button>
  </form>
</body></html>`;

/** Étape 1 de hellocse.fr : champ `login` sans `autocomplete`, bouton « Suivant ». */
const HELLOCSE_HTML = `<!DOCTYPE html><html><body>
  <form id="login-form" action="/connexion/redirect" method="POST">
    <input type="hidden" name="_token" value="abc" autocomplete="off">
    <input type="hidden" name="submitted-form" value="login-form">
    <label for="login">Mon identifiant</label>
    <input type="text" name="login" id="login" value="" placeholder="ex: ENTREPRISE/identifiant" required="">
    <label><input type="checkbox" name="remember_login" value="1">Mémoriser mon identifiant</label>
    <button type="submit">Suivant</button>
  </form>
</body></html>`;

/** Recherche du site : nom de champ neutre, ne doit rien déclencher. */
const SEARCH_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="text" name="q" id="input--1" placeholder="Recherche…" autocomplete="off">
    <button type="submit">Rechercher</button>
  </form>
</body></html>`;

/** Champ nommé `login` mais sans bouton de validation (pas une connexion). */
const NO_SUBMIT_HTML = `<!DOCTYPE html><html><body>
  <form><input type="text" name="login" id="login"></form>
</body></html>`;

const HELLOCSE_ENTRY: KdbxEntry = {
  title: 'HelloCSE',
  username: 'ENTREPRISE/identifiant',
  password: 's3cr3t!',
  url: 'https://www.hellocse.fr',
  notes: '',
  tags: '',
  groupPath: '',
  favorite: false,
  entryType: '',
  otp: '',
};

const DEALABS_ENTRY: KdbxEntry = {
  title: 'Dealabs',
  username: 'moi@example.com',
  password: 's3cr3t!',
  url: 'https://www.dealabs.com',
  notes: '',
  tags: '',
  groupPath: '',
  favorite: false,
  entryType: '',
  otp: '',
};

/** Entrée d'un autre site : doit rester derrière « Afficher toutes les entrées ». */
const GITHUB_ENTRY: KdbxEntry = {
  title: 'GitHub',
  username: 'moi@github.com',
  password: 'gh-t0ken',
  url: 'https://github.com/login',
  notes: '',
  tags: 'dev',
  groupPath: 'Travail',
  favorite: false,
  entryType: 'web',
  otp: '',
};

/**
 * Page d'inscription : champs de **création** de mot de passe
 * (`autocomplete=new-password`), jamais remplis par une entrée du coffre.
 */
const SIGNUP_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="email" name="email" autocomplete="email">
    <input type="password" name="password" autocomplete="new-password">
    <input type="password" name="confirm_password" autocomplete="new-password">
    <button type="submit">S’inscrire</button>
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
  /** Contenu de `storage.local` simulé (assertable après exécution). */
  storage: Record<string, unknown>;
  /** Messages envoyés au background par le script (assertable). */
  sent: Array<{ type: string; nonce?: string }>;
  run(): void;
  /** Déclenche les `MutationObserver` enregistrés (simule un changement de DOM). */
  pokeMutation(): void;
}

/**
 * Construit un contexte d'exécution « content script » pour un cas donné.
 *
 * @param opts.storage valeurs initiales de `storage.local` (historique par
 *   site, position du badge…).
 */
function makeEnv(opts: {
  html: string;
  pageUrl: string;
  entries: KdbxEntry[];
  autofill: boolean;
  /** Simule une iframe : `window.top !== window.self`. */
  subFrame?: boolean;
  /** Coffre verrouillé : GET_STATE fermé, GET_ENTRIES vide. */
  locked?: boolean;
  /** Valeurs initiales de `storage.local`. */
  storage?: Record<string, unknown>;
  /** Construit le DOM (shadow roots…) avant l'exécution du script. */
  before?: (document: any, window: any) => void;
}): Env {
  const { window, document } = parseHTML(opts.html);

  /** Bundle `src/content.ts` en IIFE (en mémoire, comme le build réel). */
  const listeners: Array<(msg: unknown) => Promise<unknown> | undefined> = [];
  const shadowRoots: any[] = [];
  /** Callbacks des `MutationObserver` : rejouables pour simuler un DOM qui bouge. */
  const observers: Array<() => void> = [];

  // `attachShadow({mode:'closed'})` n'est pas inspectable : on force `open`.
  const proto = document.createElement('div').constructor.prototype;
  const origAttach = proto.attachShadow;
  proto.attachShadow = function (init: { mode: 'open' | 'closed' }) {
    const root = origAttach.call(this, { ...init, mode: 'open' });
    shadowRoots.push(root);
    return root;
  };

  /**
   * Simulation de layout : linkedom n'en a pas, donc sans cela les garde-fous
   * de visibilité (`getClientRects`) seraient invérifiables — et le content
   * script ne filtrerait rien du tout.
   *
   * Convention de test :
   * - `data-hidden` (ou un ancêtre `data-hidden`) → pas de rectangle
   *   (équivalent `display:none`) ;
   * - `style` contenant `left:-9999px` → rectangle hors écran à gauche
   *   (honeypot classique) ;
   * - sinon un rectangle normal de 200 × 24.
   */
  proto.getClientRects = function (this: any) {
    let node: any = this;
    while (node) {
      if (node.hasAttribute?.('data-hidden')) return [];
      node = node.parentNode;
    }
    const style = String(this.getAttribute?.('style') ?? '');
    const match = /left:\s*(-?\d+)px/.exec(style);
    const left = match ? Number.parseInt(match[1], 10) : 10;
    return [{ width: 200, height: 24, left, top: 10 }];
  };

  /**
   * `getComputedStyle` minimal : lit `-webkit-text-security` dans l'attribut
   * `style`, ce qui suffit à couvrir les champs `type=text` masqués par CSS
   * (banques, SPA) que `type=password` ne révèle pas.
   */
  (window as any).getComputedStyle = (el: any) => {
    const style = String(el?.getAttribute?.('style') ?? '');
    const masked = /-webkit-text-security:\s*([\w-]+)/.exec(style)?.[1] ?? '';
    return {
      webkitTextSecurity: masked,
      getPropertyValue: (name: string) =>
        name === '-webkit-text-security' ? masked : '',
    };
  };

  const noop = () => {};
  /** Messages envoyés au background (assertable : protocole offre/acceptation). */
  const sent: Array<{ type: string; nonce?: string }> = [];
  /** `storage.local` simulé : une vraie map en mémoire, assertable. */
  const storage: Record<string, unknown> = {
    autofillOnLoad: opts.autofill,
    ...(opts.storage ?? {}),
  };
  const api = {
    runtime: {
      id: 'test',
      onMessage: { addListener: (fn: (msg: unknown) => never) => listeners.push(fn) },
      sendMessage: asyncStub((msgRaw: unknown) => {
        const msg = msgRaw as { type: string; nonce?: string };
        sent.push(msg);
        switch (msg.type) {
          case 'GET_ENTRIES':
            return opts.locked
              ? { entries: [], othersCount: 0 }
              : { entries: opts.entries };
          case 'GET_ALL_ENTRIES':
            return { entries: opts.entries };
          case 'GET_STATE':
            return { open: !opts.locked, name: 'Test', count: opts.entries.length };
          case 'OPEN_UNLOCK_WINDOW':
            return { ok: true };
          case 'TOP_FRAME_HAS_FORM':
            return { hasForm: false };
          case 'NOTE_USED':
            return { ok: true };
          case 'FILL_ACCEPT':
            return { ok: true };
          default:
            return { ok: false, error: 'unknown message' };
        }
      }),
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
    i18n: {
      getMessage: () => '',
      getUILanguage: () => 'fr-FR',
    },
  };

  // `window` du script : `top === self` en frame principale, `top` distinct
  // dans une iframe (comme dans un vrai navigateur).
  //
  // Les timers sont `unref` : un intervalle du panneau (compte à rebours TOTP)
  // ne doit pas empêcher le processus de test de se terminer.
  const keepAlive = <T extends { unref?: () => void }>(handle: T): T => {
    handle.unref?.();
    return handle;
  };
  const windowStub = {
    top: opts.subFrame ? {} : window,
    self: window,
    setTimeout: (fn: () => void, ms: number) => keepAlive(setTimeout(fn, ms)),
    clearTimeout: (h: number) => clearTimeout(h),
    setInterval: (fn: () => void, ms: number) => keepAlive(setInterval(fn, ms)),
    clearInterval: (h: number) => clearInterval(h),
    // Viewport simulé (le content script borne le badge et le panneau).
    innerWidth: 1024,
    innerHeight: 768,
    addEventListener: window.addEventListener.bind(window),
    removeEventListener: window.removeEventListener.bind(window),
  };

  opts.before?.(document, window);

  return {
    window,
    document,
    listeners,
    shadowRoots,
    storage,
    sent,
    pokeMutation(): void {
      for (const fire of observers) fire();
    },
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
        // Le générateur in-page utilise `crypto.getRandomValues` (Web Crypto).
        crypto: globalThis.crypto,
        MutationObserver: class {
          private readonly cb: () => void;
          constructor(cb: () => void) {
            this.cb = cb;
          }
          observe(): void {
            observers.push(this.cb);
          }
          disconnect(): void {}
        },
        setTimeout,
        clearTimeout,
        setInterval,
        clearInterval,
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

/** Simule une frappe dans un champ (valeur + événement `input`). */
const type = (env: Env, el: any, value: string): void => {
  el.value = value;
  el.dispatchEvent(new env.window.Event('input', { bubbles: true }));
};

/** Simule une touche (`keydown` avec la propriété `key`). */
const press = (env: Env, el: any, key: string): void => {
  const ev = new env.window.Event('keydown', { bubbles: true, cancelable: true });
  (ev as any).key = key;
  el.dispatchEvent(ev);
};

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

    // Raccourci clavier, phase 1 : offre sans secret → la frame principale
    // accepte via FILL_ACCEPT (le background renvoie alors l'entrée, ciblée).
    const offer = (await env.listeners[0]?.({ type: 'FILL_OFFER', nonce: 'n-test' })) as {
      accepted?: boolean;
    };
    check('FILL_OFFER → offre acceptée', offer?.accepted === true, JSON.stringify(offer));
    check(
      'FILL_ACCEPT envoyé avec le nonce de l’offre',
      env.sent.some((m) => m.type === 'FILL_ACCEPT' && m.nonce === 'n-test'),
      JSON.stringify(env.sent.filter((m) => m.type === 'FILL_ACCEPT')),
    );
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

  // ── 6. Étape « identifiant seul » (connexion en deux temps) ──────────────
  // Beaucoup de sites (Google, Microsoft, Dealabs…) n'affichent d'abord qu'un
  // champ e-mail, le mot de passe venant à l'étape suivante : sans champ
  // `type=password` le badge restait invisible et rien n'était rempli.
  console.log('étape identifiant seul (deux temps) :');
  {
    const env = makeEnv({
      html: LOGIN_STEP1_HTML,
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const user = env.document.querySelector('input[name=identity]');
    check(
      'identifiant rempli sans champ mot de passe',
      user.value === 'moi@example.com',
      `value=${JSON.stringify(user.value)}`,
    );
    const host = env.document.querySelector('mp-autofill-host');
    check('badge monté', !!host && host.style.display === 'block');

    // Le mot de passe apparaît (même URL) : l'observation du DOM relance le
    // remplissage, qui complète cette fois le champ mot de passe.
    const pass = env.document.createElement('input');
    pass.setAttribute('type', 'password');
    pass.setAttribute('name', 'password');
    env.document.body.appendChild(pass);
    env.pokeMutation();
    await new Promise((r) => setTimeout(r, 300));
    check(
      'mot de passe rempli à l’étape suivante',
      pass.value === 's3cr3t!',
      `value=${JSON.stringify(pass.value)}`,
    );
    check(
      'identifiant non écrasé à la seconde étape',
      user.value === 'moi@example.com',
      `value=${JSON.stringify(user.value)}`,
    );

    // Le champ identifiant vidé par la page n'est pas re-rempli en boucle.
  }

  // ── 6b. Pas de re-remplissage en boucle de l'identifiant seul ────────────
  console.log('identifiant seul, champ vidé par la page :');
  {
    const env = makeEnv({
      html: LOGIN_STEP1_HTML,
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const user = env.document.querySelector('input[name=identity]');
    check('premier remplissage', user.value === 'moi@example.com', `value=${JSON.stringify(user.value)}`);
    user.value = '';
    env.pokeMutation();
    await new Promise((r) => setTimeout(r, 300));
    check('pas de re-remplissage en boucle', user.value === '', `value=${JSON.stringify(user.value)}`);
  }

  // ── 7. Newsletter : `autocomplete=email` ne déclenche rien ────────────────
  console.log('formulaire d’inscription (faux positif) :');
  {
    const env = makeEnv({
      html: NEWSLETTER_HTML,
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const mail = env.document.querySelector('input[name=email]');
    check('rien n’est rempli', mail.value === '', `value=${JSON.stringify(mail.value)}`);
    const host = env.document.querySelector('mp-autofill-host');
    check('aucun badge', !host || host.style.display === 'none', `display=${host?.style?.display}`);
  }

  // ── 8. Identifiant déjà saisi par l'utilisateur : jamais écrasé ───────────
  console.log('identifiant déjà saisi :');
  {
    const env = makeEnv({
      html: LOGIN_STEP1_HTML.replace('name="identity"', 'name="identity" value="tapé-main"'),
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const user = env.document.querySelector('input[name=identity]');
    check('saisie préservée', user.value === 'tapé-main', `value=${JSON.stringify(user.value)}`);
  }

  // ── 9. Étape identifiant seul, remplissage manuel via le badge ────────────
  console.log('étape identifiant seul, remplissage manuel :');
  {
    const env = makeEnv({
      html: LOGIN_STEP1_HTML,
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY],
      autofill: false,
    });
    env.run();
    await tick();

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const items = shadow.querySelectorAll('.panel .item');
    check('le panneau liste l’entrée correspondante', items.length === 1, `items=${items.length}`);
    click(env, items[0]);
    await tick();
    const user = env.document.querySelector('input[name=identity]');
    check(
      'clic sur l’entrée → identifiant rempli',
      user.value === 'moi@example.com',
      `value=${JSON.stringify(user.value)}`,
    );
  }

  // ── 10. Étape 1 de hellocse.fr : `name=login`, aucun `autocomplete` ───────
  console.log('étape identifiant sans autocomplete (hellocse) :');
  {
    const env = makeEnv({
      html: HELLOCSE_HTML,
      pageUrl: 'https://www.hellocse.fr/connexion',
      entries: [HELLOCSE_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const login = env.document.querySelector('input[name=login]');
    check(
      'identifiant rempli',
      login.value === 'ENTREPRISE/identifiant',
      `value=${JSON.stringify(login.value)}`,
    );
    const host = env.document.querySelector('mp-autofill-host');
    check('badge monté', !!host && host.style.display === 'block');

    // Le champ mot de passe arrive à l'étape 2, dans le même document.
    const pass = env.document.createElement('input');
    pass.setAttribute('type', 'password');
    pass.setAttribute('name', 'password');
    env.document.querySelector('form').appendChild(pass);
    env.pokeMutation();
    await new Promise((r) => setTimeout(r, 300));
    check('mot de passe rempli ensuite', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
  }

  // ── 11. Faux positifs : recherche, et champ `login` sans validation ───────
  console.log('formulaires qui ne sont pas des connexions :');
  {
    const env = makeEnv({
      html: SEARCH_HTML,
      pageUrl: 'https://www.hellocse.fr/connexion',
      entries: [HELLOCSE_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const q = env.document.querySelector('input[name=q]');
    check('recherche : rien rempli', q.value === '', `value=${JSON.stringify(q.value)}`);
    check('recherche : aucun badge', !env.document.querySelector('mp-autofill-host'));
  }
  {
    const env = makeEnv({
      html: NO_SUBMIT_HTML,
      pageUrl: 'https://www.hellocse.fr/connexion',
      entries: [HELLOCSE_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const login = env.document.querySelector('input[name=login]');
    check('sans bouton de validation : rien rempli', login.value === '', `value=${JSON.stringify(login.value)}`);
    check('sans bouton de validation : aucun badge', !env.document.querySelector('mp-autofill-host'));
  }

  // ── 12. Recherche dans le panneau « Choisir une entrée » ─────────────────
  console.log('recherche dans le panneau :');
  {
    const env = makeEnv({
      html: LOGIN_STEP1_HTML,
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY, GITHUB_ENTRY],
      autofill: false,
    });
    env.run();
    await tick();

    const shadow = env.shadowRoots[0];
    const openPanel = async (): Promise<any> => {
      click(env, shadow.querySelector('.badge'));
      await tick();
      return shadow.querySelector('.panel');
    };
    const items = (): any[] => Array.from(shadow.querySelectorAll('.panel .item'));

    await openPanel();
    const search = shadow.querySelector('.search');
    check('champ de recherche présent', !!search);
    check(
      'placeholder traduit (repli français)',
      search?.getAttribute('placeholder') === 'Rechercher une entrée…',
      search?.getAttribute('placeholder'),
    );
    check('liste initiale = entrées du site', items().length === 1, `items=${items().length}`);
    check('bouton « toutes les entrées » présent', !!shadow.querySelector('.panel .more'));

    // Recherche : atteint une entrée encore repliée derrière « Afficher toutes ».
    type(env, search, 'hub');
    await tick();
    check(
      'recherche → entrée repliée trouvée',
      items().length === 1 && /GitHub/.test(items()[0].textContent),
      items().map((i) => i.textContent).join(' | '),
    );
    check('bouton « toutes les entrées » masqué pendant la recherche', !shadow.querySelector('.panel .more'));

    // Aucun résultat.
    type(env, search, 'zzz');
    await tick();
    check(
      'message « aucune entrée ne correspond »',
      /Aucune entrée ne correspond/.test(shadow.querySelector('.panel .empty')?.textContent ?? ''),
      shadow.querySelector('.panel .empty')?.textContent,
    );

    // Effacer la requête ramène la liste initiale.
    type(env, search, '');
    await tick();
    check('requête effacée → liste initiale', items().length === 1, `items=${items().length}`);

    // Entrée = remplit la première correspondance (recherche + validation).
    type(env, search, 'hub');
    press(env, search, 'Enter');
    await tick();
    const user = env.document.querySelector('input[name=identity]');
    check('Entrée → remplit la première correspondance', user.value === 'moi@github.com', `value=${JSON.stringify(user.value)}`);
    check(
      'le panneau se referme après remplissage',
      shadow.querySelector('.panel').style.display === 'none',
      shadow.querySelector('.panel').style.display,
    );

    // Flèches : la sélection est visuelle et pilote Entrée.
    env.document.querySelector('input[name=identity]').value = '';
    await openPanel();
    const search2 = shadow.querySelector('.search');
    check('requête remise à zéro à la réouverture', search2.value === '', `value=${JSON.stringify(search2.value)}`);
    type(env, search2, 'moi');
    await tick();
    check('deux correspondances', items().length === 2, `items=${items().length}`);
    press(env, search2, 'ArrowDown');
    press(env, search2, 'ArrowDown');
    check(
      'deuxième entrée surlignée',
      shadow.querySelectorAll('.panel .item')[1]?.classList?.contains('sel') === true,
      shadow.querySelectorAll('.panel .item')[1]?.className,
    );
    press(env, search2, 'Enter');
    await tick();
    check(
      'Entrée remplit l’entrée surlignée',
      env.document.querySelector('input[name=identity]').value === 'moi@github.com',
      env.document.querySelector('input[name=identity]').value,
    );

    // Échap referme sans rien remplir.
    env.document.querySelector('input[name=identity]').value = '';
    await openPanel();
    press(env, shadow.querySelector('.search'), 'Escape');
    await tick();
    check('Échap referme le panneau', shadow.querySelector('.panel').style.display === 'none');
    check(
      'Échap ne remplit rien',
      env.document.querySelector('input[name=identity]').value === '',
      env.document.querySelector('input[name=identity]').value,
    );
  }

  // ── 13. Champs cachés : un honeypot ne reçoit jamais le mot de passe ─────
  console.log('champs cachés (honeypot) :');
  {
    const html = `<!DOCTYPE html><html><body>
      <form>
        <input type="text" name="username" autocomplete="username">
        <input type="password" name="off_screen" style="position:absolute;left:-9999px">
        <input type="password" name="display_none" data-hidden>
        <input type="password" name="password">
        <button type="submit">Connexion</button>
      </form>
    </body></html>`;
    const fields = (env: Env) => ({
      offScreen: env.document.querySelector('input[name=off_screen]'),
      hidden: env.document.querySelector('input[name=display_none]'),
      pass: env.document.querySelector('input[name=password]'),
      user: env.document.querySelector('input[name=username]'),
    });

    // Remplissage automatique.
    const auto = makeEnv({
      html,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    auto.run();
    await tick();
    const a = fields(auto);
    check('hors écran : non rempli', a.offScreen.value === '', `value=${JSON.stringify(a.offScreen.value)}`);
    check('display:none : non rempli', a.hidden.value === '', `value=${JSON.stringify(a.hidden.value)}`);
    check('champ visible : rempli', a.pass.value === 's3cr3t!', `value=${JSON.stringify(a.pass.value)}`);
    check('identifiant rempli', a.user.value === 'moi@example.com', `value=${JSON.stringify(a.user.value)}`);

    // Clic sur une entrée : même garde-fou (le remplissage manuel était le
    // chemin qui envoyait le mot de passe à un champ invisible).
    const manual = makeEnv({
      html,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: false,
    });
    manual.run();
    await tick();
    const m = fields(manual);
    const badge = manual.shadowRoots.find((r) => r.querySelector('.badge'));
    check('badge monté', !!badge);
    click(manual, badge?.querySelector('.badge'));
    await tick();
    click(manual, badge?.querySelector('.panel .item'));
    await tick();
    check('clic : hors écran non rempli', m.offScreen.value === '', `value=${JSON.stringify(m.offScreen.value)}`);
    check('clic : display:none non rempli', m.hidden.value === '', `value=${JSON.stringify(m.hidden.value)}`);
    check('clic : champ visible rempli', m.pass.value === 's3cr3t!', `value=${JSON.stringify(m.pass.value)}`);
  }

  // ── 14. Création de mot de passe : jamais rempli automatiquement ────────
  console.log('formulaire d’inscription :');
  {
    const signup = `<!DOCTYPE html><html><body>
      <form>
        <input type="password" name="new" autocomplete="new-password">
        <input type="password" name="confirm" autocomplete="new-password">
        <button type="submit">Créer mon compte</button>
      </form>
    </body></html>`;
    const env = makeEnv({
      html: signup,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    // Le badge apparaît : le panneau propose de **générer** un mot de passe
    // pour le remplir (jamais de valeur du coffre).
    check('badge présent (générateur)', !!env.document.querySelector('mp-autofill-host'));
    check(
      'aucun mot de passe rempli',
      env.document.querySelector('input[name=new]').value === '' &&
        env.document.querySelector('input[name=confirm]').value === '',
    );

    // Avec un identifiant : le badge apparaît (on peut vouloir son adresse),
    // mais les champs `new-password` restent intacts.
    const withId = `<!DOCTYPE html><html><body>
      <form>
        <input type="email" name="email" autocomplete="username">
        <input type="password" name="new" autocomplete="new-password">
        <button type="submit">Créer mon compte</button>
      </form>
    </body></html>`;
    const env2 = makeEnv({
      html: withId,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    env2.run();
    await tick();
    check('badge présent', !!env2.document.querySelector('mp-autofill-host'));
    check(
      'adresse remplie',
      env2.document.querySelector('input[name=email]').value === 'moi@example.com',
      env2.document.querySelector('input[name=email]').value,
    );
    check(
      'nouveau mot de passe intact',
      env2.document.querySelector('input[name=new]').value === '',
      env2.document.querySelector('input[name=new]').value,
    );
  }

  // ── 15. Formulaire dans un shadow root (web component) ──────────────────
  console.log('formulaire dans un shadow root :');
  {
    const FORM_HTML = `<form>
      <input type="text" name="username" autocomplete="username">
      <input type="password" name="password">
      <button type="submit">Connexion</button>
    </form>`;

    // (a) shadow root présent au chargement (composant déjà « upgradé »).
    const env = makeEnv({
      html: '<!DOCTYPE html><html><body><x-login></x-login></body></html>',
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
      before(document) {
        const host = document.querySelector('x-login');
        host.attachShadow({ mode: 'open' }).innerHTML = FORM_HTML;
      },
    });
    env.run();
    await tick();
    const root = env.document.querySelector('x-login').shadowRoot;
    check(
      'mot de passe rempli',
      root.querySelector('input[name=password]').value === 's3cr3t!',
      root.querySelector('input[name=password]').value,
    );
    check(
      'identifiant rempli',
      root.querySelector('input[name=username]').value === 'moi@example.com',
      root.querySelector('input[name=username]').value,
    );
    check('badge monté', !!env.document.querySelector('mp-autofill-host'));

    // (b) shadow root construit après coup, hôte inséré par un framework :
    // la racine est découverte au rafraîchissement suivant et observée.
    const late = makeEnv({
      html: '<!DOCTYPE html><html><body><div id="app"></div></body></html>',
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    late.run();
    await tick();
    check('avant : aucun badge', !late.document.querySelector('mp-autofill-host'));

    const host = late.document.createElement('x-late');
    late.document.querySelector('#app').appendChild(host);
    host.attachShadow({ mode: 'open' }).innerHTML = FORM_HTML;
    late.pokeMutation();
    await new Promise((r) => setTimeout(r, 350));
    check('après : badge monté', !!late.document.querySelector('mp-autofill-host'));
    check(
      'après : mot de passe rempli',
      host.shadowRoot.querySelector('input[name=password]').value === 's3cr3t!',
      host.shadowRoot.querySelector('input[name=password]').value,
    );
  }

  // ── 16. Mot de passe masqué en CSS (`type=text` + -webkit-text-security) ─
  console.log('mot de passe masqué par CSS :');
  {
    const env = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="login" autocomplete="username">
          <input type="text" name="pass" style="-webkit-text-security: disc">
          <button type="submit">Connexion</button>
        </form>
      </body></html>`,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const pass = env.document.querySelector('input[name=pass]');
    check('badge monté', !!env.document.querySelector('mp-autofill-host'));
    check('mot de passe masqué rempli', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
    check(
      'identifiant rempli',
      env.document.querySelector('input[name=login]').value === 'moi@example.com',
      env.document.querySelector('input[name=login]').value,
    );
  }

  // ── 17. Codes TOTP (2FA) ─────────────────────────────────────────────────
  console.log('codes à usage unique :');
  {
    const OTP_URI = 'otpauth://totp/Banque:moi@example.com?secret=JBSWY3DPEHPK3PXP';
    const OTP_ENTRY: KdbxEntry = { ...ENTRY, otp: OTP_URI };
    /** Codes acceptés : la fenêtre courante, avec la tolérance du passage à la suivante. */
    const accepted = (): string[] => {
      const config = parseOtp(OTP_URI);
      if (!config) return [];
      const now = Math.floor(Date.now() / 1000);
      return [now, now - 1, now + 1].map((t) => totpCodeAt(config, t));
    };

    // (a) Champ explicite `autocomplete=one-time-code` : rempli sans clic.
    const env = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="username" autocomplete="username">
          <input type="password" name="password">
          <input type="text" name="code" autocomplete="one-time-code" inputmode="numeric">
          <button type="submit">Connexion</button>
        </form>
      </body></html>`,
      pageUrl: 'https://banque.fr/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const code = env.document.querySelector('input[name=code]');
    check(
      'code rempli automatiquement',
      /^\d{6}$/.test(code.value) && accepted().includes(code.value),
      `value=${JSON.stringify(code.value)}`,
    );
    check(
      'code écrit sans espaces',
      !/\s/.test(code.value),
      `value=${JSON.stringify(code.value)}`,
    );

    // (b) Champ deviné (`name=otp_code`, pas d'autocomplete) : le remplissage
    // automatique reste prudent — le code n'est proposé que dans le panneau.
    const heuristic = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="username" autocomplete="username">
          <input type="password" name="password">
          <input type="text" name="otp_code" inputmode="numeric" maxlength="6">
          <button type="submit">Connexion</button>
        </form>
      </body></html>`,
      pageUrl: 'https://banque.fr/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    heuristic.run();
    await tick();
    const guessed = heuristic.document.querySelector('input[name=otp_code]');
    check(
      'champ deviné : pas de remplissage automatique',
      guessed.value === '',
      `value=${JSON.stringify(guessed.value)}`,
    );
    check(
      'identifiant + mot de passe remplis',
      heuristic.document.querySelector('input[name=password]').value === 's3cr3t!',
    );

    const shadow = heuristic.shadowRoots.find((r) => r.querySelector('.badge'));
    click(heuristic, shadow?.querySelector('.badge'));
    await tick();
    const row = shadow?.querySelector('.panel .otp');
    check('ligne « code » proposée dans le panneau', !!row);
    check(
      'code affiché (groupé)',
      /^\d{3} \d{3}$/.test(row?.querySelector('code')?.textContent ?? ''),
      row?.querySelector('code')?.textContent,
    );
    click(heuristic, row);
    await tick();
    check(
      'clic sur la ligne → code rempli',
      accepted().includes(guessed.value),
      `value=${JSON.stringify(guessed.value)}`,
    );

    // (c) Entrée sans secret : pas de ligne « code » (rien d'inventé).
    const noOtp = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="username" autocomplete="username">
          <input type="password" name="password">
          <input type="text" name="otp_code" inputmode="numeric">
          <button type="submit">Connexion</button>
        </form>
      </body></html>`,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: false,
    });
    noOtp.run();
    await tick();
    const shadow3 = noOtp.shadowRoots.find((r) => r.querySelector('.badge'));
    click(noOtp, shadow3?.querySelector('.badge'));
    await tick();
    check('entrée sans 2FA : aucune ligne « code »', !shadow3?.querySelector('.panel .otp'));

    // (d) Page « code seul » (étape 2) : le champ explicite est rempli même
    // sans formulaire identifiant/mot de passe.
    const step2 = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="code" autocomplete="one-time-code" inputmode="numeric">
          <button type="submit">Valider</button>
        </form>
      </body></html>`,
      pageUrl: 'https://banque.fr/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    step2.run();
    await tick();
    const step2Code = step2.document.querySelector('input[name=code]');
    check(
      'étape 2 : code rempli',
      accepted().includes(step2Code.value),
      `value=${JSON.stringify(step2Code.value)}`,
    );

    // (e) Page sans formulaire de connexion, champ de code seulement *deviné* :
    // le badge est là (le code se lit et se recopie) mais rien n'est écrit
    // sans clic — un champ « code » n'est pas forcément un champ 2FA.
    const guessedOnly = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form><input type="text" name="otp_code" inputmode="numeric" maxlength="6"></form>
      </body></html>`,
      pageUrl: 'https://banque.fr/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    guessedOnly.run();
    await tick();
    const only = guessedOnly.document.querySelector('input[name=otp_code]');
    check('champ deviné seul : badge présent', !!guessedOnly.document.querySelector('mp-autofill-host'));
    check('champ deviné seul : rien rempli', only.value === '', `value=${JSON.stringify(only.value)}`);
  }

  // ── 18. Générer et remplir (page de création de mot de passe) ────────────
  console.log('générateur in-page :');
  {
    const env = makeEnv({
      html: SIGNUP_HTML,
      pageUrl: 'https://banque.fr/inscription',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const host = env.document.querySelector('mp-autofill-host');
    const shadow = env.shadowRoots[0];
    check('badge présent sur page d’inscription', !!host);

    // Le panneau ouvre : une ligne « Générer et remplir » (pas d'entrées de
    // connexion : le formulaire n'a pas de champ de mot de passe classique).
    click(env, shadow.querySelector('.badge'));
    await tick();
    const gen = shadow.querySelector('.gen');
    check('ligne « Générer et remplir » présente', !!gen);

    // Clic : les deux champs new-password reçoivent le même mot de passe
    // généré (20 caractères), le panneau se ferme, le badge confirme.
    click(env, gen);
    await tick();
    const pw1 = env.document.querySelector('input[name=password]').value;
    const pw2 = env.document.querySelector('input[name=confirm_password]').value;
    check('deux champs remplis du même mot de passe', pw1.length === 20 && pw1 === pw2, `pw1=${pw1}`);
    check('panneau refermé', shadow.querySelector('.panel').style.display === 'none');
    check('badge « ✓ Généré »', shadow.querySelector('.badge').textContent.includes('Généré'));
  }

  // ── 19. Dernière entrée utilisée par site ────────────────────────────────
  console.log('dernière entrée par site :');
  {
    // Historique : « Banque pro » a été utilisée sur banque.fr/login.
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY, ENTRY2],
      autofill: true,
      storage: {
        lastUsedBySite: {
          'https://banque.fr/login': { username: 'pro@example.com', at: 1234 },
        },
      },
    });
    env.run();
    await tick();
    const u = env.document.querySelector('input[name=username]');
    const p = env.document.querySelector('input[name=password]');
    check(
      'remplissage : la plus récente pour ce site',
      u.value === 'pro@example.com' && p.value === 'pr0-s3cr3t!',
      `u=${u.value} p=${p.value}`,
    );

    // Panneau : la plus récente d'abord, l'autre derrière.
    const env2 = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY, ENTRY2],
      autofill: false,
      storage: {
        lastUsedBySite: {
          'https://banque.fr/login': { username: 'pro@example.com', at: 1234 },
        },
      },
    });
    env2.run();
    await tick();
    const shadow2 = env2.shadowRoots[0];
    click(env2, shadow2.querySelector('.badge'));
    await tick();
    const items = [...shadow2.querySelectorAll('.panel .item')].map((i: any) => i.textContent);
    check(
      'panneau : la plus récente en tête',
      items[0].includes('Banque pro') && items[1].includes('Banque'),
      JSON.stringify(items),
    );
  }

  // ── 20. Type et favori dans le panneau ───────────────────────────────────
  console.log('type et favori dans le panneau :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY, ENTRY2],
      autofill: false,
    });
    env.run();
    await tick();
    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const items = [...shadow.querySelectorAll('.panel .item')];
    // ENTRY (web, non favori) : icône 🌐, pas d'étoile.
    check('icône de type présente', items[0].querySelector('.type')?.textContent === '🌐');
    check('pas d’étoile si non favori', items[0].querySelector('.fav') === null);
    // ENTRY2 (bankAccount, favori) : icône 🏦 + étoile.
    check('icône compte bancaire', items[1].querySelector('.type')?.textContent === '🏦');
    check('étoile favori', (items[1].querySelector('.fav')?.textContent ?? '').includes('★'));
  }

  // ── 21. Badge : glisser-déposer et réinitialisation ──────────────────────
  console.log('badge déplaçable :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: false,
    });
    env.run();
    await tick();
    const host = env.document.querySelector('mp-autofill-host');
    const shadow = env.shadowRoots[0];
    const badge = shadow.querySelector('.badge');

    // Saisie du badge (pointerdown), déplacement, relâche.
    const pd = new env.window.Event('pointerdown', { bubbles: true, cancelable: true });
    pd.clientX = 800;
    pd.clientY = 600;
    badge.dispatchEvent(pd);
    const pm = new env.window.Event('pointermove', { bubbles: true });
    pm.clientX = 830;
    pm.clientY = 620;
    env.document.dispatchEvent(pm);
    env.document.dispatchEvent(new env.window.Event('pointerup', { bubbles: true }));
    await tick();

    check('badge déplacé (left)', host.style.left === '30px', `left=${host.style.left}`);
    check('badge déplacé (top)', host.style.top === '20px', `top=${host.style.top}`);
    check('position persistée', JSON.stringify(env.storage.badgePosition) === JSON.stringify({ x: 30, y: 20 }));

    // Le clic suivant le glisser est ignoré (le panneau ne s'ouvre pas).
    click(env, badge);
    await tick();
    check(
      'clic post-glisser ignoré',
      shadow.querySelector('.panel').style.display === 'none',
    );

    // Double-clic : retour à la position par défaut (bas-droite, CSS).
    badge.dispatchEvent(new env.window.Event('dblclick', { bubbles: true }));
    await tick();
    check('double-clic : left réinitialisé', host.style.left === '', `left=${host.style.left}`);
    check('double-clic : position retirée', !('badgePosition' in env.storage));
  }

  // ── Coffre verrouillé : le clic sur le badge ouvre la fenêtre de saisie ──
  console.log('coffre verrouillé (clic badge) :');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://banque.fr/login',
      entries: [ENTRY],
      autofill: false,
      locked: true,
    });
    env.run();
    await tick();
    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    check(
      'clic badge verrouillé → OPEN_UNLOCK_WINDOW envoyé',
      env.sent.some((m) => m.type === 'OPEN_UNLOCK_WINDOW'),
      JSON.stringify(env.sent.map((m) => m.type)),
    );
    check('panneau refermé, badge rendu', shadow.querySelector('.panel').style.display === 'none');
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ content script : comportement DOM OK');
}

void main();
