import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:magicpassword/sync/group_client.dart';
import 'package:magicpassword/sync/sync_client.dart';

/// Wire-level tests of [GroupClient]: the seven `api/groups…` routes, the
/// request bodies the server expects, and the mapping HTTP → exceptions
/// (shared with the sync client).
void main() {
  final requests = <http.Request>[];

  GroupClient clientReturning(
    Object body, {
    int status = 200,
  }) {
    requests.clear();
    return GroupClient(
      'https://sync.example',
      token: 'tok-1',
      httpClient: MockClient((request) async {
        requests.add(request);
        return http.Response(
          body is String ? body : jsonEncode(body),
          status,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
  }

  test('list sends the bearer token and parses the groups', () async {
    final client = clientReturning([
      {'id': 3, 'name': 'Family', 'key_version': 2, 'role': 'owner'},
      {'id': 4, 'name': 'Work', 'key_version': 1, 'role': 'member'},
    ]);

    final groups = await client.list();

    expect(groups, hasLength(2));
    expect(groups.first.id, 3);
    expect(groups.first.name, 'Family');
    expect(groups.first.keyVersion, 2);
    expect(groups.first.isOwner, isTrue);
    expect(groups.last.isOwner, isFalse);
    expect(requests.single.method, 'GET');
    expect(requests.single.url.toString(), 'https://sync.example/api/groups');
    expect(requests.single.headers['authorization'], 'Bearer tok-1');
  });

  test('create posts the name and returns the id', () async {
    final client = clientReturning({'id': 7}, status: 201);
    expect(await client.create('Family'), 7);
    expect(requests.single.method, 'POST');
    expect(jsonDecode(requests.single.body), {'name': 'Family'});
  });

  test('detail parses the members', () async {
    final client = clientReturning({
      'id': 3,
      'name': 'Family',
      'key_version': 4,
      'role': 'member',
      'members': [
        {'user_id': 1, 'email': 'alice@x.com', 'role': 'owner'},
        {'user_id': 2, 'email': 'bob@x.com', 'role': 'member'},
      ],
    });

    final detail = await client.detail(3);
    expect(detail.keyVersion, 4);
    expect(detail.role, 'member');
    expect(detail.members.map((m) => m.email), ['alice@x.com', 'bob@x.com']);
    expect(detail.members.first.isOwner, isTrue);
  });

  test('addMember and removeMember hit the right routes', () async {
    var client = clientReturning('', status: 204);
    await client.addMember(3, 'bob@x.com');
    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '/api/groups/3/members');
    expect(jsonDecode(requests.single.body), {'email': 'bob@x.com'});

    client = clientReturning('', status: 204);
    await client.removeMember(3, 2);
    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '/api/groups/3/members/2');
  });

  test('pullVault returns null when the group has no blob yet', () async {
    final client = clientReturning({'error': 'no vault'}, status: 404);
    expect(await client.pullVault(3), isNull);
  });

  test('pullVault parses the blob/version/timestamp/checksum', () async {
    final client = clientReturning({
      'blob': base64.encode([1, 2, 3]),
      'version': 5,
      'timestamp': 1700000000000,
      'checksum': 'abc',
    });
    final meta = await client.pullVault(3);
    expect(meta!.blob, [1, 2, 3]);
    expect(meta.version, 5);
    expect(meta.timestamp, 1700000000000);
    expect(meta.checksum, 'abc');
  });

  test('pullVaultMeta hits …/vault/meta and parses the state', () async {
    final client = clientReturning({
      'version': 5,
      'timestamp': 1700000000000,
      'checksum': 'abc',
      'size': 1234,
    });
    final meta = await client.pullVaultMeta(3);
    expect(requests.single.url.path, '/api/groups/3/vault/meta');
    expect(requests.single.method, 'GET');
    expect(meta!.version, 5);
    expect(meta.timestamp, 1700000000000);
    expect(meta.checksum, 'abc');
    expect(meta.size, 1234);

    final empty = clientReturning({'error': 'no vault'}, status: 404);
    expect(await empty.pullVaultMeta(3), isNull);
  });

  test('pushVault posts the blob, returns the server state, treats 409 as a conflict',
      () async {
    // Le serveur assigne son propre timestamp (horloge serveur, monotone) :
    // la réponse le renvoie et le client doit l'adopter comme base.
    var client = clientReturning({
      'stored': true,
      'version': 2,
      'timestamp': 1700000000001,
      'checksum': 'c',
    });
    final result = await client.pushVault(
      3,
      VaultMeta(
        blob: Uint8List.fromList([9]),
        version: 2,
        timestamp: 1700000000000,
        checksum: 'c',
      ),
    );
    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '/api/groups/3/vault');
    expect(jsonDecode(requests.single.body), {
      'blob': base64.encode([9]),
      'version': 2,
      'timestamp': 1700000000000,
      'checksum': 'c',
    });
    expect(result.version, 2);
    expect(result.timestamp, 1700000000001,
        reason: 'server-assigned, not the client\'s');
    expect(result.checksum, 'c');

    client = clientReturning({
      'stored': false,
      'blob': base64.encode([7]),
      'version': 9,
      'timestamp': 1800000000000,
      'checksum': 'srv',
    }, status: 409);
    await expectLater(
      client.pushVault(
        3,
        VaultMeta(
          blob: Uint8List.fromList([8]),
          version: 1,
          timestamp: 1,
          checksum: 'x',
        ),
      ),
      throwsA(isA<SyncConflictException>().having(
          (SyncConflictException e) => e.currentBlob, 'currentBlob', [7])),
    );
  });

  test('401 maps to SyncAuthException, 403/404 to SyncException', () async {
    await expectLater(
      clientReturning({'error': 'unauthorized'}, status: 401).list(),
      throwsA(isA<SyncAuthException>()),
    );
    // 403 = pas membre / pas propriétaire : ce n'est pas une session morte.
    await expectLater(
      clientReturning({'error': 'not a member of this group'}, status: 403)
          .detail(3),
      throwsA(isA<SyncException>()
          .having((SyncException e) => e.status, 'status', 403)),
    );
    await expectLater(
      clientReturning({'error': 'group not found'}, status: 404).detail(9),
      throwsA(isA<SyncException>().having((SyncException e) => e.status, 'status', 404)),
    );
  });

  test('a network failure becomes SyncNetworkException', () async {
    final client = GroupClient(
      'https://sync.example',
      token: 'tok',
      httpClient: MockClient((_) async => throw http.ClientException('boom')),
    );
    await expectLater(
      client.list(),
      throwsA(isA<SyncNetworkException>()),
    );
  });

  test('refuses a plain-http server (except localhost)', () {
    expect(
      () => GroupClient('http://sync.example', token: 't'),
      throwsA(isA<SyncException>()),
    );
    expect(GroupClient('http://localhost:8888', token: 't').serverUrl,
        'http://localhost:8888');
  });
}
