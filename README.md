# MagicPassword

Cross-platform password manager, **post-quantum encrypted at rest**,
offline-first, whose internal format is **standard KDBX4** (readable by
KeePassXC, KeeWeb, pykeepass…).

The core is a **pure Dart package, zero C / zero FFI**: the same reduced attack
surface, and a single codebase for Android, macOS, Linux and Windows (plus a
pure-Dart CLI, `mpvault`).

**English** · [Français](README.fr.md)


![enter](images/MagicPassword_002.png)
![main](images/MagicPassword_003.png)
![group](images/MagicPassword_011.png)
![entry](images/MagicPassword_007.png)

## Project status

| Phase | Content | Status |
|---|---|---|
| 1 | Vault core: PQC envelope, KDBX4, generator | ✅ done |
| 2 (core) | Typed model, search, duplicates, strength meter | ✅ done |
| 2 (app) | Flutter app, unlock, auto-lock, theme | ✅ done |
| 3 | TOTP, QR sharing | ✅ done |
| 4 | E2E synchronisation, **shared groups** | ✅ done |
| 5 | Autofill, CLI, browser extension | ✅ done (extension ✅, autofill ✅, CLI ✅) |

## Features

**App** (`app/`) — Flutter, on Android, iOS, macOS, Linux and Windows:

- **Unlock**: master password, plus optional biometrics — `local_auth` on
  Android/iOS/macOS/Windows, **fprintd over D-Bus** on Linux. The biometric path
  keeps the master password in
  `flutter_secure_storage` (platform keystore / Secret Service); it is opt-in
  and revocable in Settings.
- **List**: multi-word case-insensitive search, *All / Favourites / Weak /
  Reused* tabs (the vault opens on *Favourites*), a **type filter** (web, card,
  identity, bank account, server, database, API key, other) and a tag filter.
  The **Reused** tab groups entries sharing the same password, so one group is
  fixed in one place.
- **Detail / edit**: per-type forms, password generator + live strength meter,
  **TOTP** with countdown, clickable URLs (http/https only), custom fields.
- **QR sharing** (serverless): camera scan (`mobile_scanner`) or a base64
  paste fallback without a camera.
- **Sync**: the encrypted blob is pushed **right after every save**, and pulled
  by the auto-sync timer (1/2/5/10 min, on by default), on unlock and on
  foreground — the timer only pulls. A push that failed (offline, expired
  session) is replayed on the next tick, so no change waits for the next edit.
- **Shared groups** (*Groups* tab, requires the sync server): a group is a
  shared KDBX vault, stored encrypted on the server. Its 32-byte key never
  reaches the server in the clear — it is handed over as a QR code or as the
  `MPG1…` share code (base32, 69 characters, case and spaces ignored on input,
  plus a CRC so a typo is rejected instead of producing a wrong key). Once a
  device has it, it stores a **sealed** copy on the server (encrypted with the
  key of your personal vault), so your **other devices get the key without
  rescanning the QR** — the server still cannot read it. Create a group, add
  members, revoke one (the key **rotates**, so the other members need the new
  key: their own devices re-seal it, anyone else rescans the new QR), share an
  entry into a group (a copy: your personal entry is left untouched), remove a
  share with a swipe, search the group's entries, leave the group. A group
  entry opens in the **same detail view** as the personal vault, with the
  group's own actions.
- **Settings**: biometrics, auto-lock (real inactivity — pointer, keys and
  typing all count — from 1 min to 1 h, or never), theme (system / light /
  dark / **AMOLED dark**), language (EN/FR/DE), sync account (connect, server
  password, delete account), master password, CSV import/export, recycle bin,
  PQC details.
- **i18n**: French, English, German.

**Browser extension** (`extension/`) — Chrome and Firefox, MV3, one bundle:

- **Autofill** of password, CSS-masked and two-step login fields; floating
  badge in a closed Shadow DOM, searchable panel, URL matching per site (an
  `https` entry never fills an `http` page).
- **TOTP** computed locally and filled into `autocomplete="one-time-code"`.
- **Session token** in `chrome.storage.session` only: never written to disk,
  never the server password (24 h TTL server-side, revoked on disconnect).
- Vault copies are remembered; decrypted entries live in
  `chrome.storage.session` with a 5-minute inactivity lock.
- No shared groups: their key arrives by QR/code in the Flutter app, and the
  extension only works on the personal vault (local file or online account).

