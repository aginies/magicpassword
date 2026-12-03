import 'dart:convert';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'vault_storage_base.dart';

/// Implémentation navigateur : `localStorage`.
///
/// Le coffre y reste **chiffré** (mêmes octets que sur disque) — stocker le
/// blob chiffré dans `localStorage` n'expose rien de plus que le fichier local.
/// Une seule origine = un seul coffre ; la clé est donc fixe.
VaultStorage createVaultStorage() => _WebVaultStorage();

const String _storageKey = 'magicpassword.vault';

class _WebVaultStorage implements VaultStorage {
  @override
  Future<void> init() async {
    // Rien à préparer : pas de système de fichiers dans le navigateur.
  }

  @override
  String get defaultVaultPath => 'magicpassword.mpvault';

  @override
  bool exists(String path) =>
      web.window.localStorage.getItem(_storageKey) != null;

  @override
  Uint8List readBytes(String path) {
    final encoded = web.window.localStorage.getItem(_storageKey);
    if (encoded == null) {
      throw StateError('coffre introuvable dans le stockage du navigateur');
    }
    return base64Decode(encoded);
  }

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {
    web.window.localStorage.setItem(_storageKey, base64Encode(bytes));
  }

  @override
  Future<void> delete(String path) async {
    web.window.localStorage.removeItem(_storageKey);
  }
}
