# MagicPassword — Web extension (Chrome + Firefox, MV3)

Password manager extension that **reads MagicPassword vaults** (`.mpvault` files
produced by the Flutter app) and **autofills** them on web pages.

The code is **cross-browser** thanks to `webextension-polyfill` (Promise-based
`browser.*` API): the same JS bundle runs in Chrome and Firefox. The source
manifest declares both `background.scripts` (Firefox) and
`background.service_worker` (Chrome), as recommended by MDN; the build writes a
**per-browser manifest** into one output directory per browser —
`dist/firefox/` and `dist/chrome/` — because the two manifests are
incompatible (the Firefox build strips the Chrome-only `offscreen` permission
and `service_worker`, which Firefox warns about; conversely a Firefox build
loaded in Chrome would have no background at all, `background.scripts` being
ignored there).

**English** · [Français](README.fr.md)

## Architecture

```
┌─────────────┐   OPEN_VAULT (file + password)   ┌──────────────────────┐
│   Popup     │ ───────────────────────────────▶ │  Background (SW)     │
│ popup.html  │ ◀─────────────────────────────── │  background.ts       │
│ popup.ts    │   GET_STATE / GET_ENTRIES        │  · opens the envelope│
└─────────────┘                                  │  · KDBX4 → entries   │
                                                 │  · chrome.storage.   │
┌─────────────┐   GET_ENTRIES                    │      session         │
│  Content    │ ───────────────────────────────▶ │  · 5 min auto-lock   │
│  content.ts │ ◀──────────────────────────────  └──────────────────────┘
└─────────────┘   entries (local autofill)
```

- **Background** (service worker): the only place that opens the vault and holds
  the decrypted entries. They live in `chrome.storage.session` (memory, purged
  when the browser closes) with a **5 min auto-lock** after user inactivity
  (configurable, 1 min to 24 h), enforced by a `vault-lock` alarm (survives
  service-worker restarts; passive page activity never extends it). The master password is **never persisted**.
  The decrypted vault is also kept **in the worker's memory**: `storage.session`
  remains the source of truth (it survives worker suspension), but every read
  cost an IPC round-trip plus a clone of all entries — only transitions (open,
  lock, activity) write to it now.
  `GET_ENTRIES` from a content script is **filtered on the sender frame's URL**
  (`sender.url`): a page only ever receives its own entries passively; the full
  list requires an explicit user action (`GET_ALL_ENTRIES`: “show all entries”
  or search in the panel). The fill shortcut broadcasts a secret-free offer
  (`FILL_OFFER`) and sends the entry only to the frame that accepts it, after
  re-validating that frame's URL.
- **Popup**: the toolbar popup cannot use a file picker (the browser closes the
  popup as soon as the native dialog takes focus, so the chosen file is lost).
  It therefore only unlocks a remembered vault (file copy kept, master password
  re-typed), opens the window below, and browses/searches entries with copy of
  username/password. Copied secrets are cleared from the clipboard after 45 s
  (alarm + offscreen document on Chrome, background page on Firefox).
- **Unlock window** (`popup.html?view=window`, same document, opened with
  `windows.create({type: 'popup'})`): the file picker + master password form.
  Picking the `.mpvault` file happens there, where nothing closes under the
  user's fingers.
- **Content script**: detects login forms, shows a floating badge (Shadow DOM,
  isolated from the page CSS) and fills the form.

Firefox **≥ 142** is required (`browser_specific_settings.gecko.strict_min_version`).

### Crypto chain (identical to the Flutter app — see `core/`)

```
password → SHA-256² → Argon2d (TypeScript) → KDF key
   ├─ verification: derived KEM public key == stored key
   └─ hybrid KEM (ML-KEM-768 + X25519) → session key
        └─ AES-256-GCM → inner KDBX4 → (parser) entries
```

Interop is verified by `test/interop.test.ts` (a `.mpvault` file generated in
Dart is opened and parsed in JS).

## Autofill on web pages

Pure logic lives in `src/autofill.ts` (no DOM, tested in Node), the widget in
`src/content.ts`. Nothing is filled without a click — or without the opt-in
below.

