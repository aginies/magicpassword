import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../lock/user_activity.dart';

/// Barre de recherche des listes d'entrées (coffre personnel et groupe).
///
/// Les deux écrans affichaient la même chose — champ, loupe, croix de remise à
/// zéro conditionnelle — avec le même gabarit de marges. Le partager ici pour
/// que la recherche de la vue d'un groupe ne dérive pas de celle du coffre.
///
/// Le widget ne connaît ni [VaultController] ni [GroupController] : il rend la
/// valeur saisie par [onQueryChanged] et le refus par [onCleared], et chaque
/// appelant branche son propre état. La croix vide donc le champ puis appelle
/// [onCleared] — le `ping` d'activité du refus, lui, reste à l'appelant
/// (seul l'écran de groupe en émettait un : le remettre ici en ajouter un au
/// coffre, où il n'y en avait pas).
///
/// [trailing] porte le bouton de filtre par type d'entrée : le coffre l'a à
/// droite de la recherche, la vue d'un groupe n'a pas ce filtre.
class SearchField extends StatelessWidget {
  const SearchField({
    required this.controller,
    required this.onQueryChanged,
    required this.onCleared,
    this.trailing,
    super.key,
  });

  final TextEditingController controller;
  final ValueChanged<String> onQueryChanged;
  final VoidCallback onCleared;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: SearchBar(
              controller: controller,
              hintText: l10n.searchHint,
              leading: const Icon(Icons.search),
              trailing: [
                if (controller.text.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.clear),
                    // Le champ est vidé ici, pas dans l'appelant : les deux
                    // écrans le faisaient, et le laisser hors du widget
                    // inviterait l'un à oublier la moitié du travail.
                    onPressed: () {
                      controller.clear();
                      onCleared();
                    },
                  ),
              ],
              onChanged: (v) {
                // Frapper dans le champ est une activité : sans ce `ping`, la
                // recherche d'une longue liste laisserait l'écran se verrouiller.
                UserActivity.ping();
                onQueryChanged(v);
              },
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}