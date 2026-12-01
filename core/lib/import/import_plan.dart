/// Fusion d'un import CSV avec les entrées déjà présentes dans le coffre.
///
/// Séparé du parsing ([password_csv.dart]) : le calcul ne touche pas au coffre,
/// il ne fait que classer chaque ligne importée en *ajout*, *doublon* ou
/// *conflit*. L'app affiche le résultat, l'utilisateur décoche ce qu'il ne veut
/// pas, puis écrit (un seul `save()`).
library;

import '../vault/entry.dart';
import 'password_csv.dart';

/// Sort réservé à une ligne importée.
enum ImportAction {
  /// Aucune entrée du coffre sur le même hôte + utilisateur : à ajouter.
  add,

  /// Même hôte, même utilisateur, **même** mot de passe : rien à faire.
  duplicate,

  /// Même hôte, même utilisateur, mot de passe **différent** : à trancher.
  conflict,
}

/// Une ligne importée et son sort proposé.
class ImportPlanItem {
  const ImportPlanItem({
    required this.entry,
    required this.action,
    this.existing,
  });

  final ImportedEntry entry;
  final ImportAction action;

  /// Entrée du coffre en conflit (ou en doublon), `null` pour un ajout.
  final Entry? existing;

  /// Vrai si la ligne peut être écrite telle quelle sans arbitrage.
  bool get isSafe => action == ImportAction.add;

  @override
  String toString() => 'ImportPlanItem(${action.name}, ${entry.title})';
}

/// Plan de fusion complet : toutes les lignes, dans l'ordre du fichier.
class ImportPlan {
  const ImportPlan(this.items);

  final List<ImportPlanItem> items;

  int get length => items.length;

  bool get isEmpty => items.isEmpty;

  /// Lignes à ajouter (aucune collision).
  Iterable<ImportPlanItem> get additions =>
      items.where((i) => i.action == ImportAction.add);

  /// Doublons exacts (hôte + utilisateur + mot de passe).
  Iterable<ImportPlanItem> get duplicates =>
      items.where((i) => i.action == ImportAction.duplicate);

  /// Conflits (mot de passe différent pour le même compte).
  Iterable<ImportPlanItem> get conflicts =>
      items.where((i) => i.action == ImportAction.conflict);

  int get addCount => additions.length;

  int get duplicateCount => duplicates.length;

  int get conflictCount => conflicts.length;

  /// Lignes proposées par défaut à l'utilisateur : les ajouts, plus les
  /// conflits marqués [includeConflicts] (décochés par défaut dans l'UI).
  List<ImportPlanItem> selection({bool includeConflicts = false}) => items
      .where(
        (i) =>
            i.action == ImportAction.add ||
            (includeConflicts && i.action == ImportAction.conflict),
      )
      .toList(growable: false);

  @override
  String toString() =>
      'ImportPlan($addCount ajouts, $duplicateCount doublons, '
      '$conflictCount conflits)';
}

/// Classe chaque [incoming] en ajout / doublon / conflit face à [existing].
///
/// La comparaison porte sur [ImportedEntry.matchKey] (hôte sans `www.` +
/// utilisateur en minuscules), puis sur le mot de passe :
///
/// - clé absente du coffre → [ImportAction.add] ;
/// - clé présente avec le même mot de passe → [ImportAction.duplicate] ;
/// - clé présente avec un autre mot de passe (ou une entrée sans mot de passe,
///   qu'on ne veut pas écraser en silence) → [ImportAction.conflict].
///
/// Une ligne sans clé (ni URL ni utilisateur) est toujours un ajout.
ImportPlan planImport({
  required Iterable<Entry> existing,
  required Iterable<ImportedEntry> incoming,
}) {
  final byKey = <String, List<Entry>>{};
  for (final entry in existing) {
    final key = matchKeyOf(url: entry.url, username: entry.username);
    if (key.isEmpty) continue;
    byKey.putIfAbsent(key, () => <Entry>[]).add(entry);
  }

  final items = <ImportPlanItem>[];
  for (final entry in incoming) {
    final candidates = byKey[entry.matchKey];
    if (candidates == null || candidates.isEmpty) {
      items.add(ImportPlanItem(entry: entry, action: ImportAction.add));
      continue;
    }
    final same = candidates.where((c) => (c.password ?? '') == entry.password);
    if (same.isNotEmpty) {
      items.add(
        ImportPlanItem(
          entry: entry,
          action: ImportAction.duplicate,
          existing: same.first,
        ),
      );
    } else {
      items.add(
        ImportPlanItem(
          entry: entry,
          action: ImportAction.conflict,
          existing: candidates.first,
        ),
      );
    }
  }
  return ImportPlan(items);
}
