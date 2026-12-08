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
        SyncVaultLockedException,
        SyncNetworkException,
        isAllowedServerUrl;

/// Checksum d'un blob de coffre : SHA-256 en hexadécimal, ce que attend le
/// champ [VaultMeta.checksum] (et ce que le serveur renvoie tel quel).
///
/// Sert aussi d'identité du blob pour la synchro : deux blobs de checksum
/// identique sont le même contenu, donc rien à pousser.
String vaultChecksum(Uint8List blob) => sha256.convert(blob).toString();

/// Corps d'erreur 423 (`{error, locked_by, expires_at}`) →
/// [SyncVaultLockedException]. Corps non-JSON : message générique.
SyncVaultLockedException vaultLockedFrom(String body) {
  var message = 'vault is locked by another device';
  var lockedBy = '';
  var expiresAt = 0;
  try {
    final j = jsonDecode(body) as Map<String, dynamic>;
    message = j['error'] as String? ?? message;
    lockedBy = j['locked_by'] as String? ?? '';
    expiresAt = (j['expires_at'] as num?)?.toInt() ?? 0;
  } catch (_) {
    /* corps non-JSON : on garde le message générique */
  }
  return SyncVaultLockedException(message,
      lockedBy: lockedBy, expiresAt: expiresAt);
}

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

/// Une version de l'historique du coffre (`GET /api/vault/history`, sans le
/// blob : quelques dizaines d'octets par entrée).
class VaultHistoryEntry {
  const VaultHistoryEntry({
    required this.id,
    required this.version,
    required this.timestamp,
    required this.checksum,
    required this.size,
  });

  final int id;
  final int version;

  /// Millisecondes depuis l'époque (horloge du serveur, à la réception).
  final int timestamp;

  /// SHA-256 hex du blob.
  final String checksum;

  /// Taille du blob en octets.
  final int size;

  factory VaultHistoryEntry.fromJson(Map<String, dynamic> j) =>
      VaultHistoryEntry(
        id: j['id'] as int,
        version: j['version'] as int,
        timestamp: j['timestamp'] as int,
        checksum: j['checksum'] as String,
        size: j['size'] as int? ?? 0,
      );
}

/// Une session de compte (« Vos appareils », `GET /api/sessions`).
///
/// Le jeton lui-même ne voyage jamais : uniquement son id de ligne, son nom
/// d'appareil et ses dates.
class SessionInfo {
  const SessionInfo({
    required this.id,
    required this.label,
    required this.createdAt,
    required this.expiresAt,
    required this.current,
  });

  final int id;

  /// Nom d'appareil fourni au login/register (peut être vide : appareils
  /// anciens ou clients qui n'en envoient pas).
  final String label;

  /// Millisecondes depuis l'époque.
  final int createdAt;
  final int expiresAt;

  /// Vrai pour la session appelante (marquée « Cet appareil » dans l'UI).
  final bool current;

  factory SessionInfo.fromJson(Map<String, dynamic> j) => SessionInfo(
    id: j['id'] as int,
    label: j['label'] as String? ?? '',
    createdAt: (j['created_at'] as num).toInt(),
    expiresAt: (j['expires_at'] as num).toInt(),
    current: j['current'] as bool? ?? false,
  );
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
  ///
  /// [deviceLabel] : nom d'appareil facultatif (≤ 64 caractères) affiché par
  /// « Vos appareils » ; ignoré par les serveurs qui ne le connaissent pas.
  Future<String> register(
    String email,
    String password, {
    String registrationToken = '',
    String deviceLabel = '',
  }) async {
    final res = await _transport.send(
      'POST',
      'api/register',
      body: {
        'email': email,
        'password': password,
        if (registrationToken.isNotEmpty)
          'registrationToken': registrationToken,
        if (deviceLabel.isNotEmpty) 'deviceLabel': deviceLabel,
      },
      // Route anonyme : pas d'en-tête d'authentification. Les en-têtes JSON par
      // défaut de [SyncTransport.send] suffisent — pas besoin de les répéter.
    );
    _requireOk(res);
    return (jsonDecode(res.body) as Map<String, dynamic>)['token'] as String;
  }

