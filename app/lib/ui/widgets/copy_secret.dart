import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../platform/secure_clipboard.dart';

/// Copie [value] comme un secret et confirme par un SnackBar éphémère
/// (« copié : [label] », 1 s).
///
/// Ce que les écrans passent ici est **toujours** un secret (mot de passe,
/// TOTP, clé d'API, identifiant de passe-key, QR scellé…) : on passe donc par
/// [SecureClipboard] — effacement automatique (60 s) et purge au verrouillage.
/// Un `Clipboard.setData` direct laisserait la valeur en clair indéfiniment.
///
/// Le SnackBar n'est affiché que si [context] est encore vivant : la copie
/// est asynchrone et l'écran peut avoir été démonté entre les deux.
Future<void> copySecret(
  BuildContext context,
  String value,
  String label,
) async {
  await SecureClipboard.copySecret(value);
  if (!context.mounted) return;
  final l10n = AppLocalizations.of(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(l10n.copied(label)),
      duration: const Duration(seconds: 1),
    ),
  );
}
