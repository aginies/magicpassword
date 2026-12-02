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
};

const DEALABS_ENTRY: KdbxEntry = {
  title: 'Dealabs',
  username: 'moi@example.com',
  password: 's3cr3t!',
  url: 'https://www.dealabs.com',
  notes: '',
  tags: '',
  groupPath: '',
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
  listeners: Array<(msg: unknown) => Promise<unknown> | undefined>;
  shadowRoots: any[];
  run(): void;
  /** Déclenche les `MutationObserver` enregistrés (simule un changement de DOM). */
  pokeMutation(): void;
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

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('\n✓ content script : comportement DOM OK');
}

void main();
