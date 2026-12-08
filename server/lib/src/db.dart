import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Accès SQLite du serveur : tables `users`, `sessions`, `vaults` et les
/// tables des groupes de partage (`groups`, `group_members`, `group_vaults`).
///
/// Le serveur ne stocke que du chiffré (E2E) : le blob `vaults.blob` est le
/// coffre déjà encapsulé PQC côté client. Aucune donnée en clair (ni mot de
/// passe maître, ni clé de déchiffrement, ni contenu).
/// Table de stockage d'un coffre chiffré et sa colonne de clé.
///
/// **Liste blanche interne** : table et colonne sont interpolées dans le SQL
/// des helpers de stockage partagés (voir `Db._vaultMeta` et cousins), d'où
/// une énumération plutôt qu'une chaîne libre — jamais une valeur venue du
/// client.
enum _VaultStore {
  /// Coffre personnel : une ligne par utilisateur.
  personal('vaults', 'user_id'),

  /// Coffre d'un groupe de partage : une ligne par groupe.
  group('group_vaults', 'group_id');

  const _VaultStore(this.table, this.keyColumn);
  final String table;
  final String keyColumn;
}

class Db {
  Db._(this._db, this.historyBytesQuota);

  final sqlite.Database _db;

  /// Somme maximale des blobs d'historique par utilisateur (voir
  /// [maxVaultHistoryBytesPerUser]). Paramétrable pour les tests.
  final int historyBytesQuota;

  /// Ouvre (et initialise) la base au chemin [path].
  ///
  /// Utiliser `:memory:` pour les tests. [historyBytesQuota] surcharge le
  /// quota binaire d'historique par utilisateur (tests uniquement).
  factory Db.open(String path, {int? historyBytesQuota}) {
    final db = path == ':memory:'
        ? sqlite.sqlite3.openInMemory()
        : sqlite.sqlite3.open(path);
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('PRAGMA foreign_keys = ON;');
    // `NORMAL` en WAL : le fichier WAL n'est synchronisé qu'aux points de
    // contrôle, donc une écriture ne coûte plus un fsync par transaction (le
    // coût dominant d'une requête `PUT`). La durabilité reste acquise contre un
    // crash du processus ou de l'application ; seule une coupure d'alimentation
    // peut perdre les dernières transactions — acceptable pour un miroir de
    // coffres, dont la source de vérité est l'appareil du client (et dont le
    // client renvoie l'état complet à la version suivante).
    db.execute('PRAGMA synchronous = NORMAL;');
    // Deux requêtes concurrentes (deux isolates, un `VACUUM` de maintenance) ne
    // doivent pas échouer immédiatement sur `SQLITE_BUSY`.
    db.execute('PRAGMA busy_timeout = 5000;');
    final d = Db._(db, historyBytesQuota ?? maxVaultHistoryBytesPerUser);
    d._migrate();
    return d;
  }

  /// Version du schéma décrivante l'état **courant** de la base.
  ///
  /// Toute migration ajoutée doit incrémenter cette constante.
  static const int schemaVersion = 6;

  /// Version de schéma stockée dans la base (`PRAGMA user_version`).
  int _userVersion() {
    final rs = _db.select('PRAGMA user_version');
    return (rs.first.values.first as int?) ?? 0;
  }

  void _setUserVersion(int version) =>
      _db.execute('PRAGMA user_version = $version');

  /// Applique les migrations **ordonnées** dont la version dépasse la version
  /// stockée dans la base, puis stampede chaque étape atteinte.
  ///
  /// Les bases créées avant ce système portent `user_version = 0` : toutes les
  /// étapes s'appliquent alors, chacune étant idempotente (`IF NOT EXISTS`,
  /// garde de colonne) — même résultat qu'aujourd'hui, mais dans un ordre
  /// explicite et versionné. Une étape qui lève laisse la version inchangée :
  /// elle sera rejouée au prochain démarrage.
  ///
  /// Pour ajouter un changement de schéma : ajouter une entrée à la fin de la
  /// liste et incrémenter [schemaVersion].
  void _migrate() {
    final migrations = <(int version, void Function() apply)>[
      (1, _createUsersTable),
      (2, _addUserLastAccessAt),
      (3, _hashSessionTokens),
      (4, _ensureSessionsTable),
      (5, _createVaultAndGroupTables),
      (6, _createVaultLockTable),
    ];
    var version = _userVersion();
    for (final (stepVersion, apply) in migrations) {
      if (stepVersion <= version) continue;
      apply();
      _setUserVersion(stepVersion);
      version = stepVersion;
    }
  }

  void _createUsersTable() => _db.execute('''
      CREATE TABLE IF NOT EXISTS users (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        email TEXT NOT NULL UNIQUE,
        password_hash BLOB NOT NULL,
        salt BLOB NOT NULL,
        created_at INTEGER NOT NULL
      );
    ''');

  /// Ajoute `last_access_at` si absent (migration des bases existantes), et
  /// rétro-remplit avec `created_at` (sinon les comptes existants seraient
  /// purgés au premier démarrage).
  void _addUserLastAccessAt() {
    final cols = _columnNames('users');
    if (cols.contains('last_access_at')) return;
    _db.execute(
        'ALTER TABLE users ADD COLUMN last_access_at INTEGER NOT NULL DEFAULT 0');
    _db.execute(
        'UPDATE users SET last_access_at = created_at WHERE last_access_at = 0');
  }

  // --- sessions ---------------------------------------------------------
  // Seule l'empreinte SHA-256 du jeton est stockée (colonnes `token_hash`) :
  // une fuite de la base (sauvegarde, dump de maintenance, disque volé) ne
  // fournit donc aucune session utilisable. Un simple SHA-256 suffit : le
  // jeton est un aléa de 256 bits (aucune entropie à deviner), contrairement à
  // un mot de passe.

  /// Convertit une table `sessions` historique (colonne `token`, jeton en
  /// clair) vers le schéma `token_hash`, si besoin.
  void _hashSessionTokens() {
    if (_columnNames('sessions').contains('token')) {
      _migratePlaintextSessions();
    }
  }

