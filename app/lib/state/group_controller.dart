import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import '../storage/group_cache.dart';
import '../sync/group_client.dart';
import '../sync/sync_client.dart';
import '../sync/sync_credentials.dart';
import 'failure.dart';
import 'vault_controller.dart' show EntryDraft;

/// Contrôleur des **groupes de partage** (plan « partage v2 »).
///
/// Un groupe est un coffre KDBX partagé : un blob chiffré, une version, un
/// checksum — le même protocole que le coffre personnel. La clé du groupe
/// (`K_g`) ne transite jamais par le serveur **en clair** : elle arrive par un
/// QR/code ([GroupKeyCode]) et reste **en mémoire** quand le groupe est ouvert
/// (persistée uniquement dans le keystore de la plateforme, [SecretStore]).
///
/// ## Plusieurs appareils, un seul QR
///
/// Un appareil qui possède `K_g` dépose sur le serveur un **sceau**
/// ([GroupKeySeal]) : la clé chiffrée sous la clé KDF du coffre personnel de
/// l'utilisateur. Ses autres appareils — qui ouvrent ce même coffre — la
/// retrouvent ainsi sans rescanner le QR, et le serveur ne lit toujours rien
/// (voir [_publishSeal] / [_unsealedCode]).
///
/// Cycle de vie :
/// - [refresh] : liste des groupes du compte ;
/// - [createGroup] : crée le groupe côté serveur, génère `K_g`, crée et pousse
///   le coffre vide ;
/// - [join] : importe un code de partage (le propriétaire a déjà ajouté le
///   compte comme membre) ;
/// - [open] / [closeGroup] : ouvre le coffre du groupe (pull du blob) ;
/// - [shareEntry] : copie une entrée personnelle dans le coffre du groupe ;
/// - [saveGroup] : « pull d'abord, push ensuite » (le plus récent gagne) ;
/// - [removeMember] : révocation **et** rotation de clé (nouvelle `K_g`, coffre
///   ré-encrypté, code de partage réédité côté propriétaire).
class GroupController extends ChangeNotifier {
  GroupController({
    required this._clientFactory,
    this._selfEmail,
    this._vaultKey,
    SecretStore? store,
    this._config = groupVaultConfig,
    this._onGroupsSynced,
    this._cache,
  }) : _store = store ?? const KeystoreSecretStore();

  /// Paramètres KDF des coffres de groupe.
  ///
  /// Leur « mot de passe » n'est pas une phrase humaine mais `hex(K_g)`, une
  /// clé aléatoire de 256 bits : Argon2 n'a aucune phrase à ralentir, la force
  /// brute est déjà hors d'atteinte (2^256). Les paramètres du coffre personnel
  /// (128 Mio × 2, ≈1 s) ne protégeraient donc rien ici et se paieraient à
  /// **chaque** ouverture de groupe : 8 Mio × 1 (le minimum du format, ≈30 ms)
  /// suffit. Les paramètres réels sont relus dans l'en-tête du blob, les
  /// groupes existants (créés avec 128 Mio) restent ouvrables tels quels.
  static const VaultConfig groupVaultConfig = VaultConfig(
    kdfMemoryKiB: 8 * 1024,
    kdfIterations: 1,
  );

  final GroupClient? Function() _clientFactory;
  final String? Function()? _selfEmail;
  final SecretStore _store;
  final VaultConfig _config;

  /// Clé KDF du coffre personnel déverrouillé (`VaultController.keyMaterial`),
  /// `null` quand il est verrouillé : c'est elle qui scelle/descelle `K_g`
  /// pour les autres appareils du compte.
  final Uint8List? Function()? _vaultKey;

  /// Rappel après chaque rechargement réussi de la liste des groupes, avec
  /// les noms des groupes actuellement connus. Le coffre personnel s'en sert
  /// pour purger les tags `partagé:<groupe>` devenus orphelins (groupe supprimé
  /// ou quitté) — voir `VaultController.pruneSharedTags`.
  final Future<void> Function(Set<String> groupNames)? _onGroupsSynced;

  /// Cache local des groupes (lecture hors ligne), `null` dans les tests qui
  /// n'en veulent pas (comportement d'origine, sans disque).
  final GroupCache? _cache;

  /// Sceaux déjà déposés pendant la session (`'<groupId>:v<version>'`) : une
  /// ouverture de groupe ne repousse pas le même blob à chaque fois.
  final Set<String> _publishedSeals = {};

  /// Préfixe des clés de `K_g` dans le keystore (`group.<id>.key`).
  static const String _keyPrefix = 'group.';

  /// `K_g` de la session (id de groupe → code), en plus du keystore.
  ///
  /// Deux raisons : le **créateur** d'un groupe en possède la clé par
  /// construction (il vient de la générer — la redemander serait absurde), et
  /// un keystore momentanément indisponible (trousseau Linux verrouillé,
  /// `flutter_secure_storage` qui répond `null`) ne doit pas transformer
  /// « ouvrir mon groupe » en « rescanner le QR ». La mémoire est vidée au
  /// [dispose] : au pire on rescanne, on ne perd pas de secret.
  final Map<int, GroupKeyCode> _sessionKeys = {};

