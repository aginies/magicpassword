/**
 * Node setup for argon2-browser.
 *
 * In Node, the argon2-browser WASM module tries to load the binary through
 * `fetch` (available in Node 18+), which fails on a file path.
 * The WASM binary is therefore provided directly via `self.Module.wasmBinary`.
 *
 * Must be imported BEFORE any argon2-browser import (ESM import order).
 */

import * as fs from 'node:fs';
import * as path from 'node:path';

if (typeof process !== 'undefined' && process.versions?.node) {
  const wasmPath = path.join(
    import.meta.dirname,
    '../node_modules/argon2-browser/dist/argon2.wasm',
  );
  const wasmBinary = fs.readFileSync(wasmPath);
  // In Node, `self` is not defined. It is pointed at globalThis (so as not to
  // break tooling that uses it as a global object) and Module.wasmBinary is
  // added to it (read by the argon2-browser WASM module when it loads).
  const g = globalThis as Record<string, unknown>;
  if (!('self' in g)) {
    g.self = g;
  }
  const selfObj = g.self as Record<string, unknown>;
  const existingModule = (selfObj.Module ?? {}) as Record<string, unknown>;
  selfObj.Module = { ...existingModule, wasmBinary };
}
