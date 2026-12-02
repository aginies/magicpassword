import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Accès SQLite du serveur : tables `users`, `sessions`, `vaults`.
///
/// Le serveur ne stocke que du chiffré (E2E) : le blob `vaults.blob` est le
/// coffre déjà encapsulé PQC côté client. Aucune donnée en clair (ni mot de
/// passe maître, ni clé de déchiffrement, ni contenu).
class Db {
  Db._(this._db);

  final sqlite.Database _db;

  /// Ouvre (et initialise) la base au chemin [path].
  ///
  /// Utiliser `:memory:` pour les tests.
  factory Db.open(String path) {
    final db = path == ':memory:'
        ? sqlite.sqlite3.openInMemory()
        : sqlite.sqlite3.open(path);
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('PRAGMA foreign_keys = ON;');
    final d = Db._(db);
    d._migrate();
    return d;
  }

  void _migrate() {
    _db.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        email TEXT NOT NULL UNIQUE,
        password_hash BLOB NOT NULL,
        salt BLOB NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');
    // Ajoute `last_access_at` si absent (migration des bases existantes), et
    // rétro-remplit avec `created_at` (sinon les comptes existants seraient
    // purgés au premier démarrage).
    final cols = _db
        .select('PRAGMA table_info(users)')
        .map((r) => r['name'] as String)
        .toSet();
    if (!cols.contains('last_access_at')) {
      _db.execute(
          'ALTER TABLE users ADD COLUMN last_access_at INTEGER NOT NULL DEFAULT 0');
      _db.execute(
          'UPDATE users SET last_access_at = created_at WHERE last_access_at = 0');
    }
    _db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        token TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS vaults (
        user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        blob BLOB NOT NULL,
        version INTEGER NOT NULL,
        timestamp INTEGER NOT NULL,
        checksum TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
  }

  // --- users -------------------------------------------------------------

  /// Crée un utilisateur et renvoie son id. Lève si l'email existe déjà.
  int createUser(String email, Uint8List passwordHash, Uint8List salt, int nowMs) {
    final rs = _db.select(
      'INSERT INTO users (email, password_hash, salt, created_at, last_access_at) '
      'VALUES (?, ?, ?, ?, ?) RETURNING id',
      [email, passwordHash, salt, nowMs, nowMs],
    );
    return rs.first['id'] as int;
  }

  /// Renvoie `(id, passwordHash, salt)` de l'utilisateur [email], ou `null`.
  (int, Uint8List, Uint8List)? userByEmail(String email) {
    final rs = _db.select(
      'SELECT id, password_hash, salt FROM users WHERE email = ?',
      [email],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (row['id'] as int, row['password_hash'] as Uint8List, row['salt'] as Uint8List);
  }

  /// Renvoie `(id, passwordHash, salt)` de l'utilisateur [userId], ou `null`.
  /// Sert au changement de mot de passe (vérification du mot de passe courant
  /// puis remplacement du hash + sel).
  (int, Uint8List, Uint8List)? userById(int userId) {
    final rs = _db.select(
      'SELECT id, password_hash, salt FROM users WHERE id = ?',
      [userId],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (row['id'] as int, row['password_hash'] as Uint8List, row['salt'] as Uint8List);
  }

  /// Renvoie tous les utilisateurs (id, email, création, dernier accès,
  /// présence d'un coffre + version/date du dernier push), triés du plus
  /// récent au plus ancien accès.
  /// Utilisé par l'outil d'administration manuelle ([bin/admin.dart]).
  List<({
    int id,
    String email,
    int createdAt,
    int lastAccessAt,
    bool hasVault,
    int vaultVersion,
    int vaultUpdatedAt,
  })> listUsers() {
    final rs = _db.select(
      'SELECT u.id, u.email, u.created_at, u.last_access_at, '
      'CASE WHEN v.user_id IS NOT NULL THEN 1 ELSE 0 END AS has_vault, '
      'COALESCE(v.version, 0) AS vault_version, '
      'COALESCE(v.updated_at, 0) AS vault_updated_at '
      'FROM users u LEFT JOIN vaults v ON v.user_id = u.id '
      'ORDER BY u.last_access_at DESC',
    );
    return rs
        .map((row) => (
              id: row['id'] as int,
              email: row['email'] as String,
              createdAt: row['created_at'] as int,
              lastAccessAt: row['last_access_at'] as int,
              hasVault: (row['has_vault'] as int) == 1,
              vaultVersion: row['vault_version'] as int,
              vaultUpdatedAt: row['vault_updated_at'] as int,
            ))
        .toList();
  }

  /// Renvoie l'email de l'utilisateur [userId], ou `null` s'il n'existe pas.
  /// Sert au journal d'audit du serveur (qui a poussé/tiré quoi, quand).
  String? emailForUserId(int userId) {
    final rs = _db.select('SELECT email FROM users WHERE id = ?', [userId]);
    if (rs.isEmpty) return null;
    return rs.first['email'] as String;
  }

  /// Supprime l'utilisateur (et, par cascade, sa session et son coffre).
  void deleteUser(int userId) => _db.execute('DELETE FROM users WHERE id = ?', [userId]);

  /// Met à jour `last_access_at` de l'utilisateur [userId] (suivi d'activité,
  /// pour la purge des comptes orphelins).
  void touchUser(int userId, int nowMs) {
    _db.execute('UPDATE users SET last_access_at = ? WHERE id = ?', [nowMs, userId]);
  }

  /// Met à jour le mot de passe (hash + sel) de l'utilisateur [userId].
  /// Utilisé par le changement de mot de passe (`POST /api/password`) : le sel
  /// est régénéré et le hash recalculé par l'appelant (voir [Auth.hashPassword]).
  void updateUserPassword(int userId, Uint8List passwordHash, Uint8List salt) {
    _db.execute(
      'UPDATE users SET password_hash = ?, salt = ? WHERE id = ?',
      [passwordHash, salt, userId],
    );
  }

  /// Supprime les utilisateurs dont `last_access_at` est antérieur à
  /// [thresholdMs] (comptes orphelins / inactifs). Renvoie le nombre supprimé.
  int purgeStaleUsers(int thresholdMs) {
    _db.execute('DELETE FROM users WHERE last_access_at < ?', [thresholdMs]);
    return _db.select('SELECT changes()').first.values.first as int;
  }

  // --- sessions ----------------------------------------------------------

  /// Nombre maximal de sessions simultanées par utilisateur : au-delà, les
  /// plus anciennes sont supprimées à la création d'une nouvelle session
  /// (un compte compromis ne peut pas accumuler des sessions indéfiniment).
  static const int maxSessionsPerUser = 5;

  void createSession(String token, int userId, int nowMs, int expiresAtMs) {
    // Purge des sessions expirées à la création d'une nouvelle session (login /
    // register) plutôt qu'à chaque requête authentifiée, qui est un chemin de
    // lecture : on évite ainsi une écriture (DELETE) sur chaque GET/PUT /vault.
    _db.execute('DELETE FROM sessions WHERE expires_at <= ?', [nowMs]);
    _db.execute(
      'INSERT INTO sessions (token, user_id, created_at, expires_at) VALUES (?, ?, ?, ?)',
      [token, userId, nowMs, expiresAtMs],
    );
    // Ne garde que les [maxSessionsPerUser] sessions les plus récentes de
    // l'utilisateur (la courante n'est jamais supprimée).
    _db.execute('''
      DELETE FROM sessions
      WHERE user_id = ?
        AND token <> ?
        AND rowid IN (
          SELECT rowid FROM sessions
          WHERE user_id = ?
          ORDER BY created_at DESC, token DESC
          LIMIT -1 OFFSET ?
        )
    ''', [userId, token, userId, maxSessionsPerUser]);
  }

  /// Renvoie l'id utilisateur du [token] s'il est valide (non expiré), sinon
  /// `null`. Lecture seule : les sessions expirées sont purgées à la création
  /// (voir [createSession]), pas ici.
  int? userIdForToken(String token) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rs =
        _db.select('SELECT user_id FROM sessions WHERE token = ? AND expires_at > ?', [token, now]);
    if (rs.isEmpty) return null;
    return rs.first['user_id'] as int;
  }

  /// Supprime toutes les sessions de l'utilisateur [userId] sauf [keepToken].
  /// Utilisé après un changement de mot de passe : les autres appareils sont
  /// déconnectés, l'appareil à l'origine du changement reste connecté.
  void deleteSessionsExcept(int userId, String keepToken) {
    _db.execute(
      'DELETE FROM sessions WHERE user_id = ? AND token <> ?',
      [userId, keepToken],
    );
  }

  // --- vaults ------------------------------------------------------------

  /// Renvoie le coffre stocké `(blob, version, timestamp, checksum)` ou `null`.
  (Uint8List, int, int, String)? getVault(int userId) {
    final rs = _db.select(
      'SELECT blob, version, timestamp, checksum FROM vaults WHERE user_id = ?',
      [userId],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (row['blob'] as Uint8List, row['version'] as int, row['timestamp'] as int,
        row['checksum'] as String);
  }

  /// Stocke le coffre si [timestamp] >= le timestamp déjà stocké
  /// (« la plus récente gagne »).
  ///
  /// Renvoie `true` si le blob a été stocké, `false` si le coffre déjà présent
  /// est plus récent (le client doit alors faire un pull). L'opération est
  /// atomique (upsert conditionnel).
  bool putVault(int userId, Uint8List blob, int version, int timestamp, String checksum,
      int nowMs) {
    _db.execute('''
      INSERT INTO vaults (user_id, blob, version, timestamp, checksum, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(user_id) DO UPDATE SET
        blob = excluded.blob,
        version = excluded.version,
        timestamp = excluded.timestamp,
        checksum = excluded.checksum,
        updated_at = excluded.updated_at
      WHERE vaults.timestamp <= excluded.timestamp
    ''', [userId, blob, version, timestamp, checksum, nowMs]);
    final changes = _db.select('SELECT changes()').first.values.first as int;
    return changes > 0;
  }

  /// Ferme la base.
  void close() => _db.dispose();
}