  List<ShareGroup> _groups = const [];
  ShareGroupDetail? _active;
  GroupKeyCode? _key;
  UnlockedVault? _vault;
  VaultMeta? _base;
  GroupClient? _client;
  bool _busy = false;

  /// `true` quand la liste affichée est la copie locale du dernier succès de
  /// synchro (le rechargement a échoué : réseau coupé, session expirée…).
  bool _listFromCache = false;

  /// Horodatage de la synchro qui a produit la copie locale de la liste.
  DateTime? _listSyncedAt;

  /// `true` quand le coffre ouvert provient de la copie locale (ouverture
  /// hors ligne) : lecture seule, les écritures exigent le serveur.
  bool _openedFromCache = false;

  /// Horodatage de la copie locale du coffre ouvert (voir
  /// [openedFromCacheAt]) : vient de la méta du cache.
  DateTime? _openedFromCacheAt;

  /// `true` après [dispose] : une notification reportée à la fin de la frame
  /// ne doit pas être émise sur un contrôleur détruit.
  bool _disposed = false;

  /// Groupes dont le compte est membre (vide avant le premier [refresh]).
  List<ShareGroup> get groups => List.unmodifiable(_groups);

  /// Groupe ouvert (détail + membres), `null` si aucun.
  ShareGroupDetail? get activeGroup => _active;

  /// `true` quand le coffre du groupe est déverrouillé en mémoire.
  bool get isGroupOpen => _active != null && _vault != null;

  /// `true` quand la liste affichée est la **copie locale** du dernier succès
  /// de synchro (le rechargement a échoué) : l'écran la signale avec un
  /// bandeau « périmée » plutôt que de la présenter comme à jour.
  bool get listFromCache => _listFromCache;

  /// Horodatage de la synchro qui a produit la copie locale de la liste,
  /// `null` quand la liste vient du serveur (ou qu'il n'y a pas de copie).
  DateTime? get listSyncedAt => _listSyncedAt;

  /// `true` quand le coffre ouvert provient de la **copie locale**
  /// (ouverture hors ligne) : l'écran l'affiche en bandeau « lecture seule ».
  bool get openedFromCache => _openedFromCache;

  /// Horodatage de la **copie locale** du coffre ouvert (méta du cache) : le
  /// bandeau « lecture seule » l'affiche. `null` sans méta (écriture
  /// partielle) ou pour une méta antérieure à ce champ.
  DateTime? get openedFromCacheAt => _openedFromCacheAt;

  /// Opération en cours (l'UI affiche un indicateur).
  bool get isBusy => _busy;

  /// Adresse du compte connecté (pour distinguer « moi » dans les membres),
  /// `null` quand la sync n'est pas configurée.
  String? get selfEmail => _selfEmail?.call();

  /// Entrées du coffre de groupe ouvert (triées par titre).
  List<Entry> get entries {
    final vault = _vault;
    if (vault == null) return const [];
    final list = vault.rootGroup.entries..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    return list;
  }

  /// Entrées du coffre de groupe correspondant à [query] (triées par titre).
  ///
  /// Même sémantique que la recherche du coffre personnel
  /// ([UnlockedVault.search]) : chaque mot de [query], insensible à la casse,
  /// doit apparaître dans le texte indexable de l'entrée ([Entry.searchText] —
  /// titre, URL, identifiant, notes, tags, attributs passkey, champs
  /// personnalisés). Une requête vide renvoie tout, comme [entries].
  ///
  /// La requête elle-même reste dans l'écran (`GroupDetailScreen`) : elle n'a
  /// pas à survivre à la fermeture du coffre, ni à suivre l'utilisateur d'un
  /// groupe à l'autre.
  List<Entry> search(String query) {
    final all = entries;
    final tokens = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return all;
    return all
        .where((entry) => tokens.every(entry.searchText.contains))
        .toList();
  }

  // -------------------------------------------------------------------
  // Liste / création / adhésion
  // -------------------------------------------------------------------

