import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Métadonnées d'un coffre synchronisé (blob chiffré + version/timestamp/
/// checksum). Le blob est l'enveloppe MPQ1 déjà chiffrée PQC (E2E).
class VaultMeta {
  const VaultMeta({
    required this.blob,
    required this.version,
    required this.timestamp,
    required this.checksum,
  });

  final Uint8List blob;
  final int version;
  final int timestamp; // millisecondes
  final String checksum; // SHA-256 hex

  Map<String, dynamic> toJson() => {
        'blob': base64.encode(blob),
        'version': version,
        'timestamp': timestamp,
        'checksum': checksum,
      };

  factory VaultMeta.fromJson(Map<String, dynamic> j) => VaultMeta(
        blob: base64.decode(j['blob'] as String),
        version: j['version'] as int,
        timestamp: j['timestamp'] as int,
        checksum: j['checksum'] as String,
      );
}

/// État d'un coffre côté serveur, **sans le blob**.
///
/// C'est ce que renvoie `GET /api/vault/meta` : de quoi savoir si le serveur a
/// quelque chose de plus récent sans télécharger l'enveloppe complète (un blob
/// de 300 Ko à chaque tick de synchro, pour rien la plupart du temps).
class VaultMetaInfo {
  const VaultMetaInfo({
    required this.version,
    required this.timestamp,
    required this.checksum,
    required this.size,
  });

  final int version;

  /// Millisecondes depuis l'époque (horloge du serveur, à la réception).
  final int timestamp;

  /// SHA-256 hex du blob (tel que poussé par le client).
  final String checksum;

  /// Taille du blob en octets.
  final int size;

  factory VaultMetaInfo.fromJson(Map<String, dynamic> j) => VaultMetaInfo(
    version: j['version'] as int,
    timestamp: j['timestamp'] as int,
    checksum: j['checksum'] as String,
    size: j['size'] as int? ?? 0,
  );
}

/// Résultat d'un push : soit le blob a été stocké, soit le serveur a une
/// version plus récente (conflit « la plus récente gagne ») et renvoie le
/// coffre courant.
class PushResult {
  const PushResult({
    required this.stored,
    required this.version,
    required this.timestamp,
    required this.checksum,
    this.currentBlob,
  });

  final bool stored;
  final int version;
  final int timestamp;
  final String checksum;

  /// Si [stored] est `false` : le coffre plus récent renvoyé par le serveur.
  final Uint8List? currentBlob;
}

/// Exceptions de synchronisation.
class SyncException implements Exception {
  SyncException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => 'SyncException($status): $message';
}

/// 401/403 : identifiants ou jeton invalides.
class SyncAuthException extends SyncException {
  SyncAuthException(super.message, [super.status]);
}

/// 409 : conflit (email déjà pris, ou coffre serveur plus récent).
class SyncConflictException extends SyncException {
  SyncConflictException(super.message, this.currentBlob, [super.status = 409]);
  final Uint8List? currentBlob;
}

/// Erreur réseau (pas de serveur, timeout, …).
class SyncNetworkException extends SyncException {
  SyncNetworkException(String message) : super(message, null);
}

/// URL de serveur acceptable : **https obligatoire** — le mot de passe serveur
/// et le jeton Bearer transitent dans les requêtes ; en http ils seraient
/// lisibles sur le réseau en clair. `http` n'est toléré que sur localhost (dev/tests).
bool isAllowedServerUrl(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme == 'http') {
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }
  return false;
}

/// Client HTTP du serveur de synchronisation.
///
/// Ne fait que parler à l'API (register/login/push/pull). L'orchestration
/// (quand pusher/puller, conflits) est dans [SyncService].
class SyncClient {
  SyncClient(String serverUrl, {http.Client? httpClient})
    : serverUrl = _normalize(serverUrl),
      _http = httpClient ?? http.Client();

  final String serverUrl;
  final http.Client _http;

  static String _normalize(String url) {
    final trimmed = url.trim().replaceFirst(RegExp(r'/+$'), '');
    if (!isAllowedServerUrl(trimmed)) {
      throw SyncException(
        'URL de serveur refusée : https:// requis (http:// toléré uniquement sur localhost)',
      );
    }
    return trimmed;
  }

  Uri _uri(String path) => Uri.parse('$serverUrl/$path');

  static const Map<String, String> _jsonHeaders = {
    'content-type': 'application/json',
    'accept': 'application/json',
  };

  /// Timeout par requête : sans lui, un serveur injoignable (IP blackholée)
  /// bloquerait indéfiniment [pullIfNeeded] appelé dans `main()` avant
  /// `runApp`, et donc le lancement de l'app.
  static const Duration _timeout = Duration(seconds: 15);

  /// Timeout court pour la vérification de joignabilité (indicateur rouge/vert
  /// du dialogue de connexion) : on veut une réponse rapide, pas bloquer 15 s.
  static const Duration _probeTimeout = Duration(seconds: 3);

  Map<String, String> _authHeaders(String token) =>
      {'authorization': 'Bearer $token', ..._jsonHeaders};

  /// Crée un compte et renvoie le jeton de session.
  ///
  /// [registrationToken] : exigé si le serveur a un jeton d'inscription
  /// (`REGISTRATION_TOKEN`) ; ignoré sinon.
  Future<String> register(String email, String password,
      {String registrationToken = ''}) async {
    final body = jsonEncode({
      'email': email,
      'password': password,
      if (registrationToken.isNotEmpty) 'registrationToken': registrationToken,
    });
    final res = await _post('api/register', body, const {});
    _requireOk(res, isAuth: true);
    return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
  }

