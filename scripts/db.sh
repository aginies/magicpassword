#!/usr/bin/env bash
#
# MagicPassword — inspection et maintenance DIRECTES de la base SQLite du
# serveur de synchronisation (aucun build Dart requis, juste `sqlite3`).
#
# Le serveur ne stocke que du chiffré (E2E) : rien ici ne permet de lire un
# coffre, seulement sa taille, sa version et sa date de dernier push.
#
# Base traitée (par ordre de priorité) :
#   --db CHEMIN > $DB_PATH > server/magicpassword_server.db (ou ./… dans $PWD)
#
# Usage :
#   scripts/db.sh [COMMANDE] [options]
#
# Commandes (lecture seule, la base n'est jamais modifiée) :
#   status | st           vue d'ensemble : taille, schéma, compteurs (défaut)
#   users                 comptes + état du coffre (version, dernier push)
#       --stale <N>       n'affiche que les comptes inactifs depuis N jours
#   vaults                coffres utilisateurs (taille du blob, version, dates)
#   sessions              sessions, avec compte et état (active / expirée)
#   groups                groupes de partage + membres (schéma ≥ 0.9.5)
#   sql <requête>         requête SQL libre, en lecture seule
#
# Commandes d'écriture (confirmation demandée, sauf --yes) :
#   purge-sessions        supprime les sessions expirées
#   vacuum                compacte la base et tronque le WAL
#   backup [FICHIER]      copie cohérente (sqlite3 .backup), horodatée par défaut
#
# Options globales :
#   --db CHEMIN           base à traiter (voir ci-dessus)
#   --yes, -y             ne pas demander confirmation (écritures)
#   --help, -h            cette aide
#
# Exemples :
#   scripts/db.sh                                   # état de server/…
#   scripts/db.sh users --stale 30                   # comptes dormants
#   scripts/db.sh sql "SELECT email FROM users WHERE id = 2"
#   scripts/db.sh backup                             # …db.2026-12-02-1015.bak
#   scripts/db.sh purge-sessions --yes
#   scripts/db.sh status --db /var/lib/magicpassword/server.db
#
# Dépendances : bash, sqlite3, git (pour retrouver la racine du dépôt).
set -euo pipefail

cd "$(git rev-parse --show-toplevel 2>/dev/null || echo .)"

# --- sortie ----------------------------------------------------------------
if [ -t 1 ]; then
  BOLD=$'\e[1m'; DIM=$'\e[2m'; RED=$'\e[31m'; YELLOW=$'\e[33m'; RESET=$'\e[0m'
else
  BOLD=''; DIM=''; RED=''; YELLOW=''; RESET=''
fi

err()  { printf '%serreur%s: %s\n' "$RED" "$RESET" "$*" >&2; }
warn() { printf '%sattention%s: %s\n' "$YELLOW" "$RESET" "$*" >&2; }
note() { printf '%s%s%s\n' "$DIM" "$*" "$RESET"; }
die()  { err "$*"; exit 1; }

usage() {
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "${BASH_SOURCE[0]}"
}

# --- arguments -------------------------------------------------------------
DB=''
ASSUME_YES=0
STALE_DAYS=${STALE_DAYS:-360}
STALE_SET=0
POSITIONAL=()

while [ $# -gt 0 ]; do
  case "$1" in
    --db)
      [ $# -ge 2 ] || die "--db nécessite un chemin."
      DB=$2; shift 2 ;;
    --yes|-y) ASSUME_YES=1; shift ;;
    --stale)
      [ $# -ge 2 ] || die "--stale nécessite un nombre de jours."
      STALE_DAYS=$2; STALE_SET=1; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    --) shift; POSITIONAL+=("$@"); break ;;
    *) POSITIONAL+=("$1"); shift ;;
  esac
done

CMD=${POSITIONAL[0]:-status}

if [ -z "$DB" ]; then
  if [ -n "${DB_PATH:-}" ]; then
    DB=$DB_PATH
  elif [ -f server/magicpassword_server.db ]; then
    DB=server/magicpassword_server.db
  elif [ -f magicpassword_server.db ]; then
    DB=magicpassword_server.db
  else
    DB=server/magicpassword_server.db
  fi
fi

command -v sqlite3 >/dev/null 2>&1 || die "sqlite3 est introuvable (paquet sqlite3)."
[ -f "$DB" ] || die "base introuvable : $DB
  (elle est créée au premier démarrage du serveur ; passer --db ou \$DB_PATH)"

# --- helpers SQL -----------------------------------------------------------
# Lecture seule : aucun verrou d'écriture, aucun WAL créé.
q() { sqlite3 -readonly -header -column "$DB" "$1"; }
# Valeur unique (sans en-tête ni colonne).
v() { sqlite3 -readonly "$DB" "$1"; }
# Écriture (chemin explicite, toujours derrière une confirmation).
w() { sqlite3 -bail "$DB" "$1"; }

