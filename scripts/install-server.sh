#!/bin/sh
# MagicPassword — one-liner installer for the sync server
# (Linux, systemd).
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/aginies/magicpassword/main/scripts/install-server.sh | sh
#
# Non-interactive mode (options after `--`, or MP_* variables; see --help):
#   curl -fsSL ... | sh -s -- --port 9443 --yes
#
# Dependencies: POSIX sh (dash included), curl or wget, tar, sha256sum,
# systemd. The script is re-runnable: reinstalling a version updates the
# binary + unit without touching the database or /etc/default/magicpassword-sync.
#
# The server speaks plain HTTP only: put it behind a TLS reverse proxy
# (Apache, Caddy, nginx…) — see INSTALL.md, section "reverse proxy".
set -eu

REPO=${MP_REPO:-aginies/magicpassword}
SERVICE=magicpassword-sync
MP_USER=magicpassword
BIN_PATH=/usr/local/bin/magicpassword-sync-server
UNIT_PATH=/etc/systemd/system/magicpassword-sync.service
DEFAULTS_PATH=/etc/default/magicpassword-sync
DATA_DIR=/var/lib/magicpassword

PORT=${MP_PORT:-8888}
TOKEN=${MP_TOKEN:-}
STALE=${MP_STALE_DAYS:-360}
VERSION=${MP_VERSION:-}
ASSUME_YES=${MP_YES:-}
GEN_TOKEN=no
DRY_RUN=no
MODE=install
PURGE=no

# --- output ------------------------------------------------------------------

if [ -t 1 ]; then
  B=$(printf '\033[1m'); D=$(printf '\033[2m'); R=$(printf '\033[31m')
  G=$(printf '\033[32m'); Y=$(printf '\033[33m'); X=$(printf '\033[0m')
else
  B='' D='' R='' G='' Y='' X=''
fi
msg()  { printf '%s==>%s %s\n' "$G" "$X" "$*"; }
note() { printf '%s%s%s\n' "$D" "$*" "$X"; }
warn() { printf '%swarning%s: %s\n' "$Y" "$X" "$*" >&2; }
err()  { printf '%serror%s: %s\n' "$R" "$X" "$*" >&2; }
die()  { err "$*"; exit 1; }

usage() {
  cat <<'EOF'
MagicPassword — sync server installer (Linux, systemd)

  curl -fsSL https://raw.githubusercontent.com/aginies/magicpassword/main/scripts/install-server.sh | sh

Options (also accepted as MP_* environment variables):
  --port N            listen port (default 8888)            [MP_PORT]
  --token T           registration token (REGISTRATION_TOKEN) [MP_TOKEN]
  --gen-token         generate a random token (openssl / urandom)
  --stale-days N      purge inactive accounts (default 360, 0 = never)
                                                              [MP_STALE_DAYS]
  --version TAG       install this release (default: latest)  [MP_VERSION]
  --repo OWNER/NAME   another repository (fork)             [MP_REPO]
  --yes, -y           no questions (default values for everything) [MP_YES]
  --dry-run           print the plan, change nothing
  --uninstall         remove the service (keeps database + config)
  --purge             with --uninstall: also remove the database, the
                      configuration and the system account
  -h, --help           this help

What the installation does:
  - downloads magicpassword-sync-<tag>-linux-x64.tar.gz from the GitHub
    Release and verifies its SHA256 checksum (SHA256SUMS from the same release);
  - creates the "magicpassword" system account if it does not exist;
  - installs the binary in /usr/local/bin and the hardened unit in
    /etc/systemd/system (no existing file is lost: everything is backed up
    and restored if a step fails);
  - writes /etc/default/magicpassword-sync (port, token, inactive days)
    — an existing file is never overwritten;
  - enables and starts the service, then checks that it responds;
  - rolls back all changes if any step fails.

On Windows / macOS / without systemd: see INSTALL.md (build from source,
or the Windows zip for the server).
EOF
}

# --- options -----------------------------------------------------------------

needval() { [ "$#" -ge 2 ] || die "$1 requires a value"; }

