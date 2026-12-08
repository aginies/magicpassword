# Privacy Policy

**MagicPassword** — password manager and browser extension
Software version covered: **0.9.x** · Policy last updated: **2026-12-08**

**English** · [Français](PRIVACY.fr.md)

---

## 1. Summary

MagicPassword is a **local-first, end-to-end encrypted** password manager.

- **We do not collect, transmit, sell or share any personal data.**
- There is **no analytics, no telemetry, no crash reporting, no advertising and
  no tracking** of any kind — in the app, the extension or the sync server.
- Your vault is encrypted **on your device**, before it ever touches disk or
  network. The **master password never leaves your device**.
- Synchronisation is **optional** and talks only to **a sync server you host
  yourself**. The project does not operate a server and receives nothing.
- The single optional exception is the **"breach check"** feature, which is
  **off by default** and queries a third party in k-anonymity mode (see §6).

---

## 2. Scope

This policy covers the MagicPassword project: the Flutter app (`app/`), the
browser extension for Chrome and Firefox (`extension/`), the pure-Dart core
(`core/`) and the optional self-hosted sync server (`server/`).

**MagicPassword is free and open-source software (GPL-3.0-or-later).** Every
claim below can be verified in the source code, which is the authoritative
description of this behaviour.

---

## 3. Data we do **not** collect

| Not collected | Notes |
|---|---|
| Usage analytics, telemetry, statistics | No SDK, no beacon, no ping-home |
| Crash reports / diagnostics | Nothing is sent anywhere on failure |
| Advertising or cross-site tracking | No ad SDK, no fingerprinting |
| Your master password | Never sent off the device, in any mode |
| Your vault contents in clear text | The server only ever stores ciphertext |
| Browsing history | The extension matches credentials locally, per site |
| Contacts, files, location, camera, microphone | No such permissions are requested |

The Firefox build declares `data_collection_permissions: none` in its manifest,
which is the platform's formal statement of the same fact.

---

## 4. Data stored **on your device**

Nothing in this section leaves your device.

### 4.1 App (Android, iOS, macOS, Linux, Windows)

| Data | Where | Purpose |
|---|---|---|
| The vault file you chose (`.mpvault`) | The location you pick | Your encrypted passwords |
| Master password copy for biometric unlock | Platform keystore (Keychain / Keystore / Secret Service / DPAPI) | **Opt-in only**, revocable in Settings |
| Sync account password (for biometric re-connect) | Platform keystore | Only if you enable biometric reconnection |
| Sync session token | Platform keystore | Restores the session at next launch; expires server-side after 24 h |
| Settings: theme, AMOLED mode, language, text scale, auto-lock delay, feature toggles | App preferences | Non-sensitive UI preferences |
| Last-used server URL and account e-mail | App preferences | Pre-fills the sign-in dialog after a disconnect |

The vault file is encrypted with Argon2d + a hybrid post-quantum KEM
(ML-KEM-768 + X25519) + AES-256-GCM, wrapping a standard KDBX4 file. Without
your master password, the file is opaque.

### 4.2 Browser extension (Chrome, Firefox)

| Data | Where | Lifetime |
|---|---|---|
| Non-sensitive settings: vault source, auto-lock delay, autofill toggle, badge position, server URL, account e-mail, last-sync timestamp | `storage.local` | Until you clear them |
| Last-used entry per site (entry URL + username, capped at 200 sites) | `storage.local` | Until evicted or cleared |
| Decrypted vault, session token, cached ciphertext, key material | `storage.session` | **Memory only — erased when the browser closes** |
| Clipboard content you copy | System clipboard | **Cleared 45 seconds after copying** |

There is no "remember me" in the extension: the session token is never written
to persistent disk storage, so it must be re-entered once per browser session.

A legacy version of the app stored the session token in plain preferences; the
current version migrates it into the platform keystore and **deletes the
plain-text copy**.

---

## 5. The optional sync server (self-hosted)

Synchronisation is **off until you configure it**, and it only ever connects to
the server **you** name. HTTPS is enforced in code (`http` is accepted for
localhost only), because the account password and the session token travel over
that connection.

The server is a small REST API over SQLite. It stores:

| Data | Notes |
|---|---|
| Account e-mail | Identifies the account |
| Account password hash + salt | **Argon2id**, salted. The clear-text password is never stored, and the **vault master password is a different secret that the server never sees** |
| Account creation date, last-access date | Used only for the inactive-account purge (§8) |
| The vault blob | **Opaque ciphertext.** The server cannot decrypt it |
| Vault version history | Up to 20 previous encrypted versions per account, append-only, for restore |
| Shared groups | Group name, membership, and each member's sealed group key — all opaque to the server |
| Sessions | A **SHA-256 hash** of the token (never the token itself), a device label you choose, creation and expiry. 24 h expiry, at most 5 concurrent sessions per account |