has_table() {
  [ "$(v "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='$1';")" = 1 ]
}

now_ms() { echo $(( $(date +%s) * 1000 )); }

human_size() { LC_ALL=C numfmt --to=iec --suffix=B --format='%7.1f' "$1" 2>/dev/null || echo "$1"; }

# Taille d'un fichier en octets, GNU stat puis BSD stat (macOS).
file_size() {
  stat -c %s "$1" 2>/dev/null || stat -f %z "$1" 2>/dev/null || echo 0
}

confirm() {
  [ "$ASSUME_YES" = 1 ] && return 0
  printf '%s%s%s [OUI/non] ' "$BOLD" "$1" "$RESET"
  local reply=''
  read -r reply || true
  [ "$reply" = 'OUI' ] || { note 'annulé.'; return 1; }
}

db_size_note() {
  printf '%s%s%s  %s\n' "$BOLD" "$DB" "$RESET" "$(human_size "$(file_size "$DB")")"
  for ext in -wal -shm; do
    if [ -f "$DB$ext" ]; then
      note "  $(basename "$DB$ext") $(human_size "$(file_size "$DB$ext")")"
    fi
  done
}

# --- commandes -------------------------------------------------------------
cmd_status() {
  printf '%sMagicPassword — base du serveur de synchronisation%s\n\n' "$BOLD" "$RESET"
  db_size_note

  local schema='ancien (sans groupes)'
  if has_table groups; then schema='groupes de partage (≥ 0.9.5)'; fi

  printf '\n'
  local users vaults sessions active expired groups=0 members=0 gvaults=0
  users=$(v 'SELECT count(*) FROM users;')
  vaults=$(v 'SELECT count(*) FROM vaults;')
  sessions=$(v 'SELECT count(*) FROM sessions;')
  active=$(v "SELECT count(*) FROM sessions WHERE expires_at > $(now_ms);")
  expired=$(( sessions - active ))
  if has_table groups; then
    groups=$(v 'SELECT count(*) FROM groups;')
    members=$(v 'SELECT count(*) FROM group_members;')
    gvaults=$(v 'SELECT count(*) FROM group_vaults;')
  fi

  printf '  schéma        : %s\n' "$schema"
  printf '  comptes       : %s\n' "$users"
  printf '  coffres       : %s (%s de blobs)\n' "$vaults" \
    "$(human_size "$(v 'SELECT coalesce(sum(length(blob)),0) FROM vaults;')")"
  printf '  sessions      : %s (%s actives, %s expirées)\n' "$sessions" "$active" "$expired"
  if has_table groups; then
    printf '  groupes       : %s (%s membres, %s blobs)\n' "$groups" "$members" "$gvaults"
  fi

  local stale
  stale=$(v "SELECT count(*) FROM users WHERE last_access_at < $(( $(now_ms) - STALE_DAYS * 86400000 ));")
  if [ "$stale" -gt 0 ]; then
    printf '  %sinactifs >%s j : %s%s (purgés au démarrage si >360 j)\n' \
      "$YELLOW" "$STALE_DAYS" "$stale" "$RESET"
  fi

  if [ "$expired" -gt 0 ]; then
    printf '\n%s→ scripts/db.sh purge-sessions%s pour supprimer les sessions expirées.\n' "$DIM" "$RESET"
  fi
}

cmd_users() {
  local where='' label='comptes'
  # --stale a déjà été consommé au parsing : on ne filtre que si l'utilisateur
  # l'a demandé (sinon on liste tout).
  if [ "$STALE_SET" = 1 ]; then
    where="WHERE u.last_access_at < $(( $(now_ms) - STALE_DAYS * 86400000 ))"
    label="comptes inactifs depuis plus de $STALE_DAYS j"
  fi
  printf '%s%s%s\n\n' "$BOLD" "$label" "$RESET"
  q "SELECT u.id, u.email,
            date(u.created_at/1000,'unixepoch')             AS cree,
            datetime(u.last_access_at/1000,'unixepoch')     AS dernier_acces,
            CASE WHEN vt.user_id IS NULL THEN 'non' ELSE 'oui' END AS coffre,
            coalesce(vt.version, 0)                         AS ver,
            coalesce(length(vt.blob), 0)                    AS octets,
            CASE WHEN vt.user_id IS NULL THEN '-'
                 ELSE datetime(vt.updated_at/1000,'unixepoch') END AS dernier_push
     FROM users u LEFT JOIN vaults vt ON vt.user_id = u.id
     $where
     ORDER BY u.last_access_at DESC;"
}

