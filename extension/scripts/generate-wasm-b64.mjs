// Génère `src/argon2-wasm-b64.ts` : le WASM d'argon2-browser en base64.
//
// Le service worker / script de fond ne peut pas compter sur le fetch RELATIF
// du glue Emscripten (`"argon2.wasm"` → vide). On embarque donc le binaire
// dans le bundle : `crypto/argon2.ts` le décode et le pose sur
// `self.Module.wasmBinary` AVANT l'import dynamique → le glue le lit, pas de
// fetch, pas d'URL à résoudre.
//
// Le fichier est régénéré à chaque build (et avant le typecheck) ; il est
// ignoré par git.
//
// Usage : node scripts/generate-wasm-b64.mjs

import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const root = join(__dirname, '..');

const wasmPath = join(root, 'node_modules/argon2-browser/dist/argon2.wasm');
const b64 = readFileSync(wasmPath).toString('base64');
const out = join(root, 'src/argon2-wasm-b64.ts');
writeFileSync(
  out,
  `// GÉNÉRÉ par scripts/generate-wasm-b64.mjs — ne pas éditer (régénéré à chaque build).\n` +
    `// Binaire argon2.wasm (argon2-browser) en base64, embarqué dans le bundle.\n` +
    `export const argon2WasmB64 = ${JSON.stringify(b64)};\n`,
);
console.log(`✓ ${join('src', 'argon2-wasm-b64.ts')} généré (${b64.length} chars base64)`);
