import 'package:kdbx/kdbx.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests du modèle typé Entry/Group et du CRUD.
///
/// KDF allégé (16 MiB, 2 itérations) pour des tests rapides : la logique
/// est identique à celle du KDF par défaut.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Clé du flag favori, telle que la pose [Entry.isFavorite].
final _favorite = KdbxKey('Favorite');

void main() {
  test('CRUD : création entrée + groupe, champs standard', () async {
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
    entry.notes = 'mon compte';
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

    // Lecture
    expect(entry.title, 'GitHub');
    expect(entry.url, 'https://github.com');
    expect(entry.username, 'aginies');
    expect(entry.password, 's3cr3t!');
    expect(entry.notes, 'mon compte');
    expect(entry.tags, 'dev,work');
    expect(entry.otpAuth, 'otpauth://github.com:aginies');
    expect(entry.cardNumber, '4111111111111111');
    expect(entry.email, 'a@b.c');
    expect(entry.customFields, {'Company': 'Acme'});
    expect(entry.isFavorite, true);
  });

  test('CRUD : mise à jour + suppression d\'entrée', () async {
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
    // L'entrée quitte la liste principale mais reste dans la corbeille.
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin, isNotNull);
    expect(vault.recycleBin!.entries, [entry]);
    expect(vault.recycleBin!.entries.first.title, 'GitLab');
  });

  test('CRUD : supprimer un groupe le déplace avec son contenu', () async {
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
    // Le groupe et son contenu sont dans la corbeille.
    final trash = vault.recycleBin!;
    expect(trash.subgroups.map((g) => g.name), ['Dev']);
    expect(trash.subgroups.first.entries.map((e) => e.title), ['GitHub']);
  });

  test('Corbeille : une entrée supprimée survit à save + reopen', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final kept = root.createEntry();
    kept.title = 'Conservée';
    final deleted = root.createEntry();
    deleted.title = 'Supprimée';
    deleted.password = 'p@ss';

    root.removeEntry(deleted);
    final bytes = await vault.save();

    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.entries.map((e) => e.title), ['Conservée']);
    // La corbeille est persistée par le format KDBX4 (groupe + uuid en meta).
    final trash = vault2.recycleBin!;
    expect(trash.entries.map((e) => e.title), ['Supprimée']);
    expect(trash.entries.first.password, 'p@ss');
    // Elle n'apparaît ni dans les groupes, ni dans la recherche.
    expect(vault2.groups.map((g) => g.name), isNot(contains(trash.name)));
    expect(vault2.search('Supprimée'), <Entry>[]);
    expect(vault2.search('Conservée').length, 1);
  });

  test('Corbeille : créée à la demande, puis réutilisée', () async {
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
    // Une seule corbeille, référencée par la meta du fichier.
    expect(vault.file.body.meta.recycleBinEnabled.get(), true);
    expect(vault.file.body.meta.recycleBinUUID.get(), trash.kdbxGroup.uuid);
  });

  test('Suppression définitive : opt-in explicite, sans corbeille', () async {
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
    group.createEntry().title = 'Dans Dev';
    root.removeGroupPermanently(group);
    expect(vault.groups, <Group>[]);
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin, isNull);
  });

  test('Suppression : l\'objet doit appartenir au groupe', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final root = vault.rootGroup;

    final dev = root.createGroup('Dev');
    final ops = root.createGroup('Ops');
    final entry = dev.createEntry()..title = 'GitHub';

    // Ni l'entrée, ni le groupe ne sont dans `ops` → ArgumentError, rien supprimé.
    expect(() => ops.removeEntry(entry), throwsArgumentError);
    expect(() => ops.removeEntryPermanently(entry), throwsArgumentError);
    expect(() => ops.removeGroup(dev), throwsArgumentError);
    expect(() => ops.removeGroupPermanently(dev), throwsArgumentError);
    expect(vault.entries.map((e) => e.title), ['GitHub']);
    expect(vault.groups.map((g) => g.name), ['Dev', 'Ops']);
    expect(vault.recycleBin, isNull);

    // Le groupe parent, lui, peut supprimer (y compris dans un sous-groupe).
    root.removeEntry(entry);
    expect(vault.entries, <Entry>[]);
    expect(vault.recycleBin!.entries.length, 1);
  });

  test(
    'Idempotence : poser la même valeur ne marque pas comme modifié',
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

      entry2.title = 'GitHub'; // même valeur
      expect(entry2.kdbxEntry.isDirty, false);

      entry2.title = 'GitLab'; // valeur différente
      expect(entry2.kdbxEntry.isDirty, true);
    },
  );

  test(
    'Persistance : les champs typés sont sauvegardés et rechargés',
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
    'Le mot de passe est stocké en ProtectedValue (chiffré au repos)',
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

  test('Le secret TOTP est stocké en ProtectedValue (comme le mot de passe)',
      () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();
    entry.otpAuth = 'otpauth://totp/Acme:alice?secret=JBSWY3DPEHPK3PXP';

    // La graine TOTP produit les codes du second facteur : c'est un secret.
    final raw = entry.kdbxEntry.getString(KdbxKeyCommon.OTP);
    expect(raw, isA<ProtectedValue>());
    expect(raw!.getText(), startsWith('otpauth://totp/Acme:alice'));

    // Survit à une sauvegarde / réouverture, et reste lisible par l'app (le
    // détail analyse toujours cette chaîne en clair).
    final vault2 = await VaultFile.open(await vault.save(), 'master password');
    final out = vault2.entries.single;
    expect(out.otpAuth, startsWith('otpauth://totp/Acme:alice'));
  });

  test('Clé API : aller-retour et stockage en ProtectedValue', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();
    entry.title = 'OpenAI';
    entry.apiKey = 'sk-abc123';

    // Stocké chiffré au repos, comme le mot de passe.
    final raw = entry.kdbxEntry.getString(KdbxKey('ApiKey'));
    expect(raw, isA<ProtectedValue>());
    expect(raw!.getText(), 'sk-abc123');

    // Ne fuit pas dans les champs personnalisés.
    expect(entry.customFields, <String, String>{});

    // Survit à une sauvegarde / réouverture.
    final bytes = await vault.save();
    final vault2 = await VaultFile.open(bytes, 'master password');
    expect(vault2.entries.first.apiKey, 'sk-abc123');
  });

  test('Clé API : convention « vide == absent »', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();

    // Absente par défaut.
    expect(entry.apiKey, '');
    expect(entry.kdbxEntry.getString(KdbxKey('ApiKey')), isNull);

    // Posée puis '' : le champ disparaît.
    entry.apiKey = 'sk-abc';
    expect(entry.kdbxEntry.getString(KdbxKey('ApiKey')), isNotNull);
    entry.apiKey = '';
    expect(entry.kdbxEntry.getString(KdbxKey('ApiKey')), isNull);
    expect(entry.apiKey, '');
  });

  test('Suppression d\'un champ personnalisé', () async {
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

  test('Convention « vide == absent » : \'\' supprime le champ', () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );
    final entry = vault.rootGroup.createEntry();

    // Écrire '' sur un champ absent ne crée pas de champ vide.
    entry.title = '';
    expect(entry.title, '');
    expect(entry.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNull);

    // Une valeur posée puis '' : le champ disparaît du fichier.
    entry.title = 'GitHub';
    expect(entry.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNotNull);
    entry.title = '';
    expect(entry.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNull);

    // Idem pour le mot de passe, avec null comme avec ''.
    entry.password = 'x';
    entry.password = '';
    expect(entry.password, isNull);
    entry.password = 'y';
    entry.password = null;
    expect(entry.password, isNull);

    // Idem pour un champ personnalisé.
    entry.setCustomField('Company', 'Acme');
    entry.setCustomField('Company', '');
    expect(entry.customFields, <String, String>{});

    // isFavorite = false retire le champ au lieu d'écrire « false ».
    entry.isFavorite = true;
    expect(entry.kdbxEntry.getString(_favorite), isNotNull);
    entry.isFavorite = false;
    expect(entry.kdbxEntry.getString(_favorite), isNull);
    expect(entry.isFavorite, isFalse);

    // Sur une entrée neuve, '' ne laisse aucun champ non plus.
    final fresh = vault.rootGroup.createEntry()..title = '';
    expect(fresh.title, '');
    expect(fresh.kdbxEntry.getString(KdbxKeyCommon.TITLE), isNull);
  });

  test('Carte bancaire et identité : tous les champs sont persistés', () async {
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

    // Ces blocs sont des champs « standard » de notre modèle : ils ne
    // remontent donc pas dans customFields, qui n'expose que le reste.
    expect(reloaded.customFields, <String, String>{});

    // Non posés → getter à '' (convention « vide == absent »), aucun champ.
    final empty = vault.rootGroup.createEntry();
    expect(empty.cardCVV, '');
    expect(empty.country, '');
    expect(empty.customFields, <String, String>{});
  });

  test('entryType : persisté et relu (catégorie d’entrée)', () async {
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

    // Champ standard : n'apparaît pas dans customFields.
    expect(reloaded.customFields, <String, String>{});

    // Non posé → '' (convention « vide == absent »).
    final empty = vault.rootGroup.createEntry();
    expect(empty.entryType, '');
  });

  test('resolvedType : type persisté prioritaire, sinon détection par champs',
      () async {
    final vault = await VaultFile.create(
      'master password',
      config: _fastConfig,
    );

    // Type persisté : fait foi, même sans champ distinctif.
    final server = vault.rootGroup.createEntry()
      ..title = 'srv'
      ..entryType = 'server';
    expect(server.resolvedType, EntryType.server);

    // Type persisté prioritaire sur la détection par champs.
    final card = vault.rootGroup.createEntry()
      ..url = 'https://bank.example'
      ..entryType = 'card';
    expect(card.resolvedType, EntryType.card);

    // Absent → détection : carte, identité, web, clé API, puis repli « autre ».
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
    // Une entrée qui ne porte qu'une clé API (pas d'URL) est une clé API, pas
    // « autre » ; une entrée web garde son type web malgré la clé API.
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

    // Valeur stockée inconnue → même repli que l'absence de champ.
    expect(
      (vault.rootGroup.createEntry()..entryType = 'espion').resolvedType,
      EntryType.other,
    );

    // Le type résolu survit à un save + reopen.
    server.entryType = 'database';
    final bytes = await vault.save();
    final reloaded = await VaultFile.open(bytes, 'master password');
    expect(
      reloaded.entries.firstWhere((e) => e.title == 'srv').resolvedType,
      EntryType.database,
    );
  });

  test('EntryType : « apiKey » est un type de plein droit', () async {
    // Valeur stockée = nom de l'enum (convention de persistance).
    expect(EntryType.apiKey.toStorage(), 'apiKey');
    expect(EntryType.parse('apiKey'), EntryType.apiKey);

    final vault = await VaultFile.create('master password', config: _fastConfig);
    final e = vault.rootGroup.createEntry()
      ..title = 'OpenAI'
      ..entryType = EntryType.apiKey.toStorage();

    // Persisté : survit à un save + reopen, et la clé n'est pas un champ perso.
    final reloaded = await VaultFile.open(await vault.save(), 'master password');
    final out = reloaded.entries.firstWhere((x) => x.title == 'OpenAI');
    expect(out.entryType, 'apiKey');
    expect(out.resolvedType, EntryType.apiKey);
    expect(out.customFields.containsKey('ApiKey'), isFalse);
    expect(e.apiKey, '');
  });

  test('aucun champ standard ne fuit dans customFields (garde-fou _standardKeys)',
      () async {
    // Pose TOUS les champs standard : si l'un d'eux manquait de `_standardKeys`,
    // il apparaîtrait dans `customFields` et le test casserait — on corrige alors
    // la liste plutôt que de laisser un champ standard fuiter en champ perso.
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

  group('EntryType (enum partagé cœur/app)', () {
    test('parse : valeurs connues', () {
      expect(EntryType.parse('web'), EntryType.web);
      expect(EntryType.parse('card'), EntryType.card);
      expect(EntryType.parse('identity'), EntryType.identity);
      expect(EntryType.parse('bankAccount'), EntryType.bankAccount);
      expect(EntryType.parse('server'), EntryType.server);
      expect(EntryType.parse('database'), EntryType.database);
      expect(EntryType.parse('other'), EntryType.other);
    });

    test('parse : vide → web (défaut), inconnu → other', () {
      expect(EntryType.parse(''), EntryType.web);
      expect(EntryType.parse(null), EntryType.web);
      expect(EntryType.parse('typeInexistant'), EntryType.other);
    });

    test('tryParse : connue → valeur, vide/inconnue → null', () {
      expect(EntryType.tryParse('card'), EntryType.card);
      expect(EntryType.tryParse('other'), EntryType.other);
      expect(EntryType.tryParse(''), isNull);
      expect(EntryType.tryParse(null), isNull);
      expect(EntryType.tryParse('typeInexistant'), isNull);
    });

    test('toStorage : le name de l’enum', () {
      expect(EntryType.server.toStorage(), 'server');
      expect(EntryType.bankAccount.toStorage(), 'bankAccount');
    });
  });
}