while [ "$#" -gt 0 ]; do
  case $1 in
    --port)         needval "$@"; PORT=$2; shift 2 ;;
    --port=*)       PORT=${1#*=}; shift ;;
    --token)        needval "$@"; TOKEN=$2; shift 2 ;;
    --token=*)      TOKEN=${1#*=}; shift ;;
    --gen-token)    GEN_TOKEN=yes; shift ;;
    --stale-days)   needval "$@"; STALE=$2; shift 2 ;;
    --stale-days=*) STALE=${1#*=}; shift ;;
    --version)      needval "$@"; VERSION=$2; shift 2 ;;
    --version=*)    VERSION=${1#*=}; shift ;;
    --repo)         needval "$@"; REPO=$2; shift 2 ;;
    --repo=*)       REPO=${1#*=}; shift ;;
    --yes|-y)       ASSUME_YES=yes; shift ;;
    --dry-run)      DRY_RUN=yes; shift ;;
    --uninstall)    MODE=uninstall; shift ;;
    --purge)        PURGE=yes; shift ;;
    -h|--help)      usage; exit 0 ;;
    *)              die "unknown option: $1 (--help for usage)" ;;
  esac
done

# --- validation --------------------------------------------------------------

is_num() { case $1 in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

is_num "$PORT" || die "invalid port: $PORT"
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "port out of range: $PORT"
is_num "$STALE" || die "invalid stale-days: $STALE"
case $TOKEN in
  '') ;;
  *[!A-Za-z0-9._~+-]*) die "invalid token: allowed characters are A-Z a-z 0-9 . _ - ~ +" ;;
esac

if [ "$GEN_TOKEN" = yes ]; then
  if command -v openssl >/dev/null 2>&1; then
    TOKEN=$(openssl rand -hex 32)
  else
    TOKEN=$(od -vN 32 -An -tx1 /dev/urandom | tr -d ' \n')
  fi
  [ -n "$TOKEN" ] || die "token generation failed"
fi

# --- interactive? -------------------------------------------------------------
# Under `curl | sh`, stdin is the script itself: questions therefore always
# read /dev/tty, never stdin. Without a tty (CI, cron), --yes or the values
# passed as options/environment variables are enough.

INTERACTIVE=no
have_tty() { (exec >/dev/tty) 2>/dev/null; }
if [ -z "$ASSUME_YES" ] && [ "${MP_NONINTERACTIVE:-}" != 1 ] && [ "$DRY_RUN" = no ]; then
  if have_tty; then
    INTERACTIVE=yes
  fi
fi

ask() { # $1=variable $2=question $3=default — reads /dev/tty
  _ask_v=$1 _ask_q=$2 _ask_d=$3 _ask_r=
  printf '  %s [%s] : ' "$_ask_q" "$_ask_d"
  if ! IFS= read -r _ask_r >/dev/tty; then _ask_r=; fi
  [ -n "$_ask_r" ] || _ask_r=$_ask_d
  eval "$_ask_v=\$_ask_r"
}

confirm() { # $1=question $2=default (y|n) → exit code 0 = yes
  _cf_q=$1 _cf_d=$2 _cf_r=
  if [ "$_cf_d" = y ]; then
    printf '  %s [Y/n] : ' "$_cf_q"
  else
    printf '  %s [y/N] : ' "$_cf_q"
  fi
  if ! IFS= read -r _cf_r >/dev/tty; then _cf_r=; fi
  case $_cf_r in
    y|Y|yes) [ "$_cf_d" = y ] && return 0 || return 1 ;;
    n|N|no) [ "$_cf_d" = y ] && return 1 || return 0 ;;
    *) [ "$_cf_d" = y ] && return 0 || return 1 ;;
  esac
}

# --- wizard ------------------------------------------------------------------

if [ "$INTERACTIVE" = yes ] && [ "$MODE" = install ]; then
  printf '%sMagicPassword — sync server installation%s\n\n' "$B" "$X"
  ask PORT "Listen port" "$PORT"
  if [ -n "$TOKEN" ]; then
    note "  registration token already provided (--token / MP_TOKEN) — kept"
  else
    if confirm "Generate a registration token now? (recommended if the server is exposed to the internet)" y; then
      if command -v openssl >/dev/null 2>&1; then
        TOKEN=$(openssl rand -hex 32)
      else
        TOKEN=$(od -vN 32 -An -tx1 /dev/urandom | tr -d ' \n')
      fi
    else
      ask TOKEN "Registration token (empty = open registration)" ''
    fi
  fi
  ask STALE "Days before purging inactive accounts (0 = never)" "$STALE"
  printf '\n'
fi

# --- summary + confirmation (install mode only) --------------------------------

