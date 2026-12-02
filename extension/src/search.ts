/**
 * Recherche d'entrées, partagée par le popup et par le panneau « Choisir une
 * entrée » du content script (`src/content.ts`).
 *
 * Règles :
 * - insensible à la casse **et aux accents** : « cafe » trouve « Café » ;
 * - recherche « ET » sur des termes séparés par des espaces : « git ali »
 *   trouve « GitHub / alice » (chaque terme doit apparaître quelque part) ;
 * - champs cherchés : titre, identifiant, URL, tags, chemin de groupe — jamais
 *   le mot de passe ni les notes (on ne veut pas qu'une requête devine un
 *   secret, ni l'exhiber en surlignage).
 */

import type { KdbxEntry } from './kdbx/parser.js';

/** Minuscules sans diacritiques, pour comparer « eco» et « Éco ». */
function normalize(value: string): string {
  return value
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase();
}

/** Texte d'une entrée dans lequel la recherche regarde. */
function haystack(entry: KdbxEntry): string {
  return normalize(
    `${entry.title} ${entry.username} ${entry.url} ${entry.tags} ${entry.groupPath}`,
  );
}

/**
 * Filtre `entries` sur `query`. Une requête vide (ou blanche) renvoie la liste
 * telle quelle : le panneau garde son ordre « entrées du site d'abord ».
 */
export function filterEntries<T extends KdbxEntry>(entries: T[], query: string): T[] {
  const terms = normalize(query).split(/\s+/).filter(Boolean);
  if (terms.length === 0) return entries;
  return entries.filter((entry) => {
    const text = haystack(entry);
    return terms.every((term) => text.includes(term));
  });
}
