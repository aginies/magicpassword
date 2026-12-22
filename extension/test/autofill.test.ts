/**
 * Autofill tests: selection logic (pure) + guards on the manifest and on the
 * content/background wiring.
 *
 * What is locked here:
 * 1. the panel no longer mixes everything — entries of the page first, the
 *    others behind "Show all entries";
 * 2. autofill only fills on a URL match, never over an input in progress, and
 *    once per document;
 * 3. forms in iframes are covered (`all_frames`) without a duplicate badge (a
 *    single primary frame), and URL matching is always done with the URL of the
 *    frame that fills — never the host page's (a third-party iframe must not
 *    capture the site password);
 * 4. the "last used entry" keyboard shortcut exists and refuses to fill a site
 *    that does not match the entry.
 *
 * Usage: npx tsx test/autofill.test.ts
 */

import { readFileSync } from 'node:fs';

import {
  orderMatched,
  partitionEntries,
  pickAutofill,
  shouldAutofill,
  type AutofillContext,
  type LastUsedBySite,
} from '../src/autofill.js';
import type { KdbxEntry } from '../src/kdbx/parser.js';

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

function eq<T>(actual: T, expected: T, label: string): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) ok(`${label} = ${e}`);
  else fail(`${label}: expected ${e}, got ${a}`);
}

function entry(title: string, url: string): KdbxEntry {
  return {
    title,
    url,
    username: `${title.toLowerCase()}@example.com`,
    password: 'secret',
    notes: '',
    tags: '',
    groupPath: '',
    favorite: false,
    entryType: '',
    otp: '',
  };
}

const bank = entry('Bank', 'https://bank.example/login');
const bankDeep = entry('Bank pro', 'https://bank.example/pro');
const mail = entry('Mail', 'https://mail.example.org');
const shop = entry('Shop', 'shop.example.net');
const noUrl = entry('No URL', '');

// ─── 1. Partition by URL ────────────────────────────────────────────────────

console.log('partitionEntries:');
{
  const { matched, others } = partitionEntries(
    [bank, mail, shop, noUrl],
    'https://bank.example/login?next=/home',
  );
  eq(matched.map((e) => e.title), ['Bank'], 'same host + path → matched');
  eq(others.map((e) => e.title), ['Mail', 'Shop', 'No URL'], 'the rest');
  eq(
    matched.length + others.length,
    4,
    'no entry lost in the partition',
  );
}
{
  // The entry path is a prefix: a sub-page matches.
  const { matched } = partitionEntries(
    [bank, bankDeep],
    'https://bank.example/pro/accounts',
  );
  eq(matched.map((e) => e.title), ['Bank pro'], 'path prefix');
}
{
  // Different host: nothing matches, even with a nearby domain.
  const { matched } = partitionEntries([bank], 'https://bank.example.evil.com/');
  eq(matched.length, 0, 'spoofed host (suffix) → no match');
}
{
  // Entry without a URL: never in `matched` (so never autofilled).
  const { matched } = partitionEntries([noUrl], 'https://anything.test/');
  eq(matched.length, 0, 'entry without a URL → never matching');
}

// ─── 2. Choice for autofill ─────────────────────────────────────────────────

console.log('pickAutofill:');
{
  const picked = pickAutofill([mail, bank], 'https://bank.example/login');
  eq(picked?.title, 'Bank', 'picks the matching entry (not the first one)');
}
{
  const picked = pickAutofill([mail, shop], 'https://unknown.test/');
  eq(picked, null, 'no match → null (nothing is filled)');
}
{
  // https entry on an http page: never fill in clear over the network.
  const picked = pickAutofill([bank], 'http://bank.example/login');
  eq(picked, null, 'https entry on an http page → nothing to fill');
}

// ─── 2b. Last entry used per site ───────────────────────────────────────────

