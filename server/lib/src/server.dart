import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';

import 'auth.dart';
import 'db.dart';

/// Serveur REST de synchronisation (E2E : ne stocke que le coffre chiffré).
///
/// Endpoints :
/// - `POST /api/register`  `{email, password}` → `{token}`
///   (si [registrationToken] est configuré, `registrationToken` est exigé)
/// - `POST /api/login`     `{email, password}` → `{token}`
/// - `GET  /api/vault`     (auth) → `{blob, version, timestamp, checksum}` ou 404
/// - `PUT  /api/vault`     (auth) `{blob, version, timestamp, checksum}`
///   → `{stored: true, ...}` ou 409 + le coffre courant (plus récent)
/// - `POST /api/password`  (auth) `{currentPassword, newPassword}` → `{changed: true}`
///   ou 401 (mot de passe courant erroné) ; déconnecte les autres sessions
/// - `DELETE /api/account` (auth) → 204
///
/// Le blob est le coffre déjà encapsulé PQC côté client ; le serveur ne voit
/// que du chiffré. En production le canal est TLS.
///
/// Limites anti-abus : tailles de body (50 Mo), longueurs de champs
/// (email/mot de passe/checksum), sessions plafonnées par utilisateur
/// (voir [Db.maxSessionsPerUser]), jeton d'inscription optionnel.
///
/// ## Journal d'audit (debug sync)
///
/// Chaque opération (register / login / pull / push / delete) écrit une ligne
/// horodatée sur stdout : **qui** (email), **quoi** (version, taille, résultat),
/// **quand**. Aucun secret n'y figure (ni mot de passe, ni jeton, ni blob).
/// Passer [log] (4e paramètre) pour rediriger ou capturer (tests).
class SyncServer {
  SyncServer(this._db,
      [Auth? auth,
      Duration sessionTtl = const Duration(hours: 24),
      void Function(String line)? log,
      String registrationToken = ''])
      : _auth = auth ?? Auth(),
        _sessionTtl = sessionTtl,
        _log = log ?? _stdoutLog,
        _registrationToken = registrationToken;

  final Db _db;
  final Auth _auth;
  final Duration _sessionTtl;
  final void Function(String line) _log;

  /// Si non vide, `POST /api/register` exige `registrationToken` égal à cette
  /// valeur (comparaison constante en temps) : l'inscription n'est plus
  /// ouverte à n'importe qui. Vide par défaut = inscription ouverte.
  final String _registrationToken;

  static void _stdoutLog(String line) => stdout.writeln(line);

  /// Ligne d'audit horodatée : `<ISO-8601> <ACTION> <email> <détails>`.
  void _audit(String action, String email, [String detail = '']) {
    final ts = DateTime.now().toIso8601String();
    _log('$ts $action $email${detail.isEmpty ? '' : ' $detail'}');
  }

  /// Email de l'utilisateur authentifié (pour l'audit), `'?'` si inconnu.
  String _emailOf(int userId) => _db.emailForUserId(userId) ?? '?';

  /// Plafond de taille du body (50 Mo). Le blob du coffre est chiffré et de
  /// taille raisonnable ; au-delà, on refuse (413) pour éviter un déni de
  /// service par upload massif (`readAsString` seul n'a aucune limite).
  static const int _maxBodyBytes = 50 * 1024 * 1024;

  /// Longueurs maximales des champs stockés en base (anti-déni de service :
  /// pas de lignes de plusieurs Mo dans SQLite).
  static const int _maxEmailLength = 254; // RFC 5321 : longueur max d'une adresse
  static const int _maxPasswordLength = 256;
  static const int _maxChecksumLength = 128; // le client envoie un SHA-256 hex (64)

  /// Refuse un email/mot de passe anormalement long (400).
  void _checkCredentialsLength(String email, String password) {
    if (email.length > _maxEmailLength || password.length > _maxPasswordLength) {
      throw _ApiError('email or password too long', 400);
    }
  }

  Handler get handler => _route;

