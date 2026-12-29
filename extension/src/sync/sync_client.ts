/**
 * Client HTTP du serveur de synchronisation — login, pull, puis en mode en
 * ligne : verrou de push, push, déverrouillage (`lock → pull → push →
 * unlock`).
 *
 * Portage TypeScript de `app/lib/sync/sync_client.dart` (mêmes endpoints, même
 * contrat). Le serveur ne stocke que le blob chiffré E2E (enveloppe MPQ1) ; le
 * client détient le mot de passe maître pour le déchiffrer. Le push de
 * l'extension est immédiat et sous verrou (voir le plan
 * `plan/2026-12-08_extension-push.md`) ; le mode fichier local reste en
 * lecture seule — aucune de ces méthodes n'est appelé dans ce mode.
 *
 * Le `fetch` est injectable ([SyncClientOpts.fetch]) pour les tests : on ne
 * touche jamais au réseau réel dans la suite.
 */

import type { PushResult, VaultMeta } from './types.js';
import {
  SyncAuthError,
  SyncError,
  SyncLockedError,
  SyncNetworkError,
} from './types.js';

/** Timeout par requête (un serveur injoignable ne doit pas bloquer indéfiniment). */
const TIMEOUT_MS = 15_000;
/** Timeout court pour la sonde de joignabilité (indicateur rouge/vert). */
const PROBE_TIMEOUT_MS = 3_000;

const JSON_HEADERS = {
  'content-type': 'application/json',
  accept: 'application/json',
} as const;

export interface SyncClientOpts {
  /** `fetch` à utiliser (défaut : le `fetch` global du service worker). */
  fetch?: (url: string, init?: RequestInit) => Promise<Response>;
}

/**
 * Client REST du serveur de synchronisation.
 *
 * N'orchestre rien : il parle à l'API (`login` / `pull` / `lock` / `push` /
 * `unlock`). La gestion du jeton (stockage en `storage.session`) et du
 * déchiffrement vivent dans `background.ts`.
 */
export class SyncClient {
  private readonly serverUrl: string;
  private readonly doFetch: (url: string, init?: RequestInit) => Promise<Response>;

  constructor(serverUrl: string, opts: SyncClientOpts = {}) {
    this.serverUrl = normalize(serverUrl);
    this.doFetch = opts.fetch ?? ((url, init) => fetch(url, init));
  }
  /** Se connecte et renvoie le jeton de session. Lève [SyncAuthError] (401/403). */
  async login(email: string, password: string): Promise<string> {
    const res = await this.request('POST', 'api/login', { email, password }, undefined);
    return res.token as string;
  }

  /**
   * Récupère le coffre stocké, ou `null` s'il n'y en a pas (404).
   * Lève [SyncAuthError] si le jeton est invalide.
   */
  async pull(token: string): Promise<VaultMeta | null> {
    const { status, text } = await this.raw('GET', 'api/vault', undefined, token);
    if (status === 404) return null;
    this.requireOk(status, text);
    return JSON.parse(text) as VaultMeta;
  }

  /**
   * Acquiert le verrou de push (protocole `lock → pull → push → unlock`).
   *
   * Renvoie la date d'expiration (ms epoch) du verrou acquis. Lève
   * [SyncLockedError] (423) si un autre appareil le tient non expiré :
   * [SyncLockedError.lockedBy] est alors son label de session.
   */
  async lock(token: string): Promise<number> {
    const { status, text } = await this.raw('POST', 'api/vault/lock', undefined, token);
    if (status === 423) throw lockedErrorFrom(text);
    this.requireOk(status, text);
    return (JSON.parse(text) as { expires_at: number }).expires_at;
  }

  /**
   * Libère le verrou de push de la session appelante. Idempotent côté
   * serveur : appelable même si le push l'a déjà libéré, ou si le verrou a
   * déjà expiré.
   */
  async unlock(token: string): Promise<void> {
    const { status, text } = await this.raw('DELETE', 'api/vault/lock', undefined, token);
    if (status === 401) return; // jeton perdu : le TTL libérera
    this.requireOk(status, text);
  }

  /**
   * Pousse le blob chiffré (base64) sous le verrou de la session appelante —
   * le serveur le **libère automatiquement** en cas de succès.
   *
   * [version] doit être `version+1` par rapport à la dernière version connue
   * du serveur (celle du pull qui précède le push) — le serveur ne fait que
   * la journaliser (historique), sans rejeter une version plus ancienne.
   *
   * Lève [SyncLockedError] (423) si un autre appareil détient un verrou non
   * expiré ; lève [SyncError] (400/413…) si le blob est refusé.
   */
  async push(
    token: string,
    blobB64: string,
    version: number,
    checksum: string,
  ): Promise<PushResult> {
    const { status, text } = await this.raw(
      'PUT',
      'api/vault',
      { blob: blobB64, version, checksum },
      token,
    );
    if (status === 423) throw lockedErrorFrom(text);
    this.requireOk(status, text);
    return JSON.parse(text) as PushResult;
  }

