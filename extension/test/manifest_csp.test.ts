/**
 * Manifest CSP test: opening the vault goes through Argon2 in WebAssembly, and
 * MV3 blocks `WebAssembly.instantiate()` as long as the extension pages CSP
 * does not allow `'wasm-unsafe-eval'`.
 *
 * Symptom without that directive:
 *   CompileError: WebAssembly.instantiate(): Compiling or instantiating
 *   WebAssembly module violates the following Content Security policy
 *   directive ... "script-src 'self'"
 *
 * This test therefore checks that `content_security_policy.extension_pages`
 * (the MV3 key) is present, allows `'self'` + `'wasm-unsafe-eval'`, stays
 * within the value set accepted by browsers (`'none'`, `'self'`,
 * `'wasm-unsafe-eval'` only in MV3) and does not forget `object-src`.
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
 * Extracts the sources of a CSP directive (`script-src 'self' 'wasm-…'`).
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
    fail(
      'content_security_policy.extension_pages missing → WebAssembly.instantiate() will be blocked (Argon2 broken)',
    );
    console.error(`\n${failures} failure(s)`);
    process.exit(1);
  }
  ok('content_security_policy.extension_pages present');

  // `script-src` (or `default-src` as a fallback) must allow 'self' + 'wasm-unsafe-eval'.
  const scriptSrc = directiveSources(csp, 'script-src');
  if (!scriptSrc) {
    fail('script-src directive missing from the CSP');
  } else {
    for (const needed of ["'self'", "'wasm-unsafe-eval'"]) {
      if (scriptSrc.some((s) => s.toLowerCase() === needed)) {
        ok(`script-src allows ${needed}`);
      } else {
        fail(`script-src does not allow ${needed} (CSP: ${csp})`);
      }
    }

    // MV3: only 'none', 'self' and 'wasm-unsafe-eval' are accepted for script
    // sources; 'unsafe-eval' would make the manifest be rejected.
    const allowed = new Set(["'none'", "'self'", "'wasm-unsafe-eval'"]);
    const rejected = scriptSrc.filter(
      (s) => s.startsWith("'") && !allowed.has(s.toLowerCase()),
    );
    if (rejected.length > 0) {
      fail(`sources forbidden in MV3 within script-src: ${rejected.join(' ')}`);
    } else {
      ok('script-src only uses sources allowed in MV3');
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
  console.log('  → CSP compatible with Argon2/WASM');
}

main();
