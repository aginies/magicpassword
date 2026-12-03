import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Filtre de la liste du coffre.
enum EntryFilter { all, favorites, weak, reused }

/// Contrôleur du coffre : déverrouillage, CRUD, recherche, filtre,
/// sauvegarde, verrouillage.
///
/// Source de vérité de l'app : un coffre déverrouillé en mémoire
/// ([UnlockedVault]) + l'état de la liste (recherche, filtre).
class VaultController extends ChangeNotifier {
  VaultController({String? vaultPath})
    : _vaultPath = vaultPath ?? _defaultVaultPath();

  /// Chemin du fichier du coffre (enveloppe MPQ1).
  final String _vaultPath;

  UnlockedVault? _vault;
  String? _error;
  bool _busy = false;

  /// Mot de passe maître retenu **en mémoire** pendant la session déverrouillée
  /// (effacé par [lock]). Sert uniquement à recharger le coffre après un pull
  /// de synchro (fichier remplacé sur le disque) sans reverrouiller l'app.
  ///
  /// Un coffre déverrouillé contient déjà en RAM la clé KDF et toutes les
  /// entrées déchiffrées : cette rétention n'ajoute donc pas d'exposition
  /// significative. Rien n'est persisté (le stockage sécurisé de la biométrie
  /// reste une couche distincte, gérée par l'UI).
  String? _masterPassword;

  /// Statut d'avancement des opérations lentes (déverrouillage, création) :
  /// clé localisée affichée par l'écran de déblocage (« Chargement… »,
  /// « Déchiffrement… », « Chiffrement… »). `null` quand rien n'est en cours.
  String? _status;

  /// Callback appelé après chaque sauvegarde locale, avec le blob chiffré
  /// (enveloppe MPQ1). Utilisé par le service de sync pour pousser le blob
  /// vers le serveur (E2E : seul le blob chiffré quitte l'appareil).
  Future<void> Function(Uint8List blob)? onSaved;

  /// Chemin du fichier du coffre (accès en lecture, pour le service de sync).
  String get vaultPath => _vaultPath;

  /// Mot de passe maître en mémoire (session déverrouillée uniquement).
  String? get masterPassword => _masterPassword;

  String _searchQuery = '';
  // Par défaut, l'écran principal ouvre sur « Favoris » (pas « Tout »).
  EntryFilter _filter = EntryFilter.favorites;
  EntryType? _typeFilter;

  /// Tag filtré (`''` = tous les tags, défaut).
  String _tagFilter = '';

  // Cache de la liste visible : on ne recalcule que si la requête, le
  // filtre, le type ou les données changent — pas à chaque rebuild.
  // La liste retournée est traitée en lecture seule par les consommateurs.
  List<Entry>? _listCache;
  String? _listCacheKey;

  // Carte mot de passe → « faible » (niveau zxcvbn < 2), calculée dans un
  // isolate de fond : zxcvbn est la partie coûteuse du filtre « faibles »
  // (0,2–0,8 ms par mot de passe, bien plus pour les longs — clés API), et
  // évaluer tout le coffre sur le thread UI figeait l'app sur un gros coffre.
  // `null` = pas (re)calculée ; [_weakComputing] évite les doublons ;
  // [_weakGen] annule un calcul en vol quand les données changent.
  Map<String, bool>? _weakMap;
  bool _weakComputing = false;
  int _weakGen = 0;

  // Nombre d'entrées au mot de passe réutilisé (compteur de la puce
  // « Réutilisés ») : mémoïsé, invalidé avec les données.
  int? _reusedCount;

  // Groupes d'entrées partageant le même mot de passe (onglet « Réutilisés ») :
  // mémoïsés avec la liste visible, car le calcul hache tous les mots de passe.
  List<List<Entry>>? _reusedGroupsCache;
  String? _reusedGroupsKey;

  // -----------------------------------------------------------------
  // Accès
  // -----------------------------------------------------------------

  bool get isUnlocked => _vault != null && !_vault!.isLocked;
  bool get isBusy => _busy;
  String? get error => _error;

  /// Clé du statut d'avancement (voir [_status]), pour l'écran de déblocage.
  String? get status => _status;
  String get searchQuery => _searchQuery;
  EntryFilter get filter => _filter;

  /// Type d'entrée filtré (`null` = tous les types, défaut).
  EntryType? get typeFilter => _typeFilter;

  /// Tag filtré (`''` = tous les tags, défaut).
  String get tagFilter => _tagFilter;

  /// Tags distincts du coffre (triés, corbeille exclue), pour le menu de
  /// filtrage. Recomputé à chaque appel : la liste est courte et l'écran ne
  /// rebuild que quand le contrôleur notifie.
  List<String> get allTags {
    if (!isUnlocked) return const [];
    final tags = <String>{};
    for (final e in _vault!.entries) {
      for (final t in e.tags.split(RegExp(r'[,.\s]+'))) {
        if (t.isNotEmpty) tags.add(t);
      }
    }
    final sorted = tags.toList()..sort();
    return sorted;
  }

