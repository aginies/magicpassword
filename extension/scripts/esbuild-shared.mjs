/**
 * Éléments esbuild partagés entre le build (`esbuild.config.mjs`) et le test
 * du chargeur WASM (`test/argon2_loader.test.ts`) : le test bundle donc
 * exactement comme la production.
 */

/**
 * argon2-browser : son point d'entrée (`lib/argon2.js`) contient une branche
 * Node (`require('fs')`, `require('path')`, `require('../dist/argon2.wasm')`)
 * du code mort côté navigateur, mais qu'esbuild essaie quand même de résoudre.
 *
 * On les stub :
 *  - les builtins Node → module vide (la branche n'est jamais exécutée : elle
 *    est gardée par `global.process.versions.node`),
 *  - le `.wasm` → tableau vide (le binaire réel est embarqué en base64, voir
 *    `src/crypto/argon2.ts`).
 */
export const argon2BrowserStubPlugin = {
  name: 'argon2-browser-stub',
  setup(build) {
    const nodeBuiltins = ['path', 'fs', 'os', 'crypto', 'util', 'stream', 'buffer'];
    build.onResolve({ filter: new RegExp(`^(${nodeBuiltins.join('|')})$`) }, (args) => ({
      path: args.path,
      namespace: 'node-stub',
    }));
    build.onLoad({ filter: /.*/, namespace: 'node-stub' }, () => ({
      contents: 'module.exports = {};',
      loader: 'js',
    }));
    build.onResolve({ filter: /\.wasm$/ }, (args) => ({
      path: args.path,
      namespace: 'wasm-stub',
    }));
    build.onLoad({ filter: /.*/, namespace: 'wasm-stub' }, () => ({
      contents: 'module.exports = new Uint8Array(0);',
      loader: 'js',
    }));
  },
};
