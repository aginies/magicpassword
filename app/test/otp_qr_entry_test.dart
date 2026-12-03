import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import 'package:magicpassword/state/otp_entry.dart';

/// Tests of the web-entry draft built from a 2FA QR code
/// (`otpauth://totp/…`), used by the "QR" button of the list.
///
/// Rule: only what the QR code actually contains is filled in — the URL is
/// inferred only when obvious (domain of an e-mail address, or an issuer
/// already shaped like a domain). A guessed host would be a wrong URL.
void main() {
  const secret = 'JBSWY3DPEHPK3PXP';

  group('draftFromOtpAuthUri — usable 2FA QR code', () {
    test('issuer:account → title, username, otpAuth, web type', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/GitHub:alice@github.com?secret=$secret&issuer=GitHub',
      );

      expect(draft, isNotNull);
      expect(draft![EntryField.title], 'GitHub');
      expect(draft[EntryField.username], 'alice@github.com');
      // The account domain is trustworthy information → URL filled in.
      expect(draft[EntryField.url], 'https://github.com');
      expect(draft[EntryField.entryType], EntryType.web.name);
      // The whole URI is kept: it is what the detail screen reads back.
      expect(draft[EntryField.otpAuth], contains('secret=$secret'));
      expect(OtpAuth.parse(draft[EntryField.otpAuth]).issuer, 'GitHub');
      // The password is never part of the QR code.
      expect(draft[EntryField.password], isEmpty);
    });

    test('the issuer= parameter is used when the label has no issuer', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/alice@example.org?secret=$secret&issuer=Example',
      );

      expect(draft![EntryField.title], 'Example');
      expect(draft[EntryField.username], 'alice@example.org');
      expect(draft[EntryField.url], 'https://example.org');
    });

    test('issuer already shaped like a domain → URL', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/github.com:alice?secret=$secret',
      );

      expect(draft![EntryField.title], 'github.com');
      expect(draft[EntryField.url], 'https://github.com');
    });

    test('no identifiable domain: empty URL (no guessing)', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Banque Populaire:bob?secret=$secret',
      );

      expect(draft![EntryField.title], 'Banque Populaire');
      expect(draft[EntryField.username], 'bob');
      expect(draft[EntryField.url], isEmpty);
    });

    test('percent-encoded values are decoded', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Exemple%20Corp:jean%2Bpro@mail.fr?secret=$secret',
      );

      expect(draft![EntryField.title], 'Exemple Corp');
      expect(draft[EntryField.username], 'jean+pro@mail.fr');
      expect(draft[EntryField.url], 'https://mail.fr');
    });

    test('the TOTP parameters stay in the URI (digits, period, algo)', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Acme:bob?secret=$secret&digits=8&period=60'
        '&algorithm=SHA256',
      );

      final otp = OtpAuth.parse(draft![EntryField.otpAuth]);
      expect(otp.digits, 8);
      expect(otp.period, 60);
      expect(otp.algorithm, OtpAlgorithm.sha256);
    });

    test('a domain-shaped issuer wins over the account domain', () {
      // `github.com` describes the service; `corp.com` is only the domain of
      // the login address — the other way round filled in a wrong URL.
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/github.com:alice@corp.com?secret=$secret',
      );

      expect(draft![EntryField.url], 'https://github.com');
      expect(draft[EntryField.username], 'alice@corp.com');
    });

    test('consumer e-mail box: no invented URL', () {
      // `alice@gmail.com` does not say the service is gmail.com.
      for (final raw in [
        'otpauth://totp/Google:alice@gmail.com?secret=$secret',
        'otpauth://totp/Microsoft:alice@outlook.fr?secret=$secret',
        'otpauth://totp/alice@free.fr?secret=$secret',
      ]) {
        final draft = draftFromOtpAuthUri(raw);
        expect(draft![EntryField.url], isEmpty, reason: raw);
      }
    });

    test('corporate e-mail account: domain reused as URL', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Acme:alice@acme-corp.fr?secret=$secret',
      );

      expect(draft![EntryField.url], 'https://acme-corp.fr');
    });
  });

  group('draftFromOtpAuthUri — unusable content', () {
    for (final (label, raw) in [
      ('random QR code', 'https://example.com'),
      ('empty text', ''),
      ('otpauth without secret', 'otpauth://totp/Acme:bob?digits=6'),
      ('invalid Base32 secret', 'otpauth://totp/Acme:bob?secret=***'),
      ('unsupported HOTP', 'otpauth://hotp/Acme:bob?secret=$secret&counter=1'),
      ('mangled URI', 'otpauth://'),
      // A broken `%` used to throw an `ArgumentError` (`Uri.decodeComponent`)
      // that the scan did not catch: a raw error instead of the "invalid QR
      // code" message. The core turns it into a FormatException.
      ('broken percent encoding', 'otpauth://totp/Ac%zzme:bob?secret=$secret'),
      (
        'badly encoded parameter',
        'otpauth://totp/Acme:bob?secret=$secret&issuer=Ac%zz',
      ),
    ]) {
      test('$label → null (no draft)', () {
        expect(draftFromOtpAuthUri(raw), isNull);
      });
    }
  });
}
