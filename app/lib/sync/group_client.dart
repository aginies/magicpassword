import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'sync_client.dart';

/// Groupe de partage, vu du client : id **serveur**, nom, rôle de l'utilisateur
/// courant et version de clé annoncée (`key_version`, incrémentée à chaque
/// révocation — voir `GroupKeyCode` dans le cœur).
class ShareGroup {
  const ShareGroup({
    required this.id,
    required this.name,
    required this.keyVersion,
    required this.role,
  });

  final int id;
  final String name;
  final int keyVersion;

  /// `owner` (peut ajouter/retirer des membres, faire tourner la clé) ou
  /// `member` (lit et écrit les entrées).
  final String role;

  bool get isOwner => role == 'owner';

  factory ShareGroup.fromJson(Map<String, dynamic> j) => ShareGroup(
        id: j['id'] as int,
        name: j['name'] as String,
        keyVersion: j['key_version'] as int,
        role: j['role'] as String,
      );

  @override
  bool operator ==(Object other) =>
      other is ShareGroup &&
      other.id == id &&
      other.name == name &&
      other.keyVersion == keyVersion &&
      other.role == role;

  @override
  int get hashCode => Object.hash(id, name, keyVersion, role);
}

/// Membre d'un groupe (`user_id` est l'id serveur, utilisé pour révoquer).
class ShareGroupMember {
  const ShareGroupMember({
    required this.userId,
    required this.email,
    required this.role,
  });

  final int userId;
  final String email;
  final String role;

  bool get isOwner => role == 'owner';

  factory ShareGroupMember.fromJson(Map<String, dynamic> j) => ShareGroupMember(
        userId: j['user_id'] as int,
        email: j['email'] as String,
        role: j['role'] as String,
      );
}

/// Détail d'un groupe : métadonnées + liste des membres.
class ShareGroupDetail extends ShareGroup {
  const ShareGroupDetail({
    required super.id,
    required super.name,
    required super.keyVersion,
    required super.role,
    required this.members,
  });

  final List<ShareGroupMember> members;

  factory ShareGroupDetail.fromJson(Map<String, dynamic> j) => ShareGroupDetail(
        id: j['id'] as int,
        name: j['name'] as String,
        keyVersion: j['key_version'] as int,
        role: j['role'] as String,
        members: [
          for (final m in (j['members'] as List? ?? const []))
            ShareGroupMember.fromJson(m as Map<String, dynamic>),
        ],
      );
}

/// Client HTTP des groupes de partage.
///
/// Miroir de [SyncClient] pour les sept routes `api/groups…` : mêmes
/// exceptions ([SyncAuthException], [SyncConflictException],
/// [SyncNetworkException]), même validation d'URL (https exigé). Il parle au
/// **même serveur** avec le **même jeton** que la synchronisation du coffre.
///
/// Le serveur ne connaît ni la clé de groupe `K_g` ni le contenu des entrées :
/// le blob est le coffre KDBX déjà chiffré côté client.
class GroupClient {
  GroupClient(String serverUrl, {required this.token, http.Client? httpClient})
    : serverUrl = _normalize(serverUrl),
      _http = httpClient ?? http.Client();

  final String serverUrl;

  /// Jeton Bearer de la session de sync.
  final String token;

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

  /// Timeout par requête : un serveur injoignable ne doit pas figer l'écran
  /// Groupes (même valeur que [SyncClient]).
  static const Duration _timeout = Duration(seconds: 15);

  Map<String, String> get _headers => {
        'authorization': 'Bearer $token',
        'content-type': 'application/json',
        'accept': 'application/json',
      };

  /// Groupes dont l'utilisateur est membre.
  Future<List<ShareGroup>> list() async {
    final res = await _send('GET', 'api/groups');
    _requireOk(res);
    final list = jsonDecode(res.body) as List<dynamic>;
    return [for (final g in list) ShareGroup.fromJson(g as Map<String, dynamic>)];
  }

  /// Crée un groupe et renvoie son id (le créateur en est `owner`).
  Future<int> create(String name) async {
    final res = await _send('POST', 'api/groups', body: {'name': name});
    _requireOk(res);
    return (jsonDecode(res.body) as Map<String, dynamic>)['id'] as int;
  }

