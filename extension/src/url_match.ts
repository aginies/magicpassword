/**
 * Correspondance URL (entrée du coffre ↔ page courante).
 *
 * Logique pure, sans dépendance DOM : testable en Node (voir
 * `test/url_match.test.ts`).
 */

/** Parse une URL, en tolérant l'absence de protocole ("example.com"). */
export function parseUrl(u: string): URL | null {
  try {
    return new URL(u);
  } catch {
    try {
      return new URL(`https://${u}`);
    } catch {
      return null;
    }
  }
}

/**
 * Vrai si l'URL de l'entrée correspond à l'URL de la page courante.
 *
 * Règles :
 * - les hôtes doivent être identiques (insensible à la casse) ;
 * - une entrée `https` ne correspond jamais à une page en clair : remplir un
 *   mot de passe dans un formulaire `http` le ferait passer sur le réseau sans
 *   chiffrement (la réciproque est acceptée : entrée `http`, page `https` =
 *   site migré) ;
 * - si l'entrée porte un chemin (≠ "/"), le chemin de la page doit le
 *   commencer (préfixe) ;
 * - sinon, la correspondance d'hôte suffit.
 */
export function matchesUrl(entryUrl: string, pageUrl: string): boolean {
  if (!entryUrl) return false;
  const e = parseUrl(entryUrl);
  const p = parseUrl(pageUrl);
  if (!e || !p) return false;
  if (e.hostname !== p.hostname) return false;
  if (e.protocol === 'https:' && p.protocol !== 'https:') return false;
  if (e.pathname && e.pathname !== '/') {
    return p.pathname.startsWith(e.pathname);
  }
  return true;
}
