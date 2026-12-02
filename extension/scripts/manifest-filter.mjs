// Filtre le manifeste source pour un navigateur cible.
//
// `manifest.json` est la source unique et déclare les deux mondes Chrome +
// Firefox (recommandé par MDN). Mais chaque navigateur rejette en warning les
// clés de l'autre :
//   - Firefox : permission « offscreen » (API Chrome seule) +
//     `background.service_worker` (Firefox utilise `background.scripts`) ;
//   - Chrome (≥ 121) : `background.scripts` ignoré silencieusement.
//
// Le build (esbuild.config.mjs) applique ce filtre au manifeste copié dans
// dist/ : le paquet Firefox ne porte donc plus aucune clé Chrome → zéro
// warning au chargement. `--chrome` copie le manifeste tel quel.
//
// Usage :
//   import { filterManifestForBrowser } from './scripts/manifest-filter.mjs';
//   const manifest = filterManifestForBrowser(source, browser);

/**
 * Renvoie une copie du manifeste adaptée au navigateur cible. La source n'est
 * JAMAIS mutée (on clone) : le manifeste source garde les deux mondes.
 *
 * @param {Record<string, any>} manifest Manifeste source (les deux mondes).
 * @param {'chrome' | 'firefox'} browser Navigateur cible.
 * @returns {Record<string, any>} Manifeste filtré (copie).
 */
export function filterManifestForBrowser(manifest, browser) {
  const out = structuredClone(manifest);
  if (browser === 'firefox') {
    if (Array.isArray(out.permissions)) {
      out.permissions = out.permissions.filter((p) => p !== 'offscreen');
    }
    if (out.background && 'service_worker' in out.background) {
      delete out.background.service_worker;
    }
  }
  return out;
}
