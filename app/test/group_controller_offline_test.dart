import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/state/failure.dart';
import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/storage/group_cache.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:magicpassword/sync/sync_client.dart' show vaultChecksum;
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;

import 'support/fake_group_server.dart';
import 'support/fast_config.dart';
import 'support/temp_dir.dart';

/// Tests hors ligne de [GroupController] avec [GroupCache] : la copie locale
/// d'un groupe (liste + blob + méta) permet de **lire** sans réseau, les
/// écritures échouent avec [FailureKind.groupOffline] et repartent au retour
/// en ligne (conflit inclus).
///
/// « Hors ligne » se simule de deux façons : le factory renvoie `null` (pas
/// de session) ou le serveur refuse tout (`401` — session expirée).
void main() {
  late FakeGroupServer server;
  late MemorySecretStore store;
  late GroupController controller;
  late GroupCache cache;
  late Directory tempDir;
  var connected = true;

  setUp(() async {
    server = FakeGroupServer();
    store = MemorySecretStore();
    connected = true;
    tempDir = await Directory.systemTemp.createTemp('group-cache-test');
    cache = GroupCache(Directory(p.join(tempDir.path, 'groups')));
    controller = GroupController(
      clientFactory: () => connected
          ? GroupClient('https://sync.example',
              token: 'tok', httpClient: server.client)
          : null,
      selfEmail: () => server.selfEmail,
      store: store,
      config: fastConfig,
      cache: cache,
    );
  });

  tearDown(() async {
    await deleteTempDir(tempDir);
  });

  void goOffline() {
    connected = false;
    controller.resetClient();
  }

  void goOnline() {
    connected = true;
    controller.resetClient();
  }

  Future<Entry> personalEntry() async {
    final vault = await VaultFile.create('master-password', config: fastConfig);
    return vault.rootGroup.createEntry()
      ..title = 'GitHub'
      ..username = 'team'
      ..password = 'hunter2';
  }

  /// Blob chiffré avec la même `K_g` que le groupe [id], contenant une seule
  /// entrée [title] : simule un push d'un autre membre.
  Future<Uint8List> foreignBlob(int id, String title) async {
    final code = GroupKeyCode.decode(store.values['group.$id.key']!);
    final vault = await VaultFile.create(code.vaultPassword, config: fastConfig);
    vault.rootGroup.createEntry().title = title;
    return vault.save();
  }

  test('online refresh writes the cache; offline refresh falls back to it',
      () async {
    await controller.createGroup('Family');
    expect(await cache.loadList(), isNotNull);

    server.unauthorized = true; // session expirée → 401 sur toutes les routes
    await controller.refresh(); // ne doit pas lever

    expect(controller.groups, hasLength(1));
    expect(controller.groups.single.name, 'Family');
    expect(controller.listFromCache, isTrue);
    expect(controller.listSyncedAt, isNotNull);
  });

  test('offline refresh with an empty cache rethrows the original failure',
      () async {
    server.unauthorized = true;
    await expectLater(
      controller.refresh(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupNotConnected)),
    );
    expect(controller.listFromCache, isFalse);
  });

  test('no account: no fallback, groupNotConnected as before', () async {
    await controller.createGroup('Family'); // le cache a maintenant une liste
    goOffline();
    await expectLater(
      controller.refresh(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupNotConnected)),
    );
  });

  test('offline open from cache: blob + key → readable, openedFromCache',
      () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    await controller.shareEntry(await personalEntry());
    controller.closeGroup();

    goOffline();
    await controller.open(id);

    expect(controller.isGroupOpen, isTrue);
    expect(controller.openedFromCache, isTrue);
    expect(controller.entries.map((e) => e.title), ['GitHub']);
  });

  test('offline open without cache → groupNoCache', () async {
    final g = server.addGroup('Family');
    g.blob = Uint8List.fromList([1, 2, 3]); // le blob existe côté serveur
    g.timestamp = 1;
    g.version = 1;
    goOffline();
    await expectLater(
      controller.open(g.id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupNoCache)),
    );
  });

  test('offline open with a cached blob but no key → groupKeyMissing',
      () async {
    final id = await controller.createGroup('Family');
    await controller.open(id); // le cache a maintenant le blob
    controller.closeGroup();
    await store.delete('group.$id.key'); // la clé est perdue du keystore
    controller.lock(); // … et des clés de session en RAM
    goOffline();
    await expectLater(
      controller.open(id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupKeyMissing)),
    );
  });

  test('offline open with a stale cached key → groupKeyStale', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id); // cache : blob + méta, clé v1 dans le keystore
    controller.closeGroup();
    // La clé a tourné (v2) et la liste en cache le reflète :
    server.groups[id]!.keyVersion = 2;
    await cache.saveList([
      ShareGroup(id: id, name: 'Family', keyVersion: 2, role: 'owner'),
    ]);
    // La liste en mémoire vient de la copie locale (comme au retour sur
    // l'onglet Groupes hors ligne) :
    server.unauthorized = true;
    await controller.refresh();
    goOffline();
    await expectLater(
      controller.open(id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupKeyStale)),
    );
  });

  test('network dies while open: the in-memory vault is kept', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    goOffline();
    await controller.open(id); // chemin en ligne impossible → copie locale
    expect(controller.isGroupOpen, isTrue);
    expect(controller.openedFromCache, isTrue);
  });

  test('saveGroup offline → groupOffline, the in-memory edit survives',
      () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    controller.closeGroup();
    goOffline();
    await controller.open(id);

    await expectLater(
      controller.shareEntry(await personalEntry()),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupOffline)),
    );
    // La modification est encore en mémoire : elle partira à la prochaine
    // sauvegarde en ligne.
    expect(controller.entries.map((e) => e.title), ['GitHub']);
  });

  test('back online, nobody wrote: the offline edit is pushed', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    controller.closeGroup();
    goOffline();
    await controller.open(id);
    await expectLater(
      controller.shareEntry(await personalEntry()),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupOffline)),
    );

    goOnline();
    await controller.saveGroup();
    expect(controller.openedFromCache, isFalse);

    // Le serveur a bien reçu l'entrée.
    final code = await controller.storedCode(id);
    final meta = await GroupClient('https://sync.example',
            token: 'tok', httpClient: server.client)
        .pullVault(id);
    final other = await VaultFile.open(meta!.blob, code!.vaultPassword);
    expect(other.rootGroup.entries.single.title, 'GitHub');
  });

  test('back online, a member wrote: conflict adopted, cache updated',
      () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    controller.closeGroup();
    goOffline();
    await controller.open(id);
    await expectLater(
      controller.shareEntry(await personalEntry()),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupOffline)),
    );

    // Pendant ce temps, un autre membre pousse un blob plus récent.
    final g = server.groups[id]!;
    g.blob = await foreignBlob(id, 'From Bob');
    g.version += 1;
    g.timestamp = DateTime.now().millisecondsSinceEpoch + 1000;
    g.checksum = vaultChecksum(g.blob!);

    goOnline();
    await expectLater(
      controller.saveGroup(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupConflict)),
    );
    // L'état distant est adopté (l'édition hors ligne est abandonnée) :
    expect(controller.entries.map((e) => e.title), ['From Bob']);
    // … et le cache tient maintenant l'état distant.
    final meta = await cache.loadMeta(id);
    expect(meta!.timestamp, g.timestamp);
  });

  test('cached blob without meta: the online save is conservative (conflict)',
      () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    controller.closeGroup();
    // Écriture partielle simulée : le blob est en cache, la méta est perdue.
    await File(p.join(cache.path, 'group_$id.meta.json')).delete();
    goOffline();
    await controller.open(id); // `_base` = null (pas de méta en cache)
    goOnline();
    await expectLater(
      controller.saveGroup(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupConflict)),
    );
    // L'état distant (identique ici) est adopté, jamais d'écrasement aveugle.
    expect(controller.entries, isEmpty);
  });

  test('leave wipes the group cache files', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    expect(await cache.loadBlob(id), isNotNull);
    await controller.leave(id);
    expect(await cache.loadBlob(id), isNull);
    expect(await cache.loadMeta(id), isNull);
  });

  test('clear wipes the whole cache and the keystore keys', () async {
    final id = await controller.createGroup('Family');
    await controller.createGroup('Friends');
    expect(await cache.loadList(), isNotNull);
    expect(store.values.containsKey('group.$id.key'), isTrue);
    // L'effacement est attendu (déterministe) : plus de délai d'attente.
    await controller.clear();
    expect(await cache.loadList(), isNull);
    expect(await cache.loadBlob(id), isNull);
    expect(controller.groups, isEmpty);
    // Les clés de groupe du keystore sont effacées avec le cache.
    expect(store.values.containsKey('group.$id.key'), isFalse);
  });

  test('lock keeps the cache (the group can be reopened offline)', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    controller.lock();
    expect(await cache.loadBlob(id), isNotNull);
    goOffline();
    await controller.open(id);
    expect(controller.isGroupOpen, isTrue);
    expect(controller.openedFromCache, isTrue);
  });
}
