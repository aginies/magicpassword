import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../lock/user_activity.dart';
import '../platform/camera.dart';
import '../platform/secure_clipboard.dart';
import '../state/group_controller.dart';
import '../state/otp_entry.dart';
import '../state/vault_controller.dart';
import 'entry_detail_screen.dart';
import 'entry_edit_screen.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/empty_state.dart';
import 'widgets/entry_tile.dart';
import 'widgets/entry_type_filter.dart';
import 'widgets/qr_scanner_screen.dart';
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

  Future<void> _openEdit({Entry? entry, EntryDraft? draft}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EntryEditScreen(entry: entry, draft: draft),
      ),
    );
  }

  /// Ajout depuis un QR code 2FA (bouton QR, smartphones uniquement) :
  /// scan → brouillon d'entrée web prérempli (titre, identifiant, URL, OTP) →
  /// formulaire ouvert pour revoir et enregistrer (le mot de passe n'est pas
  /// dans le QR).
  Future<void> _addFromQr() async {
    final l10n = AppLocalizations.of(context);
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => QrScannerScreen(title: l10n.scanOtpQr),
      ),
    );
    if (raw == null || !mounted) return;
    final draft = draftFromOtpAuthUri(raw);
    if (draft == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l10n.otpQrInvalid)));
      return;
    }
    await _openEdit(draft: draft);
  }

  Future<void> _lock() async {
    final vault = context.read<VaultController>();
    await vault.save();
    if (mounted) context.read<GroupController>().lock();
    await SecureClipboard.clearIfSecretPresent();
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
    unawaited(HapticFeedback.mediumImpact());
    final confirmed = await confirmDialog(
      context,
      title: l10n.deleteSelectedTitle,
      content: Text(l10n.deleteSelectedMsg(count)),
      confirmLabel: l10n.delete,
    );
    if (!confirmed || !mounted) return;
    final vault = context.read<VaultController>();
    if (!vault.isUnlocked) return;
    // On quitte le mode sélection immédiatement (mise à jour synchrone de
    // l'UI, liste et barre disparues) puis on supprime en arrière-plan :
    // l'interface reste réactive pendant le chiffrement + écriture du coffre.
    final toDelete = Set.of(_selected);
    _exitSelection();
    await vault.deleteEntries(toDelete);
    if (mounted) _showUndoDelete(vault, toDelete.toList());
  }

  /// SnackBar « N entrées supprimées » + **Annuler** : rend [entries] à la
  /// corbeille pendant toute la durée d'affichage du snackbar — la seule
  /// fenêtre de retour arrière. Si elles ont déjà été supprimées
  /// définitivement entre-temps (corbeille vidée), l'action ne fait rien,
  /// silencieusement.
  void _showUndoDelete(VaultController vault, List<Entry> entries) {
    final l10n = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(l10n.entryDeleted(entries.length)),
      action: SnackBarAction(
        label: l10n.undo,
        onPressed: () async {
          if (!vault.isUnlocked) return;
          for (final entry in entries) {
            try {
              await vault.restoreEntry(entry);
            } on ArgumentError {
              // Purée définitive entre-temps : on passe.
            }
          }
        },
      ),
    ));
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

  /// Tile d'une entrée (partagée par la liste simple et la liste groupée
  /// « Réutilisés »).
  ///
  /// Glisser latéralement — deux gestes distincts, désactivés en mode
  /// sélection (le tap y bascule la sélection, pas d'ouverture du détail) :
  /// - **vers la gauche** = dupliquer : geste non destructif, sans
  ///   confirmation — la copie apparaît dans la liste, un snackbar propose
  ///   de l'ouvrir ;
  /// - **vers la droite** = supprimer vers la corbeille, avec confirmation.
  Widget _buildEntryTile(Entry e, VaultController vault) {
    return Dismissible(
      key: ObjectKey(e),
      direction:
          _selecting ? DismissDirection.none : DismissDirection.horizontal,
      // Glissement vers la gauche (endToStart) : fond « dupliquer » à droite ;
      // vers la droite (startToEnd) : fond rouge « supprimer » à gauche.
      background: _swipeDuplicateBackground(context),
      secondaryBackground: _swipeDeleteBackground(context, leading: true),
      // Aucun geste ne laisse le [Dismissible] retirer la ligne lui-même :
      // c'est le contrôleur (notifyListeners après la sauvegarde) qui fait
      // évoluer la liste — si l'écriture du coffre échoue, l'entrée reste à
      // sa place.
      confirmDismiss: (direction) =>
          direction == DismissDirection.endToStart
              ? _swipeDuplicate(e, vault)
              : _confirmSwipeDelete(e, vault),
      child: EntryTile(
        entry: e,
        selecting: _selecting,
        selected: _selected.contains(e),
        onTap: () => _selecting ? _toggleSelect(e) : _openDetail(e),
        onLongPress: () => _onLongPress(e),
        onFavorite: () => vault.toggleFavorite(e),
      ),
    );
  }

  /// Glissement vers la gauche : duplique l'entrée. Pas de confirmation
  /// (non destructif) : la copie est enregistrée, puis un snackbar propose
  /// de l'ouvrir. Renvoie **toujours** `false` — la ligne d'origine reste en
  /// place.
  Future<bool> _swipeDuplicate(Entry e, VaultController vault) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final copy =
        await vault.duplicateEntry(e, titleSuffix: l10n.titleCopySuffix);
    if (copy == null || !mounted) return false;
    unawaited(HapticFeedback.selectionClick());
    messenger.showSnackBar(SnackBar(
      content: Text(l10n.entryDuplicated),
      action: SnackBarAction(
        label: l10n.open,
        onPressed: () {
          if (mounted) _openDetail(copy);
        },
      ),
    ));
    return false;
  }

  /// Fond du geste « dupliquer » (glissement vers la gauche) : couleur
  /// d'action (non destructif), même mise en forme que le fond supprimer.
  Widget _swipeDuplicateBackground(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: Alignment.centerRight,
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.copy_all, color: scheme.onPrimaryContainer),
          const SizedBox(width: 8),
          Text(
            l10n.duplicate,
            style: TextStyle(color: scheme.onPrimaryContainer),
          ),
        ],
      ),
    );
  }

  /// Confirmation du glissement vers la droite (« sera déplacée vers la
  /// corbeille »), puis suppression. Renvoie **toujours** `false` : le
  /// [Dismissible] ne doit pas retirer lui-même la ligne — seule une
  /// sauvegarde réussie la fait disparaître (via notifyListeners).
  Future<bool> _confirmSwipeDelete(Entry e, VaultController vault) async {
    final l10n = AppLocalizations.of(context);
    unawaited(HapticFeedback.mediumImpact());
    final confirmed = await confirmDialog(
      context,
      title: l10n.deleteEntryTitle,
      content: Text(
        l10n.deleteEntryMsg(e.title.isNotEmpty ? e.title : l10n.noTitle),
      ),
      confirmLabel: l10n.delete,
    );
    if (!confirmed || !mounted || !vault.isUnlocked) return false;
    await vault.deleteEntry(e);
    if (mounted) _showUndoDelete(vault, [e]);
    return false;
  }

  /// Fond rouge du geste « supprimer » (même style que la feuille de détail
  /// d'un groupe) : [leading] aligne à gauche (glissement vers la droite) ou
  /// à droite (glissement vers la gauche).
  Widget _swipeDeleteBackground(
    BuildContext context, {
    required bool leading,
  }) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: leading ? Alignment.centerLeft : Alignment.centerRight,
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.delete_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Text(l10n.delete, style: TextStyle(color: scheme.onErrorContainer)),
        ],
      ),
    );
  }

  /// Liste de l'onglet « Réutilisés » : les entrées qui partagent le même mot
  /// de passe sont rendues côte à côte sous un en-tête (« Mot de passe
  /// partagé par N entrées »), pour voir d'un coup d'œil quelles entrées
  /// corriger ensemble. Une entrée isolée (recherche / filtre ne laissant
  /// qu'un membre du groupe) est rendue sans en-tête : ce n'est plus un
  /// doublon dans la vue.
  Widget _buildReusedList(BuildContext context, VaultController vault) {
    // Lignes aplaties : en-tête de groupe, puis ses entrées. La liste reste
    // paresseuse (ListView.builder) malgré les en-têtes.
    final rows = <_ReusedRow>[
      for (final group in vault.reusedGroups)
        if (group.length > 1)
          ...[
            _ReusedHeaderRow(group.length),
            for (final e in group) _ReusedEntryRow(e),
          ]
        else
          _ReusedEntryRow(group.first),
    ];

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 88),
      itemCount: rows.length,
      itemBuilder: (context, i) {
        return switch (rows[i]) {
          _ReusedHeaderRow(:final count) => _ReusedGroupHeader(count: count),
          _ReusedEntryRow(:final entry) => _buildEntryTile(entry, vault),
        };
      },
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
        // déblocage), suivi du bouton **Verrouiller** : les deux gestes de
        // « sortie » sont groupés à gauche, la droite reste aux indicateurs de
        // sync (qui, eux, se lisent).
        leadingWidth: 104,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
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
            IconButton(
              icon: const Icon(Icons.lock_outline),
              tooltip: l10n.lock,
              onPressed: _lock,
            ),
          ],
        ),
        title: isNarrow
            ? null
            : Text(vault.vaultName.isEmpty ? l10n.vault : vault.vaultName),
        actions: [
          const SyncNowButton(),
          const SyncStatusIndicator(),
          // Plus d'icône Groupes ici : les groupes de partage ont leur onglet
          // dans la barre du bas (voir `UnlockedShell`). La corbeille, elle,
          // reste accessible depuis les réglages (Réglages → Corbeille).
          const SizedBox(width: 4),
        ],
      ),
      floatingActionButton: _selecting
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                // Scan d'un QR 2FA → entrée web préremplie. Réservé aux
                // plateformes à caméra (voir `hasCamera`) : rien sur desktop,
                // où l'écran caméra n'existe pas.
                if (hasCamera) ...[
                  FloatingActionButton.small(
                    heroTag: 'entry-from-qr',
                    tooltip: l10n.addFromQr,
                    onPressed: _addFromQr,
                    child: const Icon(Icons.qr_code_scanner),
                  ),
                  const SizedBox(height: 12),
                ],
                // Bouton principal : un simple « + » (une icône), plus de
                // libellé qui mange la moitié de la largeur sur smartphone.
                FloatingActionButton(
                  heroTag: 'new-entry',
                  tooltip: l10n.newEntry,
                  onPressed: () => _openEdit(),
                  child: const Icon(Icons.add),
                ),
              ],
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
                        onChanged: (v) {
                          UserActivity.ping();
                          vault.setSearchQuery(v);
                        },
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
                    // Ordre : « Favoris », « Tous », « Réutilisés », puis le
                    // filtre par tag en fin de ligne (il porte un menu
                    // déroulant, on ne le glisse pas entre deux puces).
                    _FilterChip(
                      label: l10n.filterFavorites,
                      icon: Icons.star,
                      selected: vault.filter == EntryFilter.favorites,
                      onSelected: (_) => vault.setFilter(EntryFilter.favorites),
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
                    // Puce « Compromis » : opt-in (réglage « Vérification des
                    // fuites »). Le scan k-anonymat ne part que si l'utilisateur
                    // choisit cette puce — voir VaultController._ensureBreachMap.
                    if (vault.breachCheckEnabled) ...[
                      const SizedBox(width: 8),
                      _FilterChip(
                        label: l10n.filterBreached,
                        icon: Icons.report,
                        selected: vault.filter == EntryFilter.breached,
                        onSelected: (_) => vault.setFilter(EntryFilter.breached),
                      ),
                    ],
                    const SizedBox(width: 8),
                    _TagFilterDropdown(
                      value: vault.tagFilter,
                      tags: vault.allTags,
                      allLabel: l10n.filterTag,
                      onChanged: vault.setTagFilter,
                    ),
                  ],
                ),
              ),
              // Liste (les favoris ne sont pas épinglés ici : onglet « Favoris »)
              Expanded(
                child: Column(
                  children: [
                    // Scan « Compromis » incrémental : les fuites confirmées
                    // s'affichent lot après lot (10 requêtes en vol) — une
                    // barre de progression suit le scan pendant que la liste
                    // se remplit, au lieu de geler l'écran jusqu'au dernier
                    // lot.
                    if (vault.filter == EntryFilter.breached &&
                        vault.breachScanning &&
                        !vault.isFiltering)
                      LinearProgressIndicator(
                        value: vault.breachScanProgress,
                        minHeight: 3,
                      ),
                    Expanded(
                      child: vault.isFiltering
                          // Le filtre « Faibles » attend le calcul zxcvbn en
                          // fond (isolate), ou le scan « Compromis » son tout
                          // premier lot : indicateur plutôt qu'une liste vide
                          // qui ressemblerait à « aucun résultat ».
                          ? const Center(child: CircularProgressIndicator())
                          : entries.isEmpty &&
                                vault.filter == EntryFilter.breached &&
                                vault.breachScanning
                              // Scan en cours, rien confirmé pour l'instant :
                              // « recherche en cours » plutôt que « aucun
                              // résultat » trompeur.
                              ? EmptyState(
                                  icon: Icons.gpp_bad,
                                  title: l10n.breachScanning,
                                  hint: l10n.breachScanningHint,
                                )
                              : entries.isEmpty &&
                                    vault.filter == EntryFilter.breached &&
                                    vault.breachScanFailed
                                  // Scan « Compromis » échoué (réseau) :
                                  // message dédié, plutôt qu'un « aucun
                                  // résultat » trompeur.
                                  ? EmptyState(
                                      icon: Icons.cloud_off,
                                      title: l10n.breachScanFailed,
                                      hint: l10n.breachScanFailedHint,
                                    )
                                  : entries.isEmpty
                                      ? _EmptyState(
                                          // Coffre vide : message d'accueil,
                                          // quel que soit le filtre (le
                                          // défaut « Favoris » ne doit pas
                                          // faire croire à une recherche sans
                                          // résultat).
                                          isSearching:
                                              vault.allEntries.isNotEmpty &&
                                              (vault.searchQuery.isNotEmpty ||
                                                  vault.typeFilter != null ||
                                                  vault.tagFilter.isNotEmpty ||
                                                  vault.filter !=
                                                      EntryFilter.all),
                                        )
                                      : vault.filter == EntryFilter.reused
                                          ? _buildReusedList(context, vault)
                                          : ListView.builder(
                                              padding: const EdgeInsets.only(
                                                  bottom: 88),
                                              itemCount: entries.length,
                                              itemBuilder: (context, i) =>
                                                  _buildEntryTile(
                                                      entries[i], vault),
                                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Ligne de la liste « Réutilisés » : soit un en-tête de groupe, soit une
/// entrée. Aplatie en une seule liste pour que [ListView.builder] reste
/// paresseux.
sealed class _ReusedRow {
  const _ReusedRow();
}

/// En-tête annonçant un groupe d'entrées au même mot de passe.
class _ReusedHeaderRow extends _ReusedRow {
  const _ReusedHeaderRow(this.count);

  /// Nombre d'entrées du groupe.
  final int count;
}

/// Une entrée du groupe.
class _ReusedEntryRow extends _ReusedRow {
  const _ReusedEntryRow(this.entry);

  final Entry entry;
}

/// En-tête visuel d'un groupe d'entrées qui partagent le même mot de passe.
class _ReusedGroupHeader extends StatelessWidget {
  const _ReusedGroupHeader({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
      child: Row(
        children: [
          Icon(Icons.content_copy_outlined, size: 16, color: scheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              l10n.reusedGroup(count),
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: scheme.error,
                fontWeight: FontWeight.w600,
              ),
            ),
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

/// État vide du coffre : « aucun résultat » pendant une recherche filtrée,
/// message d'accueil sinon (voir [EmptyState]).
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.isSearching});

  final bool isSearching;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return EmptyState(
      icon: isSearching ? Icons.search_off : Icons.lock_open,
      title: isSearching ? l10n.emptyNoResults : l10n.emptyVault,
      hint: isSearching ? l10n.emptyNoResultsHint : l10n.emptyVaultHint,
    );
  }
}
