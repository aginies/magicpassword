import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests of the passkey attributes ([Entry.hasPasskey], `KPEX_PASSKEY_*`).
///
/// The attributes follow the KeePassXC convention: `KPEX_PASSKEY_RELYING_PARTY`,
/// `KPEX_PASSKEY_USERNAME`, `KPEX_PASSKEY_CREDENTIAL_ID`,
/// `KPEX_PASSKEY_PRIVATE_KEY_PEM`, `KPEX_PASSKEY_USER_HANDLE`. The three
/// secrets (credential ID, private key, user handle) are stored as
/// [ProtectedValue], the other two as [PlainValue] — like KeePassXC does
/// (see also `core/kdbx/test/kpex_custom_strings_test.dart` for the
/// save/merge preservation).
///
/// Light KDF (16 MiB, 2 iterations) for fast tests: the logic is identical to
/// the default KDF.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

const _pem = '-----BEGIN PRIVATE KEY-----\n'
    'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
    '-----END PRIVATE KEY-----';

void main() {
  test('set/get: the five attributes', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';
    entry.url = 'https://example.com';
    entry.passkeyRelyingParty = 'example.com';
    entry.passkeyUsername = 'alice@example.com';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyUserHandle = 'dXNlci1oYW5kbGU';
    entry.passkeyPrivateKeyPem = _pem;

    expect(entry.passkeyRelyingParty, 'example.com');
    expect(entry.passkeyUsername, 'alice@example.com');
    expect(entry.passkeyCredentialId, 'Y3JlZC1pZA');
    expect(entry.passkeyUserHandle, 'dXNlci1oYW5kbGU');
    expect(entry.passkeyPrivateKeyPem, _pem);
  });

  test('hasPasskey: credential ID + private key required', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';

    expect(entry.hasPasskey, isFalse);
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    expect(entry.hasPasskey, isFalse, reason: 'missing private key');
    entry.passkeyPrivateKeyPem = _pem;
    expect(entry.hasPasskey, isTrue);
    // A single partial attribute: no passkey.
    final partial = vault.rootGroup.createEntry();
    partial.title = 'Partiel';
    partial.passkeyRelyingParty = 'example.com';
    expect(partial.hasPasskey, isFalse);
  });

  test('hasAnyPasskey: at least one attribute (partial counts)', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';

    expect(entry.hasAnyPasskey, isFalse);
    // Any single attribute is enough for the detail/edit sections.
    entry.passkeyRelyingParty = 'example.com';
    expect(entry.hasAnyPasskey, isTrue);
    expect(entry.hasPasskey, isFalse, reason: 'still not a full passkey');
    // And clearing everything flips it back (empty == absent).
    entry.passkeyRelyingParty = '';
    expect(entry.hasAnyPasskey, isFalse);
  });

  test('"empty == absent" convention: setting "" removes the attribute',
      () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyPrivateKeyPem = _pem;
    expect(entry.hasPasskey, isTrue);

    entry.passkeyPrivateKeyPem = '';
    expect(entry.passkeyPrivateKeyPem, isEmpty);
    expect(entry.hasPasskey, isFalse, reason: 'private key removed');
    // The credential ID stays (the attributes are independent).
    expect(entry.passkeyCredentialId, 'Y3JlZC1pZA');
  });

  test('the KPEX_PASSKEY_* keys are not custom fields', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';
    entry.passkeyRelyingParty = 'example.com';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyPrivateKeyPem = _pem;
    entry.setCustomField('Autre', 'valeur');

    expect(entry.customFields, {'Autre': 'valeur'});
    // Clearing a custom field does not touch the passkey attributes.
    entry.removeCustomField('Autre');
    expect(entry.customFields, isEmpty);
    expect(entry.hasPasskey, isTrue);
  });

  test('save + reopen round trip: attributes and protection', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';
    entry.url = 'https://example.com';
    entry.passkeyRelyingParty = 'example.com';
    entry.passkeyUsername = 'alice@example.com';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyUserHandle = 'dXNlci1oYW5kbGU';
    entry.passkeyPrivateKeyPem = _pem;

    final bytes = await vault.save();
    final reopened = await VaultFile.open(bytes, 'master');
    final re = reopened.entries.single;

    expect(re.hasPasskey, isTrue);
    expect(re.passkeyRelyingParty, 'example.com');
    expect(re.passkeyUsername, 'alice@example.com');
    expect(re.passkeyCredentialId, 'Y3JlZC1pZA');
    expect(re.passkeyUserHandle, 'dXNlci1oYW5kbGU');
    expect(re.passkeyPrivateKeyPem, _pem);

    // The three secrets are ProtectedValue, the other two PlainValue
    // (KeePassXC convention).
    final kdbx = re.kdbxEntry;
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_CREDENTIAL_ID')), isA<ProtectedValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_PRIVATE_KEY_PEM')), isA<ProtectedValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_USER_HANDLE')), isA<ProtectedValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_RELYING_PARTY')), isA<PlainValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_USERNAME')), isA<PlainValue>());
  });

  test('full-text search: the relying party is findable', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Compte';
    entry.url = 'https://example.com';
    entry.passkeyRelyingParty = 'example.com';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyPrivateKeyPem = _pem;

    expect(vault.search('example.com'), [entry]);
    expect(vault.search('Y3JlZC1pZA'), [entry]);
    // A word absent from every field: no result.
    expect(vault.search('introuvable'), isEmpty);
  });
}
