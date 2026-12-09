import 'dart:convert';
import 'dart:typed_data';

/// Type de bloc ASCII-armored GnuPG pris en charge.
enum GnuPGBlockKind {
  /// `-----BEGIN PGP PUBLIC KEY BLOCK-----` — la clé publique, pas un secret.
  publicKey,

  /// `-----BEGIN PGP PRIVATE KEY BLOCK-----` — la clé privée, un secret.
  privateKey,
}

/// Un bloc ASCII-armored GnuPG, structuralement validé.
class GnuPGBlock {
  const GnuPGBlock({
    required this.kind,
    required this.armor,
    required this.comment,
  });

  /// Clé publique ou clé privée.
  final GnuPGBlockKind kind;

  /// Le bloc complet tel qu'exporté par gpg (en-têtes, corps base64, ligne de
  /// contrôle), sans les lignes vides superflues autour.
  final String armor;

  /// En-tête `Comment: …` de l'armure si présent (certains outils y inscrivent
  /// l'UID de la clé) ; `null` sinon.
  final String? comment;
}

/// Détection et validation structurelle du matériel GnuPG ASCII-armored.
///
/// Volontairement **sans dépendance** et sans analyse des paquets OpenPGP
/// (empreinte, UID, expiration : phase 4 du plan `plan/2026-12-09_gnupg.md`).
/// On vérifie ce qui suffit à garantir que ce qui est stocké est bien un bloc
/// de clé GnuPG intact :
///
/// - un bloc `BEGIN`/`END` du type attendu (publique ou privée) ;
/// - un corps décodable en base64 ;
/// - une ligne de contrôle `=XXXX` dont le CRC-24 OpenPGP correspond au corps.
///
/// Tout le reste (un bloc `SIGNATURE` ou `MESSAGE`, un CRC incohérent, un base64
/// invalide) lève une [FormatException] avec un message explicite.
class GnuPGArmor {
  GnuPGArmor._();

  static const String _endPublic = '-----END PGP PUBLIC KEY BLOCK-----';
  static const String _endPrivate = '-----END PGP PRIVATE KEY BLOCK-----';

  /// Types d'armure PGP connus mais **non** pris en charge (pas une clé) : on
  /// les reconnaît pour donner un message d'erreur clair plutôt qu'un « bloc
  /// invalide » générique.
  static const _otherKinds = <String, String>{
    'PGP SIGNATURE': 'signature',
    'PGP MESSAGE': 'message',
  };

  /// Analyse [text] et retourne tous les blocs de clé (une ou plusieurs par
  /// fichier : un export de trousseau peut en contenir plusieurs).
  ///
  /// Lève une [FormatException] si :
  /// - aucun bloc PGP n'est présent ;
  /// - un bloc d'un type non pris en charge (`SIGNATURE`, `MESSAGE`, …) est
  ///   trouvé ;
  /// - un bloc de clé est malformé (base64 invalide, CRC-24 incohérent,
  ///   `END` manquant).
  static List<GnuPGBlock> parse(String text) {
    final lines = const LineSplitter().convert(text);
    final blocks = <GnuPGBlock>[];
    final beginRe = RegExp(r'^-----BEGIN ([A-Z0-9 -]+?)-----\s*$');
    var i = 0;
    while (i < lines.length) {
      final line = lines[i].trimRight();
      final begin = beginRe.firstMatch(line);
      if (begin == null) {
        i++;
        continue;
      }
      final endMarker = _endFor(begin.group(1)!);
      if (endMarker == null) {
        // Un type d'armure PGP qu'on ne gère pas : message explicite.
        final kind = begin.group(1)!;
        final label = _otherKinds[kind.trim()];
        throw FormatException(
          label == null
              ? 'gnuPGArmorUnsupported'
              : 'gnuPGArmorWrongType:$label',
        );
      }
      final (block, next) = _readBlock(lines, i, begin.group(1)!, endMarker);
      blocks.add(block);
      i = next;
    }
    if (blocks.isEmpty) {
      throw const FormatException('gnuPGArmorNoBlock');
    }
    return blocks;
  }

  /// Le marqueur `END` correspondant au type d'armure [kind] (ex.
  /// `PGP PUBLIC KEY BLOCK`), ou `null` si ce type n'est pas une clé pris en
  /// charge.
  static String? _endFor(String kind) {
    switch (kind.trim()) {
      case 'PGP PUBLIC KEY BLOCK':
        return _endPublic;
      case 'PGP PRIVATE KEY BLOCK':
        return _endPrivate;
      default:
        return null;
    }
  }

