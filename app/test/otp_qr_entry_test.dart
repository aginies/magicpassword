import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';

import 'package:magicpassword/state/otp_entry.dart';

/// Tests de la construction d'une entrée web depuis un QR code 2FA
/// (`otpauth://totp/…`), utilisée par le bouton « QR » de la liste.
///
/// Règle : on ne remplit que ce que le QR contient réellement — l'URL n'est
/// déduite que si elle est évidente (domaine d'une adresse e-mail, ou émetteur
/// déjà en forme de domaine). Un hôte deviné serait une URL fausse.
void main() {
  const secret = 'JBSWY3DPEHPK3PXP';

  group('draftFromOtpAuthUri — QR 2FA exploitable', () {
    test('issuer:compte → titre, identifiant, otpAuth, type web', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/GitHub:alice@github.com?secret=$secret&issuer=GitHub',
      );

      expect(draft, isNotNull);
      expect(draft![EntryField.title], 'GitHub');
      expect(draft[EntryField.username], 'alice@github.com');
      // Le domaine du compte est une information fiable → URL remplie.
      expect(draft[EntryField.url], 'https://github.com');
      expect(draft[EntryField.entryType], EntryType.web.name);
      // L'URI complète est conservée : c'est ce que relit l'écran de détail.
      expect(draft[EntryField.otpAuth], contains('secret=$secret'));
      expect(OtpAuth.parse(draft[EntryField.otpAuth]).issuer, 'GitHub');
      // Le mot de passe n'est jamais dans le QR.
      expect(draft[EntryField.password], isEmpty);
    });

    test('le paramètre issuer= sert quand le label n’a pas d’émetteur', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/alice@example.org?secret=$secret&issuer=Example',
      );

      expect(draft![EntryField.title], 'Example');
      expect(draft[EntryField.username], 'alice@example.org');
      expect(draft[EntryField.url], 'https://example.org');
    });

    test('émetteur déjà en forme de domaine → URL', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/github.com:alice?secret=$secret',
      );

      expect(draft![EntryField.title], 'github.com');
      expect(draft[EntryField.url], 'https://github.com');
    });

    test('sans domaine identifiable : URL vide (pas de devinette)', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Banque Populaire:bob?secret=$secret',
      );

      expect(draft![EntryField.title], 'Banque Populaire');
      expect(draft[EntryField.username], 'bob');
      expect(draft[EntryField.url], isEmpty);
    });

    test('valeurs encodées en pourcent : décodées', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Exemple%20Corp:jean%2Bpro@mail.fr?secret=$secret',
      );

      expect(draft![EntryField.title], 'Exemple Corp');
      expect(draft[EntryField.username], 'jean+pro@mail.fr');
      expect(draft[EntryField.url], 'https://mail.fr');
    });

    test('les paramètres TOTP restent dans l’URI (digits, period, algo)', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Acme:bob?secret=$secret&digits=8&period=60'
        '&algorithm=SHA256',
      );

      final otp = OtpAuth.parse(draft![EntryField.otpAuth]);
      expect(otp.digits, 8);
      expect(otp.period, 60);
      expect(otp.algorithm, OtpAlgorithm.sha256);
    });

    test('l’émetteur en forme de domaine prime sur le domaine du compte', () {
      // `github.com` décrit le service ; `corp.com` n'est que le domaine de
      // l'adresse de connexion — l'inverse remplissait une URL fausse.
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/github.com:alice@corp.com?secret=$secret',
      );

      expect(draft![EntryField.url], 'https://github.com');
      expect(draft[EntryField.username], 'alice@corp.com');
    });

    test('boîte e-mail grand public : pas d’URL inventée', () {
      // `alice@gmail.com` ne dit pas que le service est gmail.com.
      for (final raw in [
        'otpauth://totp/Google:alice@gmail.com?secret=$secret',
        'otpauth://totp/Microsoft:alice@outlook.fr?secret=$secret',
        'otpauth://totp/alice@free.fr?secret=$secret',
      ]) {
        final draft = draftFromOtpAuthUri(raw);
        expect(draft![EntryField.url], isEmpty, reason: raw);
      }
    });

    test('compte e-mail d’entreprise : domaine repris comme URL', () {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/Acme:alice@acme-corp.fr?secret=$secret',
      );

      expect(draft![EntryField.url], 'https://acme-corp.fr');
    });
  });

  group('draftFromOtpAuthUri — contenus non exploitables', () {
    for (final (label, raw) in [
      ('QR quelconque', 'https://example.com'),
      ('texte vide', ''),
      ('otpauth sans secret', 'otpauth://totp/Acme:bob?digits=6'),
      ('secret Base32 invalide', 'otpauth://totp/Acme:bob?secret=***'),
      ('HOTP non supporté', 'otpauth://hotp/Acme:bob?secret=$secret&counter=1'),
      ('URI mutilée', 'otpauth://'),
      // Un `%` cassé levait un `ArgumentError` (`Uri.decodeComponent`) que le
      // scan ne rattrapait pas : erreur brute au lieu du message « QR
      // invalide ». Le cœur le convertit en FormatException.
      ('encodage pourcent cassé', 'otpauth://totp/Ac%zzme:bob?secret=$secret'),
      ('paramètre mal encodé',
          'otpauth://totp/Acme:bob?secret=$secret&issuer=Ac%zz'),
    ]) {
      test('$label → null (aucun brouillon)', () {
        expect(draftFromOtpAuthUri(raw), isNull);
      });
    }
  });
}
