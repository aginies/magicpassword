import 'dart:io';
import 'dart:typed_data';

import 'package:magicpassword_server/server.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

/// Migrations de schéma versionnées (`PRAGMA user_version`).
///
/// Chaque démarrage ne rejoue que les étapes dont la version dépasse celle
/// stampée dans la base ; une étape qui lève laisse la version inchangée et
/// sera rejouée au prochain démarrage.
void main() {
  late Directory dir;
  late String dbPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mp_migration_');
    dbPath = '${dir.path}/server.db';
  });

  tearDown(() => dir.deleteSync(recursive: true));

  int userVersion() {
    final db = sqlite.sqlite3.open(dbPath);
    try {
      return (db.select('PRAGMA user_version').first.values.first as int?) ?? 0;
    } finally {
      db.dispose();
    }
  }

  test('une base neuve est stampée à la version courante', () {
    final db = Db.open(dbPath);
    db.close();
    expect(userVersion(), Db.schemaVersion);
  });

  test('les tables et colonnes du schéma courant existent', () {
    final db = Db.open(dbPath);
    addTearDown(db.close);
    final sqliteDb = sqlite.sqlite3.open(dbPath);
    addTearDown(sqliteDb.dispose);
    final tables = sqliteDb
        .select("SELECT name FROM sqlite_master WHERE type = 'table'")
        .map((r) => r['name'] as String)
        .toSet();
    expect(
      tables,
      containsAll([
        'users',
        'sessions',
        'vaults',
        'vault_history',
        'groups',
        'group_members',
        'group_vaults',
        'group_member_keys',
      ]),
    );
    // Colonnes ajoutées par les migrations historiques, toujours présentes.
    final userCols = sqliteDb
        .select('PRAGMA table_info(users)')
        .map((r) => r['name'] as String)
        .toSet();
    expect(userCols, contains('last_access_at'));
    final sessionCols = sqliteDb
        .select('PRAGMA table_info(sessions)')
        .map((r) => r['name'] as String)
        .toSet();
    expect(sessionCols, containsAll(['token_hash', 'label']));
  });

  test('une base déjà à jour n\'est pas re-migrée (redémarrage idempotent)', () {
    final db1 = Db.open(dbPath);
    final userId = db1.createUser('a@b.com',
        Uint8List.fromList(List.filled(32, 7)),
        Uint8List.fromList(List.filled(16, 3)),
        1000);
    db1.close();

    // Second démarrage sur le même fichier : les migrations déjà appliquées
    // (user_version == schemaVersion) ne sont pas rejouées, les données sont
    // intactes.
    final db2 = Db.open(dbPath);
    addTearDown(db2.close);
    expect(db2.userByEmail('a@b.com'), isNotNull);
    expect(db2.userByEmail('a@b.com')!.$1, userId);
    expect(userVersion(), Db.schemaVersion);
  });

  test('une base antérieure à user_version migre entièrement', () {
    // Base « legacy » : user_version = 0, mais déjà au schéma courant (comme
    // les bases déployées avant l'introduction du versionnement). Toutes les
    // étapes sont rejouées ; elles doivent être idempotentes.
    final db0 = Db.open(dbPath);
    db0.close();
    final raw = sqlite.sqlite3.open(dbPath);
    raw.execute('PRAGMA user_version = 0');
    raw.dispose();

    final db = Db.open(dbPath);
    addTearDown(db.close);
    expect(userVersion(), Db.schemaVersion,
        reason: 'les étapes rejouées stampent la version courante');
  });
}