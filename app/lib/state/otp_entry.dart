import 'package:magicpassword_core/magicpassword_core.dart';

import 'vault_controller.dart';

/// Construit le brouillon d'une entrée **web** à partir du contenu d'un QR
/// code 2FA (`otpauth://totp/…`), tel qu'on le scanne sur un site pour
/// activer la double authentification.
///
/// Ce qu'on peut en tirer sans deviner :
/// - `title`     ← l'émetteur (« Issuer:compte » → `Issuer`), sinon le compte ;
/// - `username`  ← le compte (souvent l'e-mail de connexion) ;
/// - `otpAuth`   ← l'URI complète (c'est ce que l'app relit pour les codes) ;
/// - `url`       ← **seulement** quand elle est évidente : domaine du compte
///   s'il ressemble à une adresse e-mail, ou émetteur déjà sous forme de
///   domaine (`github.com`). Un hôte inventé (`github` → `github.com`)
///   remplirait le champ avec une URL fausse : on laisse vide.
///
/// Le mot de passe n'est **jamais** dans le QR : l'utilisateur le saisit dans
/// le formulaire, qui s'ouvre prérempli.
///
/// Renvoie `null` si [raw] n'est pas une URI `otpauth://` exploitable (QR
/// quelconque, `otpauth://hotp/…` non supporté, secret invalide). Le format
/// est analysé par le cœur ([OtpAuth.parse]) : aucune règle dupliquée ici.
EntryDraft? draftFromOtpAuthUri(String raw) {
  final OtpAuth otp;
  try {
    otp = OtpAuth.parse(raw);
  } on FormatException {
    return null;
  }
  final issuer = otp.issuer.trim();
  final account = otp.accountName.trim();
  final title = issuer.isNotEmpty ? issuer : account;

  // URL : uniquement déduite d'une information fiable.
  var url = '';
  final accountHost = _hostFromEmail(account);
  if (accountHost != null) {
    url = 'https://$accountHost';
  } else if (_looksLikeHost(issuer)) {
    url = 'https://${issuer.toLowerCase()}';
  }

  return EntryDraft.fromFields({
    EntryField.title: title,
    EntryField.username: account,
    EntryField.url: url,
    EntryField.otpAuth: otp.rawUri,
    EntryField.entryType: EntryType.web.name,
  });
}

/// Domaine d'une adresse e-mail (`alice@github.com` → `github.com`), sinon
/// `null`. Les adresses manifestement invalides sont ignorées.
String? _hostFromEmail(String value) {
  final at = value.lastIndexOf('@');
  if (at <= 0 || at == value.length - 1) return null;
  final host = value.substring(at + 1).trim().toLowerCase();
  return _looksLikeHost(host) ? host : null;
}

/// Vrai si [value] ressemble à un nom d'hôte (`github.com`, `mail.example.fr`) :
/// au moins un point, pas d'espace, TLD alphabétique. Évite de transformer un
/// émetteur comme « Banque Populaire » en `https://banque populaire`.
bool _looksLikeHost(String value) {
  final host = value.trim();
  if (host.isEmpty || host.contains(' ') || host.contains('@')) return false;
  return RegExp(r'^[a-z0-9.-]+\.[a-z]{2,}$', caseSensitive: false).hasMatch(host);
}
