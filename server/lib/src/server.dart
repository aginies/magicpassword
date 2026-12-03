import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';

import 'auth.dart';
import 'db.dart';

/// Limiteur de débit (anti-brute-force et anti-déni de service).
class RateLimiter {
  RateLimiter({
    this.maxFailures = 5,
    this.maxRegistrations = 10,
    this.window = const Duration(minutes: 1),
  });

  final int maxFailures;
  final int maxRegistrations;
  final Duration window;

  final Map<String, List<int>> _failedAttempts = {};
  final Map<String, List<int>> _registrations = {};

  bool isFailureLimitExceeded(String key) {
    _prune(_failedAttempts);
    final now = DateTime.now().millisecondsSinceEpoch;
    final list = _failedAttempts[key];
    if (list == null) return false;
    list.removeWhere((ts) => now - ts > window.inMilliseconds);
    return list.length >= maxFailures;
  }

  void recordFailure(String key) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final list = _failedAttempts.putIfAbsent(key, () => []);
    list.add(now);
  }

  bool isRegistrationLimitExceeded(String ip) {
    _prune(_registrations);
    final now = DateTime.now().millisecondsSinceEpoch;
    final list = _registrations.putIfAbsent(ip, () => []);
    list.removeWhere((ts) => now - ts > window.inMilliseconds);
    if (list.length >= maxRegistrations) return true;
    list.add(now);
    return false;
  }

  void reset(String key) {
    _failedAttempts.remove(key);
  }

  void _prune(Map<String, List<int>> map) {
    if (map.length > 500) {
      final now = DateTime.now().millisecondsSinceEpoch;
      map.removeWhere((_, list) {
        list.removeWhere((ts) => now - ts > window.inMilliseconds);
        return list.isEmpty;
      });
    }
  }
}

/// Sémaphore asynchrone pour borner les calculs Argon2 concurrents (64 Mo par calcul).
class _AsyncSemaphore {
  _AsyncSemaphore(this.maxPermits);

  /// Longueur maximale de la file d'attente : au-delà, on répond 429 tout de
  /// suite plutôt que de laisser des requêtes attendre des minutes (chaque
  /// calcul Argon2 réserve 64 Mo).
  static const int maxQueue = 16;

  final int maxPermits;
  int _currentPermits = 0;
  final List<Completer<void>> _waiters = [];

