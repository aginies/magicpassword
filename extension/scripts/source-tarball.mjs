#!/usr/bin/env node
/**
 * Archive « source » propre de l'extension — le fichier à joindre à une
 * publication (dépôt AMO/Firefox, revue de code, archive de release).
 *
 * Le paquet livré (`dist/`) est **groupé et minifié** par esbuild : il n'est
 * pas relisible. Les stores qui exigent de vérifier le code (AMO en tête)
 * demandent donc les sources *et* le moyen de reproduire le paquet. D'où cette
 * archive :
 *
 *   dist-artifacts/magicpassword-<version>-extension-source.tar.gz
 *
 * Elle contient une liste **blanche** explicite de fichiers (jamais de
 * `node_modules/`, de `dist/`, de `dist-artifacts/`, ni de `.git/`) :
 *
 *   manifest.json  package.json  package-lock.json  esbuild.config.mjs
 *   tsconfig.json  tsconfig.test.json
 *   popup.html  welcome.html  offscreen.html
 *   src/  scripts/  _locales/  icons/  test/
 *   README.md  README.fr.md  LICENSE  SOURCE.txt (généré)
 *
 * `icons/` et `src/argon2-wasm-b64.ts` sont des *entrées* du build (produites
 * une fois, versionnées), pas des sorties : ils sont donc inclus.
 *
 * Reconstruction à partir de l'archive :
 *   tar xzf magicpassword-<version>-extension-source.tar.gz
 *   cd magicpassword-<version> && npm ci && npm run build:chrome
 *
 * Usage : npm run package:source
 *         node scripts/source-tarball.mjs --out <répertoire>   (tests)
 */
import { execFileSync } from 'node:child_process';
import {
  copyFileSync,
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const REPO = resolve(ROOT, '..');

/** Fichiers de la racine de `extension/` embarqués tels quels. */
const FILES = [
  'manifest.json',
  'package.json',
  'package-lock.json',
  'esbuild.config.mjs',
  'tsconfig.json',
  'tsconfig.test.json',
  'popup.html',
  'welcome.html',
  'offscreen.html',
  'README.md',
  'README.fr.md',
];

/** Répertoires copiés en entier (sources, ressources, tests). */
const DIRS = ['src', 'scripts', '_locales', 'icons', 'test'];

/** Jamais dans l'archive : sorties de build, dépendances, VCS. */
const FORBIDDEN = /(^|\/)(node_modules|dist|dist-artifacts|\.git)(\/|$)/;

const die = (msg) => {
  console.error(`erreur : ${msg}`);
  process.exit(1);
};

const version = JSON.parse(readFileSync(join(ROOT, 'manifest.json'), 'utf8')).version;
if (!version) die('version illisible dans manifest.json');

// Vérifié avant de copier quoi que ce soit : une cible absente = archive
// silencieusement incomplète, donc pire qu'un échec.
for (const entry of [...FILES, ...DIRS]) {
  if (!existsSync(join(ROOT, entry))) die(`entrée manquante : extension/${entry}`);
}

const stage = mkdtempSync(join(tmpdir(), 'mp-ext-source-'));
const pkgDir = join(stage, `magicpassword-${version}`);
const cleanup = () => rmSync(stage, { recursive: true, force: true });

/** Liste récursive des fichiers d'un répertoire (chemins relatifs à `pkgDir`). */
const walk = (dir) =>
  readdirSync(dir).flatMap((name) => {
    const abs = join(dir, name);
    return statSync(abs).isDirectory() ? walk(abs) : [relative(pkgDir, abs)];
  });

try {
  mkdirSync(pkgDir, { recursive: true });

  for (const file of FILES) {
    copyFileSync(join(ROOT, file), join(pkgDir, file));
  }
  for (const dir of DIRS) {
    cpSync(join(ROOT, dir), join(pkgDir, dir), {
      recursive: true,
      // Filtre de sécurité : rien qui ressemble à une sortie de build / aux
      // dépendances ne rentre, même si un répertoire en cache traîne.
      filter: (src) => !FORBIDDEN.test(relative(ROOT, src)),
    });
  }

  // La licence est à la racine du dépôt : elle doit accompagner toute
  // redistribution (GPL-3.0), donc elle voyage avec l'archive.
  copyFileSync(join(REPO, 'LICENSE'), join(pkgDir, 'LICENSE'));

  // Notice de reconstruction pour la personne qui relit le code (AMO).
  writeFileSync(
    join(pkgDir, 'SOURCE.txt'),
    [
      `MagicPassword — extension navigateur (MV3), sources ${version}`,
      '',
      'Le paquet livré (dist/) est produit par esbuild : le code n’y est pas',
      'lisible, d’où cette archive. Aucun fichier de dist/ n’est écrit à la',
      'main ; tout vient de src/ (+ popup.html, welcome.html, offscreen.html,',
      '_locales/, icons/) via esbuild.config.mjs.',
      '',
      'Reconstruction du paquet Chrome :',
      '    npm ci',
      '    npm run build:chrome        # → dist/',
      '    npm run package:chrome      # → dist-artifacts/…-chrome.zip',
      '',
      'Reconstruction du paquet Firefox (défaut) :',
      '    npm ci',
      '    npm run package:firefox     # → dist-artifacts/…-firefox.xpi',
      '',
      `Node.js utilisé ici : ${process.version}.`,
      'Le lockfile (package-lock.json) fige les versions des dépendances.',
      '',
      'Tests (facultatifs pour la reconstruction) :',
      '    npm test',
      '',
    ].join('\n'),
  );

  // Garde-fou : l'archive ne doit contenir que des sources.
  const files = walk(pkgDir);
  const leaked = files.filter((f) => FORBIDDEN.test(f));
  if (leaked.length) die(`chemins interdits dans l'archive : ${leaked.join(', ')}`);

  const outFlag = process.argv.indexOf('--out');
  const outDir =
    outFlag > 0 && process.argv[outFlag + 1]
      ? resolve(process.argv[outFlag + 1])
      : join(ROOT, 'dist-artifacts');
  mkdirSync(outDir, { recursive: true });
  const out = join(outDir, `magicpassword-${version}-extension-source.tar.gz`);
  rmSync(out, { force: true });

  // `-C stage` + chemin racine : l'archive se décompresse en un dossier
  // unique `magicpassword-<version>/`, sans polluer le répertoire courant.
  execFileSync('tar', ['-czf', out, '-C', stage, `magicpassword-${version}`], {
    stdio: 'inherit',
  });

  const kb = Math.round(statSync(out).size / 1024);
  const shown = out.startsWith(`${REPO}/`) ? relative(REPO, out) : out;
  console.log(`✓ ${shown} (${files.length} fichiers, ${kb} Ko)`);
} finally {
  cleanup();
}
