import 'dart:io';

import 'package:mpvault_cli/mpvault_cli.dart';

Future<void> main(List<String> args) async {
  // Sur un terminal, sans commande explicite : mode interactif
  // (déverrouiller une fois, puis enchaîner list / get / code).
  // Sur un pipe, on garde l'usage. `--vault X` seul compte comme « sans
  // commande » : le shell hérite des options.
  const known = {'list', 'ls', 'get', 'code', 'shell', 'help'};
  final hasCommand =
      args.any((a) => !a.startsWith('-') && known.contains(a));
  var argv = args;
  if (!hasCommand && stdin.hasTerminal) {
    argv = ['shell', ...args];
  }

  // UNE seule subscription stdin, partagée entre le mot de passe maître et
  // les commandes du shell (stdin est mono-souscription). La subscription
  // est annulée avant la sortie : sinon elle maintient la boucle d'événements
  // vivante et le process ne se termine pas.
  final lines = stdinLineStream();

  final code = await runCli(
    argv,
    readPassword: () => readPasswordFromReader(lines.read),
    readLine: lines.read,
    // Un appel = une ligne : le retour à la ligne est ajouté ici (les tests
    // collectent les lignes brutes, sans \n).
    out: (line) => stdout.writeln(line),
    err: (line) => stderr.writeln(line),
    // Invite du shell : write brut (pas de \n ajouté).
    prompt: stderr.write,
  );
  await lines.cancel();
  exitCode = code;
}