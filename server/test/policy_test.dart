import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Politique d'entrée : longueur minimale des mots de passe **créés** (S6) et
/// assainissement des lignes d'audit (S10).
void main() {
  late Db db;
  late List<String> lines;
  late SyncServer server;

  setUp(() {
    db = Db.open(':memory:');
    lines = [];
    server = SyncServer(db, Auth(), const Duration(hours: 24), lines.add);
  });

  tearDown(() => db.close());

  Future<Response> call(String method, String path,
      {String? token, Object? body}) async {
    return await server.handler(Request(
      method,
      Uri.parse('http://localhost/$path'),
      headers: {
        if (body != null) 'content-type': 'application/json',
        if (token != null) 'authorization': 'Bearer $token',
      },
      body: body == null ? null : jsonEncode(body),
    ));
  }

  Future<Response> registerRequest(String email, String password) =>
      call('POST', 'api/register', body: {'email': email, 'password': password});

  Future<String> register(String email, [String password = 'secret123']) async {
    final response = await registerRequest(email, password);
    expect(response.statusCode, 200);
    return (jsonDecode(await response.readAsString()) as Map<String, dynamic>)['token']
        as String;
  }

  group('longueur minimale (S6)', () {
    test('inscription: moins de 8 caractères → 400', () async {
      final response = await registerRequest('a@b.com', 'secret1');
      expect(response.statusCode, 400);
      expect(jsonDecode(await response.readAsString()),
          {'error': 'password must be at least 8 characters'});
      expect(db.userByEmail('a@b.com'), isNull);
    });

    test('inscription: 8 caractères → 200', () async {
      expect((await registerRequest('a@b.com', 'secret12')).statusCode, 200);
    });

    test('changement de mot de passe: nouveau trop court → 400', () async {
      final token = await register('a@b.com');
      final response = await call('POST', 'api/password', token: token, body: {
        'currentPassword': 'secret123',
        'newPassword': 'court',
      });
      expect(response.statusCode, 400);
    });

    test('login: un compte créé avant la règle reste utilisable', () async {
      // Aucune route ne permet de créer un mot de passe court : on insère le
      // compte directement, comme le ferait une version antérieure du serveur.
      final auth = Auth();
      final salt = auth.randomSalt();
      db.createUser('legacy@x.com', auth.hashPassword('abc', salt), salt,
          DateTime.now().millisecondsSinceEpoch);

      final response = await call('POST', 'api/login',
          body: {'email': 'legacy@x.com', 'password': 'abc'});
      expect(response.statusCode, 200,
          reason: 'la règle ne doit pas verrouiller les comptes existants');
    });

    test('login: un mot de passe court reste un 401 générique', () async {
      final response = await call('POST', 'api/login',
          body: {'email': 'inconnu@x.com', 'password': 'abc'});
      expect(response.statusCode, 401,
          reason: 'un 400 sur la longueur dirait qu\'aucun compte ne l\'utilise');
    });
  });

  group('journal d\'audit (S10)', () {
    test('un nom de groupe ne peut pas fabriquer de ligne d\'audit', () async {
      final token = await register('a@b.com');
      final name = 'x\n2026-01-01T00:00:00.000 REGISTER victim@x.com ok';
      final response =
          await call('POST', 'api/groups', token: token, body: {'name': name});
      expect(response.statusCode, 201);

      expect(lines, isNotEmpty);
      expect(lines.any((l) => l.contains('\n')),
          isFalse, reason: 'le \\n du nom doit être neutralisé :\n$lines');
      // La ligne existe bien, mais repliée sur une seule ligne.
      final created = lines.where((l) => l.contains('GROUP_CREATE')).toList();
      expect(created.length, 1);
      expect(created.single, contains('name="x_2026-01-01'));
    });

    test('un email avec retour chariot ne réécrit pas la ligne', () async {
      await registerRequest('a\rb@x.com', 'secret123');
      expect(lines.any((l) => l.contains('\r')), isFalse, reason: '$lines');
    });

    test('les séparateurs de ligne Unicode sont filtrés aussi', () async {
      final token = await register('a@b.com');
      await call('POST', 'api/groups',
          token: token, body: {'name': 'x\u2028REGISTER victim@x.com ok'});
      expect(lines.any((l) => l.contains('\u2028')), isFalse, reason: '$lines');
    });
  });
}
