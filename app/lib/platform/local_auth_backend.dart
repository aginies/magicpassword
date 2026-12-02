import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:local_auth/local_auth.dart';

import 'biometric_backend.dart';

/// Backend biométrique basé sur `local_auth` (Android, iOS, macOS, Windows,
/// web). Comporte l'appel système modal de la plateforme ; aucun statut
/// intermédiaire n'est remonté ([onHint] n'est jamais appelé).
class LocalAuthBackend extends BiometricBackend {
  /// [authentication] est injectable pour les tests.
  LocalAuthBackend({LocalAuthentication? authentication})
      : _la = authentication ?? LocalAuthentication();

  final LocalAuthentication _la;

  @override
  Future<BiometricAvailability> availability() async {
    try {
      final can = await _la.canCheckBiometrics;
      return can
          ? BiometricAvailability.ready
          : BiometricAvailability.unavailable;
    } catch (_) {
      // MissingPluginException (plateforme non couverte) ou erreur :
      // la biométrie est simplement indisponible.
      return BiometricAvailability.unavailable;
    }
  }

  @override
  Future<BiometricResult> authenticate({
    void Function(String hint)? onHint,
    String? reason,
  }) async {
    // Windows Hello ne supporte pas biometricOnly (le plugin lève
    // UnsupportedError) : le PIN peut servir de repli — comportement de la
    // plateforme. Biométrie stricte ailleurs (Android/iOS/macOS/web).
    // `kIsWeb` d'abord : `Platform.isWindows` lève `UnsupportedError` sur le
    // web (stub `dart:io`), où `local_auth` passe par WebAuthn.
    final isWindows = !kIsWeb && Platform.isWindows;
    final ok = await _la.authenticate(
      localizedReason: reason ?? '',
      biometricOnly: !isWindows,
    );
    // local_auth ne distingue pas non-correspondance / annulation : le
    // dialogue système a déjà montré son propre feedback.
    return ok ? BiometricResult.success : BiometricResult.cancelled;
  }

  @override
  void cancel() {
    // local_auth est modal et bloquant : l'annulation est gérée par la
    // fermeture de l'écran (dispose). Rien à faire ici.
  }
}