  Future<Response> _route(Request request) async {
    final path = request.url.path;
    try {
      if (request.method == 'POST' && path == 'api/register') {
        return await _register(request);
      }
      if (request.method == 'POST' && path == 'api/login') {
        return await _login(request);
      }
      if (request.method == 'GET' && path == 'api/vault') {
        return await _getVault(request);
      }
      if (request.method == 'PUT' && path == 'api/vault') {
        return await _putVault(request);
      }
      if (request.method == 'POST' && path == 'api/password') {
        return await _changePassword(request);
      }
      if (request.method == 'DELETE' && path == 'api/account') {
        return await _deleteAccount(request);
      }
      return _json({'error': 'not found'}, 404);
    } on _ApiError catch (e) {
      return _json({'error': e.message}, e.status);
    } catch (_) {
      return _json({'error': 'internal error'}, 500);
    }
  }

  // --- helpers -----------------------------------------------------------

  Future<Map<String, dynamic>> _body(Request request) async {
    // Lecture par morceaux avec compteur : on refuse au-delà de [_maxBodyBytes]
    // (413) au lieu d'accumuler un body arbitrairement grand en mémoire.
    final buffer = BytesBuilder();
    var total = 0;
    await for (final chunk in request.read()) {
      total += chunk.length;
      if (total > _maxBodyBytes) {
        throw _ApiError('payload too large', 413);
      }
      buffer.add(chunk);
    }
    final raw = utf8.decode(buffer.takeBytes());
    if (raw.trim().isEmpty) return {};
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw _ApiError('invalid json body', 400);
    }
    return decoded;
  }

  int? _userId(Request request) {
    final header = request.headers['authorization'];
    if (header == null || !header.startsWith('Bearer ')) return null;
    final token = header.substring('Bearer '.length);
    return _db.userIdForToken(token);
  }

  int _requireAuth(Request request) {
    final userId = _userId(request);
    if (userId == null) throw _ApiError('unauthorized', 401);
    // Suivi d'activité : alimente la purge des comptes orphelins.
    _db.touchUser(userId, DateTime.now().millisecondsSinceEpoch);
    return userId;
  }

  Response _json(Map<String, dynamic> body, [int status = 200]) => Response(
        status,
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );

  // --- handlers ----------------------------------------------------------

  Future<Response> _register(Request request) async {
    final body = await _body(request);
    final email = (body['email'] as String?)?.trim().toLowerCase();
    final password = body['password'] as String?;
    if (email == null || email.isEmpty || password == null || password.isEmpty) {
      throw _ApiError('email and password required', 400);
    }
    _checkCredentialsLength(email, password);
    // Jeton d'inscription (si configuré) : vérifié AVANT la recherche en base,
    // sinon un attaquant sans jeton pourrait deviner quels emails existent
    // (409 vs 403). Même message « manquant » et « erroné » : pas d'oracle.
    if (_registrationToken.isNotEmpty &&
        !_auth.checkRegistrationToken(
            (body['registrationToken'] as String?) ?? '', _registrationToken)) {
      _audit('REGISTER', email, '403 registration token');
      throw _ApiError('invalid registration token', 403);
    }
    if (_db.userByEmail(email) != null) {
      _audit('REGISTER', email, '409 email already registered');
      throw _ApiError('email already registered', 409);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final salt = _auth.randomSalt();
    final hash = _auth.hashPassword(password, salt);
    final userId = _db.createUser(email, hash, salt, now);
    final token = _auth.randomToken();
    _db.createSession(token, userId, now, now + _sessionTtl.inMilliseconds);
    _audit('REGISTER', email, 'ok');
    return _json({'token': token});
  }

  Future<Response> _login(Request request) async {
    final body = await _body(request);
    final email = (body['email'] as String?)?.trim().toLowerCase();
    final password = body['password'] as String?;
    if (email == null || password == null) {
      throw _ApiError('email and password required', 400);
    }
    _checkCredentialsLength(email, password);
    final user = _db.userByEmail(email);
    if (user == null || !_auth.verifyPassword(password, user.$3, user.$2)) {
      _audit('LOGIN', email, '401 invalid credentials');
      throw _ApiError('invalid credentials', 401);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final token = _auth.randomToken();
    _db.createSession(token, user.$1, now, now + _sessionTtl.inMilliseconds);
    _db.touchUser(user.$1, now);
    _audit('LOGIN', email, 'ok');
    return _json({'token': token});
  }

  Future<Response> _getVault(Request request) async {
    final userId = _requireAuth(request);
    final vault = _db.getVault(userId);
    if (vault == null) {
      _audit('PULL', _emailOf(userId), '404 no vault');
      return _json({'error': 'no vault'}, 404);
    }
    _audit(
      'PULL',
      _emailOf(userId),
      'v=${vault.$2} ts=${vault.$3} size=${vault.$1.lengthInBytes}B',
    );
    return _json({
      'blob': base64.encode(vault.$1),
      'version': vault.$2,
      'timestamp': vault.$3,
      'checksum': vault.$4,
    });
  }

  Future<Response> _putVault(Request request) async {
    final userId = _requireAuth(request);
    final body = await _body(request);
    final blobB64 = body['blob'] as String?;
    final version = body['version'] as int?;
    final timestamp = body['timestamp'] as int?;
    final checksum = body['checksum'] as String?;
    if (blobB64 == null || version == null || timestamp == null || checksum == null) {
      throw _ApiError('blob, version, timestamp, checksum required', 400);
    }
    if (checksum.length > _maxChecksumLength) {
      throw _ApiError('checksum too long', 400);
    }
    final Uint8List blob;
    try {
      blob = base64.decode(blobB64);
    } on FormatException {
      throw _ApiError('invalid base64 blob', 400);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final stored = _db.putVault(userId, blob, version, timestamp, checksum, now);
    if (!stored) {
      final current = _db.getVault(userId)!;
      _audit(
        'PUSH',
        _emailOf(userId),
        'v=$version ts=$timestamp REJECTED (server has v=${current.$2} '
        'ts=${current.$3})',
      );
      return _json(
        {
          'stored': false,
          'blob': base64.encode(current.$1),
          'version': current.$2,
          'timestamp': current.$3,
          'checksum': current.$4,
        },
        409,
      );
    }
    _audit(
      'PUSH',
      _emailOf(userId),
      'v=$version ts=$timestamp size=${blob.lengthInBytes}B stored',
    );
    return _json(
        {'stored': true, 'version': version, 'timestamp': timestamp, 'checksum': checksum});
  }

  Future<Response> _deleteAccount(Request request) async {
    final userId = _requireAuth(request);
    _audit('DELETE', _emailOf(userId), 'account + vault');
    _db.deleteUser(userId);
    return Response(204);
  }

  /// Change le mot de passe du compte. Exige l'authentification (Bearer) **et**
  /// le mot de passe courant : un jeton de session volé ne peut pas verrouiller
  /// l'utilisateur en changeant le mot de passe. Le sel est régénéré et le hash
  /// recalculé. Les autres sessions sont déconnectées (l'appareil à l'origine
  /// du changement reste connecté) : un changement de mot de passe signale
  /// souvent une suspicion de compromission.
  Future<Response> _changePassword(Request request) async {
    final userId = _requireAuth(request);
    final body = await _body(request);
    final current = body['currentPassword'] as String?;
    final next = body['newPassword'] as String?;
    if (current == null || next == null) {
      throw _ApiError('currentPassword and newPassword required', 400);
    }
    if (next.isEmpty) {
      throw _ApiError('newPassword required', 400);
    }
    if (next.length > _maxPasswordLength) {
      throw _ApiError('new password too long', 400);
    }
    final user = _db.userById(userId);
    if (user == null || !_auth.verifyPassword(current, user.$3, user.$2)) {
      _audit('PASSWORD_CHANGE', _emailOf(userId), '401 invalid current password');
      throw _ApiError('invalid current password', 401);
    }
    final salt = _auth.randomSalt();
    final hash = _auth.hashPassword(next, salt);
    _db.updateUserPassword(userId, hash, salt);
    // Déconnecte les autres appareils (la session courante est préservée).
    final header = request.headers['authorization']!;
    final token = header.substring('Bearer '.length);
    _db.deleteSessionsExcept(userId, token);
    _audit('PASSWORD_CHANGE', _emailOf(userId), 'ok');
    return _json({'changed': true});
  }
}

class _ApiError implements Exception {
  _ApiError(this.message, this.status);
  final String message;
  final int status;
}
