import 'dart:convert';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests du CSV des navigateurs : parsing (RFC 4180), détection de format,
/// normalisation, dédoublonnage interne et export.
///
/// Aucun mot de passe réel : tout est synthétique.

void main() {
  group('parsePasswordCsv — Chrome', () {
    const chrome = 'name,url,username,password,note\r\n'
        'GitHub,https://github.com,aginies,S3cr3t!,compte perso\r\n'
        'Example,example.com,alice,hunter2,\r\n';

    test('lit les lignes et détecte le format', () {
      final result = parsePasswordCsv(chrome);
      expect(result.format, PasswordCsvFormat.chrome);
      expect(result.entries, hasLength(2));
      expect(result.skipped, 0);
      final gh = result.entries.first;
      expect(gh.title, 'GitHub');
      expect(gh.url, 'https://github.com');
      expect(gh.username, 'aginies');
      expect(gh.password, 'S3cr3t!');
      expect(gh.notes, 'compte perso');
    });

    test('ajoute https:// à une URL sans schéma', () {
      final result = parsePasswordCsv(chrome);
      expect(result.entries[1].url, 'https://example.com');
    });

    test('repli du titre sur l’hôte (sans www.)', () {
      const csv = 'name,url,username,password,note\r\n'
          ',https://www.example.org/login,bob,pw,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries.single.title, 'example.org');
    });

    test('saute les passkeys mais garde les entrées de notes seules', () {
      const csv = 'name,url,username,password,note\r\n'
          'Passkey,https://example.com,alice,,\r\n'
          'Note seule,https://example.com,alice,,pense-bête\r\n'
          'Ok,https://example.com,alice,pw,\r\n';
      final result = parsePasswordCsv(csv);
      // La passkey (ni mdp, ni note, ni champ) est sautée ; l’entrée de note
      // et celle avec mot de passe sont conservées.
      expect(result.entries, hasLength(2));
      expect(result.entries.map((e) => e.title), containsAll(['Note seule', 'Ok']));
      expect(result.skipped, 1);
      expect(result.warnings.join(), contains('1 row(s) without password'));
    });

    test('dédoublonne à l’intérieur du fichier', () {
      const csv = 'name,url,username,password,note\r\n'
          'A,https://example.com,alice,pw,\r\n'
          'A bis,https://www.example.com,Alice,pw,\r\n'
          'A autre,https://example.com,alice,pw2,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
      expect(result.warnings.join(), contains('1 duplicate row(s)'));
    });

    test('ne trim pas le mot de passe, trime le reste', () {
      const csv = 'name,url,username,password,note\r\n'
          '  Titre  , https://example.com , alice , pw  ,\r\n';
      final result = parsePasswordCsv(csv);
      final entry = result.entries.single;
      expect(entry.title, 'Titre');
      expect(entry.username, 'alice');
      // Espaces significatifs : tels quels, ni en tête ni en fin.
      expect(entry.password, ' pw  ');
    });

    test('accepte un séparateur point-virgule', () {
      const csv = 'name;url;username;password;note\r\n'
          'A;https://example.com;alice;pw;\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.delimiter, ';');
      expect(result.entries.single.password, 'pw');
    });

    test('tolère le BOM UTF-8 et les fins de ligne CR', () {
      const csv = '\uFEFFname,url,username,password,note\r'
          'A,https://example.com,alice,pw,\r';
      expect(parsePasswordCsv(csv).entries.single.title, 'A');
    });

    test('gère les champs entre guillemets (virgule, guillemet, saut de ligne)',
        () {
      const csv = 'name,url,username,password,note\r\n'
          '"A, Inc.","https://example.com","alice","p""w,\nx","ligne 1\nligne 2"\r\n';
      final entry = parsePasswordCsv(csv).entries.single;
      expect(entry.title, 'A, Inc.');
      expect(entry.password, 'p"w,\nx');
      expect(entry.notes, 'ligne 1\nligne 2');
    });

    test('conserve les colonnes inconnues en champs personnalisés', () {
      const csv = 'name,url,username,password,custom1\r\n'
          'A,https://example.com,alice,pw,valeur\r\n';
      final entry = parsePasswordCsv(csv).entries.single;
      expect(entry.customFields, {'custom1': 'valeur'});
    });
  });

  group('parsePasswordCsv — autres navigateurs', () {
    test('Firefox', () {
      const csv = '"url","username","password","httpRealm","formActionOrigin",'
          '"guid","timeCreated","timeLastUsed","timePasswordChanged"\r\n'
          '"https://example.com","alice","pw","",'
          '"https://example.com","{1}","1700000000000","1700000000000",'
          '"1700000000000"\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.format, PasswordCsvFormat.firefox);
      final entry = result.entries.single;
      expect(entry.username, 'alice');
      expect(entry.title, 'example.com');
      // Métadonnées du navigateur ignorées, pas transformées en champs.
      expect(entry.customFields, isEmpty);
    });

    test('Safari', () {
      const csv = 'Title,URL,Username,Password,Notes,OTPAuth\n'
          'Example,https://example.com,alice,pw,note,'
          'otpauth://totp/x?secret=ABC\n';
      final result = parsePasswordCsv(csv);
      expect(result.format, PasswordCsvFormat.safari);
      expect(result.entries.single.otpAuth, startsWith('otpauth://totp/'));
    });

    test('Bitwarden', () {
      const csv = 'folder,favorite,type,name,notes,fields,reprompt,login_uri,'
          'login_username,login_password,login_totp\n'
          ',0,login,Example,,,,https://example.com,alice,pw,\n';
      final result = parsePasswordCsv(csv);
      expect(result.format, PasswordCsvFormat.bitwarden);
      final entry = result.entries.single;
      expect(entry.username, 'alice');
      expect(entry.password, 'pw');
    });

    test('KeePass', () {
      const csv = '"Account","Login Name","Password","Web Site","Comments"\n'
          '"Example","alice","pw","https://example.com","note"\n';
      final result = parsePasswordCsv(csv);
      expect(result.format, PasswordCsvFormat.keepass);
      expect(result.entries.single.title, 'Example');
    });

    test('URL android:// (export Chrome Android) conservée', () {
      const csv = 'name,url,username,password,note\n'
          'App,android://abc%3D@com.example.app,alice,pw,\n';
      final entry = parsePasswordCsv(csv).entries.single;
      expect(entry.url, startsWith('android://'));
    });
  });

  group('parsePasswordCsv — erreurs', () {
    test('fichier vide', () {
      expect(() => parsePasswordCsv('   '), throwsA(isA<CsvFormatException>()));
    });

    test('sans colonne mot de passe', () {
      expect(
        () => parsePasswordCsv('name,url,username\nA,https://x,alice\n'),
        throwsA(isA<CsvFormatException>()),
      );
    });

    test('en-tête inconnu mais minimal → format générique', () {
      const csv = 'site,account,secret\n'
          'A,alice,pw\n';
      // « secret » n'est pas un alias connu : refus explicite plutôt qu'un
      // import muet avec des mots de passe vides.
      expect(() => parsePasswordCsv(csv), throwsA(isA<CsvFormatException>()));
    });
  });

  group('exportPasswordCsv', () {
    test('aller-retour fidèle', () {
      const entries = [
        ImportedEntry(
          title: 'A, Inc.',
          url: 'https://example.com/a',
          username: 'alice',
          password: 'p"w,1',
          notes: 'ligne 1\nligne 2',
        ),
        ImportedEntry(
          title: 'Sans mot de passe',
          url: 'https://example.com',
          username: 'bob',
          password: '',
        ),
      ];
      final csv = exportPasswordCsv(entries);
      expect(csv.split('\n').first, 'name,url,username,password,note');

      final back = parsePasswordCsv(csv);
      // Tout est écrit : aucune ligne perdue en silence, y compris sans mdp.
      expect(back.total, 2);
      final a = back.entries.firstWhere((e) => e.title == 'A, Inc.');
      expect(a.password, 'p"w,1');
      expect(a.notes, 'ligne 1\nligne 2');
      // La ligne sans mot de passe est bien dans le fichier ; c'est le parseur
      // qui la compte comme ignorée (rien à remplir dans un navigateur).
      expect(csv, contains('Sans mot de passe'));
      expect(back.skipped, 1);
    });

    test('n’omet aucune entrée qu’on lui donne', () {
      final entries = [
        for (var i = 0; i < 25; i++)
          ImportedEntry(
            title: 'Entrée $i',
            url: 'https://example$i.com',
            username: 'user$i',
            password: i.isEven ? 'pw$i' : '',
          ),
      ];
      final csv = exportPasswordCsv(entries);
      // 1 en-tête + 25 lignes de données.
      expect(csv.trimRight().split('\n'), hasLength(26));
    });

    test('reporte OTP et champs personnalisés dans la note', () {
      const entry = ImportedEntry(
        title: 'A',
        url: 'https://example.com',
        username: 'alice',
        password: 'pw',
        otpAuth: 'otpauth://totp/x?secret=ABC',
        customFields: {'série': '42'},
      );
      final csv = exportPasswordCsv([entry]);
      expect(csv, contains('otpauth: otpauth://totp/x?secret=ABC'));
      expect(csv, contains('série: 42'));
    });

    test('neutralise l’injection de formules (DDE) à l’export et roundtrip fidèle', () {
      const entry = ImportedEntry(
        title: '=cmd|\'/C calc\'!A0',
        url: 'https://example.com',
        username: '+alice',
        password: '-secret',
        notes: '@malicious',
      );
      final csv = exportPasswordCsv([entry]);
      // Les formules sont neutralisées par une apostrophe
      expect(csv, contains("'=cmd|'/C calc'!A0"));
      expect(csv, contains("'+alice"));
      expect(csv, contains("'-secret"));
      expect(csv, contains("'@malicious"));

      // Ré-import : l'apostrophe de garde est retirée, les données sont fidèles
      final back = parsePasswordCsv(csv);
      expect(back.entries.single.title, '=cmd|\'/C calc\'!A0');
      expect(back.entries.single.username, '+alice');
      expect(back.entries.single.password, '-secret');
      expect(back.entries.single.notes, '@malicious');
    });
  });

  group('detectEntryType', () {
    ImportedEntry e({String url = 'https://example.com', String notes = '', String entryType = ''}) =>
        ImportedEntry(
          title: 'T',
          url: url,
          username: 'u',
          password: 'p',
          notes: notes,
          entryType: entryType,
        );

    test('repli web par défaut', () {
      expect(detectEntryType(e()), EntryType.web);
    });

    test('android:// → other', () {
      expect(detectEntryType(e(url: 'android://com.example.app')), EntryType.other);
    });

    test('type explicite de la source prime', () {
      expect(detectEntryType(e(url: 'postgres://db', entryType: 'identity')), EntryType.identity);
    });

    test('ligne type: dans la note (export MagicPassword)', () {
      expect(
        detectEntryType(e(notes: 'IBAN: FR76…\ntype: bankAccount')),
        EntryType.bankAccount,
      );
    });

    test('ligne type: inconnue ignorée', () {
      expect(detectEntryType(e(notes: 'type: credit card')), EntryType.web);
    });

    test('schémas de bases de données', () {
      for (final url in [
        'postgres://app@db:5432/shop',
        'mysql://admin@db:3306/prod',
        'mariadb://app@db:3306/billing',
        'mongodb://app@cluster/shop',
        'redis://cache:6379',
        'sqlite://var/data.db',
        'mssql://sa@sql:1433/legacy',
        'clickhouse://app@ch:8123/analytics',
      ]) {
        expect(detectEntryType(e(url: url)), EntryType.database, reason: url);
      }
    });

    test('champs carte dans la note', () {
      expect(
        detectEntryType(e(notes: 'cardName: Alice\ncardNumber: 4111 1111 1111 1111')),
        EntryType.card,
      );
    });

    test('champs identité dans la note', () {
      expect(
        detectEntryType(e(notes: 'fullName: Alice\ncity: Paris')),
        EntryType.identity,
      );
    });

    test('clé API : champ dédié ou ligne apiKey: de la note', () {
      ImportedEntry apiKeyEntry({String url = '', String notes = ''}) =>
          ImportedEntry(
            title: 'T',
            url: url,
            username: '',
            password: 'p',
            notes: notes,
            apiKey: 'sk-123',
          );

      // Sans URL : c'est une clé API, pas une entrée « autre ».
      expect(detectEntryType(apiKeyEntry()), EntryType.apiKey);
      expect(
        detectEntryType(apiKeyEntry(url: 'https://api.example.com')),
        EntryType.apiKey,
      );
      // Ligne `apiKey:` encore dans la note (source non extraite).
      expect(detectEntryType(e(notes: 'apiKey: sk-123')), EntryType.apiKey);
      // Un serveur qui porte aussi une clé API reste un serveur.
      expect(
        detectEntryType(
          ImportedEntry(
            title: 'T',
            url: 'ssh://root@host',
            username: 'root',
            password: 'p',
            apiKey: 'sk-123',
          ),
        ),
        EntryType.server,
      );
      // Une carte reste une carte.
      expect(
        detectEntryType(
          ImportedEntry(
            title: 'T',
            url: '',
            username: '',
            password: 'p',
            notes: 'cardNumber: 4111',
            apiKey: 'sk-123',
          ),
        ),
        EntryType.card,
      );
    });

    test('carte prime sur identité (les deux présents)', () {
      expect(
        detectEntryType(e(notes: 'cardNumber: 4111\nfullName: Alice')),
        EntryType.card,
      );
    });

    test('serveur : schémas et hôte IP', () {
      expect(detectEntryType(e(url: 'ssh://deploy@192.168.1.10')), EntryType.server);
      expect(detectEntryType(e(url: 'sftp://backup@198.51.100.20')), EntryType.server);
      expect(detectEntryType(e(url: 'https://10.0.0.5:8443/admin')), EntryType.server);
      expect(detectEntryType(e(url: 'https://192.168.0.100')), EntryType.server);
      expect(detectEntryType(e(url: 'https://[2001:db8::1]')), EntryType.server);
    });

    test('hôte IP perd face à la note type: explicite', () {
      expect(
        detectEntryType(e(url: 'https://10.0.0.5', notes: 'type: web')),
        EntryType.web,
      );
    });
  });

  group('stripTypeNoteLines', () {
    test('retire les lignes type: connues, conserve les autres', () {
      expect(
        stripTypeNoteLines('IBAN: FR76…\ntype: bankAccount\ntype: credit card'),
        'IBAN: FR76…\ntype: credit card',
      );
    });

    test('note sans ligne type: inchangée', () {
      expect(stripTypeNoteLines('simple note'), 'simple note');
    });
  });

  group('colonne type Bitwarden', () {
    test('mappe login/card/identity/secure_note', () {
      final csv = 'folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n'
          'C,false,card,Visa,,{},{},,alice,4111,\n'
          'I,false,identity,Identité,,{},{},,bob,pw,\n'
          'L,false,login,Site,,{},{},https://example.com,alice,pw,\n'
          'N,false,secure_note,Note,,{},{},,carol,pw,';
      final result = parsePasswordCsv(csv, formatHint: PasswordCsvFormat.bitwarden);
      expect(result.entries[0].entryType, EntryType.card.name);
      expect(result.entries[1].entryType, EntryType.identity.name);
      expect(result.entries[2].entryType, EntryType.web.name);
      expect(result.entries[3].entryType, EntryType.other.name);
      expect(detectEntryType(result.entries[0]), EntryType.card);
    });

    test('colonne type absente → entryType vide', () {
      final result = parsePasswordCsv('name,url,username,password,note\nA,https://a.com,u,p,');
      expect(result.entries[0].entryType, isEmpty);
    });
  });

  group('export → import (aller-retour du type)', () {
    test('un type non web survit au round-trip', () {
      for (final type in [EntryType.server, EntryType.database, EntryType.bankAccount, EntryType.card, EntryType.identity]) {
        final csv = exportPasswordCsv([ImportedEntry(
          title: 'T',
          url: 'https://x.com',
          username: 'u',
          password: 'p',
          entryType: type.name,
        )]);
        final reparsed = parsePasswordCsv(csv);
        expect(reparsed.entries.single.entryType, isEmpty, reason: 'pas de colonne type dans le format Chrome');
        expect(detectEntryType(reparsed.entries.single), type, reason: type.name);
        expect(stripTypeNoteLines(reparsed.entries.single.notes), isEmpty);
      }
    });

    test('un type web ne produit pas de ligne type:', () {
      final csv = exportPasswordCsv(const [
        ImportedEntry(title: 'T', url: 'https://x.com', username: 'u', password: 'p', entryType: 'web'),
      ]);
      expect(csv, isNot(contains('type:')));
    });
  });

  group('clé API (champ dédié, voyage dans la note)', () {
    test('l’import extrait apiKey: de la note et la retire', () {
      const csv = 'name,url,username,password,note\r\n'
          'OpenAI,https://openai.com,aginies,sk-abc123,"ma note\napiKey: sk-abc123"\r\n';
      final result = parsePasswordCsv(csv);
      final e = result.entries.single;
      expect(e.apiKey, 'sk-abc123');
      expect(e.notes, 'ma note');
    });

    test('une entrée qui n’a qu’une clé API (pas de mdp) n’est pas sautée', () {
      const csv = 'name,url,username,password,note\r\n'
          'freenewsapi,https://freenewsapi.com,,,apiKey: fd851dbe\r\n'
          'passkey,https://example.com,alice,,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(1));
      expect(result.skipped, 1);
      expect(result.entries.single.apiKey, 'fd851dbe');
      expect(result.entries.single.password, isEmpty);
    });

    test('aller-retour : la clé API survit à export → import', () {
      final csv = exportPasswordCsv([
        ImportedEntry(
          title: 'Gemini',
          url: 'https://ai.google.dev',
          username: '',
          password: '',
          apiKey: 'AIzaSy-test',
        ),
      ]);
      expect(csv, contains('apiKey: AIzaSy-test'));
      final reparsed = parsePasswordCsv(csv);
      final e = reparsed.entries.single;
      expect(e.apiKey, 'AIzaSy-test');
      expect(e.notes, isEmpty);
    });

    test('deux entrées même hôte/utilisateur, clé API distincte : pas de doublon', () {
      const csv = 'name,url,username,password,note\r\n'
          'A,https://x.com,u,,apiKey: k1\r\n'
          'B,https://x.com,u,,apiKey: k2\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
    });
  });

  group('TOTP (champ 2FA, voyage dans la note au format Chrome)', () {
    test('l’import extrait otpauth: de la note et la retire', () {
      const uri = 'otpauth://totp/SUSE%3Aaginies?secret=ABC123&issuer=SUSE';
      const csv = 'name,url,username,password,note\r\n'
          'SUSE,https://suse.com,aginies,pw,"ma note\notpauth: $uri"\r\n';
      final result = parsePasswordCsv(csv);
      final e = result.entries.single;
      expect(e.otpAuth, uri);
      expect(e.notes, 'ma note');
    });

    test('une entrée qui n’a qu’un TOTP (pas de mdp) n’est pas sautée', () {
      const uri = 'otpauth://totp/X?secret=ABC123';
      const csv = 'name,url,username,password,note\r\n'
          'TOTP suse,,,,otpauth: $uri\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(1));
      expect(result.skipped, 0);
      expect(result.entries.single.otpAuth, uri);
    });

    test('aller-retour : l’URI TOTP survit à export → import', () {
      const uri = 'otpauth://totp/Y?secret=DEF456';
      final csv = exportPasswordCsv([
        ImportedEntry(
          title: 'T',
          url: 'https://y.com',
          username: 'u',
          password: 'p',
          otpAuth: uri,
        ),
      ]);
      expect(csv, contains('otpauth: $uri'));
      final reparsed = parsePasswordCsv(csv);
      expect(reparsed.entries.single.otpAuth, uri);
    });

    test('la colonne TOTP dédiée (Safari) reste prioritaire sur la note', () {
      const uriCol = 'otpauth://totp/Col?secret=COL1';
      const uriNote = 'otpauth://totp/Note?secret=NOTE1';
      const csv = 'Title,URL,Username,Password,Notes,otpauth\r\n'
          'T,https://y.com,u,p,otpauth: $uriNote,$uriCol\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries.single.otpAuth, uriCol);
    });
  });

  group('passkey (attributs KPEX_PASSKEY_*, voyagent dans la note)', () {
    const pem = '-----BEGIN PRIVATE KEY-----\n'
        'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
        '-----END PRIVATE KEY-----';

    test('l’import extrait les lignes passkeyXxx: (format MagicPassword)',
        () {
      final csv = 'name,url,username,password,note\r\n'
          'Example,https://example.com,alice,,"ma note\n'
          'passkeyRelyingParty: example.com\n'
          'passkeyUsername: alice@example.com\n'
          'passkeyCredentialId: Y3JlZC1pZA\n'
          'passkeyUserHandle: dXNlci1oYW5kbGU\n'
          'passkeyPrivateKeyPem: ${base64Encode(utf8.encode(pem))}"\r\n';
      final result = parsePasswordCsv(csv);
      final e = result.entries.single;
      expect(e.passkeyRelyingParty, 'example.com');
      expect(e.passkeyUsername, 'alice@example.com');
      expect(e.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e.passkeyUserHandle, 'dXNlci1oYW5kbGU');
      expect(e.passkeyPrivateKeyPem, pem);
      // Les lignes consommées ne restent pas dans la note.
      expect(e.notes, 'ma note');
    });

    test('l’import extrait les lignes KPEX_PASSKEY_* (convention KeePassXC)',
        () {
      const csv = 'name,url,username,password,note\r\n'
          'Example,https://example.com,alice,,"KPEX_PASSKEY_RELYING_PARTY: example.com\n'
          'KPEX_PASSKEY_USERNAME: alice@example.com\n'
          'KPEX_PASSKEY_CREDENTIAL_ID: Y3JlZC1pZA\n'
          'KPEX_PASSKEY_USER_HANDLE: dXNlci1oYW5kbGU\n'
          'KPEX_PASSKEY_PRIVATE_KEY_PEM: -----BEGIN PRIVATE KEY-----\n'
          'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
          '-----END PRIVATE KEY-----"\r\n';
      final result = parsePasswordCsv(csv);
      final e = result.entries.single;
      expect(e.passkeyRelyingParty, 'example.com');
      expect(e.passkeyUsername, 'alice@example.com');
      expect(e.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e.passkeyUserHandle, 'dXNlci1oYW5kbGU');
      // Le PEM multiligne est capturé entier, jusqu'à la ligne de fin.
      expect(e.passkeyPrivateKeyPem, pem);
      expect(e.notes, isEmpty);
    });

    test('une entrée qui n’a qu’un passkey (pas de mdp) n’est pas sautée',
        () {
      const csv = 'name,url,username,password,note\r\n'
          'Example,https://example.com,alice,,passkeyCredentialId: Y3JlZC1pZA\r\n'
          'Vide,https://vide.com,bob,,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(1));
      expect(result.entries.single.title, 'Example');
      expect(result.entries.single.hasPasskeyData, isTrue);
      expect(result.skipped, 1);
    });

    test('aller-retour : les attributs survivent à export → import', () {
      final csv = exportPasswordCsv([ImportedEntry(
        title: 'Example',
        url: 'https://example.com',
        username: 'alice',
        password: '',
        passkeyRelyingParty: 'example.com',
        passkeyUsername: 'alice@example.com',
        passkeyCredentialId: 'Y3JlZC1pZA',
        passkeyUserHandle: 'dXNlci1oYW5kbGU',
        passkeyPrivateKeyPem: pem,
      )]);
      // La clé privée PEM (multiligne) est encodée en base64 sur une ligne.
      expect(csv, contains('passkeyPrivateKeyPem: '
          '${base64Encode(utf8.encode(pem))}'));
      final reparsed = parsePasswordCsv(csv);
      final e = reparsed.entries.single;
      expect(e.passkeyRelyingParty, 'example.com');
      expect(e.passkeyUsername, 'alice@example.com');
      expect(e.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e.passkeyUserHandle, 'dXNlci1oYW5kbGU');
      expect(e.passkeyPrivateKeyPem, pem);
      expect(e.notes, isEmpty);
    });

    test('deux passkeys du même compte : pas de doublon', () {
      const csv = 'name,url,username,password,note\r\n'
          'A,https://x.com,u,,passkeyCredentialId: cred1\r\n'
          'B,https://x.com,u,,passkeyCredentialId: cred2\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
    });

    test('un passkey et un mot de passe du même compte : pas de doublon',
        () {
      const csv = 'name,url,username,password,note\r\n'
          'Mdp,https://x.com,u,pw,\r\n'
          'Pk,https://x.com,u,,passkeyCredentialId: cred1\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
    });

    test('extractPasskeyFromNotes : note sans passkey inchangée', () {
      final r = extractPasskeyFromNotes('simple note\ncardNumber: 4111');
      expect(r.hasData, isFalse);
      expect(r.notes, 'simple note\ncardNumber: 4111');
    });

    test('extractPasskeyFromNotes : la première ligne gagne, les autres sont consommées', () {
      final r = extractPasskeyFromNotes(
        'passkeyRelyingParty: a.com\npasskeyRelyingParty: b.com',
      );
      expect(r.relyingParty, 'a.com');
      // Comme pour apiKey:/otpauth:, toutes les lignes reconnues sont
      // retirées de la note (la première valeur gagne).
      expect(r.notes, isEmpty);
    });
  });

  group('matchKeyOf', () {
    test('ignore www., la casse, le port et le chemin', () {
      expect(
        matchKeyOf(url: 'https://www.Example.com:8443/login', username: ' Alice '),
        matchKeyOf(url: 'example.com', username: 'alice'),
      );
    });

    test('clé vide sans URL ni utilisateur', () {
      expect(matchKeyOf(url: '', username: '  '), isEmpty);
    });
  });
}
