// Build MagicPassword extension (MV3) avec esbuild.
//
// Sortie : dist/ (manifest.json + popup.html + welcome.html copiés, scripts
// bundlés en IIFE).
// Usage :
//   node esbuild.config.mjs           # build (avec sourcemaps, pour dev)
//   PROD=1 node esbuild.config.mjs    # build production (minifié, SANS sourcemaps)
//   node esbuild.config.mjs --watch   # watch mode

import * as esbuild from 'esbuild';
import { cpSync, mkdirSync, rmSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { argon2BrowserStubPlugin } from './scripts/esbuild-shared.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const watch = process.argv.includes('--watch');

/** @type {import('esbuild').BuildOptions} */
const options = {
  entryPoints: {
    background: 'src/background.ts',
    content: 'src/content.ts',
    popup: 'src/popup.ts',
    welcome: 'src/welcome.ts',
  },
  bundle: true,
  format: 'iife',
  target: 'es2022',
  outdir: 'dist',
  // Les sourcemaps ne sont utiles qu'en dev : on les retire en production
  // (les stores les rejettent / elles gonflent l'archive).
  sourcemap: !watch && !process.env.PROD,
  minify: !watch,
  logLevel: 'info',
  plugins: [argon2BrowserStubPlugin],
};

async function copyStatic() {
  mkdirSync('dist', { recursive: true });
  cpSync('manifest.json', join('dist', 'manifest.json'));
  cpSync('popup.html', join('dist', 'popup.html'));
  cpSync('welcome.html', join('dist', 'welcome.html'));
  // Traductions : browser.i18n les lit depuis `_locales/` du paquet installé.
  cpSync('_locales', join('dist', '_locales'), { recursive: true });
  // Icônes du manifeste (`icons` + `action.default_icon`).
  mkdirSync(join('dist', 'icons'), { recursive: true });
  for (const size of [16, 32, 48, 128]) {
    cpSync(
      join('icons', `icon-${size}.png`),
      join('dist', 'icons', `icon-${size}.png`),
    );
  }
}

/**
 * Génère `src/argon2-wasm-b64.ts` : le WASM d'argon2-browser en base64.
 *
 * Le module argon2-browser charge son binaire par défaut via `fetch` sur un
 * chemin relatif (`node_modules/argon2-browser/dist/argon2.wasm`) — vide dans
 * une extension → `BufferSource argument is empty`. On embarque donc le binaire
 * dans le bundle : `crypto/argon2.ts` le décode et le sert au hook
 * `self.loadArgon2WasmBinary` AVANT l'import dynamique → aucun fetch.
 * Le fichier est régénéré à chaque build (non versionné).
 */
function generateWasmB64() {
  const wasmPath = join('node_modules/argon2-browser/dist/argon2.wasm');
  const b64 = readFileSync(wasmPath).toString('base64');
  const out = join('src', 'argon2-wasm-b64.ts');
  writeFileSync(
    out,
    `// GÉNÉRÉ par esbuild.config.mjs — ne pas éditer (régénéré à chaque build).\n` +
      `// Binaire argon2.wasm (argon2-browser) en base64, embarqué dans le bundle.\n` +
      `export const argon2WasmB64 = ${JSON.stringify(b64)};\n`,
  );
}

if (watch) {
  rmSync('dist', { recursive: true, force: true });
  generateWasmB64();
  await copyStatic();
  const ctx = await esbuild.context(options);
  await ctx.watch();
  console.log('watch mode — rebuild automatique…');
} else {
  rmSync('dist', { recursive: true, force: true });
  generateWasmB64();
  await esbuild.build(options);
  await copyStatic();
  console.log('✓ build terminé → dist/');
}
