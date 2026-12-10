import 'dart:math';
import 'dart:typed_data';

/// X25519 (RFC 7748) — pure Dart, zéro dépendance.
///
/// ⚠️ **NON CONSTANT EN TEMPS.** L'escalier de Montgomery utilise des branches
/// dépendantes du scalaire secret et de l'arithmétique `BigInt` (dont le coût
/// dépend de la magnitude). C'est **acceptable pour l'usage actuel** : la clé
/// est dérivée localement du mot de passe maître (au repos) et pour le partage
/// QR offline (aucun adversaire sur le canal).
///
/// **À remplacer par une implémentation validée et constante en temps avant
/// toute utilisation sur un réseau hostile (synchronisation, phase 4).** Toute
/// voie réseau doit vérifier [isConstantTime] et refuser [scalarMult] tant qu'il
/// est `false` — voir « Limites connues » dans le `README.fr.md` racine.
///
/// L'arithmétique du corps GF(2^255 - 19) utilise `BigInt` (simple et sûr).
/// L'algorithme est celui de la RFC 7748 §5 (escalier à cswap, a24 = 121665),
/// vérifié contre les vecteurs de test de la RFC (test/primitives_test.dart).
class X25519 {
  X25519._();

  /// `false` : cette implémentation n'est **pas** constante en temps.
  ///
  /// Toute voie réseau (sync, phase 4) doit vérifier ce drapeau et refuser
  /// [scalarMult] tant qu'il est `false` — remplacer d'abord par une
  /// implémentation validée et constante en temps.
  ///
  /// Volontairement non référencé dans ce dépôt : c'est une **invariante**
  /// lue par les appelants réseau, pas un vestige. Les analyses « unused »
  /// ne doivent pas le supprimer. — intentional: never read in this repo.
  static const bool isConstantTime = false;

  /// p = 2^255 - 19.
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);

  /// a24 = (486662 - 2) / 4 = 121665 (courbe 25519).
  static final BigInt _a24 = BigInt.from(121665);

  /// Multiplication de scalaire : `scalar` (32 octets) × `point` (32 octets).
  ///
  /// Le scalaire est pincé (clamp) comme l'exige la RFC 7748 ; le bit
  /// supérieur du point est ignoré (clearé, pas réduit mod p). Le résultat
  /// est la coordonnée x du point partagé.
  static Uint8List scalarMult(Uint8List scalar, Uint8List point) {
    if (scalar.length != 32) {
      throw ArgumentError.value(scalar.length, 'scalar', 'must be 32 bytes');
    }
    if (point.length != 32) {
      throw ArgumentError.value(point.length, 'point', 'must be 32 bytes');
    }

    // Clamp du scalaire (RFC 7748 §5).
    final e = Uint8List.fromList(scalar);
    e[0] &= 248;
    e[31] &= 127;
    e[31] |= 64;

    // Le bit supérieur (bit 255) du point est ignoré : on le clear sans
    // réduire mod p (2^255 ≡ 19 mod p, donc réduire donnerait une valeur
    // différente).
    final uBytes = Uint8List.fromList(point);
    uBytes[31] &= 0x7F;
    final x1 = _fromBytes(uBytes);

    var x2 = BigInt.one;
    var z2 = BigInt.zero;
    var x3 = x1;
    var z3 = BigInt.one;
    var swap = 0;

    for (var t = 254; t >= 0; t--) {
      final bit = (e[t >> 3] >> (t & 7)) & 1;
      swap ^= bit;
      if (swap == 1) {
        var tmp = x2;
        x2 = x3;
        x3 = tmp;
        tmp = z2;
        z2 = z3;
        z3 = tmp;
      }
      swap = bit;

      final a = (x2 + z2) % _p;
      final aa = a * a % _p;
      final b = (x2 - z2) % _p;
      final bb = b * b % _p;
      final eVal = (aa - bb) % _p;
      final c = (x3 + z3) % _p;
      final d = (x3 - z3) % _p;
      final da = d * a % _p;
      final cb = c * b % _p;
      x3 = (da + cb) * (da + cb) % _p;
      z3 = x1 * ((da - cb) % _p) * ((da - cb) % _p) % _p;
      x2 = aa * bb % _p;
      z2 = eVal * (aa + _a24 * eVal) % _p;
    }

    // Cswap final, HORS de la boucle (RFC 7748 §5).
    if (swap == 1) {
      var tmp = x2;
      x2 = x3;
      x3 = tmp;
      tmp = z2;
      z2 = z3;
      z3 = tmp;
    }

    // Résultat : x_2 · z_2^(p-2) = x_2 / z_2 (RFC 7748 §5).
    // `modPow` gère naturellement z2 == 0 (0^(p-2) ≡ 0) sans lever d'exception.
    final zInv = z2.modPow(_p - BigInt.two, _p);
    return _toBytes(x2 * zInv % _p);
  }

  /// Vérifie si [bytes] est entièrement composé de zéros (RFC 7748 §6).
  static bool isAllZero(Uint8List bytes) {
    var acc = 0;
    for (var i = 0; i < bytes.length; i++) {
      acc |= bytes[i];
    }
    return acc == 0;
  }

  /// Point de base (u = 9) : 32 octets little-endian, premier octet = 9.
  static Uint8List basePoint() {
    final b = Uint8List(32);
    b[0] = 9;
    return b;
  }

  /// Clé publique à partir d'une clé secrète (32 octets, clampée).
  static Uint8List publicKeyFromSecret(Uint8List secret) =>
      scalarMult(secret, basePoint());

  /// Génère une paire de clés (secret 32 octets, public 32 octets).
  static (Uint8List, Uint8List) generateKeyPair([Random? random]) {
    final rng = random ?? Random.secure();
    final secret = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      secret[i] = rng.nextInt(256);
    }
    return (secret, publicKeyFromSecret(secret));
  }

  /// Lit 32 octets little-endian en `BigInt` (sans réduction mod p).
  static BigInt _fromBytes(Uint8List b) {
    var v = BigInt.zero;
    for (var i = b.length - 1; i >= 0; i--) {
      v = (v << 8) | BigInt.from(b[i]);
    }
    return v;
  }

  /// Écrit un `BigInt` en 32 octets little-endian.
  static Uint8List _toBytes(BigInt v) {
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = (v & BigInt.from(0xFF)).toInt();
      v = v >> 8;
    }
    return out;
  }
}
