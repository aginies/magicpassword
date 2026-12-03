import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Code de partage d'un groupe : la clé `K_g` du coffre partagé, encodée pour
/// être affichée en QR ou copiée-collée.
///
/// Un « groupe » est un coffre KDBX ordinaire, dont le mot de passe est
/// `hex(K_g)`. Le serveur ne stocke que le blob chiffré : `K_g` ne transite
/// **jamais** par le serveur, elle passe de main à main par ce code.
///
/// Format binaire (big-endian, version 1) :
/// ```
/// 'MPG1'(4) || group_id(4) || key_version(1) || K_g(32) || crc(2)
/// ```
/// puis **base32** RFC 4648 (sans `=` de remplissage), casse et espaces
/// ignorés au décodage : ~69 caractères, QR de faible densité.
///
/// - `group_id` est l'id **serveur** du groupe (aucun id client) ;
/// - `key_version` est la version de clé annoncée par le serveur : une clé
///   locale dont la version est inférieure doit être remplacée (rotation après
///   révocation d'un membre), sinon les données seraient illisibles ;
/// - `crc` est un tronqué de SHA-256 sur les 41 premiers octets : un code
///   recopié à la main avec une faute est rejeté au décodage, au lieu de
///   produire une clé fausse qui n'échouerait qu'à l'ouverture du coffre
///   (« mot de passe incorrect », impossible à distinguer d'une vraie erreur).
class GroupKeyCode {
  GroupKeyCode({
    required this.groupId,
    required this.key,
    this.keyVersion = 1,
  }) : assert(key.length == keyLength, 'K_g must be $keyLength bytes');

  /// Longueur de la clé de groupe (32 octets = AES-256).
  static const int keyLength = 32;

  /// Version du format de code.
  static const int formatVersion = 1;

  static const List<int> _magic = [0x4D, 0x50, 0x47, 0x31]; // 'MPG1'
  static const int _headerLen = 4 + 4 + 1; // magic + group_id + key_version
  static const int _crcLen = 2;
  static const int payloadLen = _headerLen + keyLength + _crcLen; // 43

  static const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
  static final Map<int, int> _decodeIndex = {
    for (var i = 0; i < _alphabet.length; i++) _alphabet.codeUnitAt(i): i,
  };

  /// Id serveur du groupe.
  final int groupId;

  /// Version de la clé : incrémentée par le serveur à chaque révocation.
  final int keyVersion;

  /// Clé du coffre de groupe (32 octets aléatoires).
  final Uint8List key;

  /// « Mot de passe » du coffre de groupe : `hex(K_g)`.
  ///
  /// C'est la chaîne passée à `VaultFile.create` / `VaultFile.open` /
  /// `UnlockedVault.changePassword`.
  String get vaultPassword {
    final sb = StringBuffer();
    for (final b in key) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }

  /// Génère une nouvelle clé aléatoire (crypto sûre) pour [groupId].
  factory GroupKeyCode.generate(int groupId, {int keyVersion = 1}) {
    final rng = Random.secure();
    final key = Uint8List(keyLength);
    for (var i = 0; i < keyLength; i++) {
      key[i] = rng.nextInt(256);
    }
    return GroupKeyCode(groupId: groupId, keyVersion: keyVersion, key: key);
  }

  /// Même groupe, **nouvelle clé** (rotation), à la version [keyVersion]
  /// (par défaut la version courante + 1).
  GroupKeyCode rotated({int? keyVersion}) => GroupKeyCode.generate(
        groupId,
        keyVersion: keyVersion ?? this.keyVersion + 1,
      );

  /// Code de partage en base32 (sans remplissage).
  String encode() {
    final bytes = Uint8List(payloadLen);
    bytes.setRange(0, 4, _magic);
    bytes.buffer.asByteData().setUint32(4, groupId, Endian.big);
    bytes[8] = keyVersion;
    bytes.setRange(_headerLen, _headerLen + keyLength, key);
    final crc = _crc(bytes.sublist(0, _headerLen + keyLength));
    bytes[_headerLen + keyLength] = crc[0];
    bytes[_headerLen + keyLength + 1] = crc[1];
    return _base32Encode(bytes);
  }

  /// Décode un code de partage. Lève [FormatException] si le code est
  /// illisible, tronqué, d'une autre version, ou si le checksum ne correspond
  /// pas (faute de recopie / QR mal scanné).
  factory GroupKeyCode.decode(String code) {
    final raw = _base32Decode(code);
    if (raw.length != payloadLen) {
      throw FormatException(
          'invalid group code: ${raw.length} bytes, expected $payloadLen');
    }
    for (var i = 0; i < _magic.length; i++) {
      if (raw[i] != _magic[i]) {
        throw const FormatException('invalid group code: bad magic');
      }
    }
    final crc = _crc(raw.sublist(0, _headerLen + keyLength));
    if (raw[_headerLen + keyLength] != crc[0] ||
        raw[_headerLen + keyLength + 1] != crc[1]) {
      throw const FormatException(
          'invalid group code: checksum mismatch (damaged or mistyped code)');
    }
    final groupId = raw.buffer.asByteData().getUint32(4, Endian.big);
    final keyVersion = raw[8];
    if (keyVersion < 1) {
      throw const FormatException('invalid group code: key version 0');
    }
    if (groupId <= 0) {
      throw const FormatException('invalid group code: group id 0');
    }
    return GroupKeyCode(
      groupId: groupId,
      keyVersion: keyVersion,
      key: Uint8List.sublistView(raw, _headerLen, _headerLen + keyLength),
    );
  }

  static Uint8List _crc(List<int> bytes) =>
      Uint8List.fromList(sha256.convert(bytes).bytes.sublist(0, _crcLen));

  static String _base32Encode(List<int> bytes) {
    final out = StringBuffer();
    var buffer = 0;
    var bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(_alphabet[(buffer >> bits) & 0x1F]);
      }
    }
    if (bits > 0) {
      out.write(_alphabet[(buffer << (5 - bits)) & 0x1F]);
    }
    return out.toString();
  }

  static Uint8List _base32Decode(String code) {
    // Tolérant à la recopie : espaces, tirets et `=` de remplissage ignorés,
    // casse indifférente (un QR se scanne, un code se tape).
    final cleaned = code.toUpperCase().replaceAll(RegExp(r'[\s\-_=]'), '');
    if (cleaned.isEmpty) {
      throw const FormatException('empty group code');
    }
    final out = BytesBuilder();
    var buffer = 0;
    var bits = 0;
    for (final unit in cleaned.codeUnits) {
      final value = _decodeIndex[unit];
      if (value == null) {
        throw FormatException('invalid character in group code: '
            '${String.fromCharCode(unit)}');
      }
      buffer = (buffer << 5) | value;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.addByte((buffer >> bits) & 0xFF);
      }
    }
    return out.toBytes();
  }

  @override
  bool operator ==(Object other) =>
      other is GroupKeyCode &&
      other.groupId == groupId &&
      other.keyVersion == keyVersion &&
      _bytesEqual(other.key, key);

  @override
  int get hashCode => Object.hash(groupId, keyVersion, Object.hashAll(key));

  @override
  String toString() => 'GroupKeyCode(group: $groupId, v$keyVersion)';

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var acc = 0;
    for (var i = 0; i < a.length; i++) {
      acc |= a[i] ^ b[i];
    }
    return acc == 0;
  }
}
