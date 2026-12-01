import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n/app_localizations.dart';
import 'widgets/section_title.dart';

enum _ShareMode { send, receive }

/// Écran de partage de secret par QR (sans serveur).
///
/// Deux modes, deux temps :
///  - **Envoyer** : on scanne la clé publique du destinataire, puis on affiche
///    le QR chiffré (le secret de l'entrée, scellé à sa clé).
///  - **Recevoir** : on affiche notre clé publique, puis on scanne le QR
///    chiffré de l'émetteur pour récupérer le secret.
///
/// Sur web (pas de caméra), le scan est remplacé par un collage du contenu
/// du QR (base64).
class ShareScreen extends StatefulWidget {
  const ShareScreen({super.key, required this.entry});

  final Entry entry;

  @override
  State<ShareScreen> createState() => _ShareScreenState();
}

class _ShareScreenState extends State<ShareScreen> {
  _ShareMode _mode = _ShareMode.send;
  String? _error;

  // --- Envoyer ---
  int _secretIndex = 0;
  Uint8List? _sealed;

  // --- Recevoir ---
  Uint8List? _pk;
  Uint8List? _sk;
  String? _received;

  final _pasteCtrl = TextEditingController();

  @override
  void dispose() {
    _pasteCtrl.dispose();
    super.dispose();
  }

  // Les secrets partageables de l'entrée (mot de passe, URI TOTP).
  List<(String label, String value)> _shareableSecrets() {
    final l10n = AppLocalizations.of(context);
    final list = <(String, String)>[];
    final pw = widget.entry.password;
    if (pw != null && pw.isNotEmpty) {
      list.add((l10n.shareSecretPassword, pw));
    }
    final otp = widget.entry.otpAuth;
    if (otp != null && otp.isNotEmpty) {
      list.add((l10n.shareSecretOtp, otp));
    }
    final apiKey = widget.entry.apiKey;
    if (apiKey.isNotEmpty) {
      list.add((l10n.shareSecretApiKey, apiKey));
    }
    return list;
  }

  // Envoyer : on a la clé du destinataire → on chiffre le secret choisi.
  void _onRecipientKey(Uint8List pk) {
    final secrets = _shareableSecrets();
    if (secrets.isEmpty) return;
    final secret = secrets[_secretIndex.clamp(0, secrets.length - 1)].$2;
    setState(() {
      _sealed = QrShare.seal(pk, secret);
      _error = null;
    });
  }

  // Recevoir : on a le payload chiffré → on déchiffre avec notre clé privée.
  void _onSenderPayload(Uint8List payload) {
    final sk = _sk;
    if (sk == null) return;
    try {
      setState(() {
        _received = QrShare.open(sk, payload);
        _error = null;
      });
    } on FormatException {
      setState(() => _error = AppLocalizations.of(context).shareErrorDecrypt);
    }
  }

  // Décoder le contenu d'un QR (base64) en octets ; null si invalide.
  Uint8List? _decodeQrContent(String raw) {
    try {
      return base64.decode(raw.trim());
    } catch (_) {
      return null;
    }
  }

  // Traite un QR scanné/collé selon le mode courant.
  void _handleQrContent(String raw) {
    final bytes = _decodeQrContent(raw);
    if (bytes == null) {
      setState(() => _error = AppLocalizations.of(context).shareErrorInvalid);
      return;
    }
    if (_mode == _ShareMode.send) {
      try {
        _onRecipientKey(QrShare.decodeKey(bytes));
      } on FormatException {
        setState(() => _error = AppLocalizations.of(context).shareErrorInvalid);
      }
    } else {
      _onSenderPayload(bytes);
    }
  }

