# MagicPassword — core package (`magicpassword_core`)

The heart of [MagicPassword](../README.md), in **pure Dart**: no C, no FFI.
Vault model, KDBX4 read/write and the post-quantum wrapper live here; the
Flutter app ([`../app`](../app)), the sync server ([`../server`](../server))
and the browser extension ([`../extension`](../extension)) are thin layers on
top of the same formats.

**English** · [Français](README.fr.md)

## What it provides

Everything is exported from `package:magicpassword_core/magicpassword_core.dart`
(the library doc lists each symbol):

- **Vault** — `VaultFile` (create / open / save a `.mpvault`), `UnlockedVault`
  (unlocked vault in memory; saving re-runs no KDF, `lock()` wipes the KDF
  key), `Envelope` / `EnvelopeHeader` (the `MPQ1` binary format), `VaultConfig`
  (KDF hardening). Three exceptions to catch: `WrongPasswordException`,
  `CorruptVaultException`, `UnsupportedVaultException`.
- **Typed model** — `Entry` (standard KDBX4 fields, payment card, identity,
  passkey attributes, custom fields, favourite), `Group` (subgroups, entries,
  CRUD, KDBX4 recycle bin), `EntryType`, `EntryField`.
- **Search / duplicates** — `UnlockedVault.search` (multi-word full text) and
  `UnlockedVault.duplicatePasswords` (reused passwords, grouped).
- **Tools** — `PasswordGenerator`, `StrengthMeter` (zxcvbn → `StrengthResult`,
  `StrengthLevel`, `StrengthFeedback`), `OtpAuth` (TOTP/HOTP parsing +
  `OtpAlgorithm`), `QrShare` (serverless secret sharing payloads).
- **Import / export** — `parsePasswordCsv` / `exportPasswordCsv` (Chrome, Edge,
  Firefox, Safari, Bitwarden, KeePass) returning `ImportedEntry` /
  `CsvImportResult`, `planImport` (add / duplicate / conflict classification
  before any write).
- **Crypto primitives** — `HybridKem` (ML-KEM-768 + X25519), `X25519`
  (RFC 7748), `Hkdf` (RFC 5869), `AesGcm` (AES-256-GCM).

Escape hatches to the underlying library are `Entry.kdbxEntry` and
`Group.kdbxGroup`.

## Format

A `.mpvault` file is a **whole KDBX4 file, wrapped** in a post-quantum layer,
and a single KDF runs on open (see the architecture section of the
[root README](../README.md) (*The vault: how it works*)). Consequences worth
knowing when using the API:

- the master password never reaches the inner KDBX4 directly: the composite key
  is derived once, then split into the KEM seed and the inner KDBX key;
- saving a modified `UnlockedVault` is cheap (no KDF) — the app saves on every
  edit and pushes the resulting blob;
- `Envelope` binds its header as AES-GCM additional data: a tampered header
  fails before decryption.
- the header **is not trusted** either: the KDF runs before authentication, so
  `open` refuses out-of-range parameters (8 MiB–512 MiB, 1–10 iterations, 1–4
  lanes) before deriving anything — otherwise a forged file could ask for
  1 GiB and minutes of CPU for free;
- **a hostile file never crashes**: `open` converts every parse failure
  (truncated header, forged block length, garbage behind a valid envelope) into
  one of the three typed exceptions above.

## Conventions

- **Empty means absent** — writing `''` (or `null` for `password` / `otpAuth`)
  removes the field; reading an absent field returns `''` / `null`. One rule
  for every field, so a cleared form field never stores an empty string.
- **One field table** — `EntryField` is the single list of text fields:
  `Entry.readField` / `Entry.writeField` walk it, and so does the app's edit
  draft. Adding an entry field means one enum value **plus** its typed
  getter/setter on `Entry`; nothing else needs to be kept in sync.
- **Protected values** — `password`, `apiKey` and the KeePassXC passkey
  attributes are stored as KDBX4 `ProtectedValue` (encrypted at rest inside the
  file); every other field is plain text, readable by any KDBX4 tool.
- **Non-standard keys** — the standard KDBX4 fields are `Title`, `UserName`,
  `Password`, `URL`, `Notes`; card/identity blocks, `Tags`, `Favorite`,
  `EntryType` and `ApiKey` are MagicPassword conventions, documented in
  `lib/vault/entry.dart` and pinned by an interop test.

## Layout

```
core/
├── lib/
│   ├── magicpassword_core.dart  # public surface (exports + doc)
│   ├── pqc/                     # hybrid KEM, X25519, HKDF, AES-GCM
│   ├── vault/                   # envelope, vault, entry, group, generator,
│   │                            # strength, totp, qr_share
│   └── import/                  # password CSV parsing, merge plan, export
├── kdbx/                        # GPL-3.0 fork of kdbx.dart (see kdbx/FORK.md)
├── tool/                        # dev scripts (see below)
└── test/                        # unit + interop tests
```

Two scripts live in `tool/` and are meant to be run by hand:

- `dart run tool/gen_test_vault.dart <out.mpvault>` writes the known-content
  vault the TypeScript extension tests parse
  (`extension/test/interop.test.ts` — regenerate the fixture with it if the
  format changes);
- `dart run tool/bench_vault.dart [entries] [--kdf=fast]` measures `create`,
  `open`, `save` and `search` on a synthetic vault. CI runs it in a
  non-blocking job so the numbers stay visible; use it before and after any
  change to the crypto or search paths.

`kdbx/` is a **fork**, not a dependency you can swap: `FORK.md` documents every
divergence from upstream and why, and its analysis options enforce a
zero-diagnostic policy.

## Build and test

```sh
dart pub get
dart analyze            # 0 diagnostics (this package + the fork)
dart test               # unit + interop tests
```

CI (`.github/workflows/dart.yml`) runs `dart analyze` and `dart test` on this
package and on `core/kdbx` on every push.

## Known limits

The root README's *Known limitations* section covers what this package does **not**
guarantee (non-standard KDBX keys, plain-text custom fields, TOTP storage
convention). They are deliberate and documented at the point of code that would
have to change.
