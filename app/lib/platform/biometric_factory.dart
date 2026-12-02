import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;

import 'biometric_backend.dart';
import 'fprintd/fprintd_backend_web.dart'
    if (dart.library.io) 'fprintd/fprintd_backend.dart';
import 'local_auth_backend.dart';

/// Crée le backend biométrique de la plateforme courante.
///
/// - **Linux** : [FprintdBackend] (fprintd via D-Bus, `net.reactivated.Fprint`).
/// - **ailleurs** (macOS, Windows, Android, iOS, web) : [LocalAuthBackend]
///   (`local_auth`).
///
/// L'import conditionnel garantit que `package:dbus` n'est compilé que sur les
/// plateformes `dart:io` ; sur le web, le stub [FprintdBackend] (toujours
/// indisponible) est chargé à la place.
///
/// Attention : `Platform.isLinux` **lève** `UnsupportedError` sur le web (le
/// stub `dart:io` existe mais tous ses membres jettent) — d'où le garde
/// `kIsWeb`, sans quoi l'usine planterait à l'ouverture de l'écran de
/// déverrouillage (appelée depuis `initState`).
BiometricBackend createBiometricBackend() {
  if (!kIsWeb && Platform.isLinux) {
    return FprintdBackend();
  }
  return LocalAuthBackend();
}
