/// Logique du CLI `mpvault` — Dart pur, testable sans process.
///
/// [runCli] est le point d'entrée unique : il reçoit les arguments, un
/// lecteur de mot de passe (stdin en production, injecté dans les tests) et
/// des tampons de sortie, et retourne un code de retour POSIX. La clé du
/// coffre est **toujours verrouillée** avant le retour (verrouillage
/// automatique : le CLI est un process éphémère, rien ne reste en mémoire).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

/// Tampon de sortie minimal (stdout/stderr injectables dans les tests).
typedef Sink = void Function(String line);

/// Lecteur de mot de passe : lit UNE ligne sur stdin (ou injecté en test).
typedef PasswordReader = Future<String> Function();

/// Lecteur de ligne pour le mode interactif : `null` = fin des entrées (EOF).
typedef LineReader = Future<String?> Function();

/// Résultat de [runCli] : code de retour du process.
typedef RunCli = Future<int> Function(List<String> args);

/// Construit le parseur d'arguments commun à toutes les commandes.
ArgParser buildParser() {
  return ArgParser()
    ..addOption(
      'vault',
      abbr: 'v',
      help: 'Chemin du fichier de coffre (défaut : emplacement XDG de l’app).',
    )
    ..addFlag(
      'help',
      abbr: 'h',
      negatable: false,
      help: 'Affiche l’aide.',
    );
}

String get _usage => '''
Usage: mpvault <commande> [options]

Commandes :
  list              Liste les entrées (titre, utilisateur, URL).
  get <requête>     Affiche le mot de passe de l'entrée correspondante.
  code <requête>    Affiche le code TOTP courant de l'entrée (si absent : erreur).
  shell             Mode interactif : déverrouille UNE fois, puis enchaîne
                    les commandes (list / get / code) jusqu'à « quit ».
                    `mpvault` sans argument sur un terminal lance le shell.

Options :
${buildParser().usage}

Le mot de passe maître est lu sur stdin (jamais en argument de ligne de
commande : il resterait dans l’historique du shell). La clé est verrouillée
à la sortie du process.
''';

/// Ouvre le coffre [path] avec le mot de passe lu via [readPassword],
/// exécute [action], verrouille le coffre (même en cas d'erreur) et
/// retourne le code de retour de [action].
Future<int> withVault(
  String? path,
  PasswordReader readPassword,
  Sink err,
  Future<int> Function(UnlockedVault vault) action,
) async {
  final vaultPath = path ?? defaultVaultPath(Platform.environment);
  if (vaultPath == null) {
    err('mpvault : impossible de déterminer le coffre par défaut '
        '(HOME/XDG_DATA_HOME absents) — utilisez --vault.');
    return 2;
  }
  final file = File(vaultPath);
  if (!file.existsSync()) {
    err('mpvault : coffre introuvable : $vaultPath');
    return 2;
  }

  final password = await readPassword();
  if (password.isEmpty) {
    err('mpvault : mot de passe vide.');
    return 2;
  }

  UnlockedVault? vault;
  try {
    final bytes = await file.readAsBytes();
    vault = await VaultFile.open(bytes, password);
  } on WrongPasswordException catch (_) {
    err('mpvault : mot de passe incorrect.');
    return 1;
  } on CorruptVaultException catch (e) {
    err('mpvault : coffre illisible : ${e.message}');
    return 1;
  } on UnsupportedVaultException catch (e) {
    err('mpvault : format non pris en charge : ${e.message}');
    return 1;
  } catch (e) {
    err('mpvault : ouverture impossible : $e');
    return 1;
  }

  try {
    return await action(vault);
  } finally {
    // Verrouillage automatique : la clé dérivée est mise à zéro, quoi qu'il
    // arrive (erreur, exception, succès).
    if (!vault.isLocked) vault.lock();
  }
}

