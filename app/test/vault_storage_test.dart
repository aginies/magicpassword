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

  group('répertoire du coffre sous Windows (LOCALAPPDATA)', () {
    test('%LOCALAPPDATA% est respecté, chemin Windows', () {
      expect(
        windowsDataDirFrom({'LOCALAPPDATA': r'C:\Users\alice\AppData\Local'}),
        r'C:\Users\alice\AppData\Local\magicpassword',
      );
    });

    test('séparateur final déjà présent : pas de doublon', () {
      expect(
        windowsDataDirFrom({'LOCALAPPDATA': r'C:\Users\alice\AppData\Local\'}),
        r'C:\Users\alice\AppData\Local\magicpassword',
      );
    });

    test('sans %LOCALAPPDATA% : pas de répertoire', () {
      expect(windowsDataDirFrom(const {}), isNull);
      expect(windowsDataDirFrom({'LOCALAPPDATA': ''}), isNull);
      expect(windowsDataDirFrom({'LOCALAPPDATA': '  '}), isNull);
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

  group('écriture atomique', () {
    test('aucun fichier temporaire ne subsiste après une écriture', () async {
      final path = '${tmp.path}/coffre.mpvault';
      await vaultStorage.writeBytes(path, Uint8List.fromList([1, 2, 3]));

      final leftovers = Directory(tmp.path).listSync().where(
        (e) => p.basename(e.path).contains('.tmp-'),
      );
      expect(leftovers, isEmpty);
    });

    test('une écriture échouée lève, sans laisser ni cible ni temporaire',
        () async {
      // La cible est un répertoire : le `rename` final est impossible sur
      // toutes les plateformes, donc le chemin d'erreur est exercé de façon
      // déterministe.
      final path = '${tmp.path}/coffre.mpvault';
      Directory(path).createSync();

      await expectLater(
        vaultStorage.writeBytes(path, Uint8List.fromList([1, 2, 3])),
        throwsA(isA<FileSystemException>()),
      );

      // Le répertoire-cible est intact, aucun temporaire ni sauvegarde.
      expect(Directory(path).existsSync(), isTrue);
      final leftovers = Directory(tmp.path).listSync().where(
        (e) =>
            p.basename(e.path).contains('.tmp-') ||
            p.basename(e.path).contains('.bak-'),
      );
      expect(leftovers, isEmpty);
    });

    test('le répertoire parent est créé au besoin', () async {
      final path = '${tmp.path}/a/b/coffre.mpvault';
      await vaultStorage.writeBytes(path, Uint8List.fromList([9]));
      expect(vaultStorage.readBytes(path), [9]);
    });
  });

  group('sauvegardes locales tournantes', () {
    test('une sauvegarde est créée à côté du coffre, contenu identique',
        () async {
      final path = '${tmp.path}/coffre.mpvault';
      final bytes = Uint8List.fromList([1, 2, 3, 42]);
      await vaultStorage.writeBytes(path, bytes);

      final backup = File(vaultBackupPath(path, 1));
      expect(backup.existsSync(), isTrue);
      expect(backup.readAsBytesSync(), bytes);
    });

    test('rotation : N copies conservées, la plus ancienne est écartée',
        () async {
      final path = '${tmp.path}/coffre.mpvault';
      final writes = vaultBackupCount + 2;
      for (var i = 1; i <= writes; i++) {
        await vaultStorage.writeBytes(path, Uint8List.fromList([i]));
      }

      // N copies, et rien au-delà.
      for (var age = 1; age <= vaultBackupCount; age++) {
        expect(File(vaultBackupPath(path, age)).existsSync(), isTrue,
            reason: '.bak-$age');
      }
      expect(
        File(vaultBackupPath(path, vaultBackupCount + 1)).existsSync(),
        isFalse,
      );

      // `.bak-1` = l'état courant (juste écrit), `.bak-N` = le plus ancien
      // conservé. L'état [1] est évincé, [2] aussi.
      expect(File(vaultBackupPath(path, 1)).readAsBytesSync(), [writes]);
      expect(
        File(vaultBackupPath(path, vaultBackupCount)).readAsBytesSync(),
        [writes - vaultBackupCount + 1],
      );
    });

    test('rotation avec un cran manquant : aucune copie n\'est perdue',
        () async {
      final path = '${tmp.path}/coffre.mpvault';
      File(path).writeAsBytesSync(const [5]);
      File(vaultBackupPath(path, 1)).writeAsBytesSync(const [4]);
      File(vaultBackupPath(path, 3)).writeAsBytesSync(const [2]);

      await rotateVaultBackups(path);

      // Chaque cran présent a vieilli d'un cran ; `.bak-2` reste vide.
      expect(File(vaultBackupPath(path, 1)).readAsBytesSync(), [5]);
      expect(File(vaultBackupPath(path, 2)).readAsBytesSync(), [4]);
      expect(File(vaultBackupPath(path, 3)).existsSync(), isFalse);
      expect(File(vaultBackupPath(path, 4)).readAsBytesSync(), [2]);
    });

    test('supprimer le coffre supprime ses sauvegardes', () async {
      final path = '${tmp.path}/coffre.mpvault';
      await vaultStorage.writeBytes(path, Uint8List.fromList([1]));
      await vaultStorage.writeBytes(path, Uint8List.fromList([1, 2]));

      await vaultStorage.delete(path);

      expect(vaultStorage.exists(path), isFalse);
      for (var age = 1; age <= vaultBackupCount; age++) {
        expect(File(vaultBackupPath(path, age)).existsSync(), isFalse,
            reason: '.bak-$age');
      }
    });

    test('la migration ne déplace pas les sauvegardes', () {
      final from = '${tmp.path}/Documents/magicpassword.mpvault';
      final to = '${tmp.path}/share/magicpassword/magicpassword.mpvault';
      Directory(p.dirname(from)).createSync(recursive: true);
      File(from).writeAsBytesSync(const [1, 2, 3]);
      // Sauvegarde « héritée » dans l'ancien emplacement.
      File(vaultBackupPath(from, 1)).writeAsBytesSync(const [0]);

      expect(moveVaultFile(from, to), isTrue);
      expect(File(to).readAsBytesSync(), [1, 2, 3]);

      // La sauvegarde reste dans l'ancien emplacement : elle appartient à
      // l'histoire de cet emplacement, et le nouveau démarre sa propre
      // rotation à la première écriture.
      expect(File(vaultBackupPath(from, 1)).existsSync(), isTrue);
      expect(File(vaultBackupPath(to, 1)).existsSync(), isFalse);
    });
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

    test('une sauvegarde est en 0600 (propriétaire seul)', () async {
      final path = '${tmp.path}/coffre.mpvault';
      await vaultStorage.writeBytes(path, Uint8List.fromList([1]));

      expect(modeOf(vaultBackupPath(path, 1)), '600');
    });

    test('réécrire resserre un coffre hérité trop large', () async {
      // Le `rename` atomique remplace la cible : les droits du temporaire
      // (resserrés avant le renommage) s'appliquent au coffre existant.
      final path = '${tmp.path}/coffre.mpvault';
      File(path).writeAsBytesSync(const [1]);
      chmod(path, '0644');
      expect(modeOf(path), '644');

      await vaultStorage.writeBytes(path, Uint8List.fromList([1, 2]));

      expect(modeOf(path), '600');
    });
  }, skip: posix ? null : 'bits de permission : Linux/macOS uniquement');
}
