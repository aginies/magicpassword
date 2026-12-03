/**
 * Test of the argon2-browser WASM loading in an "extension" context.
 *
 * Targeted bug (3 previous fix attempts): in the service worker or in an
 * extension page the binary does not reach the WASM module and one gets
 * `WebAssembly.instantiate(): BufferSource argument is empty`.
 *
 * The test replays the situation outside a browser:
 *   1. an esbuild bundle of `src/crypto/argon2.ts` (same stub plugin as the
 *      production build → Node builtins and `.wasm` neutralised),
 *   2. run in a `vm` context WITHOUT `process` (like a service worker) and with
 *      a `fetch` that fails → any network load is fatal,
 *   3. the resulting hash is compared with the one from the Node path
 *      (reference), so both the loading and the correctness of the computation
 *      are checked.
 *
 * Usage: npx tsx test/argon2_loader.test.ts
 */

import vm from 'node:vm';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import * as esbuild from 'esbuild';
// Node setup (self.Module.wasmBinary) — must precede the argon2 import.
import './argon2-setup.js';
import { argon2dHash } from '../src/crypto/argon2.js';
// @ts-expect-error — plain JavaScript ESM module without types.
import { argon2BrowserStubPlugin } from '../scripts/esbuild-shared.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');

/** KDF parameters (small: the test must stay fast). */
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

/** Bundles `src/crypto/argon2.ts` as an IIFE (in memory, like the build). */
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
 * Runs the bundle in a context without `process` (service worker) and with a
 * forbidden `fetch`: if the embedded WASM is properly served through
 * `self.loadArgon2WasmBinary`, no fetch takes place.
 */
async function hashInWorkerLikeContext(code: string): Promise<string> {
  const sandbox: Record<string, unknown> = {};
  let fetchCalls = 0;
  sandbox.self = sandbox; // `self` = the worker global
  sandbox.fetch = (url: unknown) => {
    fetchCalls++;
    throw new Error(`fetch() forbidden in this test (${String(url)})`);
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

  // The hook must have been installed, and no fetch must have been attempted.
  check(
    'the self.loadArgon2WasmBinary hook is used (no fetch)',
    fetchCalls === 0,
    `${fetchCalls} fetch`,
  );
  return toHex(hash);
}

console.log('→ reference (Node path, self.Module.wasmBinary)');
const reference = toHex(await argon2dHash(PASS, SALT, PARAMS));
console.log(`  hash = ${reference}`);

// Two variants: dev (not minified) and production (`npm run build` minifies).
for (const minify of [false, true]) {
  const label = minify ? 'production (minified)' : 'dev (not minified)';
  console.log(`→ service worker context, ${label} (no process, fetch forbidden)`);
  const code = await bundleArgon2(minify);
  const workerHash = await hashInWorkerLikeContext(code);
  check('hash identical to the reference', workerHash === reference, workerHash);
  console.log(`  hash = ${workerHash}`);
}

if (failures > 0) {
  console.error(`\n✗ ${failures} argon2 WASM loading problem(s)`);
  process.exit(1);
}
console.log('\n✓ argon2 loader OK — WASM embedded, no fetch');
