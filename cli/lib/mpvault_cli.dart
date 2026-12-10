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

/// Classic GPL notice, shown at the top of the usage and of the shell.
const String _notice = '''
Copyright (C) 2025-2026  Antoine Ginies
This program comes with ABSOLUTELY NO WARRANTY; for details type 'about'.
This is free software, and you are welcome to redistribute it
under certain conditions; type 'about' for details.''';

String get _about => '''
$_notice

mpvault — MagicPassword command-line interface.

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program.  If not, see <https://www.gnu.org/licenses/>.
''';

String get _usage => '''
$_notice

Usage: mpvault <command> [options]

Commands:
  list [query]      List entries, numbered (title, username, URL).
                    Aliases: ls, find, search.
  get <query>       Print the password of the matching entry.
  apikey <query>    Print the entry's API key (aliases: key).
  code <query>      Print the entry's current TOTP code (error if none).
  show <query>      Show entry details (secrets masked; notes as-is).
  shell             Interactive mode: unlock ONCE, then run commands
                    (list / get / apikey / code / show) until `quit`.
                    Bare `mpvault` on a terminal starts the shell.
  about             License and copyright details.

<query> is a number from `list`, an exact title, or a search term
(e.g. `mpvault list git` then `mpvault code 2` in the shell).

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

/// Resolves a query to ONE entry. A **number** selects by position in
/// [listed] (the last displayed list, or the whole vault when null) — this
/// pairs with the numbered `list` output. Otherwise: exact title match
/// first, then [UnlockedVault.search]; ambiguity → numbered candidates and
/// exit code 3.
///
/// Returns the exit code of [action] (the entry is unique, the action
/// decides success).
Future<int> resolveEntry(
  UnlockedVault vault,
  String query,
  Sink err,
  int Function(Entry entry) action, {
  List<Entry>? listed,
}) async {
  final query_ = query.trim();
  if (query_.isEmpty) {
    err('mpvault: empty query.');
    return 2;
  }

  // Numeric selection: `get 3` → the 3rd entry of the current listing.
  final number = int.tryParse(query_);
  if (number != null) {
    final pool = listed ?? vault.entries;
    if (number < 1 || number > pool.length) {
      err('mpvault: no entry #$number (list has ${pool.length}).');
      return 4;
    }
    return action(pool[number - 1]);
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
    // Candidates are numbered by their position in the pool numeric
    // selection uses (last listing in the shell, full vault otherwise) —
    // NOT by their rank in this candidate list, which would not match
    // `get <n>`.
    final pool = listed ?? vault.entries;
    for (var i = 0; i < matches.length && i < 20; i++) {
      final e = matches[i];
      final pos = pool.indexOf(e) + 1;
      err('  ${pos > 0 ? '$pos.' : '-'} ${e.title} (${e.username})');
    }
    if (matches.length > 20) {
      err('  ... and ${matches.length - 20} more.');
    }
    err('mpvault: refine the query, or use a number from `list`.');
    return 3;
  }
  return action(matches.single);
}

/// `list`: one numbered line per entry — N. title, username, URL (titles
/// aligned). The numbers feed numeric selection: `get 3`, `code 3`, etc.
/// Returns the listed entries (for numeric selection in the shell).
Future<List<Entry>> cmdList(
  UnlockedVault vault,
  String query,
  Sink out, {
  Palette palette = const Palette(),
}) async {
  final entries = query.isEmpty ? vault.entries : vault.search(query);
  if (entries.isEmpty) {
    out('(no entries)');
    return const [];
  }
  final titles = entries
      .map((e) => e.title.isEmpty ? '(untitled)' : e.title)
      .toList();
  // Display width (not `length`): CJK/emoji titles occupy two terminal
  // columns, so `length`-based padding would misalign the column.
  final titleWidth =
      titles.map(_displayWidth).reduce((a, b) => a > b ? a : b);
  final numberWidth = '${entries.length}'.length;
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    final number = '${i + 1}'.padLeft(numberWidth);
    final padded =
        titles[i] + ' ' * (titleWidth - _displayWidth(titles[i]));
    final parts = <String>[
      '${palette.dim('$number.')} ${palette.bold(padded)}',
      if (e.username.isNotEmpty) e.username,
      if (e.url.isNotEmpty) palette.dim(e.url),
    ];
    out(parts.where((p) => p.isNotEmpty).join(' · '));
  }
  return entries;
}

/// `show`: entry details on stdout — password and 2FA are NEVER printed
/// (only reported as set/unset). Notes ARE printed verbatim: do not store
/// secrets there if `show` output must stay secret-free.
Future<int> cmdShow(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  Palette palette = const Palette(),
  List<Entry>? listed,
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
  final hasApiKey = entry.apiKey.isNotEmpty;
  out('${palette.bold('API key:')}  ${hasApiKey ? palette.green('set') : 'none'}');
  if (entry.notes.isNotEmpty) {
    out('${palette.bold('Notes:')}');
    for (final line in const LineSplitter().convert(entry.notes)) {
      out('  $line');
    }
  }
  // Reveal hint: prefer the number from the listing numeric selection
  // works with (last listing in the shell, full vault otherwise); a bare
  // title would break for titles with spaces, so quote it as fallback.
  final pool = listed ?? vault.entries;
  final pos = pool.indexOf(entry);
  final hint =
      pos >= 0 ? 'mpvault get ${pos + 1}' : 'mpvault get "$title"';
  out(palette.dim('Use `$hint` to reveal the password.'));
  return 0;
}, listed: listed);

/// `get`: the plaintext password on stdout (one line). Exit 5 if the entry
/// has none. The password is printed raw — no styling, copy-paste safe.
Future<int> cmdGet(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  List<Entry>? listed,
}) => resolveEntry(vault, query, err, (entry) {
  final password = entry.password;
  if (password == null || password.isEmpty) {
    err("mpvault: this entry has no password.");
    return 5;
  }
  out(password);
  return 0;
}, listed: listed);

/// `apikey`: the entry's API key on stdout (one line, raw — copy-paste
/// safe). Exit 5 if the entry has none.
Future<int> cmdApiKey(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  List<Entry>? listed,
}) => resolveEntry(vault, query, err, (entry) {
  final apiKey = entry.apiKey;
  if (apiKey.isEmpty) {
    err('mpvault: this entry has no API key.');
    return 5;
  }
  out(apiKey);
  return 0;
}, listed: listed);

/// `code`: the current TOTP code (or the code at instant [now], for tests)
/// on stdout.
Future<int> cmdCode(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  DateTime? now,
  List<Entry>? listed,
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
}, listed: listed);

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
      return withVault(vaultPath, readPassword, err, (v) async {
        await cmdList(v, query, out, palette: palette);
        return 0;
      });
    case 'get':
      if (query.trim().isEmpty) {
        err('mpvault get: missing query (title, number or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdGet(v, query, out, err));
    case 'code':
      if (query.trim().isEmpty) {
        err('mpvault code: missing query (title, number or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdCode(v, query, out, err, now: now?.call()));
    case 'apikey':
    case 'key':
      if (query.trim().isEmpty) {
        err('mpvault apikey: missing query (title, number or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdApiKey(v, query, out, err));
    case 'show':
      if (query.trim().isEmpty) {
        err('mpvault show: missing query (title, number or search).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdShow(v, query, out, err, palette: palette));
    case 'about':
    case 'license':
      out(_about);
      return 0;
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
  // Last displayed listing: numeric selection (`get 3`) refers to it.
  // Before the first `list`, it defaults to the full vault — same pool as
  // numeric selection outside the shell, so `get 3` works right away.
  var listed = vault.entries;
  final count = vault.entries.length;
  out(_notice);
  out('${palette.green('Vault unlocked')} — '
      '${palette.bold('$count')} ${count == 1 ? 'entry' : 'entries'}. '
      'Type ${palette.bold('help')} for commands, '
      '${palette.bold('about')} for license, '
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
        listed = await cmdList(vault, arg, out, palette: palette);
      case 'get':
        if (arg.trim().isEmpty) {
          err('mpvault: get — missing query (title, number or search).');
        } else {
          await cmdGet(vault, arg, out, err, listed: listed);
        }
      case 'code':
        if (arg.trim().isEmpty) {
          err('mpvault: code — missing query (title, number or search).');
        } else {
          await cmdCode(vault, arg, out, err, now: now?.call(), listed: listed);
        }
      case 'apikey':
      case 'key':
        if (arg.trim().isEmpty) {
          err('mpvault: apikey — missing query (title, number or search).');
        } else {
          await cmdApiKey(vault, arg, out, err, listed: listed);
        }
      case 'show':
        if (arg.trim().isEmpty) {
          err('mpvault: show — missing query (title, number or search).');
        } else {
          await cmdShow(vault, arg, out, err, palette: palette, listed: listed);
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
  ${palette.bold('list [filter]')}     list entries, numbered (aliases: ls, find, search)
  ${palette.bold('get <query>')}       print the password
  ${palette.bold('apikey <query>')}    print the API key (alias: key)
  ${palette.bold('code <query>')}      print the current TOTP code
  ${palette.bold('show <query>')}      show entry details (secrets masked, notes shown)
  ${palette.bold('help')}              this help
  ${palette.bold('about')}             license and copyright details
  ${palette.bold('quit')}              lock the vault and exit (aliases: exit, q)

<query> is a number from the last `list`, an exact title, or a search
term — e.g. `list git` then `code 2`.''';

