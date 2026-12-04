#!/usr/bin/env python3
"""Icônes Linux de MagicPassword — depuis `icon.png` (racine du dépôt).

Produit `app/linux/icons/<taille>x<taille>.png`, la source de l'installation
dans un thème d'icônes hicolor (voir `app/linux/CMakeLists.txt`).

    python3 scripts/gen-linux-icons.py

Nécessite ImageMagick (`magick`). Les petites tailles sont générées avec un
bord transparent : le design occupe alors ~85 % de la dalle et reste lisible à
16–32 px, là où un redimensionnement « pleine largeur » le fait disparaître.
Après régénération : `git diff app/linux/icons`.
"""
from __future__ import annotations

import pathlib
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCE = ROOT / "icon.png"
OUT = ROOT / "app" / "linux" / "icons"

SIZES = (16, 22, 24, 32, 48, 64, 128, 256)
# Marge transparente (en % de la taille finale) pour les tailles de lanceur :
# un dock ou un menu n'aime pas un design qui touche les bords.
SMALL_MARGIN_PCT = 7


def main() -> int:
    if not SOURCE.is_file():
        print(f"error: source manquante : {SOURCE}", file=sys.stderr)
        return 1
    if shutil.which("magick") is None and shutil.which("convert") is None:
        print("error: ImageMagick absent (installez `magick`)", file=sys.stderr)
        return 1

    OUT.mkdir(parents=True, exist_ok=True)
    tool = "magick" if shutil.which("magick") else "convert"

    for size in SIZES:
        margin = round(size * SMALL_MARGIN_PCT / 100)
        # `-border` puis `-resize` : la marge est en pixels de l'image cible,
        # le design occupe donc (100 - 2*marge)% de la dalle.
        args = [tool, str(SOURCE)]
        if margin:
            args += ["-background", "none", "-border", f"{margin}x{margin}"]
        args += [
            "-filter",
            "Lanczos",
            "-resize",
            f"{size}x{size}",
            "-strip",
            str(OUT / f"{size}x{size}.png"),
        ]
        subprocess.run(args, check=True)
        print(f"  {size:>3}×{size:<3} → app/linux/icons/{size}x{size}.png")

    total = sum(p.stat().st_size for p in OUT.glob("*.png"))
    print(f"OK — {len(SIZES)} icônes, {total / 1024:.0f} Ko au total.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())