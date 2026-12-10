/// `mpvault` CLI logic — pure Dart, testable without a process.
///
/// [runCli] is the single entry point: it receives the arguments, a password
/// reader (stdin in production, injected in tests) and output sinks, and
/// returns a POSIX exit code. The vault key is **always locked** before
/// returning (automatic locking: the CLI is an ephemeral process, nothing
/// stays in memory).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

/// Minimal output sink (stdout/stderr injectable in tests).
typedef Sink = void Function(String line);

/// Password reader: reads ONE line from stdin (or injected in tests).
typedef PasswordReader = Future<String> Function();

/// Line reader for interactive mode: `null` = end of input (EOF).
typedef LineReader = Future<String?> Function();

/// Result of [runCli]: the process exit code.
typedef RunCli = Future<int> Function(List<String> args);

/// ANSI styling, enabled only on a real terminal without `NO_COLOR`.
/// Secrets printed on stdout (passwords) are NEVER styled: copy-paste
/// safety first.
class Palette {
  const Palette({this.enabled = false});

  /// Enabled when stdout is a TTY and `NO_COLOR` is unset/empty.
  ///
  /// Uses [stdioType] rather than `stdout.hasTerminal`: the latter is
  /// unreliable on some Dart SDK builds (reports false on a real pty).
  factory Palette.fromEnvironment(Map<String, String> environment) {
    var isTty = false;
    try {
      isTty = stdioType(stdout) == StdioType.terminal;
    } on FileSystemException {
      isTty = false;
    }
    return Palette(
      enabled: isTty && environment['NO_COLOR']?.isNotEmpty != true,
    );
  }

  final bool enabled;

  String _wrap(String code, String text) =>
      enabled && text.isNotEmpty ? '\x1B[${code}m$text\x1B[0m' : text;

  String bold(String text) => _wrap('1', text);
  String dim(String text) => _wrap('2', text);
  String green(String text) => _wrap('32', text);
  String red(String text) => _wrap('31', text);
  String cyan(String text) => _wrap('36', text);
}

/// Builds the argument parser shared by all commands.
ArgParser buildParser() {
  return ArgParser()
    ..addOption(
      'vault',
      abbr: 'v',
      help: 'Vault file path (default: the app XDG location).',
    )
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Show help.',
    );
}

String get _usage => '''
Usage: mpvault <command> [options]

Commands:
  list [query]      List entries (title, username, URL).
                    Aliases: ls, find, search.
  get <query>       Print the password of the matching entry.
  code <query>      Print the entry's current TOTP code (error if none).
  show <query>      Show entry details (no secret is revealed).
  shell             Interactive mode: unlock ONCE, then run commands
                    (list / get / code / show) until `quit`.
                    Bare `mpvault` on a terminal starts the shell.

Options:
${buildParser().usage}

The master password is read from stdin (never as a command-line argument:
it would end up in the shell history). The key is locked when the process
exits.
''';

/// Opens the vault [path] with the password read via [readPassword], runs
/// [action], locks the vault (even on error) and returns the exit code of
/// [action].
Future<int> withVault(
  String? path,
  PasswordReader readPassword,
  Sink err,
  Future<int> Function(UnlockedVault vault) action,
) async {
  final vaultPath = path ?? defaultVaultPath(Platform.environment);
  if (vaultPath == null) {
    err('mpvault: cannot determine the default vault '
        '(HOME/XDG_DATA_HOME missing) — use --vault.');
    return 2;
  }
  final file = File(vaultPath);
  if (!file.existsSync()) {
    err('mpvault: vault not found: $vaultPath');
    return 2;
  }

  final password = await readPassword();
  if (password.isEmpty) {
    err('mpvault: empty password.');
    return 2;
  }

  UnlockedVault? vault;
  try {
    final bytes = await file.readAsBytes();
    vault = await VaultFile.open(bytes, password);
  } on WrongPasswordException catch (_) {
    err('mpvault: wrong password.');
    return 1;
  } on CorruptVaultException catch (e) {
    err('mpvault: unreadable vault: ${e.message}');
    return 1;
  } on UnsupportedVaultException catch (e) {
    err('mpvault: unsupported format: ${e.message}');
    return 1;
  } catch (e) {
    err('mpvault: cannot open vault: $e');
    return 1;
  }

  try {
    return await action(vault);
  } finally {
    // Automatic locking: the derived key is zeroed no matter what happens
    // (error, exception, success).
    if (!vault.isLocked) vault.lock();
  }
}

