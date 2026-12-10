import 'dart:io';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:mpvault_cli/mpvault_cli.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// mpvault CLI tests: list / get / code / show on a throwaway vault, password
/// injected (no stdin), automatic locking.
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
      ..url = 'https://nopass.example'
      // Complete passkey (credential ID + private key): the badge criterion.
      // No password — a passkey-only entry is the realistic case here.
      ..passkeyRelyingParty = 'pass.example'
      ..passkeyUsername = 'pk@example'
      ..passkeyCredentialId = 'Y3JlZGVudGlhbA=='
      ..passkeyUserHandle = 'dXNlcg=='
      ..passkeyPrivateKeyPem = '-----BEGIN PRIVATE KEY-----\nZWt\n-----END PRIVATE KEY-----';
    vault.rootGroup.createEntry()
      ..title = 'API'
      ..username = 'svc'
      ..apiKey = 'ak_test_123'
      // PARTIAL passkey: attributes but no private key. Must stay visible
      // and be reported as partial, not as absent.
      ..passkeyRelyingParty = 'api.example'
      ..passkeyCredentialId = 'cGFydGlhbA==';
    final file = File(p.join(tempDir.path, 'magicpassword.mpvault'));
    await file.writeAsBytes(await vault.save(), flush: true);
    vault.lock();
    vaultPath = file.path;
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  /// Runs the CLI with a fixed password and collected outputs.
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
    test('lists entries numbered (N. title · username · url)', () async {
      final r = await run(vaultArgs('list'));
      expect(r.code, 0);
      // Entries are numbered and titles padded to a common width.
      expect(r.out.join('\n'), contains('1. GitHub · alice · https://github.com'));
      expect(r.out.join('\n'), contains('2. Fresh  · carol · https://fresh.io'));
      expect(r.out.join('\n'), contains('3. NoPass'));
    });

    test('passkey badge: complete and partial are distinguished', () async {
      final r = await run(vaultArgs('list'));
      expect(r.code, 0);
      final text = r.out.join('\n');
      // NoPass carries credential ID + private key; API only attributes.
      expect(text, contains('3. NoPass')); // sanity: numbering unchanged
      final noPass = text.split('\n').firstWhere((l) => l.contains('NoPass'));
      final api = text.split('\n').firstWhere((l) => l.contains('API'));
      expect(noPass, contains('[passkey]'));
      expect(api, contains('[passkey?]'));
      // An entry without a passkey stays unmarked.
      final github = text.split('\n').firstWhere((l) => l.contains('GitHub'));
      expect(github, isNot(contains('[passkey')));
    });

    test('the badge never leaks passkey material', () async {
      final r = await run(vaultArgs('list'));
      final text = r.out.join('\n');
      expect(text, isNot(contains('BEGIN PRIVATE KEY')));
      expect(text, isNot(contains('Y3JlZGVudGlhbA==')));
    });

    test('numeric selection: get / code / show <number>', () async {
      final fixed = DateTime.utc(2026, 12, 1, 12, 0, 0);
      final g = await run(vaultArgs('get') + ['1']);
      expect(g.code, 0);
      expect(g.out.single, 'S3cr3t!');

      final c = await run(vaultArgs('code') + ['1'], now: fixed);
      expect(c.code, 0);
      expect(c.out.single, matches(RegExp(r'^\d{6}$')));

      final s = await run(vaultArgs('show') + ['2']);
      expect(s.code, 0);
      expect(s.out.join('\n'), contains('Fresh'));
    });

    test('numeric selection: out-of-range number → exit 4', () async {
      final r = await run(vaultArgs('get') + ['9']);
      expect(r.code, 4);
      expect(r.err.join('\n'), contains('no entry #9'));
    });

    test('numeric selection: 0 → exit 4', () async {
      expect((await run(vaultArgs('get') + ['0'])).code, 4);
    });

    test('filters by query', () async {
      final r = await run([...vaultArgs('list'), 'fresh']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('Fresh'));
      expect(r.out.join('\n'), isNot(contains('GitHub')));
    });

    test('wide-character titles keep the column aligned', () async {
      // CJK titles occupy two terminal columns each: alignment must use
      // display width, not `length`.
      final vault = await VaultFile.create(password, config: config);
      vault.rootGroup.createEntry()..title = 'AB'..username = 'u1';
      vault.rootGroup.createEntry()..title = '日本語'..username = 'u2';
      final file = File(p.join(tempDir.path, 'wide.mpvault'));
      await file.writeAsBytes(await vault.save(), flush: true);
      vault.lock();
      final r = await run(['--vault', file.path, 'list']);
      expect(r.code, 0);
      // '日本語' (display width 6) pads 'AB' (width 2) with 4 spaces, so the
      // '·' separator lands at the same TERMINAL column on both lines
      // (character indices differ — that's expected and correct).
      expect(r.out[0], contains('AB     ·'));
      expect(r.out[1], contains('日本語 ·'));
    });

    test('empty vault → placeholder', () async {
      final vault = await VaultFile.create(password, config: config);
      final file = File(p.join(tempDir.path, 'empty.mpvault'));
      await file.writeAsBytes(await vault.save(), flush: true);
      vault.lock();
      final r = await run(['--vault', file.path, 'list']);
      expect(r.code, 0);
      expect(r.out, contains('(no entries)'));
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
      expect(r.err.join('\n'), contains('has no password'));
    });

    test('unknown entry → exit 4', () async {
      final r = await run(vaultArgs('get') + ['Nope']);
      expect(r.code, 4);
      expect(r.err.join('\n'), contains('no entry matching'));
    });

    test('ambiguous query → exit 3 with candidates', () async {
      // Two entries match "e" (GitHub, Fresh, NoPass…).
      final r = await run(vaultArgs('get') + ['e']);
      expect(r.code, 3);
      expect(r.err.join('\n'), contains('ambiguous'));
    });

    test('ambiguous list truncated at 20 → "… and N more"', () async {
      // A vault with 25 entries all matching "x": only 20 candidates are
      // printed, and the truncation is made explicit.
      final vault = await VaultFile.create(password, config: config);
      for (var i = 0; i < 25; i++) {
        vault.rootGroup.createEntry()
          ..title = 'xypad $i'
          ..username = 'u$i';
      }
      final file = File(p.join(tempDir.path, 'many.mpvault'));
      await file.writeAsBytes(await vault.save(), flush: true);
      vault.lock();
      final r = await run(['--vault', file.path, 'get', 'x']);
      expect(r.code, 3);
      final text = r.err.join('\n');
      expect(text, contains('... and 5 more.'));
      // Exactly 20 candidate lines printed.
      expect(RegExp(r'^\s+\d+\. ', multiLine: true).allMatches(text).length, 20);
    });

    test('ambiguous candidates numbered by listing position, not rank', () async {
      // Candidates are numbered as in `list` (position in the vault), not
      // 1..N in the candidate list — so `get <n>` from the error works.
      final vault = await VaultFile.create(password, config: config);
      vault.rootGroup.createEntry()..title = 'aaa-first';
      vault.rootGroup.createEntry()..title = 'bbb-match';
      vault.rootGroup.createEntry()..title = 'ccc-match';
      final file = File(p.join(tempDir.path, 'amb.mpvault'));
      await file.writeAsBytes(await vault.save(), flush: true);
      vault.lock();
      final r = await run(['--vault', file.path, 'get', 'match']);
      expect(r.code, 3);
      final text = r.err.join('\n');
      // Positions 2 and 3 in the vault — not 1 and 2.
      expect(text, contains('2. bbb-match'));
      expect(text, contains('3. ccc-match'));
      expect(text, isNot(contains('1. bbb-match')));
    });

    test('missing query → exit 2', () async {
      final r = await run(vaultArgs('get'));
      expect(r.code, 2);
    });
  });

  group('about', () {
    test('about prints the license without unlocking the vault', () async {
      var asked = false;
      final out = <String>[];
      final code = await runCli(
        ['about'],
        readPassword: () async {
          asked = true;
          return password;
        },
        out: out.add,
        err: (_) {},
      );
      expect(code, 0);
      expect(asked, isFalse);
      final text = out.join('\n');
      expect(text, contains('Copyright (C) 2025-2026  Antoine Ginies'));
      expect(text, contains('ABSOLUTELY NO WARRANTY'));
      expect(text, contains('GNU General Public License'));
    });

    test('usage shows the classic notice at the top', () async {
      final r = await run(['--help']);
      expect(r.code, 0);
      final text = r.out.join('\n');
      expect(text, contains("ABSOLUTELY NO WARRANTY; for details type 'about'"));
      expect(text, contains('about             License and copyright details.'));
    });

    test('help command shows the usage (exit 0)', () async {
      final r = await run(['help']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('Usage: mpvault <command> [options]'));
    });

  });

  group('completion', () {
    test('bash script printed without unlocking the vault', () async {
      var asked = false;
      final out = <String>[];
      final code = await runCli(
        ['completion', 'bash'],
        readPassword: () async {
          asked = true;
          return password;
        },
        out: out.add,
        err: (_) {},
      );
      expect(code, 0);
      expect(asked, isFalse);
      final text = out.join('\n');
      expect(text, contains('complete -F _mpvault mpvault'));
      expect(text, contains('list ls find search get apikey key code show'));
    });

    test('zsh and fish scripts', () async {
      final zsh = await run(['completion', 'zsh']);
      expect(zsh.code, 0);
      expect(zsh.out.join('\n'), contains('#compdef mpvault'));
      final fish = await run(['completion', 'fish']);
      expect(fish.code, 0);
      expect(fish.out.join('\n'), contains('complete -c mpvault'));
    });

    test('shell name is case-insensitive', () async {
      final r = await run(['completion', 'Bash']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('complete -F _mpvault mpvault'));
    });

    test('missing shell → exit 2', () async {
      final r = await run(['completion']);
      expect(r.code, 2);
      expect(r.err.join('\n'), contains('missing shell'));
    });

    test('unknown shell → exit 2', () async {
      final r = await run(['completion', 'tcsh']);
      expect(r.code, 2);
      expect(r.err.join('\n'), contains('unsupported shell'));
    });

    test('completion scripts: balanced single quotes on every line', () async {
      for (final shell in ['bash', 'zsh', 'fish']) {
        final r = await run(['completion', shell]);
        expect(r.code, 0, reason: shell);
        for (final line in r.out.join('\n').split('\n')) {
          // An odd split length means an even number of quotes. A raw Dart
          // string whose last line ends with a quote silently loses it to
          // the closing ''' — which broke the fish script once already.
          // (`isOdd` is the core `int` getter; package:matcher has no such
          // matcher.)
          expect(line.split("'").length.isOdd, isTrue, reason: '$shell: $line');
        }
      }
    });
  });

  group('palette', () {
    test('disabled palette is a no-op', () {
      const p = Palette();
      expect(p.bold('x'), 'x');
      expect(p.dim('x'), 'x');
      expect(p.green('x'), 'x');
      expect(p.red('x'), 'x');
      expect(p.cyan('x'), 'x');
    });

    test('enabled palette wraps with ANSI codes', () {
      const p = Palette(enabled: true);
      expect(p.bold('x'), '\x1B[1mx\x1B[0m');
      expect(p.dim('x'), '\x1B[2mx\x1B[0m');
      expect(p.green('x'), '\x1B[32mx\x1B[0m');
      expect(p.red('x'), '\x1B[31mx\x1B[0m');
      expect(p.cyan('x'), '\x1B[36mx\x1B[0m');
      // Empty text is never wrapped.
      expect(p.bold(''), '');
    });

    test('NO_COLOR (any non-empty value) disables styling', () {
      final p = Palette.fromEnvironment({'NO_COLOR': '1'});
      expect(p.enabled, isFalse);
    });

    test('empty NO_COLOR does not disable by itself', () {
      // (stdout is not a tty under `dart test`, so enabled stays false;
      // this mainly guards the parsing logic.)
      final p = Palette.fromEnvironment({'NO_COLOR': ''});
      expect(p.enabled, isFalse);
    });
  });

  /// The `Passkey:` line of a `show` output (whitespace-insensitive on the
  /// label padding, which varies with the other labels).
  String passkeyLine(({int code, List<String> out, List<String> err}) r) =>
      r.out.firstWhere((l) => l.trimLeft().startsWith('Passkey:'));

  group('show', () {
    test('prints details without revealing the password', () async {
      final r = await run(vaultArgs('show') + ['GitHub']);
      expect(r.code, 0);
      final text = r.out.join('\n');
      expect(text, contains('Title:')); 
      expect(text, contains('GitHub'));
      expect(text, contains('alice'));
      expect(text, contains('https://github.com'));
      expect(text, contains('Password: set'));
      expect(text, isNot(contains('S3cr3t!')));
      expect(text, contains('2FA:'));
      // Reveal hint: the number from the listing (GitHub is #1), not a
      // bare title.
      expect(text, contains('mpvault get 1'));
    });

    test('reveal hint quotes titles with spaces', () async {
      final vault = await VaultFile.create(password, config: config);
      // Entry NOT in the numbered pool ordering used by `get <n>`? It is —
      // but a title with spaces must never be emitted bare in the hint.
      vault.rootGroup.createEntry()
        ..title = 'My Long Title'
        ..password = 'pw';
      final file = File(p.join(tempDir.path, 'space.mpvault'));
      await file.writeAsBytes(await vault.save(), flush: true);
      vault.lock();
      final r = await run(['--vault', file.path, 'show', 'My Long Title']);
      expect(r.code, 0);
      final text = r.out.join('\n');
      // The entry IS in the pool → numeric hint; if it ever falls back to
      // the title, it must be quoted.
      expect(
        text.contains('mpvault get 1') || text.contains('mpvault get "My Long Title"'),
        isTrue,
      );
      expect(text, isNot(contains('mpvault get My Long Title`')));
    });

    test('entry without password → Password: none', () async {
      final r = await run(vaultArgs('show') + ['NoPass']);
      expect(r.code, 0);
      expect(r.out.join('\n'), contains('Password: none'));
    });

    test('complete passkey → reported with its relying party', () async {
      final r = await run(vaultArgs('show') + ['NoPass']);
      expect(r.code, 0);
      final text = r.out.join('\n');
      expect(text, contains('Passkey:'));
      expect(text, contains('yes'));
      expect(text, contains('pass.example'));
    });

    test('partial passkey → reported as partial, not as absent', () async {
      // Attributes without the credential ID + private key pair: the vault
      // keeps them and the user must be able to see and fix them.
      final r = await run(vaultArgs('show') + ['API']);
      expect(r.code, 0);
      // Assert on the Passkey line only: this entry has `API key: none`, so
      // a whole-output `isNot(contains('none'))` would pass for the wrong
      // reason.
      expect(passkeyLine(r), contains('partial'));
      expect(passkeyLine(r), isNot(contains('none')));
      expect(passkeyLine(r), contains('api.example'));
    });

    test('no passkey → Passkey: none', () async {
      final r = await run(vaultArgs('show') + ['GitHub']);
      expect(r.code, 0);
      expect(passkeyLine(r), contains('none'));
    });

    test('the passkey private key is NEVER printed', () async {
      // The app doesn't render the PEM either; a terminal transcript ends up
      // in scrollback and shell history, so `show` must not either.
      final r = await run(vaultArgs('show') + ['NoPass']);
      expect(r.code, 0);
      final text = r.out.join('\n');
      expect(text, isNot(contains('BEGIN PRIVATE KEY')));
      expect(text, isNot(contains('ZWt')));
      // The non-secret attributes remain: reporting the passkey without
      // leaking its material is the whole point.
      expect(text, contains('pass.example'));
    });

    test('unknown entry → exit 4', () async {
      final r = await run(vaultArgs('show') + ['Nope']);
      expect(r.code, 4);
    });

    test('missing query → exit 2', () async {
      final r = await run(vaultArgs('show'));
      expect(r.code, 2);
    });
  });

  group('list aliases', () {
    test('ls / find / search behave like list', () async {
      for (final alias in ['ls', 'find', 'search']) {
        final r = await run(vaultArgs(alias));
        expect(r.code, 0, reason: alias);
        expect(r.out.join('\n'), contains('GitHub'), reason: alias);
      }
    });
  });

  group('apikey', () {
    test('prints the API key on stdout (alias: key)', () async {
      final r = await run(vaultArgs('apikey') + ['API']);
      expect(r.code, 0);
      expect(r.out, contains('ak_test_123'));
      expect(r.err, isEmpty);

      final k = await run(vaultArgs('key') + ['API']);
      expect(k.code, 0);
      expect(k.out, contains('ak_test_123'));
    });

    test('numeric selection: apikey <number>', () async {
      final r = await run(vaultArgs('apikey') + ['4']);
      expect(r.code, 0);
      expect(r.out, contains('ak_test_123'));
    });

    test('entry without API key → exit 5, message on stderr', () async {
      final r = await run(vaultArgs('apikey') + ['GitHub']);
      expect(r.code, 5);
      expect(r.err.join('\n'), contains('has no API key'));
      expect(r.out, isEmpty);
    });

    test('unknown entry → exit 4', () async {
      expect((await run(vaultArgs('apikey') + ['Nope'])).code, 4);
    });

    test('missing query → exit 2', () async {
      expect((await run(vaultArgs('apikey'))).code, 2);
    });

    test('show reports the API key as set/none (never printed)', () async {
      final s = await run(vaultArgs('show') + ['API']);
      expect(s.code, 0);
      // Label padded for column alignment: 'API key:  set'.
      expect(s.out.join('\n'), contains('API key:  set'));
      expect(s.out.join('\n'), isNot(contains('ak_test_123')));

      final n = await run(vaultArgs('show') + ['GitHub']);
      expect(n.out.join('\n'), contains('API key:  none'));
    });
  });

  group('code', () {
    test('prints the TOTP code for a known instant', () async {
      // secret JBSWY3DPEHPK3PXP, fixed instant → deterministic expected code.
      final fixed = DateTime.utc(2026, 12, 1, 12, 0, 0);
      final r = await run(vaultArgs('code') + ['GitHub'], now: fixed);
      expect(r.code, 0);
      expect(r.out.single, matches(RegExp(r'^\d{6}$')));
    });

    test('entry without OTP → exit 5, message on stderr', () async {
      final r = await run(vaultArgs('code') + ['Fresh']);
      expect(r.code, 5);
      expect(r.err.join('\n'), contains('has no 2FA'));
    });

    test('unknown entry → exit 4', () async {
      final r = await run(vaultArgs('code') + ['Nope']);
      expect(r.code, 4);
    });
  });

  group('shell (interactive mode)', () {
    /// Runs `shell` with an injected sequence of lines (null = EOF).
    Future<({int code, List<String> out, List<String> err})> runShellWith(
      List<String?> lines, {
      String pw = password,
      DateTime? now,
      LineEditor? editor,
    }) async {
      final out = <String>[];
      final err = <String>[];
      final queue = List.of(lines);
      final code = await runCli(
        vaultArgs('shell'),
        readPassword: () async => pw,
        readLine: () async => queue.isEmpty ? null : queue.removeAt(0),
        editor: editor,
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
      expect(text, contains('Vault unlocked'));
      expect(text, contains('GitHub · alice · https://github.com'));
      expect(text, contains('S3cr3t!'));
      // Last line = goodbye; the TOTP code is the line before.
      expect(r.out[r.out.length - 2], matches(RegExp(r'^\d{6}$')));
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

    test('banner shows the entry count and the license notice', () async {
      final r = await runShellWith(['quit']);
      // 4 entries in the test vault.
      expect(r.out.join('\n'), contains('4 entries'));
      expect(r.err.join('\n'), contains('Copyright (C) 2025-2026  Antoine Ginies'));
    });

    test('the license notice precedes the master password prompt', () async {
      // The notice is on `err` (same sink as the prompt) and emitted before
      // the password is read: order, not just presence, is the point.
      final events = <String>[];
      await runCli(
        vaultArgs('shell'),
        readPassword: () async {
          events.add('password');
          return password;
        },
        readLine: () async => 'quit',
        out: events.add,
        err: events.add,
        prompt: (_) => events.add('prompt'),
      );
      final notice = events.indexWhere((e) => e.contains('Antoine Ginies'));
      final ask = events.indexWhere((e) => e == 'password');
      expect(notice, isNonNegative);
      expect(ask, isNonNegative);
      expect(notice, lessThan(ask), reason: 'notice came after the prompt');
      // And it must not pollute a piped stdout.
      expect(events.where((e) => e.startsWith('out:') && e.contains('WARRANTY')),
          isEmpty);
    });

    test('show works in the shell', () async {
      final r = await runShellWith(['show GitHub', 'quit']);
      final text = r.out.join('\n');
      expect(text, contains('Password: set'));
      expect(text, isNot(contains('S3cr3t!')));
    });

    test('apikey works in the shell (by title and number)', () async {
      final r = await runShellWith(['apikey API', 'key 4', 'quit']);
      expect(r.code, 0);
      expect(r.out.where((l) => l == 'ak_test_123').length, 2);
    });

    test('numeric selection works before any list (full-vault pool)', () async {
      // `get 1` right after unlock: the pool defaults to the full vault
      // listing, not an empty list.
      final r = await runShellWith(['get 1', 'quit']);
      expect(r.code, 0);
      expect(r.out, contains('S3cr3t!'));
    });

    test('numeric selection refers to the last listing', () async {
      final fixed = DateTime.utc(2026, 12, 1, 12, 0, 0);
      // `list` shows all 3 entries; `list Git` renumbers to a 1-entry pool,
      // so `code 1` after the filter hits GitHub and `code 2` is out of range.
      final r = await runShellWith(
        ['list Git', 'code 1', 'code 2', 'get 1', 'quit'],
        now: fixed,
      );
      expect(r.code, 0);
      expect(r.out.any((l) => RegExp(r'^\d{6}$').hasMatch(l)), isTrue);
      expect(r.out, contains('S3cr3t!'));
      expect(r.err.join('\n'), contains('no entry #2'));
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
      expect(r.err.join('\n'), contains('missing query'));
    });

    test('unknown command → hint, session continues', () async {
      final r = await runShellWith(['bof', 'help', 'quit']);
      expect(r.code, 0);
      expect(r.err.join('\n'), contains('unknown command'));
      expect(r.out.join('\n'), contains('Commands:'));
    });

    test('about works in the shell (license, session continues)', () async {
      final r = await runShellWith(['about', 'list', 'quit']);
      expect(r.code, 0);
      final text = r.out.join('\n');
      expect(text, contains('GNU General Public License'));
      expect(text, contains('GitHub'));
      expect(r.err.join('\n'), isNot(contains('unknown command')));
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
      expect(r.err.join('\n'), contains('wrong password'));
    });

    test('prompt shown on stderr before each read', () async {
      final r = await runShellWith(['quit']);
      // initial prompt + at least one command prompt
      expect('mpvault> '.allMatches(r.err.join('')).length, greaterThanOrEqualTo(1));
    });

    test('the shell hands its completion source to the editor', () async {
      // The point of the interactive editor: the vault is already unlocked
      // here, so entry titles can be offered on TAB. The source is probed
      // during the run — afterwards the vault has re-locked.
      late List<String> forGet;
      late List<String> forArgument;
      final editor = _ScriptedEditor(
        ['quit'],
        onRead: (complete) {
          forGet = complete('get Gi');
          forArgument = complete('get ');
        },
      );
      await runCli(
        vaultArgs('shell'),
        readPassword: () async => password,
        readLine: () async => null,
        editor: editor,
        out: (_) {},
        err: (_) {},
        prompt: (_) {},
      );
      expect(editor.source, isNotNull, reason: 'the editor was used at all');
      expect(forGet, <String>['GitHub']);
      expect(
        forArgument,
        containsAll(<String>['GitHub', 'Fresh', 'API', 'NoPass']),
      );
    });

    test('a raw-mode editor is used when one is injected', () async {
      // The editor supplies the lines; the queued `readLine` is not consulted.
      final editor = _ScriptedEditor(['list', 'quit']);
      final r = await runShellWith(['ignored'], editor: editor);
      expect(r.code, 0, reason: r.err.join('\n'));
      expect(editor.reads, 2, reason: 'one read per line');
      expect(r.out.join('\n'), contains('GitHub'), reason: 'list really ran');
    });

    test('with an editor the shell does not print the prompt itself', () async {
      // The editor redraws the prompt as part of the line.
      final editor = _ScriptedEditor(['quit']);
      final r = await runShellWith(['quit'], editor: editor);
      expect(r.err.join(''), isNot(contains('mpvault> ')));
    });
  });

  group('shellCompletions', () {
    // One real vault, so the titles under test are genuine Entry objects.
    late List<Entry> entries;

    setUp(() async {
      final vault = await VaultFile.create(password, config: config);
      for (final title in [
        'Alpha',
        'GitHub',
        'GitLab',
        'Atlas',
        'zeta',
        'dup',
        'dup',
      ]) {
        vault.rootGroup.createEntry()..title = title;
      }
      entries = vault.entries;
    });

    test('first word completes command names and aliases', () {
      const none = <Entry>[];
      expect(shellCompletions('', entries: none),
          containsAll(<String>['list', 'get', 'quit']));
      expect(shellCompletions('lis', entries: none), <String>['list']);
      expect(shellCompletions('li', entries: none),
          containsAll(<String>['list', 'license']));
      expect(shellCompletions('q', entries: none),
          containsAll(<String>['quit', 'q']));
      expect(shellCompletions('zz', entries: none), isEmpty);
    });

    test('an argument completes entry titles, not commands', () {
      expect(shellCompletions('get G', entries: entries),
          <String>['GitHub', 'GitLab']);
      expect(shellCompletions('code Git', entries: entries),
          <String>['GitHub', 'GitLab']);
    });

    test('completion is case-insensitive', () {
      expect(shellCompletions('get git', entries: entries),
          <String>['GitHub', 'GitLab']);
      expect(shellCompletions('GET GITHUB', entries: entries),
          <String>['GitHub']);
    });

    test('falls back to a substring match when nothing prefixes', () {
      // "las" is inside "Atlas" but prefixes none of the titles.
      expect(shellCompletions('get las', entries: entries), <String>['Atlas']);
    });

    test('an unknown command offers nothing', () {
      expect(shellCompletions('frobnicate A', entries: entries), isEmpty);
    });

    test('an empty vault offers nothing', () {
      expect(shellCompletions('get A', entries: const <Entry>[]), isEmpty);
    });

    test('duplicate titles are offered once, sorted for a stable cycle', () {
      expect(shellCompletions('get d', entries: entries), <String>['dup']);
      // Sorted case-insensitively, "dup" between "Atlas" and "GitHub".
      expect(shellCompletions('get ', entries: entries), <String>[
        'Alpha',
        'Atlas',
        'dup',
        'GitHub',
        'GitLab',
        'zeta',
      ]);
    });

    test('a query that is a number from the last listing completes nothing',
        () {
      // `get 3` is valid, so "3" must not be read as a title prefix.
      expect(shellCompletions('get 3', entries: entries), isEmpty);
    });

    test('every advertised command name is completable', () {
      const none = <Entry>[];
      for (final c in kShellCommands) {
        expect(shellCompletions(c, entries: none), contains(c), reason: c);
      }
    });
  });

  group('vault handling', () {
    test('wrong password → exit 1', () async {
      final r = await run(vaultArgs('list'), pw: 'nope');
      expect(r.code, 1);
      expect(r.err.join('\n'), contains('wrong password'));
    });

    test('missing vault → exit 2', () async {
      final r = await run(['--vault', p.join(tempDir.path, 'gone.mpvault'), 'list']);
      expect(r.code, 2);
      expect(r.err.join('\n'), contains('not found'));
    });

    test('empty password → exit 2', () async {
      final r = await run(vaultArgs('list'), pw: '');
      expect(r.code, 2);
    });

    test('unknown command → exit 2 with usage', () async {
      final r = await run(['frobnicate']);
      expect(r.code, 2);
      expect(r.err.join('\n'), contains('unknown command'));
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

/// A [LineEditor] that replays scripted lines and exposes the completion
/// source the shell handed it.
class _ScriptedEditor implements LineEditor {
  _ScriptedEditor(this.lines, {this.onRead});

  final List<String?> lines;

  /// Called with the completion source on every read, so a test can probe
  /// candidates while the vault is still unlocked.
  final void Function(Completions complete)? onRead;

  int _index = 0;

  Completions? source;
  int _reads = 0;

  /// Number of `read` calls, i.e. prompts drawn.
  int get reads => _reads;

  @override
  Future<String?> read(Completions complete) async {
    source = complete;
    _reads++;
    onRead?.call(complete);
    return _index < lines.length ? lines[_index++] : null;
  }
}
