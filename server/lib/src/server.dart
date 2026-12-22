import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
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

  /// Intervalle minimal entre deux purges : le nettoyage est O(nombre de clés),
  /// or ces méthodes sont appelées à chaque tentative de connexion — c'est-à-dire
  /// exactement sous la charge qu'un attaquant contrôle.
  static const Duration pruneInterval = Duration(seconds: 1);

  /// Nombre de clés au-delà duquel une purge est tentée (en dessous, la mémoire
  /// reste négligeable et le nettoyage ne sert à rien).
  static const int pruneThreshold = 500;

  /// Nombre maximal de clés suivies par table (borne dure mémoire : un
  /// attaquant qui tourne les adresses IP ferait sinon grandir la table sans
  /// fin — 100 000 clés ≈ quelques Mo).
  static const int maxKeys = 10000;

  final Map<String, List<int>> _failedAttempts = {};
  final Map<String, List<int>> _registrations = {};

  /// Date (ms) de la dernière purge, pour ne pas la refaire à chaque appel.
  int _lastPruneMs = 0;

  bool isFailureLimitExceeded(String key) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _maybePrune(now);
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
    final now = DateTime.now().millisecondsSinceEpoch;
    _maybePrune(now);
    final list = _registrations.putIfAbsent(ip, () => []);
    list.removeWhere((ts) => now - ts > window.inMilliseconds);
    if (list.length >= maxRegistrations) return true;
    list.add(now);
    return false;
  }

  void reset(String key) {
    _failedAttempts.remove(key);
  }

  /// Purge les deux tables, au plus une fois par [pruneInterval].
  ///
  /// Seules les entrées **expirées** (aucun horodatage dans la fenêtre
  /// courante) sont retirées ; quand la table dépasse [maxKeys] malgré cela, les
  /// clés les plus anciennes (ordre d'insertion de `LinkedHashMap`) sont
  /// évincées : on préfère oublier une adresse vue il y a longtemps que de
  /// laisser la mémoire croître sans borne.
  void _maybePrune(int nowMs) {
    if (nowMs - _lastPruneMs < pruneInterval.inMilliseconds) return;
    _lastPruneMs = nowMs;
    for (final map in [_failedAttempts, _registrations]) {
      if (map.length > pruneThreshold) {
        map.removeWhere((_, list) {
          list.removeWhere((ts) => nowMs - ts > window.inMilliseconds);
          return list.isEmpty;
        });
      }
      while (map.length > maxKeys) {
        map.remove(map.keys.first);
      }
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
/// - `GET  /api/vault/meta` (auth) → `{version, timestamp, checksum, size}` ou 404
///   (même état **sans le blob** : la synchro périodique ne télécharge
///   l'enveloppe que si le serveur est plus récent)
/// - `PUT  /api/vault`     (auth) `{blob, version[, timestamp], checksum}`
///   → `{stored: true, version, timestamp, checksum}`. Le `timestamp` du
///   client n'est plus utilisé : le serveur l'assigne lui-même (horloge
///   serveur, monotone) — l'horloge des appareils n'est pas fiable, et un
///   push « en retard » ne doit pas être rejeté (une suppression faite sur un
///   téléphone à l'horloge en retard serait perdue).
/// - `POST /api/vault/lock` (auth) → `{locked: true, expires_at}` : acquiert
///   (ou re-prend) le verrou de push ; **423** `{error, locked_by,
///   expires_at}` si un autre appareil le tient. Protocole d'écriture :
///   `lock → pull → push → unlock`. TTL 60 s ([SyncServer.vaultLockTtl]).
/// - `DELETE /api/vault/lock` (auth) → `{released: true}` : libère le verrou
///   de la session appelante (idempotent).
/// - `POST /api/password`  (auth) `{currentPassword, newPassword}` → `{changed: true}`
///   ou 401 (mot de passe courant erroné) ; déconnecte les autres sessions
/// - `DELETE /api/account` (auth) → 204
///
/// Historique du coffre (append-only, voir [Db.maxVaultHistoryPerUser]) :
/// - `GET /api/vault/history`            (auth) → `{entries: [{id, version,
///   timestamp, checksum, size}]}` (du plus récent au plus ancien, sans blob)
/// - `GET /api/vault/history/{id}`       (auth) → `{blob, version, timestamp,
///   checksum}` ou 404 (le `user_id` est vérifié : pas d'accès croisé)
/// - `PUT /api/vault/history/{id}/restore` (auth) → `{restored: true, version,
///   timestamp, checksum}` ou 404. Le serveur réassigne un timestamp monotone :
///   les autres appareils tirent la version restaurée au prochain sync.
///
/// Sessions (« Vos appareils ») :
/// - `GET /api/sessions`    (auth) → `{sessions: [{id, label, created_at,
///   expires_at, current}]}` (`current` = la session appelante)
/// - `PUT /api/sessions/{id}` (auth) → `{renamed: true, label}` : renommage
///   d'une session du compte appelant (404 sinon)
/// - `DELETE /api/sessions/{id}` (auth) → `{revoked: true}` ou 404 (révocation
///   limitée aux sessions du compte appelant)
/// - `POST /api/register` / `POST /api/login` acceptent un `deviceLabel`
///   facultatif (≤ 64 caractères) stocké avec la session.
///
/// Groupes de partage (un groupe = un coffre KDBX partagé, un blob, une clé
/// `K_g` transmise hors serveur par QR) :
/// - `GET    /api/groups`                    → `[{id,name,key_version,role}]`
/// - `POST   /api/groups`                  `{name}` → `{id}` (le créateur est `owner`)
/// - `GET    /api/groups/{id}`               → `{id,name,key_version,role,members}`
/// - `POST   /api/groups/{id}/members`     `{email}` → 204 (owner uniquement)
/// - `DELETE /api/groups/{id}/members/{uid}` → 204 + `key_version++`,
/// - `GET    /api/groups/{id}/vault`         → `{blob,version,timestamp,checksum}` ou 404
/// - `GET    /api/groups/{id}/vault/meta`    → idem **sans le blob** (`size`)
/// - `PUT    /api/groups/{id}/vault`       `{blob,version[,timestamp],checksum}`
///   → `{stored: true, version, timestamp, checksum}` (timestamp assigné par
///   le serveur, comme `/api/vault`)
///
/// Le serveur ne voit **jamais** la clé de groupe : il ne stocke que le blob
/// chiffré et l'état (version/checksum). Un membre non révoqué peut tout lire
/// et tout écrire dans le groupe — pas de permission par entrée.
///
/// Le blob est le coffre déjà encapsulé PQC côté client ; le serveur ne voit
/// que du chiffré. En production le canal est TLS.
///
/// Limites anti-abus : tailles de body par route (4 Ko rename, 64 Ko
/// compte/groupes, 24 Mo blobs — plus de défaut à 50 Mo), longueurs de champs
/// (email/mot de passe/checksum), quota binaire d'historique par utilisateur
/// (voir [Db.maxVaultHistoryBytesPerUser]), sessions plafonnées par utilisateur
/// (voir [Db.maxSessionsPerUser]), jeton d'inscription optionnel.
///
/// ## Adresse cliente et proxy
///
/// Le rate limiting est indexé par IP. Par défaut l'IP vient de la connexion
/// TCP ([HttpConnectionInfo.remoteAddress]) et `X-Forwarded-For` est **ignoré** :
/// l'en-tête est fourni par le client, qui choisirait alors sa propre clé de
/// rate limit (inscriptions et tentatives de login illimitées). Derrière un
/// reverse proxy de confiance, passer `trustProxy: true` : l'en-tête est lu et
/// c'est sa **dernière** entrée qui est retenue (celle que le proxy ajoute ; les
/// précédentes sont fournies par le client).
///
/// ## Journal d'audit (debug sync)
///
/// Chaque opération (register / login / pull / push / delete) écrit une ligne
/// horodatée sur stdout : **qui** (email), **quoi** (version, taille, résultat),
/// **quand**. Aucun secret n'y figure (ni mot de passe, ni jeton, ni blob).
/// Passer [log] (4e paramètre) pour rediriger ou capturer (tests).
class SyncServer {
  /// [auth] (défaut : [Auth]), [sessionTtl] (défaut 4 jours), [log] (défaut :
  /// stdout), [registrationToken] (défaut : inscription ouverte), [rateLimiter]
  /// (défaut : [RateLimiter]) et [maxConcurrentAuth] (défaut 4) sont les
  /// réglages habituels. [trustProxy] active la lecture de `X-Forwarded-For`
  /// (voir la doc de classe) : à ne faire que derrière un proxy de confiance.
  SyncServer(this._db,
      [Auth? auth,
      Duration sessionTtl = const Duration(days: 4),
      void Function(String line)? log,
      String registrationToken = '',
      RateLimiter? rateLimiter,
      int maxConcurrentAuth = 4,
      bool trustProxy = false])
      : _auth = auth ?? Auth(),
        _sessionTtl = sessionTtl,
        _log = log ?? _stdoutLog,
        _registrationToken = registrationToken,
        _rateLimiter = rateLimiter ?? RateLimiter(),
        _authSemaphore = _AsyncSemaphore(maxConcurrentAuth),
        _trustProxy = trustProxy;

  /// Durée de vie du verrou de push (voir [acquireVaultLock] dans [Db]).
  /// 60 s : un push tient largement dans cette fenêtre ; un client mort ne
  /// bloque pas le coffre plus d'une minute. Paramétrable par un montage
  /// direct de `SyncServer` pour les tests.
  Duration vaultLockTtl = const Duration(seconds: 60);

  final Db _db;
  final Auth _auth;
  final Duration _sessionTtl;
  final void Function(String line) _log;
  final bool _trustProxy;

  /// Si non vide, `POST /api/register` exige `registrationToken` égal à cette
  /// valeur (comparaison constante en temps) : l'inscription n'est plus
  /// ouverte à n'importe qui. Vide par défaut = inscription ouverte.
  final String _registrationToken;
  final RateLimiter _rateLimiter;
  final _AsyncSemaphore _authSemaphore;

  static final Uint8List _dummySalt = Uint8List(16);

  static void _stdoutLog(String line) => stdout.writeln(line);

  /// Vrai pour un caractère qui peut casser une ligne de journal : contrôles
  /// ASCII (`\n`, `\r`, `\t`, `\x00`…), `DEL` et les séparateurs de ligne
  /// Unicode (`U+2028`/`U+2029`, interprétés comme des retours à la ligne par
  /// certains lecteurs).
  static bool _isLogBreaking(int c) =>
      c < 0x20 || c == 0x7f || c == 0x2028 || c == 0x2029;

  /// Neutralise les caractères de contrôle d'un champ libre avant de l'écrire
  /// dans le journal (remplacés par `_`).
  ///
  /// `_audit` concatène des valeurs fournies par le client (email, nom de
  /// groupe). Sans ce filtre, un nom de groupe `x\n2026-… REGISTER a@b ok`
  /// fabriquait de fausses lignes d'audit — et un email avec `\r` réécrivait
  /// la ligne précédente dans un terminal.
  static String _logSafe(String value) {
    if (!value.codeUnits.any(_isLogBreaking)) return value;
    return String.fromCharCodes(
      value.codeUnits.map((c) => _isLogBreaking(c) ? 0x5f : c),
    );
  }

  /// Ligne d'audit horodatée : `<ISO-8601> <ACTION> <email> <détails>`.
  void _audit(String action, String email, [String detail = '']) {
    final ts = DateTime.now().toIso8601String();
    final safeDetail = detail.isEmpty ? '' : ' ${_logSafe(detail)}';
    _log('$ts $action ${_logSafe(email)}$safeDetail');
  }

  /// Extrait l'IP cliente (pour le rate limiting).
  ///
  /// `X-Forwarded-For` n'est lu que si le serveur est derrière un proxy de
  /// confiance ([SyncServer] `trustProxy`, `--trust-proxy`/`TRUST_PROXY=1`) ;
  /// sinon il est ignoré (un client le forge à volonté pour changer de clé de
  /// rate limit à chaque requête). Dans ce cas, c'est la **dernière** entrée qui
  /// est retenue : un proxy de confiance ajoute l'adresse réelle en fin de liste
  /// (`$proxy_add_x_forwarded_for`), le reste venant du client.
  String _clientIp(Request request) {
    if (_trustProxy) {
      final xff = request.headers['x-forwarded-for'];
      if (xff != null) {
        final hops = xff
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (hops.isNotEmpty) return hops.last;
      }
    }
    final connectionInfo = request.context['shelf.io.connection_info'];
    if (connectionInfo is HttpConnectionInfo) {
      return connectionInfo.remoteAddress.address;
    }
    return '127.0.0.1';
  }

  /// Email de l'utilisateur authentifié (pour l'audit), `'?'` si inconnu.
  String _emailOf(int userId) => _db.emailForUserId(userId) ?? '?';

  /// Plafond du body JSON des endpoints de contrôle (login, groupe, mot de
  /// passe). Au-delà, on refuse (413) pour éviter un déni de service par upload
  /// massif (`readAsString` seul n'a aucune limite).
  static const int _maxBodyBytes = 50 * 1024 * 1024;

  /// Plafond du blob du coffre personnel, base64 décodé (16 Mio).
  ///
  /// Un coffre de 10 000 entrées pèse ≈0,7 Mio (voir `core/tool/bench_vault.dart`) :
  /// la marge reste de plus de vingt fois. Sans plafond, le seul limiteur était
  /// le body JSON (50 Mo) et rien n'empêchait un compte de faire stocker
  /// 37 Mio par version — coût disque et temps de lecture pour tous les pulls.
  static const int _maxVaultBlobBytes = 16 * 1024 * 1024;

  /// Plafond du body JSON des endpoints de blob : le blob y voyage en base64
  /// (+33 %) dans une enveloppe JSON. Distinct de [_maxBodyBytes] pour que ces
  /// deux routes refusent tôt (voir [_body]) au lieu de lire 50 Mo.
  static const int _maxVaultBodyBytes = 24 * 1024 * 1024;
  static const int _maxGroupBodyBytes = 12 * 1024 * 1024;

  /// Plafonds des routes à payload **minuscule** : le défaut générique
  /// ([_maxBodyBytes], 50 Mo) n'a pas de sens pour un JSON de quelques octets —
  /// le buffer serait lu en entier avant le premier refus. Champs déjà
  /// plafonnés individuellement (email 254, mot de passe 256, label 64, nom de
  /// groupe), ces routes n'ont besoin que de la marge de l'encodage JSON.
  static const int _maxSessionBodyBytes = 4 * 1024; // renommage : label ≤ 64
  static const int _maxAccountBodyBytes = 64 * 1024; // register/login/password/groupes

  /// Longueurs maximales des champs stockés en base (anti-déni de service :
  /// pas de lignes de plusieurs Mo dans SQLite).
  /// Plafond du sceau de clé de groupe (`PUT api/groups/{id}/key`).
  ///
  /// Un sceau fait 118 octets (`GroupKeySeal.blobLength` dans `core`) : la
  /// marge laisse de la place à un format futur sans permettre à un membre de
  /// faire stocker un blob arbitraire à la place d'une clé.
  static const int _maxSealedKeyBytes = 4 * 1024;

  static const int _maxEmailLength = 254; // RFC 5321 : longueur max d'une adresse
  static const int _maxPasswordLength = 256;
  static const int _maxChecksumLength = 128; // le client envoie un SHA-256 hex (64)

  /// Longueur minimale d'un mot de passe **créé** (inscription, changement).
  ///
  /// Volontairement pas appliquée au login : un compte créé avant cette règle
  /// doit rester utilisable, et un 400 sur un mot de passe trop court y ferait
  /// de toute façon fuiter le fait qu'aucun compte ne peut l'avoir (le login
  /// reste sur un 401 générique). Huit caractères est le minimum NIST/OWASP
  /// courant ; au-delà c'est [StrengthMeter] côté app qui conseille.
  static const int _minPasswordLength = 8;

  /// Refuse un email/mot de passe anormalement long (400).
  void _checkCredentialsLength(String email, String password) {
    if (email.length > _maxEmailLength || password.length > _maxPasswordLength) {
      throw _ApiError('email or password too long', 400);
    }
  }

  /// Refuse un mot de passe créé trop court (400).
  void _checkNewPassword(String password) {
    if (password.length < _minPasswordLength) {
      throw _ApiError(
          'password must be at least $_minPasswordLength characters', 400);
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
      if (request.method == 'GET' && path == 'api/vault/meta') {
        return await _getVaultMeta(request);
      }
      if (request.method == 'POST' && path == 'api/vault/lock') {
        return await _acquireVaultLock(request);
      }
      if (request.method == 'DELETE' && path == 'api/vault/lock') {
        return await _releaseVaultLock(request);
      }
      if (request.method == 'PUT' && path == 'api/vault') {
        return await _putVault(request);
      }
      if (request.method == 'POST' && path == 'api/password') {
        return await _changePassword(request);
      }
      if (request.method == 'DELETE' && path == 'api/session') {
        return await _logout(request);
      }
      if (request.method == 'DELETE' && path == 'api/account') {
        return await _deleteAccount(request);
      }
      final segments = request.url.pathSegments;
      if (segments.length >= 3 &&
          segments[0] == 'api' &&
          segments[1] == 'vault' &&
          segments[2] == 'history') {
        return await _vaultHistoryRoute(request, segments);
      }
      if (segments.length >= 2 &&
          segments[0] == 'api' &&
          segments[1] == 'sessions') {
        return await _sessionsRoute(request, segments);
      }
      if (segments.length >= 2 &&
          segments[0] == 'api' &&
          segments[1] == 'groups') {
        return await _groupsRoute(request, segments);
      }
      return _json({'error': 'not found'}, 404);
    } on _ApiError catch (e) {
      return _json({'error': e.message}, e.status);
    } catch (e, st) {
      return _internalError(request, e, st);
    }
  }

  /// Traduit une exception inattendue en 500 **et la rend débuggable**.
  ///
  /// Un `catch (_)` muet rendait tout 500 de production indébogable : ni pile,
  /// ni chemin, aucun moyen de relier la réponse reçue par le client à une
  /// ligne de journal. On génère donc un court `id` aléatoire, on journalise
  /// `id + méthode + chemin + exception + pile`, et on renvoie cet `id` au
  /// client (`{"error":"internal error","id":"…"}`) : l'utilisateur peut
  /// alors cite cet `id` pour qu'on retrouve la ligne exacte dans le journal.
  ///
  /// La pile et le chemin sont journalisés tels quels (stdout déjà filtré côté
  /// opérateur) mais **jamais** renvoyés au client — pas de fuite d'implémentation.
  Response _internalError(Request request, Object error, StackTrace stack) {
    final id = _newErrorId();
    final ts = DateTime.now().toIso8601String();
    _log('$ts INTERNAL id=$id ${request.method} /api/${request.url.path} '
        'ip=${_clientIp(request)}\n$error\n$stack');
    return _json({'error': 'internal error', 'id': id}, 500);
  }

  /// Court identifiant aléatoire (8 caractères hex) pour corréler une réponse
  /// 500 à sa ligne de journal. Source : [Random.secure] — prévisible n'aurait
  /// aucun coût ici mais évite toute tentation de déviation.
  static String _newErrorId() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(4, (_) => rnd.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  // --- helpers -----------------------------------------------------------

  /// Lit le body JSON, avec un plafond [maxBytes] (défaut [_maxBodyBytes]).
  ///
  /// Deux garde-fous : le `Content-Length` annoncé est vérifié **avant** de lire
  /// le premier octet (un client honnête est refusé sans coût), et la lecture
  /// par morceaux recompte (un client malin peut mentir ou envoyer en
  /// `chunked`).
  Future<Map<String, dynamic>> _body(Request request, {int? maxBytes}) async {
    final limit = maxBytes ?? _maxBodyBytes;
    final declared = request.contentLength;
    if (declared != null && declared > limit) {
      throw _ApiError('payload too large', 413);
    }
    final buffer = BytesBuilder();
    var total = 0;
    await for (final chunk in request.read()) {
      total += chunk.length;
      if (total > limit) {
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

  /// Valide et décode l'enveloppe `{blob, version, checksum}` d'un push de
  /// blob (coffre personnel et coffre de groupe partagent ce contrat).
  ///
  /// [maxBlobBytes] et [label] sont paramétrés parce que les deux coffres
  /// n'ont ni la même limite (16 Mio personnel contre 8 Mio par groupe : un
  /// membre ne doit pas imposer aux autres une base entière) ni le même
  /// libellé d'erreur — le `label` termine le message 413 (« vault blob too
  /// large » / « group blob too large »), que les clients et les tests
  /// lisent pour distinguer les deux routes.
  ///
  /// L'ordre des vérifications compte : les champs manquants et une empreinte
  /// trop longue sont refusés **avant** le décodage base64, pour ne pas
  /// dépenser de CPU sur une requête déjà condamnée.
  ({Uint8List blob, int version, String checksum}) _decodeBlobEnvelope(
    Map<String, dynamic> body, {
    required int maxBlobBytes,
    required String label,
  }) {
    final blobB64 = body['blob'] as String?;
    final version = body['version'] as int?;
    final checksum = body['checksum'] as String?;
    if (blobB64 == null || version == null || checksum == null) {
      throw _ApiError('blob, version, checksum required', 400);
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
    if (blob.lengthInBytes > maxBlobBytes) {
      throw _ApiError('$label blob too large', 413);
    }
    return (blob: blob, version: version, checksum: checksum);
  }

  /// Jeton du header `Authorization: Bearer <token>`, `null` s'il est absent.
  String? _bearerToken(Request request) {
    final header = request.headers['authorization'];
    if (header == null || !header.startsWith('Bearer ')) return null;
    return header.substring('Bearer '.length);
  }

  int? _userId(Request request) {
    final token = _bearerToken(request);
    if (token == null) return null;
    return _db.userIdForToken(token);
  }

  int _requireAuth(Request request) {
    final userId = _userId(request);
    if (userId == null) throw _ApiError('unauthorized', 401);
    // Suivi d'activité : alimente la purge des comptes orphelins.
    _db.touchUser(userId, DateTime.now().millisecondsSinceEpoch);
    return userId;
  }

  Response _json(Object body, [int status = 200]) => Response(
        status,
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );

  /// `(userId, rowid de session)` du Bearer appelant.
  ///
  /// Le verrou de push identifie son détenteur par le **rowid de session**
  /// (jamais le jeton) : il apparaît dans les messages 423 et dans « Vos
  /// appareils » sans rien exposer de sensible.
  (int, int) _requireAuthAndSession(Request request) {
    final userId = _requireAuth(request);
    final token = _bearerToken(request)!;
    final sessionId = _db.sessionRowIdForToken(token);
    if (sessionId == null) throw _ApiError('unauthorized', 401);
    return (userId, sessionId);
  }

  // --- handlers ----------------------------------------------------------

  Future<Response> _register(Request request) async {
    final ip = _clientIp(request);
    if (_rateLimiter.isRegistrationLimitExceeded(ip)) {
      _audit('REGISTER', ip, '429 registration rate limit exceeded');
      throw _ApiError('too many registration attempts, please retry later', 429);
    }
    final body = await _body(request, maxBytes: _maxAccountBodyBytes);
    final email = (body['email'] as String?)?.trim().toLowerCase();
    final password = body['password'] as String?;
    if (email == null || email.isEmpty || password == null || password.isEmpty) {
      throw _ApiError('email and password required', 400);
    }
    _checkCredentialsLength(email, password);
    _checkNewPassword(password);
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
    _db.createSession(token, userId, now, now + _sessionTtl.inMilliseconds,
        label: _deviceLabel(body));
    _audit('REGISTER', email, 'ok');
    return _json({'token': token});
  }

  Future<Response> _login(Request request) async {
    final ip = _clientIp(request);
    if (_rateLimiter.isFailureLimitExceeded(ip)) {
      _audit('LOGIN', ip, '429 rate limit exceeded');
      throw _ApiError('too many attempts, please retry later', 429);
    }
    final body = await _body(request, maxBytes: _maxAccountBodyBytes);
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
    _db.createSession(token, user!.$1, now, now + _sessionTtl.inMilliseconds,
        label: _deviceLabel(body));
    _db.touchUser(user.$1, now);
    _audit('LOGIN', email, 'ok');
    return _json({'token': token});
  }

  /// Longueur maximale du nom d'appareil (`deviceLabel`) : affiché dans une
  /// liste, pas besoin de plus — et borne la ligne SQLite.
  static const int _maxDeviceLabelLength = 64;

  /// Nom d'appareil fourni au login/register (`deviceLabel`, facultatif).
  /// Tronqué à [_maxDeviceLabelLength] plutôt que refusé : un label trop long
  /// ne doit pas empêcher la connexion. `deviceLabel` absent ou **non-chaîne**
  /// (JSON malformé : nombre, objet…) : traité comme vide — jamais un 500
  /// (même garde que la route `PUT /api/sessions/{id}`).
  static String _deviceLabel(Map<String, dynamic> body) {
    final raw = body['deviceLabel'];
    final label = (raw is String ? raw : '').trim();
    if (label.length <= _maxDeviceLabelLength) return label;
    return label.substring(0, _maxDeviceLabelLength);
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

  /// État du coffre **sans le blob** (`GET /api/vault/meta`).
  ///
  /// La synchro périodique appelle ce point d'entrée : quelques dizaines
  /// d'octets suffisent au client pour savoir s'il doit télécharger
  /// l'enveloppe (voir `GET /api/vault`). Sans lui, chaque tick rapatriait le
  /// blob entier — un coffre de 300 Ko toutes les deux minutes, pour un coffre
  /// qui n'avait pas bougé.
  Future<Response> _getVaultMeta(Request request) async {
    final userId = _requireAuth(request);
    final meta = _db.vaultMeta(userId);
    if (meta == null) {
      _audit('META', _emailOf(userId), '404 no vault');
      return _json({'error': 'no vault'}, 404);
    }
    _audit('META', _emailOf(userId),
        'v=${meta.version} ts=${meta.timestamp} size=${meta.size}B');
    return _json({
      'version': meta.version,
      'timestamp': meta.timestamp,
      'checksum': meta.checksum,
      'size': meta.size,
    });
  }

  /// `POST /api/vault/lock` — acquiert (ou re-prend) le verrou de push.
  ///
  /// Pas de verrou, verrou expiré, ou verrou de **cette session** (renouvellement)
  /// → 200 `{locked: true, expires_at}`. Verrou d'une **autre session** non
  /// expiré → 423 `{error, locked_by, expires_at}` : le client affiche par
  /// exemple « un autre appareil (Pixel 8) synchronize… » et réessaie après
  /// [vaultLockTtl].
  Future<Response> _acquireVaultLock(Request request) async {
    final (userId, sessionId) = _requireAuthAndSession(request);
    final email = _emailOf(userId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final result =
        _db.acquireVaultLock(userId, sessionId, now, vaultLockTtl.inMilliseconds);
    if (!result.acquired) {
      _audit('LOCK', email,
          '423 held by session=${result.lockedBy.isEmpty ? "?" : result.lockedBy}');
      return _json({
        'error': 'vault is locked by another device',
        'locked_by': result.lockedBy,
        'expires_at': result.expiresAt,
      }, 423);
    }
    _audit('LOCK', email, 'ok until=${result.expiresAt}');
    return _json({'locked': true, 'expires_at': result.expiresAt});
  }

  /// `DELETE /api/vault/lock` — libère le verrou de push de la session
  /// appelante. Idempotent : 200 même s'il n'y avait pas de verrou (un client
  /// qui abandonne un push peut appeler sans savoir s'il l'a acquis).
  Future<Response> _releaseVaultLock(Request request) async {
    final (userId, sessionId) = _requireAuthAndSession(request);
    final released = _db.releaseVaultLockFor(userId, sessionId);
    _audit('UNLOCK', _emailOf(userId), released ? 'ok' : 'no lock');
    return _json({'released': true});
  }

  /// `PUT /api/vault` — push du coffre.
  ///
  /// `{blob, version[, timestamp], checksum}` →
  /// `{stored: true, version, timestamp, checksum}`.
  ///
  /// Le champ `timestamp` du client n'est plus utilisé (les versions
  /// anciennes de l'app l'envoient encore) : le serveur assigne lui-même le
  /// timestamp (horloge serveur, monotone — voir [Db.putVault]). Un appareil
  /// dont l'horloge est en retard ne se fait donc plus rejeter son push, et
  /// ses changements (suppressions comprises) atteignent le serveur.
  ///
  /// ## Verrou de push
  ///
  /// 423 si un verrou non expiré d'une **autre** session existe — sémantique
  /// stricte : même un client ancien qui pousse sans connaître le protocole est
  /// refusé (il rejouera au tick suivant ; le serveur ayant refusé
  /// l'écriture, aucune écrasement silencieuse n'est possible). Un push **avec**
  /// le verrou de la session appelante le **libère automatiquement** : fin de
  /// transaction logique.
  ///
  /// Le verrou est vérifié **deux fois** : tôt (réponse 423 sans lire le body —
  /// gaspiller une lecture de plusieurs Mo pour rien serait absurde) et de
  /// nouveau juste avant l'écriture. Entre les deux, la lecture du body peut
  /// durer : le verrou du porteur peut expirer (TTL 60 s) et un autre appareil
  /// peut l'acquérir et pousser pendant ce temps. La re-vérification juste
  /// avant `putVault` — sans `await` entre les deux (isolate à thread unique :
  /// rien ne s'intercale) — referme cette fenêtre. La lecture anticipée reste
  /// un garde **advisory** : entre le PUT et le prochain push du porteur, un
  /// appareil qui pousse **sans** le protocole peut encore écrire (les versions
  /// ne sont qu'un journal, le serveur ne rejette rien) — c'est le prix d'un
  /// verrou sans heartbeat, documenté dans le README.
  Future<Response> _putVault(Request request) async {
    final (userId, sessionId) = _requireAuthAndSession(request);
    final now = DateTime.now().millisecondsSinceEpoch;
    final lock = _db.vaultLockInfo(userId, now);
    if (lock != null && lock.sessionId != sessionId) {
      _audit('PUSH', _emailOf(userId),
          '423 vault locked by session=${lock.lockedBy.isEmpty ? "?" : lock.lockedBy}');
      return _json({
        'error': 'vault is locked by another device',
        'locked_by': lock.lockedBy,
        'expires_at': lock.expiresAt,
      }, 423);
    }
    final body = await _body(request, maxBytes: _maxVaultBodyBytes);
    final envelope = _decodeBlobEnvelope(
      body,
      maxBlobBytes: _maxVaultBlobBytes,
      label: 'vault',
    );
    final blob = envelope.blob;
    final version = envelope.version;
    final checksum = envelope.checksum;
    // Re-vérification du verrou après la lecture du body (voir le doc) :
    // la lecture peut avoir duré plus que le TTL du verrou du porteur.
    final nowTs = DateTime.now().millisecondsSinceEpoch;
    final lock2 = _db.vaultLockInfo(userId, nowTs);
    if (lock2 != null && lock2.sessionId != sessionId) {
      _audit('PUSH', _emailOf(userId),
          '423 vault locked by session=${lock2.lockedBy.isEmpty ? "?" : lock2.lockedBy} (after body read)');
      return _json({
        'error': 'vault is locked by another device',
        'locked_by': lock2.lockedBy,
        'expires_at': lock2.expiresAt,
      }, 423);
    }
    final ts = _db.putVault(userId, blob, version, checksum, nowTs);
    // Push réussi : libération automatique du verrou du détenteur (s'il y en
    // avait un — un client qui pousse sans le protocole ne l'a pas). Le garde
    // `session_id` interdit de relâcher le verrou d'un autre appareil.
    _db.releaseVaultLockFor(userId, sessionId);
    _audit('PUSH', _emailOf(userId), 'v=$version ts=$ts size=${blob.lengthInBytes}B stored');
    return _json(
        {'stored': true, 'version': version, 'timestamp': ts, 'checksum': checksum});
  }

  // --- historique du coffre ------------------------------------------------

  /// Routage de `api/vault/history…` :
  /// - `GET api/vault/history` → liste (sans blob)
  /// - `GET api/vault/history/{id}` → blob d'une version
  /// - `PUT api/vault/history/{id}/restore` → restaure comme coffre courant
  Future<Response> _vaultHistoryRoute(
      Request request, List<String> segments) async {
    final (userId, sessionId) = _requireAuthAndSession(request);
    final email = _emailOf(userId);
    if (segments.length == 3) {
      if (request.method != 'GET') {
        throw _ApiError('method not allowed', 405);
      }
      final entries = _db.vaultHistory(userId);
      _audit('HISTORY', email, 'list n=${entries.length}');
      return _json({
        'entries': [
          for (final e in entries)
            {
              'id': e.id,
              'version': e.version,
              'timestamp': e.timestamp,
              'checksum': e.checksum,
              'size': e.size,
            },
        ],
      });
    }
    final historyId = int.tryParse(segments[3]);
    if (historyId == null) throw _ApiError('invalid history id', 400);
    if (segments.length == 4) {
      if (request.method != 'GET') {
        throw _ApiError('method not allowed', 405);
      }
      final entry = _db.getVaultHistoryEntry(userId, historyId);
      if (entry == null) {
        _audit('HISTORY_GET', email, 'id=$historyId 404');
        return _json({'error': 'not found'}, 404);
      }
      _audit('HISTORY_GET', email,
          'id=$historyId v=${entry.version} size=${entry.blob.lengthInBytes}B');
      return _json({
        'blob': base64.encode(entry.blob),
        'version': entry.version,
        'timestamp': entry.timestamp,
        'checksum': entry.checksum,
      });
    }
    if (segments.length == 5 &&
        segments[4] == 'restore' &&
        request.method == 'PUT') {
      // La restauration écrit le coffre : mêmes règles que `PUT /api/vault`
      // (423 sous le verrou d'un autre appareil, libération auto du détenteur).
      final nowLock = DateTime.now().millisecondsSinceEpoch;
      final lock = _db.vaultLockInfo(userId, nowLock);
      if (lock != null && lock.sessionId != sessionId) {
        _audit('RESTORE', email,
            '423 vault locked by session=${lock.lockedBy.isEmpty ? "?" : lock.lockedBy}');
        return _json({
          'error': 'vault is locked by another device',
          'locked_by': lock.lockedBy,
          'expires_at': lock.expiresAt,
        }, 423);
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final restored = _db.restoreVaultFromHistory(userId, historyId, now);
      if (restored == null) {
        _audit('RESTORE', email, 'id=$historyId 404');
        return _json({'error': 'not found'}, 404);
      }
      _db.releaseVaultLockFor(userId, sessionId);
      _audit('RESTORE', email,
          'id=$historyId → v=${restored.version} ts=${restored.timestamp}');
      return _json({
        'restored': true,
        'version': restored.version,
        'timestamp': restored.timestamp,
        'checksum': restored.checksum,
      });
    }
    throw _ApiError('not found', 404);
  }

  // --- sessions (« Vos appareils ») ----------------------------------------

  /// Routage de `api/sessions…` :
  /// - `GET api/sessions` → liste des sessions du compte appelant
  /// - `PUT api/sessions/{id}` → renommage `{label}` (compte appelant
  ///   uniquement) ; même 404 si inconnu/d'autrui
  /// - `DELETE api/sessions/{id}` → révocation (compte appelant uniquement)
  Future<Response> _sessionsRoute(Request request, List<String> segments) async {
    final userId = _requireAuth(request);
    final email = _emailOf(userId);
    if (segments.length == 2) {
      if (request.method != 'GET') {
        throw _ApiError('method not allowed', 405);
      }
      final currentRowId =
          _db.sessionRowIdForToken(_bearerToken(request) ?? '');
      final sessions = _db.sessionsForUser(userId);
      _audit('SESSIONS', email, 'list n=${sessions.length}');
      return _json({
        'sessions': [
          for (final s in sessions)
            {
              'id': s.id,
              'label': s.label,
              'created_at': s.createdAt,
              'expires_at': s.expiresAt,
              'current': s.id == currentRowId,
            },
        ],
      });
    }
    final sessionId = int.tryParse(segments[2]);
    if (sessionId == null) throw _ApiError('invalid session id', 400);
    if (segments.length == 3) {
      if (request.method == 'PUT') {
        // Renommage : « Renommer » côté app pour identifier un appareil
        // avant de le révoquer. Même garde `WHERE user_id` (voir
        // [Db.renameSession]) : un rowid inconnu (ou d'autrui) renvoie le
        // même 404 — pas d'oracle.
        final body = await _body(request, maxBytes: _maxSessionBodyBytes);
        // `label` absent ou non-chaîne : traité comme vide (pas de 500).
        final raw = body['label'];
        final label =
            _deviceLabel({'deviceLabel': raw is String ? raw : ''});
        final renamed = _db.renameSession(userId, sessionId, label);
        if (!renamed) {
          _audit('SESSION_RENAME', email, 'id=$sessionId 404');
          return _json({'error': 'not found'}, 404);
        }
        _audit('SESSION_RENAME', email, 'id=$sessionId renamed');
        return _json({'renamed': true, 'label': label});
      }
      if (request.method != 'DELETE') {
        throw _ApiError('method not allowed', 405);
      }
      // Le `WHERE user_id` de [Db.deleteSessionById] garantit qu'on ne peut
      // révoker que ses propres sessions ; un rowid inconnu (ou d'autrui)
      // renvoie le même 404 — pas d'oracle.
      final revoked = _db.deleteSessionById(userId, sessionId);
      if (!revoked) {
        _audit('SESSION_REVOKE', email, 'id=$sessionId 404');
        return _json({'error': 'not found'}, 404);
      }
      _audit('SESSION_REVOKE', email, 'id=$sessionId revoked');
      return _json({'revoked': true});
    }
    throw _ApiError('not found', 404);
  }

  /// `DELETE /api/session` : révoque la session courante.
  ///
  /// Sans cette route, « se déconnecter » côté client ne faisait qu'oublier le
  /// jeton local : une copie (sauvegarde de `browser.storage`, disque volé)
  /// restait valide jusqu'à l'expiration, 24 h. La route exige un jeton valide
  /// — répondre à un jeton inconnu donnerait un oracle sur sa validité — mais
  /// supprimer la session est sans effet de bord, donc l'appel est sûr à
  /// répéter.
  Future<Response> _logout(Request request) async {
    final userId = _requireAuth(request);
    _db.deleteSession(_bearerToken(request)!);
    _audit('LOGOUT', _emailOf(userId), 'ok');
    return _json({'revoked': true});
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
    final body = await _body(request, maxBytes: _maxAccountBodyBytes);
    final current = body['currentPassword'] as String?;
    final next = body['newPassword'] as String?;
    if (current == null || next == null) {
      throw _ApiError('currentPassword and newPassword required', 400);
    }
    if (next.length > _maxPasswordLength) {
      throw _ApiError('new password too long', 400);
    }
    _checkNewPassword(next);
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

  // --- groupes de partage ------------------------------------------------

  /// Longueur maximale du nom d'un groupe (affiché dans une liste).
  static const int _maxGroupNameLength = 64;

  /// Taille maximale du blob d'un groupe (8 Mio) : un groupe partage quelques
  /// centaines d'entrées, pas une base entière. Plus petit que le plafond du
  /// coffre personnel pour borner ce qu'un membre peut imposer aux autres.
  static const int _maxGroupBlobBytes = 8 * 1024 * 1024;

  /// Routage de `api/groups…` (les ids sont des entiers serveur).
  Future<Response> _groupsRoute(Request request, List<String> segments) async {
    if (segments.length == 2) {
      if (request.method == 'GET') return _listGroups(request);
      if (request.method == 'POST') return _createGroup(request);
      throw _ApiError('method not allowed', 405);
    }
    final groupId = int.tryParse(segments[2]);
    if (groupId == null) throw _ApiError('invalid group id', 400);
    if (segments.length == 3) {
      if (request.method == 'GET') return _getGroup(request, groupId);
      throw _ApiError('method not allowed', 405);
    }
    if (segments.length == 4 && segments[3] == 'vault') {
      if (request.method == 'GET') return _getGroupVault(request, groupId);
      if (request.method == 'PUT') return _putGroupVault(request, groupId);
      throw _ApiError('method not allowed', 405);
    }
    if (segments.length == 5 && segments[3] == 'vault' && segments[4] == 'meta') {
      if (request.method == 'GET') return _getGroupVaultMeta(request, groupId);
      throw _ApiError('method not allowed', 405);
    }
    if (segments.length == 4 && segments[3] == 'key') {
      if (request.method == 'GET') return _getGroupKey(request, groupId);
      if (request.method == 'PUT') return _putGroupKey(request, groupId);
      throw _ApiError('method not allowed', 405);
    }
    if (segments.length == 4 && segments[3] == 'members') {
      if (request.method == 'POST') return _addGroupMember(request, groupId);
      throw _ApiError('method not allowed', 405);
    }
    if (segments.length == 5 && segments[3] == 'members') {
      if (request.method == 'DELETE') {
        final targetUserId = int.tryParse(segments[4]);
        if (targetUserId == null) throw _ApiError('invalid user id', 400);
        return _removeGroupMember(request, groupId, targetUserId);
      }
      throw _ApiError('method not allowed', 405);
    }
    throw _ApiError('not found', 404);
  }

  /// Authentifie et vérifie l'appartenance au groupe [groupId].
  ///
  /// Renvoie toujours `404` (group not found) si le groupe n'existe pas OU si
  /// l'appelant n'en est pas membre : un non-membre ne peut pas distinguer un
  /// groupe inexistant d'un groupe auquel il n'a pas accès (anti-énumération
  /// stricte des ids).
  (int, String) _requireMember(Request request, int groupId) {
    final userId = _requireAuth(request);
    final role = _db.memberRole(groupId, userId);
    if (role == null) {
      _audit('GROUP_DENIED', _emailOf(userId), 'g=$groupId 404 not a member or not found');
      throw _ApiError('group not found', 404);
    }
    return (userId, role);
  }

  Future<Response> _listGroups(Request request) async {
    final userId = _requireAuth(request);
    final groups = _db.groupsForUser(userId);
    return _json([
      for (final g in groups)
        {
          'id': g.id,
          'name': g.name,
          'key_version': g.keyVersion,
          'role': g.role,
        },
    ]);
  }

  Future<Response> _createGroup(Request request) async {
    final userId = _requireAuth(request);
    final body = await _body(request, maxBytes: _maxAccountBodyBytes);
    final name = (body['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) throw _ApiError('name required', 400);
    if (name.length > _maxGroupNameLength) throw _ApiError('name too long', 400);
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = _db.createGroup(name, userId, now);
    _audit('GROUP_CREATE', _emailOf(userId), 'g=$id name="$name"');
    return _json({'id': id}, 201);
  }

  Future<Response> _getGroup(Request request, int groupId) async {
    final (userId, role) = _requireMember(request, groupId);
    final group = _db.groupById(groupId)!;
    final members = _db.groupMembers(groupId);
    _audit('GROUP_GET', _emailOf(userId), 'g=$groupId members=${members.length}');
    return _json({
      'id': group.id,
      'name': group.name,
      'key_version': group.keyVersion,
      'role': role,
      'members': [
        for (final m in members) {'user_id': m.userId, 'email': m.email, 'role': m.role},
      ],
    });
  }

  /// Ajoute [email] au groupe. `owner` uniquement : un simple membre ne peut
  /// pas faire entrer quelqu'un (il pourrait sinon élargir l'accès à son insu).
  /// Le nouvel arrivant possède déjà `K_g` (transmise par QR hors serveur).
  Future<Response> _addGroupMember(Request request, int groupId) async {
    final (userId, role) = _requireMember(request, groupId);
    if (role != 'owner') {
      _audit('GROUP_JOIN', _emailOf(userId), 'g=$groupId 403 not owner');
      throw _ApiError('only the owner can add members', 403);
    }
    final body = await _body(request, maxBytes: _maxAccountBodyBytes);
    final email = (body['email'] as String?)?.trim().toLowerCase();
    if (email == null || email.isEmpty) throw _ApiError('email required', 400);
    if (email.length > _maxEmailLength) throw _ApiError('email too long', 400);
    final target = _db.userByEmail(email);
    if (target == null) {
      // Pas d'oracle d'existence de compte pour un simple membre (vérifié plus
      // haut), mais l'owner a besoin du retour pour corriger une faute de
      // frappe : 404 explicite, et l'action est journalisée.
      _audit('GROUP_JOIN', _emailOf(userId), 'g=$groupId 404 unknown email $email');
      throw _ApiError('unknown email', 404);
    }
    final targetId = target.$1;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_db.memberRole(groupId, targetId) != null) {
      // Idempotent : ré-ajouter un membre existant ne change ni son rôle ni
      // `key_version` (aucune rotation de clé inutile).
      _audit('GROUP_JOIN', _emailOf(userId), 'g=$groupId $email already member');
      return Response(204);
    }
    _db.addGroupMember(groupId, targetId, 'member', now);
    _audit('GROUP_JOIN', _emailOf(userId), 'g=$groupId added $email');
    return Response(204);
  }

  /// Retire un membre : `owner` peut retirer n'importe qui, un membre ne peut
  /// que se retirer lui-même (quitter). Chaque retrait incrémente
  /// `key_version` : le propriétaire doit ensuite changer la clé du coffre de
  /// groupe (rotation), sinon le partant garderait une copie exploitable.
  ///
  /// Si le dernier `owner` s'en va alors que d'autres membres restent, le
  /// membre le plus ancien est promu `owner` : un groupe ne reste jamais sans
  /// propriétaire.
  Future<Response> _removeGroupMember(
      Request request, int groupId, int targetUserId) async {
    final (userId, role) = _requireMember(request, groupId);
    final self = userId == targetUserId;
    if (!self && role != 'owner') {
      _audit('GROUP_REMOVE', _emailOf(userId), 'g=$groupId 403 not owner');
      throw _ApiError('only the owner can remove other members', 403);
    }
    if (_db.memberRole(groupId, targetUserId) == null) {
      throw _ApiError('not a member of this group', 404);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.removeGroupMember(groupId, targetUserId, now);
    // Promotion automatique si le départ laisse le groupe sans owner.
    final List<({int userId, String email, String role})> remaining =
        _db.groupById(groupId) == null ? const [] : _db.groupMembers(groupId);
    if (remaining.isNotEmpty && remaining.every((m) => m.role != 'owner')) {
      _db.setGroupMemberRole(groupId, remaining.first.userId, 'owner');
      _audit('GROUP_PROMOTE', _emailOf(remaining.first.userId),
          'g=$groupId promoted to owner');
    }
    _audit(self ? 'GROUP_LEAVE' : 'GROUP_REMOVE', _emailOf(userId),
        'g=$groupId uid=$targetUserId');
    return Response(204);
  }

  /// Sceau de `K_g` de l'appelant (`GET api/groups/{id}/key`).
  ///
  /// Le blob est **opaque** pour le serveur : scellé côté client avec la clé du
  /// coffre personnel de l'utilisateur (`GroupKeySeal`), il ne permet qu'à ses
  /// **autres appareils** de retrouver la clé du groupe sans rescanner le QR.
  /// 404 quand l'appelant n'a rien déposé, ou après une rotation de clé (les
  /// sceaux décrivent alors l'ancienne `K_g` et sont purgés).
  Future<Response> _getGroupKey(Request request, int groupId) async {
    final (userId, _) = _requireMember(request, groupId);
    final seal = _db.getGroupMemberKey(groupId, userId);
    if (seal == null) {
      _audit('GROUP_KEY_PULL', _emailOf(userId), 'g=$groupId 404 no seal');
      return _json({'error': 'no sealed key'}, 404);
    }
    _audit('GROUP_KEY_PULL', _emailOf(userId),
        'g=$groupId v=${seal.keyVersion} size=${seal.sealedKey.lengthInBytes}B');
    return _json({
      'key_version': seal.keyVersion,
      'sealed_key': base64.encode(seal.sealedKey),
    });
  }

  /// Dépose le sceau de `K_g` de l'appelant (`PUT api/groups/{id}/key`).
  ///
  /// La version déposée doit être la version courante du groupe : un sceau
  /// d'une ancienne `K_g` ne servirait à personne et ferait croire à un autre
  /// appareil qu'il a la bonne clé (409 sinon). Le serveur ne vérifie **pas**
  /// le contenu du blob (il n'a pas de quoi le lire) : seule sa taille est
  /// bornée.
  Future<Response> _putGroupKey(Request request, int groupId) async {
    final (userId, _) = _requireMember(request, groupId);
    final group = _db.groupById(groupId)!;
    final body = await _body(request, maxBytes: _maxAccountBodyBytes);
    final keyVersion = body['key_version'] as int?;
    final sealedB64 = body['sealed_key'] as String?;
    if (keyVersion == null || sealedB64 == null) {
      throw _ApiError('key_version, sealed_key required', 400);
    }
    if (keyVersion != group.keyVersion) {
      _audit('GROUP_KEY_PUSH', _emailOf(userId),
          'g=$groupId 409 stale key v$keyVersion != ${group.keyVersion}');
      throw _ApiError('stale key version', 409);
    }
    final Uint8List sealedKey;
    try {
      sealedKey = base64.decode(sealedB64);
    } on FormatException {
      throw _ApiError('invalid base64 sealed_key', 400);
    }
    if (sealedKey.isEmpty) throw _ApiError('empty sealed_key', 400);
    if (sealedKey.lengthInBytes > _maxSealedKeyBytes) {
      throw _ApiError('sealed_key too large', 413);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.putGroupMemberKey(groupId, userId, keyVersion, sealedKey, now);
    _audit('GROUP_KEY_PUSH', _emailOf(userId),
        'g=$groupId v=$keyVersion size=${sealedKey.lengthInBytes}B stored');
    return _json({'stored': true, 'key_version': keyVersion});
  }

  Future<Response> _getGroupVault(Request request, int groupId) async {
    final (userId, _) = _requireMember(request, groupId);
    final vault = _db.getGroupVault(groupId);
    if (vault == null) {
      _audit('GROUP_PULL', _emailOf(userId), 'g=$groupId 404 no blob');
      return _json({'error': 'no vault'}, 404);
    }
    _audit('GROUP_PULL', _emailOf(userId),
        'g=$groupId v=${vault.$2} ts=${vault.$3} size=${vault.$1.lengthInBytes}B');
    return _json({
      'blob': base64.encode(vault.$1),
      'version': vault.$2,
      'timestamp': vault.$3,
      'checksum': vault.$4,
    });
  }

  /// État du blob du groupe **sans le blob**
  /// (`GET /api/groups/{id}/vault/meta`) : « pull d'abord » compare les
  /// timestamps sans rapatrier l'enveloppe du groupe.
  Future<Response> _getGroupVaultMeta(Request request, int groupId) async {
    final (userId, _) = _requireMember(request, groupId);
    final meta = _db.groupVaultMeta(groupId);
    if (meta == null) {
      _audit('GROUP_META', _emailOf(userId), 'g=$groupId 404 no blob');
      return _json({'error': 'no vault'}, 404);
    }
    _audit('GROUP_META', _emailOf(userId),
        'g=$groupId v=${meta.version} ts=${meta.timestamp} size=${meta.size}B');
    return _json({
      'version': meta.version,
      'timestamp': meta.timestamp,
      'checksum': meta.checksum,
      'size': meta.size,
    });
  }

  Future<Response> _putGroupVault(Request request, int groupId) async {
    final (userId, _) = _requireMember(request, groupId);
    final body = await _body(request, maxBytes: _maxGroupBodyBytes);
    final envelope = _decodeBlobEnvelope(
      body,
      maxBlobBytes: _maxGroupBlobBytes,
      label: 'group',
    );
    final blob = envelope.blob;
    final version = envelope.version;
    final checksum = envelope.checksum;
    // Timestamp assigné par le serveur (même règle que _putVault) : l'horloge
    // des membres n'est pas fiable.
    final now = DateTime.now().millisecondsSinceEpoch;
    final ts = _db.putGroupVault(groupId, blob, version, checksum, now);
    _audit('GROUP_PUSH', _emailOf(userId),
        'g=$groupId v=$version ts=$ts size=${blob.lengthInBytes}B stored');
    return _json({
      'stored': true,
      'version': version,
      'timestamp': ts,
      'checksum': checksum,
    });
  }
}

class _ApiError implements Exception {
  _ApiError(this.message, this.status);
  final String message;
  final int status;
}
