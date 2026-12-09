#!/usr/bin/env bash
#
# MagicPassword — affiche, vérifie et incrémente les numéros de version.
#
# Le numéro est dupliqué dans plusieurs fichiers (un par composant, plus les
# constantes Dart affichées par l'UI et `--version`, plus le lock npm) : ce
# script est la seule façon de les toucher, pour qu'ils ne divergent pas.
#
# Composants et fichiers portant la version :
#   app        app/pubspec.yaml            + app/lib/app_version.dart
#   server     server/pubspec.yaml         + server/lib/src/version.dart
#   core       core/pubspec.yaml           + app/pubspec.lock (verrou de la
#              dépendance de chemin sur core : il porte la version de core)
#   cli        cli/pubspec.yaml            (CLI mpvault, Dart pur)
#   extension  extension/manifest.json     + extension/package.json
#              + extension/package-lock.json (entrées racine)
#
# Usage :
#   scripts/version.sh                          # affiche les versions (défaut)
#   scripts/version.sh show
#   scripts/version.sh check                    # code 1 si divergence
#   scripts/version.sh bump patch [options]     # 0.7.5 → 0.7.6
#   scripts/version.sh bump minor [options]     # 0.7.5 → 0.8.0
#   scripts/version.sh bump major [options]     # 0.7.5 → 1.0.0
#   scripts/version.sh bump 1.2.3 [options]     # version explicite (aligne)
#
# Options de `bump` :
#   --only app,extension   ne touche que ces composants
#   --per-component        incrémente chaque composant depuis SA version
#                          (par défaut : tout le monde prend la version
#                          incrémentée depuis la plus haute → alignement)
#   --dry-run              affiche ce qui serait fait, sans écrire
#   --commit               git commit des fichiers touchés
#                          (« chore(release): <version> — <composants> »)
#   --no-verify            passé à git commit (hooks ignorés)
#
# Exemples :
#   scripts/version.sh bump patch                        # release globale
#   scripts/version.sh bump 0.8.0 --only app --commit    # app seule
#   scripts/version.sh bump minor --dry-run
#
# Dépendances : bash, git, perl, grep (aucun outil de build).
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

COMPONENTS=(app server core extension cli)
SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+$'

# ---------------------------------------------------------------------------
# Sortie
# ---------------------------------------------------------------------------
if [ -t 1 ]; then
  BOLD=$'\e[1m'; DIM=$'\e[2m'; RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; RESET=$'\e[0m'
else
  BOLD=''; DIM=''; RED=''; GREEN=''; YELLOW=''; RESET=''
fi

err()  { printf '%serreur%s: %s\n' "$RED" "$RESET" "$*" >&2; }
warn() { printf '%sattention%s: %s\n' "$YELLOW" "$RESET" "$*" >&2; }
note() { printf '%s%s%s\n' "$DIM" "$*" "$RESET"; }

die() { err "$*"; exit 1; }

usage() { sed -n '2,45p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

# ---------------------------------------------------------------------------
# Inventaire des fichiers par composant
# ---------------------------------------------------------------------------
files_of() {
  case "$1" in
    app)       printf '%s\n' app/pubspec.yaml app/lib/app_version.dart ;;
    server)    printf '%s\n' server/pubspec.yaml server/lib/src/version.dart ;;
    # Le verrou de l'app enregistre la version *résolue* de la dépendance de
    # chemin sur core : c'est la version de core qu'il doit porter, donc il
    # suit core — pas app (un `bump --only app` ne le touche pas).
    core)      printf '%s\n' core/pubspec.yaml app/pubspec.lock ;;
    extension) printf '%s\n' extension/manifest.json extension/package.json \
                              extension/package-lock.json ;;
    cli)       printf '%s\n' cli/pubspec.yaml ;;
    *) die "composant inconnu : $1" ;;
  esac
}

# Fichier « de référence » d'un composant (celui dont on lit la version).
primary_of() {
  case "$1" in
    app|server|core|cli) printf '%s\n' "$1/pubspec.yaml" ;;
    extension)           printf '%s\n' extension/manifest.json ;;
  esac
}

# ---------------------------------------------------------------------------
# Lecture
# ---------------------------------------------------------------------------

