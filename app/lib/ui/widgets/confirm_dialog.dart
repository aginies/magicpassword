import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// Dialogue de confirmation « Annuler / [confirmLabel] ».
///
/// Renvoie `true` uniquement si l'utilisateur a validé ; annuler, fermer au
/// revers ou tapper dehors renvoie `false` (jamais `null` : appeler directly
/// `if (!await confirmDialog(...))`).
///
/// [destructive] peint le bouton de validation en couleur d'erreur : à réserver
/// aux actions irréversibles (vider la corbeille, suppression définitive…).
///
/// Les boîtes qui font un travail *dans* la boîte de dialogue (barre de
/// progression sur le bouton, champs désactivés pendant l'appel) ne passent pas
/// par ici : elles gardent leur [StatefulBuilder], leur contrat n'est pas le
/// même (pas de simple oui/non au retour).
Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required Widget content,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: content,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(ctx).colorScheme.error,
                )
              : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
