// Génère un coffre de test pour l'interop extension (Dart → JS).
//
// Usage : dart run tool/gen_test_vault.dart <sortie.mpvault>
//
// Le coffre contient des entrées connues pour vérifier le parsing dans
// l'extension, plus un champ personnalisé et un historique de révisions —
// les deux doivent survivre aux round-trips d'interop (TS ↔ Dart, voir
// core/test/ts_sealed_interop_test.dart). Le mot de passe maître est
// "test-master-password".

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
    ..password = 'old-pass-1'
    ..url = 'https://example.com/login';

  // Champ personnalisé (inconnu des parsers tiers) : doit survivre aux
  // round-trips d'interop — le serializer TS manipule le XML DOM et ne doit
  // toucher que les nœuds qu'il patche.
  ex.setCustomField('custom-note', 'keep-me');

  web.createEntry()
    ..title = 'GitHub'
    ..username = 'agines'
    ..password = 'gh-token-12345'
    ..url = 'https://github.com';

  // Entrée racine.
  root.createEntry()
    ..title = 'Carte bleue'
    ..username = '1234 5678 9012 3456'
    ..password = '123'
    ..notes = 'CB test';

  // Historique de Example : deux révisions d'anciens mots de passe. Une
  // révision n'est journalisée que sur la première modification d'un objet
  // propre — donc une édition par session de lecture (recette du test
  // d'historique du fork kdbx).
  var reopened = await VaultFile.open(await vault.save(), password);
  _entry(reopened, 'Example').password = 'old-pass-2';
  reopened = await VaultFile.open(await reopened.save(), password);
  _entry(reopened, 'Example').password = 'P@ssw0rd!Example';

  // Vérifie que tout est en place avant de sauvegarder (asserts : lancer
  // avec --enable-asserts).
  final finalVault = await VaultFile.open(await reopened.save(), password);
  final fex = _entry(finalVault, 'Example');
  assert(fex.title == 'Example');
  assert(fex.password == 'P@ssw0rd!Example');
  assert(_entry(finalVault, 'GitHub').username == 'agines');
  assert(_entry(finalVault, 'Carte bleue').notes == 'CB test');
  assert(fex.customFields['custom-note'] == 'keep-me',
      'le champ personnalisé aurait dû survivre');
  assert(fex.kdbxEntry.history.length == 2,
      'les deux révisions d\'historique auraient dû être journalisées');

  // Sauvegarde.
  final outFile = File(outPath);
  await outFile.writeAsBytes(await finalVault.save());
  final size = (await outFile.stat()).size;
  stderr.writeln('✓ coffre de test écrit : $outPath ($size o)');
  stderr.writeln('  mot de passe : $password');
  stderr.writeln('  entrées : Example (champ personnalisé + historique), GitHub, Carte bleue');
}

/// Cherche une entrée par titre (coffre rechargé).
Entry _entry(UnlockedVault vault, String title) =>
    vault.entries.firstWhere((e) => e.title == title);
