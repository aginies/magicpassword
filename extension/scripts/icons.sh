#!/usr/bin/env bash
# Rasterise l'icône de l'extension depuis l'icône de l'app (`../icon.png`).
#
# Génère les tailles exigées par les stores et le manifeste :
#   16 / 32 / 48 / 128 px  →  icons/icon-<taille>.png
#
# Chrome Web Store : icône 128×128 dans la fiche, plus `icons` dans le
# manifeste. Firefox (AMO) accepte les mêmes fichiers.
#
# Source unique : l'icône de l'app `icon.png` (racine du repo), pour que
# l'extension et l'app partagent le même visuel.
#
# Dépendance : ImageMagick (magick/convert) ou, à défaut, python3 + Pillow.
set -euo pipefail

cd "$(dirname "$0")/.."   # racine du paquet (icons/ est à côté de scripts/)

src=../icon.png
[ -f "$src" ] || { echo "ERREUR: $src introuvable (icône de l'app)" >&2; exit 1; }

# ImageMagick refuse les chemins avec ".." (security policy) : on copie la
# source dans un fichier local temporaire, puis on le supprime à la fin.
local_src="icons/.icon-src.tmp"
cp "$src" "$local_src"
trap 'rm -f "$local_src"' EXIT

render() {
  local size=$1
  local out="icons/icon-$size.png"
  if command -v magick >/dev/null 2>&1; then
    magick "$local_src" -resize "${size}x${size}!" "$out"
  elif command -v convert >/dev/null 2>&1; then
    convert "$local_src" -resize "${size}x${size}!" "$out"
  elif command -v python3 >/dev/null 2>&1; then
    python3 - "$local_src" "$out" "$size" <<'PY'
import sys
from PIL import Image
src, out, size = sys.argv[1], sys.argv[2], int(sys.argv[3])
Image.open(src).resize((size, size), Image.LANCZOS).save(out)
PY
  else
    echo "ERREUR: magick/convert ou python3+Pillow requis" >&2
    exit 1
  fi
  echo "✓ $out"
}

for size in 16 32 48 128; do
  render "$size"
done
