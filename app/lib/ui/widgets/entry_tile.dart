import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import '../../l10n/app_localizations.dart';
import '../open_url.dart';
import 'entry_type_filter.dart';

/// Tile d'une entrée dans la liste du coffre : avatar, titre, utilisateur,
/// icône de type (carte / identité / web / serveur…), badge passkey et favori.
///
/// En mode sélection ([selecting]), l'avatar est remplacé par une case à
/// cocher, le tile est surligné s'il est [selected], et un appui long permet
/// d'entrer (ou de basculer) dans la sélection.
class EntryTile extends StatelessWidget {
  const EntryTile({
    super.key,
    required this.entry,
    required this.onTap,
    required this.onFavorite,
    this.onLongPress,
    this.selecting = false,
    this.selected = false,
  });

  final Entry entry;
  final VoidCallback onTap;
  final VoidCallback onFavorite;

  /// Appui long : entre en mode sélection (ou bascule la sélection si déjà
  /// en mode sélection). `null` = désactivé.
  final VoidCallback? onLongPress;

  /// `true` quand la liste est en mode sélection (cases à cocher affichées).
  final bool selecting;

  /// `true` si cette entrée est sélectionnée.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    // Même icône que le filtre par type : ce qu'on voit dans la liste
    // correspond à ce qu'on peut sélectionner dans la barre de recherche.
    final (_, typeIcon) = entryTypeMeta(entry.resolvedType, l10n);
    final title = entry.title.isNotEmpty ? entry.title : l10n.noTitle;
    final username = entry.username;
    final url = entry.url;
    // L'URL est un lien cliquable (ouvre le navigateur) si elle est
    // http/https ; sinon (ssh://, mongodb://, …) elle reste du texte simple.
    final urlOpenable = openableUrl(url) != null;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      color: selected ? scheme.secondaryContainer : null,
      child: ListTile(
        onTap: onTap,
        onLongPress: onLongPress,
        leading: selecting
            ? Checkbox(
                value: selected,
                onChanged: (_) => onTap(),
              )
            : CircleAvatar(
                backgroundColor: scheme.primaryContainer,
                child: Icon(typeIcon, color: scheme.onPrimaryContainer, size: 22),
              ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            // Badge passkey : l'entrée porte un passkey complet (credential
            // ID + clé privée, attributs KPEX_PASSKEY_*).
            if (entry.hasPasskey)
              Tooltip(
                message: l10n.passkeyBadge,
                child: Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Icon(
                    Icons.key,
                    size: 14,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
        subtitle: (username.isEmpty && url.isEmpty)
            ? null
            : Row(
                children: [
                  if (username.isNotEmpty)
                    Expanded(
                      child: Text(
                        username,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  if (username.isNotEmpty && url.isNotEmpty)
                    const Text('  ·  '),
                  if (url.isNotEmpty)
                    Expanded(
                      child: InkWell(
                        onTap: urlOpenable
                            ? () => openInBrowser(context, url)
                            : null,
                        child: Text(
                          url,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: urlOpenable
                              ? TextStyle(
                                  color: scheme.primary,
                                  decoration: TextDecoration.underline,
                                )
                              : null,
                        ),
                      ),
                    ),
                ],
              ),
        trailing: IconButton(
          icon: Icon(
            entry.isFavorite ? Icons.star : Icons.star_border,
            color: entry.isFavorite ? Colors.amber : scheme.onSurfaceVariant,
          ),
          onPressed: onFavorite,
          tooltip: entry.isFavorite ? l10n.removeFavorite : l10n.addFavorite,
        ),
      ),
    );
  }
}