if [ "$MODE" = install ]; then
  mask_token() {
    if [ -n "$TOKEN" ]; then
      printf 'set (%s characters)' "${#TOKEN}"
    else
      printf 'none — registration OPEN TO EVERYONE'
    fi
  }

  if [ -n "$VERSION" ]; then
    case $VERSION in v*) _rt=$VERSION ;; *) _rt=v$VERSION ;; esac
  else
    _rt='latest published'
  fi

  cat <<EOF
  Repository : $REPO
  Release    : $_rt
  Binary     : $BIN_PATH
  Unit       : $UNIT_PATH
  Config     : $DEFAULTS_PATH
  Port       : $PORT
  Days       : $STALE
  Token      : $(mask_token)
EOF

  if [ "$INTERACTIVE" = yes ]; then
    printf '\n'
    confirm "Continue?" y || { note 'cancelled.'; exit 0; }
  fi

  if [ "$DRY_RUN" = yes ]; then
    note ""
    note "dry-run: nothing was modified."
    exit 0
  fi
fi

# --- preflight: root, commands, download ---------------------------------------

if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "root required (and sudo not found)"
  SUDO=sudo
  [ "$MODE" = install ] && note "installing via sudo…"
else
  SUDO=''
fi
run_root() { # run as root ($SUDO empty if already root)
  if [ -n "$SUDO" ]; then sudo "$@"; else "$@"; fi
}

command -v systemctl >/dev/null 2>&1 || die "systemd required (systemctl not found)"
for _c in tar sha256sum; do
  command -v "$_c" >/dev/null 2>&1 || die "required command not found: $_c"
done
if command -v curl >/dev/null 2>&1; then
  DL=curl
elif command -v wget >/dev/null 2>&1; then
  DL=wget
else
  die "curl or wget required to download"
fi

fetch() { # $1=url $2=output file ('-' = stdout)
  if [ "$DL" = curl ]; then
    if [ "$2" = - ]; then curl -fsSL --retry 3 "$1"; else curl -fsSL --retry 3 -o "$2" "$1"; fi
  else
    if [ "$2" = - ]; then wget -qO- "$1"; else wget -qO "$2" "$1"; fi
  fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/magicpassword-install.XXXXXX") || die "mktemp failed"

# --- uninstall ------------------------------------------------------------------

cmd_uninstall() {
  if [ -z "$ASSUME_YES" ] && have_tty; then
    printf '\n'
    confirm "Uninstall $SERVICE?" n || { note 'cancelled.'; exit 0; }
  fi

  run_root systemctl disable --now "$SERVICE" >/dev/null 2>&1 || :

  _removed=''
  if [ -e "$UNIT_PATH" ]; then run_root rm -f "$UNIT_PATH"; _removed='yes'; fi
  if [ -e "$BIN_PATH" ]; then run_root rm -f "$BIN_PATH"; _removed='yes'; fi
  run_root systemctl daemon-reload >/dev/null 2>&1 || :

  if [ "$PURGE" = yes ]; then
    if [ -z "$ASSUME_YES" ]; then
      warn "--purge: the database (encrypted vaults!), the configuration and the account will be removed."
      if have_tty; then
        confirm "Confirm removal of the DATA?" n || die "cancelled — nothing removed"
      else
        die "--purge without --yes: re-run with --yes to accept data removal"
      fi
    fi
    run_root rm -rf "$DATA_DIR"
    [ -e "$DEFAULTS_PATH" ] && run_root rm -f "$DEFAULTS_PATH"
    id "$MP_USER" >/dev/null 2>&1 && run_root userdel "$MP_USER" || :
    msg "Full uninstall completed (data removed)."
  else
    msg "Service uninstalled${_removed:+ (files removed)}."
    note "Kept: $DEFAULTS_PATH and $DATA_DIR (database)."
    note "To remove everything as well: re-run with --uninstall --purge --yes"
  fi
  exit 0
}

if [ "$MODE" = uninstall ]; then
  cmd_uninstall
fi

# --- version detection -------------------------------------------------------------

resolve_tag() {
  if [ -n "$VERSION" ]; then
    case $VERSION in
      v*) TAG=$VERSION ;;
      *)  TAG=v$VERSION ;;
    esac
    return 0
  fi
  note "looking up the latest release of $REPO…"
  _json=$(fetch "https://api.github.com/repos/$REPO/releases/latest" -) ||
    die "GitHub API unreachable — specify --version vX.Y.Z (see /releases)"
  TAG=$(printf '%s' "$_json" | grep -o '"tag_name":[^,}]*' | head -n 1 | cut -d'"' -f4)
  [ -n "$TAG" ] || die "no release found for $REPO"
}

