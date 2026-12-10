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

import 'palette.dart';
import 'terminal_editor.dart';

export 'palette.dart';
export 'terminal_editor.dart';

/// Minimal output sink (stdout/stderr injectable in tests).
typedef Sink = void Function(String line);

/// Password reader: reads ONE line from stdin (or injected in tests).
typedef PasswordReader = Future<String> Function();

/// Line reader for interactive mode: `null` = end of input (EOF).
typedef LineReader = Future<String?> Function();

/// Result of [runCli]: the process exit code.
typedef RunCli = Future<int> Function(List<String> args);

/// Builds the argument parser shared by all commands.
ArgParser buildParser() {
  return ArgParser()
    ..addOption(
      'vault',
      abbr: 'v',
      help: 'Vault file path (default: MAGICPASSWORD_VAULT, then the '
            'platform default location).',
    )
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Show help.',
    );
}

/// Completion scripts for `mpvault completion <shell>`.
///
/// Completion is **static**: commands, options and file paths for `--vault`.
/// Entry titles are never completed — that would require unlocking the vault
/// (master password) on every TAB press, which is neither possible nor
/// wanted. [shell] is matched case-insensitively; `null` when unsupported.
String? completionScript(String shell) {
  switch (shell.trim().toLowerCase()) {
    case 'bash':
      return _bashCompletion;
    case 'zsh':
      return _zshCompletion;
    case 'fish':
      return _fishCompletion;
    default:
      return null;
  }
}

const String _bashCompletion = r'''# mpvault bash completion — source this file, or install it:
#   mpvault completion bash > ~/.local/share/bash-completion/completions/mpvault
_mpvault() {
  local cur prev
  cur="${COMP_WORDS[COMP_CWORD]}"
  prev="${COMP_WORDS[COMP_CWORD-1]}"
  local commands="list ls find search get apikey key code show shell about license completion"

  # --vault / -v take a file path.
  case "$prev" in
    -v|--vault)
      COMPREPLY=( $(compgen -f -- "$cur") )
      return 0
      ;;
  esac

  if [[ "$cur" == -* ]]; then
    COMPREPLY=( $(compgen -W "-v --vault -h --help" -- "$cur") )
  elif [ "$COMP_CWORD" -eq 1 ]; then
    COMPREPLY=( $(compgen -W "$commands" -- "$cur") )
  else
    # <query> is free text (number, exact title or search term): no completion.
    COMPREPLY=()
  fi
  return 0
}
complete -F _mpvault mpvault''';

const String _zshCompletion = r'''#compdef mpvault
# mpvault zsh completion — install it in your fpath:
#   mpvault completion zsh > "${fpath[1]}/_mpvault"
# (then open a new shell), or source this file directly.
_mpvault() {
  local -a commands
  commands=(
    'list:list entries numbered'
    'ls:alias for list'
    'find:alias for list'
    'search:alias for list'
    'get:print the password of an entry'
    'apikey:print the API key of an entry'
    'key:alias for apikey'
    'code:print the current TOTP code'
    'show:show entry details, secrets masked'
    'shell:interactive mode, unlock once then run commands'
    'about:license and copyright details'
    'license:alias for about'
    'completion:print a shell completion script'
  )
  if (( CURRENT == 2 )); then
    _describe -t commands 'mpvault command' commands
    return
  fi
  case "${words[CURRENT-1]}" in
    -v|--vault) _files; return ;;
  esac
  if [[ "${words[CURRENT]}" == -* ]]; then
    compadd -- -v --vault -h --help
    return
  fi
  # <query> is free text (number, exact title or search term): no completion.
}
# Register when sourced directly; fpath autoload uses the #compdef header.
compdef _mpvault mpvault 2>/dev/null || true''';

