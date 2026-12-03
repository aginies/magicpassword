/**
 * Extension source archive (`npm run package:source`).
 *
 * The shipped package is bundled/minified by esbuild: the stores that re-read
 * the code (AMO first) ask for the sources and the way to reproduce the
 * package. The script builds that archive from an **allow list** — the real
 * risk is not forgetting it, but that a build output or `node_modules/` slips
 * in one day (`cpSync` of a whole directory follows new files). The tests
 * below therefore check the actual content of the tarball, not the script
 * code:
 *
 *  - a single root `magicpassword-<version>/` (clean extraction);
 *  - build entries present (manifest, lockfile, sources, assets);
 *  - `SOURCE.txt` + `LICENSE` (rebuild recipe, GPL-3.0 licence);
 *  - no `node_modules/`, `dist/`, `dist-artifacts/` nor `.git/`;
 *  - the working tree is not modified (copy into a temporary directory).
 *
 * Usage: npx tsx test/source_tarball.test.ts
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

console.log('Extension source archive');

try {
  execFileSync('node', ['scripts/source-tarball.mjs', '--out', outDir], {
    stdio: 'pipe',
  });

  const file = `magicpassword-${version}-extension-source.tar.gz`;
  if (existsSync(join(outDir, file))) ok(`archive produced (${file})`);
  else fail(`archive missing: ${file}`);

  const entries = execFileSync('tar', ['tzf', join(outDir, file)], {
    encoding: 'utf8',
  })
    .split('\n')
    .filter(Boolean);

  // Without this belt, `tar tzf` on an empty tarball would also return an empty
  // list and every "forbidden path absent" check would pass.
  if (entries.length > 40) ok(`${entries.length} entries`);
  else fail(`suspicious archive: only ${entries.length} entries`);

  const roots = new Set(entries.map((e) => e.split('/')[0]));
  if (roots.size === 1 && roots.has(`magicpassword-${version}`)) {
    ok(`single root magicpassword-${version}/`);
  } else {
    fail(`unexpected root: ${[...roots].join(', ')}`);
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
  if (missing.length === 0) ok(`${required.length} required entries present`);
  else fail(`missing entries: ${missing.join(', ')}`);

  // What the allow list must keep at bay, including for files that only exist
  // locally (previous build, installed dependencies).
  const forbidden = /(^|\/)(node_modules|dist|dist-artifacts|\.git)(\/|$)/;
  const leaked = entries.filter((e) => forbidden.test(e));
  if (leaked.length === 0) ok('no node_modules/, dist/ nor .git/');
  else fail(`forbidden paths: ${leaked.slice(0, 5).join(', ')}`);

  const notes = execFileSync(
    'tar',
    ['xzf', join(outDir, file), '-O', `magicpassword-${version}/SOURCE.txt`],
    { encoding: 'utf8' },
  );
  if (/npm ci/.test(notes) && /npm run build:chrome/.test(notes)) {
    ok('SOURCE.txt gives the rebuild recipe');
  } else {
    fail('SOURCE.txt: rebuild recipe missing');
  }

  const after = readdirSync('.').sort().join(',');
  if (after === before) ok('the working tree is not modified');
  else fail('the working tree was modified by the packaging');
} finally {
  rmSync(outDir, { recursive: true, force: true });
}

if (failures > 0) {
  console.error(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log('\nOK');