  /// Nom du coffre (vide si verrouillé).
  String get vaultName => isUnlocked ? _vault!.name : '';

  /// Indique si un fichier de coffre existe déjà sur le disque.
  static Future<bool> vaultExists({String? path}) async {
    final path_ = path ?? _defaultVaultPath();
    return File(path_).existsSync();
  }

  // -----------------------------------------------------------------
  // Liste visible (recherche + filtre)
  // -----------------------------------------------------------------

  /// Entrées visibles : recherche plein texte puis filtre.
  ///
  /// Mémoïsé par (filtre, requête, type, tag) : pas de recalcul à chaque
  /// rebuild. Le filtre « faibles » attend la carte zxcvbn calculée dans un
  /// isolate de fond ([_ensureWeakMap]) : tant qu'elle n'est pas prête, la
  /// liste est vide et [isFiltering] est vrai (l'UI affiche un indicateur).
  List<Entry> get visibleEntries {
    if (!isUnlocked) return const [];
    final key = '$_filter|$_searchQuery|${_typeFilter?.name ?? ''}|$_tagFilter';
    final cached = _listCache;
    if (cached != null && _listCacheKey == key) return cached;
    if (_filter == EntryFilter.weak && _weakMap == null) {
      _ensureWeakMap();
      return const [];
    }
    final list = _computeVisibleEntries();
    _listCache = list;
    _listCacheKey = key;
    return list;
  }

  /// Vrai pendant que le filtre « faibles » attend le calcul zxcvbn en fond
  /// (isolate) : l'UI affiche un indicateur au lieu d'une liste vide.
  bool get isFiltering =>
      isUnlocked && _filter == EntryFilter.weak && _weakMap == null;

  /// Lance le calcul de la carte « faibles » dans un isolate de fond
  /// (une seule fois tant que [_weakMap] n'est pas prêt). À l'arrivée : si
  /// les données n'ont pas changé entre-temps ([_weakGen]), on stocke la
  /// carte, invalide le cache de liste et notifie — la liste se remplit.
  void _ensureWeakMap() {
    if (_weakMap != null || _weakComputing) return;
    final vault = _vault;
    if (vault == null) return;
    _weakComputing = true;
    final gen = _weakGen;
    final passwords = <String>[
      for (final e in vault.entries)
        if (e.password case final pw? when pw.isNotEmpty) pw,
    ];
    _runWeakFlags(passwords).then((flags) {
      _weakComputing = false;
      if (gen != _weakGen) return; // données changées : résultat obsolète
      _weakMap = {
        for (var i = 0; i < passwords.length; i++) passwords[i]: flags[i],
      };
      _listCache = null;
      _listCacheKey = null;
      notifyListeners();
    }, onError: (Object _) {
      _weakComputing = false;
      if (gen != _weakGen) return;
      // Échec du calcul : échec fermé (aucun « faible » affiché) plutôt que
      // gel de l'UI ou boucle de relance à chaque rebuild.
      _weakMap = const {};
      _listCache = null;
      _listCacheKey = null;
      notifyListeners();
    });
  }

  List<Entry> _computeVisibleEntries() {
    final vault = _vault!;
    var list = vault.search(_searchQuery);
    final type = _typeFilter;
    if (type != null) {
      list = list.where((e) => e.resolvedType == type).toList();
    }
    if (_tagFilter.isNotEmpty) {
      list = list.where((e) =>
          e.tags.split(RegExp(r'[,.\s]+')).contains(_tagFilter)).toList();
    }
    switch (_filter) {
      case EntryFilter.all:
        break;
      case EntryFilter.favorites:
        list = list.where((e) => e.isFavorite).toList();
      case EntryFilter.weak:
        // Carte zxcvbn calculée en fond (voir [_ensureWeakMap]) : ici, simple
        // consultation — pas de zxcvbn sur le thread UI.
        final weak = _weakMap ?? const <String, bool>{};
        list = list.where((e) {
          final pw = e.password;
          if (pw == null || pw.isEmpty) return false;
          return weak[pw] ?? false;
        }).toList();
      case EntryFilter.reused:
        final reused = <Entry>{};
        for (final group in vault.duplicatePasswords()) {
          reused.addAll(group);
        }
        list = list.where((e) => reused.contains(e)).toList();
    }
    return list;
  }

  /// Invalide le cache de la liste visible (à appeler avant toute mutation).
  void _invalidateListCache() {
    _listCache = null;
    _listCacheKey = null;
    _reusedGroupsCache = null;
    _reusedGroupsKey = null;
  }

