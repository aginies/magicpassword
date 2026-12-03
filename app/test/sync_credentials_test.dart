import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:magicpassword/sync/sync_credentials.dart';

import 'fakes/fake_secret_store.dart';

/// Account password of the sync service, remembered for the biometric
/// reconnect: bound to server + e-mail, forgotten on demand, never blocking on
/// reads.
void main() {
  late FakeSecretStore store;
  late SyncCredentials creds;

  setUp(() {
    store = FakeSecretStore();
    creds = SyncCredentials(store: store);
  });

  test('saves then reads back the account password', () async {
    await creds.save(
      serverUrl: 'https://srv',
      email: 'a@b.com',
      password: 's3cret',
    );
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      's3cret',
    );
  });

  test('another e-mail (or server) does not reuse the password', () async {
    await creds.save(
      serverUrl: 'https://srv',
      email: 'a@b.com',
      password: 's3cret',
    );
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'autre@b.com'),
      isNull,
    );
    expect(
      await creds.read(serverUrl: 'https://autre', email: 'a@b.com'),
      isNull,
    );
  });

  test('an empty password is not saved', () async {
    await creds.save(serverUrl: 'https://srv', email: 'a@b.com', password: '');
    expect(store.values, isEmpty);
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
  });

  test('clear → no password left', () async {
    await creds.save(
      serverUrl: 'https://srv',
      email: 'a@b.com',
      password: 's3cret',
    );
    await creds.clear();
    expect(store.values, isEmpty);
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
  });

  test('unreadable entry (corrupted JSON) → null, no exception', () async {
    store.values['sync_password'] = 'not json at all';
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
    // Valid JSON but not an object.
    store.values['sync_password'] = '"a string"';
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
  });

  test('failing keystore → read returns null, clear does not throw', () async {
    await creds.save(
      serverUrl: 'https://srv',
      email: 'a@b.com',
      password: 's3cret',
    );
    store.readError = Exception('locked keystore');
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
    // Erasing is a precaution: it must never make a sign-out fail, even when
    // the keystore is unavailable.
    store.readError = null;
    await creds.clear();
    expect(store.values, isEmpty);
  });

  test('an impossible write (missing keystore) surfaces', () async {
    store.writeError = Exception('keystore unavailable');
    expect(
      () => creds.save(
        serverUrl: 'https://srv',
        email: 'a@b.com',
        password: 's3cret',
      ),
      throwsA(isA<Exception>()),
    );
  });

  // A locked keyring with no unlock agent (libsecret, Keychain) leaves the call
  // suspended: unbounded, the reconnect dialog never opened and the sync stayed
  // frozen behind its veil.
  test('blocked keystore → read returns null, save fails fast', () async {
    final blocked = SyncCredentials(
      store: store,
      timeout: const Duration(milliseconds: 50),
    );
    store.readGate = Completer<String?>();
    store.writeGate = Completer<void>();

    expect(
      await blocked.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
    await expectLater(
      blocked.save(
        serverUrl: 'https://srv',
        email: 'a@b.com',
        password: 's3cret',
      ),
      throwsA(isA<TimeoutException>()),
    );
  });
}
