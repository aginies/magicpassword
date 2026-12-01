// Génère un coffre de test pour l'interop extension (Dart → JS).
//
// Usage : dart run tool/gen_test_vault.dart <sortie.mpvault>
//
// Le coffre contient des entrées connues pour vérifier le parsing dans
// l'extension. Le mot de passe maître est "test-master-password".

import 'dart:io';

import 'package:magicpassword_core/magicpassword_core.dart';

Future<void> main(List<String> args) async {
  final outPath = args.isNotEmpty ? args[0] : 'test_vault.mpvault';
  const password = 'test-master-password';

  // Crée le coffre.
  final vault = await VaultFile.create(password, name: 'Test Vault');

  // Ajoute des entrées de test.
  final root = vault.rootGroup;

  // Groupe "Sites web".
  final web = root.createGroup('Sites web');
  final ex = web.createEntry()
    ..title = 'Example'
    ..username = 'alice@example.com'
    ..password = 'P@ssw0rd!Example'
    ..url = 'https://example.com/login';
  final gh = web.createEntry()
    ..title = 'GitHub'
    ..username = 'agines'
    ..password = 'gh-token-12345'
    ..url = 'https://github.com';

  // Entrée racine.
  final cb = root.createEntry()
    ..title = 'Carte bleue'
    ..username = '1234 5678 9012 3456'
    ..password = '123'
    ..notes = 'CB test';

  // Vérifie que tout est en place avant de sauvegarder.
  assert(ex.title == 'Example');
  assert(gh.username == 'agines');
  assert(cb.notes == 'CB test');

  // Sauvegarde.
  final bytes = await vault.save();
  File(outPath).writeAsBytesSync(bytes);
  stderr.writeln('✓ coffre de test écrit : $outPath (${bytes.length} o)');
  stderr.writeln('  mot de passe : $password');
  stderr.writeln('  entrées : Example, GitHub, Carte bleue');
}
