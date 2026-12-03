import 'dart:async';

import 'package:flutter/services.dart';

/// Gestion sécurisée du presse-papiers pour les secrets (mots de passe, TOTP,
/// clés d'API).
///
/// Programme un effacement automatique après un délai (60 s par défaut),
/// si le presse-papiers contient toujours la valeur copiée (ne détruit pas un
/// contenu ultérieur copié par l'utilisateur).
class SecureClipboard {
  SecureClipboard._();

  static Timer? _clearTimer;
  static String? _lastCopiedSecret;

  static const Duration defaultClearTimeout = Duration(seconds: 60);

  /// Copie [secret] dans le presse-papiers et programme son effacement après
  /// [timeout] (60 s par défaut) si le presse-papiers contient toujours ce secret.
  static Future<void> copySecret(
    String secret, {
    Duration timeout = defaultClearTimeout,
  }) async {
    _clearTimer?.cancel();
    _lastCopiedSecret = secret;
    await Clipboard.setData(ClipboardData(text: secret));

    _clearTimer = Timer(timeout, () async {
      await clearIfMatches(secret);
    });
  }

  /// Efface le presse-papiers si son contenu actuel correspond à [expected].
  static Future<void> clearIfMatches(String expected) async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (data?.text == expected) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } catch (_) {}
    if (_lastCopiedSecret == expected) {
      _lastCopiedSecret = null;
    }
  }

  /// Efface immédiatement le dernier secret copié s'il est encore présent
  /// (par exemple lors du verrouillage du coffre).
  static Future<void> clearIfSecretPresent() async {
    _clearTimer?.cancel();
    _clearTimer = null;
    final secret = _lastCopiedSecret;
    if (secret != null) {
      await clearIfMatches(secret);
    }
  }
}
