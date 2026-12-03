/**
 * Per-browser manifest filter (scripts/manifest-filter.mjs).
 *
 * `manifest.json` is the single source and declares both the Chrome and the
 * Firefox worlds. The build strips the keys of the other browser before
 * writing dist/manifest.json: Firefox rejects with a warning the "offscreen"
 * permission (Chrome-only API) and `background.service_worker`. Without this
 * filter, loading the Firefox package into Firefox produces:
 *   "Error processing permissions: Value 'offscreen' must either …"
 *
 * This test locks the filter behaviour so that the Firefox package stays
 * warning-free.
 *
 * Usage: npx tsx test/manifest_filter.test.ts
 */

import { readFileSync } from 'node:fs';
import { filterManifestForBrowser } from '../scripts/manifest-filter.mjs';

interface Manifest {
  permissions: string[];
  background: { scripts?: string[]; service_worker?: string };
}

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

const source = JSON.parse(readFileSync('manifest.json', 'utf8')) as Manifest;

console.log('Manifest filtered per browser (offscreen / service_worker)');

// The source manifest does declare both worlds (the filter's precondition).
if (source.permissions.includes('offscreen') && 'service_worker' in source.background) {
  ok('source: declares both worlds (offscreen + service_worker)');
} else {
  fail('source: does not declare both worlds — the test is meaningless now');
}

const ff = filterManifestForBrowser(source, 'firefox');
const cr = filterManifestForBrowser(source, 'chrome');

// Firefox: "offscreen" permission removed (it is what produces the warning).
if (!ff.permissions.includes('offscreen')) {
  ok('firefox: "offscreen" permission removed');
} else {
  fail('firefox: "offscreen" still present (warning on load)');
}

// Firefox: background.service_worker removed, background.scripts kept.
if (!('service_worker' in ff.background)) {
  ok('firefox: background.service_worker removed');
} else {
  fail('firefox: background.service_worker still present');
}
if (Array.isArray(ff.background.scripts) && ff.background.scripts.length > 0) {
  ok('firefox: background.scripts kept');
} else {
  fail('firefox: background.scripts missing');
}

// Chrome: offscreen + service_worker kept (the offscreen API is used there).
if (cr.permissions.includes('offscreen')) {
  ok('chrome: "offscreen" permission kept');
} else {
  fail('chrome: "offscreen" wrongly removed');
}
if ('service_worker' in cr.background) {
  ok('chrome: background.service_worker kept');
} else {
  fail('chrome: background.service_worker wrongly removed');
}

// The filter never mutates the source manifest (it clones it).
if (source.permissions.includes('offscreen') && 'service_worker' in source.background) {
  ok('source manifest not mutated by the filter');
} else {
  fail('source manifest mutated by the filter');
}

if (failures > 0) {
  console.error(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log('\nOK');