# --- backup / rollback ---------------------------------------------------------------

MODIFIED=no
UNIT_BACKUP='' BIN_BACKUP='' DEF_BACKUP=''
UNIT_CREATED=no BIN_CREATED=no DEF_CREATED=no

# shellcheck disable=SC2329 # called via trap
rollback() {
  [ "$MODIFIED" = yes ] || return 0
  warn "Failure midway — restoring the previous state…"
  run_root systemctl disable --now "$SERVICE" >/dev/null 2>&1 || :
  if [ "$UNIT_CREATED" = yes ]; then
    run_root rm -f "$UNIT_PATH"
  elif [ -n "$UNIT_BACKUP" ]; then
    run_root cp -a "$TMP/$UNIT_BACKUP" "$UNIT_PATH"
  fi
  if [ "$BIN_CREATED" = yes ]; then
    run_root rm -f "$BIN_PATH"
  elif [ -n "$BIN_BACKUP" ]; then
    run_root cp -a "$TMP/$BIN_BACKUP" "$BIN_PATH"
  fi
  if [ "$DEF_CREATED" = yes ]; then
    run_root rm -f "$DEFAULTS_PATH"
  elif [ -n "$DEF_BACKUP" ]; then
    run_root cp -a "$TMP/$DEF_BACKUP" "$DEFAULTS_PATH"
  fi
  run_root systemctl daemon-reload >/dev/null 2>&1 || :
  warn "Rollback completed."
}

# shellcheck disable=SC2329 # called via trap
on_exit() {
  _rc=$?
  trap - EXIT
  if [ "$_rc" -ne 0 ]; then
    rollback || warn "rollback incomplete — check manually"
  fi
  rm -rf "$TMP"
}
trap on_exit EXIT

# --- installation ----------------------------------------------------------------------

resolve_tag

ASSET="magicpassword-sync-$TAG-linux-x64.tar.gz"
BASE="https://github.com/$REPO/releases/download/$TAG"

msg "downloading $ASSET…"
fetch "$BASE/$ASSET" "$TMP/$ASSET" ||
  die "download failed: $BASE/$ASSET — does the release exist? (--version)"
fetch "$BASE/SHA256SUMS" "$TMP/SHA256SUMS" ||
  die "SHA256SUMS not found in the release — verification impossible, aborting"

# SHA256SUMS lines carry a "./" prefix (generated by `find .`): strip it before
# comparing.
_expected=$(awk -v f="$ASSET" '{ n=$2; sub(/^\.\//,"",n); sub(/^\*/,"",n); if (n == f) { print $1; exit } }' "$TMP/SHA256SUMS")
[ -n "$_expected" ] || die "no checksum for $ASSET in SHA256SUMS"
( cd "$TMP" && printf '%s  %s\n' "$_expected" "$ASSET" | sha256sum -c >/dev/null ) ||
  die "INTEGRITY CHECK FAILED — archive corrupted or tampered with, aborting"
note "SHA256 checksum verified: $_expected"

tar -xzf "$TMP/$ASSET" -C "$TMP" || die "extraction failed"
PKG="$TMP/magicpassword-sync-$TAG"
[ -f "$PKG/magicpassword-sync-server" ] && [ -f "$PKG/magicpassword-sync.service" ] ||
  die "unexpected archive content (binary + systemd unit expected)"

# system account
if ! id "$MP_USER" >/dev/null 2>&1; then
  run_root useradd --system --no-create-home --shell /usr/sbin/nologin "$MP_USER" ||
    die "failed to create system account $MP_USER"
  note "system account $MP_USER created"
fi

# binary (backed up if it already existed)
MODIFIED=yes
run_root mkdir -p "$(dirname "$BIN_PATH")" "$(dirname "$UNIT_PATH")" "$(dirname "$DEFAULTS_PATH")"
if [ -e "$BIN_PATH" ]; then
  cp -a "$BIN_PATH" "$TMP/backup_bin" && BIN_BACKUP=backup_bin
else
  BIN_CREATED=yes
fi
run_root install -m 0755 "$PKG/magicpassword-sync-server" "$BIN_PATH" ||
  die "binary installation failed ($BIN_PATH)"

# systemd unit
if [ -e "$UNIT_PATH" ]; then
  cp -a "$UNIT_PATH" "$TMP/backup_unit" && UNIT_BACKUP=backup_unit
else
  UNIT_CREATED=yes
