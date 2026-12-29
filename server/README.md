# MagicPassword — synchronisation server

A simple REST server (Dart, `shelf`) on **SQLite** (`sqlite3`). It only stores
the **encrypted** vault (E2E): no master password, no clear-text content, no
decryption key. The blob is the vault already wrapped in PQC on the client side.

**English** · [Français](README.fr.md)

## Account passwords

The **account** password (REST authentication) is distinct from the vault master
password, which is never sent (end-to-end encryption). It is stored salted
(16 B) and hashed with **Argon2id** (RFC 9106): 64 MiB, 3 iterations, 1 lane,
32 B output; hashing runs are serialised by a semaphore (64 MB of RAM per run).

Accounts created with the legacy **Argon2d** variant keep working: verification
tries Argon2id then Argon2d, and an Argon2d hash is rehashed to Argon2id on the
first successful login (recorded in the audit log: “upgraded password hash to
Argon2id”). Account hashes are **not** in the vault: changing the master
password does not touch them, and vice versa.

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
| `--session-ttl-days N` | `SESSION_TTL_DAYS` | `4` | session lifetime in days (auth tokens expire after N days) |
| `--registration-token T` | `REGISTRATION_TOKEN` | *(empty)* | if set, `POST /api/register` requires this token; open registration otherwise |
| `--trust-proxy` | `TRUST_PROXY` (`1`/`true`/`yes`/`on`) | off | read `X-Forwarded-For` for the client IP (rate limiting); **only** behind a trusted reverse proxy |

`-h` / `--help` prints the usage. If the database cannot be opened (missing
or non-writable directory), the server exits with a readable error instead of
a stack trace.

Abuse limits: 50 MB body cap on control endpoints, 24 MB on
`PUT /api/vault` and 12 MB on `PUT /api/groups/:id/vault` (the blob travels
base64-encoded there), vault blob capped at 16 MiB and group blob at 8 MiB
once decoded; field length caps (email 254 / password 256 chars); at most 5
live sessions per user. For a server exposed to the internet, set a
registration token and add per-IP rate limiting at the TLS reverse proxy on
`/api/login` and `/api/register`.

Behind a proxy, the client IP used for rate limiting comes from the TCP
connection unless `--trust-proxy` (or `TRUST_PROXY=1`) is set. Do not enable it
on a server that is directly reachable: `X-Forwarded-For` is written by the
client, which would then pick its own rate-limit key (unlimited registrations
and login attempts). When enabled, the **last** entry of the header is used —
the one your proxy appends (`$proxy_add_x_forwarded_for`), the previous ones
being client-supplied.

Session tokens are stored as `sha256(token)` (`sessions.token_hash`), never in
cleartext: a database dump or a stolen backup yields no usable session. An
existing database is migrated automatically on startup (live sessions stay
valid).

Durability: the SQLite database runs in WAL mode with `synchronous = NORMAL`
(one fsync per checkpoint instead of one per transaction) and
`busy_timeout = 5000`. A process or host crash loses nothing; only a power cut
can drop the last transactions, and the client pushes its full state again on
the next version. Activity tracking (`users.last_access_at`, used by the
stale-account purge) is written at most once per hour per user, not on every
authenticated request.

> **Production**: the server only speaks plain HTTP. Put it behind a **TLS**
> reverse proxy (Apache, Caddy, nginx, …) — see the INSTALL.md section
> *Behind a TLS reverse proxy* for a full example. Channel encryption is
> provided by TLS; the blob is additionally encrypted end-to-end (PQC).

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
| PUT  | `/api/vault`    | `{blob, version[, timestamp], checksum}` (auth) | `{stored:true, version, timestamp, checksum}` |
| POST | `/api/vault/lock` | — (auth) | `{locked:true, expires_at}` — 423 `{error, locked_by, expires_at}` if another session holds the lock |
| DELETE | `/api/vault/lock` | — (auth) | `{released:true}` (idempotent) |
| DELETE | `/api/account` | — (auth) | 204 |
| DELETE | `/api/session` | — (auth) | `{revoked:true}` (401 without a valid token) |
| GET | `/api/vault/history` | — (auth) | `{entries:[{id, version, timestamp, checksum, size}]}` (newest first, no blob) |
| GET | `/api/vault/history/{id}` | — (auth) | `{blob, version, timestamp, checksum}` (404 if unknown) |
| PUT | `/api/vault/history/{id}/restore` | — (auth) | `{restored:true, version, timestamp, checksum}` (404 if unknown) |
| GET | `/api/sessions` | — (auth) | `{sessions:[{id, label, created_at, expires_at, current}]}` |
| PUT | `/api/sessions/{id}` | — (auth) | `{renamed:true, label}` — body `{label}` (404 if not your session) |
| DELETE | `/api/sessions/{id}` | — (auth) | `{revoked:true}` (404 if not your session) |

`POST /api/register` and `POST /api/login` also accept an optional
`deviceLabel` (≤ 64 characters) stored with the session and shown by
« Your devices » (`GET /api/sessions`); `PUT /api/sessions/{id}` renames one
afterwards so a device can be recognised before being revoked. The vault
history is append-only:
each push archives the previous blob, keeping the last 20 versions per
account (`Db.maxVaultHistoryPerUser`); older ones are pruned. `PUT …/restore`
re-assigns a fresh monotonic timestamp, so other devices pull the restored
version at their next sync.

