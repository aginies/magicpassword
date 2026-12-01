import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf_io.dart' as io;

import 'package:magicpassword_server/server.dart';

/// Point d'entrée du serveur de synchronisation MagicPassword.
///
/// Variables d'environnement :
/// - `PORT`       : port d'écoute (défaut 8888).
/// - `DB_PATH`    : chemin de la base SQLite (défaut `magicpassword_server.db`).
/// - `STALE_DAYS` : purger les comptes inactifs depuis plus de N jours
///                  (défaut 360 ; `0` désactive la purge).
///
/// En production, placer derrière un reverse proxy TLS (le serveur n'écoute
/// que du HTTP en clair ; le chiffrement du canal est assuré par TLS).
Future<void> main(List<String> args) async {
  final port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8888;
  final dbPath = Platform.environment['DB_PATH'] ?? 'magicpassword_server.db';
  final staleDays = int.tryParse(Platform.environment['STALE_DAYS'] ?? '') ?? 360;

  final db = Db.open(dbPath);

  // Purge des comptes orphelins (inactifs depuis plus de [staleDays] jours),
  // au démarrage puis une fois par jour. Un compte est « actif » s'il a été
  // utilisé (login / pull / push) récemment ; sinon il est considéré orphelin
  // (app désinstallée, données locales effacées, …) et supprimé.
  if (staleDays > 0) {
    void purge() {
      final threshold = DateTime.now().millisecondsSinceEpoch -
          staleDays * 24 * 60 * 60 * 1000;
      final purged = db.purgeStaleUsers(threshold);
      if (purged > 0) {
        stdout.writeln(
            'Nettoyage : $purged compte(s) inactif(s) depuis > $staleDays j supprimé(s).');
      }
    }

    purge();
    Timer.periodic(const Duration(days: 1), (_) => purge());
  }

  final server = SyncServer(db);

  final s = await io.serve(server.handler, '0.0.0.0', port);
  stdout.writeln(
      'MagicPassword sync server → http://${s.address.host}:${s.port} (db: $dbPath)');
  stdout.writeln('Le canal doit être TLS en production (reverse proxy).');
}
