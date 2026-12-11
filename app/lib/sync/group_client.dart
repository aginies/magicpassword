import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'http_transport.dart';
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

  /// Encodage symétrique de [fromJson] : le cache local de la liste des
  /// groupes (`GroupCache`) le serialise tel quel.
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'key_version': keyVersion,
        'role': role,
      };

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

/// Sceau de `K_g` déposé par **un autre appareil du même compte**.
///
/// Le blob est opaque pour le serveur comme pour ce client : il est scellé
/// avec la clé du coffre personnel de l'utilisateur (`GroupKeySeal` dans
/// `core`), seul un appareil capable d'ouvrir ce coffre peut le lire.
/// [keyVersion] est la version de clé du groupe au moment du dépôt (le
/// serveur purge les sceaux périmés après une rotation).
class SealedGroupKey {
  const SealedGroupKey({required this.keyVersion, required this.sealedKey});

  final int keyVersion;
  final Uint8List sealedKey;

  factory SealedGroupKey.fromJson(Map<String, dynamic> j) => SealedGroupKey(
        keyVersion: j['key_version'] as int,
        sealedKey: base64.decode(j['sealed_key'] as String),
      );
}

/// Client HTTP des groupes de partage.
///
/// Miroir de [SyncClient] pour les routes `api/groups…` : même
/// transport ([SyncTransport]), donc mêmes exceptions
/// ([SyncAuthException], [SyncConflictException], [SyncNetworkException]) et
/// même validation d'URL (https exigé). Il parle au **même serveur** avec le
/// **même jeton** que la synchronisation du coffre.
///
/// Le serveur ne connaît ni la clé de groupe `K_g` ni le contenu des entrées :
/// le blob est le coffre KDBX déjà chiffré côté client.
class GroupClient {
  GroupClient(String serverUrl, {required this.token, http.Client? httpClient})
    : _transport = SyncTransport(serverUrl, httpClient: httpClient);

  /// URL, en-têtes, timeout et traduction des erreurs : voir [SyncTransport].
  final SyncTransport _transport;

  String get serverUrl => _transport.serverUrl;

  /// Jeton Bearer de la session de sync.
  final String token;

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

  /// Sceau de `K_g` de l'appelant, ou `null` s'il n'en a jamais déposé (ou si
  /// la clé du groupe a tourné depuis : le serveur purge les sceaux périmés).
  ///
  /// C'est ce qui évite de rescanner le QR sur chaque appareil du compte.
  Future<SealedGroupKey?> pullKey(int groupId) async {
    final res = await _send('GET', 'api/groups/$groupId/key');
    if (res.statusCode == 404) return null;
    _requireOk(res);
    return SealedGroupKey.fromJson(
      jsonDecode(res.body) as Map<String, dynamic>,
    );
  }

  /// Dépose (ou remplace) le sceau de [sealedKey] pour la version
  /// [keyVersion] de la clé du groupe [groupId].
  ///
  /// Un `409` (version périmée côté serveur : une rotation a eu lieu ailleurs)
  /// n'est pas une erreur : le sceau serait inutilisable, on ne le dépose
  /// simplement pas.
  Future<void> pushKey(
    int groupId,
    int keyVersion,
    Uint8List sealedKey,
  ) async {
    final res = await _send(
      'PUT',
      'api/groups/$groupId/key',
      body: {
        'key_version': keyVersion,
        'sealed_key': base64.encode(sealedKey),
      },
    );
    if (res.statusCode == 409) return;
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

  void close() => _transport.close();

  // --- interne -----------------------------------------------------------

  /// Requête authentifiée par le jeton de la session de sync.
  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) => _transport.send(
    method,
    path,
    body: body,
    headers: SyncTransport.authHeaders(token),
  );

  /// `401` = jeton refusé (session expirée, autre compte) → [SyncAuthException].
  ///
  /// Un `403` n'est **pas** une panne d'authentification : le serveur le
  /// renvoie pour « pas membre » / « pas propriétaire ». Il remonte donc en
  /// [SyncException] (le contrôleur le traduit en `notMember` / `server`).
  /// D'où le jeu réduit à `{401}`, celui de [SyncClient] étant `{401, 403}`.
  void _requireOk(http.Response res) => _transport.requireOk(res);
}
