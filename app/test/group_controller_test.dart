import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magicpassword/state/failure.dart';
import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_credentials.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import 'support/fake_group_server.dart';
import 'support/fast_config.dart';

/// Keystore qui perd silencieusement les écritures (`flutter_secure_storage`
/// sur un trousseau verrouillé) : les tests vérifient que la session tient.
class _ForgetfulStore implements SecretStore {
  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

/// Behaviour tests of [GroupController] against an in-memory group server
/// ([FakeGroupServer], qui reflète `server/lib/src/server.dart` : rôles
/// owner/member, rotation de `key_version`, push « le plus récent gagne »).
void main() {
  late FakeGroupServer server;
  late MemorySecretStore store;
  late GroupController controller;
  var connected = true;

  setUp(() {
    server = FakeGroupServer();
    store = MemorySecretStore();
    connected = true;
    controller = GroupController(
      clientFactory: () => connected
          ? GroupClient('https://sync.example',
              token: 'tok', httpClient: server.client)
          : null,
      selfEmail: () => server.selfEmail,
      store: store,
      config: fastConfig,
    );
  });

  test('not connected → notConnected', () async {
    connected = false;
    await expectLater(
      controller.refresh(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupNotConnected)),
    );
  });

  test('createGroup pushes an empty vault and stores K_g', () async {
    final id = await controller.createGroup('Family');

    expect(controller.groups.single.name, 'Family');
    expect(controller.groups.single.role, 'owner');
    final remote = await server.client
        .get(Uri.parse('https://sync.example/api/groups/$id/vault'),
            headers: {'authorization': 'Bearer tok'});
    expect(remote.statusCode, 200, reason: 'the initial blob must be pushed');

    final code = store.values['group.$id.key']!;
    final decoded = GroupKeyCode.decode(code);
    expect(decoded.groupId, id);
    expect(decoded.keyVersion, 1);

    // The pushed blob is a real group vault, openable with K_g alone.
    final meta = VaultMeta.fromJson(jsonDecode(remote.body) as Map<String, dynamic>);
    final vault = await VaultFile.open(meta.blob, decoded.vaultPassword);
    expect(vault.name, 'Family');
  });