  /// Se connecte et renvoie le jeton de session.
  Future<String> login(String email, String password) async {
    final body = jsonEncode({'email': email, 'password': password});
    final res = await _post('api/login', body, const {});
    _requireOk(res, isAuth: true);
    return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
  }

  /// Récupère le coffre stocké, ou `null` s'il n'y en a pas.
  Future<VaultMeta?> pull(String token) async {
    final res = await _get('api/vault', token);
    if (res.statusCode == 404) return null;
    _requireOk(res, isAuth: true);
    return VaultMeta.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Récupère l'état du coffre stocké **sans le blob**, ou `null` s'il n'y en a
  /// pas.
  ///
  /// La synchro périodique passe par ici : quelques dizaines d'octets suffisent
  /// à savoir s'il faut télécharger l'enveloppe (voir [VaultMetaInfo]).
  Future<VaultMetaInfo?> pullMeta(String token) async {
    final res = await _get('api/vault/meta', token);
    if (res.statusCode == 404) return null;
    _requireOk(res, isAuth: true);
    return VaultMetaInfo.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  /// Pousse le coffre. Renvoie [PushResult] : soit stocké, soit conflit
  /// (le serveur a une version plus récente, renvoyée dans [PushResult.currentBlob]).
  Future<PushResult> push(String token, VaultMeta meta) async {
    final body = jsonEncode(meta.toJson());
    final res = await _put('api/vault', body, _authHeaders(token));
    if (res.statusCode == 409) {
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      throw SyncConflictException(
        'server has a newer vault',
        base64.decode(j['blob'] as String),
      );
    }
    _requireOk(res, isAuth: true);
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    return PushResult(
      stored: j['stored'] as bool,
      version: j['version'] as int,
      timestamp: j['timestamp'] as int,
      checksum: j['checksum'] as String,
    );
  }

  /// Révoque la session courante côté serveur (`DELETE /api/session`).
  ///
  /// À appeler avant d'oublier le jeton : sans cela, « se déconnecter » ne
  /// supprimait que la copie locale, le jeton restant valable jusqu'à son
  /// expiration (24 h) pour qui en avait une copie (sauvegarde, autre profil).
  /// Un 401 est tenu pour « déjà révoqué » (idempotent).
  Future<void> logout(String token) async {
    final res = await _http
        .delete(_uri('api/session'), headers: _authHeaders(token))
        .timeout(_timeout)
        .catchNetwork();
    if (res.statusCode == 401) return;
    _requireOk(res, isAuth: true);
  }

  /// Supprime le compte (et le coffre stocké).
  Future<void> deleteAccount(String token) async {
    final res = await _http
        .delete(_uri('api/account'), headers: _authHeaders(token))
        .timeout(_timeout)
        .catchNetwork();
    _requireOk(res, isAuth: true);
  }

  /// Change le mot de passe du compte. Le serveur vérifie le mot de passe
  /// courant [currentPassword] (un jeton de session volé ne peut donc pas le
  /// changer) et déconnecte les autres sessions ; le jeton courant reste
  /// valide. Lève [SyncAuthException] (401) si le courant est erroné.
  Future<void> changePassword(String token, String currentPassword,
      String newPassword) async {
    final body = jsonEncode({
      'currentPassword': currentPassword,
      'newPassword': newPassword,
    });
    final res = await _post('api/password', body, _authHeaders(token));
    _requireOk(res, isAuth: true);
  }

  /// Vérifie que le serveur est joignable, sans session.
  ///
  /// Toute réponse HTTP (même une 404) prouve que le serveur répond ; une
  /// erreur réseau (refus, timeout, DNS) signifie qu'il est injoignable. Sert
  /// à l'indicateur rouge/vert du dialogue de connexion.
  Future<bool> isReachable() async {
    try {
      // GET sur un endpoint existant : le serveur répond (404 si la méthode ne
      // convient pas), donc il est joignable.
      await _http.get(_uri('api/login')).timeout(_probeTimeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Ferme le client HTTP sous-jacent (libère les connexions).
  void close() => _http.close();

  // --- interne -----------------------------------------------------------

  Future<http.Response> _post(String path, String body, Map<String, String> headers) {
    return _http
        .post(_uri(path), headers: headers, body: body)
        .timeout(_timeout)
        .catchNetwork();
  }

  Future<http.Response> _put(String path, String body, Map<String, String> headers) {
    return _http
        .put(_uri(path), headers: headers, body: body)
        .timeout(_timeout)
        .catchNetwork();
  }

  Future<http.Response> _get(String path, String token) {
    return _http
        .get(_uri(path), headers: _authHeaders(token))
        .timeout(_timeout)
        .catchNetwork();
  }

  void _requireOk(http.Response res, {required bool isAuth}) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    String message;
    try {
      message = (jsonDecode(res.body) as Map<String, dynamic>)['error'] as String? ??
          'HTTP ${res.statusCode}';
    } catch (_) {
      message = 'HTTP ${res.statusCode}';
    }
    if (isAuth && (res.statusCode == 401 || res.statusCode == 403)) {
      throw SyncAuthException(message, res.statusCode);
    }
    throw SyncException(message, res.statusCode);
  }
}

/// Convertit une [ClientException] réseau en [SyncNetworkException].
extension on Future<http.Response> {
  Future<http.Response> catchNetwork() {
    return catchError((Object e) {
      throw SyncNetworkException('réseau : $e');
    });
  }
}
