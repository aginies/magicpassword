/**
 * DOM test of the popup / unlock window: runs the REAL `src/popup.ts` bundle in
 * a DOM (linkedom) built from the REAL `popup.html`, with extension API stubs.
 *
 * What is covered:
 * - the 2FA code inside the entry (rendering, current code, countdown,
 *   click → copy);
 * - the Favorites section, collapsed at the top;
 * - the entry list: type icon, favorite star (no group path), copy buttons as
 *   icons;
 * - the password generator (clipboard copy);
 * - dragging and dropping the `.mpvault` file (window mode).
 *
 * Accepted limitation: linkedom is not a browser (no CSS, simplified events).
 * This test covers the DOM logic, not the rendering.
 *
 * Usage: npx tsx test/popup_dom.test.ts
 */

import vm from 'node:vm';
import { readFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import * as esbuild from 'esbuild';
import { parseHTML } from 'linkedom';

import type { KdbxEntry } from '../src/kdbx/parser.js';
import { parseOtp, totpCodeAt } from '../src/totp.js';

/** Same grouping by three digits as the popup (`src/popup.ts`). */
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

/** The real `popup.html`, without the `<script>` tag (the bundle goes through vm). */
const POPUP_HTML = readFileSync(join(ROOT, 'popup.html'), 'utf8').replace(
  /<script\b[^>]*>[\s\S]*?<\/script>/g,
  '',
);

/** RFC 6238 test secret (SHA1, 6 digits, 30 s). */
const OTP_SECRET = 'JBSWY3DPEHPK3PXP';

const ENTRY_WEB: KdbxEntry = {
  title: 'Bank',
  username: 'me@example.com',
  password: 's3cr3t!',
  url: 'https://bank.example/login',
  notes: '',
  tags: '',
  groupPath: 'Websites/Bank',
  favorite: true,
  entryType: 'web',
  otp: `otpauth://totp/Bank:me@example.com?secret=${OTP_SECRET}&digits=6&period=30`,
  uuid: 'aaaaaaaaaaaaaaaaaaaaaa',
};

const ENTRY_PLAIN: KdbxEntry = {
  title: 'GitHub',
  username: 'me@github.com',
  password: 'gh-t0ken',
  url: 'https://github.com',
  notes: '',
  tags: 'dev',
  groupPath: '',
  favorite: false,
  entryType: '',
  otp: '',
  uuid: 'bbbbbbbbbbbbbbbbbbbbbb',
};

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
  /** Texts written into the simulated clipboard. */
  clipboard: string[];
  /** Content of the simulated `storage.local` (assertable after the run). */
  storage: Record<string, unknown>;
  /** Messages sent to the background (assertable: CLIPBOARD_COPIED…). */
  sent: Array<{ type: string }>;
  /** `patches` received by `SAVE_PATCH` (assertable push payloads). */
  patches: unknown[][];
  /** URLs passed to `windows.create` (assertable: settings page). */
  windowsCreated: string[];
  run(): void;
}

/**
 * Builds a "popup" runtime context for a given case.
 *
 * @param opts.view `window` (`?view=window`, dedicated window) or `popup`.
 * @param opts.open vault state on the background side (`GET_STATE`).
 */
