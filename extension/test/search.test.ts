/**
 * Unit test of entry search (`src/search.ts`), shared by the popup and by the
 * "Choose an entry" panel.
 *
 * Usage: npx tsx test/search.test.ts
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
  password: 'super-SECRET-password',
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
  entry({ title: 'Café Central', username: 'manager', url: 'https://cafecentral.fr', groupPath: 'Leisure' }),
  entry({ title: 'Bank', username: 'bob@example.com', url: 'https://bank.example/login' }),
];

const titles = (entries: KdbxEntry[]): string => entries.map((e) => e.title).join(',');

// ── Empty query ─────────────────────────────────────────────────────────────
console.log('empty query:');
check('list unchanged', titles(filterEntries(vault, '')) === 'GitHub,Café Central,Bank');
check('spaces only = empty query', titles(filterEntries(vault, '   ')) === 'GitHub,Café Central,Bank');

// ── Searched fields ─────────────────────────────────────────────────────────
console.log('searched fields:');
check('title', titles(filterEntries(vault, 'github')) === 'GitHub');
check('username', titles(filterEntries(vault, 'bob@')) === 'Bank');
check('url', titles(filterEntries(vault, 'cafecentral')) === 'Café Central');
check('tag', titles(filterEntries(vault, 'dev')) === 'GitHub');
check('group path', titles(filterEntries(vault, 'leisure')) === 'Café Central');

// ── Case / accent insensitivity ─────────────────────────────────────────────
console.log('case and accents:');
check('case', titles(filterEntries(vault, 'GITHUB')) === 'GitHub');
check('accent ignored in the query', titles(filterEntries(vault, 'cafe')) === 'Café Central');
check('accent ignored in the data', titles(filterEntries(vault, 'central')) === 'Café Central');

// ── Several terms (AND) ─────────────────────────────────────────────────────
console.log('several terms:');
check('two terms on two fields', titles(filterEntries(vault, 'github alice')) === 'GitHub');
check(
  'terms with no common match → empty',
  filterEntries(vault, 'github bob').length === 0,
  titles(filterEntries(vault, 'github bob')),
);
check('one term is enough out of two', titles(filterEntries(vault, 'bank bob')) === 'Bank');

// ── The password is never searched ──────────────────────────────────────────
console.log('secret out of the search:');
check(
  'query on the password → no result',
  filterEntries(vault, 'super-secret-password').length === 0,
  titles(filterEntries(vault, 'super-secret-password')),
);

if (failures > 0) {
  console.error(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log('\n✓ entry search OK');
