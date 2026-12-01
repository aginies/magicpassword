/**
 * Test du chargement du WASM d'argon2-browser dans un contexte « extension ».
 *
 * Bug visé (3 tentatives de correctifs précédentes) : dans le service worker
 * ou une page d'extension, le binaire n'arrive pas au module WASM et l'on
 * obtient `WebAssembly.instantiate(): BufferSource argument is empty`.
 *
 * Le test rejoue la situation hors navigateur :
 *   1. un bundle esbuild de `src/crypto/argon2.ts` (même plugin de stub que le
 *      build de production → builtins Node et `.wasm` neutralisés),
 *   2. exécuté dans un contexte `vm` SANS `process` (comme un service worker)
 *      et avec un `fetch` qui échoue → tout chargement réseau est fatal,
 *   3. le hash obtenu est comparé à celui de la voie Node (référence), donc
 *      on vérifie à la fois le chargement et la justesse du calcul.
 *
 * Usage : npx tsx test/argon2_loader.test.ts
 */

import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import * as esbuild from 'esbuild';
// Setup Node (self.Module.wasmBinary) — doit précéder l'import d'argon2.
import './argon2-setup.js';
import { argon2dHash } from '../src/crypto/argon2.js';
// @ts-expect-error — module ESM JavaScript sans types.
import { argon2BrowserStubPlugin } from '../scripts/esbuild-shared.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');

/** Paramètres du KDF (petits : le test doit rester rapide). */
const PARAMS = { time: 1, mem: 64, hashLen: 32, parallelism: 1 };
const PASS = new Uint8Array([1, 2, 3, 4]);
const SALT = new Uint8Array(16).fill(7);

const toHex = (bytes: Uint8Array) => Buffer.from(bytes).toString('hex');

let failures = 0;
function check(name: string, ok: boolean, detail = ''): void {
  if (ok) {
    console.log(`  ✓ ${name}`);
  } else {
    console.error(`  ✗ ${name}${detail ? ` — ${detail}` : ''}`);
    failures++;
  }
}

/** Bundle `src/crypto/argon2.ts` en IIFE (en mémoire, comme le build). */
async function bundleArgon2(minify: boolean): Promise<string> {
  const result = await esbuild.build({
    stdin: {
      contents: `export { argon2dHash } from './src/crypto/argon2.js';`,
      resolveDir: ROOT,
      loader: 'ts',
      sourcefile: 'argon2-loader-entry.ts',
    },
    bundle: true,
    format: 'iife',
    globalName: 'Argon2LoaderTest',
    target: 'es2022',
    platform: 'browser',
    minify,
    write: false,
    plugins: [argon2BrowserStubPlugin],
    logLevel: 'silent',
  });
  return result.outputFiles[0].text;
}

/**
 * Exécute le bundle dans un contexte sans `process` (service worker) et avec
 * un `fetch` interdit : si le WASM embarqué est bien servi via
 * `self.loadArgon2WasmBinary`, aucun fetch n'a lieu.
 */
async function hashInWorkerLikeContext(code: string): Promise<string> {
  const sandbox: Record<string, unknown> = {};
  let fetchCalls = 0;
  sandbox.self = sandbox; // `self` = global du worker
  sandbox.fetch = (url: unknown) => {
    fetchCalls++;
    throw new Error(`fetch() interdit dans ce test (${String(url)})`);
  };

  const ctx = vm.createContext(sandbox);
  Object.assign(sandbox, {
    console,
    atob,
    btoa,
    WebAssembly,
    TextEncoder,
    TextDecoder,
    performance: { now: () => Date.now() },
    setTimeout,
    clearTimeout,
  });

  vm.runInContext(code, ctx, { filename: 'argon2-loader-bundle.js' });

  const mod = sandbox.Argon2LoaderTest as {
    argon2dHash: typeof argon2dHash;
  };
  const hash = await mod.argon2dHash(PASS, SALT, PARAMS);

  // Le hook doit avoir été posé, et aucun fetch n'a dû être tenté.
  check(
    'le hook self.loadArgon2WasmBinary est utilisé (aucun fetch)',
    fetchCalls === 0,
    `${fetchCalls} fetch`,
  );
  return toHex(hash);
}

console.log('→ référence (voie Node, self.Module.wasmBinary)');
const reference = toHex(await argon2dHash(PASS, SALT, PARAMS));
console.log(`  hash = ${reference}`);

// Deux variantes : dev (non minifié) et production (`npm run build` minifie).
for (const minify of [false, true]) {
  const label = minify ? 'production (minifié)' : 'dev (non minifié)';
  console.log(`→ contexte service worker, ${label} (sans process, fetch interdit)`);
  const code = await bundleArgon2(minify);
  const workerHash = await hashInWorkerLikeContext(code);
  check('hash identique à la référence', workerHash === reference, workerHash);
  console.log(`  hash = ${workerHash}`);
}

if (failures > 0) {
  console.error(`\n✗ ${failures} problème(s) de chargement du WASM argon2`);
  process.exit(1);
}
console.log('\n✓ argon2 loader OK — WASM embarqué, aucun fetch');
