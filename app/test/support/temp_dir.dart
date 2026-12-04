import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Best-effort deletion of a test's temporary directory.
///
/// Several screen tests trigger a **real** vault save (`File.writeAsBytes`)
/// from a `tap` without awaiting it: their assertions only look at the
/// in-memory state. The test therefore ends with a write still in flight, and
/// on Windows the still-open handle locks the file: `Directory.delete` fails
/// with `PathAccessException` (errno 32) — which made the `app (Windows)` CI
/// job fail on three tests that were otherwise green. On Linux/macOS deleting
/// a still-open file succeeds (the inode lives until the close), hence the gap
/// between the two platforms.
///
/// Waiting is not always enough either: the completion of an I/O started inside
/// the fake-async zone of `testWidgets` is a microtask that no `pump` flushes
/// anymore once the test body has ended. Hence the strategy: a few retries (the
/// write often finishes during `tearDown`), then give up on the cleanup with a
/// warning. A few kilobytes left in `%TEMP%` cost less than a green test
/// failing on a plumbing detail.
Future<void> deleteTempDir(Directory dir) async {
  const pause = Duration(milliseconds: 25);
  const attempts = 20; // ≈ 0.5 s

  // A test that failed in its `setUp` never created the directory.
  if (!await dir.exists()) return;

  for (var attempt = 1; ; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException catch (e) {
      if (attempt >= attempts) {
        printOnFailure(
          'temporary directory not deleted (${dir.path}): ${e.message}',
        );
        return;
      }
      await Future<void>.delayed(pause);
    }
  }
}
