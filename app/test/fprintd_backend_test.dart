import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/platform/biometric_backend.dart';
import 'package:magicpassword/platform/fprintd/fprintd_backend.dart';
import 'package:magicpassword/platform/fprintd/fprintd_client.dart';

import 'fakes/fake_fprintd_client.dart';

/// Tests de la machine à états de [FprintdBackend], avec un faux
/// [FprintdClient] (pas de D-Bus, pas de lecteur).
///
/// Scénarios couverts (cf. plan fprintd §6.2) : disponibilité, succès,
/// non-correspondance, indice non terminal, erreurs de claim (occupé /
/// refusé), annulation, timeout, et la séquence d'appels (claim →
/// verifyStart → … → verifyStop → release → close).
void main() {
  group('availability', () {
    test('aucun lecteur → unavailable', () async {
      final fake = FakeFprintdClient()..defaultDevice = null;
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.unavailable);
    });

    test('aucune empreinte (NoEnrolledPrints) → notEnrolled', () async {
      final fake = FakeFprintdClient()
        ..listEnrolledFingersError = const FprintdException(
          FprintdError.noEnrolledPrints,
          'No enrolled prints',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.notEnrolled);
    });

    test('liste vide (cas défensif) → notEnrolled', () async {
      final fake = FakeFprintdClient()..enrolledFingers = const [];
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.notEnrolled);
    });

    test('empreintes présentes → ready', () async {
      final fake = FakeFprintdClient()..enrolledFingers = const ['left-thumb'];
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.ready);
    });
  });

  group('authenticate', () {
    test('succès : verify-match → success + séquence d\'appels', () async {
      final fake = FakeFprintdClient()
        ..scriptedStatuses = const [('verify-match', true)];
      final backend = FprintdBackend(clientFactory: () => fake);

      final result = await backend.authenticate();

      expect(result, BiometricResult.success);
      expect(
        fake.calls,
        [
          'getDefaultDevice',
          'verifyStatusStream',
          'claim',
          'verifyStart',
          'verifyStop',
          'release',
          'close',
        ],
      );
    });

    test('statut terminal émis pendant VerifyStart (doigt déjà posé) → success', () async {
      // Capteur « press » avec le doigt déjà sur le lecteur : fprintd peut
      // envoyer `verify-match` avant que `VerifyStart` ait rendu la main. Un
      // backend qui n'écoute qu'après perdrait le statut (→ timeout).
      final fake = FakeFprintdClient()
        ..emitStatusesDuringVerifyStart = true
        ..scriptedStatuses = const [('verify-match', true)];
      final backend = FprintdBackend(
        clientFactory: () => fake,
        timeout: const Duration(seconds: 5),
      );

      expect(await backend.authenticate(), BiometricResult.success);
      expect(fake.calls, containsAll(['claim', 'verifyStart', 'verifyStop']));
    });

    test('non-correspondance : verify-no-match → noMatch', () async {
      final fake = FakeFprintdClient()
        ..scriptedStatuses = const [('verify-no-match', true)];
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.noMatch);
    });

    test('indice non terminal puis succès : onHint appelé', () async {
      final fake = FakeFprintdClient()
        ..scriptedStatuses = const [
          ('verify-retry-scan', false),
          ('verify-match', true),
        ];
      final backend = FprintdBackend(clientFactory: () => fake);

      final hints = <String>[];
      final result = await backend.authenticate(
        onHint: hints.add,
      );

      expect(result, BiometricResult.success);
      expect(hints, ['verify-retry-scan']);
    });

    test('aucun lecteur pendant authenticate (NoSuchDevice) → noReader', () async {
      final fake = FakeFprintdClient()
        ..getDefaultDeviceError = const FprintdException(
          FprintdError.noDevice,
          'No fingerprint reader',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.noReader);
    });

    test('fprintd arrêté (ServiceUnknown) → noReader', () async {
      final fake = FakeFprintdClient()
        ..getDefaultDeviceError = const FprintdException(
          FprintdError.serviceUnavailable,
          'fprintd is not running',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.noReader);
    });

    test('claim AlreadyInUse → busy', () async {
      final fake = FakeFprintdClient()
        ..claimError = const FprintdException(
          FprintdError.alreadyInUse,
          'Device is busy',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.busy);
    });

    test('claim PermissionDenied → denied', () async {
      final fake = FakeFprintdClient()
        ..claimError = const FprintdException(
          FprintdError.permissionDenied,
          'Not allowed to use device',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.denied);
    });

    test('annulation : cancel() → cancelled + cleanup', () async {
      final fake = FakeFprintdClient(); // aucun statut terminal
      final backend = FprintdBackend(clientFactory: () => fake);

      final future = backend.authenticate();
      await fake.verifyStarted.future; // le backend attend un statut
      backend.cancel();

      expect(await future, BiometricResult.cancelled);
      // Le cleanup a eu lieu (verifyStop, release, close).
      expect(fake.calls, containsAll(['verifyStop', 'release', 'close']));
    });

    test('timeout : aucun statut dans le délai → cancelled', () async {
      final fake = FakeFprintdClient(); // aucun statut terminal
      final backend = FprintdBackend(
        clientFactory: () => fake,
        timeout: const Duration(milliseconds: 50),
      );

      expect(await backend.authenticate(), BiometricResult.cancelled);
    });
  });
}
