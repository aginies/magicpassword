import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import '../../l10n/app_localizations.dart';

/// Libellé + icône d'un type d'entrée (`null` = « tous les types »).
///
/// Partagé par le filtre de la liste (barre de recherche) et le formulaire
/// d'édition, pour qu'une même catégorie ait partout le même libellé et la même
/// icône.
(String label, IconData icon) entryTypeMeta(
  EntryType? type,
  AppLocalizations l10n,
) {
  switch (type) {
    case null:
      return (l10n.filterTypeAll, Icons.filter_alt_outlined);
    case EntryType.web:
      return (l10n.typeWeb, Icons.language);
    case EntryType.card:
      return (l10n.typeCard, Icons.credit_card);
    case EntryType.identity:
      return (l10n.typeIdentity, Icons.badge);
    case EntryType.bankAccount:
      return (l10n.typeBankAccount, Icons.account_balance);
    case EntryType.server:
      return (l10n.typeServer, Icons.dns);
    case EntryType.database:
      return (l10n.typeDatabase, Icons.storage);
    case EntryType.apiKey:
      return (l10n.typeApiKey, Icons.key);
    case EntryType.gnupg:
      // Icône distincte de la clé API (Icons.key) et du mot de passe
      // (Icons.vpn_key) : un bouclier « signé ».
      return (l10n.typeGnupg, Icons.gpp_maybe);
    case EntryType.other:
      return (l10n.typeOther, Icons.more_horiz);
  }
}

/// Sentinelle de l'item « tous les types ».
///
/// `PopupMenuButton` réserve `null` à l'annulation (menu fermé sans choix) et
/// n'appelle alors jamais `onSelected` : la valeur d'item « tous les types » ne
/// peut donc pas être `null`.
class _AllTypesItem {
  const _AllTypesItem();
}

const Object _allTypes = _AllTypesItem();

/// Bouton de filtre par type, à droite de la barre de recherche.
///
/// Compact (icône + chevron) pour laisser la place à la recherche sur mobile :
/// l'icône reflète le type sélectionné, le libellé complet apparaît dans
/// l'infobulle et dans le menu. `null` = tous les types (défaut).
class EntryTypeFilterButton extends StatelessWidget {
  const EntryTypeFilterButton({
    super.key,
    required this.value,
    required this.onChanged,
  });

  /// Type sélectionné, `null` pour « tous les types ».
  final EntryType? value;

  /// Appelé à la sélection (avec `null` pour « tous les types »).
  final ValueChanged<EntryType?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final (label, icon) = entryTypeMeta(value, l10n);
    final active = value != null;

    return PopupMenuButton<Object>(
      tooltip: '${l10n.filterType} : $label',
      initialValue: value ?? _allTypes,
      position: PopupMenuPosition.under,
      onSelected: (selection) =>
          onChanged(selection is EntryType ? selection : null),
      itemBuilder: (context) => [
        _item(context, null),
        const PopupMenuDivider(),
        for (final type in EntryType.values) _item(context, type),
      ],
      // Zone de tap alignée sur la hauteur de la barre de recherche (56).
      child: Container(
        height: 56,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: active ? scheme.secondaryContainer : null,
          border: Border.all(
            color: active ? scheme.secondaryContainer : scheme.outlineVariant,
          ),
          borderRadius: BorderRadius.circular(28),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 20,
              color: active ? scheme.onSecondaryContainer : scheme.onSurface,
            ),
            Icon(
              Icons.arrow_drop_down,
              size: 20,
              color: active
                  ? scheme.onSecondaryContainer
                  : scheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  PopupMenuItem<Object> _item(BuildContext context, EntryType? type) {
    final l10n = AppLocalizations.of(context);
    final (label, icon) = entryTypeMeta(type, l10n);
    final selected = type == value;
    return PopupMenuItem<Object>(
      value: type ?? _allTypes,
      child: Row(
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 12),
          Expanded(child: Text(label)),
          if (selected) const Icon(Icons.check, size: 18),
        ],
      ),
    );
  }
}
