import 'dart:async';

import '../biometric_backend.dart';

/// Stub web de [FprintdBackend] : chargé par l'import conditionnel de
/// `biometric_factory.dart` quand `dart:io` est absent (web).
///
/// Il ne parle jamais D-Bus et rapporte toujours [BiometricAvailability.
/// unavailable] — sur le web, la biométrie passe par `local_auth`
/// (WebAuthn), choisi par l'usine car `Platform.isLinux` y est faux.
class FprintdBackend extends BiometricBackend {
  @override
  Future<BiometricAvailability> availability() async =>
      BiometricAvailability.unavailable;

  @override
  Future<BiometricResult> authenticate({
    void Function(String hint)? onHint,
    String? reason,
  }) async =>
      BiometricResult.cancelled;

  @override
  void cancel() {}
}
