# MagicPassword — Installation

**English** · [Français](INSTALL.fr.md)

Build the sync server, the app (Android, Linux) and the browser extension
from source.

## Prerequisites

Run `./build.sh needed` to check all of this on your machine: it ticks off
what is installed, prints the install command for your distribution, and
installs nothing. Flutter itself is not packaged — install it by hand
([manual install](https://docs.flutter.dev/install/manual)).

| Component | Needed for |
|---|---|
| Flutter (stable) + Dart | app, server |
| Linux build: `clang`, `cmake`, `ninja`, `pkg-config` | Linux build only |
| GTK 3 headers, Secret Service headers, liblzma — **openSUSE**: `gtk3-devel`, `libsecret-devel`, `liblzma5`; **Debian/Ubuntu**: `libgtk-3-dev`, `libsecret-1-dev`, `liblzma-dev` | Linux build only |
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
| `REGISTRATION_TOKEN` | *(empty)*           | if set, registration requires this token (open otherwise) — recommended for internet-facing servers |
| `TRUST_PROXY` | *(unset)*                | `1` makes the server read `X-Forwarded-For` for its per-IP rate limiting. **Only** behind a reverse proxy you control: on a directly reachable server the header is client-written, so anyone could pick a fresh rate-limit key per request |

The same settings can be passed on the command line — `--db PATH`, `--port N`,
`--stale-days N` (see `--help`) — and take precedence over environment
variables.

The account maintenance tool compiles from the same package:
`./build.sh admin` → `server/bin/magicpassword-admin` (list accounts, purge by
email / by age / all). Handy on a host without the Dart SDK — see
[server/README.md](server/README.md#account-cleanup). It also ships in the
release archives (`magicpassword-sync-<tag>-linux-x64.tar.gz`,
`magicpassword-sync-<tag>-windows-x64.zip`).

> **Production**: the server only speaks plain HTTP — put it behind a **TLS**
> reverse proxy (Caddy, nginx, …). The vault blob is additionally encrypted
> end-to-end (PQC); the server never sees the content.

### As a systemd service (recommended)

A hardened unit ships in [`server/systemd/magicpassword-sync.service`](server/systemd/magicpassword-sync.service):
dedicated system account, `StateDirectory` for the database, restart on
failure, and a sandbox (`ProtectSystem=strict`, system-call filter, …).

```sh
sudo useradd --system --no-create-home --shell /usr/sbin/nologin magicpassword
sudo install -m 0755 server/bin/magicpassword-sync-server /usr/local/bin/
sudo install -m 0644 server/systemd/magicpassword-sync.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now magicpassword-sync

systemctl status magicpassword-sync      # state
journalctl -u magicpassword-sync -f      # logs (stdout → journal)
sudo systemd-analyze verify /etc/systemd/system/magicpassword-sync.service
```

The database lives in `/var/lib/magicpassword/` (created by systemd, mode
`0700`, owned by `magicpassword`). To change the port, the database path or
`STALE_DAYS`, do **not** edit the unit — drop a local override:

```sh
# /etc/default/magicpassword-sync
PORT=9000
DB_PATH=/var/lib/magicpassword/magicpassword_server.db
STALE_DAYS=0
```

Back up that directory (stop the service first, or use SQLite's `.backup`) — it
holds every account and every encrypted vault.

### Behind a TLS reverse proxy (Apache)

The sync server only speaks plain HTTP. The vault blob itself is encrypted
end-to-end, but server passwords, session tokens and e-mails still travel on
the wire: put the server behind a **TLS** reverse proxy before exposing it to
the internet.

Apache example (openSUSE layout — the vhosts live in
`/etc/httpd/conf/extra/httpd-vhosts.conf`, already included by `httpd.conf`;
on Debian/Ubuntu it would be
`/etc/apache2/sites-available/magicpassword.conf`):

```apache
<VirtualHost *:443>
    ServerName magicpassword.example.org
    SSLEngine on
    SSLCertificateFile      /etc/letsencrypt/live/magicpassword.example.org/fullchain.pem
    SSLCertificateKeyFile   /etc/letsencrypt/live/magicpassword.example.org/privkey.pem

    ProxyPreserveHost On
    ProxyPass        / http://127.0.0.1:8888/
    ProxyPassReverse / http://127.0.0.1:8888/
</VirtualHost>
```

Enable the needed modules (`proxy`, `proxy_http`, `headers`, `ssl`) and reload
after a syntax check:

```sh
sudo a2enmod proxy proxy_http headers ssl
sudo apachectl configtest && sudo systemctl reload apache2
```

The certificates come from [Let's Encrypt] (`sudo certbot certonly --apache
-d magicpassword.example.org` renews them automatically); adjust `ServerName`
and the certificate paths to your domain.

Notes:

- Proxy to `127.0.0.1`, not `0.0.0.0`: the proxy usually runs on the same
  machine as the server, and `0.0.0.0` as a proxy target is a mistake.
- When the server runs on the same host, **firewall port 8888** (or your
  `PORT`): if the port is directly reachable, clients bypass the proxy — and
  TLS — entirely.
- Behind a proxy, set `TRUST_PROXY=1` in `/etc/default/magicpassword-sync`
  (see the variable table above) so rate limiting keys on the real client IP
  instead of the proxy's.
- In the app and the extension, enter the proxy URL:
  `https://magicpassword.example.org`.
- Other proxies say the same thing: Caddy is one line
  (`reverse_proxy 127.0.0.1:8888`, certificates automatic), nginx is a
  `proxy_pass http://127.0.0.1:8888;` inside the `location /` of the TLS
  vhost.

[Let's Encrypt]: https://letsencrypt.org/

### On Windows

A Windows build ships with every GitHub Release:
`magicpassword-sync-<tag>-windows-x64.zip`. Unzip it anywhere and run
`magicpassword-sync-server.exe` — keep `sqlite3.dll` (bundled in the same zip)
next to the executable: `package:sqlite3` loads it by name at startup. Options
are the same as on Linux (`--port`, `--db`, `--stale-days`, `--help`). The zip
also carries `magicpassword-admin.exe` (account list / purge, same `--db` and
`DB_PATH`), which uses the very same `sqlite3.dll`.

To run it as a service, wrap the console executable with [NSSM] or WinSW. To
build it yourself on a Windows machine: `dart compile exe bin/server.dart -o
magicpassword-sync-server.exe` in `server/` (the CI job `server-windows`,
`.github/workflows/dart.yml`, is the reference — it also smoke-tests the
binary).

> **Windows**: extract the zip and run the executable. If you see a DLL error,
> install the [Visual C++ Redistributable]. The bundled `sqlite3.dll` comes
> from the official SQLite zip:
> <https://sqlite.org/2025/sqlite-dll-win-x64-3500400.zip>.

[Visual C++ Redistributable]: https://aka.ms/vs/17/release/vc_redist.x64.exe
[NSSM]: https://nssm.cc/

In the app (*Settings → sync account*), enter the server URL
(`http://<host>:8888`, or the HTTPS URL behind the proxy), then register.

> **The master password that unlocks the vault is the one of the vault stored
> on the server.** On connecting, a vault already present on the server (with
> a newer timestamp) replaces the local one, so the password that opens the app
> afterwards is that vault's — including a change made from another device.
> The server account password only signs you in; it never decrypts the vault.
> Write the master password down before connecting: without it, nobody can
> recover the vault, not even the server.

## 2. App (Android, Linux, Windows)

```sh
./build.sh linux    # desktop bundle
./build.sh android       # release APK
./build.sh android-aab   # AAB for the Play Store (on demand)
./build.sh               # both platforms, APK only
```

- **Linux**: `app/build/linux/x64/release/bundle/magicpassword` — a
  relocatable bundle, copy the whole `bundle/` directory anywhere and run it.
  The window icon is bundled (`bundle/resources/icon.png`) and picked up at
  startup, so the app already has one when you run it from the bundle.
  **Menu / dock icon** ("Show Applications", GNOME dash) needs the `.desktop`
  file and the icons installed under a prefix the desktop actually searches
  (`/usr`, or a directory listed in `XDG_DATA_DIRS`). `flutter build linux`
  already produces that tree — `bundle/share/icons/hicolor/…` and
  `bundle/share/applications/…` — it just writes it inside the build directory.
  So install it once, with the bundle in `/opt/magicpassword`:

  ```sh
  sudo mkdir -p /opt/magicpassword
  sudo cp -r app/build/linux/x64/release/bundle/. /opt/magicpassword/
  sudo cp -r app/build/linux/x64/release/bundle/share/. /usr/share/
  sudo gtk4-update-icon-cache -q -f -t /usr/share/icons/hicolor
  sudo update-desktop-database /usr/share/applications
  # Then it shows up in the menu and launches from anywhere:
  sudo ln -sf /opt/magicpassword/magicpassword /usr/local/bin/magicpassword
  ```

  `app/linux/CMakeLists.txt` installs the same tree; `cmake --install` with
  `CMAKE_INSTALL_PREFIX=/usr` does it in one shot if you prefer that route.

  Without either, the app still runs and keeps its window icon — it just has no
  tile in the applications menu.
- **Android**:
  - `app/build/app/outputs/flutter-apk/app-release.apk` — direct install
    (`adb install` or copy to the phone);
  - `app/build/app/outputs/bundle/release/app-release.aab` — for the store,
    built on demand with `./build.sh android-aab` (not by the default build:
    it needs a store signing config and costs a few Gradle minutes).
- **Windows**: `magicpassword-<tag>-windows-x64.zip` from the GitHub Release.
  Unzip it anywhere and run `magicpassword.exe`; no installer, and nothing to
  install first. To build it yourself, run `flutter build windows --release` in
  `app/` on a Windows machine with Visual Studio 2022 and the *Desktop
  development with C++* workload — `build.sh` has no `windows` target, the CI
  job `app-windows` (`.github/workflows/dart.yml`) is the reference build.
  Output: `app/build/windows/x64/runner/Release/`, keep the `.exe`, the DLLs
  and `data/` together.

> **Biometric unlock on Linux** needs two runtime packages, beyond the build
> deps above: `fprintd` (fingerprint daemon + `fprintd-enroll`) and a Secret
> Service such as `gnome-keyring` (backs `flutter_secure_storage`). See
> [`app/README.md`](app/README.md) → *Biometric unlock on Linux (fprintd)*.

### Where is the vault file?

The vault is a single file, **`magicpassword.mpvault`**, in the app's data
directory:

| Platform | Location |
|---|---|
| Linux | `~/.local/share/magicpassword/magicpassword.mpvault` (`$XDG_DATA_HOME`) |
| Android | `/storage/emulated/0/Android/data/com.magicpassword.magicpassword/files/magicpassword.mpvault` |
| Windows | `%LOCALAPPDATA%\magicpassword\magicpassword.mpvault` |
| macOS | `~/Documents/magicpassword.mpvault` |

A vault left in an older location is moved there automatically on the next
start: on Linux (0.9.5 and earlier) out of `~/Documents` into the XDG data
directory, and on Windows out of `Documents` (OneDrive redirect included) into
`%LOCALAPPDATA%`. The old file is gone afterwards, the new one appears — an
existing file at the new location is never overwritten.

> **macOS still uses `Documents`.** That is the app's historical behaviour
> there (`path_provider` → the *Documents* folder), kept for compatibility.
> Linux and Windows no longer do: `Documents` is a *user* folder — synced to a
> cloud (OneDrive), backed up, shared — where an encrypted blob has no
> business; under Windows it is also subject to *Controlled folder access*,
> which blocks writes from apps that are not whitelisted. Point
> `MAGICPASSWORD_VAULT` at a location you control if that bothers you; both
> the app and the CLI honour it.

Back it up by copying that file; restore by putting it back. The browser
extension opens the same file (section 4).

## 3. CLI (`mpvault`)

A pure-Dart command line over the same vault: list entries, print a password or
the current TOTP code.

| Platform | Download | Build it yourself |
|---|---|---|
| Linux | `magicpassword-mpvault-<tag>-linux-x64.tar.gz` | `dart compile exe bin/mpvault.dart -o mpvault` in `cli/` |
| Windows | `magicpassword-mpvault-<tag>-windows-x64.zip` | the same, on a Windows machine (CI job `cli-windows`) |

Both are standalone: no Dart SDK, no Flutter, no runtime to install.

```sh
./mpvault list              # numbered list
./mpvault get GitHub        # password on stdout, masked prompt on stderr
```

The master password is read from **stdin**, never as an argument (an argument
would land in the shell history). Exit codes are script-friendly: `0` success,
`1` vault error (wrong password, corrupt file), `2` usage error (no such entry,
no vault found).

It looks for the vault in `--vault`, then `MAGICPASSWORD_VAULT`, then the same
locations as the table above — see [`cli/README.md`](cli/README.md) for the
full behaviour and the shell-completion scripts.

## 4. Browser extension

```sh
cd extension
npm install
npm run build        # → extension/dist/firefox/
npm run build:chrome # → extension/dist/chrome/
```

Each browser gets its **own output directory**, because the two manifests are
incompatible (the Firefox build drops the Chrome-only `offscreen` permission
and `background.service_worker`, and a Firefox build loaded in Chrome would
have no background at all).

Load it in developer mode:

- **Chrome / Edge / Brave**: open `chrome://extensions` → enable
  **Developer mode** → **Load unpacked** → select `extension/dist/chrome/`.
- **Firefox ≥ 142**: open `about:debugging#/runtime/this-firefox` →
  **Load Temporary Add-on…** → select `dist/firefox/manifest.json` (temporary
  until the browser closes; for a permanent install, use the `.xpi` below).

Store packages:

```sh
npm run package:chrome   # → dist-artifacts/magicpassword-<ver>-chrome.zip
npm run package:firefox  # → dist-artifacts/magicpassword-<ver>-firefox.xpi
npm run package:source   # → dist-artifacts/magicpassword-<ver>-extension-source.tar.gz
npm run package          # all three
```

From the repository root the same three packages are one target each:

```sh
./build.sh extension         # dist/firefox/ + dist/chrome/ + Chrome .zip + Firefox .xpi + source tarball
./build.sh chrome            # Chrome .zip only
./build.sh firefox           # Firefox .xpi only
./build.sh extension-source  # clean source tarball only
```

The source tarball is the archive to hand to a store that reviews code
(addons.mozilla.org, for one): the shipped bundle is minified, so it cannot be
read. It carries the sources, the lockfile and a `SOURCE.txt` with the rebuild
recipe (`npm ci && npm run build:chrome`) — no `node_modules/`, no `dist/`.

### Using the extension

The popup reads the vault from one of two **sources** (⚙️ *Settings*, which
opens the configuration page):

| Source | Where the vault comes from |
|---|---|
| **Local file (.mpvault)** | A copy of the vault file you pick yourself — nothing leaves the machine. |
| **Online server** | The sync server of section 1, with the same account as the app. Read-only: the extension only **pulls**, it never pushes. |

#### Local file

1. Click the toolbar icon → **“🔓 Open a vault…”**: the file is chosen in a
   dedicated window (the native picker would close the popup and lose the
   file), together with the master password.
2. On a login page, a **badge** appears bottom-right (only when the page has a
   password field). Click it, pick an entry, done — the form is filled.

The file is **not** kept between sessions: each new browser session asks for it
again (the master password is never stored).

#### Online server (sync mode)

1. On the app side, connect the app to the server and let it push the vault
   once (section 1) — the extension does not create a vault on the server.
2. In the extension: ⚙️ **Settings** → *Vault source*: **Online server**, then
   the **server address** (`https://…`; plain `http://` is accepted only for
   `localhost`) and the **email** of the app account.
3. Back in the popup, the *Online server* tab shows that address and email
   (read-only): type the **server password** and the **master password**, then
   **🔓 Connect**. The server password is asked only on the first connection of
   the session: the **session token** is then kept (24 h TTL server-side,
   revoked by a password change, wiped if the server or email changes) and a
   later unlock only needs the master password.
4. The vault is fetched **read-only**; edit it in the app, the extension picks
   up the next pull. Offline, the last blob fetched in the session is reused —
   the master password is still required to decrypt it, and a rejected token
   (401) always asks for the server password again.

> **Note (browser permission):** online mode needs the browser to allow the
> extension to reach your server. The permission is requested **per server**:
> when you save the server address in ⚙️ Settings, the browser shows a prompt —
> accept it. Without it, the browser silently blocks the request (the server
> sends no CORS headers); the extension detects this and shows an explicit
> “permission required” message instead of “server unreachable”. If you
> declined it, re-save the address (or grant it in the add-ons manager →
> MagicPassword → Permissions) and reconnect.

#### Both modes

- **Autofill on page load** (checkbox in the popup) fills the form
  automatically when the matching entry exists and both fields are empty.
- `Ctrl+Shift+L` / `Cmd+Shift+L` fills with the last entry used on that site.
- The popup lists all entries (search + copy username/password); copied
  secrets are cleared from the clipboard after 45 s.

The master password is never stored, decrypted entries live in memory (5 min
auto-lock). Only the **online** source talks to the network, and only to the
configured server (HTTPS enforced, `http` only on `localhost`); in **local
file** mode nothing ever leaves the browser.
