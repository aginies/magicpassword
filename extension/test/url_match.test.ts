/**
 * Unit test of URL matching (src/url_match.ts).
 *
 * Pure logic, no DOM: runs directly in Node.
 * Usage: npx tsx test/url_match.test.ts
 */

import { matchesUrl, parseUrl } from '../src/url_match.js';

let failures = 0;

function check(name: string, actual: boolean, expected: boolean): void {
  if (actual !== expected) {
    console.error(`  ✗ ${name}: expected ${expected}, got ${actual}`);
    failures++;
  } else {
    console.log(`  ✓ ${name}`);
  }
}

console.log('→ parseUrl');
check('explicit scheme', parseUrl('https://github.com') !== null, true);
check('no scheme', parseUrl('github.com')?.hostname === 'github.com', true);
check('invalid', parseUrl('not a url') === null, true);

console.log('→ matchesUrl');
check('same host', matchesUrl('https://github.com', 'https://github.com'), true);
check('host + page path', matchesUrl('https://github.com', 'https://github.com/aginies'), true);
check('entry with a path (prefix)', matchesUrl('https://example.com/login', 'https://example.com/login?x=1'), true);
check('entry with a path (not a prefix)', matchesUrl('https://example.com/login', 'https://example.com/other'), false);
check('segment boundary: /app ≠ /application', matchesUrl('https://example.com/app', 'https://example.com/application'), false);
check('sub-path accepted: /app → /app/sub', matchesUrl('https://example.com/app', 'https://example.com/app/sub'), true);
check('trailing slash equivalent', matchesUrl('https://example.com/login/', 'https://example.com/login'), true);
check('different port = another service', matchesUrl('https://example.com:8443', 'https://example.com/'), false);
check('same explicit port', matchesUrl('https://example.com:8443/x', 'https://example.com:8443/x'), true);
check('default port normalised', matchesUrl('https://example.com:443', 'https://example.com/'), true);
check('different hosts', matchesUrl('https://github.com', 'https://gitlab.com'), false);
check('entry without a scheme', matchesUrl('github.com', 'https://github.com'), true);
check('subdomain ≠ parent', matchesUrl('https://github.com', 'https://gist.github.com'), false);
check('www ≠ apex', matchesUrl('https://github.com', 'https://www.github.com'), false);
check('empty entry URL', matchesUrl('', 'https://github.com'), false);
check('case-insensitive (host)', matchesUrl('https://GITHUB.com', 'https://github.com'), true);
check('https entry on an http page (downgrade)', matchesUrl('https://github.com', 'http://github.com/'), false);
check('http entry on an https page (migrated site)', matchesUrl('http://github.com', 'https://github.com/'), true);
check('entry without a scheme on an http page', matchesUrl('github.com', 'http://github.com/'), false);

if (failures > 0) {
  console.error(`\n✗ ${failures} failure(s)`);
  process.exit(1);
}
console.log('\n✓ url_match OK');
