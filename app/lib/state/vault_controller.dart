import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import '../storage/vault_storage.dart';
import 'failure.dart';

/// Préfixe du tag ajouté à l'entrée **personnelle** quand elle est copiée dans
/// un groupe (`partagé:<nom>`). Sert de repère visuel dans la liste du coffre ;
/// aucun stockage supplémentaire n'est créé. Les tags orphelins (groupe qui
/// n'existe plus) sont nettoyés par [VaultController.pruneSharedTags].
const String sharedTagPrefix = 'partagé:';

/// Taille maximale d'une pièce jointe individuelle (250 Ko) : une image
/// compressée ou un petit document, pas une bibliothèque de fichiers.
/// S'applique à tous les fichiers (le texte inclus) : un fichier texte
/// énorme alourdirait le coffre autant.
const int maxAttachmentBytes = 250 * 1024;

/// Plafond du blob de coffre personnel **côté serveur** (`_maxVaultBlobBytes`
/// du serveur, 16 Mio) : au-delà, chaque push est refusé (413) et le coffre
/// devient insynchronisable. L'app ne doit jamais produire un blob au-dessus.
const int maxVaultBlobBytes = 16 * 1024 * 1024;

/// Budget d'ajout de pièces jointes : 90 % du plafond serveur. La marge
/// (~1,6 Mio) laisse de la place aux entrées ajoutées ensuite (10 000
/// entrées ≈ 0,7 Mio, voir `core/tool/bench_vault.dart`).
const int vaultAttachmentBudget = maxVaultBlobBytes * 9 ~/ 10;

/// Taille lisible (o/Ko/Mo/Go) pour les messages d'erreur de limite.
String humanBytes(int bytes) {
  const units = <String>['o', 'Ko', 'Mo', 'Go'];
  var size = bytes.toDouble();
  var unit = 0;
  while (size >= 1024 && unit < units.length - 1) {
    size /= 1024;
    unit++;
  }
  final value = size >= 10 || unit == 0
      ? size.toStringAsFixed(0)
      : size.toStringAsFixed(1);
  return '$value ${units[unit]}';
}

/// Motif du refus d'une pièce jointe.
enum AttachmentLimitKind {
  /// Le fichier dépasse [maxAttachmentBytes].
  perFile,

  /// Le coffre projeté dépasse le budget de synchronisation.
  vaultBudget,
}

/// Refus d'ajout de pièces jointes : le fichier dépasse
/// [maxAttachmentBytes] ([AttachmentLimitKind.perFile]) ou le coffre projeté
/// dépasse le budget de synchronisation ([AttachmentLimitKind.vaultBudget]).
/// L'entrée n'est pas modifiée ; l'UI traduit [kind] en message localisé.
class AttachmentLimitException implements Exception {
  const AttachmentLimitException.perFile(this.fileName, this.size, this.limit)
    : kind = AttachmentLimitKind.perFile;

  const AttachmentLimitException.vaultBudget(
    this.fileName,
    this.size,
    this.limit,
  ) : kind = AttachmentLimitKind.vaultBudget;

  final AttachmentLimitKind kind;

  /// Nom du fichier en cause (ou `import` pour un import KDBX refusé).
  final String fileName;

  /// Taille du fichier ([AttachmentLimitKind.perFile]) ou des pièces
  /// jointes importées au total ([AttachmentLimitKind.vaultBudget] via
  /// import).
  final int size;

  /// Plafond violé ([maxAttachmentBytes] ou le budget du coffre).
  final int limit;

  @override
  String toString() =>
      'AttachmentLimitException(${kind.name}: $fileName, $size bytes, '
      'limit $limit)';
}

/// Filtre de la liste du coffre.
enum EntryFilter { all, favorites, weak, reused, breached }

/// Scanner « fuites » de mots de passe : renvoie, pour les mots de passe
/// **fuités** seulement, `mot de passe → nombre d'occurrences connues`.
///
/// L'implémentation de l'app ([createBreachScanner]) interroge l'API publique
/// « Pwned Passwords » en k-anonymat (voir `core/lib/vault/breach.dart`) :
/// seuls les 5 premiers caractères du hachage SHA-1 quittent l'appareil, le
/// mot de passe lui-même jamais. Injectable pour les tests (aucun réseau).
///
/// Le scan est **incrémental** : [onProgress] est rappelé après chaque lot
/// de requêtes avec les résultats cumulés (`foundSoFar`) et la progression
/// (`done`/`total`), pour que l'UI affiche les résultats au fil de l'eau
/// au lieu de geler jusqu'au dernier lot.
typedef BreachScan = Future<Map<String, int>> Function(
  List<String> passwords, {
  void Function(Map<String, int> foundSoFar, int done, int total)? onProgress,
});

/// Contrôleur du coffre : déverrouillage, CRUD, recherche, filtre,
/// sauvegarde, verrouillage.
///
/// Source de vérité de l'app : un coffre déverrouillé en mémoire
/// ([UnlockedVault]) + l'état de la liste (recherche, filtre).
class VaultController extends ChangeNotifier {
  VaultController({String? vaultPath, int? attachmentBudget})
    : _vaultPath = vaultPath ?? vaultStorage.defaultVaultPath,
      _attachmentBudget = attachmentBudget ?? vaultAttachmentBudget;

