import 'dart:math' as math;

import 'package:magicpassword_core/magicpassword_core.dart' show GroupKeyCode;
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/app_localizations.dart';
import '../../platform/secure_clipboard.dart';

/// QR + code texte du **code de partage** d'un groupe (MPG1, encodé base32).
///
/// Le code contient `K_g` : il remplace le fichier `.kdbx` du groupe, donc il
/// ne doit jamais transiter par le serveur ni par un stockage non chiffré
/// (d'où le QR plus le copier-coller, et l'effacement du presse-papiers).
///
/// Un `Dialog` simple et non un `AlertDialog` : ce dernier mesure son contenu
/// par **intrinsèques**, ce que `QrImageView` (un `LayoutBuilder`) ne sait pas
/// fournir — l'assertion de debug « LayoutBuilder does not support returning
/// intrinsic dimensions » cassait l'ouverture du QR.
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
    final screen = MediaQuery.sizeOf(context);
    // Le QR rétrécit sur un petit écran au lieu de pousser le code hors du
    // cadre : un dialogue plus haut que la fenêtre coupait le QR à mi-hauteur
    // et cachait le code (impossible de le recopier sur desktop).
    final qrSize = math.min(240.0, screen.shortestSide * 0.45).clamp(140, 240);
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 420,
          maxHeight: screen.height - 48,
        ),
        // Défilement de secours (paysage, très grande police) : rien ne doit
        // sortir du dialogue sans être atteignable.
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.groupShareQr,
                style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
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
              Center(
                child: _QrTapToEnlarge(
                  text: text,
                  groupName: groupName,
                  qrSize: qrSize.toDouble(),
                ),
              ),
              const SizedBox(height: 8),
              const Divider(),
              const SizedBox(height: 4),
              // Le code en clair **sous** le QR : sur desktop (pas de caméra,
              // l'autre appareil est peut-être un téléphone) et pour la
              // recopie à la main, c'est le seul chemin — pas seulement le QR.
              Text(
                l10n.groupCodeLabel,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              SelectableText(
                text,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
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
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: Text(l10n.done),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// QR du code de partage, agrandissable d'un tap.
///
/// Scanner un QR affiché sur un téléphone depuis un autre téléphone est le
/// cas d'usage normal : le dialogue fait 240 px, ce qui oblige à coller les
/// appareils. Un tap ouvre le même QR **plein écran**, sur fond blanc (le
/// thème sombre inverserait le contraste et casserait la détection).
class _QrTapToEnlarge extends StatelessWidget {
  const _QrTapToEnlarge({
    required this.text,
    required this.groupName,
    this.qrSize = 240,
  });

  final String text;
  final String groupName;

  /// Côté du QR dans le dialogue (le plein écran recalcule le sien).
  final double qrSize;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _open(context),
          child: QrImageView(
            data: text,
            size: qrSize,
            errorCorrectionLevel: QrErrorCorrectLevel.L,
            semanticsLabel: l10n.groupShareQr,
          ),
        ),
        TextButton.icon(
          icon: const Icon(Icons.fullscreen, size: 18),
          label: Text(l10n.qrEnlarge),
          onPressed: () => _open(context),
        ),
      ],
    );
  }

  void _open(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _GroupQrScreen(text: text, groupName: groupName),
      ),
    );
  }
}

/// Le même QR, **plein écran**, sur fond blanc : c'est ce qu'on tend devant
/// le téléphone du nouveau membre.
class _GroupQrScreen extends StatelessWidget {
  const _GroupQrScreen({required this.text, required this.groupName});

  final String text;
  final String groupName;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(groupName),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black87,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: l10n.close,
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: QrImageView(
            data: text,
            // Le plus grand carré qui tient à l'écran, marges incluses.
            size: (MediaQuery.sizeOf(context).shortestSide - 80)
                .clamp(200, 560)
                .toDouble(),
            errorCorrectionLevel: QrErrorCorrectLevel.L,
            backgroundColor: Colors.white,
          ),
        ),
      ),
    );
  }
}
