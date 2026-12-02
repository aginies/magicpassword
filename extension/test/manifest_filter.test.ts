/**
 * Filtre du manifeste par navigateur (scripts/manifest-filter.mjs).
 *
 * `manifest.json` est la source unique et déclare les deux mondes Chrome +
 * Firefox. Le build retire les clés de l'autre navigateur avant d'écrire
 * dist/manifest.json : Firefox rejette en warning la permission « offscreen »
 * (API Chrome seule) et `background.service_worker`. Sans ce filtre, charger
 * le paquet Firefox dans Firefox produit :
 *   "Error processing permissions: Value 'offscreen' must either …"
 *
 * Ce test verrouille le comportement du filtre pour que le paquet Firefox
 * reste sans warning.
 *
 * Usage : npx tsx test/manifest_filter.test.ts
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

console.log('Manifeste filtré par navigateur (offscreen / service_worker)');

// Le manifeste source déclare bien les deux mondes (précondition du filtre).
if (source.permissions.includes('offscreen') && 'service_worker' in source.background) {
  ok('source : déclare les deux mondes (offscreen + service_worker)');
} else {
  fail('source : ne déclare pas les deux mondes — le test n’a plus de sens');
}

const ff = filterManifestForBrowser(source, 'firefox');
const cr = filterManifestForBrowser(source, 'chrome');

// Firefox : permission « offscreen » retirée (c’est elle qui produit le warning).
if (!ff.permissions.includes('offscreen')) {
  ok('firefox : permission « offscreen » retirée');
} else {
  fail('firefox : « offscreen » toujours présente (warning au chargement)');
}

// Firefox : background.service_worker retiré, background.scripts conservé.
if (!('service_worker' in ff.background)) {
  ok('firefox : background.service_worker retiré');
} else {
  fail('firefox : background.service_worker toujours présent');
}
if (Array.isArray(ff.background.scripts) && ff.background.scripts.length > 0) {
  ok('firefox : background.scripts conservé');
} else {
  fail('firefox : background.scripts manquant');
}

// Chrome : offscreen + service_worker conservés (l’API offscreen y est utilisée).
if (cr.permissions.includes('offscreen')) {
  ok('chrome : permission « offscreen » conservée');
} else {
  fail('chrome : « offscreen » retirée à tort');
}
if ('service_worker' in cr.background) {
  ok('chrome : background.service_worker conservé');
} else {
  fail('chrome : background.service_worker retiré à tort');
}

// Le filtre ne mute jamais le manifeste source (clone).
if (source.permissions.includes('offscreen') && 'service_worker' in source.background) {
  ok('manifeste source non muté par le filtre');
} else {
  fail('manifeste source muté par le filtre');
}

if (failures > 0) {
  console.error(`\n${failures} échec(s)`);
  process.exit(1);
}
console.log('\nOK');
