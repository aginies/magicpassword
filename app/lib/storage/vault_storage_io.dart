import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'vault_storage_base.dart';

/// Implémentation disque (desktop / mobile).
VaultStorage createVaultStorage() => _IoVaultStorage();

class _IoVaultStorage implements VaultStorage {
  String? _dir;

  @override
  Future<void> init() async {
    try {
      _dir = (await getApplicationDocumentsDirectory()).path;
      return;
    } catch (_) {
      // Repli ci-dessous.
    }
    // path_provider_linux >= 2.2 résout le répertoire Documents via
    // l'exécutable `xdg-user-dir` (paquet xdg-user-dirs). S'il est absent,
    // getApplicationDocumentsDirectory() lève MissingPlatformDirectoryException
    // (aucun fallback ~/Documents, contrairement aux versions antérieures).
    // Repli : ~/Documents — le même endroit que xdg-user-dir aurait retourné —
    // créé si absent ; cwd en dernier recours (HOME indisponible ou
    // ~/Documents non créable).
    final home = Platform.environment['HOME'];
    if (home != null && home.isNotEmpty) {
      try {
        final docs = Directory(p.join(home, 'Documents'));
        if (!docs.existsSync()) docs.createSync(recursive: true);
        _dir = docs.path;
        return;
      } catch (_) {
        // ~/Documents inaccessible → cwd.
      }
    }
    _dir = Directory.current.path;
  }

  @override
  String get defaultVaultPath =>
      p.join(_dir ?? Directory.current.path, 'magicpassword.mpvault');

  @override
  bool exists(String path) => File(path).existsSync();

  @override
  Uint8List readBytes(String path) =>
      Uint8List.fromList(File(path).readAsBytesSync());

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {
    await File(path).writeAsBytes(bytes, flush: true);
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (file.existsSync()) await file.delete();
  }
}
