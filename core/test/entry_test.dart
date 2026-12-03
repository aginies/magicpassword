import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests of the typed Entry/Group model and of the CRUD operations.
///
/// Light KDF (16 MiB, 2 iterations) for fast tests: the logic is identical to
/// the default KDF.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Key of the favourite flag, as set by [Entry.isFavorite].
final _favorite = KdbxKey('Favorite');

void main() {
  test('CRUD: create entry + group, standard fields', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final dev = root.createGroup('Dev');
    expect(dev.name, 'Dev');
    expect(dev.parent, root);
    expect(root.subgroups, [dev]);

    final entry = dev.createEntry();
    entry.title = 'GitHub';
    entry.url = 'https://github.com';
    entry.username = 'aginies';
    entry.password = 's3cr3t!';
    entry.notes = 'my account';
    entry.tags = 'dev,work';
    entry.otpAuth = 'otpauth://github.com:aginies';
    entry.cardNumber = '4111111111111111';
    entry.email = 'a@b.c';
    entry.setCustomField('Company', 'Acme');
    entry.isFavorite = true;

    expect(dev.entries, [entry]);
    expect(entry.group, dev);
    expect(vault.entries, [entry]);
    expect(vault.groups, [dev]);

    // Read back
    expect(entry.title, 'GitHub');
    expect(entry.url, 'https://github.com');
    expect(entry.username, 'aginies');
    expect(entry.password, 's3cr3t!');
    expect(entry.notes, 'my account');
    expect(entry.tags, 'dev,work');
    expect(entry.otpAuth, 'otpauth://github.com:aginies');
    expect(entry.cardNumber, '4111111111111111');
    expect(entry.email, 'a@b.c');
    expect(entry.customFields, {'Company': 'Acme'});
    expect(entry.isFavorite, true);
  });

  test('CRUD: update + delete an entry', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final entry = root.createEntry();
    entry.title = 'GitHub';
    entry.password = 's3cr3t!';

    entry.title = 'GitLab';
    entry.password = 'n3w!pass';
    expect(vault.entries, [entry]);
    expect(vault.entries.first.title, 'GitLab');
    expect(vault.entries.first.password, 'n3w!pass');

    root.removeEntry(entry);
    // The entry leaves the main list but stays in the recycle bin.
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin, isNotNull);
    expect(vault.recycleBin!.entries, [entry]);
    expect(vault.recycleBin!.entries.first.title, 'GitLab');
  });

  test('CRUD: deleting a group moves it with its content', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final dev = root.createGroup('Dev');
    final entry = dev.createEntry();
    entry.title = 'GitHub';

    root.removeGroup(dev);
    expect(vault.groups, <Group>[]);
    expect(vault.entries, <Entry>[]);
    // The group and its content are in the recycle bin.
    final trash = vault.recycleBin!;
    expect(trash.subgroups.map((g) => g.name), ['Dev']);
    expect(trash.subgroups.first.entries.map((e) => e.title), ['GitHub']);
  });

  test('Recycle bin: a deleted entry survives save + reopen', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final kept = root.createEntry();
    kept.title = 'Kept';
    final deleted = root.createEntry();
    deleted.title = 'Deleted';
    deleted.password = 'p@ss';

    root.removeEntry(deleted);
    final bytes = await vault.save();

    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.entries.map((e) => e.title), ['Kept']);
    // The recycle bin is persisted by the KDBX4 format (group + uuid in meta).
    final trash = vault2.recycleBin!;
    expect(trash.entries.map((e) => e.title), ['Deleted']);
    expect(trash.entries.first.password, 'p@ss');
    // It appears neither in the groups nor in the search.
    expect(vault2.groups.map((g) => g.name), isNot(contains(trash.name)));
    expect(vault2.search('Deleted'), <Entry>[]);
    expect(vault2.search('Kept').length, 1);
  });

  test('Recycle bin: created on demand, then reused', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;
    expect(vault.recycleBin, isNull);

    final a = root.createEntry()..title = 'A';
    final b = root.createEntry()..title = 'B';
    root.removeEntry(a);
    root.removeEntry(b);

    final trash = vault.recycleBin!;
    expect(trash.entries.map((e) => e.title), ['A', 'B']);
    // A single recycle bin, referenced by the file meta.
    expect(vault.file.body.meta.recycleBinEnabled.get(), true);
    expect(vault.file.body.meta.recycleBinUUID.get(), trash.kdbxGroup.uuid);
  });

  test('Permanent deletion: explicit opt-in, no recycle bin', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final entry = root.createEntry()..title = 'GitHub';
    root.removeEntryPermanently(entry);
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin, isNull);

    final group = root.createGroup('Dev');
    group.createEntry().title = 'Inside Dev';
    root.removeGroupPermanently(group);
    expect(vault.groups, <Group>[]);
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin, isNull);
  });

  test('Deletion: the object must belong to the group', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final dev = root.createGroup('Dev');
    final ops = root.createGroup('Ops');
    final entry = dev.createEntry()..title = 'GitHub';

    // Neither the entry nor the group is in `ops` → ArgumentError, nothing deleted.
    expect(() => ops.removeEntry(entry), throwsArgumentError);
    expect(() => ops.removeEntryPermanently(entry), throwsArgumentError);
    expect(() => ops.removeGroup(dev), throwsArgumentError);
    expect(() => ops.removeGroupPermanently(dev), throwsArgumentError);
    expect(vault.entries.map((e) => e.title), ['GitHub']);
    expect(vault.groups.map((g) => g.name), ['Dev', 'Ops']);
    expect(vault.recycleBin, isNull);

    // The parent group can delete them (including from a subgroup).
    root.removeEntry(entry);
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin!.entries.length, 1);
  });

  test(
    'Idempotence: setting the same value does not mark as modified',
    () async {
      final vault = await VaultFile.create(
        'master password',
        config: _fastConfig,
      );
      final root = vault.rootGroup;
      final entry = root.createEntry();
      entry.title = 'GitHub';
      final bytes = await vault.save();

      final vault2 = await VaultFile.open(bytes, 'master password');
      final entry2 = vault2.entries.first;
      expect(entry2.kdbxEntry.isDirty, false);

      entry2.title = 'GitHub'; // same value
      expect(entry2.kdbxEntry.isDirty, false);

      entry2.title = 'GitLab'; // different value
      expect(entry2.kdbxEntry.isDirty, true);
    },
  );

  test(
    'Persistence: typed fields are saved and reloaded',
    () async {
      final vault = await VaultFile.create(
        'master password',
        config: _fastConfig,
      );
      final root = vault.rootGroup;

      final entry = root.createEntry();
      entry.title = 'GitHub';
      entry.url = 'https://github.com';
      entry.username = 'aginies';
      entry.password = 's3cr3t!';
      entry.isFavorite = true;
      entry.setCustomField('Company', 'Acme');

      final bytes = await vault.save();
      final vault2 = await VaultFile.open(bytes, 'master password');

      final entry2 = vault2.entries.first;
      expect(entry2.title, 'GitHub');
      expect(entry2.url, 'https://github.com');
      expect(entry2.username, 'aginies');
      expect(entry2.password, 's3cr3t!');
      expect(entry2.isFavorite, true);
      expect(entry2.customFields, {'Company': 'Acme'});
    },
  );

  test(
    'The password is stored in a ProtectedValue (encrypted at rest)',
    () async {
      final vault = await VaultFile.create(
        'master password',
        config: _fastConfig,
      );
      final root = vault.rootGroup;
      final entry = root.createEntry();
      entry.password = 's3cr3t!';

      final raw = entry.kdbxEntry.getString(KdbxKeyCommon.PASSWORD);
      expect(raw, isA<ProtectedValue>());
      expect(raw!.getText(), 's3cr3t!');
    },
  );

  test('The TOTP secret is stored in a ProtectedValue (like the password)',
      () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();
    entry.otpAuth = 'otpauth://totp/Acme:alice?secret=JBSWY3DPEHPK3PXP';

    // The TOTP seed produces the second-factor codes: it is a secret.
    final raw = entry.kdbxEntry.getString(KdbxKeyCommon.OTP);
    expect(raw, isA<ProtectedValue>());
    expect(raw!.getText(), startsWith('otpauth://totp/Acme:alice'));

    // Survives a save / reopen, and stays readable by the app (the detail view
    // always parses this string in clear).
    final vault2 = await VaultFile.open(await vault.save(), 'master password');
    final out = vault2.entries.single;
    expect(out.otpAuth, startsWith('otpauth://totp/Acme:alice'));
  });

  test('API key: round-trip and ProtectedValue storage', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();
    entry.title = 'OpenAI';
    entry.apiKey = 'sk-abc123';

    // Stored encrypted at rest, like the password.
    final raw = entry.kdbxEntry.getString(KdbxKey('ApiKey'));
    expect(raw, isA<ProtectedValue>());
    expect(raw!.getText(), 'sk-abc123');

    // Does not leak into the custom fields.
    expect(entry.customFields, <String, String>{});

    // Survives a save / reopen.
    final bytes = await vault.save();
    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.entries.first.apiKey, 'sk-abc123');
  });

  test('API key: "empty == absent" convention', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();

    // Absent by default.
    expect(entry.apiKey, '');
    expect(entry.kdbxEntry.getString(KdbxKey('ApiKey')), isNull);

    // Set then '': the field disappears.
    entry.apiKey = 'sk-abc';
    expect(entry.kdbxEntry.getString(KdbxKey('ApiKey')), isNotNull);
    entry.apiKey = '';
    expect(entry.kdbxEntry.getString(KdbxKey('ApiKey')), isNull);
    expect(entry.apiKey, '');
  });

  test('Deleting a custom field', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;
    final entry = root.createEntry();
    entry.setCustomField('Company', 'Acme');
    expect(entry.customFields, {'Company': 'Acme'});

    entry.removeCustomField('Company');
    expect(entry.customFields, <String, String>{});
  });

  test('"empty == absent" convention: \'\' removes the field', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();

    // Writing '' on an absent field does not create an empty field.
    entry.title = '';
    expect(entry.title, '');
    expect(entry.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNull);

    // A value set then '': the field disappears from the file.
    entry.title = 'GitHub';
    expect(entry.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNotNull);
    entry.title = '';
    expect(entry.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNull);

    // Same for the password, with null as with ''.
    entry.password = 'x';
    entry.password = '';
    expect(entry.password, isNull);
    entry.password = 'y';
    entry.password = null;
    expect(entry.password, isNull);

    // Same for a custom field.
    entry.setCustomField('Company', 'Acme');
    entry.setCustomField('Company', '');
    expect(entry.customFields, <String, String>{});

    // isFavorite = false removes the field instead of writing "false".
    entry.isFavorite = true;
    expect(entry.kdbxEntry.getString(_favorite), isNotNull);
    entry.isFavorite = false;
    expect(entry.kdbxEntry.getString(_favorite), isNull);
    expect(entry.isFavorite, isFalse);

    // On a fresh entry, '' leaves no field either.
    final fresh = vault.rootGroup.createEntry()..title = '';
    expect(fresh.title, '');
    expect(fresh.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNull);
  });

  test('Bank card and identity: all fields are persisted', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();

    entry.cardName = 'Agnes Dupont';
    entry.cardNumber = '4111111111111111';
    entry.cardExpirationDate = '2030-12';
    entry.cardCVV = '123';
    entry.cardBank = 'BNP';
    entry.cardType = 'Visa';
    entry.cardCompany = 'ACME';
    entry.fullName = 'Agnes Dupont';
    entry.firstName = 'Agnes';
    entry.lastName = 'Dupont';
    entry.jobTitle = 'Ingenieure';
    entry.job = 'Dev';
    entry.organization = 'SUSE';
    entry.email = 'a@b.c';
    entry.cellPhone = '+33600000000';
    entry.street = '1 rue de la Paix';
    entry.city = 'Paris';
    entry.state = 'IDF';
    entry.zipCode = '75001';
    entry.country = 'France';
    entry.passportNumber = 'P1234567';
    entry.nationalIdNumber = '123456789';

    final bytes = await vault.save();
    final reloaded = (await VaultFile.open(
      bytes,
      'master password',
    )).entries.single;

    expect(reloaded.cardName, 'Agnes Dupont');
    expect(reloaded.cardNumber, '4111111111111111');
    expect(reloaded.cardExpirationDate, '2030-12');
    expect(reloaded.cardCVV, '123');
    expect(reloaded.cardBank, 'BNP');
    expect(reloaded.cardType, 'Visa');
    expect(reloaded.cardCompany, 'ACME');
    expect(reloaded.fullName, 'Agnes Dupont');
    expect(reloaded.firstName, 'Agnes');
    expect(reloaded.lastName, 'Dupont');
    expect(reloaded.jobTitle, 'Ingenieure');
    expect(reloaded.job, 'Dev');
    expect(reloaded.organization, 'SUSE');
    expect(reloaded.email, 'a@b.c');
    expect(reloaded.cellPhone, '+33600000000');
    expect(reloaded.street, '1 rue de la Paix');
    expect(reloaded.city, 'Paris');
    expect(reloaded.state, 'IDF');
    expect(reloaded.zipCode, '75001');
    expect(reloaded.country, 'France');
    expect(reloaded.passportNumber, 'P1234567');
    expect(reloaded.nationalIdNumber, '123456789');

    // These blocks are "standard" fields of our model: they therefore do not
    // surface in customFields, which only exposes the rest.
    expect(reloaded.customFields, <String, String>{});

    // Not set → getter returns '' ("empty == absent"), no field at all.
    final empty = vault.rootGroup.createEntry();
    expect(empty.cardCVV, '');
    expect(empty.country, '');
    expect(empty.customFields, <String, String>{});
  });

  test('entryType: persisted and read back (entry category)', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    vault.rootGroup.createEntry()
      ..title = 'DB'
      ..entryType = 'database';

    final bytes = await vault.save();
    final reloaded = (await VaultFile.open(
      bytes,
      'master password',
    )).entries.single;
    expect(reloaded.entryType, 'database');

    // Standard field: does not appear in customFields.
    expect(reloaded.customFields, <String, String>{});

    // Not set → '' ("empty == absent" convention).
    final empty = vault.rootGroup.createEntry();
    expect(empty.entryType, '');
  });

  test('resolvedType: persisted type wins, else detection from fields',
      () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );

    // Persisted type: authoritative, even without a distinctive field.
    final server = vault.rootGroup.createEntry()
      ..title = 'srv'
      ..entryType = 'server';
    expect(server.resolvedType, EntryType.server);

    // Persisted type wins over field detection.
    final card = vault.rootGroup.createEntry()
      ..url = 'https://bank.example'
      ..entryType = 'card';
    expect(card.resolvedType, EntryType.card);

    // Absent → detection: card, identity, web, API key, then "other" fallback.
    expect(
      (vault.rootGroup.createEntry()..cardNumber = '4111').resolvedType,
      EntryType.card,
    );
    expect(
      (vault.rootGroup.createEntry()..email = 'a@b.c').resolvedType,
      EntryType.identity,
    );
    expect(
      (vault.rootGroup.createEntry()..url = 'https://x').resolvedType,
      EntryType.web,
    );
    // An entry carrying only an API key (no URL) is an API key, not "other";
    // a web entry keeps its web type despite the API key.
    expect(
      (vault.rootGroup.createEntry()..apiKey = 'sk-123').resolvedType,
      EntryType.apiKey,
    );
    expect(
      (vault.rootGroup.createEntry()
            ..url = 'https://api.example'
            ..apiKey = 'sk-123')
          .resolvedType,
      EntryType.web,
    );
    expect(vault.rootGroup.createEntry().resolvedType, EntryType.other);

    // Unknown stored value → same fallback as a missing field.
    expect(
      (vault.rootGroup.createEntry()..entryType = 'espion').resolvedType,
      EntryType.other,
    );

    // The resolved type survives a save + reopen.
    server.entryType = 'database';
    final bytes = await vault.save();
    final reloaded = await VaultFile.open(bytes, 'master password');
    expect(
      reloaded.entries.firstWhere((e) => e.title == 'srv').resolvedType,
      EntryType.database,
    );
  });

  test('EntryType: "apiKey" is a type in its own right', () async {
    // Stored value = enum name (persistence convention).
    expect(EntryType.apiKey.toStorage(), 'apiKey');
    expect(EntryType.parse('apiKey'), EntryType.apiKey);

    final vault = await VaultFile.create('master password', config: _fastConfig);
    final e = vault.rootGroup.createEntry()
      ..title = 'OpenAI'
      ..entryType = EntryType.apiKey.toStorage();

    // Persisted: survives a save + reopen, and the key is not a custom field.
    final reloaded = await VaultFile.open(await vault.save(), 'master password');
    final out = reloaded.entries.firstWhere((x) => x.title == 'OpenAI');
    expect(out.entryType, 'apiKey');
    expect(out.resolvedType, EntryType.apiKey);
    expect(out.customFields.containsKey('ApiKey'), isFalse);
    expect(e.apiKey, '');
  });

  test('no standard field leaks into customFields (_standardKeys guard)',
      () async {
    // Sets EVERY standard field: if one of them were missing from
    // `_standardKeys`, it would show up in `customFields` and the test would
    // break — fix the list rather than let a standard field leak as custom.
    final vault = await VaultFile.create('master', config: _fastConfig);
    final e = vault.rootGroup.createEntry()
      ..title = 't'
      ..url = 'https://u'
      ..username = 'user'
      ..password = 'pw'
      ..otpAuth = 'otpauth://totp/x?secret=JBSWY3DPEHPK3PXP'
      ..notes = 'n'
      ..tags = 'tag'
      ..entryType = 'web'
      ..cardName = 'cn'
      ..cardNumber = '4111111111111111'
      ..cardExpirationDate = '12/28'
      ..cardCVV = '123'
      ..cardBank = 'bank'
      ..cardType = 'visa'
      ..cardCompany = 'co'
      ..fullName = 'fn ln'
      ..firstName = 'fn'
      ..lastName = 'ln'
      ..jobTitle = 'jt'
      ..job = 'j'
      ..organization = 'org'
      ..email = 'e@x'
      ..cellPhone = '06'
      ..street = 's'
      ..city = 'c'
      ..state = 'st'
      ..zipCode = '75001'
      ..country = 'FR'
      ..passportNumber = 'P123'
      ..nationalIdNumber = 'CNI123'
      ..apiKey = 'sk-123'
      ..passkeyRelyingParty = 'example.com'
      ..passkeyUsername = 'alice@example.com'
      ..passkeyCredentialId = 'Y3JlZC1pZA'
      ..passkeyUserHandle = 'dXNlci1oYW5kbGU'
      ..passkeyPrivateKeyPem = '-----BEGIN PRIVATE KEY-----\nMIIEvQ\n-----END PRIVATE KEY-----';
    expect(e.customFields, isEmpty);
  });

  group('EntryType (enum shared by core/app)', () {
    test('parse: known values', () {
      expect(EntryType.parse('web'), EntryType.web);
      expect(EntryType.parse('card'), EntryType.card);
      expect(EntryType.parse('identity'), EntryType.identity);
      expect(EntryType.parse('bankAccount'), EntryType.bankAccount);
      expect(EntryType.parse('server'), EntryType.server);
      expect(EntryType.parse('database'), EntryType.database);
      expect(EntryType.parse('other'), EntryType.other);
    });

    test('parse: empty → web (default), unknown → other', () {
      expect(EntryType.parse(''), EntryType.web);
      expect(EntryType.parse(null), EntryType.web);
      expect(EntryType.parse('typeInexistant'), EntryType.other);
    });

    test('tryParse: known → value, empty/unknown → null', () {
      expect(EntryType.tryParse('card'), EntryType.card);
      expect(EntryType.tryParse('other'), EntryType.other);
      expect(EntryType.tryParse(''), isNull);
      expect(EntryType.tryParse(null), isNull);
      expect(EntryType.tryParse('typeInexistant'), isNull);
    });

    test('toStorage: the enum name', () {
      expect(EntryType.server.toStorage(), 'server');
      expect(EntryType.bankAccount.toStorage(), 'bankAccount');
    });
  });
}