/// Reads the password from stdin: prompt on stderr, input **masked** (no
/// echo) when stdin is a tty.
///
/// On a pipe (`echo … | mpvault …`) there is no echo to disable: the prompt
/// is still shown (stderr) to signal that stdin is awaited, then the line is
/// read as-is. The password never goes through stdout (reserved for results)
/// nor stderr (prompt only).
Future<String> readPasswordFromStdin() async {
  final lines = stdinLineStream();
  try {
    return await readPasswordFromReader(lines.read);
  } finally {
    await lines.cancel();
  }
}

/// Stdin line stream: ONE single subscription, consumed sequentially
/// (master password THEN shell commands), with [cancel] to release the
/// subscription — otherwise it keeps the event loop alive and the process
/// would not exit after `quit`.
({LineReader read, Future<void> Function() cancel}) stdinLineStream() {
  late final StreamIterator<String> iterator;
  iterator = StreamIterator<String>(
    stdin
        .transform(const SystemEncoding().decoder)
        .transform(const LineSplitter()),
  );
  return (
    read: () async => await iterator.moveNext() ? iterator.current : null,
    cancel: iterator.cancel,
  );
}

/// Disposable stdin line reader (see [stdinLineStream] for the cancellable
/// version).
LineReader stdinLineReader() => stdinLineStream().read;

/// Reads the password via [readLine]: prompt on stderr, terminal echo
/// disabled during input when stdin is a tty.
Future<String> readPasswordFromReader(LineReader readLine) async {
  // Masking: disable tty echo when possible. `echoMode` throws on a
  // non-terminal input (pipe) or unsupported platform — in which case we
  // read normally.
  var hidden = false;
  try {
    if (stdin.echoMode) {
      stdin.echoMode = false;
      hidden = true;
    }
  } catch (_) {
    hidden = false;
  }

  // Prompt on stderr: stdout stays reserved for results (pipe-safe).
  stderr.write('Master password: ');
  try {
    return (await readLine()) ?? '';
  } finally {
    if (hidden) {
      // The user hit Enter without echo: the terminal did not render the
      // newline — reprint it before handing control back to the shell.
      stderr.write('\n');
      try {
        stdin.echoMode = true;
      } catch (_) {
        // Best effort: the process is ephemeral, the tty will be restored.
      }
    }
  }
}

/// Resolves a query to ONE entry: exact title match first, then
/// [UnlockedVault.search]; ambiguity → list candidates and exit code 3.
/// Returns the exit code of [action] (the entry is unique, the action
/// decides success).
Future<int> resolveEntry(
  UnlockedVault vault,
  String query,
  Sink err,
  int Function(Entry entry) action,
) async {
  final query_ = query.trim();
  if (query_.isEmpty) {
    err('mpvault: empty query.');
    return 2;
  }
  final all = vault.entries;
  final exact = all
      .where((e) => e.title.toLowerCase() == query_.toLowerCase())
      .toList();
  final matches = exact.isNotEmpty ? exact : vault.search(query_);
  if (matches.isEmpty) {
    err('mpvault: no entry matching "$query_".');
    return 4;
  }
  if (matches.length > 1) {
    err('mpvault: "$query_" is ambiguous:');
    for (final e in matches.take(20)) {
      err('  - ${e.title} (${e.username})');
    }
    return 3;
  }
  return action(matches.single);
}

