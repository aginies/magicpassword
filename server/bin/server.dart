import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf_io.dart' as io;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'package:magicpassword_server/server.dart';

/// Point d'entrée du serveur de synchronisation MagicPassword.
///
/// Options (lignes de commande, surchargent les variables d'environnement) :
/// - `--db PATH`      : chemin de la base SQLite (sinon `DB_PATH`,
///                      défaut `magicpassword_server.db`).
/// - `--port N`       : port d'écoute (sinon `PORT`, défaut 8888).
/// - `--stale-days N` : purger les comptes inactifs depuis plus de N jours
///                      (sinon `STALE_DAYS`, défaut 360 ; `0` désactive).
/// - `--session-ttl-days N` : durée de vie des sessions d'authentification
///                      en jours (sinon `SESSION_TTL_DAYS`, défaut 4).
/// - `--registration-token T` : exiger ce jeton pour créer un compte
///                      (sinon `REGISTRATION_TOKEN`, défaut vide = inscription ouverte).
/// - `--trust-proxy`  : faire confiance à `X-Forwarded-For` (sinon `TRUST_PROXY=1`).
///                      À n'activer que derrière un reverse proxy maîtrisé :
///                      sinon n'importe quel client choisit son IP de rate limit.
/// - `--version`      : afficher la version du serveur et quitter.
/// - `-h`, `--help`   : afficher l'aide.
///
/// En production, placer derrière un reverse proxy TLS (le serveur n'écoute
/// que du HTTP en clair ; le chiffrement du canal est assuré par TLS).
Future<void> main(List<String> args) async {
  String? dbPathArg;
  int? portArg;
  int? staleDaysArg;
  int? sessionTtlDaysArg;
  String? registrationToken;
  bool? trustProxyArg;

  void usage() {
    stdout.writeln(
      'Usage: magicpassword-sync-server [options]\n'
      '\n'
      'Options (surchargent les variables d\'environnement) :\n'
      '  --db PATH        chemin de la base SQLite (DB_PATH, défaut magicpassword_server.db)\n'
      '  --port N         port d\'écoute (PORT, défaut 8888)\n'
      '  --stale-days N   purger les comptes inactifs depuis plus de N jours (STALE_DAYS, défaut 360 ; 0 désactive)\n'
      '  --session-ttl-days N  durée de vie des sessions en jours (SESSION_TTL_DAYS, défaut 4)\n'
      '  --registration-token T  exiger ce jeton pour créer un compte (REGISTRATION_TOKEN, défaut : inscription ouverte)\n'
      '  --trust-proxy    lire X-Forwarded-For, à n\'utiliser que derrière un proxy de confiance (TRUST_PROXY=1)\n'
      '  --version        afficher la version du serveur et quitter\n'
      '  -h, --help       afficher cette aide\n',
    );
  }

  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    switch (a) {
      case '-h':
      case '--help':
        usage();
        return;
      case '--version':
        stdout.writeln('magicpassword-sync-server $kServerVersion');
        return;
      case '--db':
        if (i + 1 >= args.length) {
          stderr.writeln('Erreur : --db nécessite un chemin.');
          exit(1);
        }
        dbPathArg = args[++i];
        break;
      case '--port':
        if (i + 1 >= args.length) {
          stderr.writeln('Erreur : --port nécessite un numéro de port.');
          exit(1);
        }
        final p = int.tryParse(args[++i]);
        if (p == null || p < 1 || p > 65535) {
          stderr.writeln('Erreur : --port doit être un entier entre 1 et 65535.');
          exit(1);
        }
        portArg = p;
        break;
      case '--stale-days':
        if (i + 1 >= args.length) {
          stderr.writeln('Erreur : --stale-days nécessite un nombre de jours.');
          exit(1);
        }
        final s = int.tryParse(args[++i]);
        if (s == null || s < 0) {
          stderr.writeln('Erreur : --stale-days doit être un entier positif ou nul.');
          exit(1);
        }
        staleDaysArg = s;
        break;
      case '--session-ttl-days':
        if (i + 1 >= args.length) {
          stderr.writeln('Erreur : --session-ttl-days nécessite un nombre de jours.');
          exit(1);
        }
        final t = int.tryParse(args[++i]);
        if (t == null || t < 1) {
          stderr.writeln('Erreur : --session-ttl-days doit être un entier positif.');
          exit(1);
        }
        sessionTtlDaysArg = t;
        break;
      case '--registration-token':
        if (i + 1 >= args.length) {
          stderr.writeln('Erreur : --registration-token nécessite une valeur.');
          exit(1);
        }
        registrationToken = args[++i];
        break;
      case '--trust-proxy':
        trustProxyArg = true;
        break;
      default:
        stderr.writeln('Erreur : option inconnue « $a ».');
        usage();
        exit(1);
    }
  }

  // Priorité : option ligne de commande > variable d'environnement > défaut.
  final dbPath = dbPathArg ?? Platform.environment['DB_PATH'] ?? 'magicpassword_server.db';
  final port = portArg ?? int.tryParse(Platform.environment['PORT'] ?? '') ?? 8888;
  final staleDays = staleDaysArg ?? int.tryParse(Platform.environment['STALE_DAYS'] ?? '') ?? 360;
  final sessionTtlDays = sessionTtlDaysArg ?? int.tryParse(Platform.environment['SESSION_TTL_DAYS'] ?? '') ?? 4;
  final regToken = registrationToken ?? Platform.environment['REGISTRATION_TOKEN'] ?? '';
  // Un booléen d'environnement : seule une valeur affirmative active le mode.
  final trustProxy = trustProxyArg ??
      const {'1', 'true', 'yes', 'on'}
          .contains((Platform.environment['TRUST_PROXY'] ?? '').trim().toLowerCase());

  final db = _openDb(dbPath);

  // Purge des comptes orphelins (inactifs depuis plus de [staleDays] jours),
  // au démarrage puis une fois par jour. Un compte est « actif » s'il a été
  // utilisé (login / pull / push) récemment ; sinon il est considéré orphelin
  // (app désinstallée, données locales effacées, …) et supprimé.
  //
  // Même politique pour les groupes de partage : une activité = création,
  // ajout d'un membre ou push du blob. Un groupe que plus personne n'ouvre
  // depuis [staleDays] jours (et dont les membres ont donc aussi des comptes
  // inactifs) part avec son blob.
  if (staleDays > 0) {
    void purge() {
      final threshold = DateTime.now().millisecondsSinceEpoch -
          staleDays * 24 * 60 * 60 * 1000;
      final purged = db.purgeStaleUsers(threshold);
      if (purged > 0) {
        stdout.writeln(
            'Nettoyage : $purged compte(s) inactif(s) depuis > $staleDays j supprimé(s).');
      }
      final purgedGroups = db.purgeStaleGroups(threshold);
      if (purgedGroups > 0) {
        stdout.writeln(
            'Nettoyage : $purgedGroups groupe(s) inactif(s) depuis > $staleDays j supprimé(s).');
      }
    }

    purge();
    Timer.periodic(const Duration(days: 1), (_) => purge());
  }

  final server = SyncServer(
      db, null, Duration(days: sessionTtlDays), null, regToken, null, 4, trustProxy);

  final s = await io.serve(server.handler, '0.0.0.0', port);
  stdout.writeln(
      'MagicPassword sync server → http://${s.address.host}:${s.port} (db: $dbPath, sessions: $sessionTtlDays j)');
  if (trustProxy) {
    stdout.writeln(
        'X-Forwarded-For : pris en compte (proxy de confiance déclaré).');
  }
  stdout.writeln('Le canal doit être TLS en production (reverse proxy).');
}

/// Ouvre la base et, à défaut, affiche un message lisible (répertoire absent
/// ou non accessible en écriture, …) au lieu d'une trace de pile.
Db _openDb(String path) {
  try {
    return Db.open(path);
  } on sqlite.SqliteException catch (e) {
    stderr.writeln('Impossible d\'ouvrir la base SQLite « $path » : $e');
    stderr.writeln(
        'Vérifiez que le répertoire existe et est accessible en écriture '
        '(option --db ou variable DB_PATH).');
    exit(1);
  } on FileSystemException catch (e) {
    stderr.writeln('Impossible d\'ouvrir la base SQLite « $path » : $e');
    stderr.writeln(
        'Vérifiez que le répertoire existe et est accessible en écriture '
        '(option --db ou variable DB_PATH).');
    exit(1);
  }
}
