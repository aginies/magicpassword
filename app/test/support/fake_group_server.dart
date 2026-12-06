import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magicpassword/sync/sync_credentials.dart';

/// Un groupe stocké par [FakeGroupServer] (les champs sont modifiables : un
/// test peut simuler un push concurrent ou une révocation).
class FakeGroup {
  FakeGroup(this.id, this.name);

  final int id;
  String name;
  int keyVersion = 1;

  /// `userId` → rôle (`owner` / `member`).
  final Map<int, String> roles = {};

  /// Sceaux de `K_g` déposés par membre (`userId` → blob opaque + version),
  /// comme la table `group_member_keys` du serveur réel : ils permettent aux
  /// autres appareils d'un compte de retrouver la clé sans QR.
  final Map<int, ({int keyVersion, Uint8List sealedKey})> seals = {};

  Uint8List? blob;
  int version = 0;
  int timestamp = 0;
  String checksum = '';
}

/// Serveur de groupes en mémoire pour les tests : implémente les sept routes
/// `api/groups…` de `server/lib/src/server.dart` (rôles owner/member,
/// `key_version` qui tourne à la révocation, « le dernier push reçu gagne »
/// avec timestamp assigné par le serveur).
///
/// Assez fidèle pour que le client ([GroupClient]) et le contrôleur
/// ([GroupController]) soient exercés sans socket ni base de données.
class FakeGroupServer {
  FakeGroupServer({this.selfUserId = 1, this.selfEmail = 'me@x.com'});

  /// Compte authentifié (celui du client de test).
  final int selfUserId;
  final String selfEmail;

  /// Groupes par id.
  final Map<int, FakeGroup> groups = {};

  /// e-mail → id utilisateur (comptes connus du serveur).
  final Map<String, int> users = {
    'me@x.com': 1,
    'bob@x.com': 2,
    'carol@x.com': 3,
  };

  int _nextId = 1;

  /// Simule une session expirée (`401` sur toutes les routes).
  bool unauthorized = false;

  /// Nombre de `GET …/vault` (enveloppe complète) servis — les tests de
  /// synchro vérifient qu'un tick sans changement n'en fait pas monter le
  /// compteur (`…/vault/meta` a le sien).
  int vaultPulls = 0;

  /// Nombre de `GET …/vault/meta` servis.
  int vaultMetas = 0;

  /// Nombre de `GET …/key` et de `PUT …/key` servis (sceaux de clé) : les
  /// tests vérifient qu'une session ne redépose pas le même sceau en boucle.
  int keyPulls = 0;
  int keyPushes = 0;

  late final http.Client client = MockClient(_handle);

  /// Ajoute un groupe détenu par [ownerEmail] et le renvoie.
  FakeGroup addGroup(String name, {String ownerEmail = 'me@x.com'}) {
    final group = FakeGroup(_nextId++, name);
    group.roles[users[ownerEmail]!] = 'owner';
    groups[group.id] = group;
    return group;
  }

  String emailOf(int userId) =>
      users.entries.firstWhere((e) => e.value == userId).key;

