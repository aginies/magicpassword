/**
 * Test de cohérence i18n : toutes les clés utilisées existent dans toutes les
 * langues, et aucune langue ne manque de clé par rapport au français
 * (langue par défaut du manifeste).
 *
 * Vérifie aussi les substitutions `__MSG_…__` du manifeste et la présence des
 * clés `data-i18n*` des pages statiques (popup + accueil).
 *
 * Usage : npx tsx test/i18n.test.ts
 */

import { readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';

type Messages = Record<string, { message: string }>;

const LOCALES_DIR = '_locales';
const sources = [
  'src/i18n.ts',
  'src/popup.ts',
  'src/content.ts',
  'src/background.ts',
  'src/welcome.ts',
  'popup.html',
  'welcome.html',
  'manifest.json',
];

let failures = 0;

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

/** Charge `_locales/<langue>/messages.json`. */
function loadLocale(lang: string): Messages {
  return JSON.parse(
    readFileSync(join(LOCALES_DIR, lang, 'messages.json'), 'utf8'),
  ) as Messages;
}

const langs = readdirSync(LOCALES_DIR).sort();
console.log(`→ langues : ${langs.join(', ')}`);

const reference = loadLocale('fr');

// 1) Parité des clés entre langues.
for (const lang of langs) {
  if (lang === 'fr') continue;
  const messages = loadLocale(lang);
  const missing = Object.keys(reference).filter((k) => !(k in messages));
  const extra = Object.keys(messages).filter((k) => !(k in reference));
  const empty = Object.entries(messages)
    .filter(([, v]) => !v.message?.trim())
    .map(([k]) => k);
  if (missing.length) fail(`${lang} : clés manquantes → ${missing.join(', ')}`);
  else if (extra.length) fail(`${lang} : clés en trop → ${extra.join(', ')}`);
  else if (empty.length) fail(`${lang} : messages vides → ${empty.join(', ')}`);
  else ok(`${lang} : ${Object.keys(messages).length} clés, parité avec fr`);
}

// 2) Toutes les clés référencées par le code existent.
const used = new Set<string>();

/** Clés `t('…')` / `getMessage('…')` dans les sources TypeScript. */
for (const file of sources.filter((f) => f.endsWith('.ts'))) {
  const src = readFileSync(file, 'utf8');
  for (const m of src.matchAll(/(?:\bt\(|getMessage\()\s*'([A-Za-z][\w]*)'/g)) {
    used.add(m[1]);
  }
}

/** Clés `data-i18n="…"` / `data-i18n-placeholder="…"` des pages HTML. */
for (const page of ['popup.html', 'welcome.html']) {
  const html = readFileSync(page, 'utf8');
  for (const m of html.matchAll(/data-i18n(?:-placeholder|-title)?="([^"]+)"/g)) {
    used.add(m[1]);
  }
}

/** Substitutions `__MSG_…__` du manifeste. */
const manifest = readFileSync('manifest.json', 'utf8');
for (const m of manifest.matchAll(/__MSG_([A-Za-z0-9_]+)__/g)) {
  used.add(m[1]);
}

const unknown = [...used].filter((k) => !(k in reference)).sort();
if (unknown.length) fail(`clés utilisées mais absentes de fr : ${unknown.join(', ')}`);
else ok(`${used.size} clés utilisées, toutes définies`);

// 3) Aucune clé morte (définie mais jamais utilisée) — signalée, non bloquante.
const unused = Object.keys(reference).filter((k) => !used.has(k));
if (unused.length) console.log(`  · clés non utilisées : ${unused.join(', ')}`);

if (failures > 0) {
  console.error(`\n✗ ${failures} problème(s) i18n`);
  process.exit(1);
}
console.log('\n✓ i18n OK');
