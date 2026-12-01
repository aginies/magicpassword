import 'dart:typed_data';

import 'package:kdbx/src/credentials/keyfile.dart';
import 'package:kdbx/src/crypto/protected_value.dart';
import 'package:kdbx/src/internal/extension_utils.dart';

abstract class CredentialsPart {
  Uint8List getBinary();
}

abstract class Credentials {
  factory Credentials(ProtectedValue password) =>
      Credentials.composite(password, null); //PasswordCredentials(password);
  factory Credentials.composite(ProtectedValue? password, Uint8List? keyFile) =>
      KeyFileComposite(
        password: password?.let((that) => PasswordCredentials(that)),
        keyFile: keyFile == null ? null : KeyFileCredentials(keyFile),
      );

  factory Credentials.fromHash(Uint8List hash) => HashCredentials(hash);

  /// The composite hash, which is the input to the key derivation function.
  ///
  /// May throw [UnsupportedError]: an implementation is allowed to carry the
  /// KDF *output* instead, and the input cannot be recovered from it. The one
  /// in this package that does is [TransformedKeyCredentials]. Callers that
  /// hash, cache or log credentials generically should be prepared for that,
  /// or check the type first.
  Uint8List getHash();

  /// The composite key — the input to the key derivation function — per the
  /// KDBX3/KDBX4 spec (KeePass 2.x `CompositeKey.CreateRawCompositeKey32`):
  ///
  /// ```
  /// passwordKeyData = SHA-256(passwordBytes)
  /// keyFileKeyData  = key file KeyData (see below)
  /// compositeKey    = SHA-256(concatenation of the present KeyData values)
  /// ```
  ///
  /// `keyFileKeyData` is what KeePass 2.x `KcpKeyFile.LoadKeyFile` yields: for
  /// an XML (`.keyx`) key file the decoded key bytes, for a file of exactly 32
  /// bytes those bytes, for a 64-byte hex key file the decoded hex bytes, and
  /// otherwise `SHA-256(fileBytes)`. It is *not* hashed a second time, so a
  /// key file holding a decoded key contributes those 32 bytes directly.
  /// [KeyFileCredentials.getBinary] returns exactly this `KeyData`.
  ///
  /// The header's TransformSeed field is *not* part of this value: it is the
  /// AES-KDF seed, applied by the key derivation function itself.
  ///
  /// Credentials that carry a precomputed composite hash
  /// ([HashCredentials]) return it unchanged; credentials that carry the KDF
  /// *output* ([TransformedKeyCredentials], [CachedKeyCredentials]) throw
  /// [UnsupportedError], as the KDF is skipped for them.
  Uint8List compositeKey();
}

class PasswordCredentials implements CredentialsPart {
  PasswordCredentials(this._password);

  final ProtectedValue _password;

  @override
  Uint8List getBinary() {
    return _password.hash;
  }
}

class HashCredentials implements Credentials {
  HashCredentials(this.hash);

  final Uint8List hash;

  @override
  Uint8List getHash() => hash;

  /// The hash is already the composite key; nothing further is derived from
  /// it.
  @override
  Uint8List compositeKey() => hash;
}

/// Credentials which carry the key material produced *by* the key derivation
/// function, instead of the input to it.
///
/// Opening or saving a file with these skips the KDF (Argon2 / AES-KDF)
/// entirely. That makes kdbx usable in memory constrained environments — an
/// iOS AutoFill extension is capped at roughly 120 MB, well below what Argon2
/// at common KeePass settings needs.
///
/// The key is only valid for the exact KDF parameters it was derived from.
/// [KdbxHeader.generateSalts] rotates the KDF salt on every save, so a stored
/// transformed key goes stale as soon as the file is written — by this
/// application or by any other. [kdfFingerprint] captures the parameters it
/// belongs to; opening a file whose fingerprint differs throws
/// [KdbxTransformedKeyStaleException] rather than reporting a wrong password.
///
/// Obtain one from [KdbxFile.transformedKeyCredentials] after a regular open
/// or save. Only KDBX4 files are supported.
class TransformedKeyCredentials implements Credentials {
  TransformedKeyCredentials({
    required this.transformedKey,
    required this.kdfFingerprint,
  }) {
    // Checked here rather than on use. A short key throws a RangeError from
    // inside the key/seed concatenation, and a long one is worse: it derives
    // the wrong cipher key and surfaces as a decryption failure, which reads
    // like a wrong password. The assert on the concatenated length is no help
    // in release builds.
    if (transformedKey.length != _transformedKeyLength) {
      throw ArgumentError.value(
        transformedKey.length,
        'transformedKey',
        'A transformed key is the $_transformedKeyLength byte output of the '
            'key derivation function; got a length of',
      );
    }
  }

  static const _transformedKeyLength = 32;

  /// The 32 byte output of the key derivation function.
  final Uint8List transformedKey;

  /// Fingerprint of the KDF parameters [transformedKey] was derived from,
  /// as produced by [KdbxFile.kdfFingerprint].
  final String kdfFingerprint;

  /// Always throws — the composite hash is the KDF *input* and cannot be
  /// recovered from its output. Nothing on the KDBX4 read or write path needs
  /// it once a transformed key is available.
  @override
  Uint8List getHash() => throw UnsupportedError(
    'TransformedKeyCredentials carries a post-KDF key, '
    'the composite hash is not recoverable from it.',
  );

  @override
  Uint8List compositeKey() => throw UnsupportedError(
    'TransformedKeyCredentials carries a post-KDF key, '
    'the composite key is not recoverable from it.',
  );
}

/// Credentials which carry the KDF *output* and may be used for both reading
/// and saving.
///
/// Fork addition (MagicPassword): unlike [TransformedKeyCredentials], files
/// opened with these credentials can be saved again. The price is that the
/// KDF salt is *not* rotated on save, so the fingerprint stays valid and the
/// cached key remains usable. The master seed and the inner random stream key
/// are still rotated on every save, so each saved file uses a fresh cipher
/// key.
///
/// Obtain one from [KdbxFile.transformedKeyCredentials] after a regular open
/// or save, keeping the key while the vault stays unlocked in memory.
class CachedKeyCredentials implements Credentials {
  CachedKeyCredentials({
    required this.transformedKey,
    required this.kdfFingerprint,
  }) {
    if (transformedKey.length != 32) {
      throw ArgumentError.value(
        transformedKey.length,
        'transformedKey',
        'A cached key is the 32 byte output of the key derivation function; '
            'got a length of',
      );
    }
  }

  /// The 32 byte output of the key derivation function.
  final Uint8List transformedKey;

  /// Fingerprint of the KDF parameters [transformedKey] was derived from,
  /// as produced by [KdbxFile.kdfFingerprint].
  final String kdfFingerprint;

  @override
  Uint8List getHash() => throw UnsupportedError(
    'CachedKeyCredentials carries a post-KDF key, '
    'the composite hash is not recoverable from it.',
  );

  @override
  Uint8List compositeKey() => throw UnsupportedError(
    'CachedKeyCredentials carries a post-KDF key, '
    'the composite key is not recoverable from it.',
  );
}