  /// Invalide les caches après un changement de données : liste visible,
  /// carte « faibles » (les mots de passe ont pu changer) et compteur
  /// « réutilisés » ; [_weakGen]++ annue au passage tout calcul zxcvbn en vol.
  void _invalidateCaches() {
    _invalidateListCache();
    _weakMap = null;
    _weakGen++;
    _reusedCount = null;
  }

  /// Nombre d'entrées dont le mot de passe est partagé avec au moins une
  /// autre entrée (compteur de la puce « Réutilisés »).
  ///
  /// O(n) avec un digest par mot de passe — assez léger pour le thread UI,
  /// mais mémoïsé : la rangée de puces se reconstruit à chaque rebuild.
  int get reusedCount {
    if (!isUnlocked) return 0;
    final cached = _reusedCount;
    if (cached != null) return cached;
    var count = 0;
    for (final group in _vault!.duplicatePasswords()) {
      count += group.length;
    }
    _reusedCount = count;
    return count;
  }

  /// Groupes d'entrées partageant exactement le même mot de passe, pour
  /// l'onglet « Réutilisés » : les entrées identiques sont rendues côte à
  /// côte sous un en-tête, au lieu d'être dispersées dans la liste.
  ///
  /// Restreint à la liste visible (recherche / type / tag appliqués) et
  /// **exhaustif** : l'union des groupes est exactement [visibleEntries]. Un
  /// groupe peut donc se réduire à une seule entrée quand un filtre écarte
  /// les autres membres — l'UI n'affiche alors pas d'en-tête (ce n'est plus
  /// un doublon dans la vue). Groupes triés par taille décroissante puis par
  /// titre ; membres triés par titre puis utilisateur.
  ///
  /// Mémoïsé avec la liste visible : le calcul hache tous les mots de passe.
  List<List<Entry>> get reusedGroups {
    if (!isUnlocked || _filter != EntryFilter.reused) return const [];
    final visible = visibleEntries;
    if (visible.isEmpty) return const [];
    final key = _listCacheKey;
    final cached = _reusedGroupsCache;
    if (cached != null && key != null && _reusedGroupsKey == key) {
      return cached;
    }
    final visibleSet = visible.toSet();
    final groups = <List<Entry>>[];
    for (final group in _vault!.duplicatePasswords()) {
      final kept = group.where(visibleSet.contains).toList();
      if (kept.isEmpty) continue;
      kept.sort(_compareReusedEntries);
      groups.add(kept);
    }
    groups.sort((a, b) {
      final bySize = b.length.compareTo(a.length);
      if (bySize != 0) return bySize;
      return _compareReusedEntries(a.first, b.first);
    });
    _reusedGroupsCache = groups;
    _reusedGroupsKey = key;
    return groups;
  }

  /// Ordre stable dans un groupe : titre, puis utilisateur (casse ignorée).
  static int _compareReusedEntries(Entry a, Entry b) {
    final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
    if (byTitle != 0) return byTitle;
    return a.username.toLowerCase().compareTo(b.username.toLowerCase());
  }

  /// Favoris (pour la rangée épinglée).
  List<Entry> get favorites {
    if (!isUnlocked) return const [];
    return _vault!.entries.where((e) => e.isFavorite).toList();
  }

  /// Nombre d'entrées correspondant à la recherche courante (corbeille
  /// exclue, avant filtre de puce) : la puce « Tous » l'affiche en
  /// « Filtrés (N) » quand une recherche est active, pour ne pas montrer
  /// un total qui ne correspond pas à la liste affichée.
  int get searchMatchCount {
    if (!isUnlocked) return 0;
    if (_searchQuery.isEmpty) return allEntries.length;
    return _vault!.search(_searchQuery).length;
  }

