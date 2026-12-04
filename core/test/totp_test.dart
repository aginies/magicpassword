import 'dart:convert';
import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

void main() {
  group('Base32 (RFC 4648)', () {
    test('reference vectors', () {
      expect(utf8.decode(base32Decode('MZXW6YTB')), 'fooba');
      expect(utf8.decode(base32Decode('MZXW6YTBOI======')), 'foobar');
      expect(base32Encode(utf8.encode('fooba')), 'MZXW6YTB');
      expect(base32Encode(utf8.encode('foobar')), 'MZXW6YTBOI======');
    });

    test('leniency: case, spaces, padding', () {
      const s = 'MZXW6YTBOI======';
      expect(utf8.decode(base32Decode(s.toLowerCase())), 'foobar');
      expect(utf8.decode(base32Decode('mzxw 6ytb oi==')), 'foobar');
      expect(utf8.decode(base32Decode('MZXW6YTBOI')), 'foobar'); // no padding
    });

    test('round-trip (various lengths)', () {
      for (final n in [0, 1, 2, 3, 4, 5, 6, 31, 32, 37]) {
        final rnd = Uint8List.fromList(
          List.generate(n, (i) => (i * 37 + n) % 256),
        );
        expect(base32Decode(base32Encode(rnd)), rnd, reason: 'n=$n');
      }
    });

    test('invalid character → FormatException', () {
      expect(() => base32Decode('!!!'), throwsFormatException);
    });
  });

  group('TOTP (RFC 6238)', () {
    // RFC 6238 (Appendix A/B) uses a **different seed per algorithm**, all
    // built from the ASCII repetition of "1234567890":
    //   SHA1 → 20 bytes, SHA256 → 32 bytes, SHA512 → 64 bytes.
    final sha1Secret = utf8.encode('1234567890' * 2); // 20
    final sha256Secret = utf8.encode('1234567890' * 3 + '12'); // 32
    final sha512Secret = utf8.encode('1234567890' * 6 + '1234'); // 64

    test('RFC 6238 vectors (8 digits, SHA1/256/512)', () {
      // (counter, SHA1, SHA256, SHA512)
      final vectors = <(int, String, String, String)>[
        (1, '94287082', '46119246', '90693936'),
        (37037036, '07081804', '68084774', '25091201'),
        (37037037, '14050471', '67062674', '99943326'),
        (41152263, '89005924', '91819424', '93441116'),
        (66666666, '69279037', '90698825', '38618901'),
        (666666666, '65353130', '77737706', '47863826'),
      ];
      for (final (counter, sha1, sha256, sha512) in vectors) {
        expect(
          totpCode(
            sha1Secret,
            counter,
            digits: 8,
            algorithm: OtpAlgorithm.sha1,
          ),
          sha1,
          reason: 'SHA1 counter=$counter',
        );
        expect(
          totpCode(
            sha256Secret,
            counter,
            digits: 8,
            algorithm: OtpAlgorithm.sha256,
          ),
          sha256,
          reason: 'SHA256 counter=$counter',
        );
        expect(
          totpCode(
            sha512Secret,
            counter,
            digits: 8,
            algorithm: OtpAlgorithm.sha512,
          ),
          sha512,
          reason: 'SHA512 counter=$counter',
        );
      }
    });

    test('6 digits = last 6 of the 8-digit vector', () {
      // counter=1, SHA1: 94287082 (8) → 287082 (6).
      expect(
        totpCode(sha1Secret, 1, digits: 6, algorithm: OtpAlgorithm.sha1),
        '287082',
      );
    });
  });

  group('OtpAuth.parse', () {
    test('fields + code consistent with totpCode', () {
      const secret = 'JBSWY3DPEHPK3PXP';
      const uri =
          'otpauth://totp/Example:alice?secret=$secret&digits=6&period=30&algorithm=SHA1';
      final otp = OtpAuth.parse(uri);
      expect(otp.issuer, 'Example');
      expect(otp.accountName, 'alice');
      expect(otp.digits, 6);
      expect(otp.period, 30);
      expect(otp.algorithm, OtpAlgorithm.sha1);
      expect(otp.secret, base32Decode(secret));

      final now = DateTime.fromMillisecondsSinceEpoch(59 * 1000);
      expect(otp.counterAt(now), 1);
      expect(
        otp.codeAt(now),
        totpCode(otp.secret, 1, digits: 6, algorithm: OtpAlgorithm.sha1),
      );
      expect(otp.codeAt(now), hasLength(6));

      final rem = otp.remainingSecondsAt(now);
      expect(rem, greaterThanOrEqualTo(1));
      expect(rem, lessThanOrEqualTo(30));
    });

    test('absolute value: 6-digit code from the RFC secret', () {
      final b32 = base32Encode(utf8.encode('12345678901234567890'));
      final otp = OtpAuth.parse(
        'otpauth://totp/X?secret=$b32&digits=6&period=30',
      );
      // counter=1 (t=59 s): SHA1 8-digit vector = 94287082 → 287082.
      final now = DateTime.fromMillisecondsSinceEpoch(59 * 1000);
      expect(otp.codeAt(now), '287082');
    });

    test('defaults: SHA1, 6 digits, 30-second period', () {
      final otp = OtpAuth.parse(
        'otpauth://totp/compte?secret=JBSWY3DPEHPK3PXP',
      );
      expect(otp.digits, 6);
      expect(otp.period, 30);
      expect(otp.algorithm, OtpAlgorithm.sha1);
      expect(otp.issuer, '');
      expect(otp.accountName, 'compte');
    });

    test('issuer through the issuer= parameter', () {
      final otp = OtpAuth.parse(
        'otpauth://totp/alice?secret=JBSWY3DPEHPK3PXP&issuer=Banque',
      );
      expect(otp.issuer, 'Banque');
      expect(otp.accountName, 'alice');
    });

    test('invalid URIs → FormatException', () {
      expect(() => OtpAuth.parse('pas-une-uri'), throwsFormatException);
      expect(
        () => OtpAuth.parse('otpauth://hotp/X?secret=JBSWY3DPEHPK3PXP'),
        throwsFormatException,
      );
      expect(() => OtpAuth.parse('otpauth://totp/X'), throwsFormatException);
      expect(
        () => OtpAuth.parse('otpauth://totp/X?secret=!!!'),
        throwsFormatException,
      );
    });

    test('broken percent-encoding → FormatException (never ArgumentError)', () {
      // `Uri.decodeComponent` throws ArgumentError on a malformed `%` or a
      // truncated UTF-8: the public contract of `parse` is FormatException,
      // otherwise the QR scan, the form validator and the detail screen leak an
      // error they cannot present.
      for (final uri in <String>[
        'otpauth://totp/Acme%zz:alice?secret=JBSWY3DPEHPK3PXP',
        'otpauth://totp/Acme%2:alice?secret=JBSWY3DPEHPK3PXP',
        'otpauth://totp/Acme%FF:alice?secret=JBSWY3DPEHPK3PXP',
        'otpauth://totp/Acme?secret=JBSWY3DPEHPK3PXP&issuer=Ac%zz',
      ]) {
        expect(
          () => OtpAuth.parse(uri),
          throwsFormatException,
          reason: uri,
        );
      }
    });
  });
}