# Version déclarée dans un fichier (vide si illisible).
read_version() {
  local file="$1"
  [ -f "$file" ] || return 0
  case "$file" in
    *.yaml)
      perl -ne 'print $1 and exit if /^version:\s*([0-9]+\.[0-9]+\.[0-9]+)/' "$file" ;;
    *version.dart)
      perl -ne 'print $1 and exit if /const String k\w+Version = \x27([0-9]+\.[0-9]+\.[0-9]+)\x27/' "$file" ;;
    *.json)
      perl -ne 'print $1 and exit if /^\s*"version":\s*"([0-9]+\.[0-9]+\.[0-9]+)"/' "$file" ;;
    *.lock)
      # 124 paquets listent leur version : seule celle de l'entrée
      # `magicpassword_core` nous intéresse, d'où le suivi de l'entrée courante.
      LOCK_PKG=magicpassword_core perl -ne '
        if (/^  (\S+):$/) { $cur = $1 }
        elsif (defined $cur && $cur eq $ENV{LOCK_PKG}
               && /^    version: "([0-9]+\.[0-9]+\.[0-9]+)"/) { print $1; exit }
      ' "$file" ;;
  esac
}

# Versions trouvées dans TOUS les fichiers d'un composant (une par ligne,
# doublons compris) : sert à détecter un fichier oublié.
component_versions() {
  local file v
  while IFS= read -r file; do
    v="$(read_version "$file")"
    printf '%s\n' "${v:-?}"
  done < <(files_of "$1")
}

# Version « courante » d'un composant : celle de son fichier de référence.
current_version() { read_version "$(primary_of "$1")"; }

# ---------------------------------------------------------------------------
# Écriture
# ---------------------------------------------------------------------------

# Remplace OLD par NEW dans un fichier (motifs précis, jamais une substitution
# globale : `app/pubspec.yaml` contient par exemple `dbus: ^0.8.1`).
write_version() {
  local file="$1" old="$2" new="$3"
  case "$file" in
    *.yaml)
      OLD="$old" NEW="$new" perl -pi -e \
        's/^version:[ \t]*\Q$ENV{OLD}\E[ \t]*$/version: $ENV{NEW}/' "$file" ;;
    *version.dart)
      OLD="$old" NEW="$new" perl -pi -e \
        's/(const String k\w+Version = \x27)\Q$ENV{OLD}\E(\x27)/$1$ENV{NEW}$2/' "$file" ;;
    *package-lock.json)
      # Seules les deux entrées racine portent la version du paquet : les
      # dépendances ont la leur, on n'y touche pas.
      OLD="$old" NEW="$new" perl -pi -e \
        'BEGIN { $n = 0 }
         if ($n < 2 && /^\s*"version":\s*"\Q$ENV{OLD}\E"/) {
           s/^(\s*"version":\s*")\Q$ENV{OLD}\E(")/$1$ENV{NEW}$2/;
           $n++;
         }' "$file" ;;
    *.json)
      OLD="$old" NEW="$new" perl -pi -e \
        's/^(\s*"version":\s*")\Q$ENV{OLD}\E(")/$1$ENV{NEW}$2/' "$file" ;;
    *.lock)
      # Même garde que pour package-lock.json : 124 paquets portent une version
      # dans ce fichier, on ne remplace que celle de `magicpassword_core`.
      OLD="$old" NEW="$new" LOCK_PKG=magicpassword_core perl -pi -e '
        if (/^  (\S+):$/) { $cur = $1; $hit = 0 }
        elsif (defined $cur && $cur eq $ENV{LOCK_PKG} && !$hit) {
          $hit = 1 if s/^(    version: ")\Q$ENV{OLD}\E(")/$1$ENV{NEW}$2/;
        }
      ' "$file" ;;
    *)
      die "format non géré : $file" ;;
  esac
}

# Vérifie après écriture que le fichier porte bien NEW (et a bien été modifié).
assert_written() {
  local file="$1" new="$2"
  case "$file" in
    *.yaml)        grep -Eq "^version: ${new}[[:space:]]*$" "$file" ;;
    *version.dart) grep -Eq "const String k[A-Za-z]+Version = '${new}'" "$file" ;;
    *.json)        grep -Fq "\"version\": \"${new}\"" "$file" ;;
    *.lock)        [ "$(read_version "$file")" = "$new" ] ;;
    *)             return 1 ;;
  esac || die "écriture non appliquée dans $file (attendu $new)"
}

