/**
 * Archive source de l'extension (`npm run package:source`).
 *
 * Le paquet livré est groupé/minifié par esbuild : les stores qui relisent le
 * code (AMO en tête) demandent les sources et le moyen de reproduire le paquet.
 * Le script génère cette archive depuis une **liste blanche** — le risque réel
 * n'est pas de l'oublier, mais qu'une sortie de build ou `node_modules/` s'y
 * glisse un jour (`cpSync` d'un répertoire entier suit les nouveaux fichiers).
 * Les tests ci-dessous vérifient donc le contenu réel du tarball, pas le code
 * du script :
 *
 *  - racine unique `magicpassword-<version>/` (décompression propre) ;
 *  - entrées de build présentes (manifest, lockfile, sources, ressources) ;
 *  - `SOURCE.txt` + `LICENSE` (recette de reconstruction, licence GPL-3.0) ;
 *  - aucun `node_modules/`, `dist/`, `dist-artifacts/` ni `.git/` ;
 *  - l'arbre de travail n'est pas modifié (copie en dossier temporaire).
 *
 * Usage : npx tsx test/source_tarball.test.ts
 */

import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

const version = (
  JSON.parse(readFileSync('manifest.json', 'utf8')) as { version: string }
).version;

const outDir = mkdtempSync(join(tmpdir(), 'mp-ext-tarball-test-'));
const before = readdirSync('.').sort().join(',');

console.log("Archive source de l'extension");

try {
  execFileSync('node', ['scripts/source-tarball.mjs', '--out', outDir], {
    stdio: 'pipe',
  });

  const file = `magicpassword-${version}-extension-source.tar.gz`;
  if (existsSync(join(outDir, file))) ok(`archive produite (${file})`);
  else fail(`archive absente : ${file}`);

  const entries = execFileSync('tar', ['tzf', join(outDir, file)], {
    encoding: 'utf8',
  })
    .split('\n')
    .filter(Boolean);

  // Sans ceinture, `tar tzf` d'un tarball vide renverrait aussi une liste vide
  // et tous les « interdits absents » passeraient au vert.
  if (entries.length > 40) ok(`${entries.length} entrées`);
  else fail(`archive suspecte : ${entries.length} entrées seulement`);

  const roots = new Set(entries.map((e) => e.split('/')[0]));
  if (roots.size === 1 && roots.has(`magicpassword-${version}`)) {
    ok(`racine unique magicpassword-${version}/`);
  } else {
    fail(`racine inattendue : ${[...roots].join(', ')}`);
  }

  const required = [
    'manifest.json',
    'package.json',
    'package-lock.json',
    'esbuild.config.mjs',
    'tsconfig.json',
    'popup.html',
    'welcome.html',
    'offscreen.html',
    'README.md',
    'README.fr.md',
    'LICENSE',
    'SOURCE.txt',
    'src/background.ts',
    'src/popup.ts',
    'scripts/esbuild-shared.mjs',
    'scripts/source-tarball.mjs',
    '_locales/en/messages.json',
    '_locales/fr/messages.json',
    'icons/icon-48.png',
    'test/argon2_loader.test.ts',
    'test/fixture.mpvault',
  ].map((p) => `magicpassword-${version}/${p}`);

  const missing = required.filter((p) => !entries.includes(p));
  if (missing.length === 0) ok(`${required.length} entrées requises présentes`);
  else fail(`entrées manquantes : ${missing.join(', ')}`);

  // Ce que la liste blanche doit tenir à distance, y compris pour des fichiers
  // qui n'existent que localement (build précédent, dépendances installées).
  const forbidden = /(^|\/)(node_modules|dist|dist-artifacts|\.git)(\/|$)/;
  const leaked = entries.filter((e) => forbidden.test(e));
  if (leaked.length === 0) ok('aucun node_modules/, dist/ ni .git/');
  else fail(`chemins interdits : ${leaked.slice(0, 5).join(', ')}`);

  const notes = execFileSync(
    'tar',
    ['xzf', join(outDir, file), '-O', `magicpassword-${version}/SOURCE.txt`],
    { encoding: 'utf8' },
  );
  if (/npm ci/.test(notes) && /npm run build:chrome/.test(notes)) {
    ok('SOURCE.txt donne la recette de reconstruction');
  } else {
    fail('SOURCE.txt : recette de reconstruction absente');
  }

  const after = readdirSync('.').sort().join(',');
  if (after === before) ok("l'arbre de travail n'est pas modifié");
  else fail("l'arbre de travail a été modifié par le packaging");
} finally {
  rmSync(outDir, { recursive: true, force: true });
}

if (failures > 0) {
  console.error(`\n${failures} échec(s)`);
  process.exit(1);
}
console.log('\nOK');
