/**
 * Déclarations de types pour `argon2-browser` (paquet sans types).
 * Référence : node_modules/argon2-browser/lib/argon2.js
 *
 * - `hash` renvoie `hash` comme `Uint8Array` (octets bruts), plus `hashHex`
 *   et `encoded`. En cas d'erreur, il rejette `{ message, code }`.
 * - `ArgonType.Argon2d = 0`, `Argon2i = 1`, `Argon2id = 2`.
 */
declare module 'argon2-browser' {
  export interface Argon2HashParams {
    pass: string | Uint8Array;
    salt: string | Uint8Array;
    time?: number;
    mem?: number;
    hashLen?: number;
    parallelism?: number;
    type?: number;
    secret?: Uint8Array;
    ad?: Uint8Array;
  }

  export interface Argon2HashResult {
    hash?: Uint8Array;
    hashHex?: string;
    encoded?: string;
    message?: string;
    code?: number;
  }

  export interface Argon2VerifyParams {
    pass: string | Uint8Array;
    encoded: string;
    type?: number;
    secret?: Uint8Array;
    ad?: Uint8Array;
  }

  export const ArgonType: {
    Argon2d: number;
    Argon2i: number;
    Argon2id: number;
  };

  export function hash(params: Argon2HashParams): Promise<Argon2HashResult>;
  export function verify(params: Argon2VerifyParams): Promise<void>;

  const argon2: {
    hash: typeof hash;
    verify: typeof verify;
    ArgonType: typeof ArgonType;
  };
  export default argon2;
}
