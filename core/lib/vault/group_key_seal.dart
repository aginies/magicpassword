import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/api.dart' show InvalidCipherTextException;

import '../pqc/aes_gcm.dart';
import '../pqc/hkdf.dart';
import 'group_key.dart';

/// Échec de descellement d'un [GroupKeySeal] : format inconnu, blob altéré,
/// ou matériel de clé différent (autre coffre / mot de passe maître changé).
///
/// Aucune de ces causes n'est distinguable de l'extérieur (un tag GCM invalide
/// dans les trois cas) : l'appelant traite l'échec comme « clé indisponible
/// sur cet appareil » et retombe sur le QR de partage.
class GroupKeySealException implements Exception {
  const GroupKeySealException(this.message);

  final String message;

  @override
  String toString() => 'GroupKeySealException: $message';
}

/// `K_g` scellée pour les **autres appareils du même compte**.
///
/// ## Pourquoi
///
/// La clé d'un groupe de partage arrive par QR/code, hors serveur : c'est ce
/// qui garantit que le serveur ne peut rien lire du coffre partagé. Revers de
/// la médaille, un utilisateur devait rescanner le QR sur **chacun** de ses
/// appareils. Un sceau règle ça sans rien donner au serveur : un appareil qui
/// possède déjà `K_g` dépose sur le serveur une copie **chiffrée de bout en
/// bout**, que ses autres appareils — ceux qui savent ouvrir le coffre
/// personnel — peuvent desceller.
///
/// ## Clé de scellement
///
/// Le matériel de clé est la **clé KDF du coffre personnel déverrouillé**
/// (sortie Argon2 du mot de passe maître, `UnlockedVault.cachedKey
/// .transformedKey`) :
///
/// - elle est identique sur tous les appareils du compte (même coffre, même
///   mot de passe maître) et n'existe que là ;
/// - elle est déjà dérivée au déverrouillage : aucun KDF supplémentaire, donc
///   aucun coût sur mobile ;
/// - aucun secret nouveau n'est introduit : qui peut ouvrir le coffre
///   personnel peut desceller, et le serveur — qui ne voit jamais cette clé —
///   n'apprend rien.
///
/// Elle n'est **jamais** utilisée directement : `KEK = HKDF-SHA256(ikm: clé
/// KDF, salt: sel du sceau, info: 'mp/group-key-seal/v1')`, pour la séparer
/// des autres usages de la clé du coffre. Le sel est aléatoire par sceau et
/// stocké dans le blob.
///
/// Un changement de mot de passe maître invalide les sceaux existants (la clé
/// KDF change) : ils sont rescellés au prochain passage sur chaque groupe, et
/// en attendant un appareil qui n'a pas la clé retombe sur le QR.
///
/// ## Format (`MPGK`, version 1, taille fixe [blobLength])
///
/// ```
/// 'MPGK'(4) || version(1) || sel(16) || nonce(12) || AES-256-GCM(code) || tag(16)
/// ```
///
/// Le clair est le **code de partage base32** ([GroupKeyCode.encode]) et non
/// les octets bruts : le descellement repasse par [GroupKeyCode.decode], donc
/// par sa vérification de CRC — un blob tronqué ou d'un autre format est
/// rejeté comme tel, pas seulement par le tag GCM. L'en-tête
/// (`'MPGK' || version || sel`) est lié en **AAD** : un en-tête recollé sur un
/// autre ciphertext (ou un sel substitué) invalide le tag.
class GroupKeySeal {
  GroupKeySeal._();

  static const List<int> _magic = [0x4D, 0x50, 0x47, 0x4B]; // 'MPGK'

  /// Version du format (1 octet dans le blob).
  static const int version = 1;

  /// Longueur du sel de dérivation de `KEK`.
  static const int saltLength = 16;

  /// `'MPGK' || version || sel` — lié en AAD du GCM.
  static const int _headerLen = 4 + 1 + saltLength;

  /// Longueur du clair : le code de partage base32 ([GroupKeyCode]).
  static const int _codeLength = 69;

