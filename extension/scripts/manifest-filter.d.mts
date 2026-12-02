// Déclaration de types pour scripts/manifest-filter.mjs (consommé par les
// tests TypeScript). Le fichier .mjs est le code d'exécution ; ce .d.mts
// n'est lu que par tsc.
export declare function filterManifestForBrowser<T>(
  manifest: T,
  browser: 'chrome' | 'firefox',
): T;
