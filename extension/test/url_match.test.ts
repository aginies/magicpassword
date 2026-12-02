/**
 * Test unitaire de la correspondance URL (src/url_match.ts).
 *
 * Logique pure, sans DOM : s'exécute directement en Node.
 * Usage : npx tsx test/url_match.test.ts
 */

import { matchesUrl, parseUrl } from '../src/url_match.js';

let failures = 0;

function check(name: string, actual: boolean, expected: boolean): void {
  if (actual !== expected) {
    console.error(`  ✗ ${name} : attendu ${expected}, obtenu ${actual}`);
    failures++;
  } else {
    console.log(`  ✓ ${name}`);
  }
}

console.log('→ parseUrl');
check('protocole explicite', parseUrl('https://github.com') !== null, true);
check('sans protocole', parseUrl('github.com')?.hostname === 'github.com', true);
check('invalide', parseUrl('not a url') === null, true);

console.log('→ matchesUrl');
check('hôte identique', matchesUrl('https://github.com', 'https://github.com'), true);
check('hôte + chemin de la page', matchesUrl('https://github.com', 'https://github.com/aginies'), true);
check('entrée avec chemin (préfixe)', matchesUrl('https://example.com/login', 'https://example.com/login?x=1'), true);
check('entrée avec chemin (non préfixe)', matchesUrl('https://example.com/login', 'https://example.com/other'), false);
check('frontière de segment : /app ≠ /application', matchesUrl('https://example.com/app', 'https://example.com/application'), false);
check('sous-chemin accepté : /app → /app/sub', matchesUrl('https://example.com/app', 'https://example.com/app/sub'), true);
check('slash final équivalent', matchesUrl('https://example.com/login/', 'https://example.com/login'), true);
check('port différent = autre service', matchesUrl('https://example.com:8443', 'https://example.com/'), false);
check('même port explicite', matchesUrl('https://example.com:8443/x', 'https://example.com:8443/x'), true);
check('port par défaut normalisé', matchesUrl('https://example.com:443', 'https://example.com/'), true);
check('hôtes différents', matchesUrl('https://github.com', 'https://gitlab.com'), false);
check('entrée sans protocole', matchesUrl('github.com', 'https://github.com'), true);
check('sous-domaine ≠ parent', matchesUrl('https://github.com', 'https://gist.github.com'), false);
check('www ≠ apex', matchesUrl('https://github.com', 'https://www.github.com'), false);
check('entrée URL vide', matchesUrl('', 'https://github.com'), false);
check('insensible à la casse (hôte)', matchesUrl('https://GITHUB.com', 'https://github.com'), true);
check('entrée https sur page http (downgrade)', matchesUrl('https://github.com', 'http://github.com/'), false);
check('entrée http sur page https (site migré)', matchesUrl('http://github.com', 'https://github.com/'), true);
check('entrée sans protocole sur page http', matchesUrl('github.com', 'http://github.com/'), false);

if (failures > 0) {
  console.error(`\n✗ ${failures} échec(s)`);
  process.exit(1);
}
console.log('\n✓ url_match OK');
