/**
 * Types du client de synchronisation (portage TS de
 * `app/lib/sync/sync_client.dart`).
 *
 * Le serveur ne stocke que le blob chiffré E2E (enveloppe MPQ1) : le client
 * détient le mot de passe maître pour le déchiffrer. Lecture seule ici — pas
 * de push (l'extension n'écrit jamais au coffre).
 */

/**
 * Métadonnées d'un coffre synchronisé.
 *
 * `blob` est l'enveloppe MPQ1 **chiffrée** (base64 dans le JSON du serveur) —
 * le serveur ne voit jamais le clair.
 */
export interface VaultMeta {
  /** Enveloppe MPQ1 chiffrée, encodée en base64. */
  blob: string;
  version: number;
  /** Horodatage en millisecondes. */
  timestamp: number;
  /** SHA-256 hex du blob. */
  checksum: string;
}

/** Erreur de synchronisation (HTTP non 2xx, JSON illisible…). */
export class SyncError extends Error {
  constructor(message: string, readonly status?: number) {
    super(message);
    this.name = 'SyncError';
  }
}

/** 401/403 : identifiants ou jeton invalides. */
export class SyncAuthError extends SyncError {
  constructor(message: string, status?: number) {
    super(message, status);
    this.name = 'SyncAuthError';
  }
}

/** Erreur réseau (serveur injoignable, timeout, DNS…). */
export class SyncNetworkError extends SyncError {
  constructor(message: string) {
    super(message);
    this.name = 'SyncNetworkError';
  }
}