  /// Recharge la liste des groupes depuis le serveur, puis redépose les
  /// sceaux de clé de cet appareil ([_resealKnown]).
  ///
  /// Hors ligne (réseau coupé, session expirée, serveur en panne), la liste
  /// retombe sur la **copie locale** du dernier succès ([GroupCache]) : l'écran
  /// l'affiche avec un bandeau « périmée » au lieu du panneau d'erreur. Sans
  /// copie locale, l'échec d'origine remonte tel quel. Le rappel
  /// [_onGroupsSynced] (purge des tags orphelins) ne s'exécute **pas** sur le
  /// chemin de repli : une liste périmée n'est pas autorité, et la direction
  /// sûre est de ne pas purger des tags qu'un groupe supprimé porterait encore.
  Future<void> refresh() async {
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupNotConnected);
    try {
      await _run(() async {
        await _syncGroups(client);
        await _resealKnown(client);
      });
      _listFromCache = false;
      _listSyncedAt = null;
      _notify();
      return;
    } on Failure {
      final cached = await _cache?.loadList();
      if (cached != null && cached.groups.isNotEmpty) {
        _groups = cached.groups;
        _listFromCache = true;
        _listSyncedAt = DateTime.fromMillisecondsSinceEpoch(cached.syncedAt);
        _notify();
        return;
      }
      rethrow;
    }
  }

  /// Recharge [_groups] depuis le serveur puis prévient [_onGroupsSynced]
  /// (purge des tags `partagé:` orphelins côté coffre personnel). Le cache
  /// local est rafraîchi en même temps : c'est lui qui rendra la liste lisible
  /// hors ligne au prochain échec réseau — et les fichiers des groupes
  /// disparus de la liste sont purgés (aucun blob orphelin).
  Future<void> _syncGroups(GroupClient client) async {
    _groups = await client.list();
    await _onGroupsSynced?.call(
      _groups.map((g) => g.name).toSet(),
    );
    // Best effort : un cache injoignable (stockage plein, droits…) ne doit
    // pas faire échouer l'opération en ligne elle-même.
    final cache = _cache;
    if (cache != null) {
      await cache.saveList(_groups);
      await cache.prune(_groups.map((g) => g.id).toSet());
    }
  }

  /// Redépose le sceau de chaque groupe dont cet appareil possède une clé à
  /// jour (best effort, une fois par groupe et par session).
  ///
  /// Deux cas le rendent utile : une installation **antérieure** aux sceaux
  /// (rien n'a jamais été déposé, les autres appareils réclament encore le
  /// QR), et un **changement de mot de passe maître** — la clé de scellement
  /// en dépend, les sceaux déjà en ligne ne sont alors plus lisibles par les
  /// autres appareils et doivent être refaits. Passer par [refresh] (appelé à
  /// chaque retour sur l'onglet Groupes) évite d'avoir à brancher un rappel
  /// sur le changement de mot de passe.
  Future<void> _resealKnown(GroupClient client) async {
    if (_vaultKey?.call() == null) return;
    for (final group in _groups) {
      // Sceau déjà déposé pour cette version de clé : ne pas même toucher au
      // keystore (le cas courant d'un retour sur l'onglet Groupes).
      if (_publishedSeals.contains('${group.id}:v${group.keyVersion}')) continue;
      final code = await storedCode(group.id);
      if (code == null || code.keyVersion < group.keyVersion) continue;
      await _publishSeal(client, code);
    }
  }

  /// Crée un groupe nommé [name] : le serveur crée le groupe (créateur =
  /// `owner`), le client génère `K_g`, crée le coffre vide et le pousse.
  ///
  /// Renvoie l'id du groupe. Si le push initial échoue (réseau), le groupe
  /// existe quand même côté serveur : la clé est conservée localement et le
  /// premier [saveGroup] poussera le blob.
  Future<int> createGroup(String name) async {
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupOffline);
    late int groupId;
    try {
      await _run(() async {
        groupId = await client.create(name);
        final code = GroupKeyCode.generate(groupId);
        final vault = await VaultFile.create(code.vaultPassword, name: name, config: _config);
        // Le créateur est propriétaire de la clé qu'il vient de générer : elle
        // est mémorisée tout de suite (aucun QR à scanner pour son propre
        // groupe), puis écrite dans le keystore avant le push — un échec réseau
        // ne doit pas perdre K_g (le groupe existerait alors sans personne pour
        // le déchiffrer).
        _sessionKeys[groupId] = code;
        await _store.write(_storageKey(groupId), code.encode());
        await _publishSeal(client, code);
        final blob = await vault.save();
        var meta = VaultMeta(
          blob: blob,
          version: 1,
          timestamp: DateTime.now().millisecondsSinceEpoch,
          checksum: vaultChecksum(blob),
        );
        try {
          final result = await client.pushVault(groupId, meta);
          meta = VaultMeta(
            blob: meta.blob,
            version: result.version,
            timestamp: result.timestamp,
            checksum: result.checksum,
          );
        } on SyncException {
          // Push initial manqué : le blob partira au prochain saveGroup.
        }
        // Le blob est mémorisé même si le push a échoué : le groupe reste
        // ouvrable hors ligne, et le prochain saveGroup repoussera le blob.
        await _cache?.saveBlob(
          groupId,
          meta.blob,
          meta.version,
          meta.timestamp,
          meta.checksum,
        );
        await _syncGroups(client);
      });
    } on Failure catch (e) {
      throw _offlineIfDown(e);
    }
    return groupId;
  }

  /// Importe un code de partage (QR scanné ou collé). Le propriétaire doit
  /// avoir ajouté le compte comme membre : l'adhésion se fait côté serveur par
  /// l'`owner`, la clé se transmet par ce code — le serveur ne peut pas la voir.
  ///
  /// Renvoie l'id du groupe rejoint.
  Future<int> join(String rawCode) async {
    final GroupKeyCode code;
    try {
      code = GroupKeyCode.decode(rawCode);
    } on FormatException catch (e) {
      throw Failure(FailureKind.groupInvalidCode, e.message);
    }
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupOffline);
    late int groupId;
    try {
      await _run(() async {
        // Vérifie l'appartenance avant de conserver la clé : un code scanné trop
        // tôt (le propriétaire n'a pas encore ajouté le compte) ne laisse pas de
        // secret orphelin dans le keystore.
        try {
          await client.detail(code.groupId);
        } on SyncAuthException {
          rethrow;
        } on SyncException catch (e) {
          if (e.status == 403 || e.status == 404) {
            throw Failure(FailureKind.groupNotMember, e.message);
          }
          rethrow;
        }
        await _store.write(_storageKey(code.groupId), code.encode());
        _sessionKeys[code.groupId] = code;
        await _publishSeal(client, code);
        groupId = code.groupId;
        await _syncGroups(client);
      });
    } on Failure catch (e) {
      throw _offlineIfDown(e);
    }
    return groupId;
  }

  /// Clé `K_g` mémorisée pour [groupId], ou `null`.
  ///
  /// Mémoire d'abord (création / adhésion de la session en cours), keystore
  /// ensuite : c'est ce qui garantit au créateur du groupe l'accès immédiat
  /// sans QR, même si le trousseau est verrouillé.
  Future<GroupKeyCode?> storedCode(int groupId) async {
    final cached = _sessionKeys[groupId];
    if (cached != null) return cached;
    final raw = await _store.read(_storageKey(groupId));
    if (raw == null) return null;
    try {
      final code = GroupKeyCode.decode(raw);
      _sessionKeys[groupId] = code;
      return code;
    } on FormatException {
      return null;
    }
  }

  // -------------------------------------------------------------------
  // Ouverture / fermeture / sauvegarde
  // -------------------------------------------------------------------

  /// Ouvre le coffre du groupe [groupId] : vérifie la version de clé, pull du
  /// blob, déchiffrement avec `hex(K_g)`.
  ///
  /// L'état du blob est interrogé **avant** de le télécharger : rouvrir le
  /// groupe déjà ouvert (et inchangé côté serveur) ne re-télécharge rien — le
  /// coffre déchiffré est déjà en mémoire.
  ///
  /// Hors ligne, l'ouverture retombe sur la **copie locale**
  /// ([_openFromCache]) : lecture seule, le bandeau de l'écran le signale. Les
  /// pannes de **clé** (absente, périmée, erronée) ne tombent jamais sur le
  /// cache : une copie locale ne peut pas les réparer.
  Future<void> open(int groupId) async {
    final client = _clientOrNull();
    if (client != null) {
      try {
        await _run(() async {
          final detail = await client.detail(groupId);
          final code = await _resolveCode(client, groupId, detail);
          final remote = await client.pullVaultMeta(groupId);
          if (remote == null) throw Failure(FailureKind.groupNoBlob);
          // Même groupe, même version serveur, coffre encore en mémoire : rien
          // à re-télécharger ni à re-déchiffrer.
          if (_vault != null &&
              _active?.id == groupId &&
              _base?.timestamp == remote.timestamp) {
            _active = detail;
            _key = code;
            _openedFromCache = false;
            return;
          }
          final meta = await client.pullVault(groupId);
          if (meta == null) throw Failure(FailureKind.groupNoBlob);
          final vault = await _openBlob(meta.blob, code);
          _vault?.lock();
          _active = detail;
          _key = code;
          _vault = vault;
          _base = meta;
          _openedFromCache = false;
          await _cacheState(groupId, meta);
          // Cet appareil a la clé : il la scelle pour les suivants (utile aux
          // installations antérieures aux sceaux, qui n'ont jamais rien déposé).
          await _publishSeal(client, code);
        });
        return;
      } on Failure catch (e) {
        // Pannes de clé : le cache ne peut pas les réparer, on les remonte.
        if (e.kind == FailureKind.groupKeyMissing ||
            e.kind == FailureKind.groupKeyStale ||
            e.kind == FailureKind.groupWrongKey) {
          rethrow;
        }
        // Réseau / serveur / session : on tente la copie locale.
      }
    }
    await _openFromCache(groupId);
  }

  /// Ouverture hors ligne depuis la copie locale ([GroupCache]) : le coffre
  /// déjà en mémoire est conservé tel quel (le réseau est mort en cours de
  /// session), sinon le blob en cache est déchiffré avec la clé du keystore.
  ///
  /// Le détail du groupe est reconstruit de la liste (éventuellement périmée)
  /// : les **membres** y sont inconnus (`const []`), l'écran le signale.
  /// L'état serveur de base ([_base]) vient de la méta en cache — c'est elle
  /// qui rend la comparaison « pull d'abord » de la prochaine sauvegarde
  /// honnête ; sans méta (écriture partielle), [_base] reste `null` et la
  /// sauvegarde traite le serveur comme plus récent (conflit conservateur,
  /// jamais d'écrasement aveugle).
  Future<void> _openFromCache(int groupId) async {
    // Réseau mort en cours de session : le coffre déchiffré est encore en
    // mémoire, rien à re-télécharger ni à re-déchiffrer.
    if (_vault != null && _active?.id == groupId) {
      _openedFromCache = true;
      _notify();
      return;
    }
    final cache = _cache;
    if (cache == null) throw Failure(FailureKind.groupNoCache);
    final blob = await cache.loadBlob(groupId);
    if (blob == null) throw Failure(FailureKind.groupNoCache);
    final code = await storedCode(groupId);
    if (code == null) throw Failure(FailureKind.groupKeyMissing);
    final group = _groups.where((g) => g.id == groupId).firstOrNull;
    // La clé a pu tourner depuis la dernière synchro : sans ce contrôle, la
    // clé périmée ne donnerait qu'un `wrongKey` incompréhensible au
    // déchiffrement.
    if (group != null && code.keyVersion < group.keyVersion) {
      throw Failure(FailureKind.groupKeyStale,
          'cached v${group.keyVersion} > local v${code.keyVersion}');
    }
    final vault = await _openBlob(blob, code);
    _vault?.lock();
    _active = ShareGroupDetail(
      id: groupId,
      name: group?.name ?? 'Groupe $groupId',
      keyVersion: group?.keyVersion ?? code.keyVersion,
      role: group?.role ?? 'member',
      members: const [],
    );
    _key = code;
    _vault = vault;
    final meta = await cache.loadMeta(groupId);
    _base = meta == null
        ? null
        : VaultMeta(
            blob: blob,
            version: meta.version,
            timestamp: meta.timestamp,
            checksum: meta.checksum,
          );
    final cachedAt = meta?.cachedAt;
    _openedFromCache = true;
    _openedFromCacheAt = cachedAt != null
        ? DateTime.fromMillisecondsSinceEpoch(cachedAt)
        : null;
    _notify();
  }

  /// Ferme le coffre du groupe (la clé reste dans le keystore, le contenu
  /// déchiffré est effacé de la mémoire).
  void closeGroup() {
    _vault?.lock();
    _vault = null;
    _active = null;
    _key = null;
    _base = null;
    _openedFromCache = false;
    _openedFromCacheAt = null;
    _notify();
  }

  /// Verrouille les groupes de partage : ferme tout coffre de groupe ouvert
  /// en mémoire et vide les clés de session en RAM. Appelé au verrouillage
  /// de l'application (auto-lock ou manuel). Les clés restent persistées de
  /// manière sécurisée dans le keystore de la plateforme.
  void lock() {
    closeGroup();
    _sessionKeys.clear();
    // La clé de scellement (celle du coffre personnel) vient de disparaître :
    // au prochain déverrouillage, les sceaux seront redéposés avec la clé du
    // moment — c'est ce qui les rafraîchit après un changement de mot de
    // passe maître.
    _publishedSeals.clear();
  }

  /// Réinitialise complètement l'état des groupes de partage (ferme le coffre,
  /// vide les clés de session, purge la liste des groupes et ferme le client)
  /// — **et le cache local** : aucun fichier orphelin ne doit survivre au
  /// départ d'un compte. Les clés de groupe du keystore sont effacées aussi :
  /// sans elles, un blob de cache resté sur disque (processus tué en plein
  /// effacement) ne serait plus déchiffrable. Appelé lors de la déconnexion
  /// ou de la suppression du compte de sync.
  ///
  /// Asynchrone (effacement keystore + cache) : les appelants UI l'attendent
  /// pour que l'effacement soit déterministe avant tout arrêt du processus.
  Future<void> clear() async {
    // Les ids connus **avant** le lock (qui vide les clés de session) :
    // liste courante ∪ clés de session. L'API du keystore ne permet pas de
    // lister les clés : un id que l'app ne connaît plus ne peut pas être
    // effacé (cas résiduel, le blob correspondant est purgé par [prune]).
    final knownIds = {..._groups.map((g) => g.id), ..._sessionKeys.keys};
    lock();
    _groups = const [];
    _listFromCache = false;
    _listSyncedAt = null;
    _openedFromCacheAt = null;
    resetClient();
    for (final id in knownIds) {
      try {
        await _store.delete(_storageKey(id));
      } catch (_) {
        // Un échec de suppression ne doit pas bloquer le départ.
      }
    }
    final cache = _cache;
    if (cache != null) await cache.clear();
    _notify();
  }

  /// Enregistre le coffre du groupe et le pousse. « Pull d'abord, push
  /// ensuite » : si le serveur a une version plus récente, elle **remplace** la
  /// locale (dernier écrivain gagne, comme le coffre personnel) et
  /// [Failure] (`conflict`) signale que les modifications locales ont
  /// été écartées.
  /// [_base] vaut `null` quand l'état serveur est inconnu (ouverture hors
  /// ligne sans méta en cache) : le serveur est alors traité comme plus
  /// récent — on n'écrase jamais un état qu'on ne connaît pas.
  ///
  /// Hors ligne, l'échec de transport est signalé comme
  /// [FailureKind.groupOffline] (le groupe est ouvert depuis la copie locale) :
  /// la modification reste **en mémoire** et partira à la prochaine
  /// sauvegarde en ligne.
  Future<void> saveGroup() async {
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupOffline);
    final vault = _requireVault();
    final id = _active!.id;
    try {
      await _run(() async {
        // État du serveur sans le blob : le cas courant (« rien n'a bougé
        // depuis notre dernière synchro ») ne télécharge pas l'enveloppe du
        // groupe. `_base == null` (état serveur inconnu) est traité comme
        // « le serveur est plus récent » : jamais d'écrasement aveugle.
        final remoteMeta = await client.pullVaultMeta(id);
        if (remoteMeta != null &&
            (_base == null || remoteMeta.timestamp > _base!.timestamp)) {
          final remote = await client.pullVault(id);
          if (remote != null) {
            await _adopt(remote);
            await _cacheState(id, remote);
          }
          throw Failure(FailureKind.groupConflict,
              'server ts=${remoteMeta.timestamp} > base ts=${_base?.timestamp ?? 'inconnu'}');
        }
        final blob = await vault.save();
        final meta = VaultMeta(
          blob: blob,
          version: (_base?.version ?? 0) + 1,
          timestamp: DateTime.now().millisecondsSinceEpoch,
          checksum: vaultChecksum(blob),
        );
        try {
          final result = await client.pushVault(id, meta);
          // Le timestamp est assigné par le serveur : c'est lui qui fait foi
          // pour la comparaison « pull d'abord » de la prochaine synchro.
          _base = VaultMeta(
            blob: meta.blob,
            version: result.version,
            timestamp: result.timestamp,
            checksum: result.checksum,
          );
          _openedFromCache = false;
          await _cacheState(id, _base!);
        } on SyncConflictException catch (e) {
          final current = await client.pullVault(id);
          if (current != null) {
            await _adopt(current);
            await _cacheState(id, current);
          }
          throw Failure(FailureKind.groupConflict, e.message);
        }
      });
    } on Failure catch (e) {
      throw _offlineIfDown(e);
    }
  }

  /// Copie l'entrée personnelle [source] dans le coffre du groupe ouvert
  /// (champs standard, TOTP, passkey, champs personnalisés, favori).
  ///
  /// Renvoie la copie créée dans le groupe. C'est bien une **copie** : modifier
  /// ensuite l'une des deux entrées ne touche pas l'autre.
  Future<Entry> shareEntry(Entry source) async {
    final vault = _requireVault();
    final copy = vault.rootGroup.createEntry();
    EntryDraft.fromEntry(source).applyTo(copy);
    await saveGroup();
    return copy;
  }

  /// Place une entrée du groupe dans la corbeille KDBX du coffre de groupe.
  Future<void> deleteEntry(Entry entry) async {
    final vault = _requireVault();
    vault.rootGroup.removeEntry(entry);
    await saveGroup();
  }

  // -------------------------------------------------------------------
  // Membres, révocation, rotation de clé
  // -------------------------------------------------------------------

  /// Ajoute [email] au groupe ouvert (`owner` uniquement).
  Future<void> addMember(String email) async {
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupOffline);
    final id = _requireActiveId();
    try {
      await _run(() async {
        await client.addMember(id, email);
        _active = await client.detail(id);
      });
    } on Failure catch (e) {
      throw _offlineIfDown(e);
    }
  }

  /// Révoque [userId] puis **fait tourner la clé** (plan §7) : sans rotation,
  /// le révoqué garderait une copie utilisable du blob qu'il a déjà téléchargé.
  ///
  /// Renvoie le nouveau code de partage à transmettre aux membres restants.
  Future<GroupKeyCode> removeMember(int userId) async {
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupOffline);
    final id = _requireActiveId();
    late GroupKeyCode fresh;
    try {
      await _run(() async {
        await client.removeMember(id, userId);
        fresh = await _rotate(id, client);
        _active = await client.detail(id);
      });
    } on Failure catch (e) {
      throw _offlineIfDown(e);
    }
    return fresh;
  }

  /// Quitte le groupe [groupId] (le serveur fait aussi tourner `key_version`)
  /// et oublie la clé locale — y compris la copie du blob dans le cache local.
  Future<void> leave(int groupId) async {
    final client = _clientOrNull();
    if (client == null) throw Failure(FailureKind.groupOffline);
    final email = _selfEmail?.call();
    try {
      await _run(() async {
        final detail = await client.detail(groupId);
        final mine = detail.members.where((m) => m.email == email).toList();
        if (mine.isEmpty) throw Failure(FailureKind.groupNotMember);
        await client.removeMember(groupId, mine.first.userId);
        await _store.delete(_storageKey(groupId));
        _sessionKeys.remove(groupId);
        if (_active?.id == groupId) closeGroup();
        await _syncGroups(client);
      });
    } on Failure catch (e) {
      throw _offlineIfDown(e);
    }
    // Le groupe n'existe plus pour cet appareil : son blob local ne doit pas
    // survivre au départ.
    await _cache?.deleteGroup(groupId);
  }

  /// Nouvelle `K_g` (version serveur courante), ré-encryption du coffre de
  /// groupe avec cette clé, push, puis mémorisation du nouveau code.
  Future<GroupKeyCode> _rotate(int groupId, GroupClient client) async {
    final old = await storedCode(groupId);
    if (old == null) throw Failure(FailureKind.groupKeyMissing);
    final detail = await client.detail(groupId);
    // La rotation prend la version annoncée par le serveur : `key_version` a
    // déjà été incrémentée par la révocation.
    final fresh = GroupKeyCode.generate(groupId, keyVersion: detail.keyVersion);
    if (fresh.keyVersion < old.keyVersion) {
      throw Failure(FailureKind.groupServer,
          'server key_version ${fresh.keyVersion} < local ${old.keyVersion}');
    }

    var vault = _vault != null && _active?.id == groupId ? _vault! : null;
    if (vault == null) {
      final meta = await client.pullVault(groupId);
      if (meta == null) throw Failure(FailureKind.groupNoBlob);
      vault = await _openBlob(meta.blob, old);
    }
    // `changePassword` ré-encapsule le même contenu (aucune perte d'entrée).
    await vault.changePassword(fresh.vaultPassword);
    final blob = await vault.save();
    var meta = VaultMeta(
      blob: blob,
      // Rotation = nouvelle version logique du blob : la clé a changé, le
      // contenu doit être repoussé même si l'ancien blob était plus récent.
      version: (_base?.version ?? detail.keyVersion) + 1,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      checksum: vaultChecksum(blob),
    );
    try {
      final result = await client.pushVault(groupId, meta);
      meta = VaultMeta(
        blob: meta.blob,
        version: result.version,
        timestamp: result.timestamp,
        checksum: result.checksum,
      );
    } on SyncConflictException catch (e) {
      throw Failure(FailureKind.groupConflict, e.message);
    }
    await _store.write(_storageKey(groupId), fresh.encode());
    _sessionKeys[groupId] = fresh;
    await _publishSeal(client, fresh);
    if (_active?.id == groupId) {
      _vault = vault;
      _key = fresh;
      _base = meta;
    }
    await _cacheState(groupId, meta);
    return fresh;
  }

  // -------------------------------------------------------------------
  // Interne
  // -------------------------------------------------------------------

  static String _storageKey(int groupId) => '$_keyPrefix$groupId.key';

  // -------------------------------------------------------------------
  // Sceaux de clé (plusieurs appareils, un seul QR)
  // -------------------------------------------------------------------

  /// Clé utilisable pour [groupId] à la version annoncée par [detail].
  ///
  /// Dans l'ordre : la clé locale (session, puis keystore) si elle est à jour,
  /// sinon le **sceau** déposé par un autre appareil du compte. Lève
  /// [Failure] (`keyMissing` / `keyStale`) quand aucune des deux
  /// sources ne convient : l'UI propose alors de scanner le QR.
  Future<GroupKeyCode> _resolveCode(
    GroupClient client,
    int groupId,
    ShareGroupDetail detail,
  ) async {
    final local = await storedCode(groupId);
    if (local != null && local.keyVersion >= detail.keyVersion) return local;
    final sealed = await _unsealedCode(client, groupId);
    if (sealed != null && sealed.keyVersion >= detail.keyVersion) {
      // Adoptée comme une clé scannée : keystore + session, les ouvertures
      // suivantes n'ont plus besoin du serveur.
      await _store.write(_storageKey(groupId), sealed.encode());
      _sessionKeys[groupId] = sealed;
      return sealed;
    }
    if (local == null) throw Failure(FailureKind.groupKeyMissing);
    throw Failure(FailureKind.groupKeyStale,
        'server v${detail.keyVersion} > local v${local.keyVersion}');
  }

  /// `K_g` retrouvée depuis le sceau déposé par un autre appareil du compte,
  /// `null` si aucun sceau n'est disponible ou lisible **ici**.
  ///
  /// Un échec n'est jamais remonté : le descellement dépend du coffre
  /// personnel (autre mot de passe maître, coffre verrouillé, blob altéré),
  /// et dans tous ces cas le QR reste le chemin nominal.
  Future<GroupKeyCode?> _unsealedCode(GroupClient client, int groupId) async {
    final vaultKey = _vaultKey?.call();
    if (vaultKey == null) return null;
    final SealedGroupKey? sealed;
    try {
      sealed = await client.pullKey(groupId);
    } on SyncException {
      return null;
    }
    if (sealed == null) return null;
    try {
      final code = GroupKeySeal.unseal(sealed.sealedKey, vaultKey);
      // L'id scellé fait foi : un sceau recollé sur un autre groupe (côté
      // serveur, ou après restauration d'une sauvegarde) ne donne rien ici.
      return code.groupId == groupId ? code : null;
    } on GroupKeySealException {
      return null;
    }
  }

  /// Dépose le sceau de [code], pour que les autres appareils du compte
  /// trouvent la clé sans QR.
  ///
  /// **Best effort** : coffre personnel verrouillé, réseau en panne ou version
  /// périmée côté serveur (409) ne font échouer ni la création, ni
  /// l'adhésion, ni l'ouverture, ni la rotation — un dépôt manqué est retenté
  /// à la prochaine ouverture. Une seule tentative par (groupe, version) et
  /// par session : le sceau est non déterministe, le repousser n'apporterait
  /// rien.
  Future<void> _publishSeal(GroupClient client, GroupKeyCode code) async {
    final vaultKey = _vaultKey?.call();
    if (vaultKey == null) return;
    final stamp = '${code.groupId}:v${code.keyVersion}';
    if (_publishedSeals.contains(stamp)) return;
    try {
      await client.pushKey(
        code.groupId,
        code.keyVersion,
        GroupKeySeal.seal(code, vaultKey),
      );
      _publishedSeals.add(stamp);
    } on SyncException {
      // Volontairement silencieux : voir le doc de la méthode.
    }
  }

  /// Client HTTP des groupes, créé paresseusement (une seule connexion pour
  /// toute la session) et **recréé** si la session de sync change. `null` quand
  /// la sync n'est pas configurée (pas d'URL ni de jeton) : l'opération
  /// demande alors le serveur sans pouvoir le joindre.
  GroupClient? _clientOrNull() {
    final existing = _client;
    if (existing != null) return existing;
    return _client = _clientFactory();
  }

  /// Traduit une panne de transport en [FailureKind.groupOffline] quand le
  /// contexte est connu hors ligne (groupe ouvert depuis la copie locale, ou
  /// liste périmée) : le serveur est injoignable, pas en train de refuser.
  /// Les autres échecs (conflit, rôle, clé…) passent tels quels.
  Failure _offlineIfDown(Failure e) {
    final offline = openedFromCache || listFromCache;
    if (offline &&
        (e.kind == FailureKind.groupNetwork ||
            e.kind == FailureKind.groupServer ||
            e.kind == FailureKind.groupNotConnected)) {
      return Failure(FailureKind.groupOffline, e.detail);
    }
    return e;
  }

  /// Mémorise l'état serveur courant du groupe dans le cache (best effort :
  /// une panne disque ne doit pas faire échouer une opération qui a réussi).
  Future<void> _cacheState(int groupId, VaultMeta meta) async {
    final cache = _cache;
    if (cache == null) return;
    await cache.saveBlob(
      groupId,
      meta.blob,
      meta.version,
      meta.timestamp,
      meta.checksum,
    );
  }

  int _requireActiveId() {
    final id = _active?.id;
    if (id == null) throw Failure(FailureKind.groupKeyMissing, 'no active group');
    return id;
  }

  UnlockedVault _requireVault() {
    final vault = _vault;
    if (vault == null || _active == null) {
      throw Failure(FailureKind.groupKeyMissing, 'no group vault open');
    }
    return vault;
  }

  Future<UnlockedVault> _openBlob(Uint8List blob, GroupKeyCode code) async {
    try {
      return await VaultFile.open(blob, code.vaultPassword);
    } on WrongPasswordException catch (e) {
      throw Failure(FailureKind.groupWrongKey, e.toString());
    } on CorruptVaultException catch (e) {
      throw Failure(FailureKind.groupWrongKey, e.toString());
    }
  }

  /// Adopte l'état serveur [meta] (version plus récente) : rouvre le coffre.
  Future<void> _adopt(VaultMeta meta) async {
    final code = _key;
    if (code == null) throw Failure(FailureKind.groupKeyMissing);
    _vault?.lock();
    _vault = await _openBlob(meta.blob, code);
    _base = meta;
  }

  /// Exécute [action] en positionnant [isBusy], en traduisant les exceptions de
  /// transport en [Failure] et en notifiant une fois à la fin.
  Future<void> _run(Future<void> Function() action) async {
    _busy = true;
    _notify();
    try {
      await action();
    } on Failure {
      rethrow;
    } on SyncAuthException catch (e) {
      // Jeton refusé : la session a changé (déconnexion, autre compte). Le
      // client en cache est périmé ; le prochain appel en reconstruira un avec
      // le jeton courant.
      resetClient();
      throw Failure(FailureKind.groupNotConnected, e.message);
    } on SyncConflictException catch (e) {
      throw Failure(FailureKind.groupConflict, e.message);
    } on SyncNetworkException catch (e) {
      throw Failure(FailureKind.groupNetwork, e.message);
    } on SyncException catch (e) {
      throw Failure(FailureKind.groupServer, e.message);
    } finally {
      _busy = false;
      _notify();
    }
  }

  /// `notifyListeners()` compatible avec une phase de **construction**.
  ///
  /// Une opération peut démarrer depuis `didUpdateWidget` (repasser sur
  /// l'onglet Groupes déclenche un `refresh`) : à cet instant le framework est
  /// en train de construire, et `provider` lève alors « setState() or
  /// markNeedsBuild() called during build ». L'opération avortait alors avant
  /// même de s'exécuter — la liste restait celle d'avant.
  ///
  /// Ici la notification est reportée à la fin de la frame : l'opération suit
  /// son cours et l'UI est redessinée juste après.
  void _notify() {
    if (_disposed) return;
    final binding = _scheduler;
    if (binding == null) {
      // Test Dart pur (aucun binding) : rien ne peut être « en construction ».
      notifyListeners();
      return;
    }
    final phase = binding.schedulerPhase;
    final building = phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks;
    if (!building) {
      notifyListeners();
      return;
    }
    binding.addPostFrameCallback((_) {
      if (!_disposed) notifyListeners();
    });
    binding.ensureVisualUpdate();
  }

  /// Binding de scheduling, `null` quand aucun binding n'est initialisé (test
  /// unitaire Dart pur qui exerce le contrôleur sans widget).
  static SchedulerBinding? get _scheduler {
    try {
      return SchedulerBinding.instance;
    } on FlutterError {
      return null;
    }
  }

  /// Oublie le client HTTP : la session de sync a changé (déconnexion, autre
  /// compte), les jetons mis en cache ne sont plus valables.
  void resetClient() {
    _client?.close();
    _client = null;
    // La session a changé (jeton refusé, autre compte) : ce qui a été déposé
    // sous l'ancienne ne doit pas dispenser la nouvelle de ses propres sceaux.
    _publishedSeals.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _sessionKeys.clear();
    _vault?.lock();
    _vault = null;
    _key = null;
    _active = null;
    _client?.close();
    _client = null;
    super.dispose();
  }
}
