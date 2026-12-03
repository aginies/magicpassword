import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// Écran caméra (mobile_scanner) : renvoie le contenu du premier QR détecté
/// (`pop` avec la chaîne), ou `null` si l'utilisateur ferme sans scanner.
///
/// Partagé par le partage de secret (QR `mpq-share:`) et l'ajout d'une entrée
/// depuis un QR 2FA (`otpauth://`) : un seul écran caméra, un seul jeu de
/// réglages (torch, formats, gestion d'erreur).
///
/// À n'ouvrir que si [hasCamera] est vrai (Android / iOS) : ailleurs
/// `MobileScanner` n'a pas d'implémentation.
class QrScannerScreen extends StatefulWidget {
  const QrScannerScreen({super.key, required this.title});

  final String title;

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
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: MobileScanner(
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
    );
  }
}