- **Badge**: appears only if the page has an `input[type="password"]`, a field
  masked in CSS (`-webkit-text-security: disc` on a `type="text"` input — banks
  and SPAs do this to dodge the browser's native manager), or a lone identifier
  field — first step of a two-step login (Google, Microsoft, Dealabs,
  HelloCSE…): either `autocomplete` contains `username`, or the field is named
  like a login (`login`, `identifiant`, `username`, `account`…) inside a form
  that has a submit button and no password. Floating bottom-right inside a
  **closed Shadow DOM** (page CSS cannot restyle or hide it). Re-checked on DOM
  mutations — child lists *and* `class`/`style`/`hidden`/`disabled` changes, so a
  login modal opened from a `display:none` block gets the badge — throttled to
  150 ms. A newsletter field (`type="email"`, `autocomplete="email"`) or a
  search form (`name="q"`) triggers nothing.
- **Nothing is written into a field nobody can see**: off-screen
  (`left:-9999px`), `display:none`, `visibility:hidden`, `opacity:0`, zero-size,
  disabled or read-only fields are skipped. That is not cosmetic: a hidden
  password field is the classic credential-harvesting honeypot, and filling the
  *first* password input on the page would hand the password to the site without
  the user seeing anything. A field the site declares as a **new** password
  (`autocomplete="new-password"`: sign-up, password change) is never filled
  either — the existing password would fail there.
- **Shadow DOM**: detection walks **open shadow roots**, so a login form built as
  a web component (no `document.querySelectorAll` reach) is found, and each
  discovered root gets its own `MutationObserver`. The set of known roots is
  kept aside: a refresh queries `document.querySelectorAll('input')` then each
  root natively — no hand-written DOM walk per mutation, so the page thread
  stays with the user (a form appearing in a web component is seen in 150 ms,
  and a refresh whose form did not change calls no DOM API at all).
- **Popup**: the list is capped at 50 rows (beyond that, “refine your search” —
  filtering itself covers the whole vault) and the search is debounced by
  150 ms: on a vault of several thousand entries, all rows are no longer rebuilt
  on every keystroke.
- **Panel**: entries whose URL matches the page first (`matchesUrl()`: same
  hostname, plus path prefix when the entry has a path; an `https` entry never
  matches an `http` page — no password over plaintext), the rest behind a
  *“Show all entries (n)”* button. Each row shows the **entry type icon**
  (🌐 web, 💳 card, 🪪 identity, 🏦 bank account…) and a ★ for favorites — the
  same metadata the app's detail screen shows. With no match the panel says
  *“No entry for this site”* — the list never silently hides what the vault holds.
- **Search** (`src/search.ts`): the panel opens with a focused field, so you can
  type straight away. Terms are matched against title, username, URL, tags and
  group path — not the password — ignoring case **and accents** (`cafe` finds
  *Café de la Gare*), with several space-separated terms required to all match
  (`git ali` → *GitHub / alice*). Typing searches **every** entry, including the
  ones still collapsed behind “Show all entries”. `↑`/`↓` highlight, `Enter`
  fills the highlighted (or first) match, `Esc` closes. The popup list uses the
  same filter.
- **Fill**: native value setter + `input`/`change` events, so React/Vue/Angular
  controlled inputs accept the value. A field you already typed in is never
  overwritten.
- **Two-factor codes (TOTP)**: when the entry carries an `otpauth://` URI (or a
  bare Base32 secret), the code is computed locally (`src/totp.ts`, RFC 6238 —
  SHA1/SHA256/SHA512, 6–8 digits, 30–60 s period) and filled into the page's
  `autocomplete="one-time-code"` field on fill — no extra click, no app switch.
  On sites without that attribute the panel shows the code and its countdown
  above the list; clicking the row fills it. Autofill-on-load is stricter: it
  only touches the **explicit** `one-time-code` field, never a field merely
  guessed from its name (`code`, `otp`…) — a discount-code box is not a 2FA box.
  HOTP (counter-based) is refused: it cannot be replayed.
- **Opt-in autofill on page load** (checkbox in the popup → `autofillOnLoad` in
  `storage.local`): when the matched entry exists and both fields are empty, the
  form is filled once and the badge shows *“Filled”*. One attempt per URL, so a
  SPA moving from `/` to `/login` retries — the same page is never filled twice.
- **Two-step logins** (email, then password): on a step that only has an
  identifier, the username alone is filled and the badge shows *“Filled”*; when
  the password field shows up, a new attempt fills it. Only empty fields are
  written, so a field you typed in is never overwritten — and if the identifier
  is already filled with something else than the entry's, nothing happens
  (filling the password of another account would only fail the login).
- **Keyboard shortcut** `Ctrl+Shift+L` / `Cmd+Shift+L` (`commands.fill-last-used`):
  fills with the last entry used (`lastUsed` in `storage.local`). It only fires
  when the active tab URL matches that entry — never your bank credentials on
  the page next door — and the frame that fills re-checks the entry against
  **its own** URL.
- **iframes**: `all_frames: true`. Matching always uses the URL of the frame
  that fills, never the host page's: an iframe on `bank.com` only ever gets
  entries for the iframe's own site, so a third-party frame (ad, comment,
  widget) cannot capture the host page's password. A single frame shows the
  badge (“primary”: the only frame with a form, otherwise the top frame), so an
  iframe login works and is never filled twice.
