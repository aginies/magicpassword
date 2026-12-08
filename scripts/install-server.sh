#!/bin/sh
# MagicPassword — installateur « une ligne » du serveur de synchronisation
# (Linux, systemd).
#
# Usage :
#   curl -fsSL https://raw.githubusercontent.com/aginies/magicpassword/main/scripts/install-server.sh | sh
#
# Mode non interactif (options après `--`, ou variables MP_* ; voir --help) :
#   curl -fsSL ... | sh -s -- --port 9443 --yes
#
# Dépendances : sh POSIX (dash compris), curl ou wget, tar, sha256sum,
# systemd. Le script est relançable : réinstaller une version met à jour
# binaire + unité sans toucher à la base ni à /etc/default/magicpassword-sync.
#
# Le serveur ne parle que du HTTP en clair : le placer derrière un reverse
# proxy TLS (Apache, Caddy, nginx…) — voir INSTALL.md, section « reverse proxy ».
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

# --- sortie -----------------------------------------------------------------

if [ -t 1 ]; then
  B=$(printf '\033[1m'); D=$(printf '\033[2m'); R=$(printf '\033[31m')
  G=$(printf '\033[32m'); Y=$(printf '\033[33m'); X=$(printf '\033[0m')
else
  B='' D='' R='' G='' Y='' X=''
fi
msg()  { printf '%s==>%s %s\n' "$G" "$X" "$*"; }
note() { printf '%s%s%s\n' "$D" "$*" "$X"; }
warn() { printf '%sattention%s: %s\n' "$Y" "$X" "$*" >&2; }
err()  { printf '%serreur%s: %s\n' "$R" "$X" "$*" >&2; }
die()  { err "$*"; exit 1; }

usage() {
  cat <<'EOF'
MagicPassword — installateur du serveur de synchronisation (Linux, systemd)

  curl -fsSL https://raw.githubusercontent.com/aginies/magicpassword/main/scripts/install-server.sh | sh

Options (aussi acceptées en variables d'environnement MP_*) :
  --port N            port d'écoute (défaut 8888)            [MP_PORT]
  --token T           jeton d'inscription (REGISTRATION_TOKEN) [MP_TOKEN]
  --gen-token         génère un jeton aléatoire (openssl / urandom)
  --stale-days N      purge des comptes inactifs (défaut 360, 0 = jamais)
                                                              [MP_STALE_DAYS]
  --version TAG       installe cette release (défaut : dernière)  [MP_VERSION]
  --repo OWNER/NOM    autre dépôt (fork)                     [MP_REPO]
  --yes, -y           sans question (valeurs par défaut pour tout) [MP_YES]
  --dry-run           affiche le plan, ne change rien
  --uninstall         retire le service (conserve base + config)
  --purge             avec --uninstall : supprime aussi la base, la
                      configuration et le compte système
  -h, --help           cette aide

Ce que fait l'installation :
  - télécharge magicpassword-sync-<tag>-linux-x64.tar.gz depuis la Release
    GitHub et vérifie sa somme SHA256 (SHA256SUMS de la même release) ;
  - crée le compte système « magicpassword » s'il n'existe pas ;
  - installe le binaire dans /usr/local/bin et l'unité durcie dans
    /etc/systemd/system (aucun fichier existant n'est perdu : tout est
    sauvegardé et restauré si une étape échoue) ;
  - écrit /etc/default/magicpassword-sync (port, jeton, jours d'inactivité)
    — un fichier déjà présent n'est jamais écrasé ;
  - active et démarre le service, puis vérifie qu'il répond ;
  - annule toutes les modifications si une étape échoue.

Sous Windows / macOS / sans systemd : voir INSTALL.md (build depuis les
sources, ou zip Windows pour le serveur).
EOF
}

# --- options ----------------------------------------------------------------

needval() { [ "$#" -ge 2 ] || die "$1 attend une valeur"; }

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
    *)              die "option inconnue : $1 (--help pour l'aide)" ;;
  esac
done

# --- validation --------------------------------------------------------------

is_num() { case $1 in ''|*[!0-9]*) return 1 ;; *) return 0 ;; esac; }

