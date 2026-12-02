import 'dart:io';

import 'package:test/test.dart';

/// Vérifie l'unité systemd livrée avec le serveur ([systemd/magicpassword-sync.service]).
///
/// Une unité casse silencieusement au déploiement : on la « teste » donc en
/// vérifiant que ses valeurs restent cohérentes avec le reste du dépôt (nom du
/// binaire produit par `build.sh`, répertoire d'état, options de ligne de
/// commande documentées). L'unité elle-même est validée syntaxiquement par
/// `systemd-analyze verify` (voir INSTALL.md).
void main() {
  final serviceFile = File('systemd/magicpassword-sync.service');

  /// section → clé → valeur (dernière valeur gagnante, comme systemd).
  final unit = <String, Map<String, String>>{};

  String? value(String section, String key) => unit[section]?[key];

  setUpAll(() {
    expect(serviceFile.existsSync(), isTrue,
        reason: 'unité systemd absente : ${serviceFile.path}');
    var section = '';
    for (final raw in serviceFile.readAsLinesSync()) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
        continue;
      }
      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1);
        unit.putIfAbsent(section, () => <String, String>{});
        continue;
      }
      final eq = line.indexOf('=');
      if (eq <= 0) continue;
      unit.putIfAbsent(section, () => <String, String>{})[
          line.substring(0, eq).trim()] = line.substring(eq + 1).trim();
    }
  });

  test('l’unité est activable au démarrage de la machine', () {
    expect(value('Install', 'WantedBy'), 'multi-user.target');
    expect(value('Unit', 'After'), contains('network-online.target'));
    expect(value('Unit', 'Description'), isNotEmpty);
    expect(value('Service', 'Type'), 'simple');
  });

  test('ExecStart lance le binaire produit par build.sh, avec les options', () {
    final exec = value('Service', 'ExecStart');
    expect(exec, isNotNull);
    expect(exec, startsWith('/'), reason: 'chemin absolu obligatoire');
    expect(exec!.split(' ').first.split('/').last, 'magicpassword-sync-server');

    final build = File('../build.sh').readAsStringSync();
    expect(build, contains('magicpassword-sync-server'),
        reason: 'build.sh doit produire le binaire référencé par l’unité');
  });

  test('le service tourne sous un compte système dédié, sans privilège', () {
    expect(value('Service', 'User'), 'magicpassword');
    expect(value('Service', 'Group'), 'magicpassword');
    expect(value('Service', 'User'), isNot(anyOf('root', '0')));
    expect(value('Service', 'NoNewPrivileges'), 'yes');
  });

  test('la base SQLite vit dans le StateDirectory (accessible en écriture)', () {
    final state = value('Service', 'StateDirectory');
    expect(state, 'magicpassword');
    expect(value('Service', 'StateDirectoryMode'), '0700');
    expect(value('Service', 'ProtectSystem'), 'strict',
        reason: 'strict rend /usr et /etc en lecture seule');

    final dbPath = _arg(value('Service', 'ExecStart')!, '--db');
    expect(dbPath, isNotNull, reason: '--db doit être passé en argument');
    final dir = dbPath!.substring(0, dbPath.lastIndexOf('/'));
    expect(dir, '/var/lib/$state',
        reason: 'sinon le serveur ne peut pas écrire sa base');
  });

  test('les réglages du serveur passent en arguments, pas en environnement', () {
    final exec = value('Service', 'ExecStart')!;
    expect(_arg(exec, '--port'), '8888', reason: 'port par défaut');
    expect(_arg(exec, '--stale-days'), '360', reason: 'purge par défaut');
    expect(_arg(exec, '--db'), isNotNull, reason: 'chemin de la base');

    // Les arguments surchargeraient l'environnement de toute façon : ne pas
    // laisser de variables mortes dans l'unité.
    for (final key in ['PORT', 'DB_PATH', 'STALE_DAYS']) {
      expect(_env(key), isNull, reason: '$key ne doit plus être dans l’unité');
    }
  });

  test('redémarrage automatique en cas d’échec', () {
    expect(value('Service', 'Restart'), 'on-failure');
    expect(value('Service', 'RestartSec'), isNotNull);
  });

  test('durcissement : sandbox minimale et sockets Unix pour journald', () {
    const hardened = {
      'PrivateTmp': 'yes',
      'ProtectHome': 'yes',
      'ProtectKernelModules': 'yes',
      'ProtectKernelTunables': 'yes',
      'ProtectControlGroups': 'yes',
      'RestrictNamespaces': 'yes',
      'RestrictSUIDSGID': 'yes',
      'LockPersonality': 'yes',
      'MemoryDenyWriteExecute': 'yes',
      'SystemCallArchitectures': 'native',
      'SystemCallFilter': '@system-service',
      'UMask': '0077',
    };
    hardened.forEach((key, expected) {
      expect(value('Service', key), expected, reason: '$key attendu à $expected');
    });

    final families = value('Service', 'RestrictAddressFamilies')!.split(' ');
    expect(families, contains('AF_UNIX'),
        reason: 'journald et NSS passent par des sockets Unix');
    expect(families, containsAll(['AF_INET', 'AF_INET6']));
    expect(families, isNot(contains('AF_PACKET')));
  });

  test('la documentation d’installation cite l’unité', () {
    for (final doc in ['../INSTALL.md', '../INSTALL.fr.md']) {
      expect(File(doc).readAsStringSync(), contains('magicpassword-sync.service'),
          reason: '$doc doit expliquer comment installer l’unité');
    }
  });
}

/// Valeur de l'option `--opt VALEUR` de la ligne ExecStart.
String? _arg(String exec, String opt) {
  final parts = exec.split(' ');
  final i = parts.indexOf(opt);
  if (i < 0 || i + 1 >= parts.length) return null;
  return parts[i + 1];
}

/// Valeur d'une variable `Environment=CLÉ=valeur` de l'unité.
String? _env(String key) {
  final file = File('systemd/magicpassword-sync.service');
  for (final raw in file.readAsLinesSync()) {
    final line = raw.trim();
    if (!line.startsWith('Environment=')) continue;
    final pair = line.substring('Environment='.length).trim();
    if (pair.startsWith('$key=')) return pair.substring(key.length + 1);
  }
  return null;
}
