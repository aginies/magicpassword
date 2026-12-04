import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/platform/biometric_backend.dart';
import 'package:magicpassword/platform/fprintd/fprintd_backend.dart';
import 'package:magicpassword/platform/fprintd/fprintd_client.dart';

import 'fakes/fake_fprintd_client.dart';

/// Tests of the [FprintdBackend] state machine, with a fake [FprintdClient]
/// (no D-Bus, no reader).
///
/// Scenarios covered (see fprintd plan §6.2): availability, success, mismatch,
/// non-terminal hint, claim errors (busy / denied), cancellation, timeout, and
/// the call sequence (claim → verifyStart → … → verifyStop → release → close).
void main() {
  group('availability', () {
    test('no reader → unavailable', () async {
      final fake = FakeFprintdClient()..defaultDevice = null;
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.unavailable);
    });

    test('no enrolled print (NoEnrolledPrints) → notEnrolled', () async {
      final fake = FakeFprintdClient()
        ..listEnrolledFingersError = const FprintdException(
          FprintdError.noEnrolledPrints,
          'No enrolled prints',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.notEnrolled);
    });

    test('empty list (defensive case) → notEnrolled', () async {
      final fake = FakeFprintdClient()..enrolledFingers = const [];
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.notEnrolled);
    });

    test('enrolled fingers → ready', () async {
      final fake = FakeFprintdClient()..enrolledFingers = const ['left-thumb'];
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.availability(), BiometricAvailability.ready);
    });
  });

  group('authenticate', () {
    test('success: verify-match → success + call sequence', () async {
      final fake = FakeFprintdClient()
        ..scriptedStatuses = const [('verify-match', true)];
      final backend = FprintdBackend(clientFactory: () => fake);

      final result = await backend.authenticate();

      expect(result, BiometricResult.success);
      expect(fake.calls, [
        'getDefaultDevice',
        'verifyStatusStream',
        'claim',
        'verifyStart',
        'verifyStop',
        'release',
        'close',
      ]);
    });

    test('terminal status emitted during VerifyStart (finger already on) → success', () async {
      // "Press" sensor with the finger already on the reader: fprintd may send
      // `verify-match` before `VerifyStart` returned. A backend that only
      // starts listening afterwards would lose the status (→ timeout).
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

    test('mismatch: verify-no-match → noMatch', () async {
      final fake = FakeFprintdClient()
        ..scriptedStatuses = const [('verify-no-match', true)];
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.noMatch);
    });

    test('non-terminal hint then success: onHint is called', () async {
      final fake = FakeFprintdClient()
        ..scriptedStatuses = const [
          ('verify-retry-scan', false),
          ('verify-match', true),
        ];
      final backend = FprintdBackend(clientFactory: () => fake);

      final hints = <String>[];
      final result = await backend.authenticate(onHint: hints.add);

      expect(result, BiometricResult.success);
      expect(hints, ['verify-retry-scan']);
    });

    test('no reader during authenticate (NoSuchDevice) → noReader', () async {
      final fake = FakeFprintdClient()
        ..getDefaultDeviceError = const FprintdException(
          FprintdError.noDevice,
          'No fingerprint reader',
        );
      final backend = FprintdBackend(clientFactory: () => fake);

      expect(await backend.authenticate(), BiometricResult.noReader);
    });

    test('fprintd stopped (ServiceUnknown) → noReader', () async {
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

    test('cancellation: cancel() → cancelled + cleanup', () async {
      final fake = FakeFprintdClient(); // no terminal status
      final backend = FprintdBackend(clientFactory: () => fake);

      final future = backend.authenticate();
      await fake.verifyStarted.future; // the backend now waits for a status
      backend.cancel();

      expect(await future, BiometricResult.cancelled);
      // The cleanup ran (verifyStop, release, close).
      expect(fake.calls, containsAll(['verifyStop', 'release', 'close']));
    });

    test('timeout: no status within the delay → cancelled', () async {
      final fake = FakeFprintdClient(); // no terminal status
      final backend = FprintdBackend(
        clientFactory: () => fake,
        timeout: const Duration(milliseconds: 50),
      );

      expect(await backend.authenticate(), BiometricResult.cancelled);
    });
  });
}