is_num "$PORT" || die "port invalide : $PORT"
[ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die "port hors bornes : $PORT"
is_num "$STALE" || die "stale-days invalide : $STALE"
case $TOKEN in
  '') ;;
  *[!A-Za-z0-9._~+-]*) die "jeton invalide : caractères autorisés A-Z a-z 0-9 . _ - ~ +" ;;
esac

if [ "$GEN_TOKEN" = yes ]; then
  if command -v openssl >/dev/null 2>&1; then
    TOKEN=$(openssl rand -hex 32)
  else
    TOKEN=$(od -vN 32 -An -tx1 /dev/urandom | tr -d ' \n')
  fi
  [ -n "$TOKEN" ] || die "génération de jeton échouée"
fi

# --- interactif ? -------------------------------------------------------------
# En `curl | sh`, stdin est le script lui-même : les questions lisent donc
# toujours /dev/tty, jamais stdin. Sans tty (CI, cron), --yes ou les valeurs
# passées en options/fonts d'environnement suffisent.

INTERACTIVE=no
have_tty() { (exec >/dev/tty) 2>/dev/null; }
if [ -z "$ASSUME_YES" ] && [ "${MP_NONINTERACTIVE:-}" != 1 ] && [ "$DRY_RUN" = no ]; then
  if have_tty; then
    INTERACTIVE=yes
  fi
fi

ask() { # $1=variable $2=question $3=défaut — lit /dev/tty
  _ask_v=$1 _ask_q=$2 _ask_d=$3 _ask_r=
  printf '  %s [%s] : ' "$_ask_q" "$_ask_d"
  if ! IFS= read -r _ask_r >/dev/tty; then _ask_r=; fi
  [ -n "$_ask_r" ] || _ask_r=$_ask_d
  eval "$_ask_v=\$_ask_r"
}

confirm() { # $1=question $2=défaut (y|n) → code retour 0 = oui
  _cf_q=$1 _cf_d=$2 _cf_r=
  if [ "$_cf_d" = y ]; then
    printf '  %s [O/n] : ' "$_cf_q"
  else
    printf '  %s [o/N] : ' "$_cf_q"
  fi
  if ! IFS= read -r _cf_r >/dev/tty; then _cf_r=; fi
  case $_cf_r in
    o|O|y|Y) [ "$_cf_d" = y ] && return 0 || return 1 ;;
    n|N|non) [ "$_cf_d" = y ] && return 1 || return 0 ;;
    *) [ "$_cf_d" = y ] && return 0 || return 1 ;;
  esac
}

# --- assistant (wizard) --------------------------------------------------------

if [ "$INTERACTIVE" = yes ] && [ "$MODE" = install ]; then
  printf '%sMagicPassword — installation du serveur de synchronisation%s\n\n' "$B" "$X"
  ask PORT "Port d'écoute" "$PORT"
  if [ -n "$TOKEN" ]; then
    note "  jeton d'inscription déjà fourni (--token / MP_TOKEN) — conservé"
  else
    if confirm "Générer un jeton d'inscription maintenant ? (recommandé si le serveur est exposé sur internet)" y; then
      if command -v openssl >/dev/null 2>&1; then
        TOKEN=$(openssl rand -hex 32)
      else
        TOKEN=$(od -vN 32 -An -tx1 /dev/urandom | tr -d ' \n')
      fi
    else
      ask TOKEN "Jeton d'inscription (vide = inscription ouverte)" ''
    fi
  fi
  ask STALE "Jours avant purge des comptes inactifs (0 = jamais)" "$STALE"
  printf '\n'
fi

# --- résumé + confirmation (mode installation uniquement) ----------------------

