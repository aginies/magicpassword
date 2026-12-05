import 'dart:convert';

import 'package:magicpassword_server/server.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart' show expect;

/// Un serveur de test : une base SQLite en mémoire, un [SyncServer] branché
/// dessus, et les helpers que chaque fichier de tests redéfinissait à
/// l'identique (`call`, `json`, `register`).
///
/// Le handler est appelé directement — pas de socket, pas de port : ces tests
/// portent sur le routage et les règles, pas sur le transport.
///
/// Seule [sessionTtl] se passe au constructeur : c'est le réglage que plus d'un
/// fichier modifie. Les autres (jeton d'inscription, limiteur de débit, proxy de
/// confiance) sont réservés aux **montages directs** : un test qui veut un
/// *second* serveur avec d'autres réglages sur la même base — un limiteur pour
/// tester un 429, par exemple — construit son `SyncServer` lui-même depuis
/// [db] et appelle `server.handler`. Le voir dans `hardening_test.dart`.
class Harness {
  Harness({this.sessionTtl = const Duration(hours: 24)});

  /// Durée de vie des sessions émises. Une heure suffit aux tests de groupe et
  /// évite qu'une session expire en plein test ; 24 h est le réglage de
  /// production, donc celui par défaut.
  final Duration sessionTtl;

  Db? _db;
  SyncServer? _server;

  /// Lignes du journal d'audit, capturées plutôt qu'écrites sur stdout : les
  /// tests qui les inspectent les lisent ici, les autres les ignorent.
  ///
  /// [start] le vide à chaque test, comme la base : un test qui compte des
  /// lignes ne dépend pas de ce qu'un test précédent a écrit.
  final List<String> auditLines = [];

  /// Ouvre la base et construit le serveur. À appeler dans `setUp` : chaque
  /// test repart d'une base vide — et d'un journal d'audit vide.
  ///
  /// [historyBytesQuota] surcharge le quota binaire d'historique par
  /// utilisateur (tests du plafond en octets).
  void start({int? historyBytesQuota}) {
    _db = Db.open(':memory:', historyBytesQuota: historyBytesQuota);
    auditLines.clear();
    _server = SyncServer(_db!, null, sessionTtl, auditLines.add);
  }

  Db get db => _db!;

  SyncServer get server => _server!;

  void close() => _db?.close();

  Future<Response> call(String method, String path,
      {Object? body, String? token}) async {
    return server.handler(Request(
      method,
      Uri.parse('http://localhost/$path'),
      headers: {
        'content-type': 'application/json',
        if (token != null) 'authorization': 'Bearer $token',
      },
      body: body == null ? null : jsonEncode(body),
    ));
  }

  Future<Map<String, dynamic>> json(Response r) async =>
      jsonDecode(await r.readAsString()) as Map<String, dynamic>;

  Future<List<dynamic>> jsonList(Response r) async =>
      jsonDecode(await r.readAsString()) as List<dynamic>;

  /// `POST /api/register`, sans vérifier le code de retour : les tests de
  /// validation (mot de passe trop court, champ manquant) en vivent.
  Future<Response> registerResponse(String email,
          [String password = 'secret123']) =>
      call('POST', 'api/register',
          body: {'email': email, 'password': password});

  Future<String> register(String email, [String password = 'secret123']) async {
    final response = await registerResponse(email, password);
    final body = await json(response);
    expect(response.statusCode, 200, reason: body.toString());
    return body['token'] as String;
  }
}