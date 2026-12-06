import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../state/vault_controller.dart';
import 'widgets/confirm_dialog.dart';
import 'widgets/empty_state.dart';
import 'widgets/entry_type_filter.dart';

/// Écran « Corbeille » : les entrées supprimées, à restaurer (dans leur groupe
/// d'origine) ou à supprimer définitivement.
///
/// La corbeille est le groupe KDBX4 « Trash » : une suppression ordinaire y
/// déplace l'entrée (réversible), la suppression définitive l'efface pour de
/// bon (irréversible, et synchronisée sur tous les appareils).
class TrashScreen extends StatelessWidget {
  const TrashScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final vault = context.watch<VaultController>();
    final l10n = AppLocalizations.of(context);
    final entries = vault.trashEntries;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.trash),
        actions: [
          if (entries.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: l10n.trashEmptyAction,
              onPressed: () => _confirmEmptyTrash(context),
            ),
        ],
      ),
      body: entries.isEmpty
          ? EmptyState(
              icon: Icons.delete_outline,
              title: l10n.trashEmpty,
              hint: l10n.trashEmptyHint,
              titleTextStyle: Theme.of(context).textTheme.bodyLarge,
            )
          : ListView.builder(
              padding: const EdgeInsets.only(bottom: 16),
              itemCount: entries.length,
              itemBuilder: (context, i) => _TrashTile(entry: entries[i]),
            ),
    );
  }

  /// Confirmation avant de vider la corbeille (irréversible).
  Future<void> _confirmEmptyTrash(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final vault = context.read<VaultController>();
    final count = vault.trashCount;

    unawaited(HapticFeedback.mediumImpact());
    final confirmed = await confirmDialog(
      context,
      title: l10n.trashEmptyAction,
      content: Text(l10n.trashEmptyConfirm(count)),
      confirmLabel: l10n.trashEmptyAction,
      destructive: true,
    );
    if (!confirmed) return;
    await vault.emptyTrash();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.trashEmptied)),
      );
    }
  }
}

/// Tile d'une entrée de la corbeille : titre, groupe d'origine, et les deux
/// actions (restaurer / supprimer définitivement).
class _TrashTile extends StatelessWidget {
  const _TrashTile({required this.entry});

  final Entry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    final vault = context.read<VaultController>();
    final (_, typeIcon) = entryTypeMeta(entry.resolvedType, l10n);
    final title = entry.title.isNotEmpty ? entry.title : l10n.noTitle;
    final originalGroup = vault.trashOriginalPath(entry);

    return Dismissible(
      key: ValueKey(entry.kdbxEntry.uuid),
      direction: DismissDirection.horizontal,
      // mêmes gestes latéraux que la vue principale : vers la droite
      //(startToEnd) = destructif (suppression définitive, confirmée), vers la
      //gauche (endToStart) = restaurer (immédiat, réversible). `background`
      // est le fond révélé par le geste **vers la droite** (zone dégagée à
      // gauche), `secondaryBackground` celui révélé **vers la gauche** (zone
      // dégagée à droite) : chaque étiquette doit donc porter l'action du
      // geste qui la découvre.
      background: _swipeBackground(context, destructive: true),
      secondaryBackground: _swipeBackground(context, destructive: false),
      // Les deux gestes renvoient toujours `false` : c'est la sauvegarde du
      // contrôleur (notifyListeners) qui fait disparaître la ligne.
      confirmDismiss: (direction) =>
          direction == DismissDirection.startToEnd
              ? _swipeDeleteForever(context)
              : _swipeRestore(context),
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: ListTile(
          leading: CircleAvatar(
            backgroundColor: scheme.errorContainer,
            child: Icon(typeIcon, color: scheme.onErrorContainer, size: 22),
          ),
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          subtitle: originalGroup.isNotEmpty
              ? Text(
                  l10n.trashWasIn(originalGroup),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                )
              : null,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: const Icon(Icons.restore_from_trash_outlined),
                tooltip: l10n.trashRestore,
                onPressed: () => _restore(context),
              ),
              IconButton(
                icon: Icon(
                  Icons.delete_forever_outlined,
                  color: scheme.error,
                ),
                tooltip: l10n.trashDeleteForever,
                onPressed: () => _confirmDeleteForever(context),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Glissement vers la gauche : restaure l'entrée (immédiat, réversible).
  /// Renvoie toujours `false` — la reconstruction du contrôleur fait
  /// disparaître la ligne.
  Future<bool> _swipeRestore(BuildContext context) async {
    await _restore(context);
    return false;
  }

  /// Glissement vers la droite : suppression définitive (confirmée).
  /// Renvoie toujours `false`, comme [_swipeRestore].
  Future<bool> _swipeDeleteForever(BuildContext context) async {
    await _confirmDeleteForever(context);
    return false;
  }

  /// Fond d'un geste de la corbeille : rouge (suppression définitive, à
  /// gauche) ou couleur d'action (restaurer, à droite) — même mise en forme
  /// que la vue principale.
  Widget _swipeBackground(BuildContext context, {required bool destructive}) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final color =
        destructive ? scheme.errorContainer : scheme.primaryContainer;
    final onColor = destructive
        ? scheme.onErrorContainer
        : scheme.onPrimaryContainer;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      alignment: destructive ? Alignment.centerLeft : Alignment.centerRight,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            destructive
                ? Icons.delete_forever_outlined
                : Icons.restore_from_trash_outlined,
            color: onColor,
          ),
          const SizedBox(width: 8),
          // « Supprimer définitivement » est long : Flexible + ellipse pour
          // les écrans étroits (débordage RenderFlex sinon).
          Flexible(
            child: Text(
              destructive ? l10n.trashDeleteForever : l10n.trashRestore,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: onColor),
            ),
          ),
        ],
      ),
    );
  }

  /// Restaure l'entrée dans son groupe d'origine (réversible, immédiat).
  Future<void> _restore(BuildContext context) async {
    final vault = context.read<VaultController>();
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    unawaited(HapticFeedback.selectionClick());
    await vault.restoreEntry(entry);
    // Le messenger est celui de l'app (racine) : il survit au retrait de la
    // tuile — le glissement la fait disparaître dès la frame suivante.
    messenger.showSnackBar(SnackBar(content: Text(l10n.trashRestored)));
  }

  /// Confirmation avant suppression définitive (irréversible).
  Future<void> _confirmDeleteForever(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final vault = context.read<VaultController>();
    final title = entry.title.isNotEmpty ? entry.title : l10n.noTitle;
    // Messenger capté avant tout await : la tuile disparaît à la frame
    // suivante de la sauvegarde (même raison que dans [_restore]).
    final messenger = ScaffoldMessenger.of(context);

    unawaited(HapticFeedback.mediumImpact());
    final confirmed = await confirmDialog(
      context,
      title: l10n.trashDeleteForever,
      content: Text(l10n.trashDeleteForeverConfirm(title)),
      confirmLabel: l10n.trashDeleteForever,
      destructive: true,
    );
    if (!confirmed) return;
    await vault.deleteEntryPermanently(entry);
    messenger.showSnackBar(SnackBar(content: Text(l10n.trashDeleted)));
  }
}
