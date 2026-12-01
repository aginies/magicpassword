// Génère un coffre de test pour l'E2E Firefox (URL locale 127.0.0.1:8765).
// Usage : dart run tool/gen_local_test_vault.dart <sortie.mpvault>

import 'dart:io';

import 'package:magicpassword_core/magicpassword_core.dart';

Future<void> main(List<String> args) async {
  final outPath = args.isNotEmpty ? args[0] : 'local_test.mpvault';
  const password = 'test-master-password';

  final vault = await VaultFile.create(password, name: 'Local Test Vault');
  final root = vault.rootGroup;

  final web = root.createGroup('Sites web');
  web.createEntry()
    ..title = 'Local Test'
    ..username = 'localuser'
    ..password = 'localpass123'
    ..url = 'http://127.0.0.1:8765/';

  final bytes = await vault.save();
  File(outPath).writeAsBytesSync(bytes);
  stderr.writeln('✓ $outPath (${bytes.length} o)');
}