  /// Taille exacte d'un sceau ([blobLength] octets) — borne utile côté
  /// serveur, qui ne stocke qu'un blob opaque.
  static const int blobLength =
      _headerLen + AesGcm.nonceLength + _codeLength + AesGcm.tagLength;

  /// Contexte HKDF (séparation de domaine : cette clé ne sert qu'ici).
  static final Uint8List _info = utf8.encode('mp/group-key-seal/v1');

  /// Scelle [code] avec [vaultKey] (clé KDF du coffre personnel déverrouillé).
  ///
  /// Renvoie un blob de [blobLength] octets, non déterministe (sel et nonce
  /// frais) : deux sceaux de la même clé diffèrent, ce qui interdit de les
  /// comparer pour savoir si deux comptes partagent un groupe.
  static Uint8List seal(
    GroupKeyCode code,
    Uint8List vaultKey, {
    Random? random,
  }) {
    _checkVaultKey(vaultKey);
    final rng = random ?? Random.secure();
    final blob = Uint8List(blobLength);
    blob.setRange(0, 4, _magic);
    blob[4] = version;
    for (var i = 0; i < saltLength; i++) {
      blob[_headerLen - saltLength + i] = rng.nextInt(256);
    }
    final nonce = Uint8List(AesGcm.nonceLength);
    for (var i = 0; i < nonce.length; i++) {
      nonce[i] = rng.nextInt(256);
    }
    blob.setRange(_headerLen, _headerLen + nonce.length, nonce);

    final header = Uint8List.sublistView(blob, 0, _headerLen);
    final sealed = AesGcm.encrypt(
      _kek(vaultKey, header),
      nonce,
      ascii.encode(code.encode()),
      aad: header,
    );
    blob.setRange(_headerLen + nonce.length, blobLength, sealed);
    return blob;
  }

  /// Descelle [blob] avec [vaultKey] et retrouve le [GroupKeyCode].
  ///
  /// Lève [GroupKeySealException] si le format est inconnu, si le blob n'a pas
  /// la taille attendue, ou si le tag GCM ne valide pas (mauvaise clé, blob
  /// altéré).
  static GroupKeyCode unseal(Uint8List blob, Uint8List vaultKey) {
    _checkVaultKey(vaultKey);
    if (blob.length != blobLength) {
      throw GroupKeySealException(
        'invalid seal length: ${blob.length}, expected $blobLength',
      );
    }
    for (var i = 0; i < _magic.length; i++) {
      if (blob[i] != _magic[i]) {
        throw const GroupKeySealException('invalid seal: bad magic');
      }
    }
    if (blob[4] != version) {
      throw GroupKeySealException('unsupported seal version ${blob[4]}');
    }
    final header = Uint8List.sublistView(blob, 0, _headerLen);
    final nonce = Uint8List.sublistView(
      blob,
      _headerLen,
      _headerLen + AesGcm.nonceLength,
    );
    final sealed = Uint8List.sublistView(blob, _headerLen + AesGcm.nonceLength);
    final Uint8List clear;
    try {
      clear = AesGcm.decrypt(_kek(vaultKey, header), nonce, sealed,
          aad: header);
    } on InvalidCipherTextException {
      // Même message quelle que soit la cause (clé différente, blob modifié,
      // en-tête recollé) : le tag GCM ne les distingue pas non plus.
      throw const GroupKeySealException('seal authentication failed');
    }
    final GroupKeyCode code;
    try {
      code = GroupKeyCode.decode(ascii.decode(clear));
    } on FormatException catch (e) {
      throw GroupKeySealException('seal payload unreadable: ${e.message}');
    }
    return code;
  }

  /// `KEK` du sceau : HKDF-SHA256 sur la clé du coffre, avec le sel du blob.
  static Uint8List _kek(Uint8List vaultKey, Uint8List header) => Hkdf.derive(
        ikm: vaultKey,
        salt: Uint8List.sublistView(header, _headerLen - saltLength),
        info: _info,
      );

  static void _checkVaultKey(Uint8List vaultKey) {
    if (vaultKey.length < 32) {
      throw ArgumentError.value(
        vaultKey.length,
        'vaultKey',
        'the vault KDF key must be at least 32 bytes',
      );
    }
  }
}
