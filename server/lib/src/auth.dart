import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';

/// Hachage de mot de passe de compte (Argon2**id** salé, RFC 9106) + jetons
/// de session.
///
/// Le mot de passe de compte sert à accéder au coffre chiffré stocké sur le
/// serveur. Le mot de passe **maître** du coffre n'est JAMAIS envoyé au
/// serveur (chiffrement de bout en bout) : ce hachage ne concerne que
/// l'authentification de compte.
class Auth {
  Auth([Random? random]) : _rng = random ?? Random.secure();

  final Random _rng;

  static const int _hashLength = 32;
  static const int _saltLength = 16;

  /// Paramètres Argon2 (64 MiB, 3 itérations, 1 lane), identiques pour les
  /// deux variantes : `id` pour les nouveaux hashs, `d` en repli de
  /// vérification pour les comptes antérieurs.
  ///
  /// Suffisants pour résister à une attaque offline sur les hachés volés,
  /// sans ralentir excessivement la connexion.
  static const int _iterations = 3;
  static const int _memoryPowerOf2 = 16; // 2^16 KiB = 64 MiB
  static const int _lanes = 1;

  /// Génère un sel aléatoire de [_saltLength] octets.
  Uint8List randomSalt() => _bytes(_saltLength);

  /// Hache [password] avec Argon2id + [salt] (32 octets de sortie, RFC 9106).
  Uint8List hashPassword(String password, Uint8List salt,
      {int type = Argon2Parameters.ARGON2_id}) {
    final params = Argon2Parameters(
      type,
      salt,
      desiredKeyLength: _hashLength,
      iterations: _iterations,
      memoryPowerOf2: _memoryPowerOf2,
      lanes: _lanes,
    );
    final gen = Argon2BytesGenerator();
    gen.init(params);
    return gen.process(utf8.encode(password));
  }

  /// Vérifie [password] contre [expectedHash] (comparaison constante en temps).
  /// Tente d'abord Argon2id (défaut actuel), avec repli transparent sur
  /// Argon2d pour la rétrocompatibilité des comptes créés antérieurement.
  bool verifyPassword(String password, Uint8List salt, Uint8List expectedHash) {
    final (valid, _) =
        verifyPasswordWithUpgradeCheck(password, salt, expectedHash);
    return valid;
  }

  /// Vérifie [password] et indique si le hash stocké provient de l'ancienne
  /// variante Argon2d et doit être migré vers Argon2id.
  (bool isValid, bool needsUpgrade) verifyPasswordWithUpgradeCheck(
    String password,
    Uint8List salt,
    Uint8List expectedHash,
  ) {
    final actualId =
        hashPassword(password, salt, type: Argon2Parameters.ARGON2_id);
    if (_constantTimeEquals(actualId, expectedHash)) return (true, false);
    final actualD =
        hashPassword(password, salt, type: Argon2Parameters.ARGON2_d);
    if (_constantTimeEquals(actualD, expectedHash)) return (true, true);
    return (false, false);
  }

  /// Compare le jeton d'inscription fourni à l'attendu (comparaison
  /// constante en temps), si un jeton est configuré.
  bool checkRegistrationToken(String provided, String expected) =>
      _constantTimeEquals(utf8.encode(provided), utf8.encode(expected));

  /// Génère un jeton de session aléatoire (hex, 64 caractères).
  String randomToken() {
    final b = _bytes(32);
    return b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
  }

  Uint8List _bytes(int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }

  static bool _constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
