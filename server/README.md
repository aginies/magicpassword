# MagicPassword — synchronisation server

A simple REST server (Dart, `shelf`) on **SQLite** (`sqlite3`). It only stores
the **encrypted** vault (E2E): no master password, no clear-text content, no
decryption key. The blob is the vault already wrapped in PQC on the client side.

**English** · [Français](README.fr.md)

## Start

```sh
dart pub get
PORT=8888 DB_PATH=./magicpassword_server.db dart run bin/server.dart
```

Options (command line, take precedence over environment variables):

| Option         | Env var    | Default                     | Role |
|---|---|---|---|
| `--db PATH`    | `DB_PATH`  | `magicpassword_server.db` | path to the SQLite database |
| `--port N`     | `PORT`     | `8888`                      | listening port |
| `--stale-days N` | `STALE_DAYS` | `360`                   | purge accounts inactive for more than N days (`0` disables) |
| `--registration-token T` | `REGISTRATION_TOKEN` | *(empty)* | if set, `POST /api/register` requires this token; open registration otherwise |

`-h` / `--help` prints the usage. If the database cannot be opened (missing
or non-writable directory), the server exits with a readable error instead of
a stack trace.

Abuse limits: 50 MB body cap, field length caps (email 254 / password 256
chars), at most 5 live sessions per user. For a server exposed to the
internet, set a registration token and add per-IP rate limiting at the TLS
reverse proxy on `/api/login` and `/api/register`.

> **Production**: the server only speaks plain HTTP. Put it behind a **TLS**
> reverse proxy (Caddy, nginx, …). Channel encryption is provided by TLS; the
> blob is additionally encrypted end-to-end (PQC).

## systemd

[`systemd/magicpassword-sync.service`](systemd/magicpassword-sync.service) is a
ready-to-install, hardened unit: dedicated `magicpassword` system user,
`StateDirectory=/var/lib/magicpassword` for the database, restart on failure,
and a sandbox (`ProtectSystem=strict`, system-call filter, no privileges).

Install steps are in [INSTALL.md](../INSTALL.md). Machine-local settings go in
`/etc/default/magicpassword-sync` (same `PORT`, `DB_PATH`, `STALE_DAYS`
variables) rather than in the unit, so updates never overwrite them.

## API

All responses are JSON. Auth uses `Authorization: Bearer <token>`.

| Method | Path            | Body                                        | Response |
|---|---|---|---|
| POST | `/api/register` | `{email, password}` | `{token}` (409 if email taken) |
| POST | `/api/login`    | `{email, password}` | `{token}` (401 if wrong) |
| GET  | `/api/vault`    | — (auth) | `{blob, version, timestamp, checksum}` (404 if empty) |
| PUT  | `/api/vault`    | `{blob, version, timestamp, checksum}` (auth) | `{stored:true,…}` or 409 + current vault |
| DELETE | `/api/account` | — (auth) | 204 |

`blob` is base64. `timestamp` is in milliseconds.

## Conflicts

"Newest wins": a `PUT` is only stored if its `timestamp` is ≥ the one already
stored (atomic conditional upsert). Otherwise the server returns `409` with the
current vault, so the client can fetch it.

## Audit log (sync debugging)

Every operation writes a timestamped line to stdout — **who** (email), **what**
(action, vault version, size, result), **when** (ISO-8601):

```
2026-12-01T10:15:03.412 REGISTER user@example.com ok
2026-12-01T10:15:40.017 LOGIN user@example.com ok
2026-12-01T10:16:02.511 PUSH user@example.com v=12 ts=1764583962511 size=98304B stored
2026-12-01T10:17:10.208 PUSH user@example.com v=12 ts=1764583800000 REJECTED (server has v=13 ts=1764583999999)
2026-12-01T10:18:44.900 PULL user@example.com v=13 ts=1764583999999 size=98304B
2026-12-01T10:19:01.303 DELETE user@example.com account + vault
```

No secret ever reaches the log (no password, no token, no blob). To check at a
glance whether a device pushes its data: `dart run bin/admin.dart list` shows
the stored vault version and the last push date for every account.

## Account cleanup

Accounts are tracked by their **last access** (login / pull / push). To keep the
database free of orphaned accounts (app uninstalled, local data wiped, …), the
server purges accounts inactive for more than `STALE_DAYS` days (default
**360**) on startup and once a day.

You can also manage accounts **manually** with the admin tool:

```sh
# List all accounts (id, email, created, last access, vault version + last push)
dart run bin/admin.dart list

# Purge a specific account (by email)
dart run bin/admin.dart purge --email user@example.com

# Purge accounts inactive for more than N days
dart run bin/admin.dart purge --stale 365

# Purge ALL accounts (dangerous)
dart run bin/admin.dart purge --all

# Use a different database
dart run bin/admin.dart list --db /path/to/other.db
```

## Tests

```sh
dart test
```
