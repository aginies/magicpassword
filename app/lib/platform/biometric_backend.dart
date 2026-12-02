import 'dart:async';

/// Résultat terminal d'une [BiometricBackend.authenticate].
///
/// L'UI le traduit en chaîne localisée (table d'erreur du plan fprintd).
enum BiometricResult {
  /// L'empreinte a été reconnue.
  success,

  /// Empreinte non reconnue (fprintd `verify-no-match`).
  noMatch,

  /// Aucun lecteur utilisable : absent (`NoSuchDevice`) ou fprintd arrêté
  /// / non installé (`ServiceUnknown`).
  noReader,

  /// Lecteur occupé par un autre client (fprintd `AlreadyInUse`).
  busy,

  /// Accès refusé par polkit (fprintd `PermissionDenied`), typiquement
  /// une session inactive.
  denied,

  /// Erreur du lecteur ou interne (fprintd `verify-unknown-error`,
  /// `verify-disconnected`, `Internal`, …).
  deviceError,

  /// Annulation par l'utilisateur, timeout, ou échec non caractérisé
  /// (`local_auth` renvoie simplement `false`).
  cancelled,
}

/// État de préparation du déblocage biométrique, rapporté par un
/// [BiometricBackend].
enum BiometricAvailability {
  /// Aucun matériel/service biométrique utilisable, ou erreur
  /// (pas de lecteur, fprintd absent, polkit refusé, …).
  unavailable,

  /// Matériel présent mais aucune empreinte enregistrée (Linux/fprintd).
  /// Le bouton de déblocage reste affiché : il ouvre l'indice
  /// d'enregistrement dans les réglages système.
  notEnrolled,

  /// Prêt à authentifier.
  ready,
}

/// Backend de déblocage biométrique, indépendant de la plateforme.
///
/// Deux implémentations :
/// - [LocalAuthBackend] (`local_auth`) : Android, iOS, macOS, Windows, web.
/// - [FprintdBackend] (fprintd via D-Bus) : Linux.
///
/// Le backend est créé par `createBiometricBackend()` (voir
/// `biometric_factory.dart`) et vit aussi longtemps que l'écran qui
/// l'utilise ; `cancel()` est idempotent et sûr à appeler dans `dispose()`.
abstract class BiometricBackend {
  const BiometricBackend();

  /// Vérifie si le déblocage biométrique est utilisable.
  ///
  /// Ne lève pas d'exception : toute erreur (D-Bus, polkit, matériel)
  /// se traduit par [BiometricAvailability.unavailable].
  Future<BiometricAvailability> availability();

  /// Lance l'authentification et bloque jusqu'au résultat terminal.
  ///
  /// [onHint] reçoit les statuts non terminaux (position du doigt, …) pour
  /// affichage ; l'appelant les traduit en chaînes localisées.
  /// [reason] est la raison affichée par le système (local_auth) ; ignorée
  /// par fprintd (pas de dialogue système).
  ///
  /// Retourne [BiometricResult.success] si l'empreinte a été reconnue, ou un
  /// code d'échec précis sinon.
  Future<BiometricResult> authenticate({
    void Function(String hint)? onHint,
    String? reason,
  });

  /// Annule une [authenticate] en cours et libère le lecteur immédiatement.
  ///
  /// Idempotent ; sûr à appeler même si aucune authentification n'est en
  /// cours ou si le backend n'a jamais été utilisé.
  void cancel();
}