**Operational logs.** The server writes an audit line to its standard output for
each action: timestamp, action, account e-mail, and a short detail (status code,
version, checksum). When a rate limit is hit, the client IP address is included
in that line. Client IP addresses are also held **in memory only** for rate
limiting, in a bounded table that is pruned continuously; they are not written
to the database. Log retention is entirely up to whoever runs the server.

**Who is the data controller?** Since you host the server, **you** are the
controller of the data it holds, and your hosting jurisdiction and policies
apply to it. The MagicPassword project has no access to it.

---

## 6. Third-party service: breach check (opt-in, off by default)

The app can tell you whether a password appears in a known data breach.

- **Disabled by default.** You must enable it in Settings *and* select the
  "Compromised" filter.
- It uses the public **Have I Been Pwned — "Pwned Passwords"** API in
  **k-anonymity** mode: for each password, only the **first 5 hexadecimal
  characters of its SHA-1** are sent. The password itself and its full hash
  **never leave the device**; the comparison is finished locally.
- Consequence: the API operator (Have I Been Pwned) sees the request and, as
  with any HTTP request, your IP address. It cannot determine which password you
  asked about — a 5-character prefix matches roughly 600 000 candidate hashes.
- Responses are cached in memory for the session and cleared when the vault
  locks.

No other third party is contacted. In particular, the extension and the app
perform **no update check, no licence check and no "phone home"**.

---

## 7. Browser extension specifics

- **Permissions.** `storage`, `activeTab`, `clipboardWrite`, `alarms`,
  `offscreen`. Host permissions are **optional** and are requested only for the
  origin of the sync server you type in — never granted at install.
- **Content script.** It runs on pages so the autofill panel and badge can
  appear. It matches your vault entries **locally against the current site** and
  fills the form only when you ask it to. It does not read, store or transmit
  page contents to us or to anyone else.
- **Capture.** Saving a detected credential into the vault happens only on an
  explicit action by you.
- **Clipboard.** A copied secret is overwritten after 45 seconds so it does not
  linger in the clipboard history.
- **Remote code.** None. The extension pages are locked down by a Content
  Security Policy (`script-src 'self'`), and no remote content is loaded.

---

## 8. Retention and deletion

**On your device:** deleting the app or the extension, or clearing its storage,
removes everything in §4. Deleting the vault file removes your passwords.

**On the sync server:**

- **Delete your account** — the app can delete it (`DELETE /api/account`): the
  account, its vault, its history, its sessions and its group memberships go in
  one operation. The extension does not expose this action yet.
- **Inactive accounts** — the server can purge accounts untouched for more than
  *N* days. The default is **360 days**; it is configurable by the operator and
  can be disabled entirely (`--stale-days 0`). The purge runs at start-up and
  once a day.
- **Sessions** expire after 24 hours, and can be revoked individually from
  "Your devices" at any time.
- **Vault history** is capped at 20 versions per account; older versions are
  discarded automatically.

Because the stored blob is ciphertext, deleting the rows is what matters —
there is no readable residue on the server.

---

## 9. Your controls

| You can | Where |
|---|---|
| Use the manager with **no account at all** | Local vault only |
| Turn synchronisation **off** at any time | App / extension settings |
| Enable or disable **biometric unlock** | App settings (opt-in, revocable) |
| Enable or disable the **breach check** | App settings (off by default) |
| Revoke any **device/session** | "Your devices" |
| **Restore** a previous vault version, **delete your account** | App: vault history / settings |
| Clear the **clipboard** early | Copy something else, or lock the vault |

---

## 10. Security notes — read honestly

No password manager is unbreakable. Known limits, stated plainly:

- The **master password is held in RAM** while the app is unlocked (needed to
  reload the vault after a sync pull). It is zeroed on lock and never written to
  disk by the controller.
- The **hybrid KEM's X25519 component is an in-house, non-constant-time
  implementation**. It is acceptable for its current use (a key derived locally
  from the master password, with no hostile channel) but should be replaced by a
  vetted implementation before being used for a network exchange. It is not used
  that way today.
- **Custom fields are stored in clear text inside the XML** of the KDBX4 file
  (only the standard password and API key are protected values). The whole file
  is encrypted, so the impact at rest is nil.
- The sync server does **not terminate TLS itself**: put it behind a reverse
  proxy you control.
- Losing your master password means **losing the vault**. There is no recovery
  path, by design.

---

## 11. Children

MagicPassword is a general-purpose tool and is not directed at children. It
collects no data from anyone, of any age.

---

## 12. Changes to this policy

Because the software is open source, behaviour changes are visible in the public
repository's commit history. The date at the top of this page reflects the last
revision of the policy text. Substantial changes will be announced in the
repository's release notes.

---

## 13. Contact

For questions about this policy: **antoine@ginies.org**.
Source code and issue tracker: the project's public repository.

---

*This document describes the software as implemented. It is not legal advice.*