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

  test('isImage: détection par magic bytes (pas par extension)', () {
    final jpeg = EntryAttachment(
      name: 'sans-extension',
      bytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 0]),
    );
    final png = EntryAttachment(
      name: 'x.png',
      bytes: Uint8List.fromList(
          [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2]),
    );
    final webp = EntryAttachment(
      name: 'x.webp',
      bytes: Uint8List.fromList(
          [0x52, 0x49, 0x46, 0x46, 0x24, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]),
    );
    final gif87 = EntryAttachment(
      name: 'x.gif',
      bytes: Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x37, 0x61]),
    );
    final gif89 = EntryAttachment(
      name: 'x.gif',
      bytes: Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
    );
    expect(jpeg.isImage, isTrue);
    expect(png.isImage, isTrue);
    expect(webp.isImage, isTrue);
    expect(gif87.isImage, isTrue);
    expect(gif89.isImage, isTrue);

    // Pas des images : texte, PDF, BMP, TIFF, octets vides.
    expect(
      EntryAttachment(name: 'a.png', bytes: bytes('ceci n’est pas un PNG'))
          .isImage,
      isFalse,
    );
    expect(
      EntryAttachment(name: 'a.jpg', bytes: bytes('%PDF-1.4 fake')).isImage,
      isFalse,
    );
    expect(
      EntryAttachment(
          name: 'a.bmp',
          bytes: Uint8List.fromList([0x42, 0x4D, 0x00, 0x00])).isImage,
      isFalse,
    );
    expect(
      EntryAttachment(
          name: 'a.tiff',
          bytes: Uint8List.fromList([0x49, 0x49, 0x2A, 0x00])).isImage,
      isFalse,
    );
    expect(EntryAttachment(name: 'vide', bytes: Uint8List(0)).isImage, isFalse);

    // En-tête tronqué (moins d'octets que la signature) : pas une image.
    expect(
      EntryAttachment(name: 't', bytes: Uint8List.fromList([0xFF, 0xD8]))
          .isImage,
      isFalse,
    );
  });

  test('isText: heuristique UTF-8 + caractères de contrôle', () {
    // Texte courant : ASCII, UTF-8 accentué, tabulations/retours à la ligne.
    expect(
      EntryAttachment(name: 'a.txt', bytes: bytes('hello world')).isText,
      isTrue,
    );
    expect(
      EntryAttachment(name: 'a.md', bytes: utf8.encode('cafétéria ☕\n')).isText,
      isTrue,
    );
    expect(
      EntryAttachment(name: 'a.log', bytes: bytes('a\tb\nc\rd')).isText,
      isTrue,
    );

    // Pas du texte : binaire (NUL), UTF-16 (zéros alternés), UTF-8 invalide,
    // fichier vide.
    expect(
      EntryAttachment(
          name: 'b.bin',
          bytes: Uint8List.fromList([0, 1, 2, 0, 3])).isText,
      isFalse,
    );
    expect(
      EntryAttachment(
          name: 'u16.txt',
          bytes: Uint8List.fromList([0x68, 0, 0x65, 0])).isText,
      isFalse,
    );
    expect(
      EntryAttachment(
          name: 'bad.bin',
          bytes: Uint8List.fromList([0xFF, 0xFE, 0x00, 0x41])).isText,
      isFalse,
    );
    expect(
      EntryAttachment(name: 'vide', bytes: Uint8List(0)).isText,
      isFalse,
    );

    // Seuil à 1 % de caractères de contrôle : 1/100 → refus, 1/101 → accepté.
    final noise = List<int>.filled(100, 0x41)..[0] = 0x01;
    expect(
      EntryAttachment(name: 'noise', bytes: Uint8List.fromList(noise)).isText,
      isFalse,
    );
    final ok = List<int>.filled(101, 0x41)..[0] = 0x01;
    expect(
      EntryAttachment(name: 'ok', bytes: Uint8List.fromList(ok)).isText,
      isTrue,
    );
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