**Push lock.** Clients that write coordinate through a per-vault lock
(`lock → pull → push → unlock`): `POST /api/vault/lock` acquires it for the
calling session with a 60 s TTL (re-`POST` renews it; an expired lock or the
holder's own lock is re-acquirable, any other session's live lock answers
**423** with `locked_by` — the session label — so the message can name the
device). While a lock of another session is live, `PUT /api/vault` and
`PUT …/restore` are refused with 423 for **everyone else** too (strict: old
clients that push without the protocol just retry at their next tick — the
write is refused, never silently overwritten). A successful `PUT /api/vault`
or restore **releases the caller's lock automatically**; `DELETE /api/vault/lock`
releases it explicitly (idempotent, e.g. after a failed push).

`blob` is base64. `timestamp` is in milliseconds. Passwords must be at
least 8 characters when **created** (register, change); login is not
length-gated, so accounts created earlier keep working.

### Shared groups

A group is a second, *shared* KDBX blob with its own version and a
`key_version`. The server stores and arbitrates; the group key (`K_g`, MPG1
code) is exchanged out of band (QR code), so group content stays unreadable to
the server.

So that a member does not have to scan that QR on **every** device, each member
may store one *sealed* copy of `K_g` (`GET`/`PUT …/key`). The blob is sealed
client-side with the key of that user's personal vault (`GroupKeySeal`, HKDF +
AES-256-GCM, 118 bytes): it is opaque here, and only readable by the account's
other devices — the ones that can unlock that vault. One row per
(group, member), stamped with the `key_version` it was sealed for.

| Method | Path | Body | Response |
|---|---|---|---|
| GET | `/api/groups` | — | `[{id, name, key_version, role}]` |
| POST | `/api/groups` | `{name}` | `{id}` (201; caller becomes `owner`) |
| GET | `/api/groups/{id}` | — | `{id, name, key_version, role, members:[{user_id, email, role}]}` |
| POST | `/api/groups/{id}/members` | `{email}` | 204 (owner only, 403 otherwise) |
| DELETE | `/api/groups/{id}/members/{userId}` | — | 204; `key_version++` |
| GET | `/api/groups/{id}/vault` | — | `{blob, version, timestamp, checksum}` (404 if empty) |
| PUT | `/api/groups/{id}/vault` | `{blob, version[, timestamp], checksum}` | `{stored:true, version, timestamp, checksum}` |
| GET | `/api/groups/{id}/vault/meta` | — | `{version, timestamp, checksum, size}` (404 if empty) |
| GET | `/api/groups/{id}/key` | — | `{key_version, sealed_key}` (404 if none, or sealed for an older `key_version`) |
| PUT | `/api/groups/{id}/key` | `{key_version, sealed_key}` | `{stored:true, key_version}` (409 on a stale `key_version`, 413 above 4 KB) |

`403` means "not a member of this group" (or "not the owner" on member
management) — not an authentication failure, which is `401`. Every revocation
bumps `key_version`: the client re-encrypts the group vault with a fresh `K_g`,
and a member whose local key is older must get the new one (from the owner's QR,
or from a seal re-published by one of their own devices). A rotation also drops
every seal of that group — they describe the old `K_g`. Deleting a group's
last member drops the group, its blob and its seals (cascade).

A sealed key is never served to another member: each account reads only its own
row (and it could not unseal anyone else's anyway).

## Conflicts

"Last write wins, ordered by the server": every `PUT` is stored, and the
server assigns the timestamp itself (its own clock, monotonic — `max(now,
stored + 1)`, so it never goes backwards). The client `timestamp` field is
accepted for backward compatibility but **ignored**.

Why not trust the client's clock? A device whose clock lags behind the
timestamp already stored (set by another device with a correct clock) would
see its push rejected with `409`, and the app would silently drop the change
— a deletion made on a lagging phone never reached the server, while the same
deletion from a correctly-clocked machine did.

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

On a host without the Dart SDK, use the prebuilt binary — it ships in every
release archive (`magicpassword-sync-<tag>-linux-x64.tar.gz`,
`magicpassword-sync-<tag>-windows-x64.zip`, as `magicpassword-admin.exe`) — or
build it once and copy it over:

```sh
./build.sh admin            # → server/bin/magicpassword-admin (self-contained)
magicpassword-admin list --db /var/lib/magicpassword/magicpassword_server.db
```

Same sub-commands and same options. Without `--db` (or `DB_PATH`) it opens
`magicpassword_server.db` **in the current directory**, so pass `--db` unless
you run it from the server's data directory.

## Direct database access

For low-level inspection there is a shell wrapper around `sqlite3` (no Dart
build needed): `scripts/db.sh`. Read commands never write and never create a
WAL file; write commands ask for confirmation (`--yes` skips it).

```sh
scripts/db.sh                   # overview: size, schema, counts, stale accounts
scripts/db.sh users             # accounts + vault state
scripts/db.sh users --stale 30  # only accounts idle for 30+ days
scripts/db.sh vaults            # vault blobs (size, version, last push)
scripts/db.sh sessions          # sessions, with active/expired flag
scripts/db.sh groups            # shared groups + members
scripts/db.sh sql "SELECT …"    # ad-hoc query (read-only connection)
scripts/db.sh backup            # consistent .backup copy, timestamped
scripts/db.sh purge-sessions    # delete expired sessions
scripts/db.sh vacuum            # compact, truncate the WAL
```

The database is `--db PATH`, else `$DB_PATH`, else
`server/magicpassword_server.db`. Account lifecycle (purge by email, by age,
everything) stays in `bin/admin.dart`.

## Tests

```sh
dart test
```