- **Locked vault**: badge says *“Unlock the vault”*, autofill retries at most
  every 5 s — no reload needed after unlocking from the popup.

## Editing the online vault (push)

With an **online** vault, the popup can write back to the server — local file
mode stays read-only (no network write path exists there). Three entry points:

- **“➕ New entry”** in the popup (title, username, password, URL);
- **pencil** on an entry: edits the username and password by UUID (title and
  URL stay read-only in v1 — the serializer does not change them);
- **“Save this login?” banner** when a form is submitted on a page whose
  credentials the vault does not know: the typed login is offered once (10 min
  TTL, memory only — never written to disk), and only if no entry of the site
  already carries that username (editing an existing login is done via the
  pencil, so no duplicates).

Each change becomes a KDBX4 **patch** (`add-login` / `set-credentials`) applied
to the vault as it sits in `storage.session`, then pushed under the server's
**push lock**: `lock → pull → push → unlock` (the same protocol as the Flutter
app, see `plan/2026-12-08_extension-push.md`). A `423` (another device is
syncing) never overwrites: retry later. The blob is re-serialized losslessly —
history, custom fields, icons and attachments of untouched entries survive the
round trip (interop tests both ways, TS ↔ Dart).

The top bar also carries a **🔄 Sync** button (online mode, vault unlocked):
it pulls the latest server blob — read-only, no lock — and shows the last
sync date + hour next to it, like the app. The timestamp is the only sync
element persisted on disk (`storage.local`); everything else stays in memory.

## Development

```bash
npm install
npm run build        # → dist/firefox/ (default; manifest without Chrome-only keys)
npm run build:chrome # → dist/chrome/  (full manifest)
npm run watch        # continuous build (Firefox; watch:chrome for Chrome)
npm run clean        # remove dist/ and dist-artifacts/
npm run icons        # resize the app icon (../icon.png) → icon-{16,32,48,128}.png
npm test             # url_match + totp + search + autofill + content DOM + i18n + interop
npm run typecheck    # tsc (src + tests)
```

`test/autofill.test.ts` covers the pure decisions (`pickAutofill`,
`shouldAutofill`, `orderMatched` — last entry per site) plus wiring checks
read from the source; `test/content_dom.test.ts` runs the **real esbuild
bundle** of `content.ts` in a DOM (`linkedom`) with stubbed `browser.*` —
badge, panel filtering (type icon, favorite, last-used order), fill,
“already typed in” protection, two-step login (identifier, then password),
hidden/honeypot fields, sign-up forms (generate & fill), shadow-DOM forms,
TOTP filling, draggable badge, `FILL_ENTRY`. `test/popup_dom.test.ts` does the
same for the popup/window (TOTP dashboard, generator, drag & drop of the
`.mpvault`). `linkedom` is a dev dependency, it never ships in `dist/`.
`test/totp.test.ts` checks the codes against the RFC 6238 vectors (SHA1, SHA256,
SHA512): a wrong code would just fail the login.

### Localization

The UI language follows the browser (`browser.i18n.getUILanguage()`), not the
vault: French is the default locale, English and German are complete
translations.

```
_locales/fr/messages.json   # default_locale (manifest)
_locales/en/messages.json
_locales/de/messages.json
```

- `manifest.json` uses `__MSG_…__` substitutions for `description` and
  `action.default_title`.
- `popup.html` is static: it carries `data-i18n` / `data-i18n-placeholder`
  attributes applied at startup by `applyI18n()` (`src/i18n.ts`), with the
  French text as fallback in the markup.
- `popup.ts` and `content.ts` call `t('key', 'fallback')`.
- `test/i18n.test.ts` fails the build if a key is missing in a language, used
  but undefined, or empty.

### Icons

The app icon `icon.png` (repo root) is the single source; `npm run icons`
(ImageMagick or Pillow) resizes it into `icons/icon-{16,32,48,128}.png`,
referenced by `icons` and `action.default_icon` in the manifest and copied
to `dist/<browser>/icons/`.

### Toolbar pinning (`action.default_area` + welcome page)

No browser lets an extension pin itself — `chrome.action` has no pin
property or method. Two mechanisms cover it:

- **Firefox** — declarative: `action.default_area: "navbar"` in the manifest
  puts the icon in the toolbar right at install (the default is `"menupanel"`,
  i.e. the extensions panel). Caveat: Firefox remembers `default_area` per
  add-on id, so an id change is needed to make an *existing* install pick up a
  new value; a temporary load (`about:debugging`) re-reads it every time.
- **Chrome / Edge / Brave / Opera** — `default_area` is ignored (as is
  `browser_specific_settings`; Chrome only logs a manifest warning). The icon
  lands in the puzzle-piece menu and the user must pin it. `welcome.html`
  (opened once from `runtime.onInstalled` when `reason === "install"`) walks
  them through the two clicks; its Firefox branch just says the icon is already
  there. Managed fleets can force it with the enterprise policy
  `ExtensionSettings` → `toolbar_pin: "force_pinned"`.

`test/manifest_action.test.ts` guards both halves: `default_area` present,
`welcome.html` bundled (`welcome.js`) and copied to the build output, opened on
install only, and every `data-i18n` key of the page translated in all locales.

### Per-browser manifest & lint

The source `manifest.json` declares both worlds, but each browser warns about
the other's keys: Firefox rejects the Chrome-only `offscreen` permission
(clipboard clearing without focus) and ignores `background.service_worker`.
The build therefore filters the manifest and writes **one directory per
browser** (two distinct manifests cannot share a single output folder):

