import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Algorithmes de hash supportés par TOTP (RFC 6238).
///
/// SHA1 est le défaut de l'écosystème (Google Authenticator, …) ; SHA256 et
/// SHA512 sont supportés par `otpauth://` via le paramètre `algorithm=`.
enum OtpAlgorithm {
  sha1('SHA1'),
  sha256('SHA256'),
  sha512('SHA512');

  const OtpAlgorithm(this.label);

  /// Libellé tel qu'attendu dans une URI `otpauth://` (`SHA1`, …).
  final String label;

  /// Analyse un libellé d'URI (insensible à la casse) ; SHA1 par défaut.
  static OtpAlgorithm parse(String? label) {
    switch ((label ?? '').toUpperCase()) {
      case 'SHA256':
        return OtpAlgorithm.sha256;
      case 'SHA512':
        return OtpAlgorithm.sha512;
      case 'SHA1':
      default:
        return OtpAlgorithm.sha1;
    }
  }
}

/// Décodage Base32 (RFC 4648, alphabet `A-Z2-7`).
///
/// Tolérant aux entrées réelles : ignore la casse, les espaces et le padding
/// `=`. Lève [FormatException] sur un caractère hors alphabet.
Uint8List base32Decode(String input) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  final cleaned = input.toUpperCase().replaceAll(RegExp(r'[\s=]'), '');
  if (cleaned.isEmpty) return Uint8List(0);

  int buffer = 0;
  int bitsLeft = 0;
  final out = BytesBuilder();
  for (final ch in cleaned.runes) {
    final idx = alphabet.indexOf(String.fromCharCode(ch));
    if (idx < 0) {
      throw FormatException('Caractère Base32 invalide : $ch');
    }
    buffer = (buffer << 5) | idx;
    bitsLeft += 5;
    if (bitsLeft >= 8) {
      bitsLeft -= 8;
      out.addByte((buffer >> bitsLeft) & 0xff);
    }
  }
  return out.toBytes();
}

/// Encodage Base32 (RFC 4648), avec padding `=` (longueur multiple de 8).
///
/// Inverse public de [base32Decode] : utilisé par les tests (allers-retours)
/// et pour générer des URIs `otpauth://` (export).
String base32Encode(Uint8List input) {
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  int buffer = 0;
  int bitsLeft = 0;
  final out = StringBuffer();
  for (final byte in input) {
    buffer = (buffer << 8) | byte;
    bitsLeft += 8;
    while (bitsLeft >= 5) {
      bitsLeft -= 5;
      out.write(alphabet[(buffer >> bitsLeft) & 0x1f]);
    }
  }
  if (bitsLeft > 0) {
    out.write(alphabet[(buffer << (5 - bitsLeft)) & 0x1f]);
  }
  while (out.length % 8 != 0) {
    out.write('=');
  }
  return out.toString();
}

/// [counter] encodé sur 8 octets, gros-boutiste (RFC 4226 §5.3).
///
/// Écrit en deux mots de 32 bits plutôt qu'avec `ByteData.setUint64` :
/// l'accesseur 64 bits n'existe pas sur toutes les cibles (dart2js ne
/// l'implémente pas). Le compteur réel (< 2^32 en pratique, et exact jusqu'à
/// 2^53) se recompose sans perte.
Uint8List _uint64BigEndian(int counter) {
  const two32 = 0x100000000;
  final low = counter % two32;
  final high = ((counter - low) ~/ two32) % two32;
  final bytes = ByteData(8)
    ..setUint32(0, high, Endian.big)
    ..setUint32(4, low, Endian.big);
  return bytes.buffer.asUint8List();
}

/// Troncature dynamique (RFC 4226 §5.4) du HMAC de [counter] avec [key].
///
/// Renvoie l'entier tronqué (31 bits), **avant** le `mod 10^digits`.
int _hotpRaw(Uint8List key, int counter, OtpAlgorithm algorithm) {
  final counterBytes = _uint64BigEndian(counter);
  final hmac = switch (algorithm) {
    OtpAlgorithm.sha1 => Hmac(sha1, key),
    OtpAlgorithm.sha256 => Hmac(sha256, key),
    OtpAlgorithm.sha512 => Hmac(sha512, key),
  };
  final digest = hmac.convert(counterBytes).bytes;
  final offset = digest[digest.length - 1] & 0x0f;
  return ((digest[offset] & 0x7f) << 24) |
      ((digest[offset + 1] & 0xff) << 16) |
      ((digest[offset + 2] & 0xff) << 8) |
      (digest[offset + 3] & 0xff);
}

/// Code TOTP (RFC 6238) : `hotpRaw mod 10^digits`, zéro à gauche.
///
/// [counter] est le compteur temporel `floor(unixTime / period)` (voir
/// [OtpAuth.counterAt]). [key] est le secret déjà décodé (Base32 → octets).
String totpCode(
  Uint8List key,
  int counter, {
  int digits = 6,
  OtpAlgorithm algorithm = OtpAlgorithm.sha1,
}) {
  final raw = _hotpRaw(key, counter, algorithm);
  var mod = 1;
  for (var i = 0; i < digits; i++) {
    mod *= 10;
  }
  return (raw % mod).toString().padLeft(digits, '0');
}

