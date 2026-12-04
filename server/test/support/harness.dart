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
/// Les réglages inhabituels (durée de session, jeton d'inscription, limiteur de
/// débit) se passent au constructeur. Un test qui veut un *second* serveur avec
/// d'autres réglages sur la même base — un limiteur pour tester un 429, par
/// exemple — construit son `SyncServer` lui-même et appelle `server.handler`.
class Harness {
  Harness({
    this.sessionTtl = const Duration(hours: 24),
    this.registrationToken = '',
    this.rateLimiter,
  });

  /// Durée de vie des sessions émises. Une heure suffit aux tests de groupe et
  /// évite qu'une session expire en plein test ; 24 h est le réglage de
  /// production, donc celui par défaut.
  final Duration sessionTtl;

  /// Jeton exigé à l'inscription (inscription fermée). Vide : inscription
  /// ouverte, le réglage de production.
  final String registrationToken;

  /// Limiteur de débit, à la place de celui — plus permissif — du serveur.
  final RateLimiter? rateLimiter;

  Db? _db;
  SyncServer? _server;

  /// Lignes du journal d'audit, capturées plutôt qu'écrites sur stdout : les
  /// tests qui les inspectent les lisent ici, les autres les ignorent.
  final List<String> auditLines = [];

  /// Ouvre la base et construit le serveur. À appeler dans `setUp` : chaque
  /// test repart d'une base vide.
  void start() {
    _db = Db.open(':memory:');
    _server = SyncServer(
      _db!,
      null,
      sessionTtl,
      auditLines.add,
      registrationToken,
      rateLimiter,
    );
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