import 'dart:io';

import 'package:mpvault_cli/mpvault_cli.dart';

Future<void> main(List<String> args) async {
  // On a terminal, without an explicit command: interactive mode (unlock
  // once, then list / get / code / show). On a pipe, keep the usage.
  // `--vault X` alone counts as "no command": the shell inherits options.
  const known = {'list', 'ls', 'find', 'search', 'get', 'apikey', 'key', 'code', 'show', 'shell', 'help', 'about', 'license'};
  final hasCommand =
      args.any((a) => !a.startsWith('-') && known.contains(a));
  var argv = args;
  if (!hasCommand && stdin.hasTerminal) {
    argv = ['shell', ...args];
  }

  // ONE single stdin subscription, shared between the master password and
  // the shell commands (stdin is single-subscription). The subscription is
  // cancelled before exit: otherwise it keeps the event loop alive and the
  // process would not terminate.
  final lines = stdinLineStream();

  final code = await runCli(
    argv,
    readPassword: () => readPasswordFromReader(lines.read),
    readLine: lines.read,
    // One call = one line: the newline is added here (tests collect the
    // raw lines, without \n).
    out: (line) => stdout.writeln(line),
    err: (line) => stderr.writeln(line),
    // Shell prompt: raw write (no \n appended).
    prompt: stderr.write,
    palette: Palette.fromEnvironment(Platform.environment),
  );
  await lines.cancel();
  exitCode = code;
}