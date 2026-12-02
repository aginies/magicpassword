import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../state/vault_controller.dart';
import 'entry_detail_screen.dart';
import 'entry_edit_screen.dart';
import 'trash_screen.dart';
import 'widgets/entry_tile.dart';
import 'widgets/entry_type_filter.dart';
import 'widgets/sync_status.dart';

/// Écran principal du coffre : recherche, filtres, liste.
///
/// Les favoris ne sont **pas** épinglés ici : ils vivent dans l'onglet
/// « Favoris » (filtre). L'écran « À propos » est dans la barre du bas.
class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key});

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final _searchCtrl = TextEditingController();

  // Mode sélection (appui long sur une entrée) : [selecting] indique si la
  // liste est en mode sélection, [selected] les entrées sélectionnées.
  bool _selecting = false;
  final Set<Entry> _selected = {};

  @override
  void initState() {
    super.initState();
    // Le query vit dans le VaultController ; le champ de recherche doit le
    // refléter. Si ce State est recréé (rebuild complet de l'arbre), le texte
    // est restauré depuis le query — sinon le champ serait vide alors que la
    // liste resterait filtrée.
    _searchCtrl.text = context.read<VaultController>().searchQuery;
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openDetail(Entry entry) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => EntryDetailScreen(entry: entry)),
    );
  }

  Future<void> _openEdit({Entry? entry}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => EntryEditScreen(entry: entry)),
    );
  }

  Future<void> _lock() async {
    final vault = context.read<VaultController>();
    await vault.save();
    vault.lock();
  }

  // -----------------------------------------------------------------
  // Sélection multiple (appui long) + suppression en lot
  // -----------------------------------------------------------------

  /// Appui long : entre en mode sélection (ou bascule l'entrée si déjà en
  /// mode sélection).
  void _onLongPress(Entry entry) {
    if (_selecting) {
      _toggleSelect(entry);
    } else {
      _startSelection(entry);
    }
  }

  /// Entre en mode sélection avec [entry] seule sélectionnée.
  void _startSelection(Entry entry) {
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(entry);
    });
  }

  /// Bascule la sélection de [entry] ; quitte le mode sélection si plus
  /// aucune entrée n'est sélectionnée.
  void _toggleSelect(Entry entry) {
    setState(() {
      if (!_selected.remove(entry)) {
        _selected.add(entry);
      }
      if (_selected.isEmpty) _selecting = false;
    });
  }

  /// Sélectionne tout / désélectionne tout (sur les entrées visibles).
  void _toggleSelectAll() {
    final vault = context.read<VaultController>();
    final entries = vault.visibleEntries;
    final allSelected =
        entries.isNotEmpty && _selected.length == entries.length;
    setState(() {
      _selected
        ..clear()
        ..addAll(allSelected ? const <Entry>[] : entries);
      _selecting = !allSelected;
    });
  }

  /// Quitte le mode sélection.
  void _exitSelection() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  /// Demande confirmation puis supprime les entrées sélectionnées (vers la
  /// corbeille, réversible).
  Future<void> _confirmDeleteSelected() async {
    final count = _selected.length;
    if (count == 0) return;
    final l10n = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteSelectedTitle),
        content: Text(l10n.deleteSelectedMsg(count)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final vault = context.read<VaultController>();
    if (!vault.isUnlocked) return;
    // On quitte le mode sélection immédiatement (mise à jour synchrone de
    // l'UI, liste et barre disparues) puis on supprime en arrière-plan :
    // l'interface reste réactive pendant le chiffrement + écriture du coffre.
    final toDelete = Set.of(_selected);
    _exitSelection();
    await vault.deleteEntries(toDelete);
  }

  /// Barre d'actions de la sélection : compteur, tout sélectionner, supprimer,
  /// terminé.
  Widget _buildSelectionBar(BuildContext context, VaultController vault) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final count = _selected.length;
    final allSelected = count > 0 && count == vault.visibleEntries.length;
    return Material(
      elevation: 8,
      color: scheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  l10n.selectCount(count),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(
                icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
                tooltip: allSelected ? l10n.deselectAll : l10n.selectAll,
                onPressed: _toggleSelectAll,
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: l10n.delete,
                onPressed: count == 0 ? null : _confirmDeleteSelected,
              ),
              IconButton(
                icon: const Icon(Icons.done),
                tooltip: l10n.done,
                onPressed: _exitSelection,
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final vault = context.watch<VaultController>();
    final l10n = AppLocalizations.of(context);
    final entries = vault.visibleEntries;
    // Sur smartphone (écran étroit), on n'affiche que le logo : le nom du
    // coffre (ex. « MagicPassword ») prendrait trop de place dans la barre.
    final isNarrow = MediaQuery.of(context).size.width < 600;

    return Scaffold(
      appBar: AppBar(
        // Logo de l'app en haut à gauche (même pictogramme que l'écran de
        // déblocage), avant le nom du coffre.
        leading: Padding(
          padding: const EdgeInsets.only(left: 12),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.asset(
              'assets/logo.png',
              width: 32,
              height: 32,
              fit: BoxFit.cover,
            ),
          ),
        ),
        title: isNarrow
            ? null
            : Text(vault.vaultName.isEmpty ? l10n.vault : vault.vaultName),
        actions: [
          const SyncNowButton(),
          const SyncStatusIndicator(),
          // Corbeille : les entrées supprimées (restaurables). Le badge
          // indique le nombre d'entrées en attente (masqué à zéro).
          IconButton(
            icon: Badge(
              isLabelVisible: vault.trashCount > 0,
              label: Text('${vault.trashCount}'),
              child: const Icon(Icons.delete_outline),
            ),
            tooltip: l10n.trash,
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const TrashScreen()),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.lock_outline),
            tooltip: l10n.lock,
            onPressed: _lock,
          ),
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: _selecting
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openEdit(),
              icon: const Icon(Icons.add),
              label: Text(l10n.newEntry),
            ),
      bottomNavigationBar:
          _selecting ? _buildSelectionBar(context, vault) : null,
      body: Stack(
        children: [
          Column(
            children: [
              // Recherche + filtre par type d'entrée
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: SearchBar(
                        controller: _searchCtrl,
                        hintText: l10n.searchHint,
                        leading: const Icon(Icons.search),
                        trailing: [
                          if (_searchCtrl.text.isNotEmpty)
                            IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _searchCtrl.clear();
                                vault.setSearchQuery('');
                              },
                            ),
                        ],
                        onChanged: (v) => vault.setSearchQuery(v),
                      ),
                    ),
                    const SizedBox(width: 8),
                    EntryTypeFilterButton(
                      value: vault.typeFilter,
                      onChanged: vault.setTypeFilter,
                    ),
                  ],
                ),
              ),
              // Filtres
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    // Ordre : « Favoris » d'abord, puis le tag, le reste.
                    _FilterChip(
                      label: l10n.filterFavorites,
                      icon: Icons.star,
                      selected: vault.filter == EntryFilter.favorites,
                      onSelected: (_) => vault.setFilter(EntryFilter.favorites),
                    ),
                    const SizedBox(width: 8),
                    _TagFilterDropdown(
                      value: vault.tagFilter,
                      tags: vault.allTags,
                      allLabel: l10n.filterTag,
                      onChanged: vault.setTagFilter,
                    ),
                    const SizedBox(width: 8),
                    _FilterChip(
                      // Recherche active : « Filtrés (N) » (entrées
                      // correspondantes) plutôt que le total du coffre,
                      // qui ne correspondrait pas à la liste affichée.
                      label: vault.searchQuery.isEmpty
                          ? l10n.filterAllCount(vault.allEntries.length)
                          : l10n.filterFilteredCount(vault.searchMatchCount),
                      icon: Icons.list,
                      selected: vault.filter == EntryFilter.all,
                      onSelected: (_) => vault.setFilter(EntryFilter.all),
                    ),
                    const SizedBox(width: 8),
                    // Puce « Faibles » masquée pour l'instant : le filtre
                    // (EntryFilter.weak + calcul zxcvbn en fond) reste dans
                    // le contrôleur — réafficher cette puce le réactive.
                    _FilterChip(
                      label: l10n.filterReusedCount(vault.reusedCount),
                      icon: Icons.copy_all,
                      selected: vault.filter == EntryFilter.reused,
                      onSelected: (_) => vault.setFilter(EntryFilter.reused),
                    ),
                  ],
                ),
              ),
              // Liste (les favoris ne sont pas épinglés ici : onglet « Favoris »)
              Expanded(
                child: vault.isFiltering
                    // Le filtre « Faibles » attend le calcul zxcvbn en fond
                    // (isolate) : indicateur plutôt qu'une liste vide qui
                    // ressemblerait à « aucun résultat ».
                    ? const Center(child: CircularProgressIndicator())
                    : entries.isEmpty
                        ? _EmptyState(
                            isSearching:
                                vault.searchQuery.isNotEmpty ||
                                vault.typeFilter != null ||
                                vault.tagFilter.isNotEmpty ||
                                vault.filter != EntryFilter.all,
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 88),
                            itemCount: entries.length,
                            itemBuilder: (context, i) {
                              final e = entries[i];
                              return EntryTile(
                                entry: e,
                                selecting: _selecting,
                                selected: _selected.contains(e),
                                onTap: () => _selecting
                                    ? _toggleSelect(e)
                                    : _openDetail(e),
                                onLongPress: () => _onLongPress(e),
                                onFavorite: () => vault.toggleFavorite(e),
                              );
                            },
                          ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final ValueChanged<bool> onSelected;

  @override
  Widget build(BuildContext context) {
    return FilterChip(
      label: Text(label),
      avatar: Icon(icon, size: 18),
      selected: selected,
      onSelected: onSelected,
    );
  }
}

