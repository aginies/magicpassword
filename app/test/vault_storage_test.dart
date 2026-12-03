import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/storage/vault_storage.dart';

/// Stockage du coffre coté IO (le web passe par `localStorage`, couvert par le
/// test de build/smoke). On vérifie le contrat commun : exist / lire / écrire /
/// supprimer, sur un fichier temporaire.
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('mp_storage_test_');
  });

  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  test('defaultVaultPath se termine par le nom du coffre', () {
    expect(vaultStorage.defaultVaultPath, endsWith('magicpassword.mpvault'));
  });

  test('écrire → existe → lire → supprimer', () async {
    final path = '${tmp.path}/coffre.mpvault';
    final bytes = Uint8List.fromList([1, 2, 3, 42, 255]);

    expect(vaultStorage.exists(path), isFalse);

    await vaultStorage.writeBytes(path, bytes);
    expect(vaultStorage.exists(path), isTrue);
    expect(vaultStorage.readBytes(path), equals(bytes));
    expect(File(path).lengthSync(), bytes.length);

    await vaultStorage.delete(path);
    expect(vaultStorage.exists(path), isFalse);
  });

  test('delete sur un coffre absent ne lève pas', () async {
    await expectLater(
      vaultStorage.delete('${tmp.path}/absent.mpvault'),
      completes,
    );
  });

  test('readBytes sur un coffre absent lève', () {
    expect(
      () => vaultStorage.readBytes('${tmp.path}/absent.mpvault'),
      throwsA(isA<FileSystemException>()),
    );
  });
}