Both stores list the same bundle, already approved:

| Store | Link |
|---|---|
| Chrome Web Store | <https://chromewebstore.google.com/detail/magicpassword/gmnmbmjhfajehgpihnmbfggcclanhkno> |
| Firefox Add-ons (AMSO) | <https://addons.mozilla.org/en-US/firefox/addon/magicpassword/> |

**Command line** (`cli/`) — `mpvault`, pure Dart, no Flutter, ships as a
standalone binary (no Dart SDK needed to run it):

- **Interactive shell**: `mpvault` unlocks the vault **once** (masked master
  password, read from stdin — never an argument), then runs `list` / `get` /
  `apikey` / `code` / `show` until `quit`. The vault is re-locked on exit.
- **Raw-mode line editing**: TAB completes commands, options **and entry
  titles** (possible only here — the vault is already unlocked), Up/Down walk
  the session history, and Ctrl-A/E/U/W/D plus the usual cursor keys work.
- **Numbered selection**: `list` numbers every entry; `get 3` / `code 2` refer
  to the last displayed list, which is far quicker than typing a long title.
- **Typed output**: passwords (`get`) and API keys (`apikey`) go to stdout
  bare, so they can be piped; TOTP codes, details and errors are styled on a
  tty and plain on a pipe (`NO_COLOR` honoured, passwords never styled).
- **Vault location**: `--vault <path>`, then `MAGICPASSWORD_VAULT` (the same
  variable the app honours), then the platform default.
- `mpvault completion bash|zsh|fish` prints a completion script for the
  *outer* shell; `mpvault about` prints the GPL notice.

Full reference: [cli/README.md](cli/README.md).

## Layout

```
magicpassword/
├── core/                  # pure Dart package "magicpassword_core"
│   ├── lib/pqc/           #   primitives: hybrid KEM, X25519, HKDF, AES-GCM
│   ├── lib/vault/         #   envelope, vault, typed model, generator, strength,
│   │                      #   group key (`group_key.dart`) and its seal for
│   │                      #   your other devices (`group_key_seal.dart`),
│   │                      #   TOTP, QR
│   ├── lib/import/        #   browser CSV: parsing, merge plan, export
│   └── test/              #   unit tests (dart test)
├── core/kdbx/             # GPL-3.0 fork of kdbx.dart (see below)
├── app/                   # Flutter application (mobile + desktop)
│   ├── lib/ui/            #   screens: list, detail, edit, settings, sharing, groups
│   ├── lib/state/         #   VaultController + GroupController (app state)
│   ├── lib/sync/          #   sync clients (vault, groups) + push/pull
│   └── test/              #   widget / unit tests (flutter test)
├── server/                # REST sync server + SQLite (E2E)
├── extension/             # browser extension (Chrome + Firefox, MV3)
├── cli/                   # mpvault: pure-Dart CLI — interactive shell, TAB
│                          #   completion (terminal_editor.dart), list/get/code
└── scripts/               # version.sh (show/check/bump), check-i18n.sh
```

## The vault: how it works

A `.mpvault` file is a **whole KDBX4 file, wrapped** in a post-quantum layer.
A single KDF runs on open.

```
master password
  └─ KDBX4 composite key: SHA-256(SHA-256(pw))            ← same as KeePass
       └─ Argon2d(salt, m, t, p)  [once only]  ──► KDF key (32 B)
            ├─ HKDF-SHA256(info "mpq1-kem-seed", 64 B) ─► ML-KEM-768 seed
            ├─ HKDF-SHA256(info "mpq1-x25519",   32 B) ─► X25519 secret key
            │       └─► hybrid KEM keypair (pk 1216 B, sk 2432 B)
            └─ key of the inner KDBX4 (cached, no second KDF)

open        : derived pk == stored pk (constant-time comparison)
              otherwise WrongPasswordException
              → hybrid KEM decapsulation → 32 B session key
              → AES-256-GCM(session, nonce, KDBX4, AAD = envelope header)
              → the inner KDBX4 opens with the cached KDF key
save        : zero KDF — fresh ephemeral KEM encapsulation, fresh GCM nonce,
              rotated KDBX4 MasterSeed
lock        : UnlockedVault.lock() / dispose() zeroes the KDF key
```

Design points that matter:

- **Real interoperability.** The inner KDBX4 shares the envelope's salt and KDF
  parameters, and its key is the usual KDBX4 composite key: it opens with the
  master password alone in any KDBX4 reader. This is checked by a test that
  replays the whole derivation with the public primitives and then opens the
  file through the standard path (`core/test/interop_test.dart`).