- `node esbuild.config.mjs` (default, **Firefox** — the project's dev browser):
  → `dist/firefox/`, with `offscreen` and `background.service_worker` removed,
  so loading it in Firefox produces no warning. Firefox clears the clipboard
  from its background page instead (no offscreen API needed).
- `node esbuild.config.mjs --chrome`: → `dist/chrome/`, manifest as-is —
  Chrome ≥ 121 silently ignores `background.scripts`.

Both directories coexist: rebuilding one leaves the other untouched, so both
extensions can stay loaded at the same time (handy for a side-by-side test).
Do not load the *Firefox* build in Chrome: `background.scripts` is ignored
there, the extension would run with no background script at all.

`npm run lint:firefox` builds the Firefox flavour first, then lints:
**0 errors, 0 warnings**.

### Packaging for the stores

```bash
npm run package:chrome   # → dist-artifacts/magicpassword-<ver>-chrome.zip
npm run package:firefox  # → dist-artifacts/magicpassword-<ver>-firefox.xpi (web-ext build)
npm run package:amo      # → dist-artifacts/magicpassword-<ver>-amo.zip (upload to addons.mozilla.org)
npm run package:source   # → dist-artifacts/magicpassword-<ver>-extension-source.tar.gz
npm run package          # all three
npm run lint:firefox     # web-ext lint dist (AMO manifest validation)
```

`package:amo` ships the same Firefox bundle as `package:firefox` — the `.xpi`
*is* a zip — but under the `.zip` name the addons.mozilla.org upload form
expects; AMO accepts either. Upload the `.zip` of the build **and** the source
archive below (the bundle is minified, so a reviewer cannot read it).

Packages are generated in production mode (no sourcemaps) and versioned from
`manifest.json`. `dist-artifacts/` is git-ignored.

From the repository root, `./build.sh chrome`, `./build.sh firefox` and
`./build.sh extension-source` wrap those three scripts (and
`./build.sh extension` runs the build plus all three packages).

#### Source archive (`package:source`)

The shipped bundle is minified by esbuild, so a store that reviews code cannot
read it. `npm run package:source` builds the archive to hand over with a
release — addons.mozilla.org in particular:

```
dist-artifacts/magicpassword-<ver>-extension-source.tar.gz
└── magicpassword-<ver>/     manifest.json, package.json, package-lock.json,
                             esbuild.config.mjs, tsconfig*.json, *.html,
                             src/, scripts/, _locales/, icons/, test/,
                             README*.md, LICENSE, SOURCE.txt
```

`scripts/source-tarball.mjs` copies an **allowlist** — never `node_modules/`,
`dist/`, `dist-artifacts/` or `.git/` (checked again after staging, which also
happens in a temp dir: the working tree is never touched). `SOURCE.txt`
records the rebuild recipe (`npm ci && npm run build:chrome`) and the Node
version. `icons/` are build *inputs*, so they are included.

## Load the extension (developer mode)

1. `npm run build` (Firefox, default) or `npm run build:chrome` (Chrome) —
   generates `dist/firefox/` or `dist/chrome/` respectively

**Chrome**
2. Open `chrome://extensions` → enable **Developer mode**.
3. **Load unpacked** → select the `dist/chrome/` folder.

**Firefox**
2. Open `about:debugging#/runtime/this-firefox`.
3. **Load Temporary Add-on…** → select the `manifest.json` in `dist/firefox/`.
   (Temporary mode is disabled when Firefox closes; for a permanent install,
   package as `.xpi` via `web-ext build`.)

4. Click the extension icon → **“Open a vault…”** opens a small window where you
   pick the `.mpvault` file and type the password (tick “Remember the vault
   file” to skip the file picker afterwards — the master password is still
   asked every time; it is never stored).

## Security

- The master password is used once to open the envelope, then discarded (not
  stored, not logged). “Remember” keeps only a copy of the **encrypted file**;
  passwords persisted by versions ≤ 0.6 are wiped on update.
- Decrypted entries live in `chrome.storage.session` (memory only) and are
  locked after 5 min of user inactivity (alarm-enforced) or via the "Lock"
  button. Passive page activity (DOM mutations) never extends the unlock.
- Minimal exposure: a content script only receives entries matching its own
  frame URL; the full vault travels only on explicit user action, and the fill
  shortcut sends the password to a single validated frame — never broadcast to
  third-party iframes.
- Filling an entry that belongs to **another site** (from “Show all entries”)
  requires a second, explicit confirmation in the panel (“Fill anyway”): a
  single click — possibly hijacked by a page overlaying its own elements (UI
  redressing) — can never send one site's credentials to another origin.
- **Known limitation — in-page panel search**: results are rendered inside a
  closed shadow root that the page cannot read, but `keydown` is a *composed*
  event: a page listener in the *capture* phase at document level can observe
  the query typed into the panel search. On untrusted pages, prefer the
  popup / dedicated window for full-vault search.
- Copied passwords / TOTP codes are cleared from the clipboard after 45 s.
- Online vault (read/write sync — pushes are encrypted blobs like pulls, the
  server never sees plaintext): **HTTPS enforced** (http only on localhost),
  blob checksum verified before decryption. The server password is never
  stored. The **session token** lives only in `chrome.storage.session`: it is
  never written to disk (`storage.local`), so it disappears when the browser
  closes and the server password is asked again once per browser session.
  Earlier versions persisted it in `storage.local` ("stay connected"): a 24 h
  Bearer token in clear on disk, readable by any profile backup or a file
  read of the browser profile, bought a few seconds of typing. On disconnect
  the session is revoked server-side (`DELETE /api/session`); the master
  password remains the only gate to vault contents. Sensitive messages
  (open/lock/settings/sync) are accepted only from extension pages.
- Autofill happens locally in the page; entries only travel between the
  extension and itself (`chrome.runtime`), never over the network.
- No field the user cannot see (`display:none`, `opacity:0`, off-screen,
  zero-size) is ever filled: that is the honeypot pattern used to exfiltrate
  credentials through password-manager autofill.
- TOTP secrets never leave the machine and never go to a server: the code is
  computed from the entry in `chrome.storage.session`, in the content script.
- **Shared groups**: the extension does not open them. A group key arrives by
  QR/code in the Flutter app; the extension only works on the personal vault
  (local file or online account).

## Build notes

The vault KDF (Argon2d) is **pure TypeScript**: `@noble/hashes`, the library
already used for SHA-2, HMAC and HKDF — no WebAssembly, no native module, no
extra dependency. `test/interop.test.ts` opens a vault produced by the Dart core
(`core/tool/gen_test_vault.dart`), which is what pins byte-compatibility with
`pointycastle`; the derived keys are compared on every run.

History: this used to be `argon2-browser` (WASM, last release 2020). Making it
work inside MV3 cost three patches — a base64-embedded binary
(`src/argon2-wasm-b64.ts`, 33.7 KB regenerated on every build), an esbuild
plugin to stub its Node branch (`require('fs')`, `require('path')`,
`require('*.wasm')`) and `'wasm-unsafe-eval'` in the CSP. All three are gone.
Price, measured on the real vault parameters (128 MiB, t = 2, p = 1, 32-byte
output): **860 ms in JS against 405 ms in WASM (×2.1)** — once per unlock, on a
KDF that is deliberately slow anyway.

### CSP: no eval at all

```json
"content_security_policy": {
  "extension_pages": "script-src 'self'; object-src 'self'"
}
```

- nothing compiles WebAssembly any more, so `'wasm-unsafe-eval'` is not needed;
- `'unsafe-eval'` is not permitted in MV3 and would get the extension rejected;
- `object-src` is required by Chrome; the same policy covers the popup and the
  service worker.

`test/manifest_csp.test.ts` guards it: any widening (`'unsafe-eval'`,
`'unsafe-inline'`, `'wasm-unsafe-eval'`) fails the test.
