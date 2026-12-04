import 'dart:io';

import 'package:test/test.dart';

/// Checks the systemd unit shipped with the server
/// ([systemd/magicpassword-sync.service]).
///
/// A unit fails silently at deployment: it is therefore "tested" here by
/// checking that its values stay consistent with the rest of the repository
/// (binary name produced by `build.sh`, state directory, documented environment
/// variables). The unit itself is validated syntactically by
/// `systemd-analyze verify` (see INSTALL.md).
void main() {
  final serviceFile = File('systemd/magicpassword-sync.service');

  /// section → key → value (last value wins, like systemd).
  final unit = <String, Map<String, String>>{};

  String? value(String section, String key) => unit[section]?[key];

  setUpAll(() {
    expect(serviceFile.existsSync(), isTrue,
        reason: 'systemd unit missing: ${serviceFile.path}');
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

  test('the unit can be enabled at boot', () {
    expect(value('Install', 'WantedBy'), 'multi-user.target');
    expect(value('Unit', 'After'), contains('network-online.target'));
    expect(value('Unit', 'Description'), isNotEmpty);
    expect(value('Service', 'Type'), 'simple');
  });

  test('ExecStart runs the binary produced by build.sh', () {
    final exec = value('Service', 'ExecStart');
    expect(exec, isNotNull);
    expect(exec, startsWith('/'), reason: 'absolute path required');
    expect(exec, isNot(contains(' ')),
        reason: 'no argument: everything goes through the environment');
    expect(exec!.split('/').last, 'magicpassword-sync-server');

    final build = File('../build.sh').readAsStringSync();
    expect(build, contains('magicpassword-sync-server'),
        reason: 'build.sh must produce the binary referenced by the unit');
  });

  test('the service runs under a dedicated system account, unprivileged', () {
    expect(value('Service', 'User'), 'magicpassword');
    expect(value('Service', 'Group'), 'magicpassword');
    expect(value('Service', 'User'), isNot(anyOf('root', '0')));
    expect(value('Service', 'NoNewPrivileges'), 'yes');
  });

  test('the SQLite database lives in the StateDirectory (writable)', () {
    final state = value('Service', 'StateDirectory');
    expect(state, 'magicpassword');
    expect(value('Service', 'StateDirectoryMode'), '0700');
    expect(value('Service', 'ProtectSystem'), 'strict',
        reason: 'strict makes /usr and /etc read-only');

    final dbPath = _env('DB_PATH');
    expect(dbPath, isNotNull);
    final dir = dbPath!.substring(0, dbPath.lastIndexOf('/'));
    expect(dir, '/var/lib/$state',
        reason: 'otherwise the server cannot write its database');
  });

  test('the server variables can be overridden by a local file', () {
    for (final key in ['PORT', 'DB_PATH', 'STALE_DAYS']) {
      expect(_env(key), isNotNull, reason: '$key must have a default value');
    }
    final envFile = value('Service', 'EnvironmentFile');
    expect(envFile, isNotNull);
    expect(envFile, startsWith('-'),
        reason: 'the file must stay optional (otherwise startup fails)');
  });

  test('automatic restart on failure', () {
    expect(value('Service', 'Restart'), 'on-failure');
    expect(value('Service', 'RestartSec'), isNotNull);
  });

  test('hardening: minimal sandbox and Unix sockets for journald', () {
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
      expect(value('Service', key), expected, reason: '$key expected at $expected');
    });

    final families = value('Service', 'RestrictAddressFamilies')!.split(' ');
    expect(families, contains('AF_UNIX'),
        reason: 'journald and NSS go through Unix sockets');
    expect(families, containsAll(['AF_INET', 'AF_INET6']));
    expect(families, isNot(contains('AF_PACKET')));
  });

  test('the installation documentation mentions the unit', () {
    for (final doc in ['../INSTALL.md', '../INSTALL.fr.md']) {
      expect(File(doc).readAsStringSync(), contains('magicpassword-sync.service'),
          reason: '$doc must explain how to install the unit');
    }
  });
}

/// Value of an `Environment=KEY=value` variable of the unit.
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
