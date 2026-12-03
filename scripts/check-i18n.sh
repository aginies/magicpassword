#!/usr/bin/env bash
# Vérifie que la documentation bilingue reste synchronisée.
#
# Convention : l'anglais est la langue par défaut, donc chaque page `X.md` est
# en anglais et sa traduction française est `X.fr.md` (même dossier).
#
# Exceptions (pas de paire, pas de vérification) :
#   - LICENSE          : jamais traduit ;
#   - core/kdbx/README.md : README amont du fork (déjà en anglais) ;
#   - */CHANGELOG.md   : historique du fork amont, non traduit
#                        (core/kdbx/CHANGELOG.md est versionné).
#
# Pas d'exemption pour `plan/` : les notes de roadmap locales ne sont pas
# versionnées, donc `git ls-files` ne les renvoie jamais. Une note de plan
# versionnée devra avoir sa paire EN ou ajouter explicitement `plan/*` ici.
#
# Vérifie pour chaque paire :
#   1. `X.fr.md` existe si `X.md` est une page traduite (et inversement) ;
#   2. `X.md` contient le sélecteur de langue vers `X.fr.md` ;
#   3. `X.fr.md` contient le sélecteur de langue vers `X.md`.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

errors=0
err() { printf 'ERREUR: %s\n' "$*" >&2; errors=$((errors + 1)); }

# Pages non traduites : un motif par ligne.
is_exempt() {
  case "$1" in
    LICENSE|core/kdbx/README.md|*/CHANGELOG.md) return 0 ;;
    *) return 1 ;;
  esac
}

# Paires attendues, déduites de l'arbre (fichiers suivis, hors docs générés).
pairs=()
while IFS= read -r f; do
  is_exempt "$f" && continue
  case "$f" in
    *.fr.md) continue ;;
    *.md) [ -f "${f%.md}.fr.md" ] && pairs+=("$f") ;;
  esac
done < <(git ls-files '*.md')

for en in "${pairs[@]}"; do
  fr="${en%.md}.fr.md"

  grep -q "](.*$(basename "$fr"))" "$en" ||
    err "$en : lien de bascule vers $(basename "$fr") absent"
  grep -q "](.*$(basename "$en"))" "$fr" ||
    err "$fr : lien de bascule vers $(basename "$en") absent"
done

# Toute page traduite doit avoir son pendant et réciproquement.
while IFS= read -r f; do
  is_exempt "$f" && continue
  case "$f" in
    *.fr.md)
      base="${f%.fr.md}.md"
      [ -f "$base" ] || err "$f : version anglaise $base manquante"
      ;;
    *.md)
      case " ${pairs[*]-} " in
        *" $f "*) ;;
        *) err "$f : version française ${f%.md}.fr.md manquante" ;;
      esac
      ;;
  esac
done < <(git ls-files '*.md')

if [ "$errors" -ne 0 ]; then
  printf '\n%d problème(s) de documentation bilingue.\n' "$errors" >&2
  exit 1
fi

printf 'OK: %d paire(s) EN/FR vérifiée(s).\n' "${#pairs[@]}"