# ---------------------------------------------------------------------------
# show / check
# ---------------------------------------------------------------------------
cmd_show() {
  local check="${1:-no}" divergent='' comp versions ref
  local -a refs=()

  printf '%sMagicPassword — versions%s\n' "$BOLD" "$RESET"
  for comp in "${COMPONENTS[@]}"; do
    ref="$(current_version "$comp")"
    versions="$(component_versions "$comp" | sort -u | tr '\n' ' ')"
    versions="${versions% }"
    refs+=("$ref")

    if [ -z "$ref" ]; then
      printf '  %-10s %s%s%s\n' "$comp" "$RED" 'introuvable' "$RESET"
      divergent+="${divergent:+, }$comp"
      continue
    fi
    if [ "$versions" != "$ref" ]; then
      # Un fichier du composant n'est pas d'accord avec les autres.
      printf '  %-10s %s%-8s%s %s(%s divergents : %s)%s\n' \
        "$comp" "$RED" "$ref" "$RESET" "$DIM" "$comp" "$versions" "$RESET"
      divergent+="${divergent:+, }$comp"
    else
      printf '  %-10s %-8s %s(%s)%s\n' "$comp" "$ref" "$DIM" \
        "$(files_of "$comp" | tr '\n' ' ' | sed 's/ $//')" "$RESET"
    fi
  done

  # Verdict global : tous les composants au même numéro ?
  local uniq
  uniq="$(printf '%s\n' "${refs[@]}" | sort -u)"
  if [ -z "$uniq" ] || [ "$(printf '%s\n' "$uniq" | wc -l | tr -d ' ')" -ne 1 ]; then
    printf '  → %sdésalignés%s :' "$YELLOW" "$RESET"
    for comp in "${COMPONENTS[@]}"; do
      printf ' %s=%s' "$comp" "$(current_version "$comp")"
    done
    printf '\n'
    if [ -n "$divergent" ]; then
      warn "fichier(s) incohérent(s) dans : $divergent — relancer un bump les réaligne"
    fi
    if [ "$check" = "check" ]; then
      return 1
    fi
    return 0
  fi

  if [ -n "$divergent" ]; then
    # Même numéro partout, mais un fichier d'un composant est resté derrière.
    printf '  → %sincohérents%s : fichier(s) à réaligner dans : %s\n' \
      "$YELLOW" "$RESET" "$divergent"
    if [ "$check" = "check" ]; then
      return 1
    fi
    return 0
  fi

  printf '  → %salignés%s sur %s%s%s\n' "$GREEN" "$RESET" "$BOLD" "$uniq" "$RESET"
  return 0
}

# ---------------------------------------------------------------------------
# bump
# ---------------------------------------------------------------------------
bump_part() { # $1 = version, $2 = part
  local major minor patch
  IFS=. read -r major minor patch <<<"$1"
  case "$2" in
    major) printf '%d.0.0\n' "$((major + 1))" ;;
    minor) printf '%d.%d.0\n' "$major" "$((minor + 1))" ;;
    patch) printf '%d.%d.%d\n' "$major" "$minor" "$((patch + 1))" ;;
    *) die "part inconnue : $2" ;;
  esac
}

# Vrai si $1 > $2 (comparaison semver).
gt_version() {
  local a b
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for i in 0 1 2; do
    [ "${a[i]:-0}" -gt "${b[i]:-0}" ] && return 0
    [ "${a[i]:-0}" -lt "${b[i]:-0}" ] && return 1
  done
  return 1
}