  /// Crée la table `sessions` au schéma courant si elle n'existe pas, et
  /// ajoute `label` si absent (nom d'appareil fourni par le client, affiché
  /// par « Vos appareils »).
  void _ensureSessionsTable() {
    _createSessionsTable();
    if (!_columnNames('sessions').contains('label')) {
      _db.execute(
          "ALTER TABLE sessions ADD COLUMN label TEXT NOT NULL DEFAULT ''");
    }
  }

  /// Noms des colonnes d'une table (garde des migrations).
  Set<String> _columnNames(String table) => _db
      .select('PRAGMA table_info($table)')
      .map((r) => r['name'] as String)
      .toSet();

  /// Coffres (personnel, groupes) et tables de support.
  void _createVaultAndGroupTables() {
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
    // --- historique des versions du coffre --------------------------------
    // Table **append-only** : chaque push distinct ajoute une ligne (le blob
    // complet, déjà chiffré E2E). Sert à « Restaurer une version » :
    // l'utilisateur peut revenir en arrière après une suppression accidentelle
    // ou une corruption. Bornée à [maxVaultHistoryPerUser] versions par
    // utilisateur (les plus anciennes sont purgées à chaque ajout).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS vault_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        blob BLOB NOT NULL,
        version INTEGER NOT NULL,
        timestamp INTEGER NOT NULL,
        checksum TEXT NOT NULL,
        saved_at INTEGER NOT NULL
      );
    ''');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_vault_history_user ON vault_history(user_id, id);');
    // --- groupes de partage (plan « partage v2 », coffre KDBX partagé) -----
    //
    // Un groupe **est** un coffre : mêmes colonnes que `vaults`, mêmes
    // invariants (version/timestamp/checksum), donc même API et même gestion
    // de conflit. Le nom de table `groups` n'est pas un mot-clé réservé en
    // SQLite (GROUPS est un keyword de trame de fenêtre, utilisable comme
    // identifiant).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS groups (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL,
        key_version INTEGER NOT NULL DEFAULT 1,
        created_by INTEGER REFERENCES users(id) ON DELETE SET NULL,
        created_at INTEGER NOT NULL,
        last_activity_at INTEGER NOT NULL
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS group_members (
        group_id INTEGER NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        role TEXT NOT NULL,
        added_at INTEGER NOT NULL,
        PRIMARY KEY (group_id, user_id)
      );
    ''');
    _db.execute('''
      CREATE TABLE IF NOT EXISTS group_vaults (
        group_id INTEGER PRIMARY KEY REFERENCES groups(id) ON DELETE CASCADE,
        blob BLOB NOT NULL,
        version INTEGER NOT NULL,
        timestamp INTEGER NOT NULL,
        checksum TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
    ''');
    _db.execute(
        'CREATE INDEX IF NOT EXISTS idx_members_user ON group_members(user_id)');
    // --- clés de groupe scellées par membre --------------------------------
    //
    // Un membre dépose ici une copie de `K_g` **scellée par ses soins** (clé
    // dérivée de son coffre personnel — `GroupKeySeal` dans `core`) : ses
    // autres appareils la retrouvent sans rescanner le QR du propriétaire.
    //
    // Le blob est opaque pour le serveur (ni clair, ni déchiffrable), mais il
    // reste **par membre** et non par groupe : chaque appareil d'un même
    // compte scelle avec sa propre clé de coffre. Une ligne par
    // (groupe, utilisateur), avec la `key_version` courante — après une
    // rotation, les sceaux sont périmés et supprimés ([removeGroupMember]).
    _db.execute('''
      CREATE TABLE IF NOT EXISTS group_member_keys (
        group_id INTEGER NOT NULL REFERENCES groups(id) ON DELETE CASCADE,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        key_version INTEGER NOT NULL,
        sealed_key BLOB NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (group_id, user_id)
      );
    ''');
  }

  void _createSessionsTable() => _db.execute('''
      CREATE TABLE IF NOT EXISTS sessions (
        token_hash TEXT PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        label TEXT NOT NULL DEFAULT ''
      );
    ''');

  /// Table du **verrou de push** du coffre personnel : « l'appareil X va
  /// pousser ». Une ligne par utilisateur (le coffre n'a qu'un seul écrivant à
  /// la fois), identifiée par le rowid de la session porteuse du jeton.
  ///
  /// Pas de clé étrangère vers `sessions` : SQLite ne référence que la clé
  /// primaire (`token_hash`), pas le rowid exposé aux clients. Les verrous
  /// orphelins (session révoquée) sont purgés à l'acquisition et expirent
  /// quand même via `expires_at` (TTL).
  void _createVaultLockTable() => _db.execute('''
      CREATE TABLE IF NOT EXISTS vault_lock (
        user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
        session_id INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );
    ''');

  /// Convertit une table `sessions` historique (colonnes `token`, jeton en
  /// clair) vers le schéma `token_hash`.
  ///
  /// Les sessions vivantes sont conservées (l'utilisateur reste connecté) : le
  /// jeton en clair n'étant plus nécessaire pour les retrouver, il est remplacé
  /// par son empreinte, puis la table d'origine est supprimée.
  void _migratePlaintextSessions() {
    _tx(() {
      _db.execute('ALTER TABLE sessions RENAME TO sessions_plaintext');
      _createSessionsTable();
      for (final row in _db.select('SELECT token, user_id, created_at, expires_at '
          'FROM sessions_plaintext')) {
        _db.execute(
          'INSERT OR REPLACE INTO sessions (token_hash, user_id, created_at, '
          'expires_at) VALUES (?, ?, ?, ?)',
          [
            hashToken(row['token'] as String),
            row['user_id'],
            row['created_at'],
            row['expires_at'],
          ],
        );
      }
      _db.execute('DROP TABLE sessions_plaintext');
    });
  }

  /// Empreinte stockée en base à la place d'un jeton de session :
  /// `sha256(token)` en hexadécimal.
  ///
  /// Le jeton lui-même n'est **jamais** écrit sur disque : seule cette valeur
  /// y figure, et elle ne permet pas de reconstituer le jeton (256 bits
  /// aléatoires, sans structure à deviner).
  static String hashToken(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  /// Exécute [body] dans une transaction (rollback si elle lève).
  void _tx(void Function() body) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      body();
      _db.execute('COMMIT');
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Nombre de lignes touchées par la **dernière** instruction de la connexion.
  ///
  /// À appeler immédiatement après le `DELETE`/`UPDATE` dont on veut le compte :
  /// `changes()` ne survit pas à l'instruction suivante. C'est pourquoi c'est un
  /// appel isolé et non une valeur relue plus loin.
  int _changed() => _db.select('SELECT changes()').first.values.first as int;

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

  /// Supprime l'utilisateur (et, par cascade, sa session, son coffre et ses
  /// appartenances aux groupes). Un groupe qui n'a plus aucun membre est
  /// supprimé dans la foulée (avec son blob) : un groupe orphelin n'aurait plus
  /// personne pour le reprendre.
  void deleteUser(int userId) => _tx(() {
        _db.execute('DELETE FROM users WHERE id = ?', [userId]);
        purgeEmptyGroups();
      });

  /// Granularité du suivi d'activité (1 h) : voir [touchUser].
  static const int activityGranularityMs = 3600 * 1000;

  /// Met à jour `last_access_at` de l'utilisateur [userId] (suivi d'activité,
  /// pour la purge des comptes orphelins), au plus une fois par
  /// [activityGranularityMs].
  ///
  /// Appelé à **chaque** requête authentifiée : sans ce garde-fou, lire ses
  /// entrées déclenchait une transaction SQLite par appel, pour une information
  /// dont la purge n'a besoin qu'à l'heure près. Le `WHERE` porte la condition :
  /// aucune lecture préalable, et rien n'est écrit quand la valeur est déjà
  /// fraîche.
  void touchUser(int userId, int nowMs) {
    _db.execute(
      'UPDATE users SET last_access_at = ? WHERE id = ? AND last_access_at < ?',
      [nowMs, userId, nowMs - activityGranularityMs],
    );
  }

  /// Force `last_access_at` de [userId] (maintenance).
  ///
  /// Échappe au garde-fou de [touchUser] : sert à vieillir un compte sciemment
  /// (outil de maintenance, tests de purge). Le suivi d'activité ordinaire ne
  /// doit pas passer par ici.
  void setLastAccessAt(int userId, int ms) {
    _db.execute('UPDATE users SET last_access_at = ? WHERE id = ?', [ms, userId]);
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
  /// Supprime les lignes dont [column] est antérieur à [thresholdMs], et
  /// renvoie le nombre supprimé. [table] et [column] viennent de litteraux
  /// internes (jamais d'une requête cliente).
  int _purgeOlderThan(String table, String column, int thresholdMs) {
    _db.execute('DELETE FROM $table WHERE $column < ?', [thresholdMs]);
    return _changed();
  }

  int purgeStaleUsers(int thresholdMs) {
    late int purged;
    _tx(() {
      purged = _purgeOlderThan('users', 'last_access_at', thresholdMs);
      // Les appartenances sont parties en cascade : les groupes devenus vides
      // suivent (sinon leur blob resterait orphelin, sans aucun ayant droit).
      purgeEmptyGroups();
    });
    return purged;
  }

  // --- sessions ----------------------------------------------------------

  /// Nombre maximal de sessions simultanées par utilisateur : au-delà, les
  /// plus anciennes sont supprimées à la création d'une nouvelle session
  /// (un compte compromis ne peut pas accumuler des sessions indéfiniment).
  static const int maxSessionsPerUser = 5;

  /// Crée une session pour [token]. [label] est le nom d'appareil fourni par
  /// le client (facultatif, plafonné côté serveur) : il alimente l'écran
  /// « Vos appareils » (`GET /api/sessions`).
  void createSession(
    String token,
    int userId,
    int nowMs,
    int expiresAtMs, {
    String label = '',
  }) {
    final tokenHash = hashToken(token);
    // Purge des sessions expirées à la création d'une nouvelle session (login /
    // register) plutôt qu'à chaque requête authentifiée, qui est un chemin de
    // lecture : on évite ainsi une écriture (DELETE) sur chaque GET/PUT /vault.
    // Une session purgée peut tenir un verrou de push : on libère son verrou
    // ici, sinon un rowid réattribué hériterait du verrou (même garde que
    // [deleteSessionById] — `vault_lock` n'a pas de clé étrangère vers
    // `sessions`).
    final purgedRowIds = _db
        .select('SELECT rowid FROM sessions WHERE expires_at <= ?', [nowMs])
        .map((r) => r['rowid'] as int)
        .toList();
    _db.execute('DELETE FROM sessions WHERE expires_at <= ?', [nowMs]);
    for (final rowId in purgedRowIds) {
      releaseVaultLock(rowId);
    }
    _db.execute(
      'INSERT INTO sessions (token_hash, user_id, created_at, expires_at, '
      'label) VALUES (?, ?, ?, ?, ?)',
      [tokenHash, userId, nowMs, expiresAtMs, label],
    );
    // Ne garde que les [maxSessionsPerUser] sessions les plus récentes de
    // l'utilisateur (la courante n'est jamais supprimée). La session évincée
    // peut tenir un verrou de push : on le libère (voir plus haut).
    final evictedRowIds = _db
        .select('''
          SELECT rowid FROM sessions
          WHERE user_id = ?
            AND token_hash <> ?
            AND rowid IN (
              SELECT rowid FROM sessions
              WHERE user_id = ?
              ORDER BY created_at DESC, token_hash DESC
              LIMIT -1 OFFSET ?
            )
        ''', [userId, tokenHash, userId, maxSessionsPerUser])
        .map((r) => r['rowid'] as int)
        .toList();
    if (evictedRowIds.isNotEmpty) {
      _db.execute('DELETE FROM sessions WHERE rowid IN '
          '(${evictedRowIds.join(',')})');
      for (final rowId in evictedRowIds) {
        releaseVaultLock(rowId);
      }
    }
  }

  /// Renvoie l'id utilisateur du [token] s'il est valide (non expiré), sinon
  /// `null`. Lecture seule : les sessions expirées sont purgées à la création
  /// (voir [createSession]), pas ici.
  int? userIdForToken(String token) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final rs = _db.select(
        'SELECT user_id FROM sessions WHERE token_hash = ? AND expires_at > ?',
        [hashToken(token), now]);
    if (rs.isEmpty) return null;
    return rs.first['user_id'] as int;
  }

  /// Supprime toutes les sessions de l'utilisateur [userId] sauf [keepToken].
  /// Utilisé après un changement de mot de passe : les autres appareils sont
  /// déconnectés, l'appareil à l'origine du changement reste connecté.
  void deleteSessionsExcept(int userId, String keepToken) {
    final rowIds = _db
        .select(
          'SELECT rowid FROM sessions WHERE user_id = ? AND token_hash <> ?',
          [userId, hashToken(keepToken)],
        )
        .map((r) => r['rowid'] as int)
        .toList();
    _db.execute(
      'DELETE FROM sessions WHERE user_id = ? AND token_hash <> ?',
      [userId, hashToken(keepToken)],
    );
    for (final rowId in rowIds) {
      releaseVaultLockFor(userId, rowId);
    }
  }

  /// Supprime la session portée par [token] (déconnexion explicite).
  ///
  /// Sans effet si le jeton est inconnu ou déjà expiré : la déconnexion est
  /// idempotente, un client peut la rejouer après une coupure réseau.
  void deleteSession(String token) {
    final rowId = sessionRowIdForToken(token);
    _db.execute(
      'DELETE FROM sessions WHERE token_hash = ?',
      [hashToken(token)],
    );
    // Libère un éventuel verrou de push tenu par cette session (voir
    // [deleteSessionById] : rowid réattribué, appareil révoqué).
    if (rowId != null) releaseVaultLock(rowId);
  }

  /// Sessions de l'utilisateur [userId], de la plus récente à la plus ancienne
  /// (`id` = rowid, à passer à [deleteSessionById]). Sert à
  /// `GET /api/sessions` (« Vos appareils »).
  List<({int id, String label, int createdAt, int expiresAt})> sessionsForUser(
    int userId,
  ) {
    final rs = _db.select(
      'SELECT rowid AS id, label, created_at, expires_at FROM sessions '
      'WHERE user_id = ? ORDER BY created_at DESC, rowid DESC',
      [userId],
    );
    return rs
        .map((row) => (
              id: row['id'] as int,
              label: (row['label'] as String?) ?? '',
              createdAt: row['created_at'] as int,
              expiresAt: row['expires_at'] as int,
            ))
        .toList();
  }

  /// Rowid de la session portée par [token], ou `null` : permet de marquer la
  /// session appelante (« current ») dans `GET /api/sessions` sans exposer les
  /// empreintes de jetons.
  int? sessionRowIdForToken(String token) {
    final rs = _db.select(
      'SELECT rowid AS id FROM sessions WHERE token_hash = ?',
      [hashToken(token)],
    );
    if (rs.isEmpty) return null;
    return rs.first['id'] as int;
  }

  /// Supprime la session [rowId] **si elle appartient à [userId]** (révocation
  /// depuis « Vos appareils »). Renvoie `true` si une session a été supprimée.
  /// Le `user_id` dans le `WHERE` interdit de révoker la session d'un autre
  /// compte en devinant un rowid.
  bool deleteSessionById(int userId, int rowId) {
    _db.execute(
      'DELETE FROM sessions WHERE rowid = ? AND user_id = ?',
      [rowId, userId],
    );
    final deleted = _changed() > 0;
    // Le verrou de push tenu par cette session est libéré : sinon un
    // rowid réattribué plus tard hériterait du verrou, et un appareil
    // révoqué pourrait retenir le coffre jusqu'à l'expiration du TTL.
    if (deleted) releaseVaultLockFor(userId, rowId);
    return deleted;
  }

  /// Renomme la session `rowId` du compte `userId` (label déjà tronqué à 64
  /// caractères par l'appelant). Le `WHERE user_id` garantit
  /// qu'on ne renomme que ses propres sessions ; renvoie `false` si le
  /// rowid est inconnu (ou appartient à un autre compte) — même réponse
  /// 404 que la révocation, pas d'oracle.
  bool renameSession(int userId, int rowId, String label) {
    _db.execute(
      'UPDATE sessions SET label = ? WHERE rowid = ? AND user_id = ?',
      [label, rowId, userId],
    );
    return _changed() > 0;
  }

  // --- verrou de push --------------------------------------------------------
  //
  // Protocole « lock → pull → push → unlock » : avant de pousser le coffre, un
  // appareil acquiert un verrou (60 s) ; pendant ce temps, tout autre appareil
  // (et tout client ancien qui pousse sans connaître le protocole) se voit
  // répondre 423 sur `PUT /api/vault`. Le push du détenteur **libère
  // automatiquement** le verrou : une transaction logique finie par un PUT.
  //
  // Un verrou mort (client crashé, réseau coupé) expire par lui-même : pas de
  // heartbeat, pas de libération forcée manuelle.

  /// Résultat de [acquireVaultLock].
  ///
  /// - `acquired` : le verrou est (ré)attribué à la session appelante ;
  ///   [expiresAt] est sa date d'expiration (ms epoch).
  /// - sinon : un autre appareil détient encore le verrou — [lockedBy] est son
  ///   label (« Vos appareils », `''` si la session a disparu entre-temps) et
  ///   [expiresAt] l'expiration du verrou étranger (le client sait alors quand
  ///   réessayer).
  ({bool acquired, String lockedBy, int expiresAt}) acquireVaultLock(
    int userId,
    int sessionId,
    int nowMs,
    int ttlMs,
  ) {
    late ({bool acquired, String lockedBy, int expiresAt}) result;
    _tx(() {
      // Un verrou expiré (ou porté par une session déjà révoquée) est
      // écarté avant toute lecture : l'acquisition est ensuite atomique.
      _db.execute(
        'DELETE FROM vault_lock WHERE user_id = ? AND expires_at <= ?',
        [userId, nowMs],
      );
      final existing = _db.select(
        'SELECT session_id FROM vault_lock WHERE user_id = ?',
        [userId],
      );
      if (existing.isNotEmpty && existing.first['session_id'] != sessionId) {
        final info = vaultLockInfo(userId, nowMs)!;
        result = (acquired: false, lockedBy: info.lockedBy, expiresAt: info.expiresAt);
        return;
      }
      final expiresAt = nowMs + ttlMs;
      _db.execute(
        'INSERT INTO vault_lock (user_id, session_id, expires_at) '
        'VALUES (?, ?, ?) '
        'ON CONFLICT(user_id) DO UPDATE SET '
        '  session_id = excluded.session_id, '
        '  expires_at = excluded.expires_at',
        [userId, sessionId, expiresAt],
      );
      result = (acquired: true, lockedBy: '', expiresAt: expiresAt);
    });
    return result;
  }

  /// État du verrou de push non expiré de [userId] : session porteuse (rowid),
  /// son label (`''` si la session n'existe plus) et expiration. `null` s'il n'y
  /// a pas de verrou (ou s'il est expiré — la lecture seule n'efface pas, la
  /// purge a lieu à l'acquisition).
  ({int sessionId, String lockedBy, int expiresAt})? vaultLockInfo(
    int userId,
    int nowMs,
  ) {
    final rs = _db.select(
      'SELECT l.session_id, l.expires_at, COALESCE(s.label, \'\') AS label '
      'FROM vault_lock l '
      // Le rowid de session peut être réattribué à un compte différent
      // (`sessions` n'a pas d'AUTOINCREMENT) : la jointure est bornée au
      // compte du verrou — un label étranger ne peut jamais fuiter ici.
      'LEFT JOIN sessions s ON s.rowid = l.session_id '
      '  AND s.user_id = l.user_id '
      'WHERE l.user_id = ? AND l.expires_at > ?',
      [userId, nowMs],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (
      sessionId: row['session_id'] as int,
      lockedBy: (row['label'] as String?) ?? '',
      expiresAt: row['expires_at'] as int,
    );
  }

  /// Libère le verrou de push **de la session [sessionId]** uniquement.
  /// Renvoie `true` si un verrou a été supprimé (idempotent : `false` si
  /// aucune session ne le tenait — la déconnexion peut toujours appeler).
  bool releaseVaultLock(int sessionId) {
    _db.execute('DELETE FROM vault_lock WHERE session_id = ?', [sessionId]);
    return _changed() > 0;
  }

  /// Libère le verrou de push du coffre [userId] **si** c'est bien la session
  /// [sessionId] qui le tient. Utilisé en fin de push : la libération est
  /// conditionnée à la détention pour qu'un appareil ne puisse pas relâcher le
  /// verrou d'un autre (il n'aurait pas pu l'acquérir, mais la garde coûte
  /// rien et rend l'invariant explicite).
  bool releaseVaultLockFor(int userId, int sessionId) {
    _db.execute(
      'DELETE FROM vault_lock WHERE user_id = ? AND session_id = ?',
      [userId, sessionId],
    );
    return _changed() > 0;
  }

  // --- vaults ------------------------------------------------------------

  // --- coffres : stockage partagé ------------------------------------------
  //
  // Le coffre personnel (`vaults`, clé `user_id`) et le coffre d'un groupe
  // (`group_vaults`, clé `group_id`) ont **les mêmes colonnes et les mêmes
  // invariants** : même SELECT de méta, même lecture, même upsert
  // « last write wins » horodaté par le serveur. Le code vit donc une fois,
  // paramétré par [_VaultStore] — une **liste blanche interne** : nom de table
  // et colonne de clé sont interpolés dans le SQL, d'où l'enum (jamais une
  // valeur venue du client).

  /// État d'un coffre stocké **sans le blob** (`null` s'il n'y en a pas).
  ({int version, int timestamp, String checksum, int size})? _vaultMeta(
      _VaultStore store, int key) {
    final rs = _db.select(
      'SELECT version, timestamp, checksum, length(blob) AS size '
      'FROM ${store.table} WHERE ${store.keyColumn} = ?',
      [key],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (
      version: row['version'] as int,
      timestamp: row['timestamp'] as int,
      checksum: row['checksum'] as String,
      size: (row['size'] as int?) ?? 0,
    );
  }

  /// Upsert « last write wins » horodaté par le serveur : le timestamp est
  /// monotone (`max(now, stocké + 1)`) même si l'horloge du serveur recule.
  void _upsertVault(_VaultStore store, int key, Uint8List blob, int version,
      String checksum, int nowMs) {
    _db.execute('''
      INSERT INTO ${store.table} (${store.keyColumn}, blob, version, timestamp, checksum, updated_at)
      VALUES (?, ?, ?, ?, ?, ?)
      ON CONFLICT(${store.keyColumn}) DO UPDATE SET
        blob = excluded.blob,
        version = excluded.version,
        timestamp = MAX(excluded.timestamp, ${store.table}.timestamp + 1),
        checksum = excluded.checksum,
        updated_at = excluded.updated_at
    ''', [key, blob, version, nowMs, checksum, nowMs]);
  }

  /// État du coffre stocké **sans le blob** (`null` s'il n'y en a pas).
  ///
  /// Sert à `GET /api/vault/meta` : le client compare [timestamp] au sien et
  /// ne télécharge l'enveloppe que si le serveur est plus récent. `size` est la
  /// taille réelle du blob, sans le lire en mémoire (`length()` côté SQLite).
  ({int version, int timestamp, String checksum, int size})? vaultMeta(
    int userId,
  ) =>
      _vaultMeta(_VaultStore.personal, userId);

  /// Renvoie le blob d'un coffre `(blob, version, timestamp, checksum)` ou `null`.
  (Uint8List, int, int, String)? _getVaultBlob(_VaultStore store, int key) {
    final rs = _db.select(
      'SELECT blob, version, timestamp, checksum FROM ${store.table} '
      'WHERE ${store.keyColumn} = ?',
      [key],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (row['blob'] as Uint8List, row['version'] as int, row['timestamp'] as int,
        row['checksum'] as String);
  }

  /// Renvoie le coffre stocké `(blob, version, timestamp, checksum)` ou `null`.
  (Uint8List, int, int, String)? getVault(int userId) =>
      _getVaultBlob(_VaultStore.personal, userId);

  /// Stocke le coffre et renvoie le timestamp **assigné par le serveur**.
  ///
  /// L'horloge du client n'est pas fiable : un appareil dont l'horloge est en
  /// retard sur le timestamp déjà stocké (posé par un autre appareil à l'heure
  /// juste) se voyait rejeter son push (409), et l'app supprimait alors le
  /// changement en silence — une suppression faite sur un téléphone en retard
  /// n'atteignait jamais le serveur, alors que la même opération depuis un
  /// poste à l'heure juste fonctionnait. Le serveur assigne donc lui-même le
  /// timestamp : son propre horodatage, et monotone même si son horloge est
  /// reculée (`max(now, stocké + 1)`). L'upsert est inconditionnel : le
  /// dernier push reçu gagne (« last write wins », ordonné par le serveur).
  int putVault(int userId, Uint8List blob, int version, String checksum, int nowMs) {
    _tx(() {
      _upsertVault(_VaultStore.personal, userId, blob, version, checksum, nowMs);
      _appendVaultHistory(userId, blob, version, checksum, nowMs);
    });
    return vaultMeta(userId)!.timestamp;
  }

  /// Nombre maximal de versions conservées par utilisateur dans
  /// `vault_history` : au-delà, les plus anciennes sont purgées à chaque ajout.
  /// 20 versions couvrent des mois d'éditions quotidiennes tout en bornant le
  /// disque (un blob de 300 Ko × 20 ≈ 6 Mo par compte).
  static const int maxVaultHistoryPerUser = 20;

  /// Quota binaire de l'historique par utilisateur : la **somme** des blobs ne
  /// doit pas le dépasser — au-delà, les plus anciennes versions sont purgées à
  /// chaque ajout, en complément du plafond en nombre
  /// [maxVaultHistoryPerUser]. Sans ce garde-fou, 20 blobs au plafond du body
  /// (24 Mo chacun) représentent ≈ 480 Mo par compte ; avec l'inscription
  /// ouverte, le disque du serveur serait remplissable par n'importe qui.
  static const int maxVaultHistoryBytesPerUser = 200 * 1024 * 1024;

  /// Ajoute le blob venant d'être poussé à l'historique (append-only) et purge
  /// les versions au-delà de [maxVaultHistoryPerUser].
  ///
  /// Pas d'ajout si le checksum est identique à celui de la dernière version
  /// stockée : le client déjù déduplique ses push, mais deux appareils peuvent
  /// pousser le même blob — inutile d'empiler des doublons.
  ///
  /// Appeelé **dans** la transaction de [putVault] (l'historique ne doit jamais
  /// désynchroniser du coffre courant).
  void _appendVaultHistory(
    int userId,
    Uint8List blob,
    int version,
    String checksum,
    int nowMs,
  ) {
    final last = _db.select(
      'SELECT checksum FROM vault_history WHERE user_id = ? '
      'ORDER BY id DESC LIMIT 1',
      [userId],
    );
    if (last.isNotEmpty && last.first['checksum'] == checksum) return;
    final ts = vaultMeta(userId)!.timestamp;
    _db.execute(
      'INSERT INTO vault_history (user_id, blob, version, timestamp, '
      'checksum, saved_at) VALUES (?, ?, ?, ?, ?, ?)',
      [userId, blob, version, ts, checksum, nowMs],
    );
    _db.execute(
      'DELETE FROM vault_history WHERE user_id = ? AND id NOT IN '
      '(SELECT id FROM vault_history WHERE user_id = ? '
      'ORDER BY id DESC LIMIT ?)',
      [userId, userId, maxVaultHistoryPerUser],
    );
    _purgeHistoryOverQuota(userId);
  }

  /// Purge les plus anciennes versions tant que la somme des blobs dépasse
  /// [historyBytesQuota] — en conservant **toujours** la plus récente : un
  /// blob unique plus gros que le quota viderait sinon l'historique d'un coup.
  ///
  /// Le plafond en nombre ([maxVaultHistoryPerUser]) borne le disque au cas
  /// typique ; celui-ci borne le cas hostile (gros blobs poussés en boucle).
  /// Boucle en Dart plutôt qu'en SQL : le total courant conditionne chaque
  /// suppression, et en pratique il s'agit d'un à deux tours au plus par push.
  void _purgeHistoryOverQuota(int userId) {
    while (true) {
      final row = _db
          .select(
            'SELECT COALESCE(SUM(LENGTH(blob)), 0) AS total, COUNT(*) AS n '
            'FROM vault_history WHERE user_id = ?',
            [userId],
          )
          .first;
      final total = row['total'] as int;
      final count = row['n'] as int;
      if (total <= historyBytesQuota || count <= 1) return;
      _db.execute(
        'DELETE FROM vault_history WHERE user_id = ? '
        'AND id = (SELECT MIN(id) FROM vault_history WHERE user_id = ?)',
        [userId, userId],
      );
    }
  }

  /// Versions stockées pour [userId], de la plus récente à la plus ancienne,
  /// **sans le blob** (`GET /api/vault/history`).
  List<({int id, int version, int timestamp, String checksum, int size})>
      vaultHistory(int userId) {
    final rs = _db.select(
      'SELECT id, version, timestamp, checksum, length(blob) AS size '
      'FROM vault_history WHERE user_id = ? ORDER BY id DESC',
      [userId],
    );
    return rs
        .map((row) => (
              id: row['id'] as int,
              version: row['version'] as int,
              timestamp: row['timestamp'] as int,
              checksum: row['checksum'] as String,
              size: (row['size'] as int?) ?? 0,
            ))
        .toList();
  }

  /// Blob d'une version précise de l'historique de [userId], ou `null`.
  ///
  /// Le `user_id` fait partie du `WHERE` : un id d'un autre compte est
  /// inaccessible (pas d'oracle, pas de fuite croisée).
  ({Uint8List blob, int version, int timestamp, String checksum})?
      getVaultHistoryEntry(int userId, int historyId) {
    final rs = _db.select(
      'SELECT blob, version, timestamp, checksum FROM vault_history '
      'WHERE id = ? AND user_id = ?',
      [historyId, userId],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (
      blob: row['blob'] as Uint8List,
      version: row['version'] as int,
      timestamp: row['timestamp'] as int,
      checksum: row['checksum'] as String,
    );
  }

  /// Restaure une version de l'historique comme coffre courant : renvoie les
  /// métriques du nouveau courant (`version`, `timestamp`, `checksum`), ou
  /// `null` si [historyId] n'est pas une version de [userId].
  ///
  /// Le timestamp est **réassigné par le serveur** (monotone, même règle que
  /// [putVault]) : les autres appareils voient ainsi un serveur « plus récent »
  /// et tirent la version restaurée au prochain sync — sans cela, un appareil
  /// dont le local est plus récent que la version restaurée la repousserait
  /// et annulerait la restauration.
  ({int version, int timestamp, String checksum})? restoreVaultFromHistory(
    int userId,
    int historyId,
    int nowMs,
  ) {
    final entry = getVaultHistoryEntry(userId, historyId);
    if (entry == null) return null;
    _tx(() {
      _upsertVault(
          _VaultStore.personal, userId, entry.blob, entry.version, entry.checksum, nowMs);
    });
    final meta = vaultMeta(userId)!;
    return (
      version: meta.version,
      timestamp: meta.timestamp,
      checksum: meta.checksum,
    );
  }

  // --- groupes de partage ------------------------------------------------

  /// Crée un groupe nommé [name] et y inscrit [ownerId] comme `owner`.
  /// Renvoie l'id du groupe. Transactionnel : un groupe sans propriétaire
  /// n'existe jamais, même si l'insertion du membre échoue.
  int createGroup(String name, int ownerId, int nowMs) {
    late int groupId;
    _tx(() {
      final rs = _db.select(
        'INSERT INTO groups (name, key_version, created_by, created_at, '
        'last_activity_at) VALUES (?, 1, ?, ?, ?) RETURNING id',
        [name, ownerId, nowMs, nowMs],
      );
      groupId = rs.first['id'] as int;
      _db.execute(
        'INSERT INTO group_members (group_id, user_id, role, added_at) '
        'VALUES (?, ?, ?, ?)',
        [groupId, ownerId, 'owner', nowMs],
      );
    });
    return groupId;
  }

  /// Groupes dont [userId] est membre, du plus récemment actif au plus ancien.
  List<({int id, String name, int keyVersion, String role})> groupsForUser(
      int userId) {
    final rs = _db.select(
      'SELECT g.id, g.name, g.key_version, m.role FROM groups g '
      'JOIN group_members m ON m.group_id = g.id '
      'WHERE m.user_id = ? ORDER BY g.last_activity_at DESC, g.id DESC',
      [userId],
    );
    return rs
        .map((row) => (
              id: row['id'] as int,
              name: row['name'] as String,
              keyVersion: row['key_version'] as int,
              role: row['role'] as String,
            ))
        .toList();
  }

  /// Métadonnées d'un groupe, ou `null` s'il n'existe pas.
  ({int id, String name, int keyVersion, int createdBy})? groupById(
      int groupId) {
    final rs = _db.select(
      'SELECT id, name, key_version, created_by FROM groups WHERE id = ?',
      [groupId],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (
      id: row['id'] as int,
      name: row['name'] as String,
      keyVersion: row['key_version'] as int,
      createdBy: (row['created_by'] as int?) ?? 0,
    );
  }

  /// Rôle (`owner` / `member`) de [userId] dans [groupId], ou `null` s'il n'en
  /// est pas membre (ou si le groupe n'existe pas).
  String? memberRole(int groupId, int userId) {
    final rs = _db.select(
      'SELECT role FROM group_members WHERE group_id = ? AND user_id = ?',
      [groupId, userId],
    );
    if (rs.isEmpty) return null;
    return rs.first['role'] as String;
  }

  /// Membres du groupe (`userId`, `email`, `role`), triés par email.
  List<({int userId, String email, String role})> groupMembers(int groupId) {
    final rs = _db.select(
      'SELECT m.user_id, u.email, m.role FROM group_members m '
      'JOIN users u ON u.id = m.user_id WHERE m.group_id = ? '
      'ORDER BY u.email',
      [groupId],
    );
    return rs
        .map((row) => (
              userId: row['user_id'] as int,
              email: row['email'] as String,
              role: row['role'] as String,
            ))
        .toList();
  }

  /// Inscrit [userId] dans [groupId] avec [role]. Idempotent : un membre déjà
  /// présent n'est ni dupliqué ni changé (le premier inscrit reste `owner`).
  void addGroupMember(int groupId, int userId, String role, int nowMs) {
    _db.execute(
      'INSERT OR IGNORE INTO group_members (group_id, user_id, role, added_at) '
      'VALUES (?, ?, ?, ?)',
      [groupId, userId, role, nowMs],
    );
    _touchGroup(groupId, nowMs);
  }

  /// Retire [userId] du groupe et **incrémente `key_version`** : la clé de
  /// groupe (K_g) doit être changée par le propriétaire, sinon le partant en
  /// garderait une copie utilisable du blob.
  ///
  /// Si plus aucun membre ne reste, le groupe et son blob sont supprimés.
  /// Renvoie `true` si l'appartenance existait.
  bool removeGroupMember(int groupId, int userId, int nowMs) {
    var removed = false;
    _tx(() {
      _db.execute(
        'DELETE FROM group_members WHERE group_id = ? AND user_id = ?',
        [groupId, userId],
      );
      removed = _changed() > 0;
      if (!removed) return;
      _db.execute(
        'UPDATE groups SET key_version = key_version + 1, last_activity_at = ? '
        'WHERE id = ?',
        [nowMs, groupId],
      );
      // La clé a tourné : tous les sceaux déposés par les membres décrivent
      // l'ancienne `K_g`. Les garder ferait croire à un appareil qu'il a la
      // bonne clé (il descellerait une clé périmée, puis échouerait à ouvrir
      // le blob) — ils sont purgés, et chaque membre redéposera le sien une
      // fois la nouvelle clé reçue.
      _db.execute('DELETE FROM group_member_keys WHERE group_id = ?',
          [groupId]);
      // Un groupe sans membre n'a plus d'ayant droit : il disparaît (cascade
      // sur les appartenances et le blob).
      _db.execute('DELETE FROM groups WHERE id = ? AND NOT EXISTS '
          '(SELECT 1 FROM group_members WHERE group_id = groups.id)', [groupId]);
    });
    return removed;
  }

  /// Dépose (ou remplace) le sceau de clé de [userId] pour [groupId].
  ///
  /// [keyVersion] est la version de clé du groupe au moment du dépôt : elle
  /// sert à invalider le sceau après une rotation (voir [getGroupMemberKey]).
  void putGroupMemberKey(int groupId, int userId, int keyVersion,
      Uint8List sealedKey, int nowMs) {
    _db.execute('''
      INSERT INTO group_member_keys
        (group_id, user_id, key_version, sealed_key, updated_at)
      VALUES (?, ?, ?, ?, ?)
      ON CONFLICT(group_id, user_id) DO UPDATE SET
        key_version = excluded.key_version,
        sealed_key = excluded.sealed_key,
        updated_at = excluded.updated_at
    ''', [groupId, userId, keyVersion, sealedKey, nowMs]);
  }

  /// Sceau de clé de [userId] pour [groupId], ou `null` s'il n'en a jamais
  /// déposé **ou** si la clé du groupe a tourné depuis (sceau périmé : le
  /// membre doit recevoir la nouvelle `K_g`).
  ({int keyVersion, Uint8List sealedKey, int updatedAt})? getGroupMemberKey(
      int groupId, int userId) {
    final rs = _db.select(
      'SELECT k.key_version, k.sealed_key, k.updated_at FROM group_member_keys k '
      'JOIN groups g ON g.id = k.group_id '
      'WHERE k.group_id = ? AND k.user_id = ? AND k.key_version = g.key_version',
      [groupId, userId],
    );
    if (rs.isEmpty) return null;
    final row = rs.first;
    return (
      keyVersion: row['key_version'] as int,
      sealedKey: row['sealed_key'] as Uint8List,
      updatedAt: row['updated_at'] as int,
    );
  }

  /// Nombre de membres du groupe [groupId] ayant déposé un sceau utilisable
  /// (même critère de fraîcheur que [getGroupMemberKey]).
  int countGroupMemberKeys(int groupId) {
    final rs = _db.select(
      'SELECT COUNT(*) AS n FROM group_member_keys k '
      'JOIN groups g ON g.id = k.group_id '
      'WHERE k.group_id = ? AND k.key_version = g.key_version',
      [groupId],
    );
    return (rs.first['n'] as int?) ?? 0;
  }

  /// Supprime le groupe (blob, appartenances et sceaux en cascade).
  void deleteGroup(int groupId) =>
      _db.execute('DELETE FROM groups WHERE id = ?', [groupId]);

  /// Supprime les groupes qui n'ont plus aucun membre. Renvoie le nombre
  /// supprimé. Appelé après la suppression d'un compte (cascade).
  int purgeEmptyGroups() {
    _db.execute('DELETE FROM groups WHERE NOT EXISTS '
        '(SELECT 1 FROM group_members WHERE group_id = groups.id)');
    return _changed();
  }

  /// Purge les groupes dont la dernière activité est antérieure à
  /// [thresholdMs] (même politique que les comptes : `--stale-days`).
  /// Renvoie le nombre de groupes supprimés.
  int purgeStaleGroups(int thresholdMs) =>
      _purgeOlderThan('groups', 'last_activity_at', thresholdMs);

  void _touchGroup(int groupId, int nowMs) {
    _db.execute('UPDATE groups SET last_activity_at = ? WHERE id = ?',
        [nowMs, groupId]);
  }

  /// Change le rôle d'un membre (`owner` / `member`). Sert à la promotion
  /// automatique quand le dernier `owner` quitte un groupe encore habité.
  void setGroupMemberRole(int groupId, int userId, String role) {
    _db.execute(
      'UPDATE group_members SET role = ? WHERE group_id = ? AND user_id = ?',
      [role, groupId, userId],
    );
  }

  /// Blob du groupe « `(blob, version, timestamp, checksum)` » ou `null`.
  ({int version, int timestamp, String checksum, int size})? groupVaultMeta(
    int groupId,
  ) =>
      _vaultMeta(_VaultStore.group, groupId);

  /// Blob du groupe `(blob, version, timestamp, checksum)` ou `null`.
  (Uint8List, int, int, String)? getGroupVault(int groupId) =>
      _getVaultBlob(_VaultStore.group, groupId);

  /// Stocke le blob du groupe et renvoie le timestamp **assigné par le
  /// serveur** (même règle que [putVault] : horloge serveur, monotone —
  /// l'horloge des membres n'est pas fiable).
  int putGroupVault(int groupId, Uint8List blob, int version, String checksum,
      int nowMs) {
    _upsertVault(_VaultStore.group, groupId, blob, version, checksum, nowMs);
    _touchGroup(groupId, nowMs);
    return groupVaultMeta(groupId)!.timestamp;
  }

  /// Ferme la base.
  void close() => _db.dispose();
}