const String _fishCompletion = r'''# mpvault fish completion — install it:
#   mpvault completion fish > ~/.config/fish/completions/mpvault.fish
complete -c mpvault -f -n '__fish_use_subcommand' -a list -d 'list entries, numbered'
complete -c mpvault -f -n '__fish_use_subcommand' -a ls -d 'alias for list'
complete -c mpvault -f -n '__fish_use_subcommand' -a find -d 'alias for list'
complete -c mpvault -f -n '__fish_use_subcommand' -a search -d 'alias for list'
complete -c mpvault -f -n '__fish_use_subcommand' -a get -d 'print the password of an entry'
complete -c mpvault -f -n '__fish_use_subcommand' -a apikey -d 'print the API key of an entry'
complete -c mpvault -f -n '__fish_use_subcommand' -a key -d 'alias for apikey'
complete -c mpvault -f -n '__fish_use_subcommand' -a code -d 'print the current TOTP code'
complete -c mpvault -f -n '__fish_use_subcommand' -a show -d 'show entry details, secrets masked'
complete -c mpvault -f -n '__fish_use_subcommand' -a shell -d 'interactive mode, unlock once then run commands'
complete -c mpvault -f -n '__fish_use_subcommand' -a about -d 'license and copyright details'
complete -c mpvault -f -n '__fish_use_subcommand' -a license -d 'alias for about'
complete -c mpvault -f -n '__fish_use_subcommand' -a completion -d 'print a shell completion script'
complete -c mpvault -l vault -s v -d 'vault file path' -r -F
complete -c mpvault -l help -s h -d 'show help'
''';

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
  completion <shell>
                    Print a shell completion script (bash, zsh, fish).
  about             License and copyright details.

<query> is a number from `list`, an exact title, or a search term
(e.g. `mpvault list git` then `mpvault code 2` in the shell).

Options:
${buildParser().usage}

