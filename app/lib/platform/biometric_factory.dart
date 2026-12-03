import 'dart:io' show Platform;

import 'biometric_backend.dart';
import 'fprintd/fprintd_backend.dart';
import 'local_auth_backend.dart';

/// Crée le backend biométrique de la plateforme courante.
///
/// - **Linux** : [FprintdBackend] (fprintd via D-Bus, `net.reactivated.Fprint`).
/// - **ailleurs** (macOS, Windows, Android, iOS) : [LocalAuthBackend]
///   (`local_auth`).
BiometricBackend createBiometricBackend() {
  if (Platform.isLinux) {
    return FprintdBackend();
  }
  return LocalAuthBackend();
}