  // -----------------------------------------------------------------
  // Recherche / filtre
  // -----------------------------------------------------------------

  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    _searchQuery = query;
    notifyListeners();
  }

  void setFilter(EntryFilter filter) {
    if (_filter == filter) return;
    _filter = filter;
    notifyListeners();
  }

  /// Filtre par type d'entrée (`null` = tous les types).
  void setTypeFilter(EntryType? type) {
    if (_typeFilter == type) return;
    _typeFilter = type;
    notifyListeners();
  }

  /// Filtre par tag (`''` = tous les tags).
  void setTagFilter(String tag) {
    if (_tagFilter == tag) return;
    _tagFilter = tag;
    notifyListeners();
  }

  // -----------------------------------------------------------------
  // Création / ouverture / verrouillage
  // -----------------------------------------------------------------

  /// Crée un nouveau coffre et le sauvegarde sur le disque.
  Future<void> create(String password) async {
    _setBusy(true);
    _setStatus('creating');
    try {
      final vault = await VaultFile.create(password);
      _setStatus('encrypting');
      final bytes = await _writeVault(vault);
      _vault = vault;
      _masterPassword = password;
      _error = null;
      _invalidateCaches();
      notifyListeners();
      await onSaved?.call(bytes);
    } on Exception catch (e) {
      _error = 'Échec de la création : $e';
      notifyListeners();
      rethrow;
    } finally {
      _setStatus(null);
      _setBusy(false);
    }
  }

  /// Ouvre le coffre avec le mot de passe maître.
  Future<void> unlock(String password) async {
    _setBusy(true);
    _setStatus('loading');
    try {
      final file = File(_vaultPath);
      if (!file.existsSync()) {
        _error = 'Aucun coffre trouvé.';
        notifyListeners();
        return;
      }
      final bytes = Uint8List.fromList(file.readAsBytesSync());
      _setStatus('decrypting');
      final vault = await VaultFile.open(bytes, password);
      _vault = vault;
      _masterPassword = password;
      _error = null;
      _invalidateCaches();
      notifyListeners();
    } on WrongPasswordException {
      _error = 'Mot de passe incorrect.';
      notifyListeners();
    } on CorruptVaultException catch (e) {
      _error = 'Coffre corrompu : ${e.message}';
      notifyListeners();
    } on Exception catch (e) {
      _error = 'Échec de l’ouverture : $e';
      notifyListeners();
    } finally {
      _setStatus(null);
      _setBusy(false);
    }
  }

  /// Verrouille le coffre et efface la clé KDF en mémoire.
  void lock() {
    _vault?.lock();
    _vault = null;
    _masterPassword = null;
    _searchQuery = '';
    _filter = EntryFilter.favorites;
    _invalidateCaches();
    notifyListeners();
  }

  /// Sauvegarde le coffre sur le disque (zéro KDF) et pousse le blob vers le
  /// serveur de sync (si connecté).
  Future<void> save() async {
    if (!isUnlocked) return;
    _setBusy(true);
    try {
      final bytes = await _writeVault(_vault!);
      await onSaved?.call(bytes);
      notifyListeners();
    } on Exception catch (e) {
      _error = 'Échec de la sauvegarde : $e';
      notifyListeners();
    } finally {
      _setBusy(false);
    }
  }

  /// Change le mot de passe maître du coffre.
  ///
  /// Re-dérive la clé KDF et la paire de clés KEM depuis [newPassword]
  /// (l'unique KDF de l'opération), puis sauvegarde le coffre re-chiffré
  /// (disque + sync). L'appelant est responsable de la mise à jour du mot de
  /// passe maître stocké pour la biométrie (couche UI, cf. écran de réglages).
  Future<void> changePassword(String newPassword) async {
    _setBusy(true);
    try {
      await _requireVault().changePassword(newPassword);
      _masterPassword = newPassword;
      await save();
    } on Exception catch (e) {
      _error = 'Échec du changement de mot de passe : $e';
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Recharge le coffre depuis le disque après un remplacement externe du
  /// fichier (pull de synchro).
  ///
  /// - Verrouillé : ne fait rien — le prochain déverrouillage lira le nouveau
  ///   fichier.
  /// - Déverrouillé : rouvre le nouveau fichier avec [password] (nouveau KDF,
  ///   l'ancien sel/clé est inutilisable), remplace le coffre en mémoire et
  ///   invalide les caches. Sans ça, l'UI continuerait d'afficher les
  ///   anciennes entrées et le prochain `save()` écraserait les données tirées
  ///   du serveur.
  ///
  /// Lève [WrongPasswordException] si [password] ne correspond pas au nouveau
  /// fichier (l'appelant doit alors reverrouiller).
  Future<void> reloadFromDisk(String password) async {
    if (!isUnlocked) return;
    _setBusy(true);
    try {
      final bytes = Uint8List.fromList(File(_vaultPath).readAsBytesSync());
      final vault = await VaultFile.open(bytes, password);
      _vault?.lock(); // efface la clé KDF de l'ancien coffre
      _vault = vault;
      _error = null;
      _invalidateCaches();
      notifyListeners();
    } finally {
      _setBusy(false);
    }
  }

  /// Recharge le coffre après un remplacement externe du fichier (pull de
  /// synchro), avec le mot de passe maître retenu en mémoire : transparent
  /// pour l'utilisateur, pas de re-verrouillage.
  ///
  /// Renvoie `true` si rien n'est à faire (coffre verrouillé : le prochain
  /// déverrouillage lira le nouveau fichier) ou si le rechargement a réussi.
  /// Renvoie `false` si le coffre est déverrouillé mais qu'aucun mot de passe
  /// n'est retenu — l'appelant décide du repli (stockage sécurisé de la
  /// biométrie, puis re-verrouillage en dernier recours). Lève
  /// [WrongPasswordException] si le nouveau fichier est chiffré avec un autre
  /// mot de passe maître (changé sur un autre appareil) : l'appelant doit
  /// alors reverrouiller.
  Future<bool> reloadAfterExternalChange() async {
    if (!isUnlocked) return true;
    final pw = _masterPassword;
    if (pw == null) return false;
    await reloadFromDisk(pw);
    return true;
  }

  // -----------------------------------------------------------------
  // CRUD entrées
  // -----------------------------------------------------------------

  /// Crée une entrée dans la racine et la sauvegarde.
  Future<Entry> addEntry(EntryDraft draft) async {
    _invalidateCaches();
    final vault = _requireVault();
    final entry = vault.rootGroup.createEntry();
    _applyDraft(entry, draft);
    await save();
    notifyListeners();
    return entry;
  }

  /// Met à jour une entrée existante et sauvegarde.
  Future<void> updateEntry(Entry entry, EntryDraft draft) async {
    _invalidateCaches();
    _requireVault();
    _applyDraft(entry, draft);
    await save();
    notifyListeners();
  }

  /// Bascule le flag favori d'une entrée et sauvegarde.
  Future<void> toggleFavorite(Entry entry) async {
    _invalidateCaches();
    entry.isFavorite = !entry.isFavorite;
    await save();
    notifyListeners();
  }

  /// Supprime une entrée (vers la corbeille) et sauvegarde.
  Future<void> deleteEntry(Entry entry) async {
    _invalidateCaches();
    final vault = _requireVault();
    vault.rootGroup.removeEntry(entry);
    await save();
    notifyListeners();
  }

  /// Supprime plusieurs entrées (vers la corbeille) et sauvegarde **une fois** :
  /// une suppression en lot ne relance pas N fois KDF + écriture du fichier.
  Future<void> deleteEntries(Iterable<Entry> entries) async {
    final list = entries.toList();
    if (list.isEmpty) return;
    _invalidateCaches();
    final vault = _requireVault();
    for (final entry in list) {
      vault.rootGroup.removeEntry(entry);
    }
    await save();
    notifyListeners();
  }

  // -----------------------------------------------------------------
  // Corbeille (recycle bin)
  // -----------------------------------------------------------------

  /// Nombre d'entrées dans la corbeille (badge de l'icône).
  int get trashCount {
    if (!isUnlocked) return 0;
    return _vault!.trashEntries.length;
  }

  /// Entrées de la corbeille (sous-groupes inclus), pour l'écran « Corbeille ».
  List<Entry> get trashEntries {
    if (!isUnlocked) return const [];
    return _vault!.trashEntries;
  }

  /// Groupe d'origine d'une entrée de la corbeille (affiché en ligne 2 : où
  /// elle sera restaurée). Vide si c'était la racine ou si le groupe a disparu.
  String trashOriginalPath(Entry entry) {
    if (!isUnlocked) return '';
    return _vault!.trashOriginalGroupName(entry);
  }

  /// Restaure une entrée de la corbeille dans son groupe d'origine et
  /// sauvegarde.
  Future<void> restoreEntry(Entry entry) async {
    _invalidateCaches();
    _requireVault().restoreEntry(entry);
    await save();
    notifyListeners();
  }

  /// Supprime **définitivement** une entrée de la corbeille et sauvegarde.
  Future<void> deleteEntryPermanently(Entry entry) async {
    _invalidateCaches();
    _requireVault().deleteEntryPermanently(entry);
    await save();
    notifyListeners();
  }

  /// Vide la corbeille (suppression définitive de tout) et sauvegarde.
  Future<void> emptyTrash() async {
    _invalidateCaches();
    _requireVault().emptyTrash();
    await save();
    notifyListeners();
  }

  // -----------------------------------------------------------------
  // Import / export CSV (navigateurs)
  // -----------------------------------------------------------------

  /// Toutes les entrées du coffre (racine et sous-groupes), **corbeille
  /// exclue** : on n'exporte ni n'importe par-dessus des entrées supprimées.
  List<Entry> get allEntries {
    if (!isUnlocked) return const [];
    return _vault!.entries;
  }

  /// Importe en une passe un lot d'entrées lues dans un CSV de navigateur.
  ///
  /// Le groupe [groupName] est créé sous la racine s'il n'existe pas encore
  /// (défaut : `Import navigateur AAAA-MM-JJ`). Toutes les entrées sont
  /// écrites puis **une seule** sauvegarde est faite : un import de 2 000
  /// lignes ne relance pas 2 000 fois KDF + écriture du fichier.
  ///
  /// Retourne le nombre d'entrées créées.
  Future<int> importEntries(
    Iterable<ImportedEntry> entries, {
    String? groupName,
    String tags = 'import',
  }) async {
    final vault = _requireVault();
    if (entries.isEmpty) return 0;
    _invalidateCaches();

    var group = vault.rootGroup;
    final name = groupName?.trim() ?? '';
    if (name.isNotEmpty) {
      group = _findOrCreateGroup(vault.rootGroup, name);
    }

    var count = 0;
    for (final imported in entries) {
      final entry = group.createEntry();
      _applyDraft(entry, _draftFromImported(imported, tags: tags));
      count++;
    }
    await save();
    notifyListeners();
    return count;
  }

  /// Exporte les entrées au format CSV des navigateurs (Chrome, Edge, Brave,
  /// Firefox, Safari savent l'importer).
  ///
  /// **Toutes** les entrées sont exportées (corbeille exceptée), y compris
  /// celles sans mot de passe : un export qui perd des lignes en silence serait
  /// trompeur. Les champs que le format à 5 colonnes ne connaît pas (carte,
  /// identité, champs personnalisés, OTP) sont déversés dans la colonne
  /// `note`, une ligne par champ (`clé: valeur`).
  ///
  /// **Clair** : le résultat contient les mots de passe en clair — l'appelant
  /// doit prévenir l'utilisateur.
  String exportCsv() {
    return exportPasswordCsv(allEntries.map(_toImportedEntry));
  }

  /// Traduit une entrée du coffre en ligne de CSV.
  ImportedEntry _toImportedEntry(Entry entry) {
    final notes = StringBuffer(entry.notes);

    void addLine(String key, String value) {
      if (value.trim().isEmpty) return;
      if (notes.isNotEmpty) notes.write('\n');
      notes.write('$key: ${value.trim()}');
    }

    // Champs de type que la CSV à 5 colonnes ne connaît pas : perdus s'ils
    // n'étaient pas reportés ici. La clé API, elle, a un champ dédié sur
    // [ImportedEntry] : l'export la reporte dans la note (voir
    // `exportPasswordCsv`), pas ici.
    addLine('cardName', entry.cardName);
    addLine('cardNumber', entry.cardNumber);
    addLine('cardExpirationDate', entry.cardExpirationDate);
    addLine('cardCVV', entry.cardCVV);
    addLine('cardBank', entry.cardBank);
    addLine('cardType', entry.cardType);
    addLine('cardCompany', entry.cardCompany);
    addLine('fullName', entry.fullName);
    addLine('firstName', entry.firstName);
    addLine('lastName', entry.lastName);
    addLine('jobTitle', entry.jobTitle);
    addLine('job', entry.job);
    addLine('organization', entry.organization);
    addLine('email', entry.email);
    addLine('cellPhone', entry.cellPhone);
    addLine('street', entry.street);
    addLine('city', entry.city);
    addLine('state', entry.state);
    addLine('zipCode', entry.zipCode);
    addLine('country', entry.country);
    addLine('passportNumber', entry.passportNumber);
    addLine('nationalIdNumber', entry.nationalIdNumber);

    return ImportedEntry(
      title: entry.title.isEmpty ? entry.url : entry.title,
      url: entry.url,
      username: entry.username,
      password: entry.password ?? '',
      apiKey: entry.apiKey,
      notes: notes.toString(),
      otpAuth: entry.otpAuth ?? '',
      // Type effectif (persisté, ou déduit des champs pour les entrées
      // antérieures au champ) : l'export le reporte dans la note.
      entryType:
          entry.entryType.isEmpty ? entry.resolvedType.name : entry.entryType,
      passkeyRelyingParty: entry.passkeyRelyingParty,
      passkeyUsername: entry.passkeyUsername,
      passkeyCredentialId: entry.passkeyCredentialId,
      passkeyUserHandle: entry.passkeyUserHandle,
      passkeyPrivateKeyPem: entry.passkeyPrivateKeyPem,
      customFields: entry.customFields,
    );
  }

  /// Cherche un sous-groupe par nom (insensible à la casse) sous [root], le
  /// crée s'il est absent.
  Group _findOrCreateGroup(Group root, String name) {
    final wanted = name.toLowerCase();
    for (final group in root.subgroups) {
      if (group.name.toLowerCase() == wanted) return group;
    }
    return root.createGroup(name);
  }

  /// Traduit une ligne de CSV en brouillon d'entrée.
  ///
  /// Le type est déduit de la ligne ([detectEntryType]) : type explicite de la
  /// source, ligne `type: …` de la note (consommée puis retirée), schéma d'URL
  /// (base de données, serveur), champs carte/identité, repli `web`.
  EntryDraft _draftFromImported(ImportedEntry imported, {required String tags}) {
    return EntryDraft(
      title: imported.title,
      url: imported.url,
      username: imported.username,
      password: imported.password,
      apiKey: imported.apiKey,
      notes: stripTypeNoteLines(imported.notes),
      otpAuth: imported.otpAuth,
      tags: tags,
      entryType: detectEntryType(imported).name,
      passkeyRelyingParty: imported.passkeyRelyingParty,
      passkeyUsername: imported.passkeyUsername,
      passkeyCredentialId: imported.passkeyCredentialId,
      passkeyUserHandle: imported.passkeyUserHandle,
      passkeyPrivateKeyPem: imported.passkeyPrivateKeyPem,
      customFields: imported.customFields,
    );
  }

  // -----------------------------------------------------------------
  // Interne
  // -----------------------------------------------------------------

  UnlockedVault _requireVault() {
    final v = _vault;
    if (v == null || v.isLocked) {
      throw StateError('vault is locked');
    }
    return v;
  }

  void _applyDraft(Entry entry, EntryDraft d) {
    entry.title = d.title;
    entry.url = d.url;
    entry.username = d.username;
    entry.password = d.password.isEmpty ? null : d.password;
    entry.apiKey = d.apiKey;
    entry.notes = d.notes;
    entry.tags = d.tags;
    entry.otpAuth = d.otpAuth;
    entry.entryType = d.entryType;
    entry.isFavorite = d.isFavorite;
    // Carte bancaire
    entry.cardName = d.cardName;
    entry.cardNumber = d.cardNumber;
    entry.cardExpirationDate = d.cardExpirationDate;
    entry.cardCVV = d.cardCVV;
    entry.cardBank = d.cardBank;
    entry.cardType = d.cardType;
    entry.cardCompany = d.cardCompany;
    // Identité
    entry.fullName = d.fullName;
    entry.firstName = d.firstName;
    entry.lastName = d.lastName;
    entry.jobTitle = d.jobTitle;
    entry.job = d.job;
    entry.organization = d.organization;
    entry.email = d.email;
    entry.cellPhone = d.cellPhone;
    entry.street = d.street;
    entry.city = d.city;
    entry.state = d.state;
    entry.zipCode = d.zipCode;
    entry.country = d.country;
    entry.passportNumber = d.passportNumber;
    entry.nationalIdNumber = d.nationalIdNumber;
    // Passkey (attributs KPEX_PASSKEY_*) : champs standards, donc absents de
    // la synchronisation des champs personnalisés ci-dessous — les éditer
    // ou supprimer d'autres champs ne les efface jamais.
    entry.passkeyRelyingParty = d.passkeyRelyingParty;
    entry.passkeyUsername = d.passkeyUsername;
    entry.passkeyCredentialId = d.passkeyCredentialId;
    entry.passkeyUserHandle = d.passkeyUserHandle;
    entry.passkeyPrivateKeyPem = d.passkeyPrivateKeyPem;
    // Champs personnalisés : synchronisation complète — on supprime ceux qui
    // ne sont plus dans le draft, puis on écrit les nouveaux.
    final existing = entry.customFields.keys.toSet();
    final draftKeys = d.customFields.keys.toSet();
    for (final key in existing.difference(draftKeys)) {
      entry.removeCustomField(key);
    }
    for (final e in d.customFields.entries) {
      entry.setCustomField(e.key, e.value.isEmpty ? null : e.value);
    }
  }

  Future<Uint8List> _writeVault(UnlockedVault vault) async {
    final bytes = await vault.save();
    await File(_vaultPath).writeAsBytes(bytes, flush: true);
    return bytes;
  }

  void _setBusy(bool busy) {
    _busy = busy;
    notifyListeners();
  }

  void _setStatus(String? status) {
    if (_status == status) return;
    _status = status;
    notifyListeners();
  }

  static String _defaultVaultPath() {
    // Sur desktop/mobile, le répertoire documents de l'app. En test, on
    // passe un chemin explicite via le constructeur.
    try {
      final dir = _appDocumentsDirSync();
      return p.join(dir, 'magicpassword.mpvault');
    } catch (_) {
      // Fallback (test, ou plateforme non supportée) : cwd.
      return p.join(Directory.current.path, 'magicpassword.mpvault');
    }
  }

  // path_provider n'a pas d'API synchrone ; on le résout une fois au
  // démarrage dans main() et on le passe au contrôleur. Ce fallback
  // synchrone sert uniquement aux tests.
  static String? _cachedDir;

  /// À appeler dans main() avant de créer le contrôleur.
  static Future<void> initVaultPath() async {
    try {
      _cachedDir = (await getApplicationDocumentsDirectory()).path;
      return;
    } catch (_) {
      // Repli ci-dessous.
    }
    // path_provider_linux >= 2.2 résout le répertoire Documents via
    // l'exécutable `xdg-user-dir` (paquet xdg-user-dirs). S'il est absent,
    // getApplicationDocumentsDirectory() lève MissingPlatformDirectoryException
    // (aucun fallback ~/Documents, contrairement aux versions antérieures).
    // Repli : ~/Documents — le même endroit que xdg-user-dir aurait retourné —
    // créé si absent ; cwd en dernier recours (HOME indisponible ou
    // ~/Documents non créable).
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      try {
        final docs = Directory(p.join(home, 'Documents'));
        if (!docs.existsSync()) docs.createSync(recursive: true);
        _cachedDir = docs.path;
        return;
      } catch (_) {
        // ~/Documents inaccessible → cwd.
      }
    }
    _cachedDir = Directory.current.path;
  }

  static String _appDocumentsDirSync() {
    final dir = _cachedDir;
    if (dir == null) throw StateError('initVaultPath() not called');
    return dir;
  }
}

