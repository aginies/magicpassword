import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:magicpassword_server/server.dart';
import 'package:shelf/shelf.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

/// Jetons de session : ce qui est écrit sur disque.
///
/// La base peut fuiter (sauvegarde, dump de maintenance, disque volé) : elle ne
/// doit contenir que `sha256(jeton)`, jamais le jeton lui-même, et une base
/// créée par une version antérieure doit être migrée sans déconnecter personne.
void main() {
  late Directory dir;
  late String dbPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mp_sessions_');
    dbPath = '${dir.path}/server.db';
  });

  tearDown(() => dir.deleteSync(recursive: true));

  /// Lit directement le fichier SQLite (sans passer par [Db]).
  T raw<T>(T Function(sqlite.Database db) body) {
    final db = sqlite.sqlite3.open(dbPath);
    try {
      return body(db);
    } finally {
      db.dispose();
    }
  }

  List<String> columnsOf(sqlite.Database db) => db
      .select('PRAGMA table_info(sessions)')
      .map((r) => r['name'] as String)
      .toList();

  test('la base ne contient que l\'empreinte du jeton', () {
    final db = Db.open(dbPath);
    addTearDown(db.close);

    final userId = db.createUser('a@b.com', Uint8List.fromList([1, 2, 3]),
        Uint8List.fromList([4, 5, 6]), 1000);
    final token = 'A' * 43; // forme d'un jeton réel (32 octets en base64url)
    final now = DateTime.now().millisecondsSinceEpoch;
    db.createSession(token, userId, now, now + 3600 * 1000);

    expect(db.userIdForToken(token), userId, reason: 'le jeton reste utilisable');

    raw((sqlite) {
      expect(columnsOf(sqlite), isNot(contains('token')),
          reason: 'la colonne en clair ne doit plus exister');
      expect(columnsOf(sqlite), contains('token_hash'));

      final rows = sqlite.select('SELECT token_hash, user_id FROM sessions');
      expect(rows, hasLength(1));
      expect(rows.first['token_hash'], Db.hashToken(token));
      expect(rows.first['token_hash'], isNot(token));
      expect(rows.first['user_id'], userId);

      // Ni le jeton brut ni sa forme tronquée ne traînent ailleurs.
      final leaks = sqlite.select(
          'SELECT count(*) AS n FROM sessions WHERE token_hash LIKE ?', [token]);
      expect(leaks.first['n'], 0);
    });
  });

  test('une base avec jetons en clair est migrée, sessions conservées', () {
    // Base « ≤ 0.9.5 » : table `sessions` avec le jeton en clair.
    raw((sqlite) {
      sqlite.execute('PRAGMA foreign_keys = ON;');
      sqlite.execute('''
        CREATE TABLE users (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          email TEXT NOT NULL UNIQUE,
          password_hash BLOB NOT NULL,
          salt BLOB NOT NULL,
          created_at INTEGER NOT NULL,
          last_access_at INTEGER NOT NULL DEFAULT 0
        );
      ''');
      sqlite.execute('''
        CREATE TABLE sessions (
          token TEXT PRIMARY KEY,
          user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
          created_at INTEGER NOT NULL,
          expires_at INTEGER NOT NULL
        );
      ''');
      final now = DateTime.now().millisecondsSinceEpoch;
      sqlite.execute(
          'INSERT INTO users (email, password_hash, salt, created_at, '
          'last_access_at) VALUES (?, ?, ?, ?, ?)',
          ['old@b.com', [1], [2], now, now]);
      sqlite.execute(
          'INSERT INTO sessions (token, user_id, created_at, expires_at) '
          'VALUES (?, ?, ?, ?)',
          ['legacy-token-0123456789', 1, now, now + 3600 * 1000]);
    });

    final db = Db.open(dbPath);
    addTearDown(db.close);

    expect(db.userIdForToken('legacy-token-0123456789'), 1,
        reason: 'une session vivante survit à la migration');
    expect(db.userIdForToken('autre-jeton'), isNull);

    raw((sqlite) {
      expect(columnsOf(sqlite), contains('token_hash'));
      expect(columnsOf(sqlite), isNot(contains('token')));
      final rows = sqlite.select('SELECT token_hash FROM sessions');
      expect(rows, hasLength(1));
      expect(rows.first['token_hash'], Db.hashToken('legacy-token-0123456789'));
    });

    // La migration est idempotente (re-démarrage : nouvelle connexion au
    // même fichier, sans fermer la première).
    final again = Db.open(dbPath);
    addTearDown(again.close);
    expect(again.userIdForToken('legacy-token-0123456789'), 1);
  });

  test('un jeton inconnu ne donne aucune session', () {
    final db = Db.open(dbPath);
    addTearDown(db.close);
    expect(db.userIdForToken('jamais-emis'), isNull);
  });

  test('après changement de mot de passe, seule la session courante reste',
      () async {
    final db = Db.open(dbPath);
    addTearDown(db.close);
    final server = SyncServer(db);

    final response = await server.handler(Request(
      'POST',
      Uri.parse('http://localhost/api/register'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'email': 'a@b.com', 'password': 'secret123'}),
    ));
    final body =
        jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    expect(response.statusCode, 200, reason: body.toString());
    final first = body['token'] as String;
    final userId = db.userIdForToken(first)!;

    // Second appareil : une session de plus pour le même compte.
    const second = 'second-appareil-jeton';
    final now = DateTime.now().millisecondsSinceEpoch;
    db.createSession(second, userId, now, now + 3600 * 1000);
    expect(db.userIdForToken(first), isNotNull);
    expect(db.userIdForToken(second), isNotNull);

    db.deleteSessionsExcept(userId, second);
    expect(db.userIdForToken(second), isNotNull);
    expect(db.userIdForToken(first), isNull);
  });

  test('TTL de session par défaut : 4 jours', () async {
    final db = Db.open(dbPath);
    addTearDown(db.close);
    // Sans argument sessionTtl : le défaut du constructeur s'applique.
    final server = SyncServer(db);

    final response = await server.handler(Request(
      'POST',
      Uri.parse('http://localhost/api/register'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'email': 'a@b.com', 'password': 'secret123'}),
    ));
    final body =
        jsonDecode(await response.readAsString()) as Map<String, dynamic>;
    expect(response.statusCode, 200, reason: body.toString());
    final token = body['token'] as String;
    final userId = db.userIdForToken(token)!;

    final session = db.sessionsForUser(userId).single;
    expect(
      session.expiresAt - session.createdAt,
      const Duration(days: 4).inMilliseconds,
    );
  });
}
