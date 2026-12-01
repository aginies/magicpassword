import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests des attributs passkey ([Entry.hasPasskey], `KPEX_PASSKEY_*`).
///
/// Les attributs suivent la convention KeePassXC : `KPEX_PASSKEY_RELYING_PARTY`,
/// `KPEX_PASSKEY_USERNAME`, `KPEX_PASSKEY_CREDENTIAL_ID`,
/// `KPEX_PASSKEY_PRIVATE_KEY_PEM`, `KPEX_PASSKEY_USER_HANDLE`. Les trois
/// secrets (credential ID, clé privée, user handle) sont stockés en
/// [ProtectedValue], les deux autres en [PlainValue] — comme chez KeePassXC
/// (voir aussi `core/kdbx/test/kpex_custom_strings_test.dart` pour la
/// préservation save/merge).
///
/// KDF allégé (16 MiB, 2 itérations) pour des tests rapides : la logique
/// est identique à celle du KDF par défaut.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

const _pem = '-----BEGIN PRIVATE KEY-----\n'
    'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
    '-----END PRIVATE KEY-----';

void main() {
  test('set/get : les cinq attributs', () async {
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

  test('hasPasskey : credential ID + clé privée requis', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';

    expect(entry.hasPasskey, isFalse);
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    expect(entry.hasPasskey, isFalse, reason: 'clé privée manquante');
    entry.passkeyPrivateKeyPem = _pem;
    expect(entry.hasPasskey, isTrue);
    // Attribut partiel seul : pas de passkey.
    final partial = vault.rootGroup.createEntry();
    partial.title = 'Partiel';
    partial.passkeyRelyingParty = 'example.com';
    expect(partial.hasPasskey, isFalse);
  });

  test('convention « vide == absent » : poser '' supprime l’attribut',
      () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyPrivateKeyPem = _pem;
    expect(entry.hasPasskey, isTrue);

    entry.passkeyPrivateKeyPem = '';
    expect(entry.passkeyPrivateKeyPem, isEmpty);
    expect(entry.hasPasskey, isFalse, reason: 'clé privée supprimée');
    // Le credential ID reste (les attributs sont indépendants).
    expect(entry.passkeyCredentialId, 'Y3JlZC1pZA');
  });

  test('les clés KPEX_PASSKEY_* ne sont pas des champs personnalisés',
      () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Example';
    entry.passkeyRelyingParty = 'example.com';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyPrivateKeyPem = _pem;
    entry.setCustomField('Autre', 'valeur');

    expect(entry.customFields, {'Autre': 'valeur'});
    // Effacer un champ personnalisé ne touche pas les attributs passkey.
    entry.removeCustomField('Autre');
    expect(entry.customFields, isEmpty);
    expect(entry.hasPasskey, isTrue);
  });

  test('aller-retour save + reopen : attributs et protection', () async {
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

    // Les trois secrets sont en ProtectedValue, les deux autres en
    // PlainValue (convention KeePassXC).
    final kdbx = re.kdbxEntry;
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_CREDENTIAL_ID')), isA<ProtectedValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_PRIVATE_KEY_PEM')), isA<ProtectedValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_USER_HANDLE')), isA<ProtectedValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_RELYING_PARTY')), isA<PlainValue>());
    expect(kdbx.getString(KdbxKey('KPEX_PASSKEY_USERNAME')), isA<PlainValue>());
  });

  test('recherche plein texte : le relying party est trouvable', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry();
    entry.title = 'Compte';
    entry.url = 'https://example.com';
    entry.passkeyRelyingParty = 'example.com';
    entry.passkeyCredentialId = 'Y3JlZC1pZA';
    entry.passkeyPrivateKeyPem = _pem;

    expect(vault.search('example.com'), [entry]);
    expect(vault.search('Y3JlZC1pZA'), [entry]);
    // Un mot absent de tous les champs : aucun résultat.
    expect(vault.search('introuvable'), isEmpty);
  });
}
