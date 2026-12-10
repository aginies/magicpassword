import 'dart:io';

import 'package:mpvault_cli/mpvault_cli.dart';

Future<void> main(List<String> args) async {
  // On a terminal, without an explicit command: interactive mode (unlock
  // once, then list / get / code / show). On a pipe, keep the usage.
  // `--vault X` alone counts as "no command": the shell inherits options.
  const known = {'list', 'ls', 'find', 'search', 'get', 'apikey', 'key', 'code', 'show', 'shell', 'completion', 'help', 'about', 'license'};
  final hasCommand =
      args.any((a) => !a.startsWith('-') && known.contains(a));
  var argv = args;
  if (!hasCommand && stdin.hasTerminal) {
    argv = ['shell', ...args];
  }

  // ONE console = ONE stdin subscription, shared between the master
  // password, the shell commands and the raw-mode line editor (stdin is
  // single-subscription). The subscription is cancelled before exit:
  // otherwise it keeps the event loop alive and the process would not
  // terminate.
  final console = StdinConsole();
  final palette = Palette.fromEnvironment(Platform.environment);

  final code = await runCli(
    argv,
    readPassword: () => readPasswordFromReader(console.readLine),
    readLine: console.readLine,
    // Raw-mode editing with TAB completion — only engages on a real
    // terminal; on a pipe the editor falls back to a plain line read.
    editor: TerminalLineEditor(
      console: console,
      write: stderr.write,
      prompt: shellPrompt(palette),
      palette: palette,
    ),
    // One call = one line: the newline is added here (tests collect the
    // raw lines, without \n).
    out: (line) => stdout.writeln(line),
    err: (line) => stderr.writeln(line),
    // Shell prompt: raw write (no \n appended).
    prompt: stderr.write,
    palette: palette,
  );
  await console.cancel();
  exitCode = code;
}