  Future<T> run<T>(Future<T> Function() action) async {
    if (_currentPermits < maxPermits) {
      _currentPermits++;
    } else {
      if (_waiters.length >= maxQueue) {
        throw _ApiError('server busy, please retry later', 429);
      }
      final completer = Completer<void>();
      _waiters.add(completer);
      await completer.future;
    }
    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeAt(0).complete();
      } else {
        _currentPermits--;
      }
    }
  }
}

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
      String registrationToken = '',
      RateLimiter? rateLimiter,
      int maxConcurrentAuth = 4])
      : _auth = auth ?? Auth(),
        _sessionTtl = sessionTtl,
        _log = log ?? _stdoutLog,
        _registrationToken = registrationToken,
        _rateLimiter = rateLimiter ?? RateLimiter(),
        _authSemaphore = _AsyncSemaphore(maxConcurrentAuth);

  final Db _db;
  final Auth _auth;
  final Duration _sessionTtl;
  final void Function(String line) _log;

  /// Si non vide, `POST /api/register` exige `registrationToken` égal à cette
  /// valeur (comparaison constante en temps) : l'inscription n'est plus
  /// ouverte à n'importe qui. Vide par défaut = inscription ouverte.
  final String _registrationToken;
  final RateLimiter _rateLimiter;
  final _AsyncSemaphore _authSemaphore;

  static final Uint8List _dummySalt = Uint8List(16);

  static void _stdoutLog(String line) => stdout.writeln(line);

  /// Ligne d'audit horodatée : `<ISO-8601> <ACTION> <email> <détails>`.
  void _audit(String action, String email, [String detail = '']) {
    final ts = DateTime.now().toIso8601String();
    _log('$ts $action $email${detail.isEmpty ? '' : ' $detail'}');
  }

  /// Extrait l'IP cliente (pour le rate limiting).
  String _clientIp(Request request) {
    final xff = request.headers['x-forwarded-for'];
    if (xff != null && xff.isNotEmpty) {
      return xff.split(',').first.trim();
    }
    final connectionInfo = request.context['shelf.io.connection_info'];
    if (connectionInfo is HttpConnectionInfo) {
      return connectionInfo.remoteAddress.address;
    }
    return '127.0.0.1';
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
  static const Duration _maxClockSkew = Duration(minutes: 10);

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
    final ip = _clientIp(request);
    if (_rateLimiter.isRegistrationLimitExceeded(ip)) {
      _audit('REGISTER', ip, '429 registration rate limit exceeded');
      throw _ApiError('too many registration attempts, please retry later', 429);
    }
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
    final hash = await _authSemaphore.run(() async => _auth.hashPassword(password, salt));
    final userId = _db.createUser(email, hash, salt, now);
    final token = _auth.randomToken();
    _db.createSession(token, userId, now, now + _sessionTtl.inMilliseconds);
    _audit('REGISTER', email, 'ok');
    return _json({'token': token});
  }

  Future<Response> _login(Request request) async {
    final ip = _clientIp(request);
    if (_rateLimiter.isFailureLimitExceeded(ip)) {
      _audit('LOGIN', ip, '429 rate limit exceeded');
      throw _ApiError('too many attempts, please retry later', 429);
    }
    final body = await _body(request);
    final email = (body['email'] as String?)?.trim().toLowerCase();
    final password = body['password'] as String?;
    if (email == null || password == null) {
      throw _ApiError('email and password required', 400);
    }
    _checkCredentialsLength(email, password);
    if (_rateLimiter.isFailureLimitExceeded(email)) {
      _audit('LOGIN', email, '429 rate limit exceeded');
      throw _ApiError('too many attempts, please retry later', 429);
    }
    final user = _db.userByEmail(email);
    final (valid, needsUpgrade) = await _authSemaphore.run(() async {
      if (user != null) {
        return _auth.verifyPasswordWithUpgradeCheck(password, user.$3, user.$2);
      } else {
        _auth.hashPassword(password, _dummySalt);
        return (false, false);
      }
    });
    if (!valid) {
      _rateLimiter.recordFailure(ip);
      _rateLimiter.recordFailure(email);
      _audit('LOGIN', email, '401 invalid credentials');
      throw _ApiError('invalid credentials', 401);
    }
    _rateLimiter.reset(email);
    if (needsUpgrade) {
      final newSalt = _auth.randomSalt();
      final newHash = await _authSemaphore.run(() async => _auth.hashPassword(password, newSalt));
      _db.updateUserPassword(user!.$1, newHash, newSalt);
      _audit('LOGIN', email, 'upgraded password hash to Argon2id');
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final token = _auth.randomToken();
    _db.createSession(token, user!.$1, now, now + _sessionTtl.inMilliseconds);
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
    if (timestamp < 0 || timestamp > now + _maxClockSkew.inMilliseconds) {
      throw _ApiError('invalid timestamp or too far in the future', 400);
    }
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
    final ip = _clientIp(request);
    final email = _emailOf(userId);
    if (_rateLimiter.isFailureLimitExceeded(ip) || _rateLimiter.isFailureLimitExceeded(email)) {
      _audit('PASSWORD_CHANGE', email, '429 rate limit exceeded');
      throw _ApiError('too many attempts, please retry later', 429);
    }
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
    final bool valid = await _authSemaphore.run(() async {
      if (user == null) return false;
      return _auth.verifyPassword(current, user.$3, user.$2);
    });
    if (!valid) {
      _rateLimiter.recordFailure(ip);
      _rateLimiter.recordFailure(email);
      _audit('PASSWORD_CHANGE', email, '401 invalid current password');
      throw _ApiError('invalid current password', 401);
    }
    _rateLimiter.reset(email);
    final salt = _auth.randomSalt();
    final hash = await _authSemaphore.run(() async => _auth.hashPassword(next, salt));
    _db.updateUserPassword(userId, hash, salt);
    // Déconnecte les autres appareils (la session courante est préservée).
    final header = request.headers['authorization']!;
    final token = header.substring('Bearer '.length);
    _db.deleteSessionsExcept(userId, token);
    _audit('PASSWORD_CHANGE', email, 'ok');
    return _json({'changed': true});
  }
}

class _ApiError implements Exception {
  _ApiError(this.message, this.status);
  final String message;
  final int status;
}