cmd_vaults() {
  printf '%scoffres utilisateurs%s\n\n' "$BOLD" "$RESET"
  q "SELECT vt.user_id, u.email,
            vt.version                       AS version,
            length(vt.blob)                  AS octets,
            datetime(vt.timestamp/1000,'unixepoch')  AS horodatage_client,
            datetime(vt.updated_at/1000,'unixepoch') AS dernier_push,
            substr(vt.checksum, 1, 12)       AS checksum
     FROM vaults vt JOIN users u ON u.id = vt.user_id
     ORDER BY vt.updated_at DESC;"
}

cmd_sessions() {
  printf '%ssessions%s\n\n' "$BOLD" "$RESET"
  q "SELECT s.user_id, u.email,
            substr(s.token_hash, 1, 8) || '…'      AS empreinte,
            datetime(s.created_at/1000,'unixepoch')  AS creee,
            datetime(s.expires_at/1000,'unixepoch')  AS expire,
            CASE WHEN s.expires_at > $(now_ms) THEN 'active' ELSE 'EXPIRÉE' END AS etat
     FROM sessions s JOIN users u ON u.id = s.user_id
     ORDER BY s.created_at DESC;"
}

cmd_groups() {
  has_table groups || die "cette base n'a pas encore les tables de groupes (démarrer le serveur ≥ 0.9.5 pour migrer)."
  printf '%sgroupes de partage%s\n\n' "$BOLD" "$RESET"
  q "SELECT g.id, g.name,
            g.key_version                            AS cle,
            coalesce(u.email, '-')                   AS cree_par,
            datetime(g.created_at/1000,'unixepoch')        AS cree_le,
            datetime(g.last_activity_at/1000,'unixepoch')  AS derniere_activite,
            (SELECT count(*) FROM group_members m WHERE m.group_id = g.id) AS membres,
            coalesce(length(gv.blob), 0)             AS octets
     FROM groups g
     LEFT JOIN users u ON u.id = g.created_by
     LEFT JOIN group_vaults gv ON gv.group_id = g.id
     ORDER BY g.last_activity_at DESC;"
  printf '\nmembres :\n\n'
  q "SELECT m.group_id, g.name, m.user_id, u.email, m.role,
            datetime(m.added_at/1000,'unixepoch') AS ajoute_le
     FROM group_members m
     JOIN groups g ON g.id = m.group_id
     JOIN users u ON u.id = m.user_id
     ORDER BY m.group_id, u.email;"
}

cmd_sql() {
  [ $# -ge 1 ] && [ -n "$1" ] || die "sql nécessite une requête."
  # Garde-fou : cette commande est en lecture seule. Les écritures passent par
  # les commandes dédiées (purge-sessions, vacuum) ou bin/admin.dart.
  q "$1"
}

cmd_purge_sessions() {
  local expired
  expired=$(v "SELECT count(*) FROM sessions WHERE expires_at <= $(now_ms);")
  if [ "$expired" -eq 0 ]; then
    echo 'Aucune session expirée.'
    return 0
  fi
  confirm "Supprimer $expired session(s) expirée(s) ?" || return 0
  w "DELETE FROM sessions WHERE expires_at <= $(now_ms);"
  echo "$expired session(s) expirée(s) supprimée(s)."
}

cmd_vacuum() {
  local before after
  before=$(file_size "$DB")
  confirm "Compacter $DB (VACUUM + checkpoint WAL) ?" || return 0
  w 'PRAGMA wal_checkpoint(TRUNCATE);' >/dev/null
  w 'VACUUM;'
  after=$(file_size "$DB")
  printf 'VACUUM : %s → %s\n' "$(human_size "$before")" "$(human_size "$after")"
}

cmd_backup() {
  local out=${1:-}
  if [ -z "$out" ]; then
    out="$DB.$(date +%Y-%m-%d-%H%M).bak"
  fi
  [ -e "$out" ] && die "le fichier existe déjà : $out"
  # `.backup` produit une copie cohérente même si le serveur écrit (WAL).
  sqlite3 -readonly "$DB" ".backup '$out'"
  printf 'sauvegarde : %s (%s)\n' "$out" "$(human_size "$(file_size "$out")")"
}

# --- dispatch --------------------------------------------------------------
# `$@` a été consommé par la boucle de parsing : la suite de l'analyse se fait
# sur les arguments positionnels restants.
set -- ${POSITIONAL[@]+"${POSITIONAL[@]}"}

case "$CMD" in
  status|st)      shift || true; cmd_status ;;
  users)          shift || true; cmd_users ;;
  vaults)         shift || true; cmd_vaults ;;
  sessions)       shift || true; cmd_sessions ;;
  groups)         shift || true; cmd_groups ;;
  sql)            shift || true; cmd_sql "$@" ;;
  purge-sessions) shift || true; cmd_purge_sessions ;;
  vacuum)         shift || true; cmd_vacuum ;;
  backup)         shift || true; cmd_backup "$@" ;;
  *)              err "commande inconnue : $CMD"; usage; exit 1 ;;
esac