if [ "$MODE" = install ]; then
  mask_token() {
    if [ -n "$TOKEN" ]; then
      printf 'défini (%s caractères)' "${#TOKEN}"
    else
      printf 'aucun — inscription OUVERT À TOUT LE MONDE'
    fi
  }

  if [ -n "$VERSION" ]; then
    case $VERSION in v*) _rt=$VERSION ;; *) _rt=v$VERSION ;; esac
  else
    _rt='dernière publiée'
  fi

  cat <<EOF
  Dépôt      : $REPO
  Release    : $_rt
  Binaire    : $BIN_PATH
  Unité      : $UNIT_PATH
  Config     : $DEFAULTS_PATH
  Port       : $PORT
  Jours      : $STALE
  Jeton      : $(mask_token)
EOF

  if [ "$INTERACTIVE" = yes ]; then
    printf '\n'
    confirm "Poursuivre ?" y || { note 'annulé.'; exit 0; }
  fi

  if [ "$DRY_RUN" = yes ]; then
    note ""
    note "dry-run : rien n'a été modifié."
    exit 0
  fi
fi

# --- préavis : root, commandes, téléchargement --------------------------------

if [ "$(id -u)" -ne 0 ]; then
  command -v sudo >/dev/null 2>&1 || die "root requis (et sudo introuvable)"
  SUDO=sudo
  [ "$MODE" = install ] && note "installation via sudo…"
else
  SUDO=''
fi
run_root() { # exécute en root ($SUDO vide si déjà root)
  if [ -n "$SUDO" ]; then sudo "$@"; else "$@"; fi
}

command -v systemctl >/dev/null 2>&1 || die "systemd requis (systemctl introuvable)"
for _c in tar sha256sum; do
  command -v "$_c" >/dev/null 2>&1 || die "commande requise introuvable : $_c"
done
if command -v curl >/dev/null 2>&1; then
  DL=curl
elif command -v wget >/dev/null 2>&1; then
  DL=wget
else
  die "curl ou wget requis pour télécharger"
fi

fetch() { # $1=url $2=fichier de sortie ('-' = stdout)
  if [ "$DL" = curl ]; then
    if [ "$2" = - ]; then curl -fsSL --retry 3 "$1"; else curl -fsSL --retry 3 -o "$2" "$1"; fi
  else
    if [ "$2" = - ]; then wget -qO- "$1"; else wget -qO "$2" "$1"; fi
  fi
}

TMP=$(mktemp -d "${TMPDIR:-/tmp}/magicpassword-install.XXXXXX") || die "mktemp échoué"

# --- désinstallation -----------------------------------------------------------

cmd_uninstall() {
  if [ -z "$ASSUME_YES" ] && have_tty; then
    printf '\n'
    confirm "Désinstaller $SERVICE ?" n || { note 'annulé.'; exit 0; }
  fi

  run_root systemctl disable --now "$SERVICE" >/dev/null 2>&1 || :

  _removed=''
  if [ -e "$UNIT_PATH" ]; then run_root rm -f "$UNIT_PATH"; _removed='oui'; fi
  if [ -e "$BIN_PATH" ]; then run_root rm -f "$BIN_PATH"; _removed='oui'; fi
  run_root systemctl daemon-reload >/dev/null 2>&1 || :

  if [ "$PURGE" = yes ]; then
    if [ -z "$ASSUME_YES" ]; then
      warn "--purge : la base (coffres chiffrés !), la configuration et le compte seront supprimés."
      if have_tty; then
        confirm "Confirmer la suppression des DONNÉES ?" n || die "annulé — rien supprimé"
      else
        die "--purge sans --yes : relancer avec --yes pour accepter la suppression des données"
      fi
    fi
    run_root rm -rf "$DATA_DIR"
    [ -e "$DEFAULTS_PATH" ] && run_root rm -f "$DEFAULTS_PATH"
    id "$MP_USER" >/dev/null 2>&1 && run_root userdel "$MP_USER" || :
    msg "Désinstallation complète (données supprimées)."
  else
    msg "Service désinstallé${_removed:+ (fichiers retirés)}."
    note "Conservés : $DEFAULTS_PATH et $DATA_DIR (base de données)."
    note "Pour tout supprimer aussi : relancer avec --uninstall --purge --yes"
  fi
  exit 0
}

if [ "$MODE" = uninstall ]; then
  cmd_uninstall
fi