/// Demande le mot de passe sur stdin : invite affichée sur stderr, saisie
/// **masquée** (`*****`, écho terminal désactivé) quand stdin est un tty.
///
/// Sur un pipe (`echo … | mpvault …`), il n'y a pas d'écho à désactiver :
/// l'invite s'affiche quand même (stderr) pour indiquer que stdin attend
/// une saisie, puis la ligne est lue telle quelle. Le mot de passe ne passe
/// jamais par stdout (réservé aux résultats) ni par stderr (invite seule).
Future<String> readPasswordFromStdin() async {
  final lines = stdinLineStream();
  try {
    return await readPasswordFromReader(lines.read);
  } finally {
    await lines.cancel();
  }
}

/// Flux de lignes stdin : UNE seule subscription, consommée séquentiellement
/// (mot de passe PUIS commandes du shell), avec [cancel] pour libérer la
/// subscription — sans quoi elle maintient la boucle d'événements vivante
/// et le process ne se termine pas après `quit`.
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

/// Lecteur de lignes jetable sur stdin (voir [stdinLineStream] pour la
/// version annulable).
LineReader stdinLineReader() => stdinLineStream().read;

/// Lit le mot de passe via [readLine] : invite sur stderr, écho terminal
/// désactivé pendant la saisie quand stdin est un tty.
Future<String> readPasswordFromReader(LineReader readLine) async {
  // Masquage : désactive l'écho du tty si possible. `echoMode` lève sur une
  // entrée non-terminal (pipe) ou non supportée — auquel cas on lit normalement.
  var hidden = false;
  try {
    if (stdin.echoMode) {
      stdin.echoMode = false;
      hidden = true;
    }
  } catch (_) {
    hidden = false;
  }

  stderr.write('Mot de passe : ');
  try {
    return (await readLine()) ?? '';
  } finally {
    if (hidden) {
      // L'utilisateur a tapé Entrée sans écho : le terminal n'a pas rendu
      // la nouvelle ligne — on la réaffiche avant de rendre la main au shell.
      stderr.write('\n');
      try {
        stdin.echoMode = true;
      } catch (_) {
        // Mieux que rien : le process est éphémère, le tty sera restauré.
      }
    }
  }
}

/// Résout une requête en UNE entrée : correspondance exacte sur le titre
/// d'abord, puis recherche [UnlockedVault.search] ; ambiguïté → liste et
/// code de retour 3. Retourne le code de retour de [action] (l'entrée est
/// unique, l'action décide du succès).
Future<int> resolveEntry(
  UnlockedVault vault,
  String query,
  Sink err,
  int Function(Entry entry) action,
) async {
  final query_ = query.trim();
  if (query_.isEmpty) {
    err('mpvault : requête vide.');
    return 2;
  }
  final all = vault.entries;
  final exact = all
      .where((e) => e.title.toLowerCase() == query_.toLowerCase())
      .toList();
  final matches = exact.isNotEmpty ? exact : vault.search(query_);
  if (matches.isEmpty) {
    err('mpvault : aucune entrée pour « $query_ ».');
    return 4;
  }
  if (matches.length > 1) {
    err('mpvault : « $query_ » est ambigu :');
    for (final e in matches.take(20)) {
      err('  - ${e.title} (${e.username})');
    }
    return 3;
  }
  return action(matches.single);
}

/// `list` : une ligne par entrée — titre, utilisateur, URL.
Future<int> cmdList(UnlockedVault vault, String query, Sink out) async {
  final entries = query.isEmpty ? vault.entries : vault.search(query);
  if (entries.isEmpty) {
    out('(aucune entrée)');
    return 0;
  }
  for (final e in entries) {
    final parts = <String>[
      if (e.title.isNotEmpty) e.title else '(sans titre)',
      if (e.username.isNotEmpty) e.username,
      if (e.url.isNotEmpty) e.url,
    ];
    out(parts.join(' · '));
  }
  return 0;
}

/// `get` : le mot de passe en clair sur stdout (une ligne). Code 5 si
/// l'entrée n'en a pas.
Future<int> cmdGet(UnlockedVault vault, String query, Sink out, Sink err) =>
    resolveEntry(vault, query, err, (entry) {
      final password = entry.password;
      if (password == null || password.isEmpty) {
        err('mpvault : cette entrée n\'a pas de mot de passe.');
        return 5;
      }
      out(password);
      return 0;
    });

