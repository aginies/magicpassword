/**
 * Métadonnées d'affichage du type d'entrée (icône + clé i18n du libellé).
 *
 * Partagé par le panneau in-page (`src/content.ts`) et le popup
 * (`src/popup.ts`) : le même type se lit de la même part.
 *
 * Les valeurs de `entryType` sont les noms de l'enum `EntryType` écrits par
 * l'application dans le champ KDBX `EntryType` (voir
 * `core/lib/vault/entry.dart`) : `web`, `card`, `identity`, `bankAccount`,
 * `server`, `database`, `apiKey`, `gnupg`, `other`. Une entrée sans champ
 * (importée depuis KeePassXC, par exemple) retombe sur `other`.
 *
 * `gnupg` n'a volontairement pas de méta ici : ces entrées sont filtrées au
 * stockage côté background (voir `isHiddenInExtension`) et n'arrivent jamais
 * jusqu'à l'affichage.
 *
 * Les icônes sont des emoji : le widget vit dans un Shadow DOM sans assets,
 * et le badge utilise déjà cette convention (🔑, 🔢).
 */

export interface EntryTypeMeta {
  /** Icône (emoji) affichée devant le titre de l'entrée. */
  icon: string;
  /** Clé `messages.json` du libellé (traduit par `t()`). */
  labelKey: string;
}

const TYPES: Record<string, EntryTypeMeta> = {
  web: { icon: '🌐', labelKey: 'typeWeb' },
  card: { icon: '💳', labelKey: 'typeCard' },
  identity: { icon: '🪪', labelKey: 'typeIdentity' },
  bankAccount: { icon: '🏦', labelKey: 'typeBank' },
  server: { icon: '🖥️', labelKey: 'typeServer' },
  database: { icon: '🗄️', labelKey: 'typeDatabase' },
  apiKey: { icon: '🔑', labelKey: 'typeApiKey' },
  other: { icon: '✳️', labelKey: 'typeOther' },
};

/** Repli pour un type inconnu ou absent (renommage d'enum, import…). */
const FALLBACK: EntryTypeMeta = TYPES.other;

/**
 * Métadonnées d'affichage d'un type d'entrée.
 *
 * Tolère `undefined` : les entrées d'une session ouverte avec une version
 * antérieure de l'extension (avant l'ajout du champ) n'ont pas de `entryType`.
 */
export function entryTypeMeta(entryType: string | null | undefined): EntryTypeMeta {
  return TYPES[entryType ?? ''] ?? FALLBACK;
}

/**
 * Types que l'extension ne montre jamais.
 *
 * Les clés GnuPG (`gnupg`) ne servent à rien dans un navigateur — ni
 * remplissage de formulaire, ni copie : l'application les gère, gpg les
 * consomme. Elles restent intactes dans le blob synchronisé (le push patche
 * les octets KDBX bruts, jamais les entrées affichées) ; ce filtre est
 * purement d'affichage, appliqué au stockage du coffre en mémoire du
 * background.
 */
const HIDDEN_TYPES: ReadonlySet<string> = new Set(['gnupg']);

/** `true` si le type doit être masqué partout dans l'extension. */
export function isHiddenInExtension(entryType: string | null | undefined): boolean {
  return HIDDEN_TYPES.has(entryType ?? '');
}

/**
 * Filtre les entrées d'un coffre pour l'affichage : retire les types masqués
 * (voir [isHiddenInExtension]). Chemin unique — le background applique ce
 * filtre en stockant le coffre, donc popup, panneau in-page, remplissage et
 * raccourci voient la même liste filtrée.
 */
export function visibleEntries<T extends { entryType: string }>(
  entries: readonly T[],
): T[] {
  return entries.filter((e) => !isHiddenInExtension(e.entryType));
}
