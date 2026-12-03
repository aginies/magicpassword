/**
 * i18n consistency test: every used key exists in every language, and no
 * language is missing a key compared to French (the manifest's default
 * language).
 *
 * Also checks the `__MSG_…__` substitutions of the manifest and the presence of
 * the `data-i18n*` keys of the static pages (popup + welcome).
 *
 * Usage: npx tsx test/i18n.test.ts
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

/** Loads `_locales/<lang>/messages.json`. */
function loadLocale(lang: string): Messages {
  return JSON.parse(
    readFileSync(join(LOCALES_DIR, lang, 'messages.json'), 'utf8'),
  ) as Messages;
}

const langs = readdirSync(LOCALES_DIR).sort();
console.log(`→ languages: ${langs.join(', ')}`);

const reference = loadLocale('fr');

// 1) Key parity between languages.
for (const lang of langs) {
  if (lang === 'fr') continue;
  const messages = loadLocale(lang);
  const missing = Object.keys(reference).filter((k) => !(k in messages));
  const extra = Object.keys(messages).filter((k) => !(k in reference));
  const empty = Object.entries(messages)
    .filter(([, v]) => !v.message?.trim())
    .map(([k]) => k);
  if (missing.length) fail(`${lang}: missing keys → ${missing.join(', ')}`);
  else if (extra.length) fail(`${lang}: extra keys → ${extra.join(', ')}`);
  else if (empty.length) fail(`${lang}: empty messages → ${empty.join(', ')}`);
  else ok(`${lang}: ${Object.keys(messages).length} keys, parity with fr`);
}

// 2) Every key referenced by the code exists.
const used = new Set<string>();

/** `t('…')` / `getMessage('…')` keys in the TypeScript sources. */
for (const file of sources.filter((f) => f.endsWith('.ts'))) {
  const src = readFileSync(file, 'utf8');
  for (const m of src.matchAll(/(?:\bt\(|getMessage\()\s*'([A-Za-z][\w]*)'/g)) {
    used.add(m[1]);
  }
}

/** `data-i18n="…"` / `data-i18n-placeholder="…"` keys of the HTML pages. */
for (const page of ['popup.html', 'welcome.html']) {
  const html = readFileSync(page, 'utf8');
  for (const m of html.matchAll(/data-i18n(?:-placeholder|-title)?="([^"]+)"/g)) {
    used.add(m[1]);
  }
}

/** `__MSG_…__` substitutions of the manifest. */
const manifest = readFileSync('manifest.json', 'utf8');
for (const m of manifest.matchAll(/__MSG_([A-Za-z0-9_]+)__/g)) {
  used.add(m[1]);
}

const unknown = [...used].filter((k) => !(k in reference)).sort();
if (unknown.length) fail(`keys used but missing from fr: ${unknown.join(', ')}`);
else ok(`${used.size} keys used, all defined`);

// 3) No dead key (defined but never used) — reported, not blocking.
const unused = Object.keys(reference).filter((k) => !used.has(k));
if (unused.length) console.log(`  · unused keys: ${unused.join(', ')}`);

if (failures > 0) {
  console.error(`\n✗ ${failures} i18n problem(s)`);
  process.exit(1);
}
console.log('\n✓ i18n OK');