The master password is read from stdin (never as a command-line argument:
it would end up in the shell history). The key is locked when the process
exits.
''';

/// Platform of the running process, mapped to [VaultPlatform] for core.
VaultPlatform currentPlatform() {
  if (Platform.isLinux) return VaultPlatform.linux;
  if (Platform.isWindows) return VaultPlatform.windows;
  if (Platform.isMacOS) return VaultPlatform.macOS;
  return VaultPlatform.other;
}

/// Result of locating the vault: either a path to open, or the list of places
/// that were tried and missed (for an actionable error message).
class VaultLocation {
  const VaultLocation({
    this.path,
    this.tried = const <String>[],
    this.ambiguous = const <String>[],
  });

  /// Path that will be opened, or `null` when nothing was found.
  final String? path;

  /// Every default candidate, in priority order (empty when an explicit path or
  /// `MAGICPASSWORD_VAULT` was given).
  final List<String> tried;

  /// Candidates that exist while another one was chosen — worth warning about.
  final List<String> ambiguous;
}

/// Locates the vault to open, in this order:
///
///  1. [explicit] — the `--vault` option;
///  2. `MAGICPASSWORD_VAULT` — the same variable the app honours;
///  3. the first existing [defaultVaultPaths] candidate for the platform.
///
/// A leading `~` is expanded with `$HOME` in cases 1 and 2 (a shell does not do
/// it for an environment variable). When several candidates exist, the first
/// wins and the others are reported in [VaultLocation.ambiguous] rather than
/// silently ignored.
VaultLocation locateVault({
  String? explicit,
  required Map<String, String> env,
  required VaultPlatform platform,
}) {
  String? fromEnv(String? value) {
    final v = value?.trim();
    if (v == null || v.isEmpty) return null;
    return expandTilde(v, env);
  }

  final given = fromEnv(explicit) ?? fromEnv(env['MAGICPASSWORD_VAULT']);
  if (given != null) return VaultLocation(path: given);

  final candidates = defaultVaultPaths(env, platform: platform);
  if (candidates.isEmpty) return VaultLocation();

  final existing = candidates.where((c) => File(c).existsSync()).toList();
  if (existing.isEmpty) return VaultLocation(tried: candidates);
  return VaultLocation(
    path: existing.first,
    tried: candidates,
    ambiguous: existing.skip(1).toList(),
  );
}

/// Opens the vault [path] with the password read via [readPassword], runs
/// [action], locks the vault (even on error) and returns the exit code of
/// [action].
Future<int> withVault(
  String? path,
  PasswordReader readPassword,
  Sink err,
  Future<int> Function(UnlockedVault vault) action,
) async {
  final location = locateVault(
    explicit: path,
    env: Platform.environment,
    platform: currentPlatform(),
  );
  final vaultPath = location.path;
  if (vaultPath == null) {
    if (location.tried.isEmpty) {
      err('mpvault: cannot determine a default vault location on this '
          'platform — pass --vault <path> or set MAGICPASSWORD_VAULT.');
    } else {
      err('mpvault: vault not found. Looked in, in order:');
      for (final candidate in location.tried) {
        err('  $candidate');
      }
      err('Pass --vault <path>, or set MAGICPASSWORD_VAULT.');
    }
    return 2;
  }
  if (location.ambiguous.isNotEmpty) {
    // Deux coffres plausibles : on ouvre le premier, mais on le dit.
    err('mpvault: several vaults found, using $vaultPath (also present: '
        '${location.ambiguous.join(', ')}).');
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
      titles.map(displayWidth).reduce((a, b) => a > b ? a : b);
  final numberWidth = '${entries.length}'.length;
  for (var i = 0; i < entries.length; i++) {
    final e = entries[i];
    final number = '${i + 1}'.padLeft(numberWidth);
    final padded =
        titles[i] + ' ' * (titleWidth - displayWidth(titles[i]));
    final parts = <String>[
      '${palette.dim('$number.')} ${palette.bold(padded)}',
      if (e.username.isNotEmpty) e.username,
      if (e.url.isNotEmpty) palette.dim(e.url),
      // Passkey badge, same criterion as the app's list (credential ID +
      // private key). A partial passkey is marked as such: it is stored, but
      // not usable as-is — silent about it would be worse than noisy.
      if (e.hasPasskey || e.hasAnyPasskey)
        palette.dim(e.hasPasskey ? '[passkey]' : '[passkey?]'),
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
  // Passkey: reported by site, never by material. The private key PEM is
  // never printed (the app doesn't show it either); a *partial* passkey —
  // some attributes but no credential ID + private key pair — is called out
  // as such rather than reported as absent.
  if (entry.hasAnyPasskey) {
    final site = entry.passkeyRelyingParty.isNotEmpty
        ? entry.passkeyRelyingParty
        : entry.passkeyUsername;
    final state = entry.hasPasskey ? 'yes' : 'partial';
    final suffix = site.isEmpty ? '' : ' ($site)';
    out('${palette.bold('Passkey:')}  ${palette.green(state)}$suffix');
  } else {
    out('${palette.bold('Passkey:')}  none');
  }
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
  LineEditor? editor,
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
    case 'completion':
      if (query.trim().isEmpty) {
        err('mpvault completion: missing shell (bash, zsh, fish).');
        return 2;
      }
      final script = completionScript(query);
      if (script == null) {
        err(palette.red(
            'mpvault completion: unsupported shell "${query.trim()}" '
            '(bash, zsh, fish).'));
        return 2;
      }
      out(script);
      return 0;
    case 'help':
      out(_usage);
      return 0;
    case 'about':
    case 'license':
      out(_about);
      return 0;
    case 'shell':
      // The notice is printed *before* unlocking, on `err` — the same sink as
      // the « Master password: » prompt — so the two cannot interleave and the
      // license always shows above the prompt. It stays off `out` so it never
      // lands in a piped stdout.
      err(_notice);
      return withVault(
        vaultPath,
        readPassword,
        err,
        (v) => runShell(
          v,
          readLine: readLine ?? stdinLineReader(),
          editor: editor,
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
  LineEditor? editor,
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
  // The license notice was already printed by `runCli`, before the master
  // password was asked for.
  out('${palette.green('Vault unlocked')} — '
      '${palette.bold('$count')} ${count == 1 ? 'entry' : 'entries'}. '
      'Type ${palette.bold('help')} for commands, '
      '${palette.bold('about')} for license, '
      '${palette.bold('quit')} to exit.');
  // TAB completion. The vault is unlocked *here*, which is exactly what the
  // `mpvault completion <shell>` scripts cannot do: entry titles are
  // completable inside the shell, not from an outer shell.
  // The vault stays unlocked for the whole shell, so this cannot normally
  // throw; the guard keeps a stray call from taking the editor down with it.
  List<String> complete(String input) => vault.isLocked
      ? const <String>[]
      : shellCompletions(input, entries: vault.entries);
  while (true) {
    // With a raw-mode editor the editor owns the prompt: it redraws the
    // whole line (prompt included) on every keystroke.
    if (editor == null) writePrompt(shellPrompt(palette));
    final line =
        editor == null ? await readLine() : await editor.read(complete);
    if (line == null) {
      // EOF: hand control back (the vault is locked by withVault).
      if (editor == null) writePrompt('\n');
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
      case 'about':
      case 'license':
        out(_about);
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

/// The interactive-shell prompt. Shared so the raw-mode editor (which owns
/// the prompt when it redraws the line) and the cooked reader print the
/// exact same thing, styled by the same [Palette].
String shellPrompt(Palette palette) => palette.cyan('mpvault> ');

/// Commands accepted by the interactive shell, aliases included.
const List<String> kShellCommands = <String>[
  'list',
  'ls',
  'find',
  'search',
  'get',
  'apikey',
  'key',
  'code',
  'show',
  'help',
  '?',
  'about',
  'license',
  'quit',
  'exit',
  'q',
];

/// Commands taking a `<query>` argument, so their argument completes against
/// the vault's entry titles.
const Set<String> kQueryCommands = <String>{
  'list',
  'ls',
  'find',
  'search',
  'get',
  'apikey',
  'key',
  'code',
  'show',
};

/// Candidates for TAB completion inside the shell, given the text typed so
/// far (everything before the cursor).
///
/// Two kinds of candidate, and the split matters:
///
/// * **first word** → command names (and aliases);
/// * **argument of a query command** → entry **titles**.
///
/// Titles are only available because the vault is already unlocked here —
/// an outer shell script (`mpvault completion bash`) can never offer them.
///
/// Matching is a case-insensitive prefix first, then a case-insensitive
/// substring fallback, mirroring how `list`/`get` already treat a query.
List<String> shellCompletions(String input, {required List<Entry> entries}) {
  final space = input.lastIndexOf(' ');
  if (space < 0) {
    // Completing the command word.
    final prefix = input.toLowerCase();
    return kShellCommands.where((c) => c.startsWith(prefix)).toList();
  }

  final command = input.substring(0, space).trim().toLowerCase();
  if (!kQueryCommands.contains(command)) return const <String>[];

  final word = input.substring(space + 1).toLowerCase();
  final titles = entries.map((e) => e.title).toSet();
  // Sorted case-insensitively: a plain sort would order "GitHub" before
  // "dup", which reads badly when cycling through the candidates.
  List<String> match(bool Function(String title) test) => (titles
      .where((t) => test(t.toLowerCase()))
      .toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase())));

  final prefixHits = match((t) => t.startsWith(word));
  if (prefixHits.isNotEmpty) return prefixHits;
  // No prefix match: fall back to a substring search ("git" → GitLab).
  return match((t) => t.contains(word));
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
term — e.g. `list git` then `code 2`.

${palette.bold('TAB')} completes a command or an entry title, and cycles
through the candidates. Up/Down recall the session history.''';
