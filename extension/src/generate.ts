/**
 * Générateur de mots de passe aléatoires.
 *
 * Port fidèle de `core/lib/vault/generator.dart` (même alphabets, mêmes
 * garanties) : l'application mobile et l'extension produisent des mots de
 * passe de la même famille. Seule différence : la source aléatoire est
 * `crypto.getRandomValues` (Web Crypto) au lieu de `Random.secure` (Dart).
 *
 * Garanties :
 * - longueur demandée (≥ 4) ;
 * - au moins un caractère de chaque famille activée (si la longueur le
 *   permet) : un mot de passe « abcdefghijklmnopqrst » n'existe pas ;
 * - mélange de Fisher-Yates : les caractères garantis ne restent pas en tête.
 *
 * Module **pur** (aucun DOM) : testé dans Node (`test/generate.test.ts`).
 */

export interface GeneratorOptions {
  /** Longueur du mot de passe (défaut 20, minimum 4). */
  length?: number;
  includeLower?: boolean;
  includeUpper?: boolean;
  includeDigits?: boolean;
  includeSymbols?: boolean;
  /** Exclut les caractères ambigus (`Il1O0oB8S5Z2`) de tous les jeux. */
  excludeAmbiguous?: boolean;
}

/** Même alphabets que `core/lib/vault/generator.dart`. */
export const ALPHABETS = {
  lower: 'abcdefghijklmnopqrstuvwxyz',
  upper: 'ABCDEFGHIJKLMNOPQRSTUVWXYZ',
  digits: '0123456789',
  symbols: '!@#$%^&*()-_=+[]{};:,.<>?/~',
  ambiguous: 'Il1O0oB8S5Z2',
} as const;

/** Source aléatoire : un réel dans [0, 1[. Injectée dans les tests. */
export type RandomFn = () => number;

/**
 * Aléa cryptographique (Web Crypto) : 32 bits uniformes sur [0, 1[.
 *
 * Le biais modulo de `Math.floor(r * n)` est négligeable pour n ≤ quelques
 * dizaines (la taille des alphabets ici) — même ordre de grandeur que
 * `Random.secure().nextInt` de Dart.
 */
export function secureRandom(): number {
  const buf = new Uint32Array(1);
  crypto.getRandomValues(buf);
  return buf[0] / 0x100000000;
}

/**
 * Génère un mot de passe aléatoire.
 *
 * @throws {RangeError} si `length < 4` ou si aucune famille n'est activée.
 */
export function generatePassword(
  opts: GeneratorOptions = {},
  random: RandomFn = secureRandom,
): string {
  const length = opts.length ?? 20;
  const includeLower = opts.includeLower ?? true;
  const includeUpper = opts.includeUpper ?? true;
  const includeDigits = opts.includeDigits ?? true;
  const includeSymbols = opts.includeSymbols ?? true;
  const excludeAmbiguous = opts.excludeAmbiguous ?? false;

  if (length < 4) {
    throw new RangeError(`length must be >= 4, got ${length}`);
  }

  const filter = (set: string): string =>
    excludeAmbiguous
      ? [...set].filter((c) => !ALPHABETS.ambiguous.includes(c)).join('')
      : set;

  const families: Array<[string, boolean]> = [
    [ALPHABETS.lower, includeLower],
    [ALPHABETS.upper, includeUpper],
    [ALPHABETS.digits, includeDigits],
    [ALPHABETS.symbols, includeSymbols],
  ];
  const lists = families
    .filter(([, on]) => on)
    .map(([set]) => filter(set))
    .filter((s) => s.length > 0);
  if (lists.length === 0) {
    throw new RangeError('empty alphabet: enable at least one character set');
  }

  const alphabet = lists.join('');
  const pick = (set: string): number => set.charCodeAt(Math.floor(random() * set.length));

  const chars: number[] = [];
  // Un caractère garanti par famille (sans remplacer un autre).
  for (const list of lists) {
    if (chars.length >= length) break;
    chars.push(pick(list));
  }
  while (chars.length < length) chars.push(pick(alphabet));
  // Mélange de Fisher-Yates.
  for (let i = chars.length - 1; i > 0; i--) {
    const j = Math.floor(random() * (i + 1));
    const tmp = chars[i];
    chars[i] = chars[j];
    chars[j] = tmp;
  }
  return String.fromCharCode(...chars);
}
