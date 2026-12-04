/**
 * Manifest CSP test: the MV3 policy must stay as narrow as possible.
 *
 * The vault KDF (Argon2d) used to run through WebAssembly, which forced
 * `'wasm-unsafe-eval'` into the extension pages CSP. It is now pure TypeScript
 * (`@noble/hashes`, see `src/crypto/argon2.ts`), so the policy no longer needs
 * to allow WebAssembly compilation at all: any extension page that starts
 * compiling WASM is a regression, not a feature.
 *
 * This test therefore checks that `content_security_policy.extension_pages`
 * (the MV3 key) is present, allows only `'self'`, refuses `'wasm-unsafe-eval'`
 * (and `'unsafe-eval'`, which would get the manifest rejected anyway) and does
 * not forget `object-src`.
 *
 * Usage: npx tsx test/manifest_csp.test.ts
 */

import { readFileSync } from 'node:fs';

interface Manifest {
  manifest_version: number;
  content_security_policy?: string | { extension_pages?: string };
}

let failures = 0;

function ok(msg: string): void {
  console.log(`  ✓ ${msg}`);
}

function fail(msg: string): void {
  console.error(`  ✗ ${msg}`);
  failures++;
}

/** Returns the MV3 policy, whatever form is written in the manifest. */
function extensionPagesCsp(manifest: Manifest): string | undefined {
  const csp = manifest.content_security_policy;
  if (csp === undefined) return undefined;
  if (typeof csp === 'string') return csp; // MV2 form: tolerated but not MV3
  return csp.extension_pages;
}

/**
 * Extracts the sources of a CSP directive (`script-src 'self'`).
 * Returns `null` when the directive is missing.
 */
function directiveSources(csp: string, directive: string): string[] | null {
  for (const part of csp.split(';')) {
    const tokens = part.trim().split(/\s+/).filter(Boolean);
    if (tokens[0]?.toLowerCase() === directive) return tokens.slice(1);
  }
  return null;
}

function main(): void {
  console.log('manifest_csp:');

  const manifest = JSON.parse(
    readFileSync(new URL('../manifest.json', import.meta.url), 'utf8'),
  ) as Manifest;

  if (manifest.manifest_version !== 3) {
    fail(`manifest_version expected 3, got ${manifest.manifest_version}`);
  } else {
    ok('manifest_version = 3');
  }

  const csp = extensionPagesCsp(manifest);
  if (!csp) {
    fail('content_security_policy.extension_pages missing (MV3 key)');
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  ok('content_security_policy.extension_pages present');

  const scriptSrc = directiveSources(csp, 'script-src');
  if (!scriptSrc) {
    fail('script-src directive missing from the CSP');
  } else {
    if (scriptSrc.some((s) => s.toLowerCase() === "'self'")) {
      ok("script-src allows 'self'");
    } else {
      fail(`script-src does not allow 'self' (CSP: ${csp})`);
    }

    // Everything that widens the policy back up. `'wasm-unsafe-eval'` in
    // particular: nothing compiles WebAssembly any more.
    const forbidden = ["'wasm-unsafe-eval'", "'unsafe-eval'", "'unsafe-inline'"];
    const found = scriptSrc.filter((s) => forbidden.includes(s.toLowerCase()));
    if (found.length === 0) {
      ok('script-src allows no eval: no wasm-unsafe-eval, no unsafe-eval');
    } else {
      fail(`script-src must not allow ${found.join(' ')} (CSP: ${csp})`);
    }
  }

  // Chrome requires `object-src`; without it the CSP is ignored (warning).
  const objectSrc = directiveSources(csp, 'object-src');
  if (!objectSrc) {
    fail('object-src directive missing (required by Chrome in MV3)');
  } else {
    ok(`object-src = ${objectSrc.join(' ')}`);
  }

  if (failures > 0) {
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  console.log('  → CSP minimal: no WebAssembly compilation allowed');
}

main();