/// `list`: one line per entry — title, username, URL (titles aligned).
Future<int> cmdList(
  UnlockedVault vault,
  String query,
  Sink out, {
  Palette palette = const Palette(),
}) async {
  final entries = query.isEmpty ? vault.entries : vault.search(query);
  if (entries.isEmpty) {
    out('(no entries)');
    return 0;
  }
  final titles = entries
      .map((e) => e.title.isEmpty ? '(untitled)' : e.title)
      .toList();
  final width = titles.map((t) => t.length).reduce((a, b) => a > b ? a : b);
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    final parts = <String>[
      palette.bold(titles[i].padRight(width)),
      if (e.username.isNotEmpty) e.username,
      if (e.url.isNotEmpty) palette.dim(e.url),
    ];
    out(parts.where((p) => p.isNotEmpty).join(' · '));
  }
  return 0;
}

/// `show`: entry details on stdout — secrets are NEVER printed (password
/// and 2FA are only reported as set/unset).
Future<int> cmdShow(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  Palette palette = const Palette(),
}) => resolveEntry(vault, query, err, (entry) {
  final title = entry.title.isEmpty ? '(untitled)' : entry.title;
  out('${palette.bold('Title:')}    $title');
  if (entry.username.isNotEmpty) {
    out('${palette.bold('Username:')} ${entry.username}');
  }
  if (entry.url.isNotEmpty) out('${palette.bold('URL:')}      ${entry.url}');
  final hasPassword = entry.password != null && entry.password!.isNotEmpty;
  out('${palette.bold('Password:')} '
      '${hasPassword ? palette.green('set') : 'none'}');
  final hasOtp = entry.otpAuth != null && entry.otpAuth!.isNotEmpty;
  out('${palette.bold('2FA:')}      ${hasOtp ? palette.green('yes') : 'no'}');
  if (entry.notes.isNotEmpty) {
    out('${palette.bold('Notes:')}');
    for (final line in const LineSplitter().convert(entry.notes)) {
      out('  $line');
    }
  }
  out(palette.dim('Use `mpvault get $title` to reveal the password.'));
  return 0;
});

/// `get`: the plaintext password on stdout (one line). Exit 5 if the entry
/// has none. The password is printed raw — no styling, copy-paste safe.
Future<int> cmdGet(UnlockedVault vault, String query, Sink out, Sink err) =>
    resolveEntry(vault, query, err, (entry) {
      final password = entry.password;
      if (password == null || password.isEmpty) {
        err("mpvault: this entry has no password.");
        return 5;
      }
      out(password);
      return 0;
    });

/// `code`: the current TOTP code (or the code at instant [now], for tests)
/// on stdout.
Future<int> cmdCode(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  DateTime? now,
}) => resolveEntry(vault, query, err, (entry) {
  final otp = entry.otpAuth;
  if (otp == null || otp.isEmpty) {
    err("mpvault: this entry has no 2FA (TOTP) code.");
    return 5;
  }
  final OtpAuth parsed;
  try {
    parsed = OtpAuth.parse(otp);
  } on FormatException catch (_) {
    err('mpvault: unreadable otpauth string for this entry.');
    return 1;
  }
  out(now == null ? parsed.code() : parsed.codeAt(now));
  return 0;
});