/// Décode un composant encodé en pourcent, **en [FormatException] toujours**.
///
/// `Uri.decodeComponent` lève `ArgumentError` (et non `FormatException`) sur un
/// `%` mal formé ou tronqué. Sans cette conversion, un QR contenant un `%`
/// isolé faisait remonter une erreur non prévue : le scan ne renvoyait pas
/// « QR invalide », le validateur du formulaire plantait au lieu d'afficher son
/// message et l'écran de détail tombait en erreur. Contrat public de
/// [OtpAuth.parse] : « lève [FormatException] si l'URI est invalide ».
String _percentDecode(String value) {
  try {
    return Uri.decodeComponent(value);
  } on FormatException catch (e) {
    // Déjà une FormatException (UTF-8 tronqué, octet invalide).
    throw FormatException('Encodage pourcent invalide : ${e.message}');
  } on ArgumentError {
    throw FormatException('Encodage pourcent invalide : $value');
  }
}

/// Chaîne d'authentification TOTP au format `otpauth://` (RFC 6238,
/// convention Google Authenticator).
///
/// Exemple :
/// ```
/// otpauth://totp/Example:alice?secret=JBSWY3DPEHPK3PXP&digits=6&period=30
/// ```
///
/// Le cœur n'affiche aucun texte : [issuer] et [accountName] sont des données,
/// la localisation des libellés relève de l'app.
class OtpAuth {
  OtpAuth._({
    required this.issuer,
    required this.accountName,
    required this.secret,
    required this.digits,
    required this.period,
    required this.algorithm,
    required this.rawUri,
  });

  /// Émetteur (issuer), s'il est indiqué (vide sinon).
  final String issuer;

  /// Nom du compte (label), s'il est indiqué (vide sinon).
  final String accountName;

  /// Secret décodé (Base32 → octets).
  final Uint8List secret;

  /// Nombre de chiffres du code (6 par défaut).
  final int digits;

  /// Période en secondes (30 par défaut).
  final int period;

  final OtpAlgorithm algorithm;

  /// URI `otpauth://` d'origine (telle qu'analysée, après trim).
  final String rawUri;

  /// Analyse une URI `otpauth://totp/...`.
  ///
  /// Lève [FormatException] si l'URI est invalide, si le type n'est pas
  /// `totp`, ou si le secret est absent/invalide.
  factory OtpAuth.parse(String uri) {
    final trimmed = uri.trim();
    final match = RegExp(
      r'^otpauth://([a-z]+)/(.+)$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (match == null) {
      throw FormatException('URI otpauth:// invalide : $uri');
    }
    final type = match.group(1)!.toLowerCase();
    if (type != 'totp') {
      throw FormatException('Seul le type "totp" est supporté (ici : $type)');
    }

    // Le groupe 2 contient le label (« Issuer:Compte ») suivi de la query.
    final rest = match.group(2)!;
    final queryIdx = rest.indexOf('?');
    final label = queryIdx >= 0 ? rest.substring(0, queryIdx) : rest;
    final query = queryIdx >= 0 ? rest.substring(queryIdx + 1) : '';

    final params = <String, String>{};
    for (final pair in query.split('&').where((p) => p.isNotEmpty)) {
      final eq = pair.indexOf('=');
      if (eq < 0) continue;
      final k = _percentDecode(pair.substring(0, eq)).toLowerCase();
      params[k] = _percentDecode(pair.substring(eq + 1));
    }

    final secretB32 = params['secret'];
    if (secretB32 == null || secretB32.isEmpty) {
      throw FormatException('URI otpauth:// sans secret : $uri');
    }
    Uint8List secret;
    try {
      secret = base32Decode(secretB32);
    } on FormatException catch (e) {
      throw FormatException('Secret Base32 invalide : ${e.message}');
    }

    // Label « Issuer:Compte » ou simple « Compte ».
    var issuer = '';
    var account = label;
    final colon = label.indexOf(':');
    if (colon >= 0) {
      issuer = _percentDecode(label.substring(0, colon));
      account = _percentDecode(label.substring(colon + 1));
    } else {
      account = _percentDecode(label);
    }
    // L'issuer peut aussi venir du paramètre `issuer=` (priorité au label).
    if (issuer.isEmpty) {
      issuer = params['issuer'] ?? '';
    }

    final digits = int.tryParse(params['digits'] ?? '6') ?? 6;
    if (digits < 4 || digits > 10) {
      throw FormatException('Nombre de chiffres invalide : $digits');
    }
    final period = int.tryParse(params['period'] ?? '30') ?? 30;
    if (period <= 0) {
      throw FormatException('Période invalide : $period');
    }

    return OtpAuth._(
      issuer: issuer,
      accountName: account,
      secret: secret,
      digits: digits,
      period: period,
      algorithm: OtpAlgorithm.parse(params['algorithm']),
      rawUri: trimmed,
    );
  }

  /// Compteur TOTP à [now] : `floor(unixTime / period)`.
  int counterAt(DateTime now) => (now.millisecondsSinceEpoch ~/ 1000) ~/ period;

  /// Code TOTP à [now].
  String codeAt(DateTime now) =>
      totpCode(secret, counterAt(now), digits: digits, algorithm: algorithm);

  /// Code TOTP courant (maintenant).
  String code() => codeAt(DateTime.now());

  /// Secondes restantes avant le prochain code, à [now] (dans `1..period`).
  int remainingSecondsAt(DateTime now) {
    final unix = now.millisecondsSinceEpoch ~/ 1000;
    return period - (unix % period);
  }

  /// Secondes restantes avant le prochain code (maintenant).
  int remainingSeconds() => remainingSecondsAt(DateTime.now());
}
