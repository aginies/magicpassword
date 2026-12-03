import 'dart:async';

import 'package:magicpassword/sync/sync_credentials.dart';

/// [SecretStore] en mémoire : remplace le keystore natif dans les tests
/// (`flutter_secure_storage` n'a pas d'implémentation hors plateforme).
class FakeSecretStore implements SecretStore {
  /// Valeurs écrites, indexées par clé (`sync_password` pour
  /// [SyncCredentials]).
  final Map<String, String> values = {};

  /// Erreur à lever sur [read] (`null` = succès) : simule un keystore
  /// verrouillé/indisponible.
  Object? readError;

  /// Si non nul, [read] attend ce completer avant de répondre : simule
  /// libsecret/Keychain bloqué sans agent de déverrouillage.
  Completer<String?>? readGate;

  /// Erreur à lever sur [write].
  Object? writeError;

  /// Si non nul, [write] attend ce completer avant de répondre (keystore
  /// bloqué, comme [readGate]).
  Completer<void>? writeGate;

  /// Nombre d'effacements demandés (vérifie qu'on oublie bien le secret).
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