  /// Chemin du fichier du coffre (enveloppe MPQ1).
  final String _vaultPath;

  /// Budget du coffre projeté pour l'ajout de pièces jointes
  /// ([vaultAttachmentBudget] par défaut ; paramétrable pour les tests).
  final int _attachmentBudget;

  UnlockedVault? _vault;
  Failure? _error;
  bool _busy = false;

  /// Taille du dernier blob sauvegardé (enveloppe MPQ1 — exactement ce que
  /// le serveur plafonne à [maxVaultBlobBytes]). Mesurée à l'ouverture, au
  /// rechargement et à chaque écriture ; alimente les garde-fous de
  /// [setAttachment] et [importKdbxEntries].
  int _lastSavedSize = 0;

  /// Taille du dernier blob sauvegardé (voir [_lastSavedSize]).
  int get lastSavedSize => _lastSavedSize;

  /// Sauvegarde différée en cours (voir [scheduleSave]).
  Timer? _saveTimer;

  /// Regroupement des mutations rapprochées (favori, tag) : une seule écriture
  /// et un seul push pour une rafale de clics, au lieu d'une sauvegarde
  /// complète (~0,3–0,6 s sur un gros coffre) par clic.
  static const Duration saveDebounce = Duration(milliseconds: 400);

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

  // Résultat brut de la recherche courante (avant puce), mémoïsé par requête :
  // la liste visible et le compteur « Filtrés (N) » partent tous deux de là,
  // au lieu de reparcourir tout le coffre chacun de leur côté.
  List<Entry>? _searchResults;
  String? _searchKey;

  // Tags distincts du coffre : mémoïsés avec les données (le menu de filtrage
  // est reconstruit à chaque notification, le split+tri était refait à chaque
  // fois).
  List<String>? _allTagsCache;

  // Carte mot de passe → « faible » (niveau zxcvbn < 2), calculée dans un
  // isolate de fond : zxcvbn est la partie coûteuse du filtre « faibles »
  // (0,2–0,8 ms par mot de passe, bien plus pour les longs — clés API), et
  // évaluer tout le coffre sur le thread UI figeait l'app sur un gros coffre.
  // `null` = pas (re)calculée ; [_weakComputing] évite les doublons ;
  // [_weakGen] annule un calcul en vol quand les données changent.
  Map<String, bool>? _weakMap;
  bool _weakComputing = false;
  int _weakGen = 0;

  // Filtre « Compromis » (opt-in, voir [breachCheckEnabled]) : carte
  // `mot de passe → occurrences connues` pour les mots de passe fuités
  // seulement, produite par [breachScanner] (API « Pwned Passwords », en
  // k-anonymat). Même cycle de vie que la carte « faibles » : `null` = pas
  // (re)calculée ; [_breachGen] annule un scan en vol quand les données
  // changent ; un échec réseau tombe en **échec fermé** (carte vide +
  // [_breachFailed]) plutôt que de figer l'UI.
  BreachScan? breachScanner;

  /// Notifié sur [lock] pour que l'app vide les caches de scan réseau
  /// (hygiène mémoire — le cache de préfixes de `createBreachScanner` ne
  /// survivrait autrement qu'à toute la session). Branché dans `main`.
  void Function()? onBreachCacheClear;
  bool _breachCheckEnabledValue = false;
  Map<String, int>? _breachedMap;
  bool _breachComputing = false;
  int _breachGen = 0;
  bool _breachFailed = false;

  // Progression du scan incrémental : préfixes déjà téléchargés sur le total
  // (renseigné par le premier rappel de `onProgress` ; voir
  // [breachScanProgress]).
  int _breachDone = 0;
  int _breachTotal = 0;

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
  Failure? get error => _error;

  /// Clé du statut d'avancement (voir [_status]), pour l'écran de déblocage.
  String? get status => _status;
  String get searchQuery => _searchQuery;
  EntryFilter get filter => _filter;

  /// Type d'entrée filtré (`null` = tous les types, défaut).
  EntryType? get typeFilter => _typeFilter;

  /// Tag filtré (`''` = tous les tags, défaut).
  String get tagFilter => _tagFilter;

  /// Tags distincts du coffre (triés, corbeille exclue), pour le menu de
  /// filtrage.
  ///
  /// Mémoïsé et invalidé avec les données ([_invalidateCaches]) : la rangée
  /// de filtres se reconstruit à chaque notification, mais les tags ne
  /// changent qu'à l'édition d'une entrée.
  List<String> get allTags {
    if (!isUnlocked) return const [];
    final cached = _allTagsCache;
    if (cached != null) return cached;
    final tags = <String>{};
    for (final e in _vault!.entries) {
      for (final t in e.tags.split(RegExp(r'[,.\s]+'))) {
        if (t.isNotEmpty) tags.add(t);
      }
    }
    return _allTagsCache = tags.toList()..sort();
  }

  /// Nom du coffre (vide si verrouillé).
  String get vaultName => isUnlocked ? _vault!.name : '';

