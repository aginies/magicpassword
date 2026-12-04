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
/// - `url`       ← **seulement** quand elle est évidente : l'émetteur déjà
///   sous forme de domaine (`github.com`), sinon le domaine du compte quand
///   c'est une adresse e-mail d'entreprise (`alice@acme.fr`). Un hôte inventé
///   (`github` → `github.com`) remplirait le champ avec une URL fausse : on
///   laisse vide. Voir [_urlFromOtp].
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

  return EntryDraft.fromFields({
    EntryField.title: title,
    EntryField.username: account,
    EntryField.url: _urlFromOtp(issuer, account),
    EntryField.otpAuth: otp.rawUri,
    EntryField.entryType: EntryType.web.name,
  });
}

/// URL du service, déduite du QR — ou `''` quand rien ne la donne.
///
/// Ordre des signaux, du plus sûr au plus faible :
/// 1. l'émetteur est déjà un nom d'hôte (`otpauth://totp/github.com:alice`)
///    → `https://github.com` ; il décrit **le service**, alors que le compte
///    est l'identifiant qu'on y utilise (souvent une autre adresse) ;
/// 2. sinon le domaine du compte e-mail (`alice@acme.fr` → `https://acme.fr`),
///    sauf s'il s'agit d'une boîte publique : `Google:alice@gmail.com` ne dit
///    pas que le service est `gmail.com` (une URL fausse vaut moins qu'un
///    champ vide).
String _urlFromOtp(String issuer, String account) {
  if (_looksLikeHost(issuer)) return 'https://${issuer.trim().toLowerCase()}';
  final host = _hostFromEmail(account);
  if (host == null || _publicMailboxHosts.contains(host)) return '';
  return 'https://$host';
}

/// Boîtes e-mail grand public les plus courantes : leur domaine ne dit rien du
/// service pour lequel la 2FA a été activée.
const _publicMailboxHosts = {
  'gmail.com',
  'googlemail.com',
  'outlook.com',
  'outlook.fr',
  'hotmail.com',
  'hotmail.fr',
  'live.com',
  'live.fr',
  'msn.com',
  'yahoo.com',
  'yahoo.fr',
  'ymail.com',
  'icloud.com',
  'me.com',
  'proton.me',
  'protonmail.com',
  'gmx.com',
  'gmx.de',
  'gmx.net',
  'web.de',
  't-online.de',
  'free.fr',
  'orange.fr',
  'wanadoo.fr',
  'laposte.net',
  'sfr.fr',
  'bbox.fr',
  'mail.ru',
  'yandex.ru',
  'qq.com',
  '163.com',
};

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