- **The header is authenticated.** The whole envelope prefix (KDF parameters,
  salt, KEM public key, capsule, nonce) is bound to the AES-GCM tag as AAD:
  replacing or replaying it makes decryption fail, and the KDF parameters are
  additionally bounded on read (memory, iterations, parallelism, version).
- **Tamper detection.** ML-KEM with implicit rejection (Fujisaki-Okamoto) + GCM
  tag: an altered file yields `WrongPasswordException`, never partial content.
- **X25519 against a torsion point**: returns 32 zero bytes (RFC 7748) instead of
  throwing.

### Envelope binary format (v1)

```
offset  size        field
0       4           magic "MPQ1"
4       1           version (1)
5       1           reserved (0)
6       4           kdfMemoryKiB   (u32 BE)   [8 MiB .. 1 GiB]
10      2           kdfIterations  (u16 BE)   [1 .. 100]
12      1           kdfParallelism (u8)       [1 .. 64]
13      1           kdfVersion     (u8)       0x10 or 0x13
14      32          outerSalt
46      2           kemPkLen (u16 BE) = 1216
48      kemPkLen    kemPublicKey  (ek ML-KEM-768 || xpk X25519)
…       2           kemCtLen (u16 BE) = 1120
…       kemCtLen    kemCiphertext (epk X25519 || ct ML-KEM-768)
…       2           nonceLen (u16 BE) = 12
…       nonceLen    nonce
…       rest        ciphertext = AES-256-GCM(inner KDBX4), 16 B tag at the end

AAD = bytes [0, start of ciphertext[  — everything that precedes it
```

An unexpected length, an out-of-bounds KDF parameter or a ciphertext shorter than
the tag raise `CorruptVaultException`; an unknown magic or version raises
`UnsupportedVaultException`.

### Primitives

| Role | Implementation | Note |
|---|---|---|
| ML-KEM-768 | `pqcrypto` | pure Dart, FIPS 203 |
| X25519 | `core/lib/pqc/x25519.dart` | in-house, RFC 7748, RFC test vectors |
| HKDF-SHA256 | `core/lib/pqc/hkdf.dart` | in-house, RFC 5869, vectors tested |
| AES-256-GCM | `pointycastle` | wrapper `core/lib/pqc/aes_gcm.dart` |
| Argon2d | `pointycastle` | variant mandated by the KDBX4 format |
| Argon2id | `pointycastle` (server) | hash of the **account** password, RFC 9106 — outside the vault |
| KDBX4 | fork of `kdbx.dart` | see below |
| Strength meter | `zxcvbn` | see "Known limitations" |

**Why Argon2d and not Argon2id?** The KDBX4/KeePass format only defines Argon2d.
Using Argon2id here would make the inner KDBX4 unreadable elsewhere, or would
require a second KDF (double cost on unlock). The choice is commented in
`VaultFile._deriveKdf`.

