import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'support/temp_dir.dart';

/// `deleteTempDir()` — end-of-test cleanup tolerant to I/O still in flight.
///
/// The case that motivated this helper (a file locked by an open handle) is not
/// reproducible on POSIX: deleting an open file always succeeds there. These
/// tests therefore cover the contract that matters here — it cleans up, and it
/// never throws when the directory is already gone.
void main() {
  test('deletes a directory and its content', () async {
    final dir = await Directory.systemTemp.createTemp('mp-temp-dir');
    final file = File(p.join(dir.path, 'vault.mpvault'));
    await file.writeAsBytes(const [1, 2, 3], flush: true);

    await deleteTempDir(dir);

    expect(dir.existsSync(), isFalse);
  });

  test('does not throw when the directory is already gone', () async {
    final dir = await Directory.systemTemp.createTemp('mp-temp-dir-gone');
    await dir.delete(recursive: true);

    await expectLater(deleteTempDir(dir), completes);
  });

  test('gives up without throwing when the directory stays locked', () async {
    // Windows has no chmod; on POSIX dropping the write permission of the
    // folder makes its entries undeletable (EACCES) — the equivalent of a
    // still-open handle on Windows.
    if (Platform.isWindows) return;
    final dir = await Directory.systemTemp.createTemp('mp-temp-dir-locked');
    await File(p.join(dir.path, 'vault.mpvault')).writeAsBytes(const [1]);
    await Process.run('chmod', ['0555', dir.path]);

    try {
      // The contract that keeps CI green: at worst a directory left behind in
      // %TEMP%, never a test failing on a cleanup detail.
      await expectLater(deleteTempDir(dir), completes);
      expect(dir.existsSync(), isTrue, reason: 'the lock is still in place');
    } finally {
      await Process.run('chmod', ['0755', dir.path]);
      await dir.delete(recursive: true);
    }
  });
}
