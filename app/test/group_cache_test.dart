import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/storage/group_cache.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// Tests unitaires de [GroupCache] : aller-retours liste / blob / méta,
/// fichiers absents et corrompus, suppression, droits `0600`.
void main() {
  late Directory tempDir;
  late GroupCache cache;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('group-cache-unit');
    cache = GroupCache(Directory(p.join(tempDir.path, 'groups')));
  });

  tearDown(() async {
    await deleteTempDir(tempDir);
  });

  test('saveList / loadList round-trip', () async {
    await cache.saveList([
      ShareGroup(id: 1, name: 'Family', keyVersion: 1, role: 'owner'),
      ShareGroup(id: 2, name: 'Work', keyVersion: 3, role: 'member'),
    ]);
    final loaded = await cache.loadList();
    expect(loaded, isNotNull);
    expect(loaded!.syncedAt, greaterThan(0));
    expect(loaded.groups, hasLength(2));
    expect(loaded.groups[0].id, 1);
    expect(loaded.groups[0].name, 'Family');
    expect(loaded.groups[0].keyVersion, 1);
    expect(loaded.groups[0].role, 'owner');
    expect(loaded.groups[1].keyVersion, 3);
  });

  test('loadList on an empty cache → null', () async {
    expect(await cache.loadList(), isNull);
  });

  test('corrupt list.json → null (the cache is treated as empty, not an error)',
      () async {
    final dir = Directory(p.join(tempDir.path, 'groups'))..createSync();
    File(p.join(dir.path, 'list.json')).writeAsStringSync('{pas du json');
    expect(await cache.loadList(), isNull);
  });

  test('saveBlob / loadBlob round-trip', () async {
    final blob = Uint8List.fromList(List.generate(64, (i) => i));
    await cache.saveBlob(7, blob, 3, 123456789, 'abc');
    expect(await cache.loadBlob(7), blob);
    expect(await cache.loadBlob(8), isNull);
  });

  test('saveBlob / loadMeta round-trip', () async {
    await cache.saveBlob(7, Uint8List.fromList([1]), 3, 123456789, 'abc');
    final meta = await cache.loadMeta(7);
    expect(meta, isNotNull);
    expect(meta!.version, 3);
    expect(meta.timestamp, 123456789);
    expect(meta.checksum, 'abc');
    // Horodatage de la copie locale (bandeau « lecture seule »).
    expect(meta.cachedAt, isNotNull);
    expect(meta.cachedAt, greaterThan(0));
    expect(await cache.loadMeta(8), isNull);
  });

  test('meta sans cachedAt (version antérieure) reste lisible', () async {
    // Compatibilité : les méta écrites avant l'ajout du champ ne doivent pas
    // être perdues (la perte de la méta = conflit conservateur à la
    // prochaine sauvegarde).
    final dir = Directory(p.join(tempDir.path, 'groups'))..createSync();
    File(p.join(dir.path, 'group_4.meta.json')).writeAsStringSync(
      '{"version": 2, "timestamp": 9, "checksum": "z"}',
    );
    final meta = await cache.loadMeta(4);
    expect(meta, isNotNull);
    expect(meta!.version, 2);
    expect(meta.timestamp, 9);
    expect(meta.cachedAt, isNull);
  });

  test('files are written 0600 (defense in depth, like the personal vault)',
      () async {
    if (Platform.isWindows) return; // les bits de mode n'existent pas
    await cache.saveBlob(7, Uint8List.fromList([1]), 1, 1, 'x');
    await cache.saveList([
      ShareGroup(id: 7, name: 'G', keyVersion: 1, role: 'owner'),
    ]);
    final blobMode = File(p.join(cache.path, 'group_7.mpvault'))
        .statSync()
        .mode
        .toRadixString(8);
    final listMode = File(p.join(cache.path, 'list.json'))
        .statSync()
        .mode
        .toRadixString(8);
    expect(blobMode, endsWith('600'));
    expect(listMode, endsWith('600'));
  });

  test('deleteGroup removes the blob and the meta, not the list', () async {
    await cache.saveList([
      ShareGroup(id: 7, name: 'G', keyVersion: 1, role: 'owner'),
    ]);
    await cache.saveBlob(7, Uint8List.fromList([1]), 1, 1, 'x');
    await cache.deleteGroup(7);
    expect(await cache.loadBlob(7), isNull);
    expect(await cache.loadMeta(7), isNull);
    expect(await cache.loadList(), isNotNull);
  });

  test('prune removes the files of the groups missing from the list', () async {
    await cache.saveList([
      ShareGroup(id: 1, name: 'Family', keyVersion: 1, role: 'owner'),
      ShareGroup(id: 2, name: 'Work', keyVersion: 1, role: 'member'),
    ]);
    await cache.saveBlob(1, Uint8List.fromList([1]), 1, 1, 'x');
    await cache.saveBlob(2, Uint8List.fromList([2]), 1, 1, 'y');
    // Le groupe 1 a été supprimé côté serveur (par le propriétaire) : il
    // ne reste que le 2 dans la liste fraîchement synchronisée.
    await cache.prune({2});
    expect(await cache.loadBlob(1), isNull);
    expect(await cache.loadMeta(1), isNull);
    expect(await cache.loadBlob(2), isNotNull);
    expect(await cache.loadMeta(2), isNotNull);
    // Le fichier de liste est intact (c'est saveList qui le réécrit).
    expect(await cache.loadList(), isNotNull);
  });

  test('prune keeps the listed groups and ignores foreign files', () async {
    await cache.saveList([
      ShareGroup(id: 3, name: 'G', keyVersion: 1, role: 'owner'),
    ]);
    await cache.saveBlob(3, Uint8List.fromList([3]), 1, 1, 'x');
    // Fichiers hors du motif group_<id>.{mpvault,meta.json} : intouchables.
    final dir = Directory(p.join(tempDir.path, 'groups'))..createSync();
    File(p.join(dir.path, 'group_abc.mpvault')).writeAsStringSync('x');
    File(p.join(dir.path, 'notes.txt')).writeAsStringSync('x');
    await cache.prune({3});
    expect(await cache.loadBlob(3), isNotNull);
    expect(File(p.join(dir.path, 'group_abc.mpvault')).existsSync(), isTrue);
    expect(File(p.join(dir.path, 'notes.txt')).existsSync(), isTrue);
  });

  test('prune on an empty cache is a no-op', () async {
    await cache.prune({});
    expect(await cache.loadList(), isNull);
  });

  test('clear empties the whole cache', () async {
    await cache.saveList([
      ShareGroup(id: 7, name: 'G', keyVersion: 1, role: 'owner'),
    ]);
    await cache.saveBlob(7, Uint8List.fromList([1]), 1, 1, 'x');
    await cache.clear();
    expect(await cache.loadList(), isNull);
    expect(await cache.loadBlob(7), isNull);
    // Le cache reste utilisable après un clear (le répertoire est recréé).
    await cache.saveList([
      ShareGroup(id: 9, name: 'H', keyVersion: 1, role: 'member'),
    ]);
    expect((await cache.loadList())!.groups.single.id, 9);
  });

  test('a blob without its meta is a readable state (partial write)', () async {
    // État que le contrôleur traite de façon conservatrice (conflit, jamais
    // d'écrasement aveugle) : le blob est lisible, la méta est absente.
    final dir = Directory(p.join(tempDir.path, 'groups'))..createSync();
    File(p.join(dir.path, 'group_5.mpvault'))
        .writeAsBytesSync(Uint8List.fromList([9]));
    expect(await cache.loadBlob(5), isA<Uint8List>());
    expect(await cache.loadMeta(5), isNull);
  });

  test('utf8 in group names survives the round-trip', () async {
    await cache.saveList([
      ShareGroup(id: 1, name: 'Famille — été 2026', keyVersion: 1, role: 'owner'),
    ]);
    final loaded = await cache.loadList();
    expect(loaded!.groups.single.name, 'Famille — été 2026');
  });
}
