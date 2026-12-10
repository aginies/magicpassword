import 'dart:convert';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Browser CSV tests: parsing (RFC 4180), format detection, normalisation,
/// internal de-duplication and export.
///
/// No real password: everything is synthetic.

void main() {
  group('parsePasswordCsv — Chrome', () {
    const chrome = 'name,url,username,password,note\r\n'
        'GitHub,https://github.com,aginies,S3cr3t!,compte perso\r\n'
        'Example,example.com,alice,hunter2,\r\n';

    test('reads the rows and detects the format', () {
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

    test('prepends https:// to a URL without a scheme', () {
      final result = parsePasswordCsv(chrome);
      expect(result.entries[1].url, 'https://example.com');
    });

    test('title falls back to the host (without www.)', () {
      const csv = 'name,url,username,password,note\r\n'
          ',https://www.example.org/login,bob,pw,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries.single.title, 'example.org');
    });

    test('skips passkeys but keeps note-only entries', () {
      const csv = 'name,url,username,password,note\r\n'
          'Passkey,https://example.com,alice,,\r\n'
          'Note seule,https://example.com,alice,,pense-bête\r\n'
          'Ok,https://example.com,alice,pw,\r\n';
      final result = parsePasswordCsv(csv);
      // The passkey (no password, no note, no field) is skipped; the note
      // entry and the one with a password are kept.
      expect(result.entries, hasLength(2));
      expect(result.entries.map((e) => e.title), containsAll(['Note seule', 'Ok']));
      expect(result.skipped, 1);
      expect(result.warnings.join(), contains('1 row(s) without password'));
    });

    test('de-duplicates inside the file', () {
      const csv = 'name,url,username,password,note\r\n'
          'A,https://example.com,alice,pw,\r\n'
          'A bis,https://www.example.com,Alice,pw,\r\n'
          'A autre,https://example.com,alice,pw2,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
      expect(result.warnings.join(), contains('1 duplicate row(s)'));
    });

    test('does not trim the password, trims the rest', () {
      const csv = 'name,url,username,password,note\r\n'
          '  Titre  , https://example.com , alice , pw  ,\r\n';
      final result = parsePasswordCsv(csv);
      final entry = result.entries.single;
      expect(entry.title, 'Titre');
      expect(entry.username, 'alice');
      // Significant spaces: kept as is, not trimmed.
      expect(entry.password, ' pw  ');
    });

    test('accepts a semicolon separator', () {
      const csv = 'name;url;username;password;note\r\n'
          'A;https://example.com;alice;pw;\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.delimiter, ';');
      expect(result.entries.single.password, 'pw');
    });

    test('tolerates the UTF-8 BOM and CR line endings', () {
      const csv = '\uFEFFname,url,username,password,note\r'
          'A,https://example.com,alice,pw,\r';
      expect(parsePasswordCsv(csv).entries.single.title, 'A');
    });

    test('handles quoted fields (comma, quote, newline)',
        () {
      const csv = 'name,url,username,password,note\r\n'
          '"A, Inc.","https://example.com","alice","p""w,\nx","ligne 1\nligne 2"\r\n';
      final entry = parsePasswordCsv(csv).entries.single;
      expect(entry.title, 'A, Inc.');
      expect(entry.password, 'p"w,\nx');
      expect(entry.notes, 'ligne 1\nligne 2');
    });

    test('keeps unknown columns as custom fields', () {
      const csv = 'name,url,username,password,custom1\r\n'
          'A,https://example.com,alice,pw,valeur\r\n';
      final entry = parsePasswordCsv(csv).entries.single;
      expect(entry.customFields, {'custom1': 'valeur'});
    });
  });

  group('parsePasswordCsv — other browsers', () {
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
      // Browser metadata ignored, not turned into fields.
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

    test('android:// URL (Chrome Android export) preserved', () {
      const csv = 'name,url,username,password,note\n'
          'App,android://abc%3D@com.example.app,alice,pw,\n';
      final entry = parsePasswordCsv(csv).entries.single;
      expect(entry.url, startsWith('android://'));
    });
  });

  group('parsePasswordCsv — errors', () {
    test('empty file', () {
      expect(() => parsePasswordCsv('   '), throwsA(isA<CsvFormatException>()));
    });

    test('no password column', () {
      expect(
        () => parsePasswordCsv('name,url,username\nA,https://x,alice\n'),
        throwsA(isA<CsvFormatException>()),
      );
    });

    test('unknown but minimal header → generic format', () {
      const csv = 'site,account,secret\n'
          'A,alice,pw\n';
      // "secret" is not a known alias: explicit refusal rather than a silent
      // import with empty passwords.
      expect(() => parsePasswordCsv(csv), throwsA(isA<CsvFormatException>()));
    });
  });

  group('exportPasswordCsv', () {
    test('faithful round-trip', () {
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
      // Everything is written: no row silently lost, even without a password.
      expect(back.total, 2);
      final a = back.entries.firstWhere((e) => e.title == 'A, Inc.');
      expect(a.password, 'p"w,1');
      expect(a.notes, 'ligne 1\nligne 2');
      // The row without a password is in the file; the parser is what counts
      // it as skipped (nothing to fill in a browser).
      expect(csv, contains('Sans mot de passe'));
      expect(back.skipped, 1);
    });

    test('omits none of the entries it is given', () {
      final entries = [
        for (var i = 0; i < 25; i++)
          ImportedEntry(
            title: 'Entry $i',
            url: 'https://example$i.com',
            username: 'user$i',
            password: i.isEven ? 'pw$i' : '',
          ),
      ];
      final csv = exportPasswordCsv(entries);
      // 1 header + 25 data rows.
      expect(csv.trimRight().split('\n'), hasLength(26));
    });

    test('reports OTP and custom fields in the note', () {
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

    test('neutralises formula injection (DDE) on export, faithful round-trip', () {
      const entry = ImportedEntry(
        title: '=cmd|\'/C calc\'!A0',
        url: 'https://example.com',
        username: '+alice',
        password: '-secret',
        notes: '@malicious',
      );
      final csv = exportPasswordCsv([entry]);
      // Formulas are neutralised with a leading apostrophe
      expect(csv, contains("'=cmd|'/C calc'!A0"));
      expect(csv, contains("'+alice"));
      expect(csv, contains("'-secret"));
      expect(csv, contains("'@malicious"));

      // Re-import: the guard apostrophe is removed, the data is faithful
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

    test('web fallback by default', () {
      expect(detectEntryType(e()), EntryType.web);
    });

    test('android:// → other', () {
      expect(detectEntryType(e(url: 'android://com.example.app')), EntryType.other);
    });

    test('explicit type from the source wins', () {
      expect(detectEntryType(e(url: 'postgres://db', entryType: 'identity')), EntryType.identity);
    });

    test('type: line in the note (MagicPassword export)', () {
      expect(
        detectEntryType(e(notes: 'IBAN: FR76…\ntype: bankAccount')),
        EntryType.bankAccount,
      );
    });

    test('unknown type: line ignored', () {
      expect(detectEntryType(e(notes: 'type: credit card')), EntryType.web);
    });

    test('database schemes', () {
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

    test('card fields in the note', () {
      expect(
        detectEntryType(e(notes: 'cardName: Alice\ncardNumber: 4111 1111 1111 1111')),
        EntryType.card,
      );
    });

    test('identity fields in the note', () {
      expect(
        detectEntryType(e(notes: 'fullName: Alice\ncity: Paris')),
        EntryType.identity,
      );
    });

    test('API key: dedicated field or apiKey: line in the note', () {
      ImportedEntry apiKeyEntry({String url = '', String notes = ''}) =>
          ImportedEntry(
            title: 'T',
            url: url,
            username: '',
            password: 'p',
            notes: notes,
            apiKey: 'sk-123',
          );

      // Without a URL: it is an API key, not an "other" entry.
      expect(detectEntryType(apiKeyEntry()), EntryType.apiKey);
      expect(
        detectEntryType(apiKeyEntry(url: 'https://api.example.com')),
        EntryType.apiKey,
      );
      // `apiKey:` line still in the note (source not extracted).
      expect(detectEntryType(e(notes: 'apiKey: sk-123')), EntryType.apiKey);
      // A server that also carries an API key stays a server.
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
      // A card stays a card.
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

    test('card wins over identity (both present)', () {
      expect(
        detectEntryType(e(notes: 'cardNumber: 4111\nfullName: Alice')),
        EntryType.card,
      );
    });

    test('server: schemes and IP host', () {
      expect(detectEntryType(e(url: 'ssh://deploy@192.168.1.10')), EntryType.server);
      expect(detectEntryType(e(url: 'sftp://backup@198.51.100.20')), EntryType.server);
      expect(detectEntryType(e(url: 'https://10.0.0.5:8443/admin')), EntryType.server);
      expect(detectEntryType(e(url: 'https://192.168.0.100')), EntryType.server);
      expect(detectEntryType(e(url: 'https://[2001:db8::1]')), EntryType.server);
    });

    test('IP host loses to an explicit type: note', () {
      expect(
        detectEntryType(e(url: 'https://10.0.0.5', notes: 'type: web')),
        EntryType.web,
      );
    });
  });

  group('stripTypeNoteLines', () {
    test('removes known type: lines, keeps the others', () {
      expect(
        stripTypeNoteLines('IBAN: FR76…\ntype: bankAccount\ntype: credit card'),
        'IBAN: FR76…\ntype: credit card',
      );
    });

    test('note without a type: line left unchanged', () {
      expect(stripTypeNoteLines('simple note'), 'simple note');
    });
  });

  group('Bitwarden type column', () {
    test('maps login/card/identity/secure_note', () {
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

    test('missing type column → empty entryType', () {
      final result = parsePasswordCsv('name,url,username,password,note\nA,https://a.com,u,p,');
      expect(result.entries[0].entryType, isEmpty);
    });
  });

  group('export → import (type round-trip)', () {
    test('a non-web type survives the round-trip', () {
      for (final type in [EntryType.server, EntryType.database, EntryType.bankAccount, EntryType.card, EntryType.identity]) {
        final csv = exportPasswordCsv([ImportedEntry(
          title: 'T',
          url: 'https://x.com',
          username: 'u',
          password: 'p',
          entryType: type.name,
        )]);
        final reparsed = parsePasswordCsv(csv);
        expect(reparsed.entries.single.entryType, isEmpty, reason: 'no type column in the Chrome format');
        expect(detectEntryType(reparsed.entries.single), type, reason: type.name);
        expect(stripTypeNoteLines(reparsed.entries.single.notes), isEmpty);
      }
    });

    test('a web type produces no type: line', () {
      final csv = exportPasswordCsv(const [
        ImportedEntry(title: 'T', url: 'https://x.com', username: 'u', password: 'p', entryType: 'web'),
      ]);
      expect(csv, isNot(contains('type:')));
    });
  });

  group('API key (dedicated field, travels in the note)', () {
    test('import extracts apiKey: from the note and removes it', () {
      const csv = 'name,url,username,password,note\r\n'
          'OpenAI,https://openai.com,aginies,sk-abc123,"ma note\napiKey: sk-abc123"\r\n';
      final result = parsePasswordCsv(csv);
      final e = result.entries.single;
      expect(e.apiKey, 'sk-abc123');
      expect(e.notes, 'ma note');
    });

    test('an entry with only an API key (no password) is not skipped', () {
      const csv = 'name,url,username,password,note\r\n'
          'freenewsapi,https://freenewsapi.com,,,apiKey: fd851dbe\r\n'
          'passkey,https://example.com,alice,,\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(1));
      expect(result.skipped, 1);
      expect(result.entries.single.apiKey, 'fd851dbe');
      expect(result.entries.single.password, isEmpty);
    });

    test('round-trip: the API key survives export → import', () {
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

    test('two entries, same host/user, distinct API key: no duplicate', () {
      const csv = 'name,url,username,password,note\r\n'
          'A,https://x.com,u,,apiKey: k1\r\n'
          'B,https://x.com,u,,apiKey: k2\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
    });
  });

  group('TOTP (2FA field, travels in the note in the Chrome format)', () {
    test('import extracts otpauth: from the note and removes it', () {
      const uri = 'otpauth://totp/SUSE%3Aaginies?secret=ABC123&issuer=SUSE';
      const csv = 'name,url,username,password,note\r\n'
          'SUSE,https://suse.com,aginies,pw,"ma note\notpauth: $uri"\r\n';
      final result = parsePasswordCsv(csv);
      final e = result.entries.single;
      expect(e.otpAuth, uri);
      expect(e.notes, 'ma note');
    });

    test('an entry with only a TOTP (no password) is not skipped', () {
      const uri = 'otpauth://totp/X?secret=ABC123';
      const csv = 'name,url,username,password,note\r\n'
          'TOTP suse,,,,otpauth: $uri\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(1));
      expect(result.skipped, 0);
      expect(result.entries.single.otpAuth, uri);
    });

    test('round-trip: the TOTP URI survives export → import', () {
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

    test('the dedicated TOTP column (Safari) wins over the note', () {
      const uriCol = 'otpauth://totp/Col?secret=COL1';
      const uriNote = 'otpauth://totp/Note?secret=NOTE1';
      const csv = 'Title,URL,Username,Password,Notes,otpauth\r\n'
          'T,https://y.com,u,p,otpauth: $uriNote,$uriCol\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries.single.otpAuth, uriCol);
    });
  });

  group('passkey (KPEX_PASSKEY_* attributes, travel in the note)', () {
    const pem = '-----BEGIN PRIVATE KEY-----\n'
        'MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSjAgEAAoIBAQC7\n'
        '-----END PRIVATE KEY-----';

    test('import extracts the passkeyXxx: lines (MagicPassword format)',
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
      // Consumed lines do not stay in the note.
      expect(e.notes, 'ma note');
    });

    test('import extracts the KPEX_PASSKEY_* lines (KeePassXC convention)',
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
      // The multiline PEM is captured whole, down to the end marker.
      expect(e.passkeyPrivateKeyPem, pem);
      expect(e.notes, isEmpty);
    });

    test('an entry with only a passkey (no password) is not skipped',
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

    test('round-trip: the attributes survive export → import', () {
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
      // The public identifiers round-trip; the private key does not (see the
      // next test — it is withheld by `core`, not by the caller).
      expect(csv, contains('passkeyRelyingParty: example.com'));
      expect(csv, contains('passkeyUserHandle: dXNlci1oYW5kbGU'));
      final reparsed = parsePasswordCsv(csv);
      final e = reparsed.entries.single;
      expect(e.passkeyRelyingParty, 'example.com');
      expect(e.passkeyUsername, 'alice@example.com');
      expect(e.passkeyCredentialId, 'Y3JlZC1pZA');
      expect(e.passkeyUserHandle, 'dXNlci1oYW5kbGU');
      expect(e.passkeyPrivateKeyPem, isEmpty);
      expect(e.notes, contains('passkey: withheld'));
    });

    test('the private key is never written, in clear or base64', () {
      // La politique vit dans `core` : peu importe ce que l'appelant passe,
      // la clé privée ne sort pas. Le marqueur tient l'invariant « rien ne
      // disparaît en silence ».
      final csv = exportPasswordCsv([ImportedEntry(
        title: 'Example',
        url: 'https://example.com',
        username: 'alice',
        password: '',
        passkeyRelyingParty: 'example.com',
        passkeyPrivateKeyPem: pem,
      )]);
      expect(csv, isNot(contains('BEGIN PRIVATE KEY')));
      expect(csv, isNot(contains(base64Encode(utf8.encode(pem)))));
      expect(csv, isNot(contains('passkeyPrivateKeyPem:')));
      // Ni en base64 ligne par ligne (le PEM est découpé par \n).
      for (final line in const LineSplitter().convert(pem)) {
        expect(csv, isNot(contains(base64Encode(utf8.encode(line)))));
      }
      // La retenue est signalée, et l'entrée n'est pas perdue.
      expect(csv, contains('passkey: withheld'));
      expect(parsePasswordCsv(csv).entries, hasLength(1));
    });

    test('a marker is not read back as key material', () {
      // Le marqueur utilise une clé inconnue du parseur : il survit à
      // l'aller-retour en texte libre, sans jamais redevenir une clé privée.
      final csv = exportPasswordCsv([ImportedEntry(
        title: 'Example',
        url: 'https://example.com',
        username: 'alice',
        password: 'pw',
        passkeyPrivateKeyPem: pem,
      )]);
      final twice = parsePasswordCsv(exportPasswordCsv(parsePasswordCsv(csv).entries));
      expect(twice.entries.single.passkeyPrivateKeyPem, isEmpty);
    });

    test('two passkeys of the same account: no duplicate', () {
      const csv = 'name,url,username,password,note\r\n'
          'A,https://x.com,u,,passkeyCredentialId: cred1\r\n'
          'B,https://x.com,u,,passkeyCredentialId: cred2\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
    });

    test('a passkey and a password of the same account: no duplicate',
        () {
      const csv = 'name,url,username,password,note\r\n'
          'Mdp,https://x.com,u,pw,\r\n'
          'Pk,https://x.com,u,,passkeyCredentialId: cred1\r\n';
      final result = parsePasswordCsv(csv);
      expect(result.entries, hasLength(2));
    });

    test('extractPasskeyFromNotes: note without a passkey left unchanged', () {
      final r = extractPasskeyFromNotes('simple note\ncardNumber: 4111');
      expect(r.hasData, isFalse);
      expect(r.notes, 'simple note\ncardNumber: 4111');
    });

    test('extractPasskeyFromNotes: first line wins, the others are consumed', () {
      final r = extractPasskeyFromNotes(
        'passkeyRelyingParty: a.com\npasskeyRelyingParty: b.com',
      );
      expect(r.relyingParty, 'a.com');
      // Like apiKey:/otpauth:, every recognised line is removed from the note
      // (the first value wins).
      expect(r.notes, isEmpty);
    });
  });

  group('matchKeyOf', () {
    test('ignores www., case, port and path', () {
      expect(
        matchKeyOf(url: 'https://www.Example.com:8443/login', username: ' Alice '),
        matchKeyOf(url: 'example.com', username: 'alice'),
      );
    });

    test('empty key without URL or user', () {
      expect(matchKeyOf(url: '', username: '  '), isEmpty);
    });
  });
}