console.log('pickAutofill + orderMatched (last used per site):');
{
  // Site with two accounts: the history points at the second one → it is the
  // one chosen, not the first of the vault.
  const lastUsed: LastUsedBySite = {
    [bankDeep.url]: { username: bankDeep.username, at: 2000 },
  };
  const picked = pickAutofill(
    [bank, bankDeep],
    'https://bank.example/pro/accounts',
    lastUsed,
  );
  eq(picked?.title, 'Bank pro', 'the most recent entry for this site is chosen');
}
{
  // History present but for another entry of the site: fall back to the first
  // matching one (never a "random" choice).
  const lastUsed: LastUsedBySite = {
    [mail.url]: { username: mail.username, at: 2000 },
  };
  const picked = pickAutofill([bank, bankDeep], 'https://bank.example/pro', lastUsed);
  eq(picked?.title, 'Bank pro', 'history out of site → fall back to the first');
}
{
  // Empty / missing history: previous behaviour (first matching entry).
  const picked = pickAutofill([bank, bankDeep], 'https://bank.example/pro', {});
  eq(picked?.title, 'Bank pro', 'empty history → first matching entry');
}
{
  // Panel order: the most recent first, the others in vault order (stable
  // sort).
  const lastUsed: LastUsedBySite = {
    [bank.url]: { username: bank.username, at: 1000 },
  };
  const ordered = orderMatched([bankDeep, bank], lastUsed);
  eq(
    ordered.map((e) => e.title),
    ['Bank', 'Bank pro'],
    'the last used one moves to the top',
  );
  const untouched = orderMatched([bankDeep, bank]);
  eq(
    untouched.map((e) => e.title),
    ['Bank pro', 'Bank'],
    'without history, the vault order is kept',
  );
}

// ─── 3. Decision to fill ────────────────────────────────────────────────────

console.log('shouldAutofill:');
{
  const base: AutofillContext = {
    enabled: true,
    primaryFrame: true,
    alreadyFilled: false,
    fieldsEmpty: true,
    entry: bank,
  };
  eq(shouldAutofill(base), true, 'everything is in place → fill');

  const cases: Array<[string, AutofillContext]> = [
    ['option disabled', { ...base, enabled: false }],
    ['sub-frame', { ...base, primaryFrame: false }],
    ['already filled', { ...base, alreadyFilled: true }],
    ['fields already typed in', { ...base, fieldsEmpty: false }],
    ['no matching entry', { ...base, entry: null }],
  ];
  for (const [label, ctx] of cases) {
    eq(shouldAutofill(ctx), false, `refuses when ${label}`);
  }
}

// ─── 4. Manifest: frames + shortcut ─────────────────────────────────────────

console.log('manifest:');
interface Manifest {
  content_scripts?: Array<{ matches?: string[]; all_frames?: boolean }>;
  commands?: Record<
    string,
    { suggested_key?: Record<string, string>; description?: string }
  >;
  permissions?: string[];
}
const manifest = JSON.parse(readFileSync('manifest.json', 'utf8')) as Manifest;

if (manifest.content_scripts?.[0]?.all_frames === true) {
  ok('content_scripts.all_frames = true (forms in iframes covered)');
} else {
  fail('content_scripts.all_frames missing → logins in iframes have no badge');
}
if ((manifest.content_scripts?.[0]?.matches ?? []).includes('https://*/*')) {
  ok('content_scripts.matches covers https');
} else {
  fail('content_scripts.matches does not cover https://*/*');
}

const cmd = manifest.commands?.['fill-last-used'];
if (!cmd) {
  fail('commands["fill-last-used"] missing → no keyboard shortcut');
} else {
  ok('commands["fill-last-used"] declared');
  const key = cmd.suggested_key?.default ?? '';
  if (/^(Ctrl|Alt)\+(Shift\+)?[A-Z]$/.test(key) || /Ctrl\+Shift\+[A-Z]/.test(key)) {
    ok(`default shortcut = ${key}`);
  } else {
    fail(`suggested_key.default = ${JSON.stringify(key)} (invalid for Chrome)`);
  }
  const mac = cmd.suggested_key?.mac ?? '';
  if (mac.startsWith('Command+') || mac.startsWith('MacCtrl+')) {
    ok(`macOS shortcut = ${mac}`);
  } else {
    fail(`suggested_key.mac = ${JSON.stringify(mac)} (must start with Command+/MacCtrl+)`);
  }
  if (/^__MSG_[A-Za-z0-9_]+__$/.test(cmd.description ?? '')) {
    ok('localised shortcut description (__MSG_…__)');
  } else {
    fail('shortcut description not localised');
  }
}

