@Tags(['kdbx4'])
library;

import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';
import 'package:test/test.dart';

import 'internal/test_utils.dart';

/// Vérifie que les fichiers KDBX4 écrits sont *réellement* standard, c'est à
/// dire lisibles par KeePass / KeePassXC / pykeepass — pas seulement par ce
/// fork. Deux pièges historiques sont couverts :
///
/// - l'en-tête doit commencer par `0x9AA2D903 0xB54BFB67` puis minor/major
///   (et non un « magic v4 » maison) ;
/// - aucun champ d'en-tête réservé au KDBX3 (5 = TransformSeed, 6 =
///   TransformRounds, 8 = ProtectedStreamKey, 9 = StreamStartBytes, 10 =
///   InnerRandomStreamID) ne doit apparaître dans un fichier KDBX4.
void main() {
  final testUtil = TestUtil();

  /// Ids des champs d'en-tête présents dans [bytes] (parsing minimal).
  List<int> headerFieldIds(Uint8List bytes) {
    expect(bytes.length > 12, isTrue);
    final ids = <int>[];
    var pos = 12; // signature (2 x u32) + version (2 x u16)
    while (pos < bytes.length) {
      final id = bytes[pos];
      ids.add(id);
      if (id == 0) {
        break; // EndOfHeader
      }
      final size = bytes.buffer
          .asByteData(bytes.offsetInBytes + pos + 1, 4)
          .getUint32(0, Endian.little);
      pos += 1 + 4 + size;
    }
    expect(ids.last, 0, reason: 'EndOfHeader field manquant');
    return ids;
  }

  void expectStandardKdbx4(Uint8List bytes) {
    expect(
      bytes.sublist(0, 4),
      [0x03, 0xD9, 0xA2, 0x9A],
      reason: 'signature 1 (FileSignature1 = 0x9AA2D903)',
    );
    expect(
      bytes.sublist(4, 8),
      [0x67, 0xFB, 0x4B, 0xB5],
      reason: 'signature 2 (FileSignature2 = 0xB54BFB67)',
    );
    expect(bytes[8], 0, reason: 'version minor (4.0)');
    expect(bytes[9], 0);
    expect(bytes[10], 4, reason: 'version major (KDBX4)');
    expect(bytes[11], 0);

    final ids = headerFieldIds(bytes);
    expect(
      ids,
      isNot(anyElement(isIn([5, 6, 8, 9, 10]))),
      reason: 'champs KDBX3 interdits en KDBX4 (ids=$ids)',
    );
    expect(ids, contains(11), reason: 'KdfParameters (id 11) attendu');
  }

  test('un fichier KDBX4 créé est standard', () async {
    final format = testUtil.kdbxFormat;
    final file = format.create(
      Credentials(ProtectedValue.fromString('asdf')),
      'standard',
    );
    expect(file.header.version, KdbxVersion.V4);
    expectStandardKdbx4(await file.save());
  });

  test('un fichier KDBX3 converti en KDBX4 est standard', () async {
    final file = await testUtil.readKdbxFile('test/FooBar.kdbx', password: 'FooBar');
    expect(file.header.version, KdbxVersion.V3_1);
    file.upgrade(KdbxVersion.V4.major);
    final saved = await file.save();
    expectStandardKdbx4(saved);

    // Le mot de passe reste valable après conversion.
    final reread = await KdbxFormat().read(
      saved,
      Credentials(ProtectedValue.fromString('FooBar')),
    );
    expect(reread.header.version, KdbxVersion.V4);
  });
}
