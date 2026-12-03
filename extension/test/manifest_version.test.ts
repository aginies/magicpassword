/**
 * Consistency of the extension version number.
 *
 * `manifest.json` is the source of truth: it is what the browser reads
 * ("About extensions") and what the `package:chrome` / `package:firefox`
 * scripts read (artifact names `magicpassword-<version>-chrome.zip`).
 * `package.json` carries the same number for the npm tooling. A gap between the
 * two produces a package whose name does not match the version actually
 * installed — invisible as long as both files are not read.
 *
 * Usage: npx tsx test/manifest_version.test.ts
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

console.log('Extension version');

if (typeof manifest.version === 'string' && semver.test(manifest.version)) {
  ok(`manifest.json → ${manifest.version}`);
} else {
  fail(`manifest.json: missing or non-semver version (${manifest.version})`);
}

if (typeof pkg.version === 'string' && semver.test(pkg.version)) {
  ok(`package.json → ${pkg.version}`);
} else {
  fail(`package.json: missing or non-semver version (${pkg.version})`);
}

if (manifest.version === pkg.version) {
  ok('manifest.json and package.json are aligned');
} else {
  fail(
    `version mismatch: manifest.json ${manifest.version} ≠ package.json ${pkg.version}`,
  );
}

if (failures > 0) {
  console.error(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log('\nOK');