  /// Se connecte et renvoie le jeton de session.
  ///
  /// [deviceLabel] : nom d'appareil facultatif (voir [register]).
  Future<String> login(String email, String password,
      {String deviceLabel = ''}) async {
    final res = await _transport.send(
      'POST',
      'api/login',
      body: {
        'email': email,
        'password': password,
        if (deviceLabel.isNotEmpty) 'deviceLabel': deviceLabel,
      },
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

  /// Acquiert le verrou de push (protocole `lock → pull → push → unlock`).
  ///
  /// Renvoie la date d'expiration (ms epoch) du verrou acquis. Lève
  /// [SyncVaultLockedException] (423) si un autre appareil le tient :
  /// [SyncVaultLockedException.lockedBy] est alors son label de session.
  Future<int> lockVault(String token) async {
    final res = await _send('POST', 'api/vault/lock', token);
    if (res.statusCode == 423) throw vaultLockedFrom(res.body);
    _requireOk(res);
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    return j['expires_at'] as int;
  }

  /// Libère le verrou de push de la session appelante (idempotent côté
  /// serveur : appelable même si le push l'a déjà libéré, ou si le verrou a
  /// déjà expiré).
  Future<void> unlockVault(String token) async {
    final res = await _send('DELETE', 'api/vault/lock', token);
    if (res.statusCode == 401) return; // jeton perdu : le TTL libérera
    _requireOk(res);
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
    if (res.statusCode == 423) {
      throw vaultLockedFrom(res.body);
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

  /// Historique des versions du coffre, du plus récent au plus ancien,
  /// **ou `null` si le serveur ne prend pas en charge l'historique** (404 sur
  /// la route : serveur ancien — l'app masque alors l'écran « Historique »).
  Future<List<VaultHistoryEntry>?> vaultHistory(String token) async {
    final res = await _send('GET', 'api/vault/history', token);
    if (res.statusCode == 404) return null;
    _requireOk(res);
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    return [
      for (final e in j['entries'] as List)
        VaultHistoryEntry.fromJson(e as Map<String, dynamic>),
    ];
  }

  /// Télécharge le blob d'une version de l'historique (ou `null` si id
  /// inconnu). Utile pour un futur « prévisualiser avant restauration ».
  Future<VaultMeta?> vaultHistoryEntry(String token, int id) async {
    final res = await _send('GET', 'api/vault/history/$id', token);
    if (res.statusCode == 404) return null;
    _requireOk(res);
    return VaultMeta.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Restaure une version de l'historique comme coffre courant. Renvoie les
  /// métriques de la version courante après restauration, **ou `null` si
  /// l'id est inconnu** (404). Lève [SyncVaultLockedException] (423) si un
  /// autre appareil tient le verrou de push — la restauration est soumise au
  /// même protocole que `PUT /api/vault`.
  Future<VaultMetaInfo?> restoreVault(String token, int id) async {
    final res = await _send('PUT', 'api/vault/history/$id/restore', token);
    if (res.statusCode == 404) return null;
    if (res.statusCode == 423) throw vaultLockedFrom(res.body);
    _requireOk(res);
    return VaultMetaInfo.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Sessions du compte (« Vos appareils »), **ou `null` si le serveur ne
  /// prend pas en charge la gestion des sessions** (404 : serveur ancien).
  Future<List<SessionInfo>?> sessions(String token) async {
    final res = await _send('GET', 'api/sessions', token);
    if (res.statusCode == 404) return null;
    _requireOk(res);
    final j = jsonDecode(res.body) as Map<String, dynamic>;
    return [
      for (final s in j['sessions'] as List)
        SessionInfo.fromJson(s as Map<String, dynamic>),
    ];
  }

  /// Révoque une session par id. Renvoie `false` si l'id est inconnu (404 —
  /// déjà révoquée, ou pas une session de ce compte : pas d'oracle).
  Future<bool> revokeSession(String token, int id) async {
    final res = await _send('DELETE', 'api/sessions/$id', token);
    if (res.statusCode == 404) return false;
    _requireOk(res);
    return true;
  }

  /// Renomme une session par id (`PUT /api/sessions/{id}`, corps
  /// `{label}`) — pour identifier un appareil avant de le révoquer.
  /// Renvoie `false` si l'id est inconnu (404 : pas une session de ce
  /// compte, ou serveur ancien qui ne connaît pas la route).
  Future<bool> renameSession(String token, int id, String label) async {
    final res = await _send(
      'PUT',
      'api/sessions/$id',
      token,
      body: {'label': label},
    );
    if (res.statusCode == 404) return false;
    _requireOk(res);
    return true;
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