// ─── 5. content / background / popup wiring ─────────────────────────────────

console.log('wiring:');
const content = readFileSync('src/content.ts', 'utf8');
const background = readFileSync('src/background.ts', 'utf8');
const popupTs = readFileSync('src/popup.ts', 'utf8');

const wiring: Array<[boolean, string, string]> = [
  [
    /case 'PING_FORM'/.test(content),
    'content: answers the PING_FORM probe',
    'content.ts does not answer PING_FORM → the top frame cannot be probed',
  ],
  [
    /case 'FILL_ENTRY'/.test(content) && /isPrimaryFrame/.test(content),
    'content: fills on FILL_ENTRY (primary frame only)',
    'content.ts does not implement FILL_ENTRY / does not check isPrimaryFrame',
  ],
  [
    /const PAGE_URL = \(\(\) => \{/.test(content) &&
      /partitionEntries\(resp\.entries, PAGE_URL\)/.test(content),
    'content: matches on the frame URL, not the host page',
    'content.ts does not compare with its own URL → an iframe can help itself to the host site credentials',
  ],
  [
    /matchesUrl\(msg\.entry\.url, PAGE_URL\)/.test(content),
    'content: FILL_ENTRY re-validates the frame URL',
    'content.ts fills on FILL_ENTRY without re-checking the frame URL',
  ],
  [
    /commands\.onCommand\.addListener/.test(background) &&
      /fill-last-used/.test(background),
    'background: listens to the fill-last-used shortcut',
    'background.ts without a command listener → dead shortcut',
  ],
  [
    /matchesUrl\(entry\.url, tabUrl\)/.test(background),
    'background: the shortcut checks that the entry matches the page',
    'background.ts fills without checking the URL → credentials on an unexpected site',
  ],
  [
    /case 'NOTE_USED'/.test(background),
    'background: remembers the last used entry',
    'background.ts does not record NOTE_USED → the shortcut has no target',
  ],
  [
    /case 'NOTE_USED'[\s\S]{0,600}typeof msg\.url !== 'string'/.test(background),
    'background: NOTE_USED fields validated (type + bounds)',
    'background.ts stores NOTE_USED unvalidated → a page can write arbitrary data to storage.local',
  ],
  [
    /case 'set-credentials'[\s\S]{0,1200}patch\.title === undefined/.test(background),
    'background: set-credentials validates the optional title too',
    'background.ts lets an unvalidated title through to the KDBX serializer',
  ],
  [
    /type === 'CLEAR_CLIPBOARD'[\s\S]{0,80}return undefined/.test(background),
    'background: the router leaves CLEAR_CLIPBOARD to the offscreen document',
    'background.ts answers CLEAR_CLIPBOARD → its response races the offscreen document',
  ],
  [
    /confirmCrossSiteFill/.test(content) &&
      /matchesUrl\(entry\.url, PAGE_URL\)\) fillForm/.test(content),
    'content: a cross-site fill requires explicit confirmation',
    'content.ts fills another site entry on a single click → UI-redressing risk',
  ],
  [
    !/pageUrl/.test(background),
    'background: does not provide the tab URL (each frame compares its own)',
    'GET_ENTRIES returns the tab URL → an iframe can match against another site',
  ],
  [
    /storage\.local\.set\(\{ \[AUTOFILL_KEY\]/.test(popupTs),
    'popup: the checkbox writes the setting into storage.local',
    'popup.ts does not write autofillOnLoad',
  ],
  [
    /autofillOnLoad/.test(content),
    'content: reads the autofillOnLoad setting',
    'content.ts ignores the autofillOnLoad setting',
  ],
  [
    /includes\('username'\)/.test(content) && /looksLikeLoginForm/.test(content),
    'content: detects a "username only" step (autocomplete=username, or a field name inside a sign-in form)',
    'content.ts does not detect two-step logins → no badge on those pages',
  ],
  [
    /fillForm\(entry, true\)/.test(content),
    'content: autofill without overwriting (empty fields only)',
    'content.ts autofills over an already filled field',
  ],
  // ── Minimal vault exposure (security review) ──
  [
    /case 'GET_ALL_ENTRIES'/.test(background) && /sender\.url/.test(background),
    'background: GET_ENTRIES filtered by frame URL (sender.url), full list on explicit request',
    'background.ts returns the whole decrypted vault to any page without filtering',
  ],
  [
    /startsWith\(\s*browser\.runtime\.getURL\(''\),?\s*\)/.test(background),
    'background: extension pages (dedicated window included, which has a sender.tab) get the full list',
    'background.ts tells them apart by sender.tab → the dedicated window is filtered like a web page ("Empty vault")',
  ],
  [
    /case 'FILL_ACCEPT'/.test(background) && /sender\.frameId/.test(background),
    'background: the shortcut only sends the entry to the accepting frame (targeted)',
    'background.ts broadcasts the password to every frame (third-party iframes included)',
  ],
  [
    /type: 'FILL_OFFER',\s*nonce,/.test(background),
    'background: the FILL_OFFER offer contains no secret',
    'background.ts attaches the entry (password) to the broadcast offer',
  ],
  [
    /case 'FILL_OFFER'/.test(content) && /type: 'FILL_ACCEPT'/.test(content),
    'content: answers the offer with FILL_ACCEPT (primary frame only)',
    'content.ts does not implement the offer/accept protocol',
  ],
  // ── Hard auto-lock + clipboard ──
  [
    /alarms\.onAlarm/.test(background) && /'vault-lock'/.test(background),
    'background: hard lock by alarm (purges even without a request)',
    'background.ts only purges the vault on the next read (lazy auto-lock)',
  ],
  [
    /case 'CLIPBOARD_COPIED'/.test(background) && /'clipboard-clear'/.test(background),
    'background: delayed clipboard wipe after copying a secret',
    'background.ts does not schedule the clipboard wipe',
  ],
  [
    /let vaultCache: StoredVault \| null = null/.test(background) &&
      /async function storeVault/.test(background) &&
      /async function clearVault/.test(background),
    'background: decrypted vault cached in memory (storage.session = cold path)',
    'background.ts re-reads (and re-clones) the whole vault on every message',
  ],
  [
    // `touchVault` runs on every user action: rewriting the whole vault object
    // there cloned every entry. Only the activity timestamp is persisted.
    /async function touchVault[\s\S]{0,400}VAULT_ACTIVITY_KEY/.test(background) &&
      !/async function touchVault[\s\S]{0,400}\[VAULT_KEY\]: vault/.test(background),
    'background: activity touch only rewrites a timestamp',
    'touchVault rewrites the whole vault on every user action',
  ],
  [
    /if \(settingsCache\) return settingsCache/.test(background) &&
      /settingsCache = null/.test(background),
    'background: settings memoized, invalidated on write',
    'getSettings re-reads storage.local on every message (and setSettings keeps a stale cache)',
  ],
  [
    // The popup only persists the autofill setting (a boolean) in storage.local:
    // never a password nor a file (the "Remember" checkbox is gone, the session
    // token lives in storage.session, managed by the background).
    !/storage\.local\.set\([^)]*[Pp]assword/.test(popupTs) &&
      !/storage\.local\.set\([^)]*bytesB64/.test(popupTs),
    'popup: storage.local only holds the autofill setting (never a secret)',
    'popup.ts stores a secret (password, file) in storage.local',
  ],
  [
    !/"scripting"/.test(readFileSync('manifest.json', 'utf8')) &&
      /"alarms"/.test(readFileSync('manifest.json', 'utf8')),
    'manifest: unused scripting permission removed, alarms declared',
    'manifest.json: permissions inconsistent with the code',
  ],
  // ── 0.7.2 security review: hardened sync, sensitive messages guarded ──
  [
    /isAllowedServerUrl/.test(readFileSync('src/sync/sync_client.ts', 'utf8')) &&
      /u\.protocol === 'https:'/.test(readFileSync('src/sync/sync_client.ts', 'utf8')),
    'sync: https mandatory (http tolerated on localhost only)',
    'sync_client.ts accepts a remote http:// → server password and token in clear',
  ],
  [
    /checksum/.test(background) && /sha256\(bytes\)/.test(background),
    'background: blob checksum verified before decryption (sync)',
    'background.ts does not verify the checksum of the server contract',
  ],
  [
    /error: 'forbidden'/.test(background) &&
      /case 'SET_SETTINGS': \{\s*if \(!fromExtensionPage\)/.test(background) &&
      /case 'SYNC_UNLOCK': \{\s*if \(!fromExtensionPage\)/.test(background),
    'background: settings / sync / unlock / lock reserved to extension pages',
    'background.ts accepts sensitive messages from a content script',
  ],
  [
    /SYNC_TOKEN_KEY,\s*LAST_BLOB_KEY,/.test(background) &&
      /resp\?\.error === 'auth'/.test(popupTs),
    'background+popup: locking purges the session; refused token → server password asked again',
    'LOCK keeps the session token, or a refused token does not show the server field again',
  ],
  // ── Session token: never written to disk, revoked on disconnect ──
  [
    !/PERSISTED_TOKEN_KEY/.test(background) &&
      /storage\.session\.set\(\{ \[SYNC_TOKEN_KEY\]: token \}\)/.test(background),
    'sync: the server token lives only in storage.session (nothing on disk)',
    'background.ts persists the sync token in storage.local (a 24 h Bearer at rest)',
  ],
  [
    /stored\[SYNC_TOKEN_KEY\]/.test(background) && !/persisted/.test(background),
    'sync: hasToken reflects the session token only',
    'GET_SETTINGS still inspects a persisted token',
  ],
  [
    /new SyncClient\(before\.serverUrl\)\.logout\(oldToken\)/.test(background) &&
      /e instanceof SyncAuthError[\s\S]{0,400}storage\.session\.remove\(SYNC_TOKEN_KEY\)/.test(
        background,
      ),
    'sync: disconnect revokes the session server-side; a refused token is forgotten',
    'disconnect forgets the token locally only (still valid 24 h for a copy)',
  ],
  [
    /p\.pathname === ep \|\| p\.pathname\.startsWith\(ep \+ '\/'\)/.test(
      readFileSync('src/url_match.ts', 'utf8'),
    ) && /e\.port !== p\.port/.test(readFileSync('src/url_match.ts', 'utf8')),
    'url_match: segment boundary + port (no naive prefix)',
    'url_match.ts matches /app on /application or ignores the port',
  ],
  [
    /case 'OPEN_UNLOCK_WINDOW'/.test(background) &&
      /windows\.create/.test(background) &&
      /type: 'OPEN_UNLOCK_WINDOW'/.test(content),
    'locked badge: clicking opens the unlock window (never a dead click)',
    'content/background: clicking the badge has no answer when the vault is locked',
  ],
  [
    /case 'GET_STATE':[\s\S]{0,300}if \(!fromExtensionPage\)[\s\S]{0,100}name: ''[\s\S]{0,50}count: 0/.test(
      background,
    ),
    'background: GET_STATE hides vault name and count from content scripts (anti-fingerprinting)',
    'background.ts leaks vault name and count to web content scripts via GET_STATE',
  ],
  [
    /case 'GET_ALL_ENTRIES':[\s\S]{0,500}sender\.frameId \?\? 0/.test(background),
    'background: GET_ALL_ENTRIES rejects sub-frames (iframes cannot siphon vault)',
    'background.ts allows sub-frames (iframes) to call GET_ALL_ENTRIES',
  ],
];

for (const [condition, success, failure] of wiring) {
  if (condition) ok(success);
  else fail(failure);
}

if (failures > 0) {
  console.error(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log('\n✓ autofill: logic and wiring OK');