/// Données d'une entrée pour la création / modification (formulaire).
class EntryDraft {
  EntryDraft({
    this.title = '',
    this.url = '',
    this.username = '',
    this.password = '',
    this.apiKey = '',
    this.notes = '',
    this.tags = '',
    this.otpAuth = '',
    this.entryType = '',
    this.isFavorite = false,
    this.cardName = '',
    this.cardNumber = '',
    this.cardExpirationDate = '',
    this.cardCVV = '',
    this.cardBank = '',
    this.cardType = '',
    this.cardCompany = '',
    this.fullName = '',
    this.firstName = '',
    this.lastName = '',
    this.jobTitle = '',
    this.job = '',
    this.organization = '',
    this.email = '',
    this.cellPhone = '',
    this.street = '',
    this.city = '',
    this.state = '',
    this.zipCode = '',
    this.country = '',
    this.passportNumber = '',
    this.nationalIdNumber = '',
    this.passkeyRelyingParty = '',
    this.passkeyUsername = '',
    this.passkeyCredentialId = '',
    this.passkeyUserHandle = '',
    this.passkeyPrivateKeyPem = '',
    this.customFields = const {},
  });

  /// Construit un draft depuis une entrée existante.
  factory EntryDraft.fromEntry(Entry e) {
    return EntryDraft(
      title: e.title,
      url: e.url,
      username: e.username,
      password: e.password ?? '',
      apiKey: e.apiKey,
      notes: e.notes,
      tags: e.tags,
      otpAuth: e.otpAuth ?? '',
      entryType: e.entryType,
      isFavorite: e.isFavorite,
      cardName: e.cardName,
      cardNumber: e.cardNumber,
      cardExpirationDate: e.cardExpirationDate,
      cardCVV: e.cardCVV,
      cardBank: e.cardBank,
      cardType: e.cardType,
      cardCompany: e.cardCompany,
      fullName: e.fullName,
      firstName: e.firstName,
      lastName: e.lastName,
      jobTitle: e.jobTitle,
      job: e.job,
      organization: e.organization,
      email: e.email,
      cellPhone: e.cellPhone,
      street: e.street,
      city: e.city,
      state: e.state,
      zipCode: e.zipCode,
      country: e.country,
      passportNumber: e.passportNumber,
      nationalIdNumber: e.nationalIdNumber,
      passkeyRelyingParty: e.passkeyRelyingParty,
      passkeyUsername: e.passkeyUsername,
      passkeyCredentialId: e.passkeyCredentialId,
      passkeyUserHandle: e.passkeyUserHandle,
      passkeyPrivateKeyPem: e.passkeyPrivateKeyPem,
      customFields: Map.of(e.customFields),
    );
  }