/// CLI entry point. Returns the POSIX exit code:
/// 0 success, 1 vault/read error, 2 usage/missing arguments,
/// 3 ambiguous query, 4 entry not found, 5 secret absent from the entry.
Future<int> runCli(
  List<String> args, {
  required PasswordReader readPassword,
  required Sink out,
  required Sink err,
  DateTime? Function()? now,
  LineReader? readLine,
  void Function(String prompt)? prompt,
  Palette palette = const Palette(),
}) async {
  final parser = buildParser();
  ArgResults parsed;
  try {
    parsed = parser.parse(args);
  } on FormatException catch (e) {
    err(palette.red('mpvault: ${e.message}'));
    err(_usage);
    return 2;
  }

  // No sub-commands registered in the parser: the first non-option argument
  // is the command name, the rest is its query.
  final rest = parsed.rest;
  final command = rest.isEmpty ? null : rest.first;
  if (parsed['help'] as bool || command == null) {
    out(_usage);
    return parsed['help'] as bool ? 0 : 2;
  }

  final vaultPath = parsed['vault'] as String?;
  final query = rest.skip(1).join(' ');
  switch (command) {
    case 'list':
    case 'ls':
    case 'find':
    case 'search':
      return withVault(vaultPath, readPassword, err, (v) => cmdList(v, query, out, palette: palette));
    case 'get':
      if (query.trim().isEmpty) {
        err('mpvault get: missing query (title or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdGet(v, query, out, err));
    case 'code':
      if (query.trim().isEmpty) {
        err('mpvault code: missing query (title or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdCode(v, query, out, err, now: now?.call()));
    case 'show':
      if (query.trim().isEmpty) {
        err('mpvault show: missing query (title or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdShow(v, query, out, err, palette: palette));
    case 'shell':
      return withVault(
        vaultPath,
        readPassword,
        err,
        (v) => runShell(
          v,
          readLine: readLine ?? stdinLineReader(),
          out: out,
          err: err,
          now: now,
          prompt: prompt,
          palette: palette,
        ),
      );
    default:
      err(palette.red('mpvault: unknown command "$command".'));
      err(_usage);
      return 2;
  }
}

/// Interactive mode: the vault is already unlocked (master password entered
/// once), then commands run until `quit` or EOF. Locking is still handled by
/// [withVault] (finally).
Future<int> runShell(
  UnlockedVault vault, {
  required LineReader readLine,
  required Sink out,
  required Sink err,
  DateTime? Function()? now,
  void Function(String prompt)? prompt,
  Palette palette = const Palette(),
}) async {
  // Prompt WITHOUT newline (raw write, defaults to stderr): the `err` sink
  // of tests/production appends \n, which would break the display.
  final writePrompt = prompt ?? stderr.write;
  final count = vault.entries.length;
  out('${palette.green('Vault unlocked')} — '
      '${palette.bold('$count')} ${count == 1 ? 'entry' : 'entries'}. '
      'Type ${palette.bold('help')} for commands, '
      '${palette.bold('quit')} to exit.');
  while (true) {
    writePrompt(palette.cyan('mpvault> '));
    final line = await readLine();
    if (line == null) {
      // EOF: hand control back (the vault is locked by withVault).
      writePrompt('\n');
      return 0;
    }
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final parts = trimmed.split(RegExp(r'\s+'));
    final cmd = parts.first;
    final arg = parts.skip(1).join(' ');
    switch (cmd) {
      case 'list':
      case 'ls':
      case 'find':
      case 'search':
        await cmdList(vault, arg, out, palette: palette);
      case 'get':
        if (arg.trim().isEmpty) {
          err('mpvault: get — missing query (title or search).');
        } else {
          await cmdGet(vault, arg, out, err);
        }
      case 'code':
        if (arg.trim().isEmpty) {
          err('mpvault: code — missing query (title or search).');
        } else {
          await cmdCode(vault, arg, out, err, now: now?.call());
        }
      case 'show':
        if (arg.trim().isEmpty) {
          err('mpvault: show — missing query (title or search).');
        } else {
          await cmdShow(vault, arg, out, err, palette: palette);
        }
      case 'help':
      case '?':
        out(_shellHelp(palette));
      case 'quit':
      case 'exit':
      case 'q':
        out(palette.dim('Vault locked. Bye.'));
        return 0;
      default:
        err(palette.red('mpvault: unknown command "$cmd" — type "help".'));
    }
  }
}

String _shellHelp(Palette palette) => '''
Commands:
  ${palette.bold('list [filter]')}     list entries (aliases: ls, find, search)
  ${palette.bold('get <title>')}      print the password
  ${palette.bold('code <title>')}     print the current TOTP code
  ${palette.bold('show <title>')}     show entry details (no secret revealed)
  ${palette.bold('help')}             this help
  ${palette.bold('quit')}             lock the vault and exit (aliases: exit, q)''';