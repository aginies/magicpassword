import 'dart:io';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:mpvault_cli/mpvault_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Tests du CLI mpvault : list / get / code sur un coffre jetable, mot de
/// passe injecté (pas de stdin), verrouillage automatique.
void main() {
  const password = 'master pw';
  const config = VaultConfig(kdfMemoryKiB: 16 * 1024);

  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mpvault-cli');
    final vault = await VaultFile.create(password, config: config);
    final web = vault.rootGroup.createGroup('Web');
    web.createEntry()
      ..title = 'GitHub'
      ..url = 'https://github.com'
      ..username = 'alice'
      ..password = 'S3cr3t!'
      ..otpAuth = 'otpauth://totp/GitHub:alice?secret=JBSWY3DPEHPK3PXP';
    web.createEntry()
      ..title = 'Fresh'
      ..url = 'https://fresh.io'
      ..username = 'carol'
      ..password = 'pw';
    vault.rootGroup.createEntry()
      ..title = 'NoPass'
      ..url = 'https://nopass.example';
    final file = File(p.join(tempDir.path, 'magicpassword.mpvault'));
    await file.writeAsBytes(await vault.save(), flush: true);
    vault.lock();
    vaultPath = file.path;
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  /// Exécute la CLI avec un mot de passe fixe et des sorties collectées.
  Future<({int code, List<String> out, List<String> err})> run(
    List<String> args, {
    String pw = password,
    DateTime? now,
  }) async {
    final out = <String>[];
    final err = <String>[];
    final code = await runCli(
      args,
      readPassword: () async => pw,
      out: out.add,
      err: err.add,
      now: now == null ? null : () => now,
    );
    return (code: code, out: out, err: err);
  }

  List<String> vaultArgs(String command) => ['--vault', vaultPath, command];

  group('list', () {
    test('lists entries (title · username · url)', () async {
      final r = await run(vaultArgs('list'));
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('GitHub · alice · https://github.com'));
      expect(r.out.join('\n'), contains('Fresh · carol · https://fresh.io'));
      expect(r.out.join('\n'), contains('NoPass'));
    });

    test('filters by query', () async {
      final r = await run([...vaultArgs('list'), 'fresh']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('Fresh'));
      expect(r.out.join('\n'), isNot(contains('GitHub')));
    });

    test('empty vault → placeholder', () async {
      final vault = await VaultFile.create(password, config: config);
      final file = File(p.join(tempDir.path, 'empty.mpvault'));
      await file.writeAsBytes(await vault.save(), flush: true);
      vault.lock();
      final r = await run(['--vault', file.path, 'list']);
      expect(r.code, 0);
      expect(r.out, contains('(aucune entrée)'));
    });
  });

  group('get', () {
    test('prints the password on stdout', () async {
      final r = await run(vaultArgs('get') + ['GitHub']);
      expect(r.code, 0);
      expect(r.out, contains('S3cr3t!'));
      expect(r.err, isEmpty);
    });

    test('entry without password → exit 5, message on stderr', () async {
      final r = await run(vaultArgs('get') + ['NoPass']);
      expect(r.code, 5);
      expect(r.err.join('\n'), contains('n\'a pas de mot de passe'));
    });

    test('unknown entry → exit 4', () async {
      final r = await run(vaultArgs('get') + ['Nope']);
      expect(r.code, 4);
      expect(r.err.join('\n'), contains('aucune entrée'));
    });

    test('ambiguous query → exit 3 with candidates', () async {
      // Deux entrées correspondent à « e » (GitHub, Fresh, NoPass…).
      final r = await run(vaultArgs('get') + ['e']);
      expect(r.code, 3);
      expect(r.err.join('\n'), contains('ambigu'));
    });

    test('missing query → exit 2', () async {
      final r = await run(vaultArgs('get'));
      expect(r.code, 2);
    });
  });

  group('code', () {
    test('prints the TOTP code for a known instant', () async {
      // secret JBSWY3DPEHPK3PXP, instant fixe → code attendu déterministe.
      final fixed = DateTime.utc(2026, 12, 1, 12, 0, 0);
      final r = await run(vaultArgs('code') + ['GitHub'], now: fixed);
      expect(r.code, 0);
      expect(r.out.single, matches(RegExp(r'^\d{6}$')));
    });

    test('entry without OTP → exit 5, message on stderr', () async {
      final r = await run(vaultArgs('code') + ['Fresh']);
      expect(r.code, 5);
      expect(r.err.join('\n'), contains('n\'a pas de code 2FA'));
    });

    test('unknown entry → exit 4', () async {
      final r = await run(vaultArgs('code') + ['Nope']);
      expect(r.code, 4);
    });
  });

  group('shell (mode interactif)', () {
    /// Exécute `shell` avec une séquence de lignes injectées (null = EOF).
    Future<({int code, List<String> out, List<String> err})> runShellWith(
      List<String?> lines, {
      String pw = password,
      DateTime? now,
    }) async {
      final out = <String>[];
      final err = <String>[];
      final queue = List.of(lines);
      final code = await runCli(
        vaultArgs('shell'),
        readPassword: () async => pw,
        readLine: () async => queue.isEmpty ? null : queue.removeAt(0),
        out: out.add,
        err: err.add,
        prompt: err.add,
        now: now == null ? null : () => now,
      );
      return (code: code, out: out, err: err);
    }

    test('unlock once, then list + get + code', () async {
      final fixed = DateTime.utc(2026, 12, 1, 12, 0, 0);
      final r = await runShellWith(
        ['list', 'get GitHub', 'code GitHub', 'quit'],
        now: fixed,
      );
      expect(r.code, 0);
      final text = r.out.join('\n');
      expect(text, contains('Coffre déverrouillé'));
      expect(text, contains('GitHub · alice · https://github.com'));
      expect(text, contains('S3cr3t!'));
      expect(r.out.last, matches(RegExp(r'^\d{6}$')));
    });

    test('password asked exactly once for the whole session', () async {
      var asks = 0;
      final out = <String>[];
      final err = <String>[];
      final queue = <String?>['list', 'get Fresh', 'quit'];
      final code = await runCli(
        vaultArgs('shell'),
        readPassword: () async {
          asks++;
          return password;
        },
        readLine: () async => queue.isEmpty ? null : queue.removeAt(0),
        out: out.add,
        err: err.add,
        prompt: err.add,
      );
      expect(code, 0);
      expect(asks, 1);
      expect(out.join('\n'), contains('pw'));
    });

    test('filter works: ls <query>', () async {
      final r = await runShellWith(['ls Git', 'quit']);
      final text = r.out.join('\n');
      expect(text, contains('GitHub'));
      expect(text, isNot(contains('Fresh')));
    });

    test('empty query on get → error, session continues', () async {
      final r = await runShellWith(['get', 'quit']);
      expect(r.code, 0);
      expect(r.err.join('\n'), contains('requête manquante'));
    });

    test('unknown command → hint, session continues', () async {
      final r = await runShellWith(['bof', 'help', 'quit']);
      expect(r.code, 0);
      expect(r.err.join('\n'), contains('commande inconnue'));
      expect(r.out.join('\n'), contains('Commandes :'));
    });

    test('blank lines ignored', () async {
      final r = await runShellWith(['', '  ', 'list', 'quit']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('GitHub'));
    });

    test('EOF exits cleanly (auto-lock via withVault)', () async {
      final r = await runShellWith(['list', null]);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('GitHub'));
    });

    test('wrong password → no shell, exit 1', () async {
      final r = await runShellWith(['list'], pw: 'bad');
      expect(r.code, 1);
      expect(r.err.join('\n'), contains('incorrect'));
    });

    test('prompt shown on stderr before each read', () async {
      final r = await runShellWith(['quit']);
      // invite initiale + invite de commande au moins
      expect('mpvault> '.allMatches(r.err.join('')).length, greaterThanOrEqualTo(1));
    });
  });

  group('vault handling', () {
    test('wrong password → exit 1', () async {
      final r = await run(vaultArgs('list'), pw: 'nope');
      expect(r.code, 1);
      expect(r.err.join('\n'), contains('mot de passe incorrect'));
    });

    test('missing vault → exit 2', () async {
      final r = await run(['--vault', p.join(tempDir.path, 'gone.mpvault'), 'list']);
      expect(r.code, 2);
      expect(r.err.join('\n'), contains('introuvable'));
    });

    test('empty password → exit 2', () async {
      final r = await run(vaultArgs('list'), pw: '');
      expect(r.code, 2);
    });

    test('unknown command → exit 2 with usage', () async {
      final r = await run(['frobnicate']);
      expect(r.code, 2);
      expect(r.err.join('\n'), contains('commande inconnue'));
    });

    test('no args → usage, exit 2', () async {
      final r = await run([]);
      expect(r.code, 2);
      expect(r.out.join('\n'), contains('Usage: mpvault'));
    });

    test('--help → usage, exit 0', () async {
      final r = await run(['--help']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('Usage: mpvault'));
    });
  });

  group('default vault path', () {
    test('XDG_DATA_HOME honored', () {
      final path = defaultVaultPath({
        'XDG_DATA_HOME': '/home/x/.local/share',
      });
      expect(path, '/home/x/.local/share/magicpassword/magicpassword.mpvault');
    });

    test('HOME fallback', () {
      final path = defaultVaultPath({'HOME': '/home/x'});
      expect(
        path,
        '/home/x/.local/share/magicpassword/magicpassword.mpvault',
      );
    });

    test('relative XDG_DATA_HOME ignored, no HOME → null', () {
      expect(defaultVaultPath({'XDG_DATA_HOME': 'relative'}), isNull);
      expect(defaultVaultPath({}), isNull);
    });
  });
}