  /// Détail d'un groupe (dont la liste des membres) — membres seulement.
  Future<ShareGroupDetail> detail(int groupId) async {
    final res = await _send('GET', 'api/groups/$groupId');
    _requireOk(res);
    return ShareGroupDetail.fromJson(
        jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// Ajoute [email] au groupe (`owner` uniquement). Le membre doit avoir la clé
  /// `K_g` **avant** (elle passe par QR, jamais par le serveur).
  Future<void> addMember(int groupId, String email) async {
    final res = await _send('POST', 'api/groups/$groupId/members',
        body: {'email': email});
    _requireOk(res);
  }

  /// Retire un membre (`owner`), ou quitte le groupe si [userId] est le sien.
  /// Le serveur incrémente alors `key_version` : la clé doit être changée par
  /// le propriétaire, sinon le partant garderait une copie utilisable.
  Future<void> removeMember(int groupId, int userId) async {
    final res = await _send('DELETE', 'api/groups/$groupId/members/$userId');
    _requireOk(res);
  }

  /// Blob du groupe, ou `null` s'il n'a jamais été poussé.
  Future<VaultMeta?> pullVault(int groupId) async {
    final res = await _send('GET', 'api/groups/$groupId/vault');
    if (res.statusCode == 404) return null;
    _requireOk(res);
    return VaultMeta.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  /// État du blob du groupe **sans le blob** (voir [VaultMetaInfo]).
  ///
  /// La synchro d'un groupe passe par ici : « pull d'abord, push ensuite »
  /// n'a besoin que du timestamp serveur pour savoir s'il faut télécharger.
  Future<VaultMetaInfo?> pullVaultMeta(int groupId) async {
    final res = await _send('GET', 'api/groups/$groupId/vault/meta');
    if (res.statusCode == 404) return null;
    _requireOk(res);
    return VaultMetaInfo.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  /// Pousse le blob du groupe et renvoie l'état serveur résultant
  /// (version/timestamp/checksum) — le timestamp est **assigné par le
  /// serveur** (horloge serveur, monotone), pas celui du client : le base
  /// local doit l'adopter, sinon la synchro suivante croirait à tort que le
  /// serveur est plus récent (conflit fantôme quand l'horloge du membre est
  /// en retard sur celle du serveur).
  /// Lève [SyncConflictException] (avec le blob du serveur) si le serveur a
  /// une version plus récente (serveurs anciens, qui se fient à l'horloge
  /// client).
  Future<VaultMetaInfo> pushVault(int groupId, VaultMeta meta) async {
    final res =
        await _send('PUT', 'api/groups/$groupId/vault', body: meta.toJson());
    if (res.statusCode == 409) {
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      throw SyncConflictException(
        'le groupe a été modifié ailleurs',
        Uint8List.fromList(base64.decode(j['blob'] as String)),
      );
    }
    _requireOk(res);
    return VaultMetaInfo.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  void close() => _http.close();

  // --- interne -----------------------------------------------------------

  Future<http.Response> _send(String method, String path,
      {Map<String, dynamic>? body}) async {
    final request = http.Request(method, _uri(path))..headers.addAll(_headers);
    if (body != null) request.body = jsonEncode(body);
    try {
      final streamed = await _http.send(request).timeout(_timeout);
      return await http.Response.fromStream(streamed);
    } on SyncException {
      rethrow;
    } catch (e) {
      throw SyncNetworkException('réseau : $e');
    }
  }

  /// `401` = jeton refusé (session expirée, autre compte) → [SyncAuthException].
  ///
  /// Un `403` n'est **pas** une panne d'authentification : le serveur le
  /// renvoie pour « pas membre » / « pas propriétaire ». Il remonte donc en
  /// [SyncException] (le contrôleur le traduit en `notMember` / `server`).
  void _requireOk(http.Response res) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    String message;
    try {
      message = (jsonDecode(res.body) as Map<String, dynamic>)['error']
              as String? ??
          'HTTP ${res.statusCode}';
    } catch (_) {
      message = 'HTTP ${res.statusCode}';
    }
    if (res.statusCode == 401) {
      throw SyncAuthException(message, res.statusCode);
    }
    throw SyncException(message, res.statusCode);
  }
}
