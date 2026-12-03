import 'dart:async';

import 'package:magicpassword/platform/fprintd/fprintd_client.dart';

/// Fake [FprintdClient] for tests: scripts the `VerifyStatus` statuses and the
/// errors, and logs the calls so the sequence can be checked
/// (claim → verifyStart → … → verifyStop → release → close).
///
/// The [scriptedStatuses] are emitted after `verifyStart` (through a zero
/// delay), which reproduces the real behaviour: fprintd only emits a status
/// once verification started, hence after the backend raised its
/// "verification started" flag.
class FakeFprintdClient implements FprintdClient {
  /// Reader path returned by [getDefaultDevice] (`null` = none).
  String? defaultDevice = '/net/reactivated/Fprint/Device/0';

  /// Fingers returned by [listEnrolledFingers] (empty = not enrolled).
  List<String> enrolledFingers = const ['right-index-finger'];

  /// Error to throw from `claim` (`null` = success).
  Object? claimError;

  /// Error to throw from `getDefaultDevice` (`null` = success) — used to
  /// simulate a missing fprintd (`serviceUnavailable`) or no reader.
  Object? getDefaultDeviceError;

  /// Error to throw from `verifyStart` (`null` = success).
  Object? verifyStartError;

  /// Error to throw from `listEnrolledFingers` (`null` = success).
  Object? listEnrolledFingersError;

  /// Statuses to emit on the stream after `verifyStart`, in order.
  List<(String, bool)> scriptedStatuses = const [];

  /// Emits the statuses **during** `VerifyStart` (before it returns), like a
  /// "press" sensor with the finger already on it: the backend must not lose
  /// the terminal status.
  bool emitStatusesDuringVerifyStart = false;

  /// Log of the calls, in order.
  final List<String> calls = [];

  /// Completed when `verifyStart` is called (the backend is then about to wait
  /// for a terminal status) — handy to synchronise tests.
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
      // Emission during the call: the stream delivers those statuses in the
      // same event loop, before the backend resumes after `await`.
      for (final status in scriptedStatuses) {
        _controller?.add(status);
      }
      return;
    }
    if (verifyStartError != null) throw verifyStartError!;
    // Deferred emission: guarantees the backend raised its flag before
    // receiving the statuses (like fprintd, which only emits after
    // verification started).
    unawaited(
      Future<void>.delayed(Duration.zero, () {
        for (final status in scriptedStatuses) {
          _controller?.add(status);
        }
      }),
    );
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
    _controller = StreamController<(String, bool)>(onListen: () {});
    return _controller!.stream;
  }

  @override
  Future<void> close() async {
    calls.add('close');
    await _controller?.close();
  }
}