  /// Lit le bloc commençant à [start] (ligne `BEGIN` déjà identifiée, [kind]
  /// son type) jusqu'à [endMarker] inclus. Retourne le bloc validé et l'index
  /// de la ligne après le `END`.
  static (GnuPGBlock, int) _readBlock(
    List<String> lines,
    int start,
    String kind,
    String endMarker,
  ) {
    final blockKind = kind.trim() == 'PGP PUBLIC KEY BLOCK'
        ? GnuPGBlockKind.publicKey
        : GnuPGBlockKind.privateKey;

    final body = <String>[];
    final headers = <String, String>{};
    String? checksumLine;
    var inHeaders = true;
    var i = start + 1;
    var sawEnd = false;
    for (; i < lines.length; i++) {
      final raw = lines[i];
      final line = raw.trimRight();
      if (line.trim() == endMarker) {
        sawEnd = true;
        i++;
        break;
      }
      if (line.trim().isEmpty) {
        // Ligne vide : fin des en-têtes, début du corps base64.
        inHeaders = false;
        continue;
      }
      if (inHeaders) {
        final colon = line.indexOf(':');
        if (colon > 0) {
          final name = line.substring(0, colon).trim();
          if (name.toLowerCase() == 'comment') {
            headers['Comment'] = line.substring(colon + 1).trim();
          }
        }
        continue;
      }
      if (line.startsWith('=')) {
        checksumLine = line;
        continue;
      }
      body.add(line);
    }
    if (!sawEnd) {
      throw const FormatException('gnuPGArmorTruncated');
    }
    if (body.isEmpty) {
      throw const FormatException('gnuPGArmorEmpty');
    }

    // Corps base64 valide ?
    final decoded = _decodeBase64(body.join());
    if (decoded == null) {
      throw const FormatException('gnuPGArmorBadBase64');
    }

    // Ligne de contrôle CRC-24 présente et correcte ?
    if (checksumLine == null) {
      throw const FormatException('gnuPGArmorNoChecksum');
    }
    final expected = checksumLine.startsWith('=')
        ? checksumLine.substring(1).trim()
        : checksumLine;
    final actual = _crc24Base64(decoded);
    if (expected != actual) {
      throw const FormatException('gnuPGArmorBadChecksum');
    }

    // Armure reconstruite : BEGIN, en-têtes, **ligne vide obligatoire**, corps,
    // ligne de contrôle, END (le format gpg exige la ligne vide ; sans elle un
    // re-parse prendrait le corps pour des en-têtes).
    final armor = <String>[
      lines[start].trimRight(),
      ..._headersOf(lines, start),
      '',
      ...body,
      checksumLine,
      endMarker,
    ];
    return (
      GnuPGBlock(
        kind: blockKind,
        armor: armor.join('\n'),
        comment: headers['Comment'],
      ),
      i,
    );
  }

  /// Les lignes d'en-tête du bloc (entre `BEGIN` et la première ligne vide),
  /// remises telles quelles dans l'armure conservée.
  static List<String> _headersOf(List<String> lines, int start) {
    final headers = <String>[];
    for (var i = start + 1; i < lines.length; i++) {
      if (lines[i].trim().isEmpty) break;
      headers.add(lines[i].trimRight());
    }
    return headers;
  }

  /// Décode un base64 en une seule fois ; `null` si le contenu n'est pas du
  /// base64 valide (ignore les espaces/retours parasites).
  static Uint8List? _decodeBase64(String s) {
    try {
      return base64.decode(s.replaceAll(RegExp(r'\s'), ''));
    } on FormatException {
      return null;
    }
  }

  /// CRC-24 OpenPGP (RFC 4880 §6.1 : polynôme 0x1864CFB, init 0xB704CE —
  /// l'algorithme « C » de la RFC, transcrit littéralement) encodé en base64
  /// sur 4 caractères, comme la ligne de contrôle d'une armure gpg.
  ///
  /// Vérifié contre de vrais exports gpg 2.5 (clé ed25519).
  static String _crc24Base64(List<int> data) {
    var crc = 0xB704CE;
    for (final b in data) {
      crc ^= (b & 0xFF) << 16;
      for (var j = 0; j < 8; j++) {
        crc = (crc & 0x800000) != 0 ? ((crc << 1) ^ 0x1864CFB) : (crc << 1);
      }
      crc &= 0xFFFFFF;
    }
    // 3 octets → base64 (4 caractères), sans padding.
    final bytes = [(crc >> 16) & 0xFF, (crc >> 8) & 0xFF, crc & 0xFF];
    return base64.encode(bytes).substring(0, 4);
  }
}