/// `code` : le code TOTP courant (ou le code à l'instant [now], pour les
/// tests) sur stdout.
Future<int> cmdCode(
  UnlockedVault vault,
  String query,
  Sink out,
  Sink err, {
  DateTime? now,
}) => resolveEntry(vault, query, err, (entry) {
  final otp = entry.otpAuth;
  if (otp == null || otp.isEmpty) {
    err('mpvault : cette entrée n\'a pas de code 2FA (TOTP).');
    return 5;
  }
  final OtpAuth parsed;
  try {
    parsed = OtpAuth.parse(otp);
  } on FormatException catch (_) {
    err('mpvault : chaîne otpauth illisible pour cette entrée.');
    return 1;
  }
  out(now == null ? parsed.code() : parsed.codeAt(now));
  return 0;
});

/// Point d'entrée du CLI. Retourne le code de retour POSIX :
/// 0 succès, 1 erreur du coffre / lecture, 2 usage/entrées manquantes,
/// 3 requête ambiguë, 4 entrée introuvable, 5 secret absent de l'entrée.
Future<int> runCli(
  List<String> args, {
  required PasswordReader readPassword,
  required Sink out,
  required Sink err,
  DateTime? Function()? now,
  LineReader? readLine,
  void Function(String prompt)? prompt,
}) async {
  final parser = buildParser();
  ArgResults parsed;
  try {
    parsed = parser.parse(args);
  } on FormatException catch (e) {
    err('mpvault : ${e.message}');
    err(_usage);
    return 2;
  }

  // Pas de sous-commandes enregistrées dans le parseur : le premier argument
  // non-option est le nom de la commande, le reste est sa requête.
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
      return withVault(vaultPath, readPassword, err, (v) => cmdList(v, query, out));
    case 'get':
      if (query.trim().isEmpty) {
        err('mpvault get : requête manquante (titre ou recherche).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdGet(v, query, out, err));
    case 'code':
      if (query.trim().isEmpty) {
        err('mpvault code : requête manquante (titre ou recherche).');
        return 2;
      }
      return withVault(vaultPath, readPassword, err, (v) => cmdCode(v, query, out, err, now: now?.call()));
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
        ),
      );
    default:
      err('mpvault : commande inconnue « $command ».');
      err(_usage);
      return 2;
  }
}

/// Mode interactif : le coffre est déjà déverrouillé (une seule saisie du
/// mot de passe maître), puis on enchaîne les commandes jusqu'à `quit` ou
/// EOF. Le verrouillage reste assuré par [withVault] (finally).
Future<int> runShell(
  UnlockedVault vault, {
  required LineReader readLine,
  required Sink out,
  required Sink err,
  DateTime? Function()? now,
  void Function(String prompt)? prompt,
}) async {
  // Invite SANS retour à la ligne (write brut, défaut stderr) : le sink
  // `err` des tests/production ajoute \n, ce qui casserait l'affichage.
  final writePrompt = prompt ?? stderr.write;
  out('Coffre déverrouillé — commandes : list [filtre] · get <titre> · '
      'code <titre> · help · quit');
  while (true) {
    writePrompt('mpvault> ');
    final line = await readLine();
    if (line == null) {
      // EOF : on rend la main (le coffre est verrouillé par withVault).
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
        await cmdList(vault, arg, out);
      case 'get':
        if (arg.trim().isEmpty) {
          err('mpvault : get — requête manquante (titre ou recherche).');
        } else {
          await cmdGet(vault, arg, out, err);
        }
      case 'code':
        if (arg.trim().isEmpty) {
          err('mpvault : code — requête manquante (titre ou recherche).');
        } else {
          await cmdCode(vault, arg, out, err, now: now?.call());
        }
      case 'help':
        out('Commandes : list [filtre] · get <titre> · code <titre> · '
            'help · quit');
      case 'quit':
      case 'exit':
      case 'q':
        return 0;
      default:
        err('mpvault : commande inconnue « $cmd » — tapez « help ».');
    }
  }
}

