// Build MagicPassword extension (MV3) avec esbuild.
//
// Sortie : un répertoire **par navigateur**, parce que les manifestes
// diffèrent (voir `scripts/manifest-filter.mjs`) :
//   - `dist/firefox/` (défaut)
//   - `dist/chrome/`  (`--chrome`)
// Les deux builds cohabitent : rejouer l'un ne détruit pas l'autre, et on
// peut garder les deux extensions chargées en même temps.
//
// Usage :
//   node esbuild.config.mjs            # build Firefox (défaut ; avec sourcemaps)
//   node esbuild.config.mjs --chrome   # build Chrome (manifeste complet)
//   PROD=1 node esbuild.config.mjs     # build production (minifié, SANS sourcemaps)
//   node esbuild.config.mjs --watch    # watch mode

import * as esbuild from 'esbuild';
import { cpSync, mkdirSync, rmSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { argon2BrowserStubPlugin } from './scripts/esbuild-shared.mjs';
import { filterManifestForBrowser } from './scripts/manifest-filter.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));
const watch = process.argv.includes('--watch');

/**
 * Navigateur cible : `--chrome` (ou BROWSER=chrome), sinon **Firefox** par
 * défaut (le navigateur de dev du projet — `npm run build` + chargement dans
 * Firefox ne doit produire aucun warning).
 *
 * Le manifeste source déclare les deux mondes (comme recommandé par MDN),
 * mais chaque navigateur rejette en warning les clés de l'autre :
 * - Firefox : permission « offscreen » inconnue (API Chrome seule) +
 *   `background.service_worker` ignoré ;
 * - Chrome (≥ 121) : `background.scripts` ignoré silencieusement.
 * Le build Firefox (défaut) retire donc les clés Chrome du manifeste copié
 * dans son répertoire ; `--chrome` le copie tel quel.
 *
 * Les deux manifestes étant **incompatibles** (un `dist/` unique chargé dans
 * Chrome après un build Firefox n'aurait aucun background : `scripts` y est
 * ignoré), chaque navigateur a son répertoire de sortie.
 */
const browser =
  process.argv.includes('--chrome') || process.env.BROWSER === 'chrome'
    ? 'chrome'
    : 'firefox';

/** Répertoire de sortie du navigateur ciblé (`dist/<browser>`). */
const outDir = join('dist', browser);

/** @type {import('esbuild').BuildOptions} */
const options = {
  entryPoints: {
    background: 'src/background.ts',
    content: 'src/content.ts',
    popup: 'src/popup.ts',
    welcome: 'src/welcome.ts',
    offscreen: 'src/offscreen.ts',
  },
  bundle: true,
  format: 'iife',
  target: 'es2022',
  outdir: outDir,
  // Les sourcemaps ne sont utiles qu'en dev : on les retire en production
  // (les stores les rejettent / elles gonflent l'archive).
  sourcemap: !watch && !process.env.PROD,
  minify: !watch,
  logLevel: 'info',
  plugins: [argon2BrowserStubPlugin],
};

async function copyStatic() {
  mkdirSync(outDir, { recursive: true });
  // Manifeste filtré par navigateur (scripts/manifest-filter.mjs) : la source
  // unique reste manifest.json, les tests la lisent telle quelle.
  const manifest = filterManifestForBrowser(
    JSON.parse(readFileSync('manifest.json', 'utf8')),
    browser,
  );
  writeFileSync(join(outDir, 'manifest.json'), JSON.stringify(manifest, null, 2) + '\n');
  cpSync('popup.html', join(outDir, 'popup.html'));
  cpSync('welcome.html', join(outDir, 'welcome.html'));
  // Document offscreen (Chrome) : effacement du presse-papiers sans focus.
  cpSync('offscreen.html', join(outDir, 'offscreen.html'));
  // Traductions : browser.i18n les lit depuis `_locales/` du paquet installé.
  cpSync('_locales', join(outDir, '_locales'), { recursive: true });
  // Icônes du manifeste (`icons` + `action.default_icon`).
  mkdirSync(join(outDir, 'icons'), { recursive: true });
  for (const size of [16, 32, 48, 128]) {
    cpSync(
      join('icons', `icon-${size}.png`),
      join(outDir, 'icons', `icon-${size}.png`),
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
  rmSync(outDir, { recursive: true, force: true });
  generateWasmB64();
  await copyStatic();
  const ctx = await esbuild.context(options);
  await ctx.watch();
  console.log(`watch mode (${browser}) — rebuild automatique dans ${outDir}/…`);
} else {
  rmSync(outDir, { recursive: true, force: true });
  generateWasmB64();
  await esbuild.build(options);
  await copyStatic();
  console.log(`✓ build terminé → ${outDir}/ (${browser})`);
}
