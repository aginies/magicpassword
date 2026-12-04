import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Politique d'entrée : longueur minimale des mots de passe **créés** (S6) et
/// assainissement des lignes d'audit (S10).
void main() {
  final h = Harness();
  // Le journal d'audit est lu par les tests de S10.
  final List<String> lines = h.auditLines;

  setUp(() {
    lines.clear();
    h.start();
  });
  tearDown(h.close);

  group('longueur minimale (S6)', () {
    test('inscription: moins de 8 caractères → 400', () async {
      final response = await h.registerResponse('a@b.com', 'secret1');
      expect(response.statusCode, 400);
      expect(jsonDecode(await response.readAsString()),
          {'error': 'password must be at least 8 characters'});
      expect(h.db.userByEmail('a@b.com'), isNull);
    });

    test('inscription: 8 caractères → 200', () async {
      expect((await h.registerResponse('a@b.com', 'secret12')).statusCode, 200);
    });

    test('changement de mot de passe: nouveau trop court → 400', () async {
      final token = await h.register('a@b.com');
      final response = await h.call('POST', 'api/password', token: token, body: {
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
      h.db.createUser('legacy@x.com', auth.hashPassword('abc', salt), salt,
          DateTime.now().millisecondsSinceEpoch);

      final response = await h.call('POST', 'api/login',
          body: {'email': 'legacy@x.com', 'password': 'abc'});
      expect(response.statusCode, 200,
          reason: 'la règle ne doit pas verrouiller les comptes existants');
    });

    test('login: un mot de passe court reste un 401 générique', () async {
      final response = await h.call('POST', 'api/login',
          body: {'email': 'inconnu@x.com', 'password': 'abc'});
      expect(response.statusCode, 401,
          reason: 'un 400 sur la longueur dirait qu\'aucun compte ne l\'utilise');
    });
  });

  group('journal d\'audit (S10)', () {
    test('un nom de groupe ne peut pas fabriquer de ligne d\'audit', () async {
      final token = await h.register('a@b.com');
      final name = 'x\n2026-01-01T00:00:00.000 REGISTER victim@x.com ok';
      final response =
          await h.call('POST', 'api/groups', token: token, body: {'name': name});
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
      await h.registerResponse('a\rb@x.com', 'secret123');
      expect(lines.any((l) => l.contains('\r')), isFalse, reason: '$lines');
    });

    test('les séparateurs de ligne Unicode sont filtrés aussi', () async {
      final token = await h.register('a@b.com');
      await h.call('POST', 'api/groups',
          token: token, body: {'name': 'x\u2028REGISTER victim@x.com ok'});
      expect(lines.any((l) => l.contains('\u2028')), isFalse, reason: '$lines');
    });
  });
}
