import 'dart:async';

import 'package:dbus/dbus.dart';

import 'fprintd_client.dart';

/// Implémentation D-Bus de [FprintdClient] (fprintd 1.x, API
/// `Claim` → `VerifyStart` → signal `VerifyStatus` → `VerifyStop` →
/// `Release`).
///
/// Noms d'erreur vérifiés dans le source de fprintd 1.94.3
/// (`src/net.reactivated.Fprint.{Manager,Device}.xml`).
class FprintdClientReal implements FprintdClient {
  FprintdClientReal() : _client = DBusClient.system();

  /// [client] est injectable pour les tests.
  FprintdClientReal.withClient(DBusClient client) : _client = client;

  final DBusClient _client;

  static const String _service = 'net.reactivated.Fprint';
  static const String _managerIface = 'net.reactivated.Fprint.Manager';
  static const String _deviceIface = 'net.reactivated.Fprint.Device';
  static const DBusObjectPath _managerPath =
      DBusObjectPath.unchecked('/net/reactivated/Fprint/Manager');

  /// Préfixe des erreurs fprintd (`net.reactivated.Fprint.Error.`).
  static const String _errorPrefix = 'net.reactivated.Fprint.Error.';

  final Map<String, DBusRemoteObject> _devices = {};

  late final DBusRemoteObject _manager = DBusRemoteObject(
    _client,
    name: _service,
    path: _managerPath,
  );

  DBusRemoteObject _device(String path) {
    return _devices[path] ??= DBusRemoteObject(
      _client,
      name: _service,
      path: DBusObjectPath(path),
    );
  }

  /// Exécute [body] en traduisant les erreurs D-Bus en [FprintdException].
  Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on DBusMethodResponseException catch (e) {
      throw _translate(e);
    } on DBusClosedException {
      throw const FprintdException(
        FprintdError.connectionClosed,
        'DBus connection closed',
      );
    }
  }

  /// Traduit un nom d'erreur D-Bus en [FprintdException].
  FprintdException _translate(DBusMethodResponseException e) {
    final name = e.errorName;
    if (name == 'org.freedesktop.DBus.Error.ServiceUnknown') {
      return FprintdException(
        FprintdError.serviceUnavailable,
        'fprintd is not running ($name)',
      );
    }
    if (name.startsWith(_errorPrefix)) {
      final suffix = name.substring(_errorPrefix.length);
      switch (suffix) {
        case 'NoSuchDevice':
          return const FprintdException(
            FprintdError.noDevice,
            'No fingerprint reader',
          );
        case 'NoEnrolledPrints':
          return const FprintdException(
            FprintdError.noEnrolledPrints,
            'No enrolled fingerprints',
          );
        case 'AlreadyInUse':
          return const FprintdException(
            FprintdError.alreadyInUse,
            'Fingerprint reader is busy',
          );
        case 'PermissionDenied':
          return const FprintdException(
            FprintdError.permissionDenied,
            'Access to the fingerprint reader was denied',
          );
        case 'NoActionInProgress':
          return const FprintdException(
            FprintdError.noActionInProgress,
            'No verification in progress',
          );
        default:
          return FprintdException(FprintdError.deviceError, name);
      }
    }
    return FprintdException(FprintdError.deviceError, name);
  }

  @override
  Future<String?> getDefaultDevice() => _call(() async {
        final result = await _manager.callMethod(
          _managerIface,
          'GetDefaultDevice',
          const <DBusValue>[],
          replySignature: DBusSignature('o'),
        );
        return result.returnValues.single.asString();
      });

  @override
  Future<List<String>> listEnrolledFingers(String devicePath) =>
      _call(() async {
        final result = await _device(devicePath).callMethod(
          _deviceIface,
          'ListEnrolledFingers',
          // "" = utilisateur appelant (pas de contrôle `setusername`).
          const [DBusString('')],
          replySignature: DBusSignature('as'),
        );
        return result.returnValues.single.asStringArray().toList();
      });

  @override
  Future<void> claim(String devicePath) => _call(() async {
        await _device(devicePath).callMethod(
          _deviceIface,
          'Claim',
          const [DBusString('')],
        );
      });

  @override
  Future<void> verifyStart(String devicePath) => _call(() async {
        await _device(devicePath).callMethod(
          _deviceIface,
          'VerifyStart',
          // "any" : fprintd choisit (une empreinte → celle-là ; plusieurs +
          // capacité IDENTIFY → identification parmi toutes).
          const [DBusString('any')],
        );
      });

  @override
  Future<void> verifyStop(String devicePath) => _call(() async {
        await _device(devicePath).callMethod(
          _deviceIface,
          'VerifyStop',
          const <DBusValue>[],
        );
      });

  @override
  Future<void> release(String devicePath) => _call(() async {
        await _device(devicePath).callMethod(
          _deviceIface,
          'Release',
          const <DBusValue>[],
        );
      });

  @override
  Stream<(String, bool)> verifyStatusStream(String devicePath) {
    final stream = DBusRemoteObjectSignalStream(
      object: _device(devicePath),
      interface: _deviceIface,
      name: 'VerifyStatus',
      signature: DBusSignature('sb'),
    );
    return stream.map(
      (signal) => (signal.values[0].asString(), signal.values[1].asBoolean()),
    );
  }

  @override
  Future<void> close() => _client.close();
}