# --- détection de la version ----------------------------------------------------

resolve_tag() {
  if [ -n "$VERSION" ]; then
    case $VERSION in
      v*) TAG=$VERSION ;;
      *)  TAG=v$VERSION ;;
    esac
    return 0
  fi
  note "recherche de la dernière release de $REPO…"
  _json=$(fetch "https://api.github.com/repos/$REPO/releases/latest" -) ||
    die "API GitHub injoignable — précisez --version vX.Y.Z (voir /releases)"
  TAG=$(printf '%s' "$_json" | grep -o '"tag_name":[^,}]*' | head -n 1 | cut -d'"' -f4)
  [ -n "$TAG" ] || die "aucune release trouvée pour $REPO"
}

# --- sauvegarde / retour arrière -------------------------------------------------

MODIFIED=no
UNIT_BACKUP='' BIN_BACKUP='' DEF_BACKUP=''
UNIT_CREATED=no BIN_CREATED=no DEF_CREATED=no

# shellcheck disable=SC2329 # appelée via trap
rollback() {
  [ "$MODIFIED" = yes ] || return 0
  warn "Échec en cours de route — restauration de l'état précédent…"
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
  warn "Retour arrière effectué."
}

# shellcheck disable=SC2329 # appelée via trap
on_exit() {
  _rc=$?
  trap - EXIT
  if [ "$_rc" -ne 0 ]; then
    rollback || warn "retour arrière incomplet — vérifier manuellement"
  fi
  rm -rf "$TMP"
}
trap on_exit EXIT

# --- installation ----------------------------------------------------------------

resolve_tag

ASSET="magicpassword-sync-$TAG-linux-x64.tar.gz"
BASE="https://github.com/$REPO/releases/download/$TAG"

msg "téléchargement de $ASSET…"
fetch "$BASE/$ASSET" "$TMP/$ASSET" ||
  die "téléchargement échoué : $BASE/$ASSET — la release existe-t-elle ? (--version)"
fetch "$BASE/SHA256SUMS" "$TMP/SHA256SUMS" ||
  die "SHA256SUMS introuvable dans la release — vérification impossible, abandon"

# Les lignes de SHA256SUMS portent un préfixe « ./ » (générées par `find .`) : on le
# retire avant de comparer.
_expected=$(awk -v f="$ASSET" '{ n=$2; sub(/^\.\//,"",n); sub(/^\*/,"",n); if (n == f) { print $1; exit } }' "$TMP/SHA256SUMS")
[ -n "$_expected" ] || die "aucune somme pour $ASSET dans SHA256SUMS"
( cd "$TMP" && printf '%s  %s\n' "$_expected" "$ASSET" | sha256sum -c >/dev/null ) ||
  die "VÉRIFICATION D'INTÉGRITÉ ÉCHOUÉE — archive corrompue ou altérée, abandon"
note "somme SHA256 vérifiée : $_expected"

tar -xzf "$TMP/$ASSET" -C "$TMP" || die "décompression échouée"
PKG="$TMP/magicpassword-sync-$TAG"
[ -f "$PKG/magicpassword-sync-server" ] && [ -f "$PKG/magicpassword-sync.service" ] ||
  die "contenu d'archive inattendu (binaire + unité systemd attendus)"

# compte système
if ! id "$MP_USER" >/dev/null 2>&1; then
  run_root useradd --system --no-create-home --shell /usr/sbin/nologin "$MP_USER" ||
    die "création du compte système $MP_USER échouée"
  note "compte système $MP_USER créé"
fi

# binaire (sauvegardé s'il existait déjà)
MODIFIED=yes
run_root mkdir -p "$(dirname "$BIN_PATH")" "$(dirname "$UNIT_PATH")" "$(dirname "$DEFAULTS_PATH")"
if [ -e "$BIN_PATH" ]; then
  cp -a "$BIN_PATH" "$TMP/backup_bin" && BIN_BACKUP=backup_bin
else
  BIN_CREATED=yes
fi
run_root install -m 0755 "$PKG/magicpassword-sync-server" "$BIN_PATH" ||
  die "installation du binaire échouée ($BIN_PATH)"

