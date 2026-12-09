import 'dart:io';

import 'package:mpvault_cli/mpvault_cli.dart';

Future<void> main(List<String> args) async {
  final code = await runCli(
    args,
    readPassword: readPasswordFromStdin,
    // Un appel = une ligne : le retour à la ligne est ajouté ici (les tests
    // collectent les lignes brutes, sans \n).
    out: (line) => stdout.writeln(line),
    err: (line) => stderr.writeln(line),
  );
  exitCode = code;
}