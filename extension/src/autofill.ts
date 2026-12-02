/**
 * Logique de sélection des entrées du coffre pour une page donnée.
 *
 * Module **pur** (aucun DOM, aucune API navigateur) : il est testé dans Node
 * (`test/autofill.test.ts`) et utilisé par le content script.
 *
 * Deux usages :
 * - le panneau du badge liste d'abord les entrées dont l'URL correspond à la
 *   page, les autres derrière un bouton « Afficher toutes les entrées » ;
 * - le remplissage automatique (opt-in) ne remplit QUE sur correspondance
 *   d'URL — jamais une entrée « au hasard ».
 *
 * Dans les deux cas l'URL de référence est celle de la frame qui remplit, pas
 * celle de la page hôte (voir `PAGE_URL` dans `content.ts`) : une iframe tierce
 * ne doit jamais recevoir les identifiants du site qui l'embarque.
 *
 * Une page peut n'exposer qu'un champ d'identifiant (connexion en deux temps :
 * e-mail d'abord, mot de passe ensuite). Le remplissage s'y limite alors à
 * l'identifiant : le mot de passe suit quand son champ apparaît.
 */

import type { KdbxEntry } from './kdbx/parser.js';
import { matchesUrl } from './url_match.js';

export interface EntryPartition {
  /** Entrées dont l'URL correspond à celle de la frame, ordre du coffre conservé. */
  matched: KdbxEntry[];
  /** Toutes les autres (affichées à la demande). */
  others: KdbxEntry[];
}

/** Sépare les entrées en « correspond à cette page » / « le reste ». */
export function partitionEntries(
  entries: readonly KdbxEntry[],
  pageUrl: string,
): EntryPartition {
  const matched: KdbxEntry[] = [];
  const others: KdbxEntry[] = [];
  for (const entry of entries) {
    if (matchesUrl(entry.url, pageUrl)) matched.push(entry);
    else others.push(entry);
  }
  return { matched, others };
}

/**
 * Entrée à remplir automatiquement, ou `null`.
 *
 * Seules les entrées dont l'URL correspond à la page sont éligibles : en
 * l'absence de correspondance on ne remplit rien (jamais de « première entrée
 * du coffre » sur un site inconnu).
 */
export function pickAutofill(
  entries: readonly KdbxEntry[],
  pageUrl: string,
): KdbxEntry | null {
  return partitionEntries(entries, pageUrl).matched[0] ?? null;
}

export interface AutofillContext {
  /** Réglage utilisateur (`autofillOnLoad` dans `storage.local`). */
  enabled: boolean;
  /** Seule la frame « principale » remplit (évite les doubles remplissages). */
  primaryFrame: boolean;
  /** Un remplissage a déjà eu lieu pour ce document. */
  alreadyFilled: boolean;
  /** Les champs du formulaire sont encore vides. */
  fieldsEmpty: boolean;
  /** Résultat de [pickAutofill]. */
  entry: KdbxEntry | null;
}

/**
 * Faut-il remplir maintenant ?
 *
 * Le remplissage automatique est désactivé par défaut et ne s'applique jamais
 * par-dessus une saisie en cours : sur un poste partagé ou une page piégée,
 * un formulaire déjà rempli par l'utilisateur n'est pas écrasé.
 */
export function shouldAutofill(ctx: AutofillContext): boolean {
  return (
    ctx.enabled &&
    ctx.primaryFrame &&
    !ctx.alreadyFilled &&
    ctx.fieldsEmpty &&
    ctx.entry !== null
  );
}
