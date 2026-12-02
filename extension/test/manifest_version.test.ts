/**
 * Cohérence du numéro de version de l'extension.
 *
 * `manifest.json` est la source de vérité : c'est lui que lisent le navigateur
 * (« À propos des extensions ») et les scripts `package:chrome` /
 * `package:firefox` (nom des artefacts `magicpassword-<version>-chrome.zip`).
 * `package.json` porte le même numéro pour l'outillage npm. Un décalage entre
 * les deux produit un paquet dont le nom ne correspond pas à la version
 * réellement installée — invisible tant qu'on ne lit pas les deux fichiers.
 *
 * Usage : npx tsx test/manifest_version.test.ts
 */

import { readFileSync } from 'node:fs';

interface Manifest {
  version?: string;
}

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

const read = (path: string): Record<string, unknown> =>
  JSON.parse(readFileSync(path, 'utf8')) as Record<string, unknown>;

const manifest = read('manifest.json') as Manifest;
const pkg = read('package.json') as { version?: string };

const semver = /^\d+\.\d+\.\d+$/;

console.log('Version de l’extension');

if (typeof manifest.version === 'string' && semver.test(manifest.version)) {
  ok(`manifest.json → ${manifest.version}`);
} else {
  fail(`manifest.json : version absente ou non semver (${manifest.version})`);
}

if (typeof pkg.version === 'string' && semver.test(pkg.version)) {
  ok(`package.json → ${pkg.version}`);
} else {
  fail(`package.json : version absente ou non semver (${pkg.version})`);
}

if (manifest.version === pkg.version) {
  ok('manifest.json et package.json sont alignés');
} else {
  fail(
    `décalage de version : manifest.json ${manifest.version} ≠ package.json ${pkg.version}`,
  );
}

if (failures > 0) {
  console.error(`\n${failures} échec(s)`);
  process.exit(1);
}
console.log('\nOK');