# unité systemd
if [ -e "$UNIT_PATH" ]; then
  cp -a "$UNIT_PATH" "$TMP/backup_unit" && UNIT_BACKUP=backup_unit
else
  UNIT_CREATED=yes
fi
run_root install -m 0644 "$PKG/magicpassword-sync.service" "$UNIT_PATH" ||
  die "installation de l'unité échouée ($UNIT_PATH)"

# configuration : jamais écrasée si présente
if [ -e "$DEFAULTS_PATH" ]; then
  cp -a "$DEFAULTS_PATH" "$TMP/backup_defaults" && DEF_BACKUP=backup_defaults
  warn "$DEFAULTS_PATH existe déjà — conservé tel quel."
  if [ -n "$TOKEN" ]; then
    note "le jeton fourni n'a PAS été appliqué ; ajoutez-y REGISTRATION_TOKEN=… manuellement si voulu"
  fi
  # Le port réel du service est celui du fichier conservé (l'unité le charge
  # après ses Environment=) : c'est lui qu'il faut sonder, pas --port.
  _p=$(sed -nE 's/^PORT=([0-9]+)$/\1/p' "$DEFAULTS_PATH" | tail -n 1)
  [ -n "$_p" ] && PORT=$_p
else
  DEF_CREATED=yes
  {
    printf '# %s — créé par scripts/install-server.sh\n' "$DEFAULTS_PATH"
    printf "# Rechargé par l'unité systemd (EnvironmentFile=). Après modification :\n"
    printf '#   sudo systemctl restart %s\n' "$SERVICE"
    printf 'PORT=%s\n' "$PORT"
    printf 'DB_PATH=%s/magicpassword_server.db\n' "$DATA_DIR"
    printf 'STALE_DAYS=%s\n' "$STALE"
    if [ -n "$TOKEN" ]; then
      printf 'REGISTRATION_TOKEN=%s\n' "$TOKEN"
    fi
  } > "$TMP/new-defaults"
  run_root install -m 0644 "$TMP/new-defaults" "$DEFAULTS_PATH" ||
    die "écriture de $DEFAULTS_PATH échouée"
fi

# démarrage
run_root systemctl daemon-reload
if run_root systemctl is-enabled --quiet "$SERVICE" 2>/dev/null; then
  run_root systemctl restart "$SERVICE" ||
    die "le service ne démarre pas — journalctl -u $SERVICE"
else
  run_root systemctl enable --now "$SERVICE" ||
    die "activation du service échouée — journalctl -u $SERVICE"
fi

# vérification : le service tient et le port répond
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
  die "le service est installé mais ne répond pas sur le port $PORT — journalctl -u $SERVICE"

MODIFIED=no # installation terminée : plus de retour arrière nécessaire

# --- rapport final ----------------------------------------------------------------

# indice pare-feu selon la distribution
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
    _fw="ouvrir le port $PORT/tcp dans votre pare-feu (ufw, firewalld, nftables…)" ;;
esac

printf '\n'
msg "$SERVICE $TAG installé et démarré."
cat <<EOF

  État   : systemctl status $SERVICE
  Journaux : journalctl -u $SERVICE -f
  Base   : $DATA_DIR/   ← SAUVEGARDER (coffres chiffrés)
  Config : $DEFAULTS_PATH

Prochaines étapes :
  1. $_fw
  2. Le serveur n'écoute que du HTTP en clair : le placer derrière un
     reverse proxy TLS (Apache, Caddy, nginx…) pour l'exposition publique —
     exemple Apache : INSTALL.md, « Behind a TLS reverse proxy ».
  3. Dans l'app : Réglages → compte de sync → http://<hôte>:$PORT
EOF

if [ -n "$TOKEN" ]; then
  printf "\n%sJeton d'inscription (pour enregistrer un compte dans l'app) :%s\n" "$B" "$X"
  printf '  %s\n' "$TOKEN"
  note "Ce jeton n'est stocké que dans $DEFAULTS_PATH — notez-le maintenant."
fi

exit 0