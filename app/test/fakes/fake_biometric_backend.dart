import 'dart:async';

import 'package:magicpassword/platform/biometric_backend.dart';

/// [BiometricBackend] scriptable : remplace `local_auth` / fprintd dans les
/// tests d'UI (aucun appel système).
class FakeBiometricBackend extends BiometricBackend {
  FakeBiometricBackend({
    this.result = BiometricResult.success,
    this.availabilityResult = BiometricAvailability.ready,
    this.availabilityGate,
  });

  /// Si non nul, [availability] attend ce completer avant de répondre : simule
  /// une sonde qui traîne (D-Bus fprintd muet, trousseau verrouillé).
  Completer<BiometricAvailability>? availabilityGate;

  /// Résultat de la prochaine authentification.
  BiometricResult result;

  /// Disponibilité rapportée par [availability].
  BiometricAvailability availabilityResult;

  /// Nombre d'authentifications lancées (vérifie qu'un tap déclenche bien la
  /// biométrie).
  int authCalls = 0;

  /// Nombre d'annulations ([cancel]).
  int cancels = 0;

  /// Raison transmise par le dernier appel (texte système).
  String? lastReason;

  @override
  Future<BiometricAvailability> availability() {
    final gate = availabilityGate;
    if (gate != null) return gate.future;
    return Future.value(availabilityResult);
  }

  @override
  Future<BiometricResult> authenticate({
    void Function(String hint)? onHint,
    String? reason,
  }) async {
    authCalls++;
    lastReason = reason;
    return result;
  }

  @override
  void cancel() => cancels++;
}
