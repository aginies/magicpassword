# MagicPassword — Flutter application

The user interface of [MagicPassword](../README.md): a password manager
**100% post-quantum at rest**, offline-first, whose internal format is standard
KDBX4. The crypto core and the data model live in the pure Dart package
[`../core`](../core); this app is a thin Flutter layer on top of it
(`VaultController` is the app's source of truth).

**English** · [Français](README.fr.md)

## Features

- **Unlock**: master password + biometrics — `local_auth` on
  Android/iOS/macOS/Windows, **fprintd** over D-Bus on Linux (no biometrics on
  the web). For the biometric path the master password is cached in
  `flutter_secure_storage` (platform keystore / Secret Service); vault creation
  on first launch.
- **List**: full-text search, *All / Favourites / Weak / Reused* tabs (the
  vault opens on *Favourites*; favourites are not pinned in the list),
  **clickable URLs** (open the browser, http/https only), a **type filter**
  to the right of the search field (web, card, identity, bank account, server,
  database, API key, other — *All types* by default). The **Reused** tab groups
  entries that share one password, so a group is fixed in one place.
- **Detail / edit**: entry types (server, payment card, identity, web, API key),
  password generator + live strength meter, **TOTP codes** (2FA, live
  countdown), URL opened in the browser, passport / ID card fields.
- **Add from a 2FA QR code** (phone only): the **QR button** above the "+"
  scans the `otpauth://` QR a site shows when you enable two-factor auth and
  pre-fills a **web** entry — title = issuer, username = account, URL only when
  it is obvious (issuer already a domain, else an e-mail account on a company
  domain — never a public mailbox such as `gmail.com`), plus the OTP URI. The
  QR never contains the password: the form opens for review, you type the
  password and save. Hidden where `mobile_scanner` doesn't exist (web, Linux,
  Windows), see `lib/platform/camera.dart`.
- **QR secret sharing** (serverless): `mobile_scanner` (camera) + `qr_flutter`,
  with a "Paste" (base64) fallback on web / without a camera.
- **E2E synchronisation**: the encrypted blob (MPQ1 envelope) is pushed/pulled
  to the [`../server`](../server) — the server never sees the content
  ("latest wins", offline-first). Every local save pushes the blob
  **immediately**; the vault is also uploaded on connect when the server has
  nothing newer. The top bar shows the last sync (date +
  time) plus a **sync button**. Auto-sync (on/off + 1/2/5/10 min interval,
  configurable in Settings) pulls on unlock, on a timer, and when the app
  returns to the foreground — the timer only pulls, never pushes, but a push
  that failed is replayed there, so no change waits for the next edit. Sync
  only runs while the vault is **unlocked**: there
  is no sync on the unlock screen (master-password entry). A modal veil blocks
  the UI while a blocking pull/connect is in progress (an unlocked vault is
  reloaded after a pull — no stale data). When the session expires, the
  **offline indicator** in the top bar is tappable and opens the reconnect
  dialog; **Settings → "Reconnect with biometrics"** keeps the *account*
  password in the device keystore (never in SharedPreferences) and unlocks it
  with a fingerprint / Face ID, so a phone user never types it twice. That
  password is the sync account one — it decrypts nothing, the master password
  is still never stored.
- **CSV import / export**: import browser password exports (Chrome/Edge/Brave,
  Firefox, Safari, Bitwarden, KeePass) with a per-row merge plan (add /
  duplicate / conflict); export back to the Chrome CSV format, re-importable
  by the browsers (plain-text warning included).
- **Settings**: biometrics, auto-lock (inactivity + background), theme
  (system / light / dark / **AMOLED dark**), **text size** (80–150 %, applied on
  top of the system scaling — dialogs and menus included), language (EN / FR /
  DE), sync account, master password change, import/export, recycle bin. Locking also
  closes every open dialog / modal sheet
  (they live on the root navigator, above the unlock screen).
- **i18n**: French (template), English, German.

## Layout