  http.Response _json(Object body, [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          headers: {'content-type': 'application/json'});

  Future<http.Response> _handle(http.Request request) async {
    if (unauthorized ||
        request.headers['authorization'] != 'Bearer tok') {
      return _json({'error': 'unauthorized'}, 401);
    }
    final segs = request.url.pathSegments;
    final body = request.body.isEmpty
        ? const <String, dynamic>{}
        : jsonDecode(request.body) as Map<String, dynamic>;

    if (segs.length == 2 && segs[1] == 'groups') {
      if (request.method == 'GET') {
        return _json([
          for (final g in groups.values
              .where((g) => g.roles.containsKey(selfUserId)))
            {
              'id': g.id,
              'name': g.name,
              'key_version': g.keyVersion,
              'role': g.roles[selfUserId],
            },
        ]);
      }
      final group = addGroup(body['name'] as String);
      return _json({'id': group.id}, 201);
    }
    if (segs.length < 3) return _json({'error': 'not found'}, 404);
    final group = groups[int.parse(segs[2])];
    if (group == null) return _json({'error': 'group not found'}, 404);
    final role = group.roles[selfUserId];
    if (role == null) return _json({'error': 'not a member'}, 403);

    if (segs.length == 3 && request.method == 'GET') {
      return _json({
        'id': group.id,
        'name': group.name,
        'key_version': group.keyVersion,
        'role': role,
        'members': [
          for (final e in group.roles.entries)
            {
              'user_id': e.key,
              'email': emailOf(e.key),
              'role': e.value,
            },
        ],
      });
    }
    if (segs.length == 4 && segs[3] == 'key') {
      if (request.method == 'GET') {
        keyPulls++;
        final seal = group.seals[selfUserId];
        // Même règle que le serveur réel : un sceau d'une version de clé
        // périmée n'est pas servi (il ne déchiffrerait plus le blob).
        if (seal == null || seal.keyVersion != group.keyVersion) {
          return _json({'error': 'no sealed key'}, 404);
        }
        return _json({
          'key_version': seal.keyVersion,
          'sealed_key': base64.encode(seal.sealedKey),
        });
      }
      if (request.method == 'PUT') {
        final version = body['key_version'] as int?;
        final sealedB64 = body['sealed_key'] as String?;
        if (version == null || sealedB64 == null) {
          return _json({'error': 'key_version, sealed_key required'}, 400);
        }
        if (version != group.keyVersion) {
          return _json({'error': 'stale key version'}, 409);
        }
        keyPushes++;
        group.seals[selfUserId] = (
          keyVersion: version,
          sealedKey: base64.decode(sealedB64),
        );
        return _json({'stored': true, 'key_version': version});
      }
      return _json({'error': 'method not allowed'}, 405);
    }
    if (segs.length == 5 && segs[3] == 'vault' && segs[4] == 'meta') {
      vaultMetas++;
      final blob = group.blob;
      if (blob == null) return _json({'error': 'no vault'}, 404);
      return _json({
        'version': group.version,
        'timestamp': group.timestamp,
        'checksum': group.checksum,
        'size': blob.length,
      });
    }
    if (segs.length == 4 && segs[3] == 'vault') {
      if (request.method == 'GET') {
        vaultPulls++;
        final blob = group.blob;
        if (blob == null) return _json({'error': 'no vault'}, 404);
        return _json({
          'blob': base64.encode(blob),
          'version': group.version,
          'timestamp': group.timestamp,
          'checksum': group.checksum,
        });
      }
      // Même règle que le serveur réel : le timestamp client est ignoré, le
      // serveur assigne le sien (monotone). Le push est toujours accepté.
      final now = DateTime.now().millisecondsSinceEpoch;
      final storedTs = group.blob != null ? group.timestamp : 0;
      group.timestamp = now > storedTs ? now : storedTs + 1;
      group.blob = base64.decode(body['blob'] as String);
      group.version = body['version'] as int;
      group.checksum = body['checksum'] as String;
      return _json({
        'stored': true,
        'version': group.version,
        'timestamp': group.timestamp,
        'checksum': group.checksum,
      });
    }
    if (segs.length == 4 && segs[3] == 'members' && request.method == 'POST') {
      if (role != 'owner') return _json({'error': 'not owner'}, 403);
      final email = body['email'] as String;
      final id = users[email];
      if (id == null) return _json({'error': 'unknown user'}, 404);
      group.roles.putIfAbsent(id, () => 'member');
      return http.Response('', 204);
    }
    if (segs.length == 5 && segs[3] == 'members' && request.method == 'DELETE') {
      final target = int.parse(segs[4]);
      if (target != selfUserId && role != 'owner') {
        return _json({'error': 'not owner'}, 403);
      }
      if (group.roles.remove(target) == null) {
        return _json({'error': 'not a member'}, 404);
      }
      group.keyVersion++;
      // Rotation : tous les sceaux décrivent l'ancienne `K_g`, le serveur les
      // purge (cf. `Db.removeGroupMember`).
      group.seals.clear();
      if (group.roles.isEmpty) groups.remove(group.id);
      return http.Response('', 204);
    }
    return _json({'error': 'not found'}, 404);
  }
}

/// [SecretStore] en mémoire (pas de `flutter_secure_storage` en test).
class MemorySecretStore implements SecretStore {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}