function makeEnv(opts: {
  view: 'window' | 'popup';
  entries: KdbxEntry[];
  open: boolean;
  /** Initial content of `storage.local` (settings…). */
  storage?: Record<string, unknown>;
  /** Settings returned by `GET_SETTINGS` (source, server, token). */
  vaultSource?: 'local' | 'online';
  serverUrl?: string;
  email?: string;
  hasToken?: boolean;
  /** `SYNC_UNLOCK` returns an 'auth' error (expired/revoked token). */
  syncAuthFails?: boolean;
  /** Captured login handed back by `GET_PENDING_CAPTURE`. */
  pendingCapture?: { siteTitle: string; username: string; password: string; url: string } | null;
  /** Response of `SAVE_PATCH` (default: `{ ok: true, version: 2 }`). */
  savePatchResponse?: { ok: boolean; error?: string; lockedBy?: string };
  /** `lastSyncAt` (ms) returned by `GET_STATE` (last sync, top-bar label). */
  lastSyncAt?: number;
  /** Response of `SYNC_NOW` (default: `{ ok: true, version: 3, syncedAt: … }`). */
  syncNowResponse?: { ok: boolean; error?: string };
}): Env {
  const { window, document } = parseHTML(POPUP_HTML);
  const clipboard: string[] = [];
  const storage: Record<string, unknown> = { ...(opts.storage ?? {}) };
  const sent: Array<{ type: string }> = [];
  const windowsCreated: string[] = [];
  const noop = () => {};
  // Vault state on the background side: OPEN_VAULT flips it to open.
  let open = opts.open;
  // Session token state: LOCK purges it (see the LOCK case).
  let hasToken = opts.hasToken ?? false;
  // Pending capture (consumed by CLEAR_PENDING_CAPTURE) and push payloads.
  let pendingCaptureVar = opts.pendingCapture ?? null;
  const patches: unknown[][] = [];

  const api = {
    runtime: {
      id: 'test',
      getManifest: () => ({ version: '0.0.0-test' }),
      sendMessage: asyncStub((msgRaw: unknown) => {
        const msg = msgRaw as { type: string };
        sent.push(msg);
        switch (msg.type) {
          case 'GET_STATE':
            return {
              open,
              name: 'Test',
              count: opts.entries.length,
              lastSyncAt: opts.lastSyncAt,
            };
          case 'GET_ENTRIES':
            return { entries: opts.entries };
          case 'GET_SETTINGS':
            return {
              vaultSource: opts.vaultSource ?? 'local',
              autoLockMin: 5,
              serverUrl: opts.serverUrl ?? '',
              email: opts.email ?? '',
              hasToken,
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
            // Le jeton de session ne survit pas au verrouillage (il n'est
            // jamais persisté sur disque) : la prochaine ouverture redemande
            // le mot de passe serveur.
            hasToken = false;
            return { ok: true };
          case 'GET_PENDING_CAPTURE':
            return { ok: true, capture: pendingCaptureVar ?? undefined };
          case 'CLEAR_PENDING_CAPTURE':
            pendingCaptureVar = null;
            return { ok: true };
          case 'SAVE_PATCH':
            patches.push((msg as { patches?: unknown[] }).patches ?? []);
            return opts.savePatchResponse ?? { ok: true, version: 2 };
          case 'SYNC_NOW':
            return opts.syncNowResponse ?? { ok: true, version: 3, syncedAt: Date.now() };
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
    windows: { create: asyncStub((o: unknown) => { windowsCreated.push((o as { url?: string })?.url ?? ''); }) },
    commands: { getAll: asyncStub(() => []) },
    i18n: {
      getMessage: () => '',
      getUILanguage: () => 'fr-FR',
    },
  };

  // Timers are `unref`ed: the 2FA ticker (1 s) and the visual feedback (1.2 s)
  // must not keep the test process alive.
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
    patches,
    windowsCreated,
    run(): void {
      const sandbox: Record<string, unknown> = {
        window: windowStub,
        self: windowStub,
        document,
        browser: api,
        // The polyfill requires `chrome.runtime.id` to load, then uses
        // `browser` as is (Firefox path): no callback wrapper.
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
        // `URLSearchParams` / `URL`: web APIs missing from a bare vm context.
        URL,
        URLSearchParams,
        btoa,
        atob,
        // The generator uses `crypto.getRandomValues` (Web Crypto).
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

/** Lets the script Promises resolve. */
const tick = (): Promise<void> => new Promise((r) => setTimeout(r, 50));
/**
 * Waits for the search debounce (150 ms) to fire and the list to re-render.
 * Typing no longer re-renders synchronously: one render per burst of keys.
 */
const afterDebounce = (): Promise<void> =>
  new Promise((r) => setTimeout(r, 220));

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

  // ── 0. Locked view header: orange, not midnight blue ────────────────────
  // linkedom does not compute styles: the rules are checked in the real
  // stylesheet, and the state through the `locked` class on `<body>`.
  console.log('locked header:');
  {
    check('orange colour declared', /--locked:\s*#f97316/i.test(POPUP_HTML));
    check(
      '`body.locked header` rule in orange',
      /body\.locked header\s*\{[^}]*background:\s*var\(--locked\)/.test(POPUP_HTML),
    );
    check(
      'header text readable on the orange',
      /body\.locked header h1\s*\{[^}]*color:\s*var\(--locked-ink\)/.test(POPUP_HTML),
    );
    check('the HTML starts locked', /<body class="locked">/.test(POPUP_HTML));
  }

  // ── 1. Unlocked: 2FA code inside the entry ──────────────────────────────
  console.log('2FA codes (inside the entry):');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    // Vault open: midnight blue header (no `locked` class).
    check(
      'midnight blue header once unlocked',
      env.document.body.classList.contains('locked') === false,
    );
    // The 2FA code is no longer in a table at the top: it lives in the entry
    // that carries it (ENTRY_WEB). ENTRY_PLAIN has none.
    const codes = env.document.querySelectorAll('#entryList .entry .totp-code');
    check('one 2FA code per entry that has one', codes.length === 1, `codes=${codes.length}`);
    // The code lives on a dedicated line: last child of the entry, after the
    // main line (info + buttons) — never clamped/truncated.
    const codeLi = codes[0]?.parentElement;
    check(
      'code on a dedicated line below the info',
      codeLi?.classList.contains('entry') === true &&
        codeLi?.firstElementChild?.classList.contains('entry-main') === true &&
        codeLi?.lastElementChild === codes[0],
    );
    check(
      'the code is inside the "Bank" entry',
      /Bank/.test(codes[0]?.parentElement?.textContent ?? ''),
    );

    // Current code: recomputed here with the same module (cross-check of the
    // rendering, not of the crypto).
    const config = parseOtp(ENTRY_WEB.otp);
    const now = Math.floor(Date.now() / 1000);
    const code = totpCodeAt(config!, now);
    const codeText = codes[0]?.textContent ?? '';
    // The code is grouped by three digits ("704 502") for readability.
    check('current code displayed', codeText.includes(groupCode(code)), `code=${code} shown=${codeText}`);
    check('countdown displayed', /\d+ s/.test(codeText), codeText);

    // Click on the code → copy.
    codes[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('click → code copied', env.clipboard[0] === code, `clipboard=${env.clipboard[0]}`);
  }

  // ── 2. Unlocked: entry list (type, favorite) ────────────────────────────
  console.log('entry list:');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const items = env.document.querySelectorAll('#entryList .entry');
    check('two entries', items.length === 2, `items=${items.length}`);
    // ENTRY_WEB: web icon, favorite star; no group path displayed.
    check('type icon 🌐', items[0]?.querySelector('.type')?.textContent === '🌐');
    check('favorite star', (items[0]?.querySelector('.fav')?.textContent ?? '').includes('★'));
    check('no group path displayed', items[0]?.querySelector('.group') === null);
    // ENTRY_PLAIN: neither star nor group.
    check('no star when not a favorite', items[1]?.querySelector('.fav') === null);
    check('no group either', items[1]?.querySelector('.group') === null);
  }

  // ── 2b. Unlocked: Favorites section (collapsed at the top) ──────────────
  console.log('Favorites section:');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const section = env.document.getElementById('favSection');
    check('section visible (one entry is a favorite)', section.hidden === false);
    check('collapsed by default', section.open === false);
    const favs = env.document.querySelectorAll('#favList .entry');
    // Background distinct from regular entries: the CSS rule exists (linkedom
    // does not compute styles, the stylesheet is checked).
    check(
      'dedicated background for expanded favorites',
      /\.fav-section \.entry \{ background: #2b2a20; \}/.test(POPUP_HTML),
    );
    check('one favorite listed (ENTRY_WEB)', favs.length === 1, `favs=${favs.length}`);
    check('the favorite is "Bank"', /Bank/.test(favs[0]?.textContent ?? ''));

    // No favorite → section hidden.
    const env2 = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true });
    env2.run();
    await tick();
    check('hidden without a favorite', env2.document.getElementById('favSection').hidden === true);
  }

  // ── 3. Unlocked: password generator ─────────────────────────────────────
  console.log('generator:');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB], open: true });
    env.run();
    await tick();
    const btn = env.document.getElementById('generateBtn');
    check('button present', !!btn);
    check(
      '« Remplissage auto » checkbox left of the generator icon',
      btn.closest('.vault-name') !== null &&
        btn.previousElementSibling?.classList.contains('autofill-quick') === true,
    );
    btn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      '20-character password copied',
      env.clipboard.length === 1 && env.clipboard[0].length === 20,
      `len=${env.clipboard[0]?.length}`,
    );
    check(
      'visual feedback "✓ Copié" (green background + tooltip)',
      btn.classList.contains('copied') && btn.title === '✓ Copié',
      btn.title,
    );
  }

  // ── 4. Locked window: dragging and dropping the file ───────────────────
  console.log('drag and drop (window mode):');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false });
    env.run();
    await tick();
    check('locked view displayed', env.document.getElementById('lockedView').hidden === false);
    check(
      'orange header: master password must be typed again',
      env.document.body.classList.contains('locked'),
    );
    check('drop hint present', env.document.querySelector('.drop-hint') !== null);

    // Hover: the file block is highlighted.
    const over = new env.window.Event('dragover', { bubbles: true, cancelable: true });
    env.document.dispatchEvent(over);
    check('highlight while hovering', env.document.body.classList.contains('dragover'));

    // Dropping the file.
    const file = {
      name: 'vault.mpvault',
      arrayBuffer: async () => new Uint8Array([1, 2, 3]).buffer,
    };
    const drop = new env.window.Event('drop', { bubbles: true, cancelable: true });
    drop.dataTransfer = { files: [file] };
    env.document.dispatchEvent(drop);
    await tick();
    check(
      'file name displayed',
      env.document.getElementById('fileName').textContent === 'vault.mpvault',
      env.document.getElementById('fileName').textContent,
    );
    check('highlight removed', !env.document.body.classList.contains('dragover'));
  }

  // ── 5. Local mode (window): file in memory, nothing is persisted ────────
  console.log('local mode (window):');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false, vaultSource: 'local' });
    env.run();
    await tick();

    // The local form is displayed (dedicated window), the online one hidden.
    check('local form displayed', env.document.getElementById('localBox').hidden === false);
    check('online form hidden', env.document.getElementById('onlineBox').hidden === true);

    // Drop the file, type the password, open.
    const file = {
      name: 'vault.mpvault',
      arrayBuffer: async () => new Uint8Array([1, 2, 3]).buffer,
    };
    const drop = new env.window.Event('drop', { bubbles: true, cancelable: true });
    drop.dataTransfer = { files: [file] };
    env.document.dispatchEvent(drop);
    await tick();
    env.document.getElementById('passwordInput').value = 'master-password';
    env.document.getElementById('openBtn').dispatchEvent(new env.window.Event('click'));
    await tick();

    // Nothing is persisted in storage.local (no more "Remember").
    check(
      'no copy of the file persisted',
      !('rememberedVault' in env.storage) && !JSON.stringify(env.storage).includes('bytesB64'),
      JSON.stringify(env.storage),
    );
    check('password field cleared after opening', env.document.getElementById('passwordInput').value === '');
  }

  // ── 6. Online mode (popup): sign-in form, no file ───────────────────────
  console.log('online mode (popup):');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: false,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'me@example.com',
      hasToken: false,
    });
    env.run();
    await tick();

    // The online form is displayed (popup AND window), the local one hidden.
    check('online form displayed', env.document.getElementById('onlineBox').hidden === false);
    check('local form hidden', env.document.getElementById('localBox').hidden === true);
    check('window button hidden', env.document.getElementById('openWindowBox').hidden === true);
    // Server configured: the "not configured" block is hidden, the form visible.
    check('server configured → form visible', env.document.getElementById('onlineConfigured').hidden === false);
    check('server URL displayed', env.document.getElementById('onlineServerUrl').value === 'https://vault.example.com');
    check('email displayed', env.document.getElementById('onlineEmail').value === 'me@example.com');
    // No token: the server password is asked for.
    check('without a token → server password asked', env.document.getElementById('onlineServerField').hidden === false);

    // Typing both passwords, signing in.
    env.document.getElementById('onlineServerPassword').value = 'server-pw';
    env.document.getElementById('onlineMasterPassword').value = 'master-pw';
    env.document.getElementById('onlineUnlockBtn').dispatchEvent(new env.window.Event('click'));
    await tick();
    check('SYNC_UNLOCK sent', env.sent.some((m) => m.type === 'SYNC_UNLOCK'));
    check('fields cleared after signing in', env.document.getElementById('onlineMasterPassword').value === '');
  }

  // ── 6c. Sync button (top bar): last sync label + manual sync ────────
  console.log('sync button:');
  {
    const ts = new Date('2026-12-08T14:32:00Z').getTime();
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_WEB],
      open: true,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'me@example.com',
      hasToken: true,
      lastSyncAt: ts,
    });
    env.run();
    await tick();
    const group = env.document.getElementById('syncGroup');
    const btn = env.document.getElementById('syncBtn');
    const lock = env.document.getElementById('lockBtn');
    const at = env.document.getElementById('syncAt');
    check('group visible when unlocked (online)', group.hidden === false);
    check('group sits just left of the lock button', lock.previousElementSibling === group);
    check('last sync date + hour displayed', at.textContent !== '' && at.textContent !== '—' && !at.textContent.startsWith('⚠'), at.textContent);
    check(
      'tooltip carries the full date',
      /^(Dernière synchro|Last sync|Letzte Synchro)/.test(at.title),
      at.title,
    );

    // Manual sync: SYNC_NOW sent, list refreshed, no error state.
    btn.dispatchEvent(new env.window.Event('click'));
    await tick();
    await tick();
    check('SYNC_NOW sent', env.sent.some((m) => m.type === 'SYNC_NOW'));
    check('no error after success', !group.classList.contains('error'));
    check('label still a date after sync', !at.textContent.startsWith('⚠'), at.textContent);
    check('24h format (no AM/PM)', !/AM|PM/.test(at.textContent + at.title), `${at.textContent} / ${at.title}`);
  }

  // ── 6d. Sync button: hidden in local mode, « never synced » label ────
  console.log('sync button (local + fresh session):');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true, vaultSource: 'local' });
    env.run();
    await tick();
    check('hidden in local mode', env.document.getElementById('syncGroup').hidden === true);
  }
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_WEB],
      open: true,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'me@example.com',
      hasToken: true,
    });
    env.run();
    await tick();
    const at = env.document.getElementById('syncAt');
    check('never synced → placeholder', at.textContent === '—', at.textContent);
  }

  // ── 6e. Sync button: network error → persistent ⚠ label ─────────────
  console.log('sync button (error):');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_WEB],
      open: true,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'me@example.com',
      hasToken: true,
      lastSyncAt: new Date('2026-12-08T14:32:00Z').getTime(),
      syncNowResponse: { ok: false, error: 'network' },
    });
    env.run();
    await tick();
    env.document.getElementById('syncBtn').dispatchEvent(new env.window.Event('click'));
    await tick();
    await tick();
    const group = env.document.getElementById('syncGroup');
    const at = env.document.getElementById('syncAt');
    check('error state', group.classList.contains('error'));
    check('⚠ label replaces the date', at.textContent.startsWith('⚠'), at.textContent);
    check('tooltip explains the error', at.title.length > 0, at.title);
  }

  // ── 6b. Online mode not configured: message + settings button ──────────
  console.log('online mode not configured:');
  {
    const env = makeEnv({ view: 'popup', entries: [], open: false, vaultSource: 'online' });
    env.run();
    await tick();
    check('"not configured" message displayed', env.document.getElementById('onlineNotConfigured').hidden === false);
    check('form hidden', env.document.getElementById('onlineConfigured').hidden === true);
    check('settings button present', !!env.document.getElementById('configBtn'));
  }

  // ── 6c. Mode switch: SET_SETTINGS sent, the form switches ──
  console.log('mode switch:');
  {
    const env = makeEnv({ view: 'window', entries: [], open: false, vaultSource: 'local' });
    env.run();
    await tick();
    check('local active at first', env.document.getElementById('modeLocalBtn').classList.contains('active'));
    // Click on "Online server".
    env.document.getElementById('modeOnlineBtn').dispatchEvent(new env.window.Event('click'));
    await tick();
    check('SET_SETTINGS sent', env.sent.some((m) => m.type === 'SET_SETTINGS'));
    check('online active', env.document.getElementById('modeOnlineBtn').classList.contains('active'));
    check('local form hidden', env.document.getElementById('localBox').hidden === true);
  }

  // ── 7. Copying a secret → delayed wipe scheduled ───────────────────────
  console.log('clipboard:');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const copyBtns = env.document.querySelectorAll('#entryList .copy-btn');
    // Buttons: [username, password]. The username is not a secret.
    copyBtns[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'copying the username → no wipe scheduled',
      !env.sent.some((m) => m.type === 'CLIPBOARD_COPIED'),
    );
    copyBtns[1].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'copying the password → CLIPBOARD_COPIED sent',
      env.sent.some((m) => m.type === 'CLIPBOARD_COPIED'),
      JSON.stringify(env.sent),
    );
  }

  // ── 8. "Autofill" checkbox at the top of the list (quick access) ───────
  console.log('autofill (quick access):');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true });
    env.run();
    await tick();
    const quick = env.document.getElementById('autofillQuickChk');
    check('quick checkbox present next to the vault name', !!quick && quick.closest('.vault-name') !== null);
    check('no duplicate checkbox in the settings', env.document.getElementById('autofillChk') === null);
    check('disabled by default', quick.checked === false);

    // Ticking the quick checkbox → setting persisted + warning displayed.
    quick.checked = true;
    quick.dispatchEvent(new env.window.Event('change', { bubbles: true }));
    await tick();
    check('ticking → autofillOnLoad = true', env.storage.autofillOnLoad === true, JSON.stringify(env.storage.autofillOnLoad));
    check('warning displayed', env.document.getElementById('autofillWarning').hidden === false);

    // Unticking → setting removed, warning hidden.
    quick.checked = false;
    quick.dispatchEvent(new env.window.Event('change', { bubbles: true }));
    await tick();
    check('unticking → autofillOnLoad = false', env.storage.autofillOnLoad === false);
    check('warning hidden', env.document.getElementById('autofillWarning').hidden === true);
  }

  // ── 9. "X" button clearing the search ───────────────────────────────────
  console.log('search clearing:');
  {
    const env = makeEnv({ view: 'popup', entries: [ENTRY_WEB, ENTRY_PLAIN], open: true });
    env.run();
    await tick();

    const input = env.document.getElementById('searchInput');
    const clearBtn = env.document.getElementById('searchClearBtn');
    check('X button present', !!clearBtn);
    check('hidden without text', clearBtn.hidden === true);

    // Typing text → the X button appears, the main list is filtered.
    input.value = 'Bank';
    input.dispatchEvent(new env.window.Event('input', { bubbles: true }));
    await tick();
    check('visible with text', clearBtn.hidden === false, 'the X button is immediate');
    await afterDebounce();
    check('main list filtered after the debounce', true);
    check(
      'main list filtered (1 entry)',
      env.document.querySelectorAll('#entryList .entry').length === 1,
    );

    // Click on X → field cleared, button hidden, full list restored.
    clearBtn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('field cleared', input.value === '');
    check('button hidden again', clearBtn.hidden === true);
    check(
      'main list complete (2 entries)',
      env.document.querySelectorAll('#entryList .entry').length === 2,
    );
  }

  // ── 8b. Very large vault: the list is capped ────────────────────────────
  console.log('large vault:');
  {
    const many: KdbxEntry[] = Array.from({ length: 60 }, (_, i) => ({
      ...ENTRY_WEB,
      title: `Site ${i}`,
      username: `user${i}@example.com`,
    }));
    const env = makeEnv({ view: 'popup', entries: many, open: true });
    env.run();
    await tick();
    check(
      'list capped at 50 rows',
      env.document.querySelectorAll('#entryList .entry').length === 50,
      String(env.document.querySelectorAll('#entryList .entry').length),
    );
    check(
      'a hint invites to refine',
      !!env.document.querySelector('#entryList .hint'),
    );

    // Filtering still searches the whole vault: a match outside the first 50
    // rows is found.
    const input = env.document.getElementById('searchInput');
    input.value = 'Site 57';
    input.dispatchEvent(new env.window.Event('input', { bubbles: true }));
    await afterDebounce();
    check(
      'search covers the whole vault, not just the shown rows',
      env.document.querySelectorAll('#entryList .entry').length === 1,
      String(env.document.querySelectorAll('#entryList .entry').length),
    );
  }

  // ── 9. Online mode not configured: settings reachable when locked ──
  console.log('online mode not configured:');
  {
    const env = makeEnv({ view: 'popup', entries: [], open: false, vaultSource: 'online' });
    env.run();
    await tick();
    check('online form displayed', env.document.getElementById('onlineBox').hidden === false);
    check(
      'bundle version displayed (build diagnostic)',
      env.document.getElementById('versionHint').textContent === 'v0.0.0-test',
    );
    check('"not configured" hint visible', env.document.getElementById('onlineNotConfigured').hidden === false);
    const btn = env.document.getElementById('onlineConfigBtn');
    check(
      'settings button present in the locked view',
      !!btn && btn.closest('#onlineNotConfigured') !== null,
    );
    btn.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'click → opens the settings page',
      env.windowsCreated.some((u) => u.includes('welcome.html')),
      JSON.stringify(env.windowsCreated),
    );
  }

  // ── 9b. Settings gear in the header (locked view) ──
  console.log('settings gear (header):');
  {
    const locked = makeEnv({ view: 'popup', entries: [], open: false, vaultSource: 'local' });
    locked.run();
    await tick();
    const gear = locked.document.getElementById('headerConfigBtn');
    check('gear present in the header', !!gear);
    check('gear visible when locked', gear.hidden === false);
    gear.dispatchEvent(new locked.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'click → opens the settings page',
      locked.windowsCreated.some((u) => u.includes('welcome.html')),
      JSON.stringify(locked.windowsCreated),
    );

    const unlocked = makeEnv({ view: 'popup', entries: [ENTRY_PLAIN], open: true, vaultSource: 'local' });
    unlocked.run();
    await tick();
    check(
      'header gear hidden once unlocked',
      unlocked.document.getElementById('headerConfigBtn').hidden === true,
    );
    check(
      'vault bar gear still there',
      !!unlocked.document.getElementById('configBtn'),
    );
  }

  // ── 10. Explicit lock: the session token is purged (no persisted copy) ──
  console.log('explicit lock (online):');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_PLAIN],
      open: true,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'me@example.com',
      hasToken: true,
    });
    env.run();
    await tick();
    env.document.getElementById('lockBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('LOCK sent', env.sent.some((m) => m.type === 'LOCK'));
    check(
      're-locking → orange header',
      env.document.body.classList.contains('locked'),
    );
    check(
      'locking purges the session token → the server password is asked again',
      env.document.getElementById('onlineServerField').hidden === false,
    );
  }

  // ── 11. Refused token (auth): the server password is needed again ──
  console.log('refused server token:');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: false,
      vaultSource: 'online',
      serverUrl: 'https://vault.example.com',
      email: 'me@example.com',
      hasToken: true,
      syncAuthFails: true,
    });
    env.run();
    await tick();
    check('server field hidden at first (token)', env.document.getElementById('onlineServerField').hidden === true);
    env.document.getElementById('onlineMasterPassword').value = 'master';
    env.document.getElementById('onlineUnlockBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'auth error → the server password field reappears',
      env.document.getElementById('onlineServerField').hidden === false,
    );
    check('error displayed', env.document.getElementById('error').hidden === false);
  }

  // ── 12. Mode en ligne : crayon d'édition + formulaire pré-rempli ────────
  console.log('online editing (pencil, form):');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_WEB, { ...ENTRY_PLAIN, uuid: '' }],
      open: true,
      vaultSource: 'online',
    });
    env.run();
    await tick();
    const el = (id: string) => env.document.getElementById(id) as HTMLInputElement & HTMLElement;
    check(
      'add button visible in online mode',
      env.document.getElementById('addEntryBtn').hidden === false,
    );
    const pencils = env.document.querySelectorAll('#entryList .edit-btn');
    check(
      'pencil only on entries with a uuid',
      pencils.length === 1,
      `pencils=${pencils.length}`,
    );
    pencils[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    const form = env.document.getElementById('entryForm');
    check('form shown', form.hidden === false);
    check(
      'form title = « Modifier l’entrée »',
      env.document.getElementById('entryFormTitle').textContent === 'Modifier l’entrée',
      env.document.getElementById('entryFormTitle').textContent,
    );
    check('title prefilled + editable', el('entryTitleInput').value === 'Bank' && el('entryTitleInput').readOnly === false);
    check('url prefilled + readonly', el('entryUrlInput').value === 'https://bank.example/login' && el('entryUrlInput').readOnly === true);
    // linkedom laisse `readOnly` à `undefined` tant qu'on ne l'a pas posé.
    check(
      'username prefilled + editable',
      el('entryUserInput').value === 'me@example.com' && !el('entryUserInput').readOnly,
    );

    // Œil du champ mot de passe : afficher / masquer (comme dans l'app).
    const passInput = el('entryPassInput');
    const passToggle = el('entryPassToggle');
    check('password hidden by default', passInput.type === 'password');
    passToggle.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('eye reveals the password', passInput.type === 'text');
    passToggle.dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('eye hides it again', passInput.type === 'password');

    // Modifier titre + identifiant + mot de passe → set-credentials sur l'uuid.
    el('entryTitleInput').value = 'Bank (updated)';
    el('entryUserInput').value = 'newuser';
    el('entryPassInput').value = 'newpass';
    form.dispatchEvent(new env.window.Event('submit', { bubbles: true, cancelable: true }));
    await tick();
    const patch = env.patches[0]?.[0] as Record<string, unknown> | undefined;
    check(
      'set-credentials patch on the right uuid',
      patch?.op === 'set-credentials' &&
        patch?.uuid === ENTRY_WEB.uuid &&
        patch?.password === 'newpass' &&
        patch?.username === 'newuser' &&
        patch?.title === 'Bank (updated)',
      JSON.stringify(patch),
    );
    check('push status ok (✓)', el('pushMsg').textContent?.includes('✓') === true, el('pushMsg').textContent);
    check('form closed after success', form.hidden === true);

    // Annuler ferme le formulaire sans rien envoyer.
    pencils[0].dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    el('entryCancelBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('cancel closes the form', form.hidden === true);
    check('no extra patch sent', env.patches.length === 1, `patches=${env.patches.length}`);
  }

  // ── 13. Nouvelle entrée : formulaire + push add-login ────────────────────
  console.log('new entry form:');
  {
    const env = makeEnv({ view: 'popup', entries: [], open: true, vaultSource: 'online' });
    env.run();
    await tick();
    const el = (id: string) => env.document.getElementById(id) as HTMLInputElement & HTMLElement;
    const form = env.document.getElementById('entryForm');
    el('addEntryBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('add form shown', form.hidden === false);
    check(
      'title = « Nouvelle entrée », champs éditables',
      env.document.getElementById('entryFormTitle').textContent === 'Nouvelle entrée' &&
        el('entryTitleInput').readOnly === false &&
        el('entryUrlInput').readOnly === false,
    );

    // Mot de passe vide → erreur locale, aucun patch envoyé.
    el('entryTitleInput').value = 'Nouveau';
    form.dispatchEvent(new env.window.Event('submit', { bubbles: true, cancelable: true }));
    await tick();
    check('empty password → error status', el('pushStatus').hidden === false && el('pushMsg').textContent?.includes('⚠') === true);
    check('no patch sent', env.patches.length === 0);

    el('entryPassInput').value = 'p@ss';
    el('entryUserInput').value = 'u@example.com';
    el('entryUrlInput').value = 'https://x.example';
    form.dispatchEvent(new env.window.Event('submit', { bubbles: true, cancelable: true }));
    await tick();
    const patch = env.patches[0]?.[0] as Record<string, unknown> | undefined;
    check(
      'add-login patch',
      patch?.op === 'add-login' &&
        patch?.title === 'Nouveau' &&
        patch?.username === 'u@example.com' &&
        patch?.password === 'p@ss' &&
        patch?.url === 'https://x.example',
      JSON.stringify(patch),
    );
    check('form closed after success', form.hidden === true);
    // Reouvrir repart vide.
    el('addEntryBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('form empty on reopen', el('entryTitleInput').value === '' && el('entryPassInput').value === '');
  }

  // ── 13bis. Nouvelle entrée sans titre : titre par défaut ─────────────────
  // Le background refuse les titres vides (`add-login`) : le popup doit
  // retomber sur l'hôte de l'URL, puis sur l'identifiant.
  console.log('new entry without title:');
  {
    const env = makeEnv({ view: 'popup', entries: [], open: true, vaultSource: 'online' });
    env.run();
    await tick();
    const el = (id: string) => env.document.getElementById(id) as HTMLInputElement & HTMLElement;
    const form = env.document.getElementById('entryForm');
    el('addEntryBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    // Titre vide + URL → l'hôte de l'URL devient le titre.
    el('entryPassInput').value = 'p@ss';
    el('entryUserInput').value = 'u@example.com';
    el('entryUrlInput').value = 'https://x.example/login';
    form.dispatchEvent(new env.window.Event('submit', { bubbles: true, cancelable: true }));
    await tick();
    const patch = env.patches[0]?.[0] as Record<string, unknown> | undefined;
    check(
      'empty title → URL host as default',
      patch?.op === 'add-login' && patch?.title === 'x.example',
      JSON.stringify(patch),
    );
    // Titre vide + pas d'URL → l'identifiant devient le titre.
    el('addEntryBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    el('entryPassInput').value = 'p@ss';
    el('entryUserInput').value = 'solo@example.com';
    form.dispatchEvent(new env.window.Event('submit', { bubbles: true, cancelable: true }));
    await tick();
    const patch2 = env.patches[1]?.[0] as Record<string, unknown> | undefined;
    check(
      'empty title + no URL → username as default',
      patch2?.op === 'add-login' && patch2?.title === 'solo@example.com',
      JSON.stringify(patch2),
    );
  }

  // ── 14. Bandeau de capture d'un login tapé sur une page ─────────────────
  console.log('capture banner:');
  {
    const capture = {
      siteTitle: 'Example',
      username: 'alice',
      password: 'pw',
      url: 'https://example.com/login',
    };
    const env = makeEnv({
      view: 'popup',
      entries: [],
      open: true,
      vaultSource: 'online',
      pendingCapture: capture,
    });
    env.run();
    await tick();
    const el = (id: string) => env.document.getElementById(id) as HTMLElement;
    check('banner shown', el('captureBanner').hidden === false);
    check(
      'banner names site + username',
      /Example/.test(el('captureText').textContent ?? '') &&
        /alice/.test(el('captureText').textContent ?? ''),
      el('captureText').textContent,
    );
    el('captureIgnoreBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check('ignore → CLEAR_PENDING_CAPTURE sent', env.sent.some((m) => m.type === 'CLEAR_PENDING_CAPTURE'));
    check('banner hidden', el('captureBanner').hidden === true);
    check('no patch sent on ignore', env.patches.length === 0);

    // « Enregistrer » → add-login avec les valeurs capturées.
    const env2 = makeEnv({
      view: 'popup',
      entries: [],
      open: true,
      vaultSource: 'online',
      pendingCapture: capture,
    });
    env2.run();
    await tick();
    (env2.document.getElementById('captureSaveBtn') as HTMLElement).dispatchEvent(
      new env2.window.Event('click', { bubbles: true }),
    );
    await tick();
    const patch = env2.patches[0]?.[0] as Record<string, unknown> | undefined;
    check(
      'capture → add-login patch',
      patch?.op === 'add-login' &&
        patch?.title === 'Example' &&
        patch?.username === 'alice' &&
        patch?.password === 'pw' &&
        patch?.url === 'https://example.com/login',
      JSON.stringify(patch),
    );
    check(
      'capture → CLEAR sent too',
      env2.sent.some((m) => m.type === 'CLEAR_PENDING_CAPTURE'),
    );
  }

  // ── 15. Échec de push : statut rouge + « Réessayer » ──────────────────────
  console.log('push failure + retry:');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_WEB],
      open: true,
      vaultSource: 'online',
      savePatchResponse: { ok: false, error: 'locked', lockedBy: 'laptop' },
    });
    env.run();
    await tick();
    const el = (id: string) => env.document.getElementById(id) as HTMLInputElement & HTMLElement;
    env.document
      .querySelectorAll('#entryList .edit-btn')
      .forEach((b: Element) => b.dispatchEvent(new env.window.Event('click', { bubbles: true })));
    await tick();
    el('entryPassInput').value = 'newpass';
    env.document
      .getElementById('entryForm')
      .dispatchEvent(new env.window.Event('submit', { bubbles: true, cancelable: true }));
    await tick();
    check(
      '423 → error status names the device',
      el('pushStatus').hidden === false &&
        /autre appareil/i.test(el('pushMsg').textContent ?? '') &&
        /laptop/.test(el('pushMsg').textContent ?? ''),
      el('pushMsg').textContent,
    );
    check('retry button offered', el('pushRetryBtn').hidden === false);
    check('form stays open on failure', env.document.getElementById('entryForm').hidden === false);
    el('pushRetryBtn').dispatchEvent(new env.window.Event('click', { bubbles: true }));
    await tick();
    check(
      'retry re-sends the same patch',
      env.patches.length === 2 && JSON.stringify(env.patches[0]) === JSON.stringify(env.patches[1]),
      JSON.stringify(env.patches),
    );
  }

  // ── 16. Mode fichier local : aucune écriture réseau ──────────────────────
  console.log('local mode (no write UI):');
  {
    const env = makeEnv({
      view: 'popup',
      entries: [ENTRY_WEB],
      open: true,
      vaultSource: 'local',
      pendingCapture: { siteTitle: 'Example', username: 'a', password: 'p', url: '' },
    });
    env.run();
    await tick();
    const el = (id: string) => env.document.getElementById(id) as HTMLElement;
    check('add button hidden', el('addEntryBtn').hidden === true);
    check(
      'no pencil in local mode',
      env.document.querySelectorAll('#entryList .edit-btn').length === 0,
    );
    check('capture banner hidden despite capture', el('captureBanner').hidden === true);
  }

  if (failures > 0) {
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  console.log('\n✓ popup: DOM behaviour OK');
}

void main();
