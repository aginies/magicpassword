import 'dart:convert';
import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Pièces jointes (binaires KDBX) exposées par [Entry] : ajout,
/// remplacement par nom, suppression, persistance save+reopen, exclusion de
/// la recherche.
void main() {
  const password = 'master';
  const config = VaultConfig(kdfMemoryKiB: 16 * 1024);

  Uint8List bytes(String s) => Uint8List.fromList(utf8.encode(s));

  test('setAttachment / attachments / removeAttachment', () async {
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry()..title = 'Doc';

    expect(entry.hasAttachments, isFalse);
    expect(entry.attachments, isEmpty);

    entry.setAttachment('note.txt', bytes('hello'));
    entry.setAttachment('binaire.dat', Uint8List.fromList([0, 1, 2, 255]));

    expect(entry.hasAttachments, isTrue);
    // Triées par nom (insensible à la casse).
    final names = entry.attachments.map((a) => a.name).toList();
    expect(names, <String>['binaire.dat', 'note.txt']);
    final note = entry.attachments.firstWhere((a) => a.name == 'note.txt');
    expect(utf8.decode(note.bytes), 'hello');
    expect(note.humanSize, '5 o');

    entry.removeAttachment('note.txt');
    expect(entry.attachments.map((a) => a.name), <String>['binaire.dat']);

    // Supprimer une pièce absente : no-op.
    entry.removeAttachment('note.txt');
    expect(entry.attachments, hasLength(1));
    vault.lock();
  });

  test('setAttachment replaces by name, no-op on identical bytes', () async {
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry()..title = 'Doc';

    entry.setAttachment('f.txt', bytes('v1'));
    entry.setAttachment('f.txt', bytes('v2'));
    expect(entry.attachments, hasLength(1));
    expect(utf8.decode(entry.attachments.single.bytes), 'v2');

    // Mêmes octets : pas de réécriture (le fichier ne devient pas sale).
    final dirtyBefore = vault.isDirty;
    entry.setAttachment('f.txt', bytes('v2'));
    expect(vault.isDirty, dirtyBefore);
    vault.lock();
  });

  test('persistence: attachments survive save + reopen', () async {
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry()..title = 'Doc';
    entry.setAttachment('rapport.pdf', bytes('%PDF-1.4 fake'));
    final fileBytes = await vault.save();
    vault.lock();

    final reopened = await VaultFile.open(fileBytes, password);
    final doc = reopened.entries.singleWhere((e) => e.title == 'Doc');
    expect(doc.attachments, hasLength(1));
    expect(doc.attachments.single.name, 'rapport.pdf');
    expect(utf8.decode(doc.attachments.single.bytes), '%PDF-1.4 fake');
    reopened.lock();
  });

  test('attachment content never feeds the search index', () async {
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry()
      ..title = 'Doc'
      ..password = 'pw';
    entry.setAttachment('secret.txt', bytes('MOTDEPASSECACHE'));
    expect(vault.search('MOTDEPASSECACHE'), isEmpty);
    // Le titre, lui, reste cherchable.
    expect(vault.search('Doc'), hasLength(1));
    vault.lock();
  });

  test('a KeePassXC-style imported attachment is preserved and visible',
      () async {
    // Le binaire importé d'un KDBX tiers vit dans l'arbre KDBX ; le wrapper
    // l'expose désormais (avant : invisible et « perdu » pour l'UI).
    final vault = await VaultFile.create(password, config: config);
    final entry = vault.rootGroup.createEntry()..title = 'Importée';
    // createBinary (API kdbx brute) = ce que produit la lecture d'un KDBX.
    entry.kdbxEntry.createBinary(
      isProtected: false,
      name: 'capture.png',
      bytes: Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
    );
    expect(entry.attachments.single.name, 'capture.png');
    expect(entry.attachments.single.bytes, <int>[0x89, 0x50, 0x4E, 0x47]);
    vault.lock();
  });
}