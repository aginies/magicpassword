import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../l10n/app_localizations.dart';

/// Écran caméra (mobile_scanner) : renvoie le contenu du premier QR détecté
/// (`pop` avec la chaîne), ou `null` si l'utilisateur ferme sans scanner.
///
/// Partagé par le partage de secret (QR `mpq-share:`), l'ajout d'une entrée
/// depuis un QR 2FA (`otpauth://`) et l'adhésion à un groupe (code `MPG1`) :
/// un seul écran caméra, un seul jeu de réglages (torch, formats, gestion
/// d'erreur).
///
/// À n'ouvrir que si `hasCamera` est vrai (Android / iOS) : ailleurs
/// `MobileScanner` n'a pas d'implémentation.
class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key, required this.title, this.message});

  final String title;

  /// Consigne affichée en incrustation au bas de l'écran (« Visez le QR… ») :
  /// sur un téléphone tenu à une main, l'utilisateur ne lit pas la barre de
  /// titre, encore moins quand le code est petit ou dans le noir.
  final String? message;

  @override
  State<QrScannerScreen> createState() => _QrScannerScreenState();
}

class _QrScannerScreenState extends State<QrScannerScreen> {
  late final MobileScannerController _controller;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _controller = MobileScannerController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final message = widget.message;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          // Lampe : un QR affiché sur un autre téléphone se scanne souvent
          // dans le noir (salle de réunion, chambre) — sans ça, l'écran
          // caméra est inutilisable dans ces conditions.
          ValueListenableBuilder<MobileScannerState>(
            valueListenable: _controller,
            builder: (context, state, _) {
              final on = state.torchState == TorchState.on;
              return IconButton(
                icon: Icon(on ? Icons.flashlight_on : Icons.flashlight_off),
                tooltip: l10n.torchToggle,
                onPressed: state.torchState == TorchState.unavailable
                    ? null
                    : () => _controller.toggleTorch(),
              );
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            onDetect: (capture) {
              if (_done) return;
              final raw = capture.barcodes.isNotEmpty
                  ? capture.barcodes.first.rawValue
                  : null;
              if (raw != null && raw.isNotEmpty) {
                _done = true;
                Navigator.of(context).pop(raw);
              }
            },
            onDetectError: (e, st) {
              // Caméra indisponible / refusée : on laisse l'utilisateur fermer
              // l'écran et utiliser le repli « Coller ».
            },
          ),
          if (message != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: 24,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
