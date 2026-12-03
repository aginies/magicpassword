import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/storage/vault_storage.dart';
import 'package:magicpassword/storage/vault_storage_io.dart';

/// Stockage du coffre. On vérifie le contrat : exist / lire / écrire /
/// supprimer, sur un fichier temporaire, plus le choix du répertoire (Linux :
/// XDG_DATA_HOME) et la migration depuis Documents.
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

  group('répertoire du coffre sous Linux (XDG)', () {
    test('XDG_DATA_HOME absolu est respecté', () {
      expect(
        linuxDataDirFrom({
          'XDG_DATA_HOME': '/data/alice',
          'HOME': '/home/alice',
        }),
        '/data/alice/magicpassword',
      );
    });

    test('sans XDG_DATA_HOME : ~/.local/share/magicpassword', () {
      expect(
        linuxDataDirFrom({'HOME': '/home/alice'}),
        '/home/alice/.local/share/magicpassword',
      );
    });

    test('XDG_DATA_HOME relatif (invalide) est ignoré', () {
      expect(
        linuxDataDirFrom({'XDG_DATA_HOME': 'relatif', 'HOME': '/home/alice'}),
        '/home/alice/.local/share/magicpassword',
      );
      expect(
        linuxDataDirFrom({'XDG_DATA_HOME': '', 'HOME': '/home/alice'}),
        '/home/alice/.local/share/magicpassword',
      );
    });

    test('ni XDG_DATA_HOME ni HOME : pas de répertoire', () {
      expect(linuxDataDirFrom(const {}), isNull);
      expect(linuxDataDirFrom(const {'HOME': ''}), isNull);
      expect(linuxDataDirFrom(const {'HOME': 'relatif'}), isNull);
    });
  });

  group('migration d\'un coffre hérité de Documents', () {
    late Directory legacy;

    setUp(() async {
      legacy = Directory('${tmp.path}/Documents')..createSync(recursive: true);
    });

    test('le coffre est déplacé, contenu préservé, source supprimée', () {
      final from = '${legacy.path}/magicpassword.mpvault';
      final to = '${tmp.path}/share/magicpassword/magicpassword.mpvault';
      File(from).writeAsBytesSync(const [1, 2, 3]);

      expect(moveVaultFile(from, to), isTrue);
      expect(File(to).readAsBytesSync(), [1, 2, 3]);
      expect(File(from).existsSync(), isFalse);
    });

    test('un coffre déjà présent à la cible n\'est jamais écrasé', () {
      final from = '${legacy.path}/magicpassword.mpvault';
      final to = '${tmp.path}/magicpassword.mpvault';
      File(from).writeAsBytesSync(const [1]);
      File(to).writeAsBytesSync(const [9]);

      expect(moveVaultFile(from, to), isFalse);
      expect(File(to).readAsBytesSync(), [9]);
      expect(File(from).readAsBytesSync(), [1]);
    });

    test('pas de coffre hérité : rien à faire', () {
      final to = '${tmp.path}/magicpassword.mpvault';
      expect(
        moveVaultFile('${legacy.path}/magicpassword.mpvault', to),
        isFalse,
      );
      expect(File(to).existsSync(), isFalse);
    });

    test('source et cible identiques : no-op', () {
      final path = '${legacy.path}/magicpassword.mpvault';
      File(path).writeAsBytesSync(const [7]);
      expect(moveVaultFile(path, path), isFalse);
      expect(File(path).readAsBytesSync(), [7]);
    });
  });

  test('readBytes sur un coffre absent lève', () {
    expect(
      () => vaultStorage.readBytes('${tmp.path}/absent.mpvault'),
      throwsA(isA<FileSystemException>()),
    );
  });
}
