/// Emplacement par défaut du coffre — pur Dart, sans Flutter.
///
/// Même convention que l'app (`linuxDataDirFrom` de
/// `app/lib/storage/vault_storage_io.dart`), dupliquée ici pour que le CLI
/// (et tout embeddeur sans Flutter) retrouve **le même** coffre que l'app
/// desktop sans dépendre du paquet app.
library;

/// Nom du fichier de coffre, partout.
const vaultFileName = 'magicpassword.mpvault';

/// Dossier de données de l'app sous Linux, selon la XDG Base Directory
/// Specification : `$XDG_DATA_HOME/magicpassword` (défaut
/// `~/.local/share/magicpassword`).
///
/// [XDG_DATA_HOME] relatif est ignoré (la spec l'interdit) ; `null` si HOME
/// manque ou n'est pas absolu. Les chemins sont assemblés avec le contexte
/// **POSIX** (spécification Unix).
String? linuxDataDirFrom(Map<String, String> env) {
  const appDir = 'magicpassword';
  final xdgDataHome = env['XDG_DATA_HOME'];
  if (xdgDataHome != null && xdgDataHome.isNotEmpty) {
    if (_isPosixAbsolute(xdgDataHome)) {
      return _joinPosix(xdgDataHome, appDir);
    }
  }
  final home = env['HOME'];
  if (home == null || home.isEmpty || !_isPosixAbsolute(home)) return null;
  return _joinPosix(_joinPosix(_joinPosix(home, '.local'), 'share'), appDir);
}

bool _isPosixAbsolute(String path) => path.startsWith('/');

String _joinPosix(String a, String b) => '$a/$b';

/// Chemin par défaut du coffre pour l'environnement [env] (clés XDG_DATA_HOME
/// et HOME), ou `null` si impossible à déterminer.
String? defaultVaultPath(Map<String, String> env) {
  final dir = linuxDataDirFrom(env);
  return dir == null ? null : _joinPosix(dir, vaultFileName);
}