import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:magicpassword/sync/sync_credentials.dart';

import 'fakes/fake_secret_store.dart';

/// Mot de passe du compte de sync mémorisé pour la reconnexion biométrique :
/// lié au serveur + e-mail, oublié sur demande, jamais bloquant en lecture.
void main() {
  late FakeSecretStore store;
  late SyncCredentials creds;

  setUp(() {
    store = FakeSecretStore();
    creds = SyncCredentials(store: store);
  });

  test('enregistre puis relit le mot de passe du compte', () async {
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

  test('un autre e-mail (ou serveur) ne réutilise pas le mot de passe',
      () async {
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

  test("un mot de passe vide n'est pas enregistré", () async {
    await creds.save(serverUrl: 'https://srv', email: 'a@b.com', password: '');
    expect(store.values, isEmpty);
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
  });

  test('clear → plus de mot de passe', () async {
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

  test("entrée illisible (JSON corrompu) → null, pas d'exception", () async {
    store.values['sync_password'] = 'pas du json';
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
    // JSON valide mais pas un objet.
    store.values['sync_password'] = '"chaine"';
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
  });

  test('keystore en erreur → read rend null, clear ne lève pas', () async {
    await creds.save(
      serverUrl: 'https://srv',
      email: 'a@b.com',
      password: 's3cret',
    );
    store.readError = Exception('keystore verrouillé');
    expect(
      await creds.read(serverUrl: 'https://srv', email: 'a@b.com'),
      isNull,
    );
    // L'effacement est une précaution : il ne doit jamais faire échouer une
    // déconnexion, même si le keystore est indisponible.
    store.readError = null;
    await creds.clear();
    expect(store.values, isEmpty);
  });

  test('une écriture impossible (keystore absent) remonte', () async {
    store.writeError = Exception('keystore indisponible');
    expect(
      () => creds.save(
        serverUrl: 'https://srv',
        email: 'a@b.com',
        password: 's3cret',
      ),
      throwsA(isA<Exception>()),
    );
  });

  // Un trousseau verrouillé sans agent de déverrouillage (libsecret, Keychain)
  // laisse l'appel suspendu : sans borne, le dialogue de reconnexion ne
  // s'ouvrait jamais et la synchro restait figée sur son voile.
  test('keystore bloqué → read rend null, save échoue vite', () async {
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