  /// Matériau de clé du coffre déverrouillé, pour sceller des secrets à
  /// destination des **autres appareils du même compte** (clés de groupes de
  /// partage — voir `GroupKeySeal` dans `core`). `null` quand le coffre est
  /// verrouillé.
  ///
  /// C'est la clé KDF de l'enveloppe (sortie Argon2 du mot de passe maître) :
  /// identique sur tous les appareils qui ouvrent ce coffre, jamais connue du
  /// serveur. À ne pas employer telle quelle comme clé — le consommateur la
  /// passe par HKDF (séparation de domaine) — ni la conserver : c'est le
  /// tampon vivant du coffre, [lock] le met à zéro.
  Uint8List? get keyMaterial =>
      isUnlocked ? _vault!.cachedKey.transformedKey : null;

  /// Indique si un fichier de coffre existe déjà sur le disque.
  static Future<bool> vaultExists({String? path}) async {
    final path_ = path ?? vaultStorage.defaultVaultPath;
    return vaultStorage.exists(path_);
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
  ///
  /// **Getter pur** : il ne déclenche rien. Lancer l'isolate ici revenait à
  /// démarrer du travail asynchrone depuis un `build` (effet de bord dans un
  /// getter, notification en plein build) ; ce sont les mutations
  /// (`setFilter`, [_invalidateCaches]) qui lancent le calcul.
  List<Entry> get visibleEntries {
    if (!isUnlocked) return const [];
    final key = '$_filter|$_searchQuery|${_typeFilter?.name ?? ''}|$_tagFilter';
    final cached = _listCache;
    if (cached != null && _listCacheKey == key) return cached;
    if ((_filter == EntryFilter.weak && _weakMap == null) ||
        (_filter == EntryFilter.breached && _breachedMap == null)) {
      // Carte en cours de calcul (isolate / scan réseau) : liste vide, voir
      // [isFiltering].
      return const [];
    }
    final list = _computeVisibleEntries();
    _listCache = list;
    _listCacheKey = key;
    return list;
  }

  /// Vrai pendant que le filtre « faibles » attend le calcul zxcvbn en fond
  /// (isolate) ou que le filtre « Compromis » attend le scan k-anonymat :
  /// l'UI affiche un indicateur au lieu d'une liste vide.
  bool get isFiltering => isUnlocked && switch (_filter) {
    EntryFilter.weak => _weakMap == null,
    EntryFilter.breached => _breachedMap == null,
    _ => false,
  };

  /// Vérification des fuites activée (miroir de `Settings.breachCheckEnabled`,
  /// posé par l'app au démarrage et à chaque changement de réglage).
  ///
  /// Opt-in : tant qu'il est false, aucun requête réseau n'est émise et la
  /// puce « Compromis » est masquée ([breachScan] reste inerte).
  bool get breachCheckEnabled => _breachCheckEnabledValue;

  set breachCheckEnabled(bool value) {
    if (_breachCheckEnabledValue == value) return;
    _breachCheckEnabledValue = value;
    // Désactiver efface les résultats du scan (et retire le filtre s'il est
    // actif) ; réactiver force un nouveau scan à la prochaine sélection.
    _breachedMap = null;
    _breachComputing = false; // le scan en vol (s'il y en a un) est orphelin
    _breachFailed = false;
    _breachGen++;
    if (!value && _filter == EntryFilter.breached) {
      _filter = EntryFilter.all;
    }
    _invalidateListCache();
    notifyListeners();
  }

  /// Le dernier scan « Compromis » a échoué (réseau) : l'UI peut le signaler
  /// au lieu d'un vide trompeur. Échec **fermé** : aucune entrée non vérifiée
  /// n'est présentée comme compromise (ni comme saine) ; les lots déjà
  /// vérifiés avant la panne sont conservés.
  bool get breachScanFailed => _breachFailed;

  /// Scan « Compromis » en cours : des lots de requêtes sont en vol. L'UI
  /// affiche une barre de progression même si des résultats partiels sont
  /// déjà listés (la liste grossit lot après lot).
  bool get breachScanning => _breachComputing;

  /// Progression du scan en cours (`0.0`..`1.0`), ou `null` tant que le
  /// total n'est pas connu (avant le premier lot terminé) : l'UI affiche
  /// alors une progression indéterminée.
  double? get breachScanProgress =>
      _breachTotal == 0 ? null : _breachDone / _breachTotal;

  /// Lance le scan « Compromis » si nécessaire (filtre actif, réglage activé,
  /// scan pas encore fait). Appelé par [setFilter] et [_invalidateCaches],
  /// jamais par un getter.
  void _ensureBreachMap() {
    if (_breachedMap != null || _breachComputing) return;
    final vault = _vault;
    if (vault == null) return;
    final scanner = breachScanner;
    if (!breachCheckEnabled || scanner == null) {
      // Opt-in éteint : échec fermé, aucune requête réseau n'est émise.
      _breachedMap = const {};
      _invalidateListCache();
      notifyListeners();
      return;
    }
    _breachComputing = true;
    _breachFailed = false;
    _breachDone = 0;
    _breachTotal = 0;
    final gen = _breachGen;
    final passwords = <String>[
      for (final e in vault.entries)
        if (e.password case final pw? when pw.isNotEmpty) pw,
    ];
    scanner(passwords, onProgress: (found, done, total) {
      if (gen != _breachGen) return; // données changées : scan obsolète
      // Résultats partiels publiés tout de suite : la liste se remplit lot
      // après lot au lieu d'attendre le dernier (coffre énorme).
      _breachedMap = found;
      _breachDone = done;
      _breachTotal = total;
      _invalidateListCache();
      notifyListeners();
    }).then((counts) {
      // Scan obsolète (données changées en cours de route) : un scan plus
      // récent possède désormais l'état — on n'y touche pas (pas même le
      // drapeau « en cours », sinon on l'éteindrait pour le nouveau scan).
      if (gen != _breachGen) return;
      _breachComputing = false;
      _breachedMap = counts;
      _invalidateListCache();
      notifyListeners();
    }, onError: (Object _) {
      if (gen != _breachGen) return; // idem : scan obsolète
      _breachComputing = false;
      // Échec réseau : échec fermé pour ce qui n'a pas été vérifié — on
      // **conserve** les lots déjà confirmés (vrais) plutôt que de tout
      // jeter, et on signale la panne au lieu de figer l'UI.
      _breachedMap ??= const {};
      _breachFailed = true;
      _invalidateListCache();
      notifyListeners();
    });
  }

  /// Lance le calcul de la carte « faibles » dans un isolate de fond
  /// (une seule fois tant que [_weakMap] n'est pas prêt). À l'arrivée : si
  /// les données n'ont pas changé entre-temps ([_weakGen]), on stocke la
  /// carte, invalide le cache de liste et notifie — la liste se remplit.
  ///
  /// Appelé par les mutations ([setFilter], [_invalidateCaches]) et par les
  /// tests, jamais par un getter : c'est le point où l'on accepte un effet de
  /// bord, et il est explicite.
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
    var list = _searchMatches();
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
      case EntryFilter.breached:
        // Carte produite par le scan k-anonymat (voir [_ensureBreachMap]).
        final counts = _breachedMap ?? const <String, int>{};
        list = list.where((e) {
          final pw = e.password;
          return pw != null && pw.isNotEmpty && (counts[pw] ?? 0) > 0;
        }).toList();
    }
    return list;
  }

  /// Entrées correspondant à la recherche courante (corbeille exclue, avant
  /// puce de filtre), mémoïsées par requête.
  ///
  /// Source unique de [visibleEntries] et de [searchMatchCount] : chacun
  /// reparcourait tout le coffre de son côté (deux passes de recherche par
  /// rebuild de l'écran principal).
  List<Entry> _searchMatches() {
    final query = _searchQuery;
    final cached = _searchResults;
    if (cached != null && _searchKey == query) return cached;
    final list = query.isEmpty ? _vault!.entries : _vault!.search(query);
    _searchKey = query;
    return _searchResults = list;
  }

  /// Invalide le cache de la liste visible (à appeler avant toute mutation).
  void _invalidateListCache() {
    _listCache = null;
    _listCacheKey = null;
    _reusedGroupsCache = null;
    _reusedGroupsKey = null;
    _searchResults = null;
    _searchKey = null;
    _allTagsCache = null;
  }

  /// Invalide les caches après un changement de données : liste visible,
  /// carte « faibles » (les mots de passe ont pu changer) et compteur
  /// « réutilisés » ; [_weakGen]++ annue au passage tout calcul zxcvbn en vol.
  void _invalidateCaches() {
    _invalidateListCache();
    _weakMap = null;
    _weakGen++;
    _reusedCount = null;
    // Filtre « faibles » actif : les mots de passe ont pu changer, on relance
    // le calcul tout de suite (le getter [visibleEntries] ne le fait plus).
    if (isUnlocked && _filter == EntryFilter.weak) _ensureWeakMap();
    // Idem pour le scan « Compromis » : les prefixes déjà vus sont cachés
    // côté scanner, donc un re-scan ne re-télécharge que les nouveautes.
    // Le scan en vol est abandonné (gen incrémentée) : sans remise à false
    // de [_breachComputing], [_ensureBreachMap] refuserait de relancer et
    // le filtre resterait bloqué sur son indicateur.
    _breachedMap = null;
    _breachComputing = false;
    _breachFailed = false;
    _breachGen++;
    if (isUnlocked && _filter == EntryFilter.breached) _ensureBreachMap();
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
    return _searchMatches().length;
  }

  // -----------------------------------------------------------------
  // Recherche / filtre
  // -----------------------------------------------------------------

  void setSearchQuery(String query) {
    if (_searchQuery == query) return;
    final starting = _searchQuery.isEmpty && query.isNotEmpty;
    _searchQuery = query;
    // Démarrer une recherche bascule sur « Tous » : rester sur « Favoris » ou
    // « Réutilisés » restreindrait la recherche à l'onglet courant (l'onglet
    // « Réutilisés » l'ignorait même complètement) — on cherchait quelque
    // chose de présent et on ne le trouvait pas.
    // Seule la *première* frappe bascule : re-choisir « Favoris » pendant une
    // recherche permet de chercher dans ses favoris, sans être ramené de force.
    if (starting &&
        (_filter == EntryFilter.favorites || _filter == EntryFilter.reused)) {
      _filter = EntryFilter.all;
    }
    notifyListeners();
  }

  void setFilter(EntryFilter filter) {
    if (_filter == filter) return;
    _filter = filter;
    // Le filtre « faibles » a besoin de la carte zxcvbn : on la lance ici (au
    // changement de filtre), pas depuis le getter de la liste.
    if (filter == EntryFilter.weak) _ensureWeakMap();
    // Le filtre « Compromis » a besoin du scan k-anonymat (opt-in) : idem.
    if (filter == EntryFilter.breached) _ensureBreachMap();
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
    } catch (e) {
      // `Object` et non `Exception` : un `Error` (une API absente de la
      // plateforme, un `RangeError`…) traversait ce `catch` — l'écran restait
      // sans message ni progression.
      _error = Failure(FailureKind.vaultCreateFailed, '$e');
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
      if (!vaultStorage.exists(_vaultPath)) {
        _error = Failure(FailureKind.vaultMissing);
        notifyListeners();
        return;
      }
      final bytes = vaultStorage.readBytes(_vaultPath);
      _lastSavedSize = bytes.length;
      _setStatus('decrypting');
      final vault = await VaultFile.open(bytes, password);
      _vault = vault;
      _masterPassword = password;
      _error = null;
      _invalidateCaches();
      notifyListeners();
    } on WrongPasswordException {
      _error = Failure(FailureKind.vaultWrongPassword);
      notifyListeners();
    } on CorruptVaultException catch (e) {
      _error = Failure(FailureKind.vaultCorrupt, e.message);
      notifyListeners();
    } catch (e) {
      // `Object` : voir `create()` — un `Error` doit produire un message, pas
      // un déverrouillage silencieusement mort.
      _error = Failure(FailureKind.vaultOpenFailed, '$e');
      notifyListeners();
    } finally {
      _setStatus(null);
      _setBusy(false);
    }
  }

  /// Verrouille le coffre et efface la clé KDF en mémoire.
  ///
  /// Une sauvegarde encore différée ([scheduleSave]) ou des objets modifiés ne
  /// doivent pas être perdus par le verrouillage (auto-lock, verrou manuel) :
  /// le blob est écrit **avant** que la clé ne soit effacée.
  void lock() {
    final vault = _vault;
    if (vault != null) _flushBeforeLock(vault);
    _vault = null;
    _masterPassword = null;
    _searchQuery = '';
    _filter = EntryFilter.favorites;
    _invalidateCaches();
    onBreachCacheClear?.call();
    notifyListeners();
  }

  /// Écrit une dernière fois le coffre qui va être verrouillé.
  ///
  /// [lock] est synchrone (appelé par l'auto-lock et par l'UI) : l'écriture ne
  /// peut pas être attendue, mais elle doit précéder l'effacement de la clé KDF
  /// — d'où le `unawaited` + verrouillage en fin de chaîne.
  void _flushBeforeLock(UnlockedVault vault) {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!vault.isDirty) {
      vault.lock();
      return;
    }
    unawaited(
      _writeVault(vault)
          .then((bytes) => onSaved?.call(bytes))
          .catchError((Object e) {
            _error = Failure(FailureKind.vaultSaveFailed, '$e');
            notifyListeners();
          })
          .whenComplete(vault.lock),
    );
  }

  /// Sauvegarde le coffre sur le disque (zéro KDF) et pousse le blob vers le
  /// serveur de sync (si connecté).
  ///
  /// Ne fait rien si le coffre n'a pas changé : la sérialisation + le
  /// chiffrement du KDBX4 (~0,6 s pour 250 Ko) et l'envoi du blob entier
  /// n'ont aucun intérêt quand rien n'a bougé (verrouillage, pull de synchro,
  /// `save()` défensif dans l'UI). [force] écrit même sans modification.
  Future<void> save({bool force = false}) async {
    if (!isUnlocked) return;
    final vault = _vault!;
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!force && !vault.isDirty) return;
    _setBusy(true);
    try {
      final bytes = await _writeVault(vault);
      await onSaved?.call(bytes);
      notifyListeners();
    } on Exception catch (e) {
      _error = Failure(FailureKind.vaultSaveFailed, '$e');
      notifyListeners();
    } finally {
      _setBusy(false);
    }
  }

  /// Programme une sauvegarde dans [saveDebounce] (voir [save]).
  ///
  /// Pour les mutations « légères » d'un objet déjà ouvert (favori, tag) :
  /// cliquer trois fois sur l'étoile ne doit produire qu'une écriture. Le
  /// contenu est modifié tout de suite en mémoire (`notifyListeners`), seule
  /// l'écriture attend ; [lock] et [save] la vident.
  void scheduleSave() {
    if (!isUnlocked) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDebounce, () {
      _saveTimer = null;
      unawaited(save());
    });
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveTimer = null;
    // Rien ne viendra plus vider la sauvegarde différée : on l'écrit.
    final vault = _vault;
    if (vault != null && vault.isDirty) {
      unawaited(
        _writeVault(vault).catchError((Object _) => Uint8List(0)),
      );
    }
    super.dispose();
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
      // `force` : le changement porte sur les identifiants/en-têtes du coffre,
      // pas sur ses objets — le dirty check ne le verrait pas et le fichier
      // resterait chiffré avec l'ancien mot de passe.
      await save(force: true);
    } on Exception catch (e) {
      _error = Failure(FailureKind.vaultChangePasswordFailed, '$e');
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
      final bytes = vaultStorage.readBytes(_vaultPath);
      _lastSavedSize = bytes.length;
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
    draft.applyTo(entry);
    await save();
    notifyListeners();
    return entry;
  }

  /// Met à jour une entrée existante et sauvegarde.
  Future<void> updateEntry(Entry entry, EntryDraft draft) async {
    _invalidateCaches();
    _requireVault();
    draft.applyTo(entry);
    await save();
    notifyListeners();
  }

  /// Ajoute [tag] aux tags de [entry] (sans doublon) et sauvegarde.
  ///
  /// Sert au marquage `partagé:<groupe>` posé sur l'entrée personnelle
  /// lorsqu'elle est copiée dans un coffre de groupe.
  Future<void> addTag(Entry entry, String tag) async {
    final current = entry.tags
        .split(RegExp(r'[,.]\s*|\s+'))
        .where((t) => t.isNotEmpty)
        .toList();
    if (current.contains(tag)) return;
    _invalidateCaches();
    entry.tags = [...current, tag].join(', ');
    scheduleSave();
    notifyListeners();
  }

  /// Retire les tags `partagé:<groupe>` dont le groupe n'existe plus
  /// ([currentGroupNames] = noms des groupes actuellement connus) et sauvegarde
  /// si quelque chose a changé.
  ///
  /// Le marquage [sharedTagPrefix] est purement visuel : sans ce nettoyage, un
  /// tag « partagé : XX » survivrait éternellement à la suppression ou au
  /// départ du groupe, et l'entrée afficherait un partage fantôme. Appelé après
  /// chaque rechargement réussi de la liste des groupes ([GroupController]).
  /// Ne fait rien si le coffre est verrouillé.
  Future<void> pruneSharedTags(Set<String> currentGroupNames) async {
    if (!isUnlocked) return;
    var changed = false;
    for (final e in _vault!.entries) {
      if (!e.tags.contains(sharedTagPrefix)) continue;
      final tags = e.tags
          .split(RegExp(r'[,.]\s*|\s+'))
          .where((t) => t.isNotEmpty)
          .toList();
      final kept = tags
          .where((t) =>
              !t.startsWith(sharedTagPrefix) ||
              currentGroupNames.contains(t.substring(sharedTagPrefix.length)))
          .toList();
      if (kept.length == tags.length) continue;
      e.tags = kept.join(', ');
      changed = true;
    }
    if (!changed) return;
    _invalidateCaches();
    scheduleSave();
    notifyListeners();
  }

  /// Bascule le flag favori d'une entrée et sauvegarde.
  Future<void> toggleFavorite(Entry entry) async {
    _invalidateCaches();
    entry.isFavorite = !entry.isFavorite;
    scheduleSave();
    notifyListeners();
  }

  /// Ajoute ou remplace la pièce jointe [name] sur [entry] et sauvegarde.
  ///
  /// Deux garde-fous **avant** toute écriture (le blob serveur est plafonné
  /// à [maxVaultBlobBytes] : au-delà, le coffre devient insynchronisable) :
  /// - le fichier ne dépasse pas [maxAttachmentBytes] ;
  /// - le coffre projeté (dernier blob sauvegardé + croissance nette) reste
  ///   sous [_attachmentBudget]. Remplacer une pièce jointe du même nom ne
  ///   compte que la différence de taille.
  ///
  /// Lève [AttachmentLimitException] si l'un des deux est violé — l'entrée
  /// n'est pas modifiée.
  Future<void> setAttachment(Entry entry, String name, Uint8List bytes) async {
    _requireVault();
    if (bytes.length > maxAttachmentBytes) {
      throw AttachmentLimitException.perFile(name, bytes.length,
          maxAttachmentBytes);
    }
    var replaced = 0;
    for (final a in entry.attachments) {
      if (a.name == name) {
        replaced = a.bytes.length;
        break;
      }
    }
    if (_lastSavedSize + (bytes.length - replaced) > _attachmentBudget) {
      throw AttachmentLimitException.vaultBudget(
          name, bytes.length, _attachmentBudget);
    }
    _invalidateCaches();
    entry.setAttachment(name, bytes);
    await save();
    notifyListeners();
  }

  /// Supprime la pièce jointe [name] de [entry] et sauvegarde.
  Future<void> removeAttachment(Entry entry, String name) async {
    _invalidateCaches();
    _requireVault();
    entry.removeAttachment(name);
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

  /// Duplique [entry] dans son groupe : copie complète des champs (via
  /// [EntryDraft] — source de vérité unique du formulaire), du favori et des
  /// champs personnalisés. Si [titleSuffix] est non vide, il est adossé au
  /// titre de la copie (l'UI passe le « (copie) » localisé) ; un titre vide
  /// reste vide.
  ///
  /// Renvoie la nouvelle entrée, ou `null` si le coffre est verrouillé. La
  /// copie est un objet indépendant : modifier ou supprimer l'une n'affecte
  /// pas l'autre.
  Future<Entry?> duplicateEntry(Entry entry, {String titleSuffix = ''}) async {
    if (!isUnlocked) return null;
    _invalidateCaches();
    final vault = _requireVault();
    final group = entry.group ?? vault.rootGroup;
    final copy = group.createEntry();
    EntryDraft.fromEntry(entry).applyTo(copy);
    if (titleSuffix.isNotEmpty && entry.title.isNotEmpty) {
      copy.title = '${entry.title} $titleSuffix';
    }
    await save();
    notifyListeners();
    return copy;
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
      _draftFromImported(imported, tags: tags).applyTo(entry);
      count++;
    }
    await save();
    notifyListeners();
    return count;
  }

  /// Exporte le coffre **chiffré et sans perte** : les octets du fichier de
  /// coffre lui-même (enveloppe MPQ1 — KDBX4 interne chiffré, couche PQC).
  /// Se rouvre avec le mot de passe maître ([VaultFile.open]) ; c'est la
  /// sortie « passe-partout » du coffre, contrairement au CSV qui est en
  /// clair et partiell. L'appelant écrit le résultat sur disque.
  Future<Uint8List> exportKdbx() async {
    return _requireVault().save();
  }

  /// Importe des entrées photographiées d'un fichier KDBX ([KdbxImportEntry],
  /// voir `parseKdbxForImport`) dans [groupName] (racine si vide) et
  /// sauvegarde. Renvoie le nombre d'entrées écrites.
  ///
  /// Écriture **sans perte** : tous les champs typés (carte, identité,
  /// GnuPG, passkey…), les champs personnalisés et le favori sont posés
  /// tels quels — contrairement au chemin CSV ([importEntries]) qui ne
  /// connaît qu'un sous-ensemble de champs.
  Future<int> importKdbxEntries(
    Iterable<KdbxImportEntry> entries, {
    String? groupName,
  }) async {
    final vault = _requireVault();
    if (entries.isEmpty) return 0;
    // Garde-fou **avant** toute écriture : les pièces jointes importées sont
    // des ajouts purs (entrées neuves) — si le coffre projeté dépasse le
    // budget, l'import est refusé en bloc plutôt qu'échoué à moitié (coffre
    // partiellement importé et insynchronisable).
    var importedBytes = 0;
    for (final imported in entries) {
      for (final attachment in imported.attachments) {
        importedBytes += attachment.bytes.length;
      }
    }
    if (importedBytes > 0 &&
        _lastSavedSize + importedBytes > _attachmentBudget) {
      throw AttachmentLimitException.vaultBudget(
          'import', importedBytes, _attachmentBudget);
    }
    _invalidateCaches();

    var group = vault.rootGroup;
    final name = groupName?.trim() ?? '';
    if (name.isNotEmpty) {
      group = _findOrCreateGroup(vault.rootGroup, name);
    }

    var count = 0;
    for (final imported in entries) {
      final entry = group.createEntry();
      _draftFromKdbx(imported).applyTo(entry);
      // Pièces jointes : les octets photographiés sont recopiés (sinon les
      // fichiers d'un KDBX importé seraient perdus à l'import).
      for (final attachment in imported.attachments) {
        entry.setAttachment(attachment.name, attachment.bytes);
      }
      count++;
    }
    await save();
    notifyListeners();
    return count;
  }

  /// Brouillon sans perte depuis une entrée KDBX importée : champs typés,
  /// champs personnalisés, favori. Les champs absents de la photographie
  /// restent vides ([EntryDraft] les vide à l'écriture — cible neuve, pas de
  /// risque).
  EntryDraft _draftFromKdbx(KdbxImportEntry imported) {
    return EntryDraft.fromFields({
      for (final field in EntryField.values) field: imported.fields[field] ?? '',
    })
      ..isFavorite = imported.isFavorite
      ..customFields = Map.of(imported.customFields);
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
  /// **Les attributs passkey, eux, ne sont jamais exportés** (décision
  /// 2026-12-10) : la clé privée d'un passkey *est* l'identifiant de connexion
  /// du compte, au même titre qu'une clé secrète GnuPG, et le CSV est un
  /// fichier texte clair. L'entrée est néanmoins exportée — sauter la ligne
  /// entière perdrait son mot de passe, ce qui serait pire que la retenue.
  /// Voir [_toImportedEntry] et [passkeyEntryCount].
  ///
  /// **Clair** : le résultat contient les mots de passe en clair — l'appelant
  /// doit prévenir l'utilisateur.
  String exportCsv() {
    // Le matériel GnuPG n'est **jamais** exporté en clair (décision
    // 2026-12-09, plan `plan/2026-12-09_gnupg.md`) : exception assumée à
    // l'invariant « rien ne doit disparaître » du CSV. Les entrées qui en
    // portent une sont sautées, et le dialogue d'export le signale via
    // [gnupgEntryCount] — la perte n'est jamais silencieuse. La sortie
    // supported d'une clé GnuPG est le fichier .asc (phase 4 du plan).
    return exportPasswordCsv(
      allEntries.where((e) => !e.hasGnupg).map(_toImportedEntry),
    );
  }

  /// Nombre d'entrées du coffre portant du matériel GnuPG — jamais exportées
  /// en CSV (voir [exportCsv]) ; affiché dans le dialogue d'export.
  int get gnupgEntryCount => allEntries.where((e) => e.hasGnupg).length;

  /// Nombre d'entrées du coffre portant au moins un attribut passkey — dont la
  /// clé privée n'est **jamais** exportée en CSV (voir [exportCsv]) ; affiché
  /// dans le dialogue d'export, comme [gnupgEntryCount].
  int get passkeyEntryCount =>
      allEntries.where((e) => !e.hasGnupg && e.hasAnyPasskey).length;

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

    // Attributs passkey : volontairement absents du CSV (voir [exportCsv]).
    // Le marqueur tient l'invariant « rien ne disparaît en silence » sans
    // publier le matériel : il n'est pas relu comme un attribut à l'import,
    // `extractPasskeyFromNotes` ne connaissant que `passkeyRelyingParty`,
    // `passkeyCredentialId`, `KPEX_PASSKEY_*`, etc. — pas `passkey`.
    if (entry.hasAnyPasskey) {
      addLine(
        'passkey',
        'withheld (never exported in clear, still in the vault)',
      );
    }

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
      // Aucun champ passkey ne part : la retenue est **déjà** garantie par
      // `core` (`exportPasswordCsv` ignore `passkeyPrivateKeyPem`, quel que
      // soit l'appelant). Le filtre d'ici n'est que de la défense en
      // profondeur — il garde l'export de l'app cohérent même si la politique
      // de `core` changeait — et pas le seul rempart.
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
    return EntryDraft.fromFields({
      EntryField.title: imported.title,
      EntryField.url: imported.url,
      EntryField.username: imported.username,
      EntryField.password: imported.password,
      EntryField.apiKey: imported.apiKey,
      EntryField.notes: stripTypeNoteLines(imported.notes),
      EntryField.otpAuth: imported.otpAuth,
      EntryField.tags: tags,
      EntryField.entryType: detectEntryType(imported).name,
      EntryField.passkeyRelyingParty: imported.passkeyRelyingParty,
      EntryField.passkeyUsername: imported.passkeyUsername,
      EntryField.passkeyCredentialId: imported.passkeyCredentialId,
      EntryField.passkeyUserHandle: imported.passkeyUserHandle,
      EntryField.passkeyPrivateKeyPem: imported.passkeyPrivateKeyPem,
    })..customFields = Map.of(imported.customFields);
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

  Future<Uint8List> _writeVault(UnlockedVault vault) async {
    final bytes = await vault.save();
    _lastSavedSize = bytes.length;
    await vaultStorage.writeBytes(_vaultPath, bytes);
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

  /// À appeler dans main() avant de créer le contrôleur.
  ///
  /// [vaultPath] impose un emplacement précis au coffre (argument `--vault`
  /// ou variable `MAGICPASSWORD_VAULT`) ; `null` garde l'emplacement par
  /// défaut (dossier de données de l'app, XDG sous Linux).
  static Future<void> initVaultPath({String? vaultPath}) =>
      vaultStorage.init(vaultPath: vaultPath);
}

/// Données d'une entrée pour la création / modification (formulaire).
///
/// Les champs texte ne sont **pas** déclarés ici : ils viennent de la table
/// `EntryField` du cœur (`Entry.readField` / `Entry.writeField`). Ajouter un
/// champ au modèle le rend donc disponible dans le brouillon sans toucher
/// [fromEntry], [applyTo] ni les écrans — auparavant la liste des 36 champs
/// était recopiée à quatre endroits, et un oubli passait silencieusement
/// (champ perdu à l'enregistrement).
class EntryDraft {
  EntryDraft() : _text = {};

  /// Brouillon limité aux champs fournis (import CSV, tests) : les autres
  /// restent vides et videront le champ correspondant à l'enregistrement.
  EntryDraft.fromFields(Map<EntryField, String> fields) : _text = Map.of(fields);

  /// Construit un brouillon depuis une entrée existante.
  factory EntryDraft.fromEntry(Entry entry) => EntryDraft.fromFields({
    for (final field in EntryField.values) field: entry.readField(field),
  })
    ..isFavorite = entry.isFavorite
    ..customFields = Map.of(entry.customFields);

  /// Valeurs des champs texte, par champ (absente = vide).
  final Map<EntryField, String> _text;

  /// Valeur du champ texte [field] (`''` s'il est vide).
  String operator [](EntryField field) => _text[field] ?? '';

  /// Fixe le champ texte [field].
  void operator []=(EntryField field, String value) => _text[field] = value;

  bool isFavorite = false;

  Map<String, String> customFields = const {};

  /// Écrit le brouillon dans [entry] : champs texte (convention « vide ==
  /// absent » du cœur : une valeur vide supprime le champ), favori, puis
  /// synchronisation **complète** des champs personnalisés (ceux absents du
  /// brouillon sont supprimés).
  void applyTo(Entry entry) {
    for (final field in EntryField.values) {
      entry.writeField(field, this[field]);
    }
    entry.isFavorite = isFavorite;
    final existing = entry.customFields.keys.toSet();
    final draftKeys = customFields.keys.toSet();
    for (final key in existing.difference(draftKeys)) {
      entry.removeCustomField(key);
    }
    for (final e in customFields.entries) {
      entry.setCustomField(e.key, e.value.isEmpty ? null : e.value);
    }
  }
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
