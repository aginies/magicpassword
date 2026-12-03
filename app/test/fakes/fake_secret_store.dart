import 'dart:async';

import 'package:magicpassword/sync/sync_credentials.dart';

/// In-memory [SecretStore]: stands in for the native keystore in tests
/// (`flutter_secure_storage` has no implementation outside a platform).
class FakeSecretStore implements SecretStore {
  /// Written values, indexed by key (`sync_password` for [SyncCredentials]).
  final Map<String, String> values = {};

  /// Error to throw from [read] (`null` = success): simulates a locked or
  /// unavailable keystore.
  Object? readError;

  /// When non-null, [read] waits for this completer before answering:
  /// simulates libsecret/Keychain blocked with no unlock agent.
  Completer<String?>? readGate;

  /// Error to throw from [write].
  Object? writeError;

  /// When non-null, [write] waits for this completer before answering.
  ///
  /// Same purpose as [readGate]: a keystore that never answers.
  Completer<void>? writeGate;

  /// Number of deletions requested (checks that the secret is really
  /// forgotten).
  int deletes = 0;

  @override
  Future<String?> read(String key) async {
    final error = readError;
    if (error != null) throw error;
    final gate = readGate;
    if (gate != null) return gate.future;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    final error = writeError;
    if (error != null) throw error;
    final gate = writeGate;
    if (gate != null) return gate.future;
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deletes++;
    values.remove(key);
  }
}