  /**
   * Révoque la session courante côté serveur (`DELETE /api/session`).
   *
   * Sans cet appel, une déconnexion ne ferait qu'oublier le jeton localement :
   * il resterait valable jusqu'à son expiration (24 h) pour qui en aurait une
   * copie. Un jeton déjà refusé (401) est tenu pour révoqué.
   */
  async logout(token: string): Promise<void> {
    const { status, text } = await this.raw('DELETE', 'api/session', undefined, token);
    if (status === 401) return;
    this.requireOk(status, text);
  }

  /**
   * Vérifie que le serveur est joignable, sans session.
   *
   * Toute réponse HTTP (même une 404) prouve que le serveur répond ; une
   * erreur réseau (refus, timeout, DNS) signifie qu'il est injoignable.
   */
  async isReachable(): Promise<boolean> {
    try {
      await this.doFetch(this.uri('api/login'), {
        method: 'GET',
        signal: AbortSignal.timeout(PROBE_TIMEOUT_MS),
      });
      return true;
    } catch {
      return false;
    }
  }

  // --- interne -----------------------------------------------------------

  private uri(path: string): string {
    return `${this.serverUrl}/${path}`;
  }

  private async request(
    method: string,
    path: string,
    body: unknown,
    token: string | undefined,
  ): Promise<Record<string, unknown>> {
    const { status, text } = await this.raw(method, path, body, token);
    this.requireOk(status, text);
    return JSON.parse(text) as Record<string, unknown>;
  }

  private async raw(
    method: string,
    path: string,
    body: unknown,
    token: string | undefined,
  ): Promise<{ status: number; text: string }> {
    let res: Response;
    let text: string;
    try {
      res = await this.doFetch(this.uri(path), {
        method,
        headers: token
          ? { authorization: `Bearer ${token}`, ...JSON_HEADERS }
          : { ...JSON_HEADERS },
        body: body === undefined ? undefined : JSON.stringify(body),
        signal: AbortSignal.timeout(TIMEOUT_MS),
      });
      // La lecture du corps peut échouer en cours de route (connexion coupée
      // après les en-têtes) : c'est une erreur RÉSEAU comme une autre — elle
      // doit passer par SyncNetworkError pour autoriser le repli hors-ligne.
      text = await res.text();
    } catch (e) {
      throw new SyncNetworkError(`réseau : ${(e as Error).message ?? e}`);
    }
    return { status: res.status, text };
  }

  private requireOk(status: number, body: string): void {
    if (status >= 200 && status < 300) return;
    let message = `HTTP ${status}`;
    try {
      message = (JSON.parse(body) as { error?: string }).error ?? message;
    } catch {
      /* corps non-JSON : on garde `HTTP <status>` */
    }
    if (status === 401 || status === 403) throw new SyncAuthError(message, status);
    throw new SyncError(message, status);
  }
}

/** Corps d'erreur 423 (`{error, locked_by, expires_at}`) → [SyncLockedError]. */
function lockedErrorFrom(text: string): SyncLockedError {
  let message = 'vault is locked by another device';
  let lockedBy = '';
  let expiresAt = 0;
  try {
    const j = JSON.parse(text) as {
      error?: string;
      locked_by?: string;
      expires_at?: number;
    };
    message = j.error ?? message;
    lockedBy = j.locked_by ?? '';
    expiresAt = j.expires_at ?? 0;
  } catch {
    /* corps non-JSON : message générique */
  }
  return new SyncLockedError(message, lockedBy, expiresAt);
}

/**
 * URL de serveur acceptable : **https obligatoire** — le mot de passe serveur
 * et le jeton Bearer transitent dans les requêtes ; en http ils seraient
 * lisibles sur le réseau. `http` n'est toléré que sur localhost (dev).
 */
export function isAllowedServerUrl(url: string): boolean {
  let u: URL;
  try {
    u = new URL(url.trim());
  } catch {
    return false;
  }
  if (u.protocol === 'https:') return true;
  return (
    u.protocol === 'http:' &&
    ['localhost', '127.0.0.1', '[::1]'].includes(u.hostname)
  );
}

/** Normalise l'URL du serveur (pas de `/` final) et refuse l'http distant. */
function normalize(url: string): string {
  if (!isAllowedServerUrl(url)) {
    throw new SyncError(
      'URL de serveur refusée : https:// requis (http:// toléré uniquement sur localhost)',
    );
  }
  return url.trim().replace(/\/+$/, '');
}