```
app/
├── lib/
│   ├── main.dart              # bootstrap (vault path, zxcvbn warm-up)
│   ├── app.dart               # MaterialApp, localisation, theme
│   ├── l10n/                  # ARB + generated files (flutter gen-l10n)
│   │   └── delegates.dart     # localization delegates (material_ui / cupertino_ui)
│   ├── lock/auto_lock.dart    # inactivity timer + background
│   ├── state/
│   │   ├── vault_controller.dart  # source of truth: vault, CRUD, filter
│   │   └── settings.dart          # biometrics, auto-lock, theme, language
│   ├── sync/
│   │   ├── sync_client.dart       # REST client of the sync server
│   │   ├── sync_service.dart      # push/pull orchestration (E2E blob)
│   │   ├── sync_credentials.dart  # sync account password in the keystore
│   │   └── sync_format.dart       # timestamp formatting (i18n)
│   └── ui/
│       ├── unlock_screen.dart     # unlock / creation
│       ├── vault_screen.dart      # list + tabs + search
│       ├── entry_detail_screen.dart   # detail (TOTP, sharing, copy)
│       ├── entry_edit_screen.dart     # create / edit + generator
│       ├── share_screen.dart          # QR sharing (send / receive)
│       ├── widgets/qr_scanner_screen.dart  # camera screen (2FA + sharing)
│       ├── import_screen.dart         # browser CSV import (plan + selection)
│       ├── csv_import.dart            # file picker + CSV decoding
│       ├── csv_export.dart            # CSV writing (Save As…)
│       ├── settings_screen.dart       # settings
│       ├── about_screen.dart          # about
│       ├── theme.dart                 # light / dark themes
│       └── widgets/                   # EntryTile, EntryTypeFilterButton, …
└── test/                          # widget / unit tests (vault, sync, import…)
```

## Build and test

```sh
flutter pub get
flutter analyze          # 0 diagnostics
flutter test             # widget / unit tests
flutter build web --release
flutter build linux --release
```

The multi-platform build (web / linux / android) and the phone deployment
(`deploy`: release APK + `adb install`) are centralised in
[`../build.sh`](../build.sh). CI (`.github/workflows/dart.yml`) runs
`flutter analyze` + `flutter test` + `flutter build` (web + linux + android) on every push.

## Biometric unlock on Linux (fprintd)

On Linux the fingerprint reader is driven by **fprintd** over D-Bus
(`net.reactivated.Fprint`), not `local_auth`. Two runtime packages are needed
(build deps are listed in [`../INSTALL.md`](../INSTALL.md)):

| Package | Role | Install (openSUSE / SUSE) |
|---|---|---|
| `fprintd` | fingerprint daemon (D-Bus-activated) + `fprintd-enroll` | `sudo zypper install fprintd` |
| `gnome-keyring` (or KWallet) | Secret Service backing `flutter_secure_storage` | `sudo zypper install gnome-keyring` |

Then **enroll a fingerprint** in your desktop's settings (GNOME: *Settings →
System → Users → Fingerprint*; KDE: *System Settings → Fingerprint*), or from a
terminal with `fprintd-enroll`. A reader + an enrolled print make the app show
the normal unlock button; with a reader but no print it shows a "set up
fingerprint" hint (with a re-check button).

### First-time setup

Biometric unlock reads the master password from the Secret Service, so it must
be cached there **once**. The first use is:

1. **Settings → Biometric** → enable it.
2. **Lock** the app (vault screen → *Lock*).
3. Unlock **with the master password** (not the fingerprint) — this stores the
   password in the keyring.
4. **Lock** again.
5. Now tap the **fingerprint** — it works.

Every later password unlock refreshes the cache, so a changed master password
is picked up automatically.

> The master password cached for the biometric path lives in the Secret Service
> (GNOME Keyring / KWallet). If it isn't running, biometric unlock fails with
> "no password stored" — install the keyring and log in once so it starts and
> unlocks. The cache is refreshed on every password unlock while biometrics is
> enabled.

> **Design libraries**: since Flutter 3.47 the Material and Cupertino widgets
> live in the standalone `material_ui` / `cupertino_ui` packages, and
> `package:flutter/material.dart` is deprecated. All imports use
> `package:material_ui/material_ui.dart` (hence the SDK floor of 3.47) and the
> localization delegates are declared by hand in
> [`lib/l10n/delegates.dart`](lib/l10n/delegates.dart) — not taken from the
> generated `AppLocalizations.localizationsDelegates`, whose content depends on
> the SDK version. The generated `lib/l10n/app_localizations*.dart` files are
> excluded from analysis and never edited by hand (`gen-l10n` rewrites them on
> the next build). Because they are imported by `delegates.dart`, the analyzer
> still visits them, so the `header:` of
> [`l10n.yaml`](l10n.yaml) adds `// ignore_for_file: deprecated_member_use`:
> recent SDKs deprecate the `Global*Localizations` that the generator copies
> from `flutter_localizations`, and `flutter analyze` would fail in CI. Run
> `dart fix --apply --code=migrate_design_widgets` after adding a file that
> still imports the in-framework library.

> **Version**: the version shown in the app (*About* screen) is pinned in
> [`lib/app_version.dart`](lib/app_version.dart); a test
> (`test/app_version_test.dart`) checks it matches `pubspec.yaml`.
