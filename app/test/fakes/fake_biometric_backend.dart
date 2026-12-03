import 'dart:async';

import 'package:magicpassword/platform/biometric_backend.dart';

/// Scriptable [BiometricBackend]: stands in for `local_auth` / fprintd in UI
/// tests (no system call at all).
class FakeBiometricBackend extends BiometricBackend {
  FakeBiometricBackend({
    this.result = BiometricResult.success,
    this.availabilityResult = BiometricAvailability.ready,
    this.availabilityGate,
  });

  /// When non-null, [availability] waits for this completer before answering:
  /// simulates a probe that drags on (mute fprintd D-Bus, locked keyring).
  Completer<BiometricAvailability>? availabilityGate;

  /// Result of the next authentication.
  BiometricResult result;

  /// Availability reported by [availability].
  BiometricAvailability availabilityResult;

  /// Number of authentications started (checks that a tap does trigger the
  /// biometric prompt).
  int authCalls = 0;

  /// Number of cancellations ([cancel]).
  int cancels = 0;

  /// Reason passed by the last call (system text).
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
