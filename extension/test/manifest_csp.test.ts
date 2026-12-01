/**
 * Test de la CSP du manifeste : l'ouverture du coffre passe par Argon2 en
 * WebAssembly, et MV3 bloque `WebAssembly.instantiate()` tant que la CSP des
 * pages d'extension n'autorise pas `'wasm-unsafe-eval'`.
 *
 * Symptôme sans cette directive :
 *   CompileError: WebAssembly.instantiate(): Compiling or instantiating
 *   WebAssembly module violates the following Content Security policy
 *   directive ... "script-src 'self'"
 *
 * On vérifie donc que `content_security_policy.extension_pages` (clé MV3) est
 * présent, autorise `'self'` + `'wasm-unsafe-eval'`, reste dans le jeu de
 * valeurs accepté par les navigateurs (`'none'`, `'self'`, `'wasm-unsafe-eval'`
 * uniquement en MV3) et n'oublie pas `object-src`.
 *
 * Usage : npx tsx test/manifest_csp.test.ts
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

/** Récupère la politique MV3, quelle que soit la forme écrite dans le manifeste. */
function extensionPagesCsp(manifest: Manifest): string | undefined {
  const csp = manifest.content_security_policy;
  if (csp === undefined) return undefined;
  if (typeof csp === 'string') return csp; // forme MV2 : tolérée mais pas MV3
  return csp.extension_pages;
}

/**
 * Extrait les sources d'une directive CSP (`script-src 'self' 'wasm-…'`).
 * Renvoie `null` si la directive est absente.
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
    fail(`manifest_version attendu 3, obtenu ${manifest.manifest_version}`);
  } else {
    ok('manifest_version = 3');
  }

  const csp = extensionPagesCsp(manifest);
  if (!csp) {
    fail(
      "content_security_policy.extension_pages absent → WebAssembly.instantiate() sera bloqué (Argon2 KO)",
    );
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  ok('content_security_policy.extension_pages présent');

  // `script-src` (ou `default-src` en repli) doit autoriser 'self' + 'wasm-unsafe-eval'.
  const scriptSrc = directiveSources(csp, 'script-src');
  if (!scriptSrc) {
    fail("directive script-src absente de la CSP");
  } else {
    for (const needed of ["'self'", "'wasm-unsafe-eval'"]) {
      if (scriptSrc.some((s) => s.toLowerCase() === needed)) {
        ok(`script-src autorise ${needed}`);
      } else {
        fail(`script-src n'autorise pas ${needed} (CSP : ${csp})`);
      }
    }

    // MV3 : seuls 'none', 'self' et 'wasm-unsafe-eval' sont acceptés pour les
    // sources de script ; 'unsafe-eval' ferait rejeter le manifeste.
    const allowed = new Set(["'none'", "'self'", "'wasm-unsafe-eval'"]);
    const rejected = scriptSrc.filter(
      (s) => s.startsWith("'") && !allowed.has(s.toLowerCase()),
    );
    if (rejected.length > 0) {
      fail(`sources interdites en MV3 dans script-src : ${rejected.join(' ')}`);
    } else {
      ok("script-src n'utilise que des sources autorisées en MV3");
    }
  }

  // Chrome exige `object-src` ; sans lui la CSP est ignorée (avertissement).
  const objectSrc = directiveSources(csp, 'object-src');
  if (!objectSrc) {
    fail("directive object-src absente (requise par Chrome en MV3)");
  } else {
    ok(`object-src = ${objectSrc.join(' ')}`);
  }

  if (failures > 0) {
    console.error(`\n${failures} échec(s)`);
    process.exit(1);
  }
  console.log('  → CSP compatible Argon2/WASM');
}

main();
