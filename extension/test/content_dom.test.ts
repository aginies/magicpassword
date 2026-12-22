/**
 * DOM test of the content script: runs the REAL `src/content.ts` bundle in a
 * DOM (linkedom) with extension API stubs.
 *
 * Why this test: `test/autofill.test.ts` checks the pure logic and the wiring by
 * reading the sources, but does not prove that the script works — badge shown,
 * fields filled, panel filtered. This test runs the code.
 *
 * What is simulated:
 * - `browser` (storage/runtime/i18n) the extension way, the polyfill takes it
 *   as is when `browser.runtime.id` exists (Firefox path);
 * - the login page DOM, `MutationObserver` (no-op: the initial detection is
 *   enough) and an `attachShadow` forced to `open` so the widget can be
 *   inspected (production uses `closed`, same behaviour).
 *
 * Accepted limitation: linkedom is not a browser (no CSS, simplified events).
 * This test covers the DOM logic, not the rendering.
 *
 * Usage: npx tsx test/content_dom.test.ts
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
  title: 'Bank',
  username: 'me@example.com',
  password: 's3cr3t!',
  url: 'https://bank.example/login',
  notes: '',
  tags: '',
  groupPath: '',
  favorite: false,
  entryType: 'web',
  otp: '',
};

/** Second account of the same site ("last entry per site" test). */
const ENTRY2: KdbxEntry = {
  title: 'Bank pro',
  username: 'pro@example.com',
  password: 'pr0-s3cr3t!',
  url: 'https://bank.example/login',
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
    <button type="submit">Sign in</button>
  </form>
</body></html>`;

/** Step 1 of a two-step login: username only, no password. */
const LOGIN_STEP1_HTML = `<!DOCTYPE html><html><body>
  <section class="popover--visible">
    <h2>Sign in or sign up</h2>
    <input type="email" name="identity" autocomplete="username" placeholder="me@example.fr">
    <button type="submit">Continue</button>
  </section>
</body></html>`;

/** Sign-up form: `autocomplete=email`, not a login username. */
const NEWSLETTER_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="email" name="email" autocomplete="email" placeholder="you@example.fr">
    <button type="submit">Sign up</button>
  </form>
</body></html>`;

/** Step 1 of hellocse.fr: `login` field without `autocomplete`, "Next" button. */
const HELLOCSE_HTML = `<!DOCTYPE html><html><body>
  <form id="login-form" action="/connexion/redirect" method="POST">
    <input type="hidden" name="_token" value="abc" autocomplete="off">
    <input type="hidden" name="submitted-form" value="login-form">
    <label for="login">My username</label>
    <input type="text" name="login" id="login" value="" placeholder="e.g. COMPANY/username" required="">
    <label><input type="checkbox" name="remember_login" value="1">Remember my username</label>
    <button type="submit">Next</button>
  </form>
</body></html>`;

/** Site search: neutral field name, must trigger nothing. */
const SEARCH_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="text" name="q" id="input--1" placeholder="Search…" autocomplete="off">
    <button type="submit">Search</button>
  </form>
</body></html>`;

/** Field named `login` but without a submit button (not a login). */
const NO_SUBMIT_HTML = `<!DOCTYPE html><html><body>
  <form><input type="text" name="login" id="login"></form>
</body></html>`;

const HELLOCSE_ENTRY: KdbxEntry = {
  title: 'HelloCSE',
  username: 'COMPANY/username',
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
  username: 'me@example.com',
  password: 's3cr3t!',
  url: 'https://www.dealabs.com',
  notes: '',
  tags: '',
  groupPath: '',
  favorite: false,
  entryType: '',
  otp: '',
};

/** Entry of another site: must stay behind "Show all entries". */
const GITHUB_ENTRY: KdbxEntry = {
  title: 'GitHub',
  username: 'me@github.com',
  password: 'gh-t0ken',
  url: 'https://github.com/login',
  notes: '',
  tags: 'dev',
  groupPath: 'Work',
  favorite: false,
  entryType: 'web',
  otp: '',
};

/**
 * Sign-up page: password **creation** fields (`autocomplete=new-password`),
 * never filled from a vault entry.
 */
const SIGNUP_HTML = `<!DOCTYPE html><html><body>
  <form>
    <input type="email" name="email" autocomplete="email">
    <input type="password" name="password" autocomplete="new-password">
    <input type="password" name="confirm_password" autocomplete="new-password">
    <button type="submit">Sign up</button>
  </form>
</body></html>`;

/**
 * Async API stub compatible with the polyfill (which may pass a callback) and
 * with direct Promise usage.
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
  /** Content of the simulated `storage.local` (assertable after the run). */
  storage: Record<string, unknown>;
  /** Messages sent to the background by the script (assertable). */
  sent: Array<{ type: string; nonce?: string; [k: string]: unknown }>;
  run(): void;
  /** Fires the registered `MutationObserver`s (simulates a DOM change). */
  pokeMutation(): void;
}

/**
 * Builds a "content script" runtime context for a given case.
 *
 * @param opts.storage initial values of `storage.local` (history per site,
 *   badge position…).
 */
function makeEnv(opts: {
  html: string;
  pageUrl: string;
  entries: KdbxEntry[];
  autofill: boolean;
  /** Simulates an iframe: `window.top !== window.self`. */
  subFrame?: boolean;
  /** Locked vault: GET_STATE closed, GET_ENTRIES empty. */
  locked?: boolean;
  /** Initial values of `storage.local`. */
  storage?: Record<string, unknown>;
  /** Builds the DOM (shadow roots…) before the script runs. */
  before?: (document: any, window: any) => void;
}): Env {
  const { window, document } = parseHTML(opts.html);

  /** `src/content.ts` bundle as an IIFE (in memory, like the real build). */
  const listeners: Array<(msg: unknown) => Promise<unknown> | undefined> = [];
  const shadowRoots: any[] = [];
  /** `MutationObserver` callbacks: replayable to simulate a moving DOM. */
  const observers: Array<() => void> = [];

  // `attachShadow({mode:'closed'})` is not inspectable: `open` is forced.
  const proto = document.createElement('div').constructor.prototype;
  const origAttach = proto.attachShadow;
  proto.attachShadow = function (init: { mode: 'open' | 'closed' }) {
    const root = origAttach.call(this, { ...init, mode: 'open' });
    shadowRoots.push(root);
    return root;
  };

  /**
   * Layout simulation: linkedom has none, so without it the visibility guards
   * (`getClientRects`) would be unverifiable — and the content script would
   * filter nothing at all.
   *
   * Test convention:
   * - `data-hidden` (or an ancestor with `data-hidden`) → no rectangle
   *   (`display:none` equivalent);
   * - `style` containing `left:-9999px` → rectangle off screen to the left
   *   (classic honeypot);
   * - otherwise a normal 200 × 24 rectangle.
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
   * Minimal `getComputedStyle`: reads `-webkit-text-security` from the `style`
   * attribute, enough to cover `type=text` fields masked by CSS (banks, SPAs)
   * that `type=password` does not reveal.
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
  /** Messages sent to the background (assertable: offer/accept protocol). */
  const sent: Array<{ type: string; nonce?: string; [k: string]: unknown }> = [];
  /** Simulated `storage.local`: a real in-memory map, assertable. */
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
          // `get()` = everything, `get('k')` / `get(['a','b'])` = the requested keys.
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

  // Script `window`: `top === self` in the primary frame, a distinct `top` in
  // an iframe (like in a real browser).
  //
  // Timers are `unref`ed: a panel interval (TOTP countdown) must not keep the
  // test process alive.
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
    // Simulated viewport (the content script clamps the badge and the panel).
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
        // The polyfill requires `chrome.runtime.id` to load, then uses
        // `browser` as is (Firefox path): no callback wrapper.
        chrome: { runtime: { id: 'test' } },
        // `location` complet (origin/hostname…) : la capture s'en sert.
        location: {
          href: opts.pageUrl,
          origin: new URL(opts.pageUrl).origin,
          hostname: new URL(opts.pageUrl).hostname,
          protocol: new URL(opts.pageUrl).protocol,
          pathname: new URL(opts.pageUrl).pathname,
          search: new URL(opts.pageUrl).search,
        },
        navigator: { userAgent: 'node' },
        // The in-page generator uses `crypto.getRandomValues` (Web Crypto).
        crypto: globalThis.crypto,
        // Globals texte standard du navigateur (aussi présents dans un content
        // script réel) : utilisés notamment par l'empreinte de déduplication
        // des captures de login.
        TextEncoder: globalThis.TextEncoder,
        TextDecoder: globalThis.TextDecoder,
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
        HTMLFormElement: window.HTMLFormElement,
      };
      sandbox.globalThis = sandbox;
      vm.createContext(sandbox);
      vm.runInContext(CONTENT_BUNDLE, sandbox, { filename: 'content.js' });
    },
  };
}

/** Lets the script Promises resolve. */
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

/** Simulates typing into a field (value + `input` event). */
const type = (env: Env, el: any, value: string): void => {
  el.value = value;
  el.dispatchEvent(new env.window.Event('input', { bubbles: true }));
};

/** Simulates a key press (`keydown` with the `key` property). */
const press = (env: Env, el: any, key: string): void => {
  const ev = new env.window.Event('keydown', { bubbles: true, cancelable: true });
  (ev as any).key = key;
  el.dispatchEvent(ev);
};

async function main(): Promise<void> {
  CONTENT_BUNDLE = await bundleContent();

  // ── 1. Autofill enabled, matching URL ──────────────────────────────────
  console.log('autofill enabled, matching URL:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    const user = env.document.querySelector('input[name=username]');
    check('password filled', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
    check('username filled', user.value === 'me@example.com', `value=${JSON.stringify(user.value)}`);

    const host = env.document.querySelector('mp-autofill-host');
    check('badge mounted', !!host && host.style.display === 'block');
    const label = env.shadowRoots[0]?.querySelector('.badge')?.textContent ?? '';
    // "Rempli" is the French fallback of `src/content.ts` (the i18n stub is empty).
    check('badge says "Rempli"', /Rempli/.test(label), `label=${JSON.stringify(label)}`);

    // Keyboard shortcut: the background broadcasts FILL_ENTRY to every frame.
    pass.value = '';
    user.value = '';
    const res = (await env.listeners[0]?.({ type: 'FILL_ENTRY', entry: ENTRY })) as {
      filled?: boolean;
    };
    check('FILL_ENTRY fills', res?.filled === true && pass.value === 's3cr3t!', JSON.stringify(res));

    const ping = (await env.listeners[0]?.({ type: 'PING_FORM' })) as { hasForm?: boolean };
    check('PING_FORM answers hasForm', ping?.hasForm === true, JSON.stringify(ping));

    // Keyboard shortcut, phase 1: secret-free offer → the primary frame accepts
    // through FILL_ACCEPT (the background then sends the entry back, targeted).
    const offer = (await env.listeners[0]?.({ type: 'FILL_OFFER', nonce: 'n-test' })) as {
      accepted?: boolean;
    };
    check('FILL_OFFER → offer accepted', offer?.accepted === true, JSON.stringify(offer));
    check(
      'FILL_ACCEPT sent with the offer nonce',
      env.sent.some((m) => m.type === 'FILL_ACCEPT' && m.nonce === 'n-test'),
      JSON.stringify(env.sent.filter((m) => m.type === 'FILL_ACCEPT')),
    );
  }

  // ── 2. Autofill enabled, unknown site ─────────────────────────────────────
  console.log('autofill enabled, non-matching URL:');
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
    check('nothing filled', pass.value === '', `value=${JSON.stringify(pass.value)}`);

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();

    const panel = shadow.querySelector('.panel');
    check('panel open', panel.style.display === 'block');
    const empty = panel.querySelector('.empty')?.textContent ?? '';
    // French fallback from `src/content.ts`.
    check('"Aucune entrée" (no entry for this site) message', /Aucune entrée/.test(empty), JSON.stringify(empty));

    const more = panel.querySelector('.more');
    check(
      '"Show all entries" button with the count',
      !!more && /\(1\)/.test(more.textContent),
      more?.textContent,
    );
    click(env, more);
    await tick();
    const items = panel.querySelectorAll('.item');
    check(
      'the other entries appear after the click',
      items.length === 1 && !panel.querySelector('.more'),
      `items=${items.length}`,
    );
  }

  // ── 2bis. Cross-site fill: a second explicit confirmation is required ────
  // Clicking an entry of ANOTHER site ("show all" list) must not fill on a
  // single click (UI redressing): a confirmation banner appears, Cancel
  // fills nothing, "Fill anyway" fills.
  console.log('cross-site fill confirmation:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://site-inconnu.test/',
      entries: [ENTRY], // entry for bank.example
      autofill: false,
    });
    env.run();
    await tick();
    const pass = env.document.querySelector('input[type=password]');
    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const panel = shadow.querySelector('.panel');
    click(env, panel.querySelector('.more'));
    await tick();
    click(env, panel.querySelector('.item'));
    await tick();
    const confirmBox = panel.querySelector('.confirm-fill');
    check('confirmation shown for a cross-site entry', !!confirmBox);
    check(
      'nothing filled before confirmation',
      pass.value === '',
      `value=${JSON.stringify(pass.value)}`,
    );
    // Cancel → nothing filled, banner dismissed.
    click(env, confirmBox.querySelector('.cancel'));
    await tick();
    check('cancel dismisses the confirmation', !panel.querySelector('.confirm-fill'));
    check('cancel fills nothing', pass.value === '', `value=${JSON.stringify(pass.value)}`);
    // Click again → confirmation → "Fill anyway" → filled.
    click(env, panel.querySelector('.item'));
    await tick();
    click(env, panel.querySelector('.confirm-fill .danger'));
    await tick();
    check(
      'explicit confirmation fills',
      pass.value === 's3cr3t!',
      `value=${JSON.stringify(pass.value)}`,
    );
  }

  // ── 3. Autofill disabled (default) ────────────────────────────────────────
  console.log('autofill disabled (default):');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: false,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    check('nothing filled without a click', pass.value === '', `value=${JSON.stringify(pass.value)}`);

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const items = shadow.querySelectorAll('.panel .item');
    check('the panel lists the matching entry', items.length === 1, `items=${items.length}`);
    click(env, items[0]);
    await tick();
    check('click on the entry → fields filled', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
  }

  // ── 4. An input in progress is never overwritten ────────────────────────
  console.log('input in progress + autofill enabled:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.document.querySelector('input[type=password]').value = 'typed-by-hand';
    env.run();
    await tick();
    const pass = env.document.querySelector('input[type=password]');
    check(
      'the user input is preserved',
      pass.value === 'typed-by-hand',
      `value=${JSON.stringify(pass.value)}`,
    );
  }

  // ── 5. Third-party sub-frame: never the host site credentials ───────────
  console.log('third-party iframe on the bank site:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      // Primary frame = bank.example, iframe = attacker.test (it is the one with
      // a form, so it is "primary" and shows the badge).
      pageUrl: 'https://attacker.test/capture',
      entries: [ENTRY], // entry for bank.example
      autofill: true,
      subFrame: true,
    });
    env.run();
    await tick();

    const pass = env.document.querySelector('input[type=password]');
    check(
      'no autofill inside the iframe',
      pass.value === '',
      `value=${JSON.stringify(pass.value)}`,
    );

    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const panel = shadow.querySelector('.panel');
    const items = panel.querySelectorAll('.item');
    check(
      'the host site entry is not offered first',
      items.length === 0 && /Aucune entrée/.test(panel.querySelector('.empty')?.textContent ?? ''),
      `items=${items.length}`,
    );

    const res = (await env.listeners[0]?.({ type: 'FILL_ENTRY', entry: ENTRY })) as {
      filled?: boolean;
    };
    check(
      'FILL_ENTRY refuses an entry from another site',
      res?.filled === false && pass.value === '',
      JSON.stringify(res),
    );
  }

  // ── 6. "Username only" step (two-step login) ────────────────────────────
  // Many sites (Google, Microsoft, Dealabs…) first show only an e-mail field,
  // the password coming at the next step: without a `type=password` field the
  // badge stayed invisible and nothing was filled.
  console.log('username-only step (two-step):');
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
      'username filled without a password field',
      user.value === 'me@example.com',
      `value=${JSON.stringify(user.value)}`,
    );
    const host = env.document.querySelector('mp-autofill-host');
    check('badge mounted', !!host && host.style.display === 'block');

    // The password appears (same URL): the DOM observation restarts the fill,
    // which this time completes the password field.
    const pass = env.document.createElement('input');
    pass.setAttribute('type', 'password');
    pass.setAttribute('name', 'password');
    env.document.body.appendChild(pass);
    env.pokeMutation();
    await new Promise((r) => setTimeout(r, 300));
    check(
      'password filled at the next step',
      pass.value === 's3cr3t!',
      `value=${JSON.stringify(pass.value)}`,
    );
    check(
      'username not overwritten at the second step',
      user.value === 'me@example.com',
      `value=${JSON.stringify(user.value)}`,
    );

    // A username field cleared by the page is not re-filled in a loop.
  }

  // ── 6b. No re-fill loop of the username-only field ──────────────────────
  console.log('username only, field cleared by the page:');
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
    check('first fill', user.value === 'me@example.com', `value=${JSON.stringify(user.value)}`);
    user.value = '';
    env.pokeMutation();
    await new Promise((r) => setTimeout(r, 300));
    check('no re-fill loop', user.value === '', `value=${JSON.stringify(user.value)}`);
  }

  // ── 7. Newsletter: `autocomplete=email` triggers nothing ─────────────────
  console.log('sign-up form (false positive):');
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
    check('nothing filled', mail.value === '', `value=${JSON.stringify(mail.value)}`);
    const host = env.document.querySelector('mp-autofill-host');
    check('no badge', !host || host.style.display === 'none', `display=${host?.style?.display}`);
  }

  // ── 8. Username already typed by the user: never overwritten ────────────
  console.log('username already typed in:');
  {
    const env = makeEnv({
      html: LOGIN_STEP1_HTML.replace('name="identity"', 'name="identity" value="typed-by-hand"'),
      pageUrl: 'https://www.dealabs.com/',
      entries: [DEALABS_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const user = env.document.querySelector('input[name=identity]');
    check('input preserved', user.value === 'typed-by-hand', `value=${JSON.stringify(user.value)}`);
  }

  // ── 9. Username-only step, manual fill through the badge ────────────────
  console.log('username-only step, manual fill:');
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
    check('the panel lists the matching entry', items.length === 1, `items=${items.length}`);
    click(env, items[0]);
    await tick();
    const user = env.document.querySelector('input[name=identity]');
    check(
      'click on the entry → username filled',
      user.value === 'me@example.com',
      `value=${JSON.stringify(user.value)}`,
    );
  }

  // ── 10. Step 1 of hellocse.fr: `name=login`, no `autocomplete` ──────────
  console.log('username step without autocomplete (hellocse):');
  {
    const env = makeEnv({
      html: HELLOCSE_HTML,
      pageUrl: 'https://www.hellocse.fr/signin',
      entries: [HELLOCSE_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();

    const login = env.document.querySelector('input[name=login]');
    check(
      'username filled',
      login.value === 'COMPANY/username',
      `value=${JSON.stringify(login.value)}`,
    );
    const host = env.document.querySelector('mp-autofill-host');
    check('badge mounted', !!host && host.style.display === 'block');

    // The password field arrives at step 2, in the same document.
    const pass = env.document.createElement('input');
    pass.setAttribute('type', 'password');
    pass.setAttribute('name', 'password');
    env.document.querySelector('form').appendChild(pass);
    env.pokeMutation();
    await new Promise((r) => setTimeout(r, 300));
    check('password filled afterwards', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
  }

  // ── 11. False positives: search, and a `login` field without submit ─────
  console.log('forms that are not logins:');
  {
    const env = makeEnv({
      html: SEARCH_HTML,
      pageUrl: 'https://www.hellocse.fr/signin',
      entries: [HELLOCSE_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const q = env.document.querySelector('input[name=q]');
    check('search: nothing filled', q.value === '', `value=${JSON.stringify(q.value)}`);
    check('search: no badge', !env.document.querySelector('mp-autofill-host'));
  }
  {
    const env = makeEnv({
      html: NO_SUBMIT_HTML,
      pageUrl: 'https://www.hellocse.fr/signin',
      entries: [HELLOCSE_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const login = env.document.querySelector('input[name=login]');
    check('without a submit button: nothing filled', login.value === '', `value=${JSON.stringify(login.value)}`);
    check('without a submit button: no badge', !env.document.querySelector('mp-autofill-host'));
  }

  // ── 12. Search inside the "Choose an entry" panel ───────────────────────
  console.log('search inside the panel:');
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
    check('search field present', !!search);
    // French fallback from `src/content.ts`.
    check(
      'translated placeholder (French fallback)',
      search?.getAttribute('placeholder') === 'Rechercher une entrée…',
      search?.getAttribute('placeholder'),
    );
    check('initial list = entries of the site', items().length === 1, `items=${items().length}`);
    check('"all entries" button present', !!shadow.querySelector('.panel .more'));

    // Search: reaches an entry still collapsed behind "Show all".
    type(env, search, 'hub');
    await tick();
    check(
      'search → collapsed entry found',
      items().length === 1 && /GitHub/.test(items()[0].textContent),
      items().map((i) => i.textContent).join(' | '),
    );
    check('"all entries" button hidden during the search', !shadow.querySelector('.panel .more'));

    // No result.
    type(env, search, 'zzz');
    await tick();
    check(
      '"Aucune entrée ne correspond" message',
      /Aucune entrée ne correspond/.test(shadow.querySelector('.panel .empty')?.textContent ?? ''),
      shadow.querySelector('.panel .empty')?.textContent,
    );

    // Clearing the query brings the initial list back.
    type(env, search, '');
    await tick();
    check('query cleared → initial list', items().length === 1, `items=${items().length}`);

    // Enter = fills the first match (search + validation).
    type(env, search, 'hub');
    press(env, search, 'Enter');
    await tick();
    const user = env.document.querySelector('input[name=identity]');
    check('Enter → fills the first match', user.value === 'me@github.com', `value=${JSON.stringify(user.value)}`);
    check(
      'the panel closes after filling',
      shadow.querySelector('.panel').style.display === 'none',
      shadow.querySelector('.panel').style.display,
    );

    // Arrows: the selection is visual and drives Enter.
    env.document.querySelector('input[name=identity]').value = '';
    await openPanel();
    const search2 = shadow.querySelector('.search');
    check('query reset on reopening', search2.value === '', `value=${JSON.stringify(search2.value)}`);
    type(env, search2, 'me');
    await tick();
    check('two matches', items().length === 2, `items=${items().length}`);
    press(env, search2, 'ArrowDown');
    press(env, search2, 'ArrowDown');
    check(
      'second entry highlighted',
      shadow.querySelectorAll('.panel .item')[1]?.classList?.contains('sel') === true,
      shadow.querySelectorAll('.panel .item')[1]?.className,
    );
    press(env, search2, 'Enter');
    await tick();
    check(
      'Enter fills the highlighted entry',
      env.document.querySelector('input[name=identity]').value === 'me@github.com',
      env.document.querySelector('input[name=identity]').value,
    );

    // Escape closes without filling anything.
    env.document.querySelector('input[name=identity]').value = '';
    await openPanel();
    press(env, shadow.querySelector('.search'), 'Escape');
    await tick();
    check('Escape closes the panel', shadow.querySelector('.panel').style.display === 'none');
    check(
      'Escape fills nothing',
      env.document.querySelector('input[name=identity]').value === '',
      env.document.querySelector('input[name=identity]').value,
    );
  }

  // ── 13. Hidden fields: a honeypot never receives the password ───────────
  console.log('hidden fields (honeypot):');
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

    // Autofill.
    const auto = makeEnv({
      html,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    auto.run();
    await tick();
    const a = fields(auto);
    check('off screen: not filled', a.offScreen.value === '', `value=${JSON.stringify(a.offScreen.value)}`);
    check('display:none: not filled', a.hidden.value === '', `value=${JSON.stringify(a.hidden.value)}`);
    check('visible field: filled', a.pass.value === 's3cr3t!', `value=${JSON.stringify(a.pass.value)}`);
    check('username filled', a.user.value === 'me@example.com', `value=${JSON.stringify(a.user.value)}`);

    // Click on an entry: same guard (the manual fill was the path that sent the
    // password to an invisible field).
    const manual = makeEnv({
      html,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: false,
    });
    manual.run();
    await tick();
    const m = fields(manual);
    const badge = manual.shadowRoots.find((r) => r.querySelector('.badge'));
    check('badge mounted', !!badge);
    click(manual, badge?.querySelector('.badge'));
    await tick();
    click(manual, badge?.querySelector('.panel .item'));
    await tick();
    check('click: off screen not filled', m.offScreen.value === '', `value=${JSON.stringify(m.offScreen.value)}`);
    check('click: display:none not filled', m.hidden.value === '', `value=${JSON.stringify(m.hidden.value)}`);
    check('click: visible field filled', m.pass.value === 's3cr3t!', `value=${JSON.stringify(m.pass.value)}`);
  }

  // ── 14. Password creation: never autofilled ─────────────────────────────
  console.log('sign-up form:');
  {
    const signup = `<!DOCTYPE html><html><body>
      <form>
        <input type="password" name="new" autocomplete="new-password">
        <input type="password" name="confirm" autocomplete="new-password">
        <button type="submit">Create my account</button>
      </form>
    </body></html>`;
    const env = makeEnv({
      html: signup,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    // The badge appears: the panel offers to **generate** a password to fill it
    // (never a vault value).
    check('badge present (generator)', !!env.document.querySelector('mp-autofill-host'));
    check(
      'no password filled',
      env.document.querySelector('input[name=new]').value === '' &&
        env.document.querySelector('input[name=confirm]').value === '',
    );

    // With a username: the badge appears (one may want the address), but the
    // `new-password` fields stay untouched.
    const withId = `<!DOCTYPE html><html><body>
      <form>
        <input type="email" name="email" autocomplete="username">
        <input type="password" name="new" autocomplete="new-password">
        <button type="submit">Create my account</button>
      </form>
    </body></html>`;
    const env2 = makeEnv({
      html: withId,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    env2.run();
    await tick();
    check('badge present', !!env2.document.querySelector('mp-autofill-host'));
    check(
      'address filled',
      env2.document.querySelector('input[name=email]').value === 'me@example.com',
      env2.document.querySelector('input[name=email]').value,
    );
    check(
      'new password untouched',
      env2.document.querySelector('input[name=new]').value === '',
      env2.document.querySelector('input[name=new]').value,
    );
  }

  // ── 15. Form inside a shadow root (web component) ───────────────────────
  console.log('form inside a shadow root:');
  {
    const FORM_HTML = `<form>
      <input type="text" name="username" autocomplete="username">
      <input type="password" name="password">
      <button type="submit">Sign in</button>
    </form>`;

    // (a) shadow root present on load (component already "upgraded").
    const env = makeEnv({
      html: '<!DOCTYPE html><html><body><x-login></x-login></body></html>',
      pageUrl: 'https://bank.example/login',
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
      'password filled',
      root.querySelector('input[name=password]').value === 's3cr3t!',
      root.querySelector('input[name=password]').value,
    );
    check(
      'username filled',
      root.querySelector('input[name=username]').value === 'me@example.com',
      root.querySelector('input[name=username]').value,
    );
    check('badge mounted', !!env.document.querySelector('mp-autofill-host'));

    // (b) shadow root built after the fact, host inserted by a framework: the
    // root is discovered on the next refresh and observed.
    const late = makeEnv({
      html: '<!DOCTYPE html><html><body><div id="app"></div></body></html>',
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    late.run();
    await tick();
    check('before: no badge', !late.document.querySelector('mp-autofill-host'));

    const host = late.document.createElement('x-late');
    late.document.querySelector('#app').appendChild(host);
    host.attachShadow({ mode: 'open' }).innerHTML = FORM_HTML;
    late.pokeMutation();
    await new Promise((r) => setTimeout(r, 350));
    check('after: badge mounted', !!late.document.querySelector('mp-autofill-host'));
    check(
      'after: password filled',
      host.shadowRoot.querySelector('input[name=password]').value === 's3cr3t!',
      host.shadowRoot.querySelector('input[name=password]').value,
    );
  }

  // ── 15b. Nested shadow roots (component inside a component) ─────────────
  console.log('form inside nested shadow roots:');
  {
    const INNER_FORM = `<form>
      <input type="text" name="username" autocomplete="username">
      <input type="password" name="password">
    </form>`;
    const env = makeEnv({
      html: '<!DOCTYPE html><html><body><x-outer></x-outer></body></html>',
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
      before(document) {
        const outer = document.querySelector('x-outer');
        const outerRoot = outer.attachShadow({ mode: 'open' });
        const inner = document.createElement('x-inner');
        outerRoot.appendChild(inner);
        inner.attachShadow({ mode: 'open' }).innerHTML = INNER_FORM;
      },
    });
    env.run();
    await tick();
    const innerRoot = env.document
      .querySelector('x-outer')
      .shadowRoot.querySelector('x-inner').shadowRoot;
    check('badge mounted', !!env.document.querySelector('mp-autofill-host'));
    check(
      'nested: password filled',
      innerRoot.querySelector('input[name=password]').value === 's3cr3t!',
      innerRoot.querySelector('input[name=password]').value,
    );
    check(
      'nested: username filled',
      innerRoot.querySelector('input[name=username]').value === 'me@example.com',
      innerRoot.querySelector('input[name=username]').value,
    );
  }

  // ── 16. Password masked by CSS (`type=text` + -webkit-text-security) ────
  console.log('password masked by CSS:');
  {
    const env = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="login" autocomplete="username">
          <input type="text" name="pass" style="-webkit-text-security: disc">
          <button type="submit">Sign in</button>
        </form>
      </body></html>`,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const pass = env.document.querySelector('input[name=pass]');
    check('badge mounted', !!env.document.querySelector('mp-autofill-host'));
    check('CSS-masked password filled', pass.value === 's3cr3t!', `value=${JSON.stringify(pass.value)}`);
    check(
      'username filled',
      env.document.querySelector('input[name=login]').value === 'me@example.com',
      env.document.querySelector('input[name=login]').value,
    );
  }

  // ── 17. TOTP codes (2FA) ────────────────────────────────────────────────
  console.log('one-time codes:');
  {
    const OTP_URI = 'otpauth://totp/Bank:me@example.com?secret=JBSWY3DPEHPK3PXP';
    const OTP_ENTRY: KdbxEntry = { ...ENTRY, otp: OTP_URI };
    /** Accepted codes: the current window, allowing for the switch to the next one. */
    const accepted = (): string[] => {
      const config = parseOtp(OTP_URI);
      if (!config) return [];
      const now = Math.floor(Date.now() / 1000);
      return [now, now - 1, now + 1].map((t) => totpCodeAt(config, t));
    };

    // (a) Explicit `autocomplete=one-time-code` field: filled without a click.
    const env = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="username" autocomplete="username">
          <input type="password" name="password">
          <input type="text" name="code" autocomplete="one-time-code" inputmode="numeric">
          <button type="submit">Sign in</button>
        </form>
      </body></html>`,
      pageUrl: 'https://bank.example/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const code = env.document.querySelector('input[name=code]');
    check(
      'code filled automatically',
      /^\d{6}$/.test(code.value) && accepted().includes(code.value),
      `value=${JSON.stringify(code.value)}`,
    );
    check(
      'code written without spaces',
      !/\s/.test(code.value),
      `value=${JSON.stringify(code.value)}`,
    );

    // (b) Guessed field (`name=otp_code`, no autocomplete): autofill stays
    // cautious — the code is only offered in the panel.
    const heuristic = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="username" autocomplete="username">
          <input type="password" name="password">
          <input type="text" name="otp_code" inputmode="numeric" maxlength="6">
          <button type="submit">Sign in</button>
        </form>
      </body></html>`,
      pageUrl: 'https://bank.example/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    heuristic.run();
    await tick();
    const guessed = heuristic.document.querySelector('input[name=otp_code]');
    check(
      'guessed field: no autofill',
      guessed.value === '',
      `value=${JSON.stringify(guessed.value)}`,
    );
    check(
      'username + password filled',
      heuristic.document.querySelector('input[name=password]').value === 's3cr3t!',
    );

    const shadow = heuristic.shadowRoots.find((r) => r.querySelector('.badge'));
    click(heuristic, shadow?.querySelector('.badge'));
    await tick();
    const row = shadow?.querySelector('.panel .otp');
    check('"code" row offered in the panel', !!row);
    check(
      'code displayed (grouped)',
      /^\d{3} \d{3}$/.test(row?.querySelector('code')?.textContent ?? ''),
      row?.querySelector('code')?.textContent,
    );
    click(heuristic, row);
    await tick();
    check(
      'click on the row → code filled',
      accepted().includes(guessed.value),
      `value=${JSON.stringify(guessed.value)}`,
    );

    // (c) Entry without a secret: no "code" row (nothing invented).
    const noOtp = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="username" autocomplete="username">
          <input type="password" name="password">
          <input type="text" name="otp_code" inputmode="numeric">
          <button type="submit">Sign in</button>
        </form>
      </body></html>`,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: false,
    });
    noOtp.run();
    await tick();
    const shadow3 = noOtp.shadowRoots.find((r) => r.querySelector('.badge'));
    click(noOtp, shadow3?.querySelector('.badge'));
    await tick();
    check('entry without 2FA: no "code" row', !shadow3?.querySelector('.panel .otp'));

    // (d) "Code only" page (step 2): the explicit field is filled even without a
    // username/password form.
    const step2 = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form>
          <input type="text" name="code" autocomplete="one-time-code" inputmode="numeric">
          <button type="submit">Submit</button>
        </form>
      </body></html>`,
      pageUrl: 'https://bank.example/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    step2.run();
    await tick();
    const step2Code = step2.document.querySelector('input[name=code]');
    check(
      'step 2: code filled',
      accepted().includes(step2Code.value),
      `value=${JSON.stringify(step2Code.value)}`,
    );

    // (e) Page without a login form, code field only *guessed*: the badge is
    // there (the code can be read and copied) but nothing is written without a
    // click — a "code" field is not necessarily a 2FA field.
    const guessedOnly = makeEnv({
      html: `<!DOCTYPE html><html><body>
        <form><input type="text" name="otp_code" inputmode="numeric" maxlength="6"></form>
      </body></html>`,
      pageUrl: 'https://bank.example/login',
      entries: [OTP_ENTRY],
      autofill: true,
    });
    guessedOnly.run();
    await tick();
    const only = guessedOnly.document.querySelector('input[name=otp_code]');
    check('guessed field alone: badge present', !!guessedOnly.document.querySelector('mp-autofill-host'));
    check('guessed field alone: nothing filled', only.value === '', `value=${JSON.stringify(only.value)}`);
  }

  // ── 18. Generate and fill (password creation page) ─────────────────────
  console.log('in-page generator:');
  {
    const env = makeEnv({
      html: SIGNUP_HTML,
      pageUrl: 'https://bank.example/signup',
      entries: [ENTRY],
      autofill: true,
    });
    env.run();
    await tick();
    const host = env.document.querySelector('mp-autofill-host');
    const shadow = env.shadowRoots[0];
    check('badge present on the sign-up page', !!host);

    // The panel opens: a "Generate and fill" row (no login entries: the form
    // has no regular password field).
    click(env, shadow.querySelector('.badge'));
    await tick();
    const gen = shadow.querySelector('.gen');
    check('"Generate and fill" row present', !!gen);

    // Click: both new-password fields receive the same generated password
    // (20 characters), the panel closes, the badge confirms.
    click(env, gen);
    await tick();
    const pw1 = env.document.querySelector('input[name=password]').value;
    const pw2 = env.document.querySelector('input[name=confirm_password]').value;
    check('two fields filled with the same password', pw1.length === 20 && pw1 === pw2, `pw1=${pw1}`);
    check('panel closed', shadow.querySelector('.panel').style.display === 'none');
    // French fallback from `src/content.ts`.
    check('"✓ Généré" badge', shadow.querySelector('.badge').textContent.includes('Généré'));
  }

  // ── 19. Last entry used per site ────────────────────────────────────────
  console.log('last entry per site:');
  {
    // History: "Bank pro" was used on bank.example/login.
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY, ENTRY2],
      autofill: true,
      storage: {
        lastUsedBySite: {
          'https://bank.example/login': { username: 'pro@example.com', at: 1234 },
        },
      },
    });
    env.run();
    await tick();
    const u = env.document.querySelector('input[name=username]');
    const p = env.document.querySelector('input[name=password]');
    check(
      'fill: the most recent one for this site',
      u.value === 'pro@example.com' && p.value === 'pr0-s3cr3t!',
      `u=${u.value} p=${p.value}`,
    );

    // Panel: the most recent first, the other behind.
    const env2 = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY, ENTRY2],
      autofill: false,
      storage: {
        lastUsedBySite: {
          'https://bank.example/login': { username: 'pro@example.com', at: 1234 },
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
      'panel: the most recent at the top',
      items[0].includes('Bank pro') && items[1].includes('Bank'),
      JSON.stringify(items),
    );
  }

  // ── 20. Type and favorite in the panel ──────────────────────────────────
  console.log('type and favorite in the panel:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY, ENTRY2],
      autofill: false,
    });
    env.run();
    await tick();
    const shadow = env.shadowRoots[0];
    click(env, shadow.querySelector('.badge'));
    await tick();
    const items = [...shadow.querySelectorAll('.panel .item')];
    // ENTRY (web, not a favorite): 🌐 icon, no star.
    check('type icon present', items[0].querySelector('.type')?.textContent === '🌐');
    check('no star when not a favorite', items[0].querySelector('.fav') === null);
    // ENTRY2 (bankAccount, favorite): 🏦 icon + star.
    check('bank account icon', items[1].querySelector('.type')?.textContent === '🏦');
    check('favorite star', (items[1].querySelector('.fav')?.textContent ?? '').includes('★'));
  }

  // ── 21. Badge: drag and drop and reset ──────────────────────────────────
  console.log('draggable badge:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: false,
    });
    env.run();
    await tick();
    const host = env.document.querySelector('mp-autofill-host');
    const shadow = env.shadowRoots[0];
    const badge = shadow.querySelector('.badge');

    // Grabbing the badge (pointerdown), moving, releasing.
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

    check('badge moved (left)', host.style.left === '30px', `left=${host.style.left}`);
    check('badge moved (top)', host.style.top === '20px', `top=${host.style.top}`);
    check('position persisted', JSON.stringify(env.storage.badgePosition) === JSON.stringify({ x: 30, y: 20 }));

    // The click following the drag is ignored (the panel does not open).
    click(env, badge);
    await tick();
    check(
      'click after the drag ignored',
      shadow.querySelector('.panel').style.display === 'none',
    );

    // Double-click: back to the default position (bottom right, CSS).
    badge.dispatchEvent(new env.window.Event('dblclick', { bubbles: true }));
    await tick();
    check('double-click: left reset', host.style.left === '', `left=${host.style.left}`);
    check('double-click: position removed', !('badgePosition' in env.storage));
  }

  // ── Locked vault: clicking the badge opens the unlock window ────────────
  console.log('locked vault (badge click):');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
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
      'locked badge click → OPEN_UNLOCK_WINDOW sent',
      env.sent.some((m) => m.type === 'OPEN_UNLOCK_WINDOW'),
      JSON.stringify(env.sent.map((m) => m.type)),
    );
    check('panel closed, badge restored', shadow.querySelector('.panel').style.display === 'none');
  }

  // ── Capture : soumission d'un formulaire → CAPTURED_LOGIN ────────────────
  console.log('login capture on submit:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [],
      autofill: false,
    });
    env.run();
    await tick();
    const doc = env.document;
    (doc.querySelector('input[name="username"]') as HTMLInputElement).value = 'newuser@example.com';
    (doc.querySelector('input[name="password"]') as HTMLInputElement).value = 'brand-new-pw';
    doc.querySelector('form')!.dispatchEvent(
      new env.window.Event('submit', { bubbles: true, cancelable: true }),
    );
    await tick();
    const cap = env.sent.find((m) => m.type === 'CAPTURED_LOGIN') as
      | { capture?: Record<string, string> }
      | undefined;
    check('unknown login submitted → CAPTURED_LOGIN sent', !!cap, JSON.stringify(env.sent.map((m) => m.type)));
    check(
      'capture carries site/user/password/origin',
      cap?.capture?.username === 'newuser@example.com' &&
        cap?.capture?.password === 'brand-new-pw' &&
        cap?.capture?.url === 'https://bank.example' &&
        cap?.capture?.siteTitle === 'bank.example',
      JSON.stringify(cap?.capture),
    );

    // Même formulaire re-soumis : pas de doublon.
    doc.querySelector('form')!.dispatchEvent(
      new env.window.Event('submit', { bubbles: true, cancelable: true }),
    );
    await tick();
    check(
      're-submit → no duplicate capture',
      env.sent.filter((m) => m.type === 'CAPTURED_LOGIN').length === 1,
    );
  }

  // ── Capture ignorée : login déjà au coffre ────────────────────────────────
  console.log('no capture for a known login:');
  {
    const env = makeEnv({
      html: LOGIN_HTML,
      pageUrl: 'https://bank.example/login',
      entries: [ENTRY],
      autofill: false,
    });
    env.run();
    await tick();
    const doc = env.document;
    (doc.querySelector('input[name="username"]') as HTMLInputElement).value = ENTRY.username;
    (doc.querySelector('input[name="password"]') as HTMLInputElement).value = 'different-pw';
    doc.querySelector('form')!.dispatchEvent(
      new env.window.Event('submit', { bubbles: true, cancelable: true }),
    );
    await tick();
    check(
      'known username → no CAPTURED_LOGIN (édité via le crayon)',
      !env.sent.some((m) => m.type === 'CAPTURED_LOGIN'),
      JSON.stringify(env.sent.map((m) => m.type)),
    );
  }

  if (failures > 0) {
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  console.log('\n✓ content script: DOM behaviour OK');
}

void main();
