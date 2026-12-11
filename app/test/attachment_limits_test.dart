import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:magicpassword/state/vault_controller.dart';

import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Garde-fous de taille des pièces jointes (contrôleur) : plafond par
/// fichier ([maxAttachmentBytes]), budget du coffre projeté
/// ([vaultAttachmentBudget]), remplacement par nom, import KDBX.
///
/// Le budget est injectable par le constructeur (jointure de test) : pas
/// besoin de fixtures de 15 Mio pour tester le budget de 14,4 Mio. Les
/// octets sont aléatoires (incompressibles) : le coffre grossit de la taille
/// exacte des fichiers, les projections restent déterministes.
void main() {
  late Directory tempDir;
  late String vaultPath;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mp-attachment-limits');
    vaultPath = '${tempDir.path}/vault.mpvault';
  });

  tearDown(() async => deleteTempDir(tempDir));

  Future<VaultController> openVault({int? budget}) async {
    final created = await VaultFile.create('master', config: fastConfig);
    await File(vaultPath).writeAsBytes(await created.save(), flush: true);
    final vault = VaultController(
      vaultPath: vaultPath,
      attachmentBudget: budget,
    );
    await vault.unlock('master');
    return vault;
  }

  Uint8List random(int n) {
    final rnd = Random(42);
    return Uint8List.fromList(
      Iterable<int>.generate(n, (_) => rnd.nextInt(256)).toList(),
    );
  }

  test('setAttachment rejects files over maxAttachmentBytes', () async {
    final vault = await openVault();
    final entry = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: 'E'}),
    );
    expect(
      () => vault.setAttachment(
        entry,
        'big.bin',
        random(maxAttachmentBytes + 1),
      ),
      throwsA(
        isA<AttachmentLimitException>()
          .having(
            (e) => e.kind,
            'kind',
            AttachmentLimitKind.perFile,
          )
          .having((e) => e.limit, 'limit', maxAttachmentBytes),
      ),
    );
    expect(entry.hasAttachments, isFalse);
  });

  test('setAttachment rejects when the projected vault exceeds the budget', () async {
    const budget = 8192;
    final vault = await openVault(budget: budget);
    final entry = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: 'E'}),
    );
    final base = vault.lastSavedSize;
    expect(base, lessThan(budget));
    // Première pièce jointe : dans la marge (la moitié).
    final aSize = (budget - base) ~/ 2;
    await vault.setAttachment(entry, 'a.bin', random(aSize));
    // Seconde : base + a + b > budget → refusée, l'entrée n'est pas modifiée.
    final bSize = budget - base - aSize + 1;
    expect(
      () => vault.setAttachment(entry, 'b.bin', random(bSize)),
      throwsA(
        isA<AttachmentLimitException>().having(
          (e) => e.kind,
          'kind',
          AttachmentLimitKind.vaultBudget,
        ),
      ),
    );
    expect(entry.attachments.map((a) => a.name), <String>['a.bin']);
  });

  test('replacing an attachment only counts the size difference', () async {
    const budget = 8192;
    final vault = await openVault(budget: budget);
    final entry = await vault.addEntry(
      EntryDraft.fromFields({EntryField.title: 'E'}),
    );
    final base = vault.lastSavedSize;
    // Marge de 512 o contre les surcoûts gzip/GCM de la sauvegarde.
    final size = budget - base - 512;
    await vault.setAttachment(entry, 'f.bin', random(size));
    // Remplacement de même taille : croissance nette 0 → accepté.
    await vault.setAttachment(entry, 'f.bin', random(size));
    expect(entry.attachments, hasLength(1));
    // Remplacement qui grossit : refusé.
    expect(
      () => vault.setAttachment(entry, 'f.bin', random(size + 1024)),
      throwsA(isA<AttachmentLimitException>()),
    );
  });

  test(
    'importKdbxEntries rejects when imported attachments exceed the budget',
    () async {
      const budget = 8192;
      final vault = await openVault(budget: budget);
      final base = vault.lastSavedSize;
      final imported = [
        KdbxImportEntry(
          title: 'T',
          url: '',
          username: '',
          attachments: [
            EntryAttachment(name: 'big.bin', bytes: random(budget - base + 1)),
          ],
        ),
      ];
      expect(
        () => vault.importKdbxEntries(imported),
        throwsA(
          isA<AttachmentLimitException>().having(
            (e) => e.kind,
            'kind',
            AttachmentLimitKind.vaultBudget,
          ),
        ),
      );
      // Rien n'a été écrit.
      expect(vault.allEntries, isEmpty);
    },
  );

  test('importKdbxEntries accepts attachments within the budget', () async {
    final vault = await openVault();
    final imported = [
      KdbxImportEntry(
        title: 'T',
        url: '',
        username: '',
        attachments: [
          EntryAttachment(
            name: 'a.txt',
            bytes: Uint8List.fromList([1, 2, 3]),
          ),
        ],
      ),
    ];
    final count = await vault.importKdbxEntries(imported);
    expect(count, 1);
    expect(vault.allEntries.single.attachments.single.name, 'a.txt');
  });

  test('lastSavedSize tracks the saved blob', () async {
    final vault = await openVault();
    expect(vault.lastSavedSize, greaterThan(0));
    final before = vault.lastSavedSize;
    await vault.addEntry(EntryDraft.fromFields({EntryField.title: 'X'}));
    expect(vault.lastSavedSize, greaterThan(before));
  });
}
