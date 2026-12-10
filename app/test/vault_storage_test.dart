import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/storage/vault_storage.dart';
import 'package:magicpassword/storage/vault_storage_io.dart';
import 'package:path/path.dart' as p;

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

  group('vaultPathFromArgs (--vault / MAGICPASSWORD_VAULT)', () {
    test('argument --vault <chemin>', () {
      expect(
        vaultPathFromArgs(['--vault', '/tmp/x.mpvault'], const {}),
        '/tmp/x.mpvault',
      );
    });

    test('forme --vault=<chemin>', () {
      expect(
        vaultPathFromArgs(['--vault=/tmp/x.mpvault'], const {}),
        '/tmp/x.mpvault',
      );
    });

    test('repli sur la variable d\'environnement', () {
      expect(
        vaultPathFromArgs(const [], {
          'MAGICPASSWORD_VAULT': '/env/x.mpvault',
        }),
        '/env/x.mpvault',
      );
    });

    test('l\'argument l\'emporte sur la variable d\'environnement', () {
      expect(
        vaultPathFromArgs(
          ['--vault', '/arg.mpvault'],
          const {'MAGICPASSWORD_VAULT': '/env.mpvault'},
        ),
        '/arg.mpvault',
      );
    });

    test('expansion de ~ avec HOME', () {
      expect(
        vaultPathFromArgs(
          ['--vault', '~/coffre.mpvault'],
          const {'HOME': '/home/alice'},
        ),
        '/home/alice/coffre.mpvault',
      );
      expect(
        vaultPathFromArgs(const [], {
          'HOME': '/home/alice',
          'MAGICPASSWORD_VAULT': '~',
        }),
        '/home/alice',
      );
    });

    test('valeurs vides ignorées : null (emplacement par défaut)', () {
      expect(vaultPathFromArgs(const [], const {}), isNull);
      expect(vaultPathFromArgs(['--vault', '  '], const {}), isNull);
      expect(
        vaultPathFromArgs(const [], {'MAGICPASSWORD_VAULT': ''}),
        isNull,
      );
    });
  });

  group('emplacement imposé au stockage (init(vaultPath:))', () {
    test('crée le répertoire parent et impose le chemin', () async {
      final storage = createVaultStorage();
      final target = '${tmp.path}/a/b/coffre.mpvault';
      await storage.init(vaultPath: target);

      expect(storage.defaultVaultPath, target);
      expect(Directory('${tmp.path}/a/b').existsSync(), isTrue);
    });

    test('écrire / lire / supprimer sur l\'emplacement imposé', () async {
      final storage = createVaultStorage();
      final target = '${tmp.path}/x/coffre.mpvault';
      await storage.init(vaultPath: target);

      await storage.writeBytes(target, Uint8List.fromList([1, 2, 3]));
      expect(storage.exists(target), isTrue);
      expect(storage.readBytes(target), [1, 2, 3]);
      await storage.delete(target);
      expect(storage.exists(target), isFalse);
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

  // Les bits de permission n'existent pas sous Windows : `dart:io` y renvoie
  // une valeur synthétique dérivée de l'attribut « lecture seule », et
  // `restrictVaultFilePermissions()` y est un no-op assumé (les ACL NTFS sont
  // héritées du dossier parent). Le groupe est donc **ignoré** hors
  // Linux/macOS au lieu d'être simulé : un test qui « passe » en n'affirmant
  // rien ne protège rien, et il doit rester visible en CI.
  final posix = Platform.isLinux || Platform.isMacOS;

  group('droits du fichier de coffre', () {
    // Mode en octal ('600', '644'…) : lisible et sans risque de confusion
    // hex/octal.
    String modeOf(String path) =>
        (File(path).statSync().mode & 0x1ff).toRadixString(8).padLeft(3, '0');

    // `dart:io` n'expose aucun chmod : le test passe par le binaire, comme
    // l'implémentation.
    void chmod(String path, String mode) =>
        Process.runSync('chmod', [mode, path]);

    test('un coffre créé est en 0600 (propriétaire seul)', () async {
      final path = '${tmp.path}/coffre.mpvault';
      await vaultStorage.writeBytes(path, Uint8List.fromList([1, 2, 3]));

      expect(modeOf(path), '600');
      // Ni groupe, ni autres : ni lecture, ni écriture.
      expect(int.parse(modeOf(path), radix: 8) & 0x3f, 0);
    });

    test('réécrire ne relâche pas les droits', () async {
      final path = '${tmp.path}/coffre.mpvault';
      await vaultStorage.writeBytes(path, Uint8List.fromList([1]));
      await vaultStorage.writeBytes(path, Uint8List.fromList([1, 2]));

      expect(modeOf(path), '600');
    });

    test('moveVaultFile ne propage pas des droits trop larges', () {
      final from = '${tmp.path}/Documents/magicpassword.mpvault';
      final to = '${tmp.path}/nouveau/magicpassword.mpvault';
      Directory(p.dirname(from)).createSync(recursive: true);
      File(from).writeAsBytesSync(const [1, 2, 3]);
      // Source volontairement large : le déplacement ne doit pas la copier.
      chmod(from, '0644');
      expect(modeOf(from), '644');

      expect(moveVaultFile(from, to), isTrue);
      expect(File(to).readAsBytesSync(), [1, 2, 3]);

      expect(modeOf(to), '600');
    });

    test('restrictVaultFilePermissions resserre un fichier trop large', () {
      // Le chemin de copie EXDEV ne se force pas en test ; on recouvre le
      // durcissement qu'il applique à la cible.
      final path = '${tmp.path}/copie.mpvault';
      File(path).writeAsBytesSync(const [1, 2, 3]);
      chmod(path, '0666');
      expect(modeOf(path), '666');

      restrictVaultFilePermissions(path);

      expect(modeOf(path), '600');
    });
  }, skip: posix ? null : 'bits de permission : Linux/macOS uniquement');
}
