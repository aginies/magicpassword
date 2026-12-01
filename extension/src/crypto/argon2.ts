/**
 * Wrapper autour d'argon2-browser (WASM) pour le KDF Argon2d.
 *
 * Chargement du WASM (le point délicat) :
 *
 * Le point d'entrée d'argon2-browser (`lib/argon2.js`) charge lui-même le
 * binaire, et son repli par défaut est `fetch(global.argon2WasmPath ||
 * 'node_modules/argon2-browser/dist/argon2.wasm')` — un chemin qui, dans une
 * extension, ne résout rien : la réponse est un corps VIDE et l'on obtient
 * `WebAssembly.instantiate(): BufferSource argument is empty`.
 *
 * Son hook officiel est `global.loadArgon2WasmBinary()` : s'il existe, les
 * octets du WASM viennent de là (aucun fetch). On y renvoie donc le binaire
 * EMBARQUÉ dans le bundle :
 *   1. `esbuild.config.mjs` génère `src/argon2-wasm-b64.ts` (le WASM en
 *      base64, régénéré à chaque build),
 *   2. on pose `self.loadArgon2WasmBinary` AVANT l'import dynamique,
 *   3. on importe argon2-browser de façon DYNAMIQUE : le hook est lu au premier
 *      `hash()`, après la pose.
 *
 * NB : poser `self.Module = { wasmBinary }` NE MARCHE PAS — `initWasm()` de
 * `lib/argon2.js` REMPLACE `self.Module` par un objet neuf bâti sur le résultat
 * de `loadWasmBinary()` (vide), et le binaire posé est perdu.
 *
 * En test (Node), `test/argon2-setup.ts` pose `self.Module.wasmBinary` : Node
 * prend une autre branche (`loadWasmModule()` + `Module.postRun`, pas de
 * `fetch`) et le glue lit bien ce `Module`.
 *
 * Le module est mis en cache : un seul décodage + une seule initialisation.
 *
 * Le mot de passe peut être un Uint8Array (la clé composite 32 o) :
 * argon2-browser encode les non-strings tels quels (pas de UTF-8).
 */

import type Argon2Default from 'argon2-browser';
import { argon2WasmB64 } from '../argon2-wasm-b64.js';

export interface Argon2Params {
  /** Nombre d'itérations (tCost). */
  time: number;
  /** Mémoire en KiB (mCost). */
  mem: number;
  /** Longueur du hash en octets. */
  hashLen: number;
  /** Parallélisme. */
  parallelism: number;
}

/** Module argon2-browser (export par défaut), chargé dynamiquement, en cache. */
let argon2Module: typeof Argon2Default | null = null;

/**
 * Décode la base64 du WASM embarqué en octets (le hook
 * `loadArgon2WasmBinary` renvoie un `Uint8Array`, accepté par
 * `WebAssembly.instantiate`).
 */
function b64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

/**
 * Globals utilisés par argon2-browser (hooks non déclarés dans ses types).
 */
type Argon2Globals = {
  loadArgon2WasmBinary?: () => Promise<Uint8Array> | Uint8Array;
};

/** Charge (une seule fois) le module argon2-browser (WASM pré-embarqué). */
async function getArgon2(): Promise<typeof Argon2Default> {
  if (argon2Module) return argon2Module;
  const g = self as unknown as Argon2Globals;
  // Hook officiel : consulté AVANT le fetch par défaut. On lui donne le binaire
  // embarqué → aucun réseau, aucune URL à résoudre, aucune CSP à contenter.
  g.loadArgon2WasmBinary ??= () => Promise.resolve(b64ToBytes(argon2WasmB64));
  // Import dynamique : le hook est lu au premier `hash()`, donc après la pose.
  argon2Module = (await import('argon2-browser')).default;
  return argon2Module;
}

/**
 * Argon2d (variante d).
 *
 * @param pass  mot de passe / clé composite (string ou Uint8Array)
 * @param salt  sel (string ou Uint8Array)
 * @param params paramètres
 * @returns hash (Uint8Array)
 */
export async function argon2dHash(
  pass: Uint8Array | string,
  salt: Uint8Array | string,
  params: Argon2Params,
): Promise<Uint8Array> {
  const argon2 = await getArgon2();
  const res = await argon2.hash({
    pass,
    salt,
    time: params.time,
    mem: params.mem,
    hashLen: params.hashLen,
    parallelism: params.parallelism,
    type: argon2.ArgonType.Argon2d,
  } as Parameters<typeof argon2.hash>[0]);
  if (!res.hash) {
    throw new Error(`argon2 failed: ${res.message ?? 'unknown error'}`);
  }
  return res.hash;
}