  String title;
  String url;
  String username;
  String password;
  String apiKey;
  String notes;
  String tags;
  String otpAuth;
  String entryType;
  bool isFavorite;
  String cardName;
  String cardNumber;
  String cardExpirationDate;
  String cardCVV;
  String cardBank;
  String cardType;
  String cardCompany;
  String fullName;
  String firstName;
  String lastName;
  String jobTitle;
  String job;
  String organization;
  String email;
  String cellPhone;
  String street;
  String city;
  String state;
  String zipCode;
  String country;
  String passportNumber;
  String nationalIdNumber;
  String passkeyRelyingParty;
  String passkeyUsername;
  String passkeyCredentialId;
  String passkeyUserHandle;
  String passkeyPrivateKeyPem;
  Map<String, String> customFields;
}

/// Fonction pure, exécutable dans un isolate de fond : pour chaque mot de
/// passe, renvoie s'il est « faible » (niveau zxcvbn < 2 — même critère que
/// le filtre « Faibles »). Doit rester en niveau supérieur : [Isolate.run]
/// ne peut exécuter que des fonctions non captives.
List<bool> _weakFlags(List<String> passwords) {
  final meter = StrengthMeter.shared;
  return [
    for (final pw in passwords) meter.evaluate(pw).level.index < 2,
  ];
}

/// Lance [_weakFlags] dans un isolate de fond.
///
/// Doit rester en niveau supérieur : les fermetures d'une même fonction
/// partagent leur contexte de captures. Si [Isolate.run] était appelé depuis
/// la méthode d'instance du contrôleur (dont le callback `.then` référence
/// des membres d'instance), la fermeture envoyée capturerait `this` — le
/// contrôleur, qui retient le coffre et ses streams, non envoyable — et
/// l'envoi échouerait (« object is unsendable »).
Future<List<bool>> _runWeakFlags(List<String> passwords) {
  return Isolate.run(() => _weakFlags(passwords));
}