/// Approximate display width of [s] in terminal columns: East-Asian wide
/// characters and emoji count as 2 (most terminals render them double-width).
/// Enough to align the `list` title column with CJK/emoji titles.
int _displayWidth(String s) {
  var width = 0;
  for (final r in s.runes) {
    width += _isWideRune(r) ? 2 : 1;
  }
  return width;
}

bool _isWideRune(int r) =>
    (r >= 0x1100 && r <= 0x115F) || // Hangul Jamo
    (r >= 0x2E80 && r <= 0x303E) || // CJK Radicals … CJK Symbols
    (r >= 0x3041 && r <= 0x33FF) || // Hiragana … CJK Compatibility
    (r >= 0x3400 && r <= 0x4DBF) || // CJK Unified Ideographs Ext-A
    (r >= 0x4E00 && r <= 0x9FFF) || // CJK Unified Ideographs
    (r >= 0xA000 && r <= 0xA4CF) || // Yi
    (r >= 0xAC00 && r <= 0xD7A3) || // Hangul Syllables
    (r >= 0xF900 && r <= 0xFAFF) || // CJK Compatibility Ideographs
    (r >= 0xFE30 && r <= 0xFE4F) || // CJK Compatibility Forms
    (r >= 0xFF00 && r <= 0xFF60) || // Fullwidth Forms
    (r >= 0xFFE0 && r <= 0xFFE6) ||
    (r >= 0x1F300 && r <= 0x1F64F) || // Emoji (symbols, pictographs…)
    (r >= 0x1F900 && r <= 0x1F9FF) || // Emoji Supplemental
    (r >= 0x20000 && r <= 0x3FFFD); // CJK Ext-B and beyond
