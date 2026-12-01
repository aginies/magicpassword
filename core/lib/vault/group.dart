import 'package:kdbx/kdbx.dart';

import 'entry.dart';

/// Groupe typé d'un coffre.
///
/// Wrapper léger autour de [KdbxGroup] : nom, sous-groupes, entrées, et CRUD
/// (création d'entrée / de sous-groupe, suppression).
///
/// ### Suppression
///
/// [removeEntry] et [removeGroup] déplacent l'objet vers la **corbeille**
/// (recycle bin) KDBX4 — `KdbxDao.deleteEntry` / `KdbxDao.deleteGroup` du
/// package kdbx, qui la créent via `KdbxFile.getRecycleBinOrCreate` si elle
/// n'existe pas encore. C'est le comportement de KeePass/KeePassXC : la
/// suppression est réversible, et l'objet reste dans le fichier (il disparaît
/// de [UnlockedVault.entries] et [UnlockedVault.groups], qui excluent la
/// corbeille, mais reste accessible via [UnlockedVault.recycleBin]).
///
/// La suppression **définitive** est un opt-in explicite :
/// [removeEntryPermanently] / [removeGroupPermanently]
/// (`KdbxDao.deletePermanently`). Elle est irréversible et, en plus de retirer
/// l'objet de l'arbre, écrit un enregistrement de suppression (tombstone) que
/// la synchronisation rejouera sur tous les appareils — à ne proposer à
/// l'utilisateur que derrière une confirmation explicite.
///
/// ### Wrappers : identité et comparaison
///
/// [Group] (comme [Entry]) est un wrapper **jetable** : chaque accès à
/// [subgroups], [entries], [allGroups], [allEntries] ou [parent] alloue de
/// nouveaux objets. Deux wrappers du même groupe ne sont donc pas
/// `identical`, mais ils sont [==] — la comparaison passe par l'objet
/// [KdbxGroup] sous-jacent, donc par son uuid — et ont le même `hashCode`.
///
/// Conséquences : `contains()`, les clés de `Set`/`Map` et les comparaisons
/// fonctionnent ; l'identité Dart (`identical`), elle, n'est pas stable. Un UI
/// qui veut une identité stable (clé de widget, cache) doit prendre
/// `kdbxGroup.uuid`, pas le wrapper.
class Group {
  Group(this._group);

  final KdbxGroup _group;

  /// Accès sous-jacent (échapement vers l'API brute du package kdbx).
  KdbxGroup get kdbxGroup => _group;

  String get name => _group.name.get() ?? '';
  set name(String value) => _group.name.set(value);

  /// Sous-groupes directs (ordre du coffre).
  ///
  /// Voir « Wrappers » dans la doc de la classe : nouveaux objets à chaque
  /// accès, [==] par objet KDBX sous-jacent.
  List<Group> get subgroups => _group.groups.map((g) => Group(g)).toList();

  /// Entrées de ce groupe (pas celles des sous-groupes).
  List<Entry> get entries => _group.entries.map((e) => Entry(e)).toList();

  /// Tous les groupes descendants, lui-même exclu.
  ///
  /// **Ordre post-fixe** : les enfants arrivent avant leurs parents, parce que
  /// `KdbxGroup.getAllGroups()` du package kdbx concatène les descendants puis
  /// le groupe lui-même. Un UI en arbre ne doit pas compter sur cet ordre :
  /// reconstruire la hiérarchie via [parent], ou trier par [name].
  List<Group> get allGroups => _group
      .getAllGroups()
      .where((g) => g != _group)
      .map((g) => Group(g))
      .toList();

  /// Toutes les entrées de ce groupe et de tous ses sous-groupes.
  ///
  /// Même ordre post-fixe que [allGroups] : les entrées des sous-groupes les
  /// plus profonds arrivent en premier, celles de ce groupe en dernier.
  List<Entry> get allEntries =>
      _group.getAllEntries().map((e) => Entry(e)).toList();

  /// Groupe parent, null pour la racine.
  Group? get parent {
    final p = _group.parent;
    return p == null ? null : Group(p);
  }

  /// Crée une entrée dans ce groupe et la retourne.
  Entry createEntry() {
    final entry = KdbxEntry.create(_group.file, _group);
    _group.addEntry(entry);
    return Entry(entry);
  }

  /// Crée un sous-groupe nommé [name] et le retourne.
  Group createGroup(String name) {
    final group = _group.file.createGroup(parent: _group, name: name);
    return Group(group);
  }

  /// Déplace [entry] vers la corbeille (suppression réversible).
  ///
  /// L'entrée doit se trouver dans ce groupe ou dans l'un de ses
  /// sous-groupes ; sinon [ArgumentError] est levé et rien n'est supprimé.
  void removeEntry(Entry entry) {
    _checkContainsEntry(entry);
    _group.file.deleteEntry(entry.kdbxEntry);
  }

  /// Déplace [group] et tout son contenu vers la corbeille (suppression
  /// réversible).
  ///
  /// Le groupe doit être un descendant de ce groupe ; sinon [ArgumentError]
  /// est levé et rien n'est supprimé.
  void removeGroup(Group group) {
    _checkContainsGroup(group);
    _group.file.deleteGroup(group.kdbxGroup);
  }

  /// Supprime **définitivement** [entry] : irréversible, et écrit un
  /// enregistrement de suppression que la synchronisation rejouera partout.
  ///
  /// L'entrée doit se trouver dans ce groupe ou dans l'un de ses
  /// sous-groupes ; sinon [ArgumentError] est levé.
  void removeEntryPermanently(Entry entry) {
    _checkContainsEntry(entry);
    _group.file.deletePermanently(entry.kdbxEntry);
  }

  /// Supprime **définitivement** [group] et tout son contenu : irréversible,
  /// et écrit des enregistrements de suppression que la synchronisation
  /// rejouera partout.
  ///
  /// Le groupe doit être un descendant de ce groupe ; sinon [ArgumentError]
  /// est levé.
  void removeGroupPermanently(Group group) {
    _checkContainsGroup(group);
    _group.file.deletePermanently(group.kdbxGroup);
  }

  /// Vérifie que [entry] appartient à ce groupe ou à un sous-groupe.
  ///
  /// Les suppressions sont des opérations au niveau du fichier : sans ce
  /// contrôle, `groupeA.removeEntry(entreeDeGroupeB)` supprimerait l'entrée
  /// où qu'elle soit, ce que le nom de la méthode ne laisse pas attendre.
  void _checkContainsEntry(Entry entry) {
    final parent = entry.kdbxEntry.parent;
    if (parent == null || !_containsGroup(parent)) {
      throw ArgumentError.value(
        entry,
        'entry',
        'is not in group "$name" or any of its subgroups',
      );
    }
  }

  /// Vérifie que [group] est un descendant de ce groupe.
  void _checkContainsGroup(Group group) {
    if (!_containsGroup(group.kdbxGroup)) {
      throw ArgumentError.value(
        group,
        'group',
        'is not a subgroup of "$name"',
      );
    }
  }

  bool _containsGroup(KdbxGroup candidate) =>
      _group.getAllGroups().contains(candidate);

  @override
  bool operator ==(Object other) =>
      other is Group && other.kdbxGroup == kdbxGroup;

  @override
  int get hashCode => kdbxGroup.hashCode;

  @override
  String toString() => 'Group{name=$name, entries=${entries.length}}';
}
