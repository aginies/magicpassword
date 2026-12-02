/**
 * Métadonnées d'affichage du type d'entrée (icône + clé i18n du libellé).
 *
 * Partagé par le panneau in-page (`src/content.ts`) et le popup
 * (`src/popup.ts`) : le même type se lit de la même part.
 *
 * Les valeurs de `entryType` sont les noms de l'enum `EntryType` écrits par
 * l'application dans le champ KDBX `EntryType` (voir
 * `core/lib/vault/entry.dart`) : `web`, `card`, `identity`, `bankAccount`,
 * `server`, `database`, `apiKey`, `other`. Une entrée sans champ (importée
 * depuis KeePassXC, par exemple) retombe sur `other`.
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
