import 'dart:io';

import 'package:magicpassword_server/server.dart';

/// Outil d'administration MANUELLE du serveur de synchronisation.
///
/// Permet de lister les comptes stockés dans la base et de purger
/// manuellement les comptes orphelins (plus utilisés par aucune app).
///
/// Usage :
///   dart run bin/admin.dart list [--db PATH]
///   dart run bin/admin.dart purge --email `<email>` [--db PATH]   # un compte précis
///   dart run bin/admin.dart purge --stale `<N>` [--db PATH]       # inactifs depuis N jours
///   dart run bin/admin.dart purge --all [--db PATH]             # TOUS les comptes (danger)
///
/// `list` affiche aussi l'état du coffre synchronisé de chaque compte
/// (version, date du dernier push) — pratique pour vérifier d'un coup d'œil
/// si les appareils d'un utilisateur poussent bien leurs données.
///
/// `--db PATH` (ou la variable `DB_PATH`) indique la base à traiter
/// (défaut `magicpassword_server.db`, résolu depuis le répertoire courant).
///
/// Sans SDK Dart sur l'hôte, cet outil se compile en binaire autonome :
///   ./build.sh admin      # → server/bin/magicpassword-admin
/// Les sous-commandes et options sont identiques.
Future<void> main(List<String> args) async {
  // Parse les arguments : `--db PATH` est global, le reste est positionnel.
  String? dbPath;
  final positional = <String>[];
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--db') {
      if (i + 1 >= args.length) {
        stderr.writeln("Erreur : --db nécessite un chemin.");
        exit(1);
      }
      dbPath = args[++i];
    } else {
      positional.add(a);
    }
  }
  dbPath ??= Platform.environment['DB_PATH'] ?? 'magicpassword_server.db';

  final db = Db.open(dbPath);
  try {
    if (positional.isEmpty || positional.first == 'list') {
      _list(db);
      return;
    }
    if (positional.first == 'purge') {
      String? email;
      int? staleDays;
      var all = false;
      var force = false;
      for (var i = 1; i < positional.length; i++) {
        final a = positional[i];
        if (a == '--email') {
          if (i + 1 >= positional.length) {
            stderr.writeln('Erreur : --email nécessite une valeur.');
            exit(1);
          }
          email = positional[++i];
        } else if (a == '--stale') {
          if (i + 1 >= positional.length) {
            stderr.writeln('Erreur : --stale nécessite un nombre de jours.');
            exit(1);
          }
          staleDays = int.tryParse(positional[++i]);
          if (staleDays == null) {
            stderr.writeln('Erreur : --stale doit être un entier.');
            exit(1);
          }
        } else if (a == '--all') {
          all = true;
        } else if (a == '--yes' || a == '--force' || a == '-y') {
          force = true;
        } else {
          stderr.writeln('Option inconnue : $a');
          _usage();
          exit(1);
        }
      }
      if (all) {
        _purgeAll(db, force: force);
      } else if (email != null) {
        _purgeEmail(db, email);
      } else if (staleDays != null) {
        _purgeStale(db, staleDays);
      } else {
        stderr.writeln('Erreur : purge nécessite --email, --stale ou --all.');
        _usage();
        exit(1);
      }
      return;
    }
    _usage();
    exit(1);
  } finally {
    db.close();
  }
}

void _list(Db db) {
  final users = db.listUsers();
  if (users.isEmpty) {
    stdout.writeln('Aucun compte dans la base.');
    return;
  }
  stdout.writeln('${users.length} compte(s) :');
  stdout.writeln(
      '  ID  E-mail              Créé le         Dernier accès   Coffre  Version  Dernier push');
  for (final u in users) {
    stdout.writeln(
        '  ${_pad(u.id.toString(), 3)} ${_pad(u.email, 19)} ${_date(u.createdAt)}  ${_date(u.lastAccessAt)}   '
        '${u.hasVault ? 'oui' : 'non '}     '
        '${u.hasVault ? 'v${u.vaultVersion}'.padLeft(4) : '   -'}    '
        '${u.hasVault ? _dateTime(u.vaultUpdatedAt) : '     -'}');
  }
  stdout.writeln(
      '\nPour purger :  dart run bin/admin.dart purge --email <e-mail>');
  stdout.writeln(
      '              (binaire compilé : magicpassword-admin purge --email <e-mail>)');
}

void _purgeEmail(Db db, String email) {
  final user = db.userByEmail(email);
  if (user == null) {
    stderr.writeln('Compte introuvable : $email');
    exit(1);
  }
  db.deleteUser(user.$1);
  stdout.writeln('Compte supprimé : $email (session + coffre).');
}

void _purgeStale(Db db, int staleDays) {
  final threshold =
      DateTime.now().millisecondsSinceEpoch - staleDays * 24 * 60 * 60 * 1000;
  final purged = db.purgeStaleUsers(threshold);
  stdout.writeln(
      '$purged compte(s) inactif(s) depuis plus de $staleDays j supprimé(s).');
  // Même politique pour les groupes de partage (ceux vidés par la purge des
  // comptes sont déjà partis dans `purgeStaleUsers`).
  final purgedGroups = db.purgeStaleGroups(threshold);
  stdout.writeln(
      '$purgedGroups groupe(s) inactif(s) depuis plus de $staleDays j supprimé(s).');
}

void _purgeAll(Db db, {bool force = false}) {
  final users = db.listUsers();
  if (users.isEmpty) {
    stdout.writeln('Aucun compte dans la base.');
    return;
  }
  if (!force) {
    stdout.write(
        "⚠️  Supprimer DÉFINITIVEMENT les ${users.length} compte(s) et tous leurs coffres ? Tapez 'OUI' pour confirmer : ");
    final line = stdin.readLineSync();
    if (line != 'OUI') {
      stderr.writeln('Opération annulée.');
      return;
    }
  }
  for (final u in users) {
    db.deleteUser(u.id);
  }
  stdout.writeln('${users.length} compte(s) supprimé(s).');
}

void _usage() {
  stderr.writeln('''
Usage :
  dart run bin/admin.dart list [--db PATH]
  dart run bin/admin.dart purge --email <email> [--db PATH]
  dart run bin/admin.dart purge --stale <N> [--db PATH]
  dart run bin/admin.dart purge --all [--yes] [--db PATH]
''');
}

String _pad(String s, int n) => s.length >= n ? s : s + ' ' * (n - s.length);

String _date(int ms) {
  if (ms <= 0) return '-';
  return DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String().substring(0, 10);
}

/// Date **et** heure (minute) : `yyyy-MM-dd HH:mm`, `-` si [ms] <= 0.
String _dateTime(int ms) {
  if (ms <= 0) return '-';
  return DateTime.fromMillisecondsSinceEpoch(ms)
      .toIso8601String()
      .substring(0, 16)
      .replaceFirst('T', ' ');
}
