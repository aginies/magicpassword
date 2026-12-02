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
 * Dernière entrée utilisée par site : URL d'entrée → identifiant + horodatage.
 *
 * Écrite par le background à chaque remplissage (`NOTE_USED`, clé
 * `lastUsedBySite` de `storage.local`) et lue par le content script. Sert à
 * choisir — sur les sites à plusieurs comptes — l'entrée la plus récemment
 * utilisée plutôt que toujours la première du coffre.
 */
export type LastUsedBySite = Readonly<
  Record<string, { username: string; at: number }>
>;

/**
 * Entrée à remplir automatiquement, ou `null`.
 *
 * Seules les entrées dont l'URL correspond à la page sont éligibles : en
 * l'absence de correspondance on ne remplit rien (jamais de « première entrée
 * du coffre » sur un site inconnu).
 *
 * Si `lastUsedBySite` est fourni et qu'une des entrées correspondantes y
 * figure avec le même identifiant, c'est elle qui est choisie (parité avec
 * le panneau : la dernière utilisée pour ce site reste la plus proche).
 */
export function pickAutofill(
  entries: readonly KdbxEntry[],
  pageUrl: string,
  lastUsedBySite?: LastUsedBySite,
): KdbxEntry | null {
  const matched = partitionEntries(entries, pageUrl).matched;
  if (matched.length === 0) return null;
  if (lastUsedBySite) {
    const preferred = matched.find((e) => {
      const last = lastUsedBySite[e.url];
      return !!last && !!last.username && last.username === e.username;
    });
    if (preferred) return preferred;
  }
  return matched[0];
}

/**
 * Ordonne les entrées correspondant à la page : la plus récemment utilisée
 * pour ce site d'abord, les autres dans l'ordre du coffre (tri stable).
 *
 * Sans historique, l'ordre du coffre est conservé tel quel.
 */
export function orderMatched(
  matched: readonly KdbxEntry[],
  lastUsedBySite?: LastUsedBySite,
): KdbxEntry[] {
  if (!lastUsedBySite) return [...matched];
  // Score : (1) l'entrée dont l'identifiant est le dernier utilisé sur son
  // site (un site peut avoir plusieurs comptes), (2) la plus récente des
  // utilisations, (3) l'ordre du coffre (tri stable).
  const score = (e: KdbxEntry): [number, number] => {
    const last = lastUsedBySite[e.url];
    const isLast = last && last.username === e.username ? 1 : 0;
    return [isLast, last?.at ?? 0];
  };
  return [...matched].sort((a, b) => {
    const sa = score(a);
    const sb = score(b);
    return sb[0] - sa[0] || sb[1] - sa[1];
  });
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
