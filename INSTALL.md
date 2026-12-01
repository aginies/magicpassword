# MagicPassword — Installation

**English** · [Français](INSTALL.fr.md)

Build the sync server, the app (Android, Linux) and the browser extension
from source.

## Prerequisites

| Component | Needed for |
|---|---|
| Flutter (stable) + Dart | app, server |
| `clang`, `cmake`, `ninja`, `libgtk-3-dev` | Linux build only |
| JDK 17 + Android SDK (`ANDROID_HOME`) | Android build only |
| Node 22 + npm | extension only |

## 1. Sync server

```sh
./build.sh server
# → server/bin/magicpassword-sync-server (self-contained binary)
```

Install: copy the binary to the host and run it:

```sh
PORT=8888 DB_PATH=/var/lib/magicpassword/magicpassword_server.db \
  ./magicpassword-sync-server
```

| Variable     | Default                     | Role |
|---|---|---|
| `PORT`       | `8888`                      | listening port |
| `DB_PATH`    | `magicpassword_server.db`   | path to the SQLite database |
| `STALE_DAYS` | `360`                       | purge accounts inactive for more than N days (`0` disables) |

> **Production**: the server only speaks plain HTTP — put it behind a **TLS**
> reverse proxy (Caddy, nginx, …). The vault blob is additionally encrypted
> end-to-end (PQC); the server never sees the content.

In the app (*Settings → sync account*), enter the server URL
(`http://<host>:8888`, or the HTTPS URL behind the proxy), then register.

## 2. App (Android, Linux)

```sh
./build.sh linux    # desktop bundle
./build.sh android  # release APK + AAB
./build.sh          # both, plus web
```

- **Linux**: `app/build/linux/x64/release/bundle/magicpassword` — a
  relocatable bundle, copy the whole `bundle/` directory anywhere and run it.
- **Android**:
  - `app/build/app/outputs/flutter-apk/app-release.apk` — direct install
    (`adb install` or copy to the phone);
  - `app/build/app/outputs/bundle/release/app-release.aab` — for the store.

### Where is the vault file?

The vault is a single file, **`magicpassword.mpvault`**, in the app's
documents directory:

| Platform | Location |
|---|---|
| Linux | `~/.local/share/magicpassword/magicpassword.mpvault` |
| Android | `/storage/emulated/0/Android/data/com.magicpassword.magicpassword/files/magicpassword.mpvault` |
| Web | browser IndexedDB (same file name) |

Back it up by copying that file; restore by putting it back. The browser
extension opens the same file (section 3).

## 3. Browser extension

```sh
cd extension
npm install
npm run build       # → extension/dist/
```

Load it in developer mode:

- **Chrome / Edge / Brave**: open `chrome://extensions` → enable
  **Developer mode** → **Load unpacked** → select `extension/dist/`.
- **Firefox ≥ 142**: open `about:debugging#/runtime/this-firefox` →
  **Load Temporary Add-on…** → select `dist/manifest.json` (temporary until
  the browser closes; for a permanent install, use the `.xpi` below).

Store packages:

```sh
npm run package:chrome   # → dist-artifacts/magicpassword-<ver>-chrome.zip
npm run package:firefox  # → dist-artifacts/magicpassword-<ver>-firefox.xpi
```

### Using the extension

1. Click the toolbar icon → **“Open a vault…”** → pick your
   `magicpassword.mpvault` file (the app's vault, copied to this machine) and
   type the master password. Tick **“Remember this vault”** for one-click
   unlocking afterwards.
2. On a login page, a **badge** appears bottom-right (only when the page has a
   password field). Click it, pick an entry, done — the form is filled.
3. Optional:
   - **Autofill on page load** (checkbox in the popup) fills the form
     automatically when the matching entry exists and both fields are empty.
   - `Ctrl+Shift+L` / `Cmd+Shift+L` fills with the last entry used on that
     site.
   - The popup lists all entries (search + copy username/password).

The extension never talks to the network: the vault is opened locally in the
browser, decrypted entries live in memory (5 min auto-lock) and the master
password is never stored.