  // Scanner un QR (caméra) — indisponible sur web.
  Future<void> _scanQr(String title) async {
    if (kIsWeb) return;
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => _ScannerScreen(title: title)),
    );
    if (!mounted || result == null) return;
    _handleQrContent(result);
  }

  void _copy(String text) =>
      Clipboard.setData(ClipboardData(text: text));

  // Génère l'identité de réception (une fois).
  void _ensureIdentity() {
    if (_pk == null) {
      final (pk, sk) = QrShare.newIdentity();
      _pk = pk;
      _sk = sk;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    if (_mode == _ShareMode.receive) _ensureIdentity();
    final secrets = _shareableSecrets();

    return Scaffold(
      appBar: AppBar(title: Text(l10n.shareTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedButton<_ShareMode>(
            segments: [
              ButtonSegment(
                value: _ShareMode.send,
                label: Text(l10n.shareSend),
                icon: const Icon(Icons.send),
              ),
              ButtonSegment(
                value: _ShareMode.receive,
                label: Text(l10n.shareReceive),
                icon: const Icon(Icons.download),
              ),
            ],
            selected: {_mode},
            onSelectionChanged: (s) => setState(() {
              _mode = s.first;
              _error = null;
            }),
          ),
          const SizedBox(height: 20),
          if (_error != null)
            _ErrorBanner(message: _error!, onDismiss: () => setState(() => _error = null)),
          if (_mode == _ShareMode.send)
            _buildSend(l10n, secrets)
          else
            _buildReceive(l10n),
        ],
      ),
    );
  }

  Widget _buildSend(AppLocalizations l10n, List<(String, String)> secrets) {
    if (secrets.isEmpty) {
      return Text(
        l10n.shareNothing,
        style: Theme.of(context).textTheme.bodyLarge,
      );
    }

    final children = <Widget>[
      SectionTitle(l10n.shareSecretChoice, bottom: 6),
      DropdownButtonFormField<int>(
        initialValue: _secretIndex,
        decoration: const InputDecoration(border: OutlineInputBorder()),
        items: [
          for (var i = 0; i < secrets.length; i++)
            DropdownMenuItem(value: i, child: Text(secrets[i].$1)),
        ],
        onChanged: (v) {
          if (v != null) {
            setState(() {
              _secretIndex = v;
              _sealed = null;
            });
          }
        },
      ),
      const SizedBox(height: 16),
    ];

    if (_sealed == null) {
      // Étape 1 : obtenir la clé publique du destinataire.
      children
        ..add(SectionTitle(l10n.shareScanRecipientKey, bottom: 6))
        ..add(_Hint(l10n.shareRecipientKeyHint))
        ..add(const SizedBox(height: 8))
        ..add(
          _ScanOrPaste(
            scanLabel: l10n.shareScan,
            onScan: () => _scanQr(l10n.shareScanRecipientKey),
            pasteCtrl: _pasteCtrl,
            pasteLabel: l10n.sharePaste,
            pasteHint: l10n.sharePasteHint,
            onPaste: () => _handleQrContent(_pasteCtrl.text),
          ),
        );
    } else {
      // Étape 2 : afficher le QR chiffré à faire scanner au destinataire.
      final b64 = base64.encode(_sealed!);
      children
        ..add(SectionTitle(l10n.shareSealedQr, bottom: 6))
        ..add(_Hint(l10n.shareSealedHint))
        ..add(const SizedBox(height: 8))
        ..add(_QrBox(data: b64))
        ..add(const SizedBox(height: 8))
        ..add(
          TextButton.icon(
            onPressed: () => _copy(b64),
            icon: const Icon(Icons.copy),
            label: Text(l10n.copy),
          ),
        );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _buildReceive(AppLocalizations l10n) {
    final children = <Widget>[
      SectionTitle(l10n.shareMyKeyQr, bottom: 6),
      _Hint(l10n.shareMyKeyHint),
      const SizedBox(height: 8),
      _QrBox(data: base64.encode(QrShare.keyPayload(_pk!))),
      const SizedBox(height: 8),
    ];

    if (_received == null) {
      // Étape 2 : scanner le QR chiffré de l'émetteur.
      children
        ..add(SectionTitle(l10n.shareScanSenderQr, bottom: 6))
        ..add(const SizedBox(height: 8))
        ..add(
          _ScanOrPaste(
            scanLabel: l10n.shareScan,
            onScan: () => _scanQr(l10n.shareScanSenderQr),
            pasteCtrl: _pasteCtrl,
            pasteLabel: l10n.sharePaste,
            pasteHint: l10n.sharePasteHint,
            onPaste: () => _handleQrContent(_pasteCtrl.text),
          ),
        );
    } else {
      // Secret déchiffré.
      children
        ..add(SectionTitle(l10n.shareReceivedSecret, bottom: 6))
        ..add(
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Expanded(
                    child: SelectableText(
                      _received!,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: l10n.copy,
                    icon: const Icon(Icons.copy),
                    onPressed: () => _copy(_received!),
                  ),
                ],
              ),
            ),
          ),
        );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}

/// Titre d'étape.
/// Texte d'indice (secondaire).
class _Hint extends StatelessWidget {
  const _Hint(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: Theme.of(context)
          .textTheme
          .bodySmall
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }
}

/// Affiche un QR (base64) centré, correction d'erreur basse (capacité max).
class _QrBox extends StatelessWidget {
  const _QrBox({required this.data});
  final String data;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: QrImageView(
          data: data,
          size: 240,
          errorCorrectionLevel: QrErrorCorrectLevel.L,
        ),
      ),
    );
  }
}

/// Bouton « Scanner » (caméra, hors web) + repli « Coller » le contenu du QR.
class _ScanOrPaste extends StatefulWidget {
  const _ScanOrPaste({
    required this.scanLabel,
    required this.pasteLabel,
    required this.pasteHint,
    required this.pasteCtrl,
    required this.onScan,
    required this.onPaste,
  });

  final String scanLabel;
  final String pasteLabel;
  final String pasteHint;
  final TextEditingController pasteCtrl;
  final VoidCallback onScan;
  final VoidCallback onPaste;

  @override
  State<_ScanOrPaste> createState() => _ScanOrPasteState();
}

class _ScanOrPasteState extends State<_ScanOrPaste> {
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!kIsWeb)
          FilledButton.icon(
            onPressed: widget.onScan,
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(widget.scanLabel),
          ),
        if (!kIsWeb) const SizedBox(height: 8),
        ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          title: Text(widget.pasteLabel),
          initiallyExpanded: kIsWeb,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: widget.pasteCtrl,
                    decoration: InputDecoration(
                      hintText: widget.pasteHint,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: widget.onPaste,
                    child: Text(widget.pasteLabel),
                  ),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Bandeau d'erreur.
class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onDismiss});
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.close, size: 18),
            color: scheme.onErrorContainer,
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}

/// Écran caméra (mobile_scanner) : renvoie le contenu du premier QR détecté.
class _ScannerScreen extends StatefulWidget {
  const _ScannerScreen({required this.title});
  final String title;

  @override
  State<_ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<_ScannerScreen> {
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
          final raw =
              capture.barcodes.isNotEmpty ? capture.barcodes.first.rawValue : null;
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