/// Liste déroulante de filtrage par tag, alignée sur la rangée de chips.
///
/// L'item « Tag » (valeur vide) désactive le filtre. Un tag filtré qui a
/// disparu du coffre reste proposé (sinon [DropdownButton] lèverait une
/// assertion) : on peut toujours le désélectionner.
class _TagFilterDropdown extends StatelessWidget {
  const _TagFilterDropdown({
    required this.value,
    required this.tags,
    required this.allLabel,
    required this.onChanged,
  });

  final String value;
  final List<String> tags;
  final String allLabel;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final items = <DropdownMenuItem<String>>[
      DropdownMenuItem(value: '', child: Text(allLabel)),
      for (final tag in tags) DropdownMenuItem(value: tag, child: Text(tag)),
      if (value.isNotEmpty && !tags.contains(value))
        DropdownMenuItem(value: value, child: Text(value)),
    ];
    return DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: value,
        hint: Text(allLabel),
        items: items,
        onChanged: (v) => onChanged(v ?? ''),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.isSearching});

  final bool isSearching;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isSearching ? Icons.search_off : Icons.lock_open,
              size: 64,
              color: scheme.outline,
            ),
            const SizedBox(height: 16),
            Text(
              isSearching ? l10n.emptyNoResults : l10n.emptyVault,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              isSearching ? l10n.emptyNoResultsHint : l10n.emptyVaultHint,
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
