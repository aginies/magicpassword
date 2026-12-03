/**
 * Build layout: one output directory per browser.
 *
 * The Chrome and Firefox manifests are **incompatible**, so a single `dist/`
 * cannot serve both:
 *  - the Firefox build strips the Chrome-only `offscreen` permission and
 *    `background.service_worker` (Firefox warns about them);
 *  - Chrome ≥ 121 silently ignores `background.scripts`, so loading the
 *    *Firefox* build in Chrome would give an extension with no background at
 *    all — a broken install nobody would suspect.
 *
 * The build therefore writes `dist/firefox/` (default) and `dist/chrome/`
 * (`--chrome`), and both directories coexist: rebuilding one must not wipe the
 * other, otherwise the two extensions cannot be loaded side by side.
 *
 * This test locks the layout (paths in the build script, the npm scripts and
 * build.sh), so a well-meaning "back to a single dist/" is caught here. When
 * both builds are present it also checks the manifests themselves.
 *
 * Usage: npx tsx test/build_layout.test.ts
 */

import { existsSync, readFileSync } from 'node:fs';

interface Manifest {
  permissions: string[];
  background: { scripts?: string[]; service_worker?: string };
}

interface PackageJson {
  scripts: Record<string, string>;
}

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

const read = (path: string): string => readFileSync(path, 'utf8');

function main(): void {
  console.log('build_layout (dist/firefox + dist/chrome):');

  // ── 1. esbuild.config.mjs: per-browser output directory ──────────────────
  const build = read('esbuild.config.mjs');

  if (/const outDir = join\('dist', browser\)/.test(build)) {
    ok("build: outDir = join('dist', browser)");
  } else {
    fail("esbuild.config.mjs: no `const outDir = join('dist', browser)` → both browsers share one dist/");
  }
  if (/outdir: outDir/.test(build)) {
    ok('build: esbuild writes to outDir');
  } else {
    fail("esbuild.config.mjs: `outdir:` does not use outDir (hard-coded 'dist'?)");
  }
  // No leftover hard-coded destination: everything goes through outDir.
  const hardCoded = [...build.matchAll(/join\('dist',\s*'([^']+)'\)/g)].map((m) => m[1]);
  if (hardCoded.length === 0) {
    ok('build: no hard-coded dist/<file> destination left');
  } else {
    fail(`esbuild.config.mjs: hard-coded dist/ destination(s) → ${hardCoded.join(', ')}`);
  }
  // Cleanup must target the browser's directory only (the other build must
  // survive: that is what makes the side-by-side test possible).
  if (build.includes("rmSync(outDir, { recursive: true, force: true })")) {
    ok('build: only its own outDir is cleaned (the other browser survives)');
  } else {
    fail("esbuild.config.mjs: `rmSync('dist', …)` would delete the other browser's build");
  }
  // The manifest is the whole point: it must be written into outDir.
  if (/writeFileSync\(join\(outDir, 'manifest\.json'\)/.test(build)) {
    ok('build: manifest.json written into outDir');
  } else {
    fail('esbuild.config.mjs: manifest.json not written into outDir');
  }

  // ── 2. npm scripts point at the right directory ──────────────────────────
  const { scripts } = JSON.parse(read('package.json')) as PackageJson;

  const expectScript = (name: string, needle: string): void => {
    const value = scripts[name];
    if (value === undefined) {
      fail(`package.json: script "${name}" missing`);
      return;
    }
    if (value.includes(needle)) ok(`npm run ${name} → ${needle}`);
    else fail(`package.json: "${name}" does not reference ${needle} — got: ${value}`);
  };

  expectScript('build', 'esbuild.config.mjs');
  expectScript('build:chrome', '--chrome');
  expectScript('lint:firefox', '--source-dir dist/firefox');
  expectScript('package:firefox', '--source-dir dist/firefox');
  // The zips are produced from the browser's own directory (`cd dist/<browser>`).
  if (scripts['package:chrome']?.includes('cd dist/chrome')) {
    ok('npm run package:chrome → cd dist/chrome');
  } else {
    fail('package.json: "package:chrome" does not zip from dist/chrome');
  }
  if (scripts['package:amo']?.includes('cd dist/firefox')) {
    ok('npm run package:amo → cd dist/firefox');
  } else {
    fail('package.json: "package:amo" does not zip from dist/firefox');
  }

  // ── 3. build.sh checks both directories ─────────────────────────────────
  const buildSh = read('../build.sh');
  if (buildSh.includes('${EXT_DIR}/dist/firefox') && buildSh.includes('${EXT_DIR}/dist/chrome')) {
    ok('build.sh: both dist/firefox and dist/chrome validated');
  } else {
    fail('build.sh: extension target does not validate both dist/firefox and dist/chrome');
  }

  // ── 4. The built manifests agree (only when a build is present) ──────────
  const ffPath = 'dist/firefox/manifest.json';
  const crPath = 'dist/chrome/manifest.json';
  if (existsSync(ffPath) && existsSync(crPath)) {
    const ff = JSON.parse(read(ffPath)) as Manifest;
    const cr = JSON.parse(read(crPath)) as Manifest;
    if (!ff.permissions.includes('offscreen') && 'service_worker' in ff.background) {
      fail('dist/firefox/manifest.json: Chrome-only keys leaked (rebuild it)');
    } else {
      ok("dist/firefox/manifest.json: no 'offscreen' nor background.service_worker");
    }
    if (cr.permissions.includes('offscreen') && 'service_worker' in cr.background) {
      ok("dist/chrome/manifest.json: 'offscreen' + background.service_worker present");
    } else {
      fail('dist/chrome/manifest.json: Chrome keys missing (rebuild it)');
    }
  } else {
    console.log('  · dist/ not built yet — manifest layout not checked (npm run build)');
  }

  if (failures > 0) {
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  console.log('\nOK');
}

main();