cmd_bump() {
  local spec="${1:-}"
  shift || true
  case "$spec" in
    ''|--*) die "bump : préciser patch|minor|major|<X.Y.Z>" ;;
  esac
  local only='' per_component=no dry_run=no commit=no no_verify=no
  while [ $# -gt 0 ]; do
    case "$1" in
      --only)        [ $# -ge 2 ] || die "--only attend une valeur"; only="$2"; shift 2 ;;
      --only=*)      only="${1#*=}"; shift ;;
      --per-component) per_component=yes; shift ;;
      --dry-run|-n)  dry_run=yes; shift ;;
      --commit)      commit=yes; shift ;;
      --no-verify)   no_verify=yes; shift ;;
      -h|--help)     usage; exit 0 ;;
      *)             die "option inconnue : $1" ;;
    esac
  done

  # Composants ciblés.
  local selected=() c keep
  if [ -n "$only" ]; then
    IFS=',' read -r -a selected <<<"$only"
    for c in "${selected[@]}"; do
      keep=no
      for k in "${COMPONENTS[@]}"; do [ "$c" = "$k" ] && keep=yes; done
      [ "$keep" = yes ] || die "composant inconnu dans --only : $c"
    done
  else
    selected=("${COMPONENTS[@]}")
  fi

  # Version cible : explicite, ou incrément depuis la plus haute des versions
  # sélectionnées (sauf --per-component).
  local explicit=no base='' target v
  if printf '%s' "$spec" | grep -Eq "$SEMVER_RE"; then
    explicit=yes
    target="$spec"
  else
    case "$spec" in
      patch|minor|major) ;;
      *) die "version cible « $spec » invalide (patch|minor|major|X.Y.Z)" ;;
    esac
  fi

  if [ "$explicit" = no ]; then
    for c in "${selected[@]}"; do
      v="$(current_version "$c")"
      [ -n "$v" ] || die "version introuvable pour $c"
      if [ -z "$base" ] || gt_version "$v" "$base"; then base="$v"; fi
    done
    target="$(bump_part "$base" "$spec")"
    note "base : $base (plus haute version de $(printf '%s ' "${selected[@]}" | sed 's/ $//')) → $target"
  fi

  # Application.
  local file old new changed=()
  printf '%sBump%s → %s%s%s\n' "$BOLD" "$RESET" "$BOLD" "$target" "$RESET"
  for c in "${selected[@]}"; do
    if [ "$per_component" = yes ] && [ "$explicit" = no ]; then
      old="$(current_version "$c")"
      new="$(bump_part "$old" "$spec")"
    else
      old="$(current_version "$c")"
      new="$target"
    fi
    [ -n "$old" ] || die "version introuvable pour $c ($(primary_of "$c"))"

    if [ "$old" = "$new" ]; then
      printf '  %-10s %-8s %s(déjà à jour)%s\n' "$c" "$old" "$DIM" "$RESET"
      continue
    fi
    printf '  %-10s %s → %s%s%s\n' "$c" "$old" "$BOLD" "$new" "$RESET"

    while IFS= read -r file; do
      [ -f "$file" ] || die "fichier manquant : $file"
      # Un fichier du composant peut être resté à une autre version : on
      # remplace la version qu'il porte réellement.
      local fv
      fv="$(read_version "$file")"
      [ -n "$fv" ] || die "aucune version lisible dans $file"
      if [ "$dry_run" = yes ]; then
        [ "$fv" = "$new" ] || changed+=("$file")
        continue
      fi
      write_version "$file" "$fv" "$new"
      assert_written "$file" "$new"
      changed+=("$file")
    done < <(files_of "$c")
  done

  if [ "$dry_run" = yes ]; then
    if [ ${#changed[@]} -eq 0 ]; then
      note 'rien à faire (--dry-run)'
      return 0
    fi
    printf '%s--dry-run%s : %d fichier(s) seraient modifiés :\n' "$BOLD" "$RESET" "${#changed[@]}"
    printf '  %s\n' "${changed[@]}"
    return 0
  fi

  if [ ${#changed[@]} -eq 0 ]; then
    note 'aucun fichier modifié'
    return 0
  fi

  printf '%d fichier(s) mis à jour :\n' "${#changed[@]}"
  printf '  %s\n' "${changed[@]}"

  if [ "$commit" = yes ]; then
    local subject='' verify_opt=()
    for c in "${selected[@]}"; do
      case "$c" in
        app) subject+='app, ' ;;
        server) subject+='serveur, ' ;;
        core) subject+='core, ' ;;
        extension) subject+='extension, ' ;;
      esac
    done
    subject="${subject%, }"
    if [ "$no_verify" = yes ]; then
      verify_opt=(--no-verify)
    fi
    git add -- "${changed[@]}"
    git commit "${verify_opt[@]}" -m "chore(release): ${target} — ${subject}" >/dev/null
    printf '%scommit%s : %s\n' "$GREEN" "$RESET" \
      "$(git log --oneline -1)"
  else
    note 'penser à : git add -u && git commit -m "chore(release): '"$target"'"'
  fi
}

# ---------------------------------------------------------------------------
# Dispatch
# ---------------------------------------------------------------------------
case "${1:-show}" in
  show)        cmd_show show ;;
  check)       cmd_show check ;;
  bump)        shift; cmd_bump "$@" ;;
  -h|--help|help) usage ;;
  *)           usage; exit 1 ;;
esac