fi
run_root install -m 0644 "$PKG/magicpassword-sync.service" "$UNIT_PATH" ||
  die "unit installation failed ($UNIT_PATH)"

# configuration: never overwritten if present
if [ -e "$DEFAULTS_PATH" ]; then
  cp -a "$DEFAULTS_PATH" "$TMP/backup_defaults" && DEF_BACKUP=backup_defaults
  warn "$DEFAULTS_PATH already exists — kept as is."
  if [ -n "$TOKEN" ]; then
    note "the provided token was NOT applied; add REGISTRATION_TOKEN=… manually there if desired"
  fi
  # The service's actual port is the one in the kept file (the unit loads it
  # after its Environment= lines): that is what must be probed, not --port.
  _p=$(sed -nE 's/^PORT=([0-9]+)$/\1/p' "$DEFAULTS_PATH" | tail -n 1)
  [ -n "$_p" ] && PORT=$_p
else
  DEF_CREATED=yes
  {
    printf '# %s — created by scripts/install-server.sh\n' "$DEFAULTS_PATH"
    printf "# Reloaded by the systemd unit (EnvironmentFile=). After changing:\n"
    printf '#   sudo systemctl restart %s\n' "$SERVICE"
    printf 'PORT=%s\n' "$PORT"
    printf 'DB_PATH=%s/magicpassword_server.db\n' "$DATA_DIR"
    printf 'STALE_DAYS=%s\n' "$STALE"
    if [ -n "$TOKEN" ]; then
      printf 'REGISTRATION_TOKEN=%s\n' "$TOKEN"
    fi
  } > "$TMP/new-defaults"
  run_root install -m 0644 "$TMP/new-defaults" "$DEFAULTS_PATH" ||
    die "failed to write $DEFAULTS_PATH"
fi

# start
run_root systemctl daemon-reload
if run_root systemctl is-enabled --quiet "$SERVICE" 2>/dev/null; then
  run_root systemctl restart "$SERVICE" ||
    die "the service does not start — journalctl -u $SERVICE"
else
  run_root systemctl enable --now "$SERVICE" ||
    die "service activation failed — journalctl -u $SERVICE"
fi

# check: the service is up and the port responds
_probe=''
if command -v curl >/dev/null 2>&1; then
  _probe=yes
fi
_i=0 _alive=no
while [ "$_i" -lt 15 ]; do
  if run_root systemctl is-active --quiet "$SERVICE"; then
    if [ -z "$_probe" ] || curl -s -o /dev/null "http://127.0.0.1:$PORT/"; then
      _alive=yes
      break
    fi
  fi
  sleep 1
  _i=$((_i + 1))
done
[ "$_alive" = yes ] ||
  die "the service is installed but does not respond on port $PORT — journalctl -u $SERVICE"

MODIFIED=no # installation complete: no more rollback needed

# --- final report ----------------------------------------------------------------------

# firewall hint per distribution
_fw=''
# shellcheck source=/dev/null
. /etc/os-release 2>/dev/null || :
case ${ID:-}${ID_LIKE:-} in
  *fedora*|*rhel*|*centos*)
    _fw="sudo firewall-cmd --permanent --add-port=$PORT/tcp && sudo firewall-cmd --reload" ;;
  *suse*)
    _fw="sudo firewall-cmd --permanent --add-port=$PORT/tcp && sudo firewall-cmd --reload" ;;
  *debian*|*ubuntu*)
    _fw="sudo ufw allow $PORT/tcp" ;;
  *)
    _fw="open port $PORT/tcp in your firewall (ufw, firewalld, nftables…)" ;;
esac

printf '\n'
msg "$SERVICE $TAG installed and started."
cat <<EOF

  Status : systemctl status $SERVICE
  Logs   : journalctl -u $SERVICE -f
  DB     : $DATA_DIR/   ← BACK UP THIS (encrypted vaults)
  Config : $DEFAULTS_PATH

Next steps:
  1. $_fw
  2. The server speaks plain HTTP only: put it behind a TLS reverse proxy
     (Apache, Caddy, nginx…) for public exposure — Apache example:
     INSTALL.md, "Behind a TLS reverse proxy".
  3. In the app: Settings → sync account → http://<host>:$PORT
EOF

if [ -n "$TOKEN" ]; then
  printf "\n%sRegistration token (to register an account in the app):%s\n" "$B" "$X"
  printf '  %s\n' "$TOKEN"
  note "This token is stored only in $DEFAULTS_PATH — note it down now."
fi

exit 0