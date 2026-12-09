/**
 * GnuPG entries are invisible in the browser extension.
 *
 * A GnuPG key is useless in a browser — no form fills from it, nothing to
 * copy — so the extension never displays it. What is locked here:
 *
 * 1. `visibleEntries` drops `gnupg` entries and keeps everything else
 *    (including legacy entries with no `EntryType` field);
 * 2. the background filters at its single write point (`storeVault`), so
 *    popup, in-page panel, autofill and the keyboard shortcut all see the
 *    same filtered list;
 * 3. the user-facing counts reported at unlock use the filtered list too
 *    (no "12 entries" promise with 11 rows shown);
 * 4. the filter is display-only: the sync push patches the server's raw
 *    KDBX bytes, so GnuPG entries survive a round-trip untouched.
 *
 * Usage: npx tsx test/entry_type.test.ts
 */

import { readFileSync } from 'node:fs';

import {
  entryTypeMeta,
  isHiddenInExtension,
  visibleEntries,
} from '../src/entry_type.js';

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

function eq<T>(actual: T, expected: T, label: string): void {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  if (a === e) ok(label);
  else fail(`${label}\n    expected: ${e}\n    actual:   ${a}`);
}

// --- 1. predicate & filter --------------------------------------------------

eq(isHiddenInExtension('gnupg'), true, 'isHiddenInExtension: gnupg is hidden');
eq(isHiddenInExtension('web'), false, 'isHiddenInExtension: web stays visible');
eq(isHiddenInExtension(''), false, 'isHiddenInExtension: empty type stays visible');
eq(isHiddenInExtension(undefined), false, 'isHiddenInExtension: missing type stays visible');

const entries = [
  { entryType: 'web', title: 'GitHub' },
  { entryType: 'gnupg', title: 'Clé Alice' },
  { entryType: 'card', title: 'CB' },
  { entryType: '', title: 'Legacy (KeePassXC import)' },
  { entryType: 'gnupg', title: 'Clé Bob' },
];
eq(
  visibleEntries(entries).map((e) => e.title),
  ['GitHub', 'CB', 'Legacy (KeePassXC import)'],
  'visibleEntries: drops every gnupg entry, keeps the rest',
);
eq(
  visibleEntries([{ entryType: 'gnupg' }]),
  [],
  'visibleEntries: a vault of only gnupg entries shows nothing',
);

// The original array must not be mutated (it feeds the sync path).
const frozen = Object.freeze([...entries]);
visibleEntries(frozen);
ok('visibleEntries: does not mutate the input array');

// --- 2. background: filter at the single write point -------------------------

const background = readFileSync('src/background.ts', 'utf8');

if (
  /async function storeVault[\s\S]{0,600}visibleEntries\(vault\.entries\)/.test(
    background,
  )
) {
  ok('background: storeVault filters hidden types (single choke point)');
} else {
  fail('background: storeVault does not filter hidden types');
}

if (/vaultCache = vault;\n\s*await browser\.storage\.session\.set\(\{\n\s*\[VAULT_KEY\]: vault,/.test(background)) {
  fail('background: storeVault stores the unfiltered vault object');
} else {
  ok('background: no unfiltered storeVault left');
}

// The keyboard shortcut reads the stored vault, not a fresh parse.
if (/const vault = await getVault\(\);[\s\S]{0,400}vault\.entries\.find/.test(background)) {
  ok('keyboard shortcut: matches against the stored (filtered) vault');
} else {
  fail('keyboard shortcut: does not read the stored vault');
}

// --- 3. counts reported at unlock use the filtered list ----------------------

const unlockCounts = background.match(/count: (?:visibleEntries\(parsed\.entries\)|parsed\.entries)\.length/g) ?? [];
if (
  unlockCounts.length >= 3 &&
  unlockCounts.every((c) => c.includes('visibleEntries'))
) {
  ok('unlock responses: every parsed-entry count is filtered');
} else {
  fail(`unlock responses: unfiltered count left (${unlockCounts.join(', ')})`);
}

// --- 4. display-only: the sync push never touches the filtered entries -------

const syncPushBody = background.slice(
  background.indexOf('async function syncPush'),
  background.indexOf('async function', background.indexOf('async function syncPush') + 1),
);
if (
  /patchKdbx\(innerKdbx, kdfKey, patches\)/.test(syncPushBody) &&
  !/visibleEntries/.test(syncPushBody)
) {
  ok('sync push: patches raw server KDBX bytes, filtered entries never return');
} else {
  fail('sync push: might re-serialize the filtered entry list');
}

// --- 5. no display metadata for a type that is never displayed ---------------

if (isHiddenInExtension('gnupg') && entryTypeMeta('gnupg') === entryTypeMeta('other')) {
  ok('entry_type: gnupg falls back (never rendered anyway)');
} else {
  fail('entry_type: unexpected metadata for gnupg');
}

if (failures > 0) {
  console.error(`\n${failures} failure(s)`);
  process.exit(1);
}
console.log('\n✓ entry_type: gnupg hidden from the extension OK');