  test('join rejects an unreadable code', () async {
    await expectLater(
      controller.join('not a code'),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupInvalidCode)),
    );
  });

  test('join refuses a group the account is not a member of', () async {
    final id = await controller.createGroup('Family');
    final code = GroupKeyCode.decode(store.values['group.$id.key']!);
    // Another account scans the code: the server answers 403.
    store.values.clear();
    final other = GroupController(
      clientFactory: () => GroupClient('https://sync.example',
          token: 'tok', httpClient: _OutsiderServer(server).client),
      selfEmail: () => 'outsider@x.com',
      store: store,
      config: fastConfig,
    );
    await expectLater(
      other.join(code.encode()),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupNotMember)),
    );
    expect(store.values, isEmpty, reason: 'no key must be kept on refusal');
  });

  test('open needs a key, then opens the shared vault', () async {
    final id = await controller.createGroup('Family');
    controller.closeGroup();

    // The creator shares an entry from another device: open + push.
    final code = GroupKeyCode.decode(store.values['group.$id.key']!);
    final otherDevice = await VaultFile.open(
      (await GroupClient('https://sync.example', token: 'tok', httpClient: server.client)
              .pullVault(id))!
          .blob,
      code.vaultPassword,
    );
    otherDevice.rootGroup.createEntry()
      ..title = 'Wi-Fi'
      ..password = 'guest-wifi';
    final shared = await otherDevice.save();
    await GroupClient('https://sync.example', token: 'tok', httpClient: server.client)
        .pushVault(
            id,
            VaultMeta(
              blob: shared,
              version: 2,
              timestamp: DateTime.now().millisecondsSinceEpoch + 1000,
              checksum: 'c2',
            ));

    await controller.open(id);
    expect(controller.isGroupOpen, isTrue);
    expect(controller.entries.single.title, 'Wi-Fi');
    expect(controller.entries.single.password, 'guest-wifi');
    controller.closeGroup();
    expect(controller.isGroupOpen, isFalse);
    expect(controller.entries, isEmpty);
  });

  test('search filters the group entries (full text, every word)', () async {
    final id = await controller.createGroup('Family');

    // Deux entrées poussées depuis un autre appareil : la recherche porte sur
    // le coffre partagé déchiffré, pas sur une copie locale.
    final code = GroupKeyCode.decode(store.values['group.$id.key']!);
    final otherDevice = await VaultFile.open(
      (await GroupClient('https://sync.example',
                  token: 'tok', httpClient: server.client)
              .pullVault(id))!
          .blob,
      code.vaultPassword,
    );
    otherDevice.rootGroup.createEntry()
      ..title = 'GitHub'
      ..username = 'team'
      ..password = 'hunter2';
    otherDevice.rootGroup.createEntry()
      ..title = 'Wi-Fi'
      ..username = 'guest'
      ..password = 'guest-wifi'
      ..notes = 'box in the attic';
    final shared = await otherDevice.save();
    await GroupClient('https://sync.example', token: 'tok', httpClient: server.client)
        .pushVault(
            id,
            VaultMeta(
              blob: shared,
              version: 2,
              timestamp: DateTime.now().millisecondsSinceEpoch + 1000,
              checksum: 'c2',
            ));
    await controller.open(id);

    expect(controller.search('').map((e) => e.title), ['GitHub', 'Wi-Fi']);
    // Insensible à la casse, sur tous les champs indexables (titre, notes…).
    expect(controller.search('github').map((e) => e.title), ['GitHub']);
    expect(controller.search('ATTIC').map((e) => e.title), ['Wi-Fi']);
    // Chaque mot doit être présent (comme la recherche du coffre personnel).
    expect(controller.search('wi guest').map((e) => e.title), ['Wi-Fi']);
    expect(controller.search('github guest'), isEmpty);
    // Une requête vide ou faite de blancs ne filtre rien.
    expect(controller.search('   ').map((e) => e.title), ['GitHub', 'Wi-Fi']);
    expect(controller.search('rien-ne-colle'), isEmpty);
  });

  test('open without any key → keyMissing', () async {
    // Groupe créé par un autre compte, dont ce client est membre : il n'a
    // jamais reçu K_g (aucun code scanné, rien dans le keystore).
    final group = server.addGroup('Family', ownerEmail: 'bob@x.com');
    group.roles[server.selfUserId] = 'member';

    await expectLater(
      controller.open(group.id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupKeyMissing)),
    );
  });

  test('the creator keeps K_g without scanning anything', () async {
    // Régression : après `createGroup`, la clé vit en mémoire — vider le
    // keystore (trousseau verrouillé, écriture perdue) ne doit pas transformer
    // « ouvrir mon groupe » en « rescanner le QR du propriétaire ».
    final id = await controller.createGroup('Family');
    store.values.clear();
    controller.closeGroup();

    expect(await controller.storedCode(id), isNotNull);
    await controller.open(id);
    expect(controller.isGroupOpen, isTrue);
  });

  test('a forgetful keystore does not lock the creator out', () async {
    // `flutter_secure_storage` peut répondre `null` (trousseau Linux
    // verrouillé) : la clé de session suffit pour toute la session.
    final forgetful = GroupController(
      clientFactory: () => GroupClient('https://sync.example',
          token: 'tok', httpClient: server.client),
      selfEmail: () => server.selfEmail,
      store: _ForgetfulStore(),
      config: fastConfig,
    );
    addTearDown(forgetful.dispose);

    final id = await forgetful.createGroup('Family');
    expect(await forgetful.storedCode(id), isNotNull);
    await forgetful.open(id);
    expect(forgetful.isGroupOpen, isTrue);
  });

  test('open with a stale key → keyStale (a member was revoked)', () async {
    final id = await controller.createGroup('Family');
    controller.closeGroup();
    // The owner revokes someone: the server bumps key_version.
    server.groups[id]!.keyVersion = 2;

    await expectLater(
      controller.open(id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupKeyStale)),
    );
  });

  test('open with the wrong key → wrongKey', () async {
    // Le groupe existe avec un blob chiffré par K_g_A ; le keystore contient
    // un code de même version mais une autre clé (QR d'un autre groupe).
    final group = server.addGroup('Family', ownerEmail: 'bob@x.com');
    group.roles[server.selfUserId] = 'member';
    final good = GroupKeyCode.generate(group.id, keyVersion: 1);
    final vault = await VaultFile.create(good.vaultPassword,
        name: 'Family', config: fastConfig);
    group.blob = await vault.save();
    group.version = 1;
    group.timestamp = DateTime.now().millisecondsSinceEpoch;
    store.values['group.${group.id}.key'] =
        GroupKeyCode.generate(group.id, keyVersion: 1).encode();

    await expectLater(
      controller.open(group.id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupWrongKey)),
    );
  });

  test('opening the group again does not re-download the envelope', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    expect(server.vaultPulls, 1);

    // Retour sur l'écran du groupe (même groupe, même version serveur) : le
    // coffre déchiffré est déjà en mémoire, rien à re-télécharger.
    await controller.open(id);
    expect(server.vaultPulls, 1, reason: 'le blob ne repart pas sur le réseau');
    expect(server.vaultMetas, greaterThan(1));
    expect(controller.isGroupOpen, isTrue);

    // Après fermeture, il faut bien un nouveau téléchargement (le contenu
    // déchiffré a été effacé de la mémoire).
    controller.closeGroup();
    await controller.open(id);
    expect(server.vaultPulls, 2);
  });

  test('saveGroup checks the server state without pulling the blob', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    final pullsAfterOpen = server.vaultPulls;

    await controller.shareEntry(await _personalEntry());
    expect(server.vaultPulls, pullsAfterOpen,
        reason: 'seul le timestamp serveur est lu avant de pousser');
    expect((await GroupClient('https://sync.example', token: 'tok', httpClient: server.client)
            .pullVaultMeta(id))!
        .version, 2);
  });

  test('shareEntry copies every field into the group vault', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);

    final source = await _personalEntry();
    final copy = await controller.shareEntry(source);

    expect(controller.entries.map((e) => e.title), ['GitHub']);
    expect(copy.username, 'team');
    expect(copy.password, 'hunter2');
    expect(copy.otpAuth, startsWith('otpauth://totp/'));
    expect(copy.customFields['recovery'], 'abc-123');
    expect(copy.isFavorite, isTrue);

    // Pushed: a fresh device opening the group sees the same entry.
    final code = await controller.storedCode(id);
    final meta = await GroupClient('https://sync.example', token: 'tok', httpClient: server.client)
        .pullVault(id);
    final other = await VaultFile.open(meta!.blob, code!.vaultPassword);
    expect(other.rootGroup.entries.single.password, 'hunter2');
  });

  test('saveGroup adopts the server blob when it is newer (conflict)',
      () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    await controller.shareEntry(await _personalEntry());

    // Another member pushes a newer version in the meantime.
    final code = (await controller.storedCode(id))!;
    final remote = await GroupClient('https://sync.example', token: 'tok', httpClient: server.client)
        .pullVault(id);
    final theirs = await VaultFile.open(remote!.blob, code.vaultPassword);
    theirs.rootGroup.createEntry().title = 'From another device';
    final blob = await theirs.save();
    server.groups[id]!
      ..blob = blob
      ..version = 3
      ..timestamp = DateTime.now().millisecondsSinceEpoch + 5000
      ..checksum = 'c3';

    await expectLater(
      controller.saveGroup(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupConflict)),
    );
    expect(controller.entries.map((e) => e.title),
        ['From another device', 'GitHub'],
        reason: 'the newest version wins, local changes are discarded');
  });

  test('removeMember revokes and rotates the key', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    await controller.addMember('bob@x.com');
    expect(controller.activeGroup!.members.map((m) => m.email),
        contains('bob@x.com'));
    final before = (await controller.storedCode(id))!;
    final oldBlob = server.groups[id]!.blob!;

    final fresh = await controller.removeMember(2);

    expect(server.groups[id]!.roles.containsKey(2), isFalse);
    expect(server.groups[id]!.keyVersion, 2);
    expect(fresh.keyVersion, 2);
    expect(fresh.key, isNot(before.key));
    expect((await controller.storedCode(id))!.key, fresh.key);

    // The pushed blob is re-encrypted: the revoked key no longer opens it.
    await expectLater(
      VaultFile.open(server.groups[id]!.blob!, before.vaultPassword),
      throwsA(isA<WrongPasswordException>()),
    );
    expect(oldBlob, isNot(server.groups[id]!.blob));
    // ... and the new key does.
    final reopened = await VaultFile.open(server.groups[id]!.blob!, fresh.vaultPassword);
    expect(reopened.name, 'Family');
  });

  test('leave forgets the local key', () async {
    final id = await controller.createGroup('Family');
    await controller.leave(id);
    expect(store.values.containsKey('group.$id.key'), isFalse);
    expect(controller.groups, isEmpty);
    expect(server.groups, isEmpty, reason: 'last member leaving drops the group');
  });

  test('onGroupsSynced reports the current group names (prune hook)', () async {
    // Le coffre personnel s'en sert pour purger les tags `partagé:` orphelins
    // (groupe supprimé ou quitté) : le rappel doit refléter la liste serveur
    // après création, rechargement ET départ.
    final synced = <Set<String>>[];
    final c = GroupController(
      clientFactory: () => GroupClient('https://sync.example',
          token: 'tok', httpClient: server.client),
      selfEmail: () => server.selfEmail,
      store: store,
      config: fastConfig,
      onGroupsSynced: (names) async => synced.add(names),
    );
    addTearDown(c.dispose);

    final id = await c.createGroup('Family');
    expect(synced.last, {'Family'});

    await c.refresh();
    expect(synced.last, {'Family'});

    await c.leave(id);
    expect(synced.last, isEmpty, reason: 'leaving must prune the tag');
  });

  test('a 401 drops the cached client and reports notConnected', () async {
    await controller.refresh();
    server.unauthorized = true;
    await expectLater(
      controller.refresh(),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind', FailureKind.groupNotConnected)),
    );
    // Back online with a fresh client (the cached one was discarded).
    server.unauthorized = false;
    await controller.refresh();
    expect(controller.groups, isEmpty);
  });

  test('lock closes group vault and wipes session keys from RAM', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    expect(controller.isGroupOpen, isTrue);

    controller.lock();

    expect(controller.isGroupOpen, isFalse);
    expect(controller.activeGroup, isNull);
    expect(controller.entries, isEmpty);
  });

  test('clear closes vault, purges groups, and wipes cached client/keys', () async {
    final id = await controller.createGroup('Family');
    await controller.open(id);
    expect(controller.groups, hasLength(1));

    await controller.clear();

    expect(controller.isGroupOpen, isFalse);
    expect(controller.groups, isEmpty);
    expect(controller.activeGroup, isNull);
    // La clé de groupe ne doit pas survivre au départ du compte (le blob de
    // cache est effacé en même temps : sans la clé, il serait opaque).
    expect(store.values.containsKey('group.$id.key'), isFalse);
  });

  // -------------------------------------------------------------------
  // Sceaux de clé : un seul QR pour tous les appareils du compte
  // -------------------------------------------------------------------

  /// Clé KDF factice du coffre personnel : identique sur les deux appareils
  /// du compte (même coffre, même mot de passe maître), inconnue du serveur.
  Uint8List vaultKey(int seed) =>
      Uint8List.fromList(List.generate(32, (i) => (i * 7 + seed) % 256));

  /// Un appareil du compte : son propre keystore (vide par défaut) et la clé
  /// de scellement ([key] `null` = coffre personnel verrouillé).
  GroupController device({MemorySecretStore? store, Uint8List? key}) =>
      GroupController(
        clientFactory: () => GroupClient('https://sync.example',
            token: 'tok', httpClient: server.client),
        selfEmail: () => server.selfEmail,
        store: store ?? MemorySecretStore(),
        config: fastConfig,
        vaultKey: key == null ? null : () => key,
      );

  test('creating a group seals K_g for the account\'s other devices', () async {
    final key = vaultKey(1);
    final first = device(store: store, key: key);
    final id = await first.createGroup('Family');

    // Un sceau par membre, opaque pour le serveur : taille fixe, et le code
    // de partage n'y apparaît en clair (ni en base32, ni en hexadécimal).
    final sealed = server.groups[id]!.seals.values.single;
    expect(sealed.keyVersion, 1);
    expect(sealed.sealedKey, hasLength(GroupKeySeal.blobLength));
    final code = GroupKeyCode.decode(store.values['group.$id.key']!);
    expect(base64.encode(sealed.sealedKey), isNot(contains(code.encode())));
    expect(base64.encode(sealed.sealedKey),
        isNot(contains(code.vaultPassword.substring(0, 16))));
    // … mais l'appareil qui a la clé du coffre le relit.
    expect(GroupKeySeal.unseal(sealed.sealedKey, key), code);
  });

  test('a second device opens the group without scanning the QR', () async {
    final key = vaultKey(2);
    final first = device(store: store, key: key);
    final id = await first.createGroup('Family');
    await first.open(id);
    await first.shareEntry(await _personalEntry());

    // Second appareil du même compte : keystore vide, aucun QR scanné.
    final secondStore = MemorySecretStore();
    final second = device(store: secondStore, key: key);
    await second.refresh();
    await second.open(id);

    expect(second.isGroupOpen, isTrue);
    expect(second.entries.map((e) => e.title), ['GitHub']);
    // La clé retrouvée est persistée localement : les ouvertures suivantes
    // n'ont plus besoin du serveur.
    expect(GroupKeyCode.decode(secondStore.values['group.$id.key']!),
        GroupKeyCode.decode(store.values['group.$id.key']!));
    expect(server.keyPulls, greaterThan(0));
  });

  test('a locked personal vault still needs the QR', () async {
    final first = device(store: store, key: vaultKey(3));
    final id = await first.createGroup('Family');

    // Coffre personnel verrouillé (pas de clé de scellement) : rien à
    // desceller, l'appareil retombe sur le QR (keyMissing).
    final second = device();
    await second.refresh();
    await expectLater(
      second.open(id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind',
              FailureKind.groupKeyMissing)),
    );
    expect(second.isGroupOpen, isFalse);
  });

  test('another personal vault cannot unseal (different master password)',
      () async {
    final first = device(store: store, key: vaultKey(4));
    final id = await first.createGroup('Family');

    final second = device(key: vaultKey(5));
    await second.refresh();
    await expectLater(
      second.open(id),
      throwsA(isA<Failure>()
          .having((Failure e) => e.kind, 'kind',
              FailureKind.groupKeyMissing)),
    );
  });

  test('a rotation re-seals the new key and revives stale devices', () async {
    final key = vaultKey(6);
    final owner = device(store: store, key: key);
    final id = await owner.createGroup('Family');
    await owner.open(id);
    await owner.addMember('bob@x.com');

    // Un second appareil qui avait la clé v1 (QR scanné à l'adhésion).
    final secondStore = MemorySecretStore()
      ..values['group.$id.key'] = store.values['group.$id.key']!;
    final second = device(store: secondStore, key: key);

    // Révocation : la clé tourne, le serveur purge les sceaux périmés et la
    // rotation rescelle aussitôt la nouvelle.
    final fresh = await owner.removeMember(2);
    expect(server.groups[id]!.keyVersion, 2);
    expect(server.groups[id]!.seals.values.single.keyVersion, 2);

    // L'appareil en v1 adopte la nouvelle clé sans QR et ouvre le coffre
    // ré-encrypté.
    await second.refresh();
    await second.open(id);
    expect(second.isGroupOpen, isTrue);
    expect((await second.storedCode(id))!.keyVersion, 2);
    expect((await second.storedCode(id))!.key, fresh.key);
  });

  test('a seal is pushed once per session, and again after a lock', () async {
    final dev = device(store: store, key: vaultKey(7));
    final id = await dev.createGroup('Family');
    expect(server.keyPushes, 1);

    await dev.refresh();
    await dev.open(id);
    dev.closeGroup();
    await dev.open(id);
    await dev.refresh();
    expect(server.keyPushes, 1, reason: 'même groupe, même version de clé');

    // Un verrouillage perd la clé de scellement : au déverrouillage suivant,
    // le sceau est redéposé (c'est ce qui le rafraîchit après un changement
    // de mot de passe maître).
    dev.lock();
    await dev.refresh();
    expect(server.keyPushes, 2);
  });
}

