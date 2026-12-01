/**
 * Setup Node pour argon2-browser.
 *
 * En Node, le module WASM d'argon2-browser tente de charger le binaire via
 * `fetch` (disponible en Node 18+), qui échoue sur un chemin de fichier.
 * On fournit le binaire WASM directement via `self.Module.wasmBinary`.
 *
 * À importer AVANT tout import d'argon2-browser (ordre des imports ESM).
 */

import * as fs from 'node:fs';
import * as path from 'node:path';

if (typeof process !== 'undefined' && process.versions?.node) {
  const wasmPath = path.join(
    import.meta.dirname,
    '../node_modules/argon2-browser/dist/argon2.wasm',
  );
  const wasmBinary = fs.readFileSync(wasmPath);
  // En Node, `self` n'est pas défini. On le pointe vers globalThis (pour ne
  // pas casser les outils qui l'utilisent comme objet global) et on y ajoute
  // Module.wasmBinary (lu par le module WASM d'argon2-browser au chargement).
  const g = globalThis as Record<string, unknown>;
  if (!('self' in g)) {
    g.self = g;
  }
  const selfObj = g.self as Record<string, unknown>;
  const existingModule = (selfObj.Module ?? {}) as Record<string, unknown>;
  selfObj.Module = { ...existingModule, wasmBinary };
}
