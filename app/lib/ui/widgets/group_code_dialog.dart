import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart' show GroupKeyCode;
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/app_localizations.dart';
import '../../platform/secure_clipboard.dart';

/// QR + code texte du **code de partage** d'un groupe (MPG1, encodé base32).
///
/// Le code contient `K_g` : il remplace le fichier `.kdbx` du groupe, donc il
/// ne doit jamais transiter par le serveur ni par un stockage non chiffré
/// (d'où le QR plus le copier-coller, et l'effacement du presse-papiers).
class GroupCodeDialog extends StatelessWidget {
  const GroupCodeDialog({
    super.key,
    required this.code,
    required this.groupName,
  });

  final GroupKeyCode code;

  /// Nom du groupe (affiché au-dessus du QR pour ne pas se tromper de code).
  final String groupName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = code.encode();
    return AlertDialog(
      title: Text(l10n.groupShareQr),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(
              groupName,
              style: Theme.of(context).textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
            Text(
              l10n.groupShareQrHint,
              style: Theme.of(context).textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            QrImageView(
              data: text,
              size: 240,
              errorCorrectionLevel: QrErrorCorrectLevel.L,
            ),
            const SizedBox(height: 12),
            SelectableText(
              text,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          icon: const Icon(Icons.copy),
          label: Text(l10n.copy),
          onPressed: () async {
            await SecureClipboard.copySecret(text);
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(l10n.copied(l10n.groupCodeLabel)),
                  duration: const Duration(seconds: 1),
                ),
              );
            }
          },
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.done),
        ),
      ],
    );
  }
}