/// A personal vault entry used as the source of a share.
Future<Entry> _personalEntry() async {
  final vault = await VaultFile.create('master-password', config: fastConfig);
  return vault.rootGroup.createEntry()
    ..title = 'GitHub'
    ..username = 'team'
    ..password = 'hunter2'
    ..url = 'https://github.com'
    ..otpAuth = 'otpauth://totp/GitHub:team?secret=JBSWY3DPEHPK3PXP&issuer=GitHub'
    ..setCustomField('recovery', 'abc-123')
    ..isFavorite = true;
}

/// Same server, but authenticated as an outsider (user id 99, not a member).
class _OutsiderServer {
  _OutsiderServer(this._inner);
  final FakeGroupServer _inner;

  late final http.Client client = MockClient((request) async {
    // Only the membership / detail route is hit by `join`.
    if (request.url.pathSegments.length >= 3) {
      final group = _inner.groups[int.parse(request.url.pathSegments[2])];
      if (group != null) {
        return http.Response(jsonEncode({'error': 'not a member'}), 403,
            headers: {'content-type': 'application/json'});
      }
      return http.Response(jsonEncode({'error': 'group not found'}), 404,
          headers: {'content-type': 'application/json'});
    }
    return http.Response('[]', 200, headers: {'content-type': 'application/json'});
  });
}
