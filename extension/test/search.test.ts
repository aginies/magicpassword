/**
 * Test unitaire de la recherche d'entrées (`src/search.ts`), partagée par le
 * popup et par le panneau « Choisir une entrée ».
 *
 * Usage : npx tsx test/search.test.ts
 */

import type { KdbxEntry } from '../src/kdbx/parser.js';
import { filterEntries } from '../src/search.js';

let failures = 0;
function check(name: string, ok: boolean, detail = ''): void {
  if (ok) console.log(`  ✓ ${name}`);
  else {
    console.error(`  ✗ ${name}${detail ? ` — ${detail}` : ''}`);
    failures++;
  }
}

const entry = (over: Partial<KdbxEntry>): KdbxEntry => ({
  title: '',
  username: '',
  password: 'mot-de-passe-SECRET',
  url: '',
  notes: '',
  tags: '',
  groupPath: '',
  favorite: false,
  entryType: '',
  otp: '',
  ...over,
});

const vault: KdbxEntry[] = [
  entry({ title: 'GitHub', username: 'alice@example.com', url: 'https://github.com', tags: 'dev' }),
  entry({ title: 'Café de la Gare', username: 'gerant', url: 'https://cafedelagare.fr', groupPath: 'Loisirs' }),
  entry({ title: 'Banque', username: 'bob@example.com', url: 'https://banque.fr/login' }),
];

const titles = (entries: KdbxEntry[]): string => entries.map((e) => e.title).join(',');

// ── Requête vide ────────────────────────────────────────────────────────────
console.log('requête vide :');
check('liste inchangée', titles(filterEntries(vault, '')) === 'GitHub,Café de la Gare,Banque');
check('espaces seuls = requête vide', titles(filterEntries(vault, '   ')) === 'GitHub,Café de la Gare,Banque');

// ── Champs cherchés ─────────────────────────────────────────────────────────
console.log('champs cherchés :');
check('titre', titles(filterEntries(vault, 'github')) === 'GitHub');
check('identifiant', titles(filterEntries(vault, 'bob@')) === 'Banque');
check('url', titles(filterEntries(vault, 'cafedelagare')) === 'Café de la Gare');
check('tag', titles(filterEntries(vault, 'dev')) === 'GitHub');
check('chemin de groupe', titles(filterEntries(vault, 'loisirs')) === 'Café de la Gare');

// ── Insensibilité casse / accents ───────────────────────────────────────────
console.log('casse et accents :');
check('casse', titles(filterEntries(vault, 'GITHUB')) === 'GitHub');
check('accent ignoré dans la requête', titles(filterEntries(vault, 'cafe')) === 'Café de la Gare');
check('accent ignoré dans les données', titles(filterEntries(vault, 'gare')) === 'Café de la Gare');

// ── Plusieurs termes (ET) ───────────────────────────────────────────────────
console.log('plusieurs termes :');
check('deux termes sur deux champs', titles(filterEntries(vault, 'github alice')) === 'GitHub');
check(
  'termes sans correspondance commune → vide',
  filterEntries(vault, 'github bob').length === 0,
  titles(filterEntries(vault, 'github bob')),
);
check('un terme suffit sur deux', titles(filterEntries(vault, 'banque bob')) === 'Banque');

// ── Le mot de passe n'est jamais cherché ────────────────────────────────────
console.log('secret hors recherche :');
check(
  'requête sur le mot de passe → aucun résultat',
  filterEntries(vault, 'mot-de-passe-secret').length === 0,
  titles(filterEntries(vault, 'mot-de-passe-secret')),
);

if (failures > 0) {
  console.error(`\n${failures} échec(s)`);
  process.exit(1);
}
console.log('\n✓ recherche d’entrées OK');
