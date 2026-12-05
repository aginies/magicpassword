import 'dart:convert';
import 'dart:typed_data';

import 'package:magicpassword_server/server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// Garde-fous de robustesse : ce que le serveur ne doit pas faire sous charge.
///
/// Trois chemins étaient payés à chaque requête sans jamais varier : une
/// écriture SQLite pour dire « il était là », une lecture de body sans plafond
/// propre au blob, et une purge O(n) du limiteur de débit — c'est-à-dire
/// exactement sous la charge qu'un attaquant choisit.
void main() {
  final h = Harness();

  setUp(h.start);
  tearDown(h.close);

  group('suivi d\'activité', () {
    test('écrit last_access_at au plus une fois par heure', () async {
      await h.register('a@b.com', 'secret123');
      final id = h.db.userByEmail('a@b.com')!.$1;
      int lastAccess() => h.db.listUsers().firstWhere((u) => u.id == id).lastAccessAt;

      final now = DateTime.now().millisecondsSinceEpoch;
      h.db.setLastAccessAt(id, now);

      // Cinq minutes plus tard : la valeur reste telle quelle (pas d'écriture).
      h.db.touchUser(id, now + 5 * 60 * 1000);
      expect(lastAccess(), now);

      // Au-delà de la granularité : l'accès est enregistré.
      final later = now + Db.activityGranularityMs + 1000;
      h.db.touchUser(id, later);
      expect(lastAccess(), later);
    });

    test('un accès authentifié rafraîchit last_access_at', () async {
      final token = await h.register('a@b.com', 'secret123');
      final id = h.db.userByEmail('a@b.com')!.$1;
      final now = DateTime.now().millisecondsSinceEpoch;
      h.db.setLastAccessAt(id, now - Db.activityGranularityMs - 1000);

      await h.server.handler(Request(
        'GET',
        Uri.parse('http://localhost/api/vault/meta'),
        headers: {'authorization': 'Bearer $token'},
      ));

      final lastAccess =
          h.db.listUsers().firstWhere((u) => u.id == id).lastAccessAt;
      expect(lastAccess, greaterThan(now - Db.activityGranularityMs));
    });
  });

  group('plafonds de body', () {
    test('un Content-Length trop gros est refusé avant lecture (413)', () async {
      final token = await h.register('a@b.com', 'secret123');
      // Le corps réel est minuscule : seule l'annonce est énorme. Le serveur
      // doit refuser sans lire — c'est ce qui distingue un plafond d'un
      // compteur après accumulation.
      final request = Request(
        'PUT',
        Uri.parse('http://localhost/api/vault'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
          'content-length': '${30 * 1024 * 1024}',
        },
        body: Stream.value(utf8.encode('{}')),
      );
      final response = await h.server.handler(request);
      expect(response.statusCode, 413);
    });

    test('un endpoint de contrôle refuse un body au-delà de son plafond',
        () async {
      // Les endpoints de contrôle (compte, groupes, session) ont leur propre
      // plafond (64 Ko) : annoncé 24 Mio, `/api/password` doit refuser tôt
      // (413) au lieu de buffer le body générique de 50 Mo.
      final token = await h.register('a@b.com', 'secret123');
      final response = await h.server.handler(Request(
        'POST',
        Uri.parse('http://localhost/api/password'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
          'content-length': '${24 * 1024 * 1024}',
        },
        body: Stream.value(utf8.encode('{}')),
      ));
      expect(response.statusCode, 413);
    });

    test('les routes à payload minuscule refusent tôt (413)', () async {
      final token = await h.register('a@b.com', 'secret123');
      // Renommage de session : label ≤ 64 → plafond 4 Ko.
      final rename = await h.server.handler(Request(
        'PUT',
        Uri.parse('http://localhost/api/sessions/1'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
          'content-length': '${5 * 1024}',
        },
        body: Stream.value(utf8.encode('{}')),
      ));
      expect(rename.statusCode, 413);
      // Création de groupe : nom déjà plafonné → plafond 64 Ko.
      final group = await h.server.handler(Request(
        'POST',
        Uri.parse('http://localhost/api/groups'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
          'content-length': '${70 * 1024}',
        },
        body: Stream.value(utf8.encode('{}')),
      ));
      expect(group.statusCode, 413);
    });

    test('un petit body légitime passe les plafonds des petites routes',
        () async {
      // Le plafond ne doit pas être parasite : `{}` sur `/api/password` (body
      // de 2 octets) répond 400 (champ manquant), pas 413.
      final token = await h.register('a@b.com', 'secret123');
      final response = await h.server.handler(Request(
        'POST',
        Uri.parse('http://localhost/api/password'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
        },
        body: utf8.encode('{}'),
      ));
      expect(response.statusCode, 400);
    });

    test('un blob de coffre au-delà de 16 Mio est refusé (413)', () async {
      final token = await h.register('a@b.com', 'secret123');
      final tooBig = base64.encode(Uint8List(16 * 1024 * 1024 + 1));
      final response = await h.server.handler(Request(
        'PUT',
        Uri.parse('http://localhost/api/vault'),
        headers: {
          'content-type': 'application/json',
          'authorization': 'Bearer $token',
        },
        body: jsonEncode({
          'blob': tooBig,
          'version': 1,
          'checksum': 'a' * 64,
        }),
      ));
      expect(response.statusCode, 413);
      expect(jsonDecode(await response.readAsString())['error'],
          contains('too large'));
      // Rien n'a été stocké.
      expect(h.db.getVault(h.db.userByEmail('a@b.com')!.$1), isNull);
    });
  });

  group('proxy de confiance et X-Forwarded-For', () {
    // Rate limiting indexé par IP : si l'en-tête est cru sur parole, un client
    // choisit sa propre clé et contourne la limite à chaque requête.
    Future<int> registerXff(SyncServer s, String email, String xff) async {
      final response = await s.handler(Request(
        'POST',
        Uri.parse('http://localhost/api/register'),
        headers: {
          'content-type': 'application/json',
          'x-forwarded-for': xff,
        },
        body: jsonEncode({'email': email, 'password': 'secret123'}),
      ));
      await response.readAsString();
      return response.statusCode;
    }

    test('sans --trust-proxy, X-Forwarded-For ne change pas la clé', () async {
      final s = SyncServer(h.db, null, const Duration(hours: 24), null, '',
          RateLimiter(maxRegistrations: 2));

      expect(await registerXff(s, 'a@b.com', '1.1.1.1'), 200);
      expect(await registerXff(s, 'b@b.com', '2.2.2.2'), 200);
      // Troisième IP annoncée : si l'en-tête était cru, elle aurait son quota.
      expect(await registerXff(s, 'c@b.com', '3.3.3.3'), 429);
      expect(h.db.userByEmail('c@b.com'), isNull);
    });

    test('avec --trust-proxy, la dernière entrée de l\'en-tête est la clé',
        () async {
      final s = SyncServer(h.db, null, const Duration(hours: 24), null, '',
          RateLimiter(maxRegistrations: 2), 4, true);

      // Une entropie que le client contrôle en tête de liste ne doit pas
      // servir de clé : seuls les ajouts du proxy (en fin de liste) comptent.
      expect(await registerXff(s, 'a@b.com', 'client-fourbe, 10.0.0.1'), 200);
      expect(await registerXff(s, 'b@b.com', 'client-fourbe, 10.0.0.2'), 200);
      expect(await registerXff(s, 'c@b.com', 'client-fourbe, 10.0.0.3'), 200);
      // Le vrai client derrière la même IP, lui, retombe sur son quota.
      expect(await registerXff(s, 'd@b.com', 'autre, 10.0.0.1'), 200);
      expect(await registerXff(s, 'e@b.com', 'autre, 10.0.0.1'), 429);
    });
  });

  group('RateLimiter', () {
    test('la table est bornée : les clés les plus anciennes sont évincées',
        () async {
      final limiter = RateLimiter(maxRegistrations: 3);
      for (var i = 0; i < 3; i++) {
        expect(limiter.isRegistrationLimitExceeded('ip0'), isFalse);
      }
      expect(limiter.isRegistrationLimitExceeded('ip0'), isTrue);

      // Un attaquant qui tourne les adresses : la table ne doit pas croître
      // sans borne. La purge est amortie (une fois par seconde) : il faut donc
      // laisser passer l'intervalle pour qu'elle s'applique.
      for (var i = 1; i <= RateLimiter.maxKeys + 10; i++) {
        limiter.isRegistrationLimitExceeded('ip$i');
      }
      await Future<void>.delayed(RateLimiter.pruneInterval + const Duration(milliseconds: 50));

      // ip0 est la clé la plus ancienne : évincée, son quota repart de zéro.
      expect(limiter.isRegistrationLimitExceeded('ip0'), isFalse);
    });

    test('les tentatives hors fenêtre sont oubliées', () async {
      final limiter = RateLimiter(
        maxRegistrations: 2,
        window: const Duration(milliseconds: 50),
      );
      expect(limiter.isRegistrationLimitExceeded('ip'), isFalse);
      expect(limiter.isRegistrationLimitExceeded('ip'), isFalse);
      expect(limiter.isRegistrationLimitExceeded('ip'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(limiter.isRegistrationLimitExceeded('ip'), isFalse);
    });
  });
}
