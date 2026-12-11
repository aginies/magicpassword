import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../sync/group_client.dart';
import 'vault_storage_io.dart'
    show linuxDataDirFrom, restrictVaultFilePermissions;

/// Cache local des groupes de partage, pour la **lecture hors ligne**.
///
/// Un groupe est un coffre KDBX chiffré de bout en bout sous `K_g` — la même
/// clé que celle qui vit **déjà** dans le keystore de la plateforme
/// (`group.<id>.key`). Mémoriser le blob sur disque n'ajoute donc aucun
/// secret nouveau à la portée d'un attaquant : sans `K_g`, le fichier est
/// opaque. Les fichiers sont restreints à `0600` (défense en profondeur,
/// comme le coffre personnel).
///
/// Contenu (sous-répertoire `groups/` du dossier de données de l'app) :
///
/// ```
/// list.json             { "syncedAt": <ms>, "groups": [ ShareGroup ] }
/// group_<id>.mpvault    dernier blob connu (coffre chiffré)
/// group_<id>.meta.json  { "version", "timestamp", "checksum",
///                         "cachedAt" } — état serveur + date de copie
/// ```
///
/// La **méta** est portante, pas décorative : le serveur ne rejette pas les
/// pushes obsolètes des groupes (dernier écrivain gagne), la détection de
/// conflit est faite côté client par la comparaison « pull d'abord »
/// (`GroupController.saveGroup`) — qui a besoin du dernier timestamp serveur
/// connu. Un blob sans méta (écriture partielle) doit conduire à un conflit
/// conservateur, jamais à un écrasement aveugle.
///
/// Toutes les opérations sont **best effort** : une panne disque ne doit pas
/// faire échouer une opération de groupe qui, elle, a réussi (ou échoué pour
/// sa propre raison). Les lectures renvoient `null` sur fichier absent ou
/// corrompu ; les écritures avalent l'exception.
class GroupCache {
  GroupCache(this._dir);

  final Directory _dir;

  /// Chemin du répertoire de cache (les tests l'inspectent).
  String get path => _dir.path;

  static const String _listFile = 'list.json';

  /// Cache à l'emplacement par défaut : sous-répertoire `groups/` du dossier
  /// de données de l'app — la même résolution que le coffre personnel
  /// (`~/.local/share/magicpassword` sous Linux, Documents de l'application
  /// ailleurs).
  static Future<GroupCache> defaultDir() async {
    final candidates = <String>[
      if (Platform.isLinux) ?linuxDataDirFrom(Platform.environment),
      ?await _documentsDirPath(),
      Directory.current.path,
    ];
    for (final dir in candidates) {
      try {
        final d = Directory(p.join(dir, 'groups'));
        d.createSync(recursive: true);
        return GroupCache(d);
      } catch (_) {
        // Répertoire non créable → candidat suivant.
      }
    }
    return GroupCache(
      Directory(p.join(Directory.current.path, 'groups')),
    );
  }

  String get _listPath => p.join(_dir.path, _listFile);

  String _blobPath(int groupId) => p.join(_dir.path, 'group_$groupId.mpvault');

  String _metaPath(int groupId) => p.join(_dir.path, 'group_$groupId.meta.json');

