import 'dart:async';

import 'package:magicpassword/platform/fprintd/fprintd_client.dart';

/// Faux [FprintdClient] pour les tests : scripte les statuts `VerifyStatus`
/// et les erreurs, et journalise les appels pour vérifier la séquence
/// (claim → verifyStart → … → verifyStop → release → close).
///
/// Les statuts [scriptedStatuses] sont émis après `verifyStart` (via un
/// délai nul), ce qui reproduit le comportement réel : fprintd n'émet de
/// statut qu'après le démarrage de la vérification, donc après que le
/// backend ait posé son drapeau « vérification démarrée ».
class FakeFprintdClient implements FprintdClient {
  /// Chemin du lecteur renvoyé par [getDefaultDevice] (`null` = aucun).
  String? defaultDevice = '/net/reactivated/Fprint/Device/0';

  /// Empreintes renvoyées par [listEnrolledFingers] (vide = non enregistré).
  List<String> enrolledFingers = const ['right-index-finger'];

  /// Erreur à lever sur `claim` (`null` = succès).
  Object? claimError;

  /// Erreur à lever sur `getDefaultDevice` (`null` = succès) — sert à
  /// simuler fprintd absent (`serviceUnavailable`) ou sans lecteur.
  Object? getDefaultDeviceError;

  /// Erreur à lever sur `verifyStart` (`null` = succès).
  Object? verifyStartError;

  /// Erreur à lever sur `listEnrolledFingers` (`null` = succès).
  Object? listEnrolledFingersError;

  /// Statuts à émettre sur le flux après `verifyStart`, dans l'ordre.
  List<(String, bool)> scriptedStatuses = const [];

  /// Émet les statuts **pendant** `VerifyStart` (avant son retour), comme un
  /// capteur « press » avec le doigt déjà posé : le backend ne doit pas perdre
  /// le statut terminal.
  bool emitStatusesDuringVerifyStart = false;

  /// Journal des appels, dans l'ordre.
  final List<String> calls = [];

  /// Complété quand `verifyStart` est appelé (le backend s'apprête alors à
  /// attendre un statut terminal) — utile pour synchroniser les tests.
  final Completer<void> verifyStarted = Completer<void>();

  @override
  Future<String?> getDefaultDevice() async {
    calls.add('getDefaultDevice');
    if (getDefaultDeviceError != null) throw getDefaultDeviceError!;
    return defaultDevice;
  }

  @override
  Future<List<String>> listEnrolledFingers(String devicePath) async {
    calls.add('listEnrolledFingers');
    if (listEnrolledFingersError != null) throw listEnrolledFingersError!;
    return enrolledFingers;
  }

  @override
  Future<void> claim(String devicePath) async {
    calls.add('claim');
    if (claimError != null) throw claimError!;
  }

  @override
  Future<void> verifyStart(String devicePath) async {
    calls.add('verifyStart');
    if (!verifyStarted.isCompleted) verifyStarted.complete();
    if (emitStatusesDuringVerifyStart) {
      // Émission pendant l'appel : le flux délivre ces statuts dans la même
      // boucle d'événements, avant que le backend ne reprenne après `await`.
      for (final status in scriptedStatuses) {
        _controller?.add(status);
      }
      return;
    }
    if (verifyStartError != null) throw verifyStartError!;
    // Émission différée : garantit que le backend a posé son drapeau avant
    // de recevoir les statuts (comme fprintd, qui n'émet qu'après le
    // démarrage de la vérification).
    unawaited(Future<void>.delayed(Duration.zero, () {
      for (final status in scriptedStatuses) {
        _controller?.add(status);
      }
    }));
  }

  @override
  Future<void> verifyStop(String devicePath) async {
    calls.add('verifyStop');
  }

  @override
  Future<void> release(String devicePath) async {
    calls.add('release');
  }

  StreamController<(String, bool)>? _controller;

  @override
  Stream<(String, bool)> verifyStatusStream(String devicePath) {
    calls.add('verifyStatusStream');
    _controller = StreamController<(String, bool)>(
      onListen: () {},
    );
    return _controller!.stream;
  }

  @override
  Future<void> close() async {
    calls.add('close');
    await _controller?.close();
  }
}
