import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'http_transport.dart';

/// Vocabulaire d'erreur et validation d'URL : elles vivent dans le transport
/// (partagées avec [GroupClient]) mais [SyncClient] reste le point d'entrée
/// que connaît le reste de l'app — pas besoin de réécrire les imports.
export 'http_transport.dart'
    show
        SyncException,
        SyncAuthException,
        SyncConflictException,
        SyncNetworkException,
        isAllowedServerUrl;

/// Checksum d'un blob de coffre : SHA-256 en hexadécimal, ce que attend le
/// champ [VaultMeta.checksum] (et ce que le serveur renvoie tel quel).
///
/// Sert aussi d'identité du blob pour la synchro : deux blobs de checksum
/// identique sont le même contenu, donc rien à pousser.
String vaultChecksum(Uint8List blob) => sha256.convert(blob).toString();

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

/// Client HTTP du serveur de synchronisation.
///
/// Ne fait que parler à l'API (register/login/push/pull). L'orchestration
/// (quand pusher/puller, conflits) est dans [SyncService].
class SyncClient {
  SyncClient(String serverUrl, {http.Client? httpClient})
    : _transport = SyncTransport(serverUrl, httpClient: httpClient);

  /// URL, en-têtes, timeout et traduction des erreurs : voir [SyncTransport].
  final SyncTransport _transport;

  String get serverUrl => _transport.serverUrl;

  /// Le coffre de ce compte répond 401 **et** 403 sur un jeton refusé : les
  /// deux doivent devenir [SyncAuthException] pour que l'UI propose de
  /// ressaisir le mot de passe serveur. (Pas [GroupClient] : là, 403 veut dire
  /// « vous n'êtes plus membre », pas « jeton faux ».)
  static const Set<int> _authStatuses = {401, 403};

  /// Timeout court de [isReachable] : l'indicateur rouge/vert du dialogue de
  /// connexion doit trancher vite, pas attendre les 15 s du timeout normal.
  static const Duration _probeTimeout = Duration(seconds: 3);

  /// Requête authentifiée par le jeton de session.
  Future<http.Response> _send(
    String method,
    String path,
    String token, {
    Map<String, dynamic>? body,
  }) => _transport.send(
    method,
    path,
    body: body,
    headers: SyncTransport.authHeaders(token),
  );

  void _requireOk(http.Response res) =>
      _transport.requireOk(res, authStatuses: _authStatuses);

  /// Crée un compte et renvoie le jeton de session.
  ///
  /// [registrationToken] : exigé si le serveur a un jeton d'inscription
  /// (`REGISTRATION_TOKEN`) ; ignoré sinon.
  Future<String> register(
    String email,
    String password, {
    String registrationToken = '',
  }) async {
    final res = await _transport.send(
      'POST',
      'api/register',
      body: {
        'email': email,
        'password': password,
        if (registrationToken.isNotEmpty)
          'registrationToken': registrationToken,
      },
      // Route anonyme : pas d'en-tête d'authentification. Les en-têtes JSON par
      // défaut de [SyncTransport.send] suffisent — pas besoin de les répéter.
    );
    _requireOk(res);
    return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
  }

  /// Se connecte et renvoie le jeton de session.
  Future<String> login(String email, String password) async {
    final res = await _transport.send(
      'POST',
      'api/login',
      body: {'email': email, 'password': password},
      // Route anonyme : pas d'en-tête d'authentification (voir [register]).
    );
    _requireOk(res);
    return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
  }

  /// Récupère le coffre stocké, ou `null` s'il n'y en a pas.
  Future<VaultMeta?> pull(String token) async {
    final res = await _send('GET', 'api/vault', token);
    if (res.statusCode == 404) return null;
    _requireOk(res);
    return VaultMeta.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Récupère l'état du coffre stocké **sans le blob**, ou `null` s'il n'y en a
  /// pas.
  ///
  /// La synchro périodique passe par ici : quelques dizaines d'octets suffisent
  /// à savoir s'il faut télécharger l'enveloppe (voir [VaultMetaInfo]).
  Future<VaultMetaInfo?> pullMeta(String token) async {
    final res = await _send('GET', 'api/vault/meta', token);
    if (res.statusCode == 404) return null;
    _requireOk(res);
    return VaultMetaInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Pousse le coffre. Renvoie [PushResult] : soit stocké, soit conflit
  /// (le serveur a une version plus récente, renvoyée dans [PushResult.currentBlob]).
  Future<PushResult> push(String token, VaultMeta meta) async {
    final res = await _send('PUT', 'api/vault', token, body: meta.toJson());
    if (res.statusCode == 409) {
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      throw SyncConflictException(
        'server has a newer vault',
        base64.decode(j['blob'] as String),
      );
    }
    _requireOk(res);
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
    final res = await _send('DELETE', 'api/session', token);
    if (res.statusCode == 401) return;
    _requireOk(res);
  }

  /// Supprime le compte (et le coffre stocké).
  Future<void> deleteAccount(String token) async {
    final res = await _send('DELETE', 'api/account', token);
    _requireOk(res);
  }

  /// Change le mot de passe du compte. Le serveur vérifie le mot de passe
  /// courant [currentPassword] (un jeton de session volé ne peut donc pas le
  /// changer) et déconnecte les autres sessions ; le jeton courant reste
  /// valide. Lève [SyncAuthException] (401) si le courant est erroné.
  Future<void> changePassword(
    String token,
    String currentPassword,
    String newPassword,
  ) async {
    final res = await _send(
      'POST',
      'api/password',
      token,
      body: {'currentPassword': currentPassword, 'newPassword': newPassword},
    );
    _requireOk(res);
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
      await _transport.send(
        'GET',
        'api/login',
        headers: const {},
        requestTimeout: _probeTimeout,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Ferme le client HTTP sous-jacent (libère les connexions).
  void close() => _transport.close();
}