  /// Liste des groupes vue au dernier succès de synchro, avec l'horodatage
  /// de cette synchro — ou `null` si rien n'est en cache (ou fichier
  /// corrompu : on traite le cache comme vide, jamais comme une erreur).
  Future<({int syncedAt, List<ShareGroup> groups})?> loadList() async {
    try {
      final file = File(_listPath);
      if (!await file.exists()) return null;
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      return (
        syncedAt: j['syncedAt'] as int,
        groups: [
          for (final g in (j['groups'] as List? ?? const []))
            ShareGroup.fromJson(g as Map<String, dynamic>),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  /// Mémoire de la liste courante (après chaque [refresh] réussi).
  Future<void> saveList(List<ShareGroup> groups) async {
    try {
      await _writeFile(
        _listPath,
        Uint8List.fromList(utf8.encode(jsonEncode({
          'syncedAt': DateTime.now().millisecondsSinceEpoch,
          'groups': [for (final g in groups) g.toJson()],
        }))),
      );
    } catch (_) {
      // Best effort : voir la doc de la classe.
    }
  }

  /// Dernier blob connu du groupe [groupId], ou `null`.
  Future<Uint8List?> loadBlob(int groupId) async {
    try {
      final file = File(_blobPath(groupId));
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// Dernier état serveur connu du blob (sans le blob lui-même — voir la doc
  /// de la classe), ou `null`. [cachedAt] est l'horodatage de la copie locale
  /// (affiché par le bandeau « lecture seule ») : `null` pour les méta écrites
  /// avant l'ajout du champ (on ne perd pas la méta pour autant).
  Future<({int version, int timestamp, String checksum, int? cachedAt})?>
      loadMeta(int groupId) async {
    try {
      final file = File(_metaPath(groupId));
      if (!await file.exists()) return null;
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final cachedAt = j['cachedAt'];
      return (
        version: j['version'] as int,
        timestamp: j['timestamp'] as int,
        checksum: j['checksum'] as String,
        cachedAt: cachedAt is int ? cachedAt : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Mémoire du blob et de son état serveur (après ouverture/sauvegarde
  /// réussie). Le blob part **avant** la méta : une écriture coupée en plein
  /// milieu laisse au pire un blob sans méta — le cas que le contrôleur
  /// traite de façon conservatrice (conflit, pas écrasement).
  Future<void> saveBlob(
    int groupId,
    Uint8List blob,
    int version,
    int timestamp,
    String checksum,
  ) async {
    try {
      await _writeFile(_blobPath(groupId), blob);
      await _writeFile(
        _metaPath(groupId),
        Uint8List.fromList(utf8.encode(jsonEncode({
          'version': version,
          'timestamp': timestamp,
          'checksum': checksum,
          // Date de la copie locale : le bandeau « lecture seule » de
          // l'écran l'affiche (plus parlant que la date de synchro de la
          // liste, qui peut précéder ou suivre la copie du blob).
          'cachedAt': DateTime.now().millisecondsSinceEpoch,
        }))),
      );
    } catch (_) {
      // Best effort : voir la doc de la classe.
    }
  }

  /// Supprime les fichiers du groupe [groupId] (sortie du groupe, suppression).
  Future<void> deleteGroup(int groupId) async {
    for (final path in [_blobPath(groupId), _metaPath(groupId)]) {
      try {
        File(path).deleteSync();
      } catch (_) {
        // Fichier absent ou non supprimable : sans conséquence.
      }
    }
  }

  /// Supprime les fichiers des groupes disparus de la liste serveur : [keepIds]
  /// est l'ensemble des ids encore présents dans la liste fraîchement
  /// synchronisée. Un groupe supprimé par le propriétaire (ou quitté d'un
  /// autre appareil) ne laisse pas de blob orphelin sur disque.
  Future<void> prune(Set<int> keepIds) async {
    try {
      if (!await _dir.exists()) return;
      for (final entity in await _dir.list().toList()) {
        final name = p.basename(entity.path);
        if (!name.startsWith('group_')) continue;
        final isBlob = name.endsWith('.mpvault');
        final isMeta = name.endsWith('.meta.json');
        if (!isBlob && !isMeta) continue;
        final idPart = name.substring(
          'group_'.length,
          name.length - (isBlob ? '.mpvault'.length : '.meta.json'.length),
        );
        final id = int.tryParse(idPart);
        if (id == null || keepIds.contains(id)) continue;
        try {
          File(entity.path).deleteSync();
        } catch (_) {
          // Non supprimable : sans conséquence (la prochaine synchro
          // retentera).
        }
      }
    } catch (_) {
      // Best effort : voir la doc de la classe.
    }
  }

  /// Vide tout le cache (déconnexion, suppression du compte) : aucun fichier
  /// orphelin ne doit survivre au départ d'un compte.
  Future<void> clear() async {
    try {
      if (await _dir.exists()) await _dir.delete(recursive: true);
    } catch (_) {
      // Best effort : voir la doc de la classe.
    }
  }

  /// Écriture + resserrement des droits (`0600`), dans le répertoire de
  /// cache créé au besoin.
  Future<void> _writeFile(String path, Uint8List bytes) async {
    _dir.createSync(recursive: true);
    final file = File(path);
    await file.writeAsBytes(bytes, flush: true);
    restrictVaultFilePermissions(path);
  }

  /// Dossier Documents de l'application (repli non-Linux), avec le même
  /// garde-fou que le coffre personnel : `path_provider_linux` ≥ 2.2 lève si
  /// `xdg-user-dir` manque, repli `~/Documents` sans le créer.
  static Future<String?> _documentsDirPath() async {
    try {
      return (await getApplicationDocumentsDirectory()).path;
    } catch (_) {
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return null;
      return p.join(home, 'Documents');
    }
  }
}