That constraint applies to **the vault only**. On the sync server, the
**account** password — distinct from the master password, which never leaves the
device — is hashed with **Argon2id** (64 MiB, 3 iterations, 1 lane, RFC 9106) in
`server/lib/src/auth.dart`; accounts created with Argon2d before 0.9.4 still
work and are rehashed to Argon2id on their first successful login. See
[server/README.md](server/README.md#account-passwords).

**Share-group vaults deliberately use a light KDF.** A group vault's password is
not a passphrase but `hex(K_g)`, a random 256-bit key: Argon2 has no passphrase
to slow down (brute force is already 2^256). Group vaults are therefore created
with 8 MiB × 1 iteration (`GroupController.groupVaultConfig`) — about 30 ms per
opening instead of about 1 s, weakening nothing. The personal vault keeps
128 MiB × 2. Parameters are read back from the blob header, so groups created
before this change (full strength) still open.

## Typed model (Phase 2)

`Entry` and `Group` are thin wrappers over the KDBX API; they expose the standard
fields (title, URL, username, password, **API key**, notes, tags, OTP), the **payment card**
and **identity** blocks, custom fields and the favourite flag. Setters are
idempotent: setting the same value again does not mark the object as modified.

```dart
final vault = await VaultFile.open(bytes, masterPassword);
final dev = vault.rootGroup.createGroup('Dev');
final entry = dev.createEntry()
  ..title = 'GitHub'
  ..username = 'me'
  ..password = 's3cr3t!'
  ..isFavorite = true;

vault.search('github dev');        // multi-word, case-insensitive
vault.duplicatePasswords();        // groups of reused passwords
vault.recycleBin;                  // KDBX4 recycle bin
await vault.save();                // zero KDF
vault.lock();                      // zeroes the KDF key in memory
```

Worth knowing:

- **Deletion = recycle bin.** `removeEntry`/`removeGroup` move the object to the
  KDBX4 recycle bin (like KeePass/KeePassXC): it is reversible, and the object
  survives a save + reopen. **Permanent** deletion is an explicit opt-in
  (`removeEntryPermanently`/`removeGroupPermanently`): it is irreversible and
  writes a deletion record that synchronisation will replay on every device.
- **The recycle bin is excluded** from `entries`, `groups` and `search()`; it
  remains readable through `recycleBin`.
- **A deletion must come from the right group**: `groupA.removeEntry(entryFromB)`
  throws `ArgumentError` instead of deleting anywhere in the vault.
- **Wrappers**: every access to `entries`/`subgroups`/`allGroups`/`allEntries`
  allocates new wrappers. `==` compares the underlying KDBX object (by uuid), so
  Dart identity (`identical`) is not stable — do not use these wrappers as `Map`
  keys relying on identity.
- **Entry type**: `entryType` stores the category chosen in the form (`web`,
  `card`, `identity`, `bankAccount`, `server`, `database`, `apiKey`, `other`).
  `resolvedType` returns it when known, otherwise detects it from the filled
  fields (card, identity, web, API key) and falls back to `other` — that is what
  the app's type filter and list icons use.
- **Escape hatches**: `Entry.kdbxEntry` and `Group.kdbxGroup` give the raw object
  from the kdbx package; this is the only intended access to the low-level API.

`PasswordGenerator` generates passwords (length, character families, ambiguous
characters excluded, at least one character per enabled family), and
`StrengthMeter` rates strength through zxcvbn (`StrengthResult`: score 0-4,
level, guesses, crack times, suggestions).

## Browser CSV import / export

The app reads the password CSV exported by browsers (Chrome/Edge/Brave,
Firefox, Safari — and also Bitwarden and KeePass exports) and writes it into
the vault; it can export the vault back in the Chrome CSV format, re-importable
by all of the above.

- Parsing (RFC 4180, header-based format detection), in-file deduplication and
  the merge plan against the vault (each row classified as *add* / *duplicate*
  / *conflict*) are **pure Dart** in `core/lib/import/` (`parsePasswordCsv`,
  `planImport`, `exportPasswordCsv`) — tested without Flutter.
- The import screen shows the plan; every row can be unchecked; the vault is
  saved **once** at the end (single KDF-free write). Conflicts never overwrite:
  a checked conflict becomes a separate entry.
- Passwords are **never trimmed**; rows with no password, no API key, no TOTP
  and no passkey attributes are skipped and reported (passkey rows carry their
  `KPEX_PASSKEY_*` attributes in the note and are kept); unknown columns are
  kept as custom fields — nothing is silently lost.
- The export is **plain text** by nature: the app warns before writing, and
  fields the 5-column format cannot represent (card, identity, OTP, custom
  fields) are carried into the `note` column.
- **Passkey attributes are never exported**, unlike everything else: the private
  key of a passkey *is* the login credential for that account, in a plaintext
  file that is the same class of secret as a GnuPG private key. The entry
  itself is still exported — dropping the row would lose its password, a worse
  outcome than withholding the passkey — and a `passkey: withheld` line in the
  note, plus a count in the export dialog, keep the loss from being silent.
  Move passkeys between vaults over KDBX, which carries the `KPEX_PASSKEY_*`
  attributes intact.

## The `core/kdbx` fork

Fork of [kdbx.dart](https://github.com/authpass/kdbx.dart) v2.7.0 (**GPL-3.0**),
vendored in the tree. Two reasons, detailed in
[`core/kdbx/FORK.md`](core/kdbx/FORK.md):

1. **Zero C / zero FFI.** Upstream derives the key through `argon2_ffi_base`,
   which dynamically links `libargon2`. The fork replaces it with pointycastle's
   pure Dart Argon2d, the only remaining implementation and the default of
   `KdbxFormat`.
2. **KDBX4 compliance.** Upstream wrote files only it could read back (in-house
   "v4" magic, KDBX3-only header fields present in a v4 file). Fixed and
   validated against `pykeepass` in both directions
   (`core/kdbx/test/kdbx4_header_interop_test.dart`).

## Build and test

Quick install (server, app, extension): [INSTALL.md](INSTALL.md).

The root `build.sh` script builds every component, can deploy the app on a
phone (adb) and launch the server and the application:

```sh
./build.sh                 # build linux + android
./build.sh all             # everything: app (2 platforms) + server + admin + extension + cli
./build.sh linux           # a single target (linux | android | android-aab | server | admin |
                           #   cli | extension | chrome | firefox | extension-source | deploy)
./build.sh cli             # mpvault → cli/bin/mpvault (standalone, no Dart SDK at runtime)
./build.sh admin           # server admin tool → server/bin/magicpassword-admin (accounts: list, purge)
./build.sh extension       # extension: dist/firefox/ + dist/chrome/ + Chrome .zip + Firefox .xpi + sources
./build.sh chrome          # Chrome package only  → dist-artifacts/…-chrome.zip
./build.sh firefox         # Firefox package only → dist-artifacts/…-firefox.xpi
./build.sh extension-source  # clean source tarball → …-extension-source.tar.gz
./build.sh deploy          # release APK + install on a phone via adb
./build.sh run server      # starts the sync server (port 8888)
./build.sh run app         # runs the Flutter application
./build.sh needed          # checks the prerequisites, builds nothing
```

`./build.sh needed` ticks off what is already installed (Flutter/Dart, the
Linux CMake + GTK 3 + libsecret headers, JDK + Android SDK, Node) and prints
the install command for your distribution; Flutter itself is installed by hand
([manual install](https://docs.flutter.dev/install/manual)).

Builds and tests per component:

```sh
cd core      && dart pub get && dart test      # core package
cd core/kdbx && dart pub get && dart test      # kdbx fork
cd core      && dart analyze                   # 0 diagnostics (core + fork)

cd app       && flutter pub get && flutter test        # widget / unit tests
cd app       && flutter build linux --release          # desktop binary

cd server    && dart pub get && dart test              # sync server
cd cli       && dart pub get && dart test              # mpvault CLI (incl. the raw-mode editor)
cd extension && npm install && npm test && npm run build # browser extension
```

CI (`.github/workflows/dart.yml`) runs `dart analyze`/`dart test` on `core` and
`core/kdbx`, `flutter analyze`/`flutter test`/`flutter build` (linux + android
on a Linux runner, windows on a Windows runner) on `app`, `dart analyze`/
`dart test` on `server` and on `cli`, and `typecheck`/`test`/`build`/`package`
(Chrome + Firefox)/`lint:firefox` on `extension`, on every push.

**Versions.** The number is duplicated across the tree (one file per component,
plus the constants the UI and `--version` print, plus the npm lock), so
`scripts/version.sh` is the only supported way to touch it:

```sh
scripts/version.sh                       # table: app, server, core, extension
scripts/version.sh check                 # exit 1 on any divergence (CI-friendly)
scripts/version.sh bump patch            # 0.8.1 → 0.8.2, every component
scripts/version.sh bump 0.9.0 --only app --commit
```

By default the new number is incremented from the **highest** current version
and applied everywhere, which realigns the components; `--per-component` bumps
each from its own value. Rewrites are targeted (the `dbus: ^0.8.1` constraint in
`app/pubspec.yaml` stays put) and asserted file by file.

**Releases.** Pushing a tag builds everything and publishes it as a GitHub
Release, provided every job is green:

```sh
git tag v1.0.0 && git push origin v1.0.0
```

The release carries, for the tag `<V>` — e.g. `v1.0.0`:

| Artifact | Content |
|---|---|
| `magicpassword-<V>-linux-x64.tar.gz` | desktop app |
| `magicpassword-<V>-windows-x64.zip` | desktop app (unzip, run `magicpassword.exe`) |
| `magicpassword-<V>.apk` | Android app |
| `magicpassword-sync-<V>-linux-x64.tar.gz` | static server binary + `magicpassword-admin` (account list/purge) + hardened systemd unit |
| `magicpassword-sync-<V>-windows-x64.zip` | server exe + admin exe + `sqlite3.dll` |
| `magicpassword-mpvault-<V>-linux-x64.tar.gz` | the `mpvault` CLI |
| `magicpassword-mpvault-<V>-windows-x64.zip` | the `mpvault` CLI |
| `magicpassword-<V>-chrome.zip` | Chrome Web Store package |
| `magicpassword-<V>-firefox.xpi` | Firefox add-on package |
| `magicpassword-<V>-extension-source.tar.gz` | extension sources, for store review (the shipped bundle is minified) |
| `SHA256SUMS` | checksums — verify with `sha256sum -c SHA256SUMS` |

The CLI archives are **standalone**: no Dart SDK needed to run them.
A tag containing a `-` (`v1.0.0-rc1`) is published as a pre-release.

## Known limitations

Read this before generalising beyond the core:

- **In-house, non-constant-time X25519.** The Montgomery ladder uses
  secret-dependent branches and `BigInt` arithmetic. This is acceptable for the
  current usage (key derived locally from the master password, no hostile
  channel), but **should be replaced by a vetted implementation** if the hybrid
  KEM is used for a network exchange someday — the sync blob and the group key
  do not go through X25519: the former is already wrapped at rest, the latter is
  a random key handed over outside the server.
- **`zxcvbn` 1.0.0** declares `sdk: '>=2.12.0 <3.0.0'` (never updated for
  Dart 3) and ships ~774 KB of frequency lists, built on the first `evaluate()` —
  **~30 ms once per isolate** (measured on Dart VM x64), then ~0.2 to 0.8 ms per
  evaluation. Hence `StrengthMeter.shared` (shared instance, lazy engine) and
  `StrengthMeter.warmUp()` to call at startup, off the UI thread. Its `Feedback` class
  is not exported, so it is wrapped in `StrengthFeedback`. zxcvbn's suggestion
  texts are **in English** (the strength level labels are in French) —
  translation is the app's responsibility, see `core/lib/vault/strength.dart`.
- **Custom fields in clear text in the XML.** `setCustomField` writes
  `PlainValue`s: only the standard password and the API key are `ProtectedValue`s. Since the
  whole file is encrypted, the impact at rest is nil; this is a difference from
  KeePassXC, which marks some sensitive fields as "protected" in memory.
- **Master password held in RAM while unlocked** (app only). To reload the
  vault transparently after a sync pull replaced the file on disk — instead of
  force-locking the app — `VaultController` retains the master password in
  memory for the duration of the unlocked session. An unlocked vault already
  keeps the KDF key and every decrypted entry in RAM, so this adds no
  meaningful exposure; the password is zeroed on lock and never persisted by
  the controller (the biometrics copy in secure storage is a separate, opt-in
  UI layer).
- **Sync session token in plain `SharedPreferences`** (app). The E2E design
  keeps the token useless without the vault file, but it would be better in
  `flutter_secure_storage`; the server password is never stored. The extension
  keeps it in `storage.local`, with the same trade-off.

## License

**GPL-3.0-or-later** — the full text is in [LICENSE](LICENSE).
Copyright © 2026 aginies.

### Why the GPL, and what it requires

The core depends on the `core/kdbx` fork, derived from
[kdbx.dart](https://github.com/authpass/kdbx.dart) v2.7.0 under **GPL-3.0**
([`core/kdbx/LICENSE`](core/kdbx/LICENSE), © authpass). `core/pubspec.yaml`
consumes it through a path dependency (`path: kdbx`): the `magicpassword_core`
package, and any application, CLI or server embedding it, are therefore
**derivative works** in the GPL sense and must be distributed under GPL-3.0.

This is "decision A", chosen from the design stage: a password manager whose
vault format and crypto code are auditable by everyone.

Concretely, any **distribution** of a binary (mobile app, desktop, CLI, server,
extension) must:

- be accompanied by this `LICENSE` and the copyright notice above;
- make the complete **corresponding sources** available, including the
  `core/kdbx` fork and any build changes;
- state the modifications made to the fork (already done in
  [`core/kdbx/FORK.md`](core/kdbx/FORK.md));
- keep the license notices of third-party dependencies.

The core's dependencies are permissive and therefore GPL-compatible:
`pqcrypto` (MIT), `pointycastle` (Bouncy Castle license, MIT-like), `crypto`
(BSD-3-Clause), `zxcvbn` (MIT); those of the fork are of the same order (MIT,
BSD, Apache-2.0). Nothing here is legal advice — check with a lawyer before any
commercial distribution.

Purely internal use (without distribution) carries no obligation to publish the
sources.
