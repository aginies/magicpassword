import 'dart:async';

/// Erreurs que peut lever un [FprintdClient].
///
/// Chaque valeur correspond à un nom d'erreur D-Bus de fprintd
/// (`net.reactivated.Fprint.Error.*`) ou à une condition de transport.
enum FprintdError {
  /// Aucun lecteur d'empreintes connecté
  /// (`GetDefaultDevice` → `…Error.NoSuchDevice`).
  noDevice,

  /// fprintd n'est pas installé ou ne tourne pas
  /// (`org.freedesktop.DBus.Error.ServiceUnknown`).
  serviceUnavailable,

  /// Aucune empreinte enregistrée pour l'utilisateur courant
  /// (`ListEnrolledFingers` → `…Error.NoEnrolledPrints`).
  noEnrolledPrints,

  /// Le lecteur est déjà réclamé par un autre client
  /// (`Claim` → `…Error.AlreadyInUse`).
  alreadyInUse,

  /// polkit a refusé l'accès (`Claim`/`VerifyStart` →
  /// `…Error.PermissionDenied`) — typiquement une session inactive.
  permissionDenied,

  /// Aucune action de vérification en cours
  /// (`VerifyStop` → `…Error.NoActionInProgress`).
  noActionInProgress,

  /// Erreur du lecteur ou interne à fprintd (débranchement,
  /// `…Error.Internal`, …).
  deviceError,

  /// La connexion D-Bus a été fermée en cours d'opération.
  connectionClosed,
}

/// Exception levée par un [FprintdClient].
class FprintdException implements Exception {
  const FprintdException(this.code, this.message);

  /// Catégorie d'erreur.
  final FprintdError code;

  /// Détail (nom d'erreur D-Bus ou message du daemon).
  final String message;

  @override
  String toString() => 'FprintdException(${code.name}): $message';
}

/// Couche mince sur les appels D-Bus de fprintd utilisés par le backend.
///
/// L'implémentation réelle (`FprintdClientReal`) parle D-Bus via
/// `package:dbus` ; les tests injectent un faux qui enregistre les appels et
/// émet des signaux à la demande.
///
/// Conventions :
/// - les méthodes ne lèvent que [FprintdException] (les erreurs D-Bus sont
///   traduites par l'implémentation réelle) ;
/// - une seule opération à la fois par instance ;
/// - [close] doit être appelé (le backend le fait dans un `finally`).
abstract class FprintdClient {
  const FprintdClient();

  /// Chemin d'objet du lecteur par défaut, ou `null` s'il n'y a aucun
  /// lecteur. Lève [FprintdException] (`noDevice`, `serviceUnavailable`, …).
  ///
  /// NB : fprintd 1.94.x ne renvoie pas `/` — il lève `NoSuchDevice` ; le
  /// `null` n'est donc qu'une possibilité défensive (et ce que fait le faux
  /// des tests).
  Future<String?> getDefaultDevice();

  /// Empreintes enregistrées pour l'utilisateur courant (pas de `Claim`
  /// requis). Lève [FprintdException] (`noEnrolledPrints`, …).
  Future<List<String>> listEnrolledFingers(String devicePath);

  /// Réclame le lecteur pour l'utilisateur appelant.
  /// Lève [FprintdException] (`alreadyInUse`, `permissionDenied`, …).
  Future<void> claim(String devicePath);

  /// Démarre la vérification avec n'importe quelle empreinte enregistrée
  /// (`"any"`). Retourne immédiatement ; le résultat arrive par
  /// [verifyStatusStream]. Lève [FprintdException] (`permissionDenied`, …).
  Future<void> verifyStart(String devicePath);

  /// Arrête la vérification en cours. Peut bloquer ~1 s (grâce de fprintd
  /// pour laisser le vrai résultat passer). Lève [FprintdException]
  /// (`noActionInProgress`, …).
  Future<void> verifyStop(String devicePath);

  /// Libère la réclamation du lecteur.
  Future<void> release(String devicePath);

  /// Flux des signaux `VerifyStatus(result, done)` du lecteur.
  ///
  /// À écouter **avant** [verifyStart] (fprintd peut émettre dès le claim) ;
  /// l'abonnement doit être annulé (le backend le fait dans un `finally`).
  Stream<(String, bool)> verifyStatusStream(String devicePath);

  /// Ferme la connexion D-Bus.
  Future<void> close();
}
