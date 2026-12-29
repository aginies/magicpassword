/// Emplacement par défaut du coffre — pur Dart, sans Flutter.
///
/// Même convention que l'app (`linuxDataDirFrom` de
/// `app/lib/storage/vault_storage_io.dart`), dupliquée ici pour que le CLI
/// (et tout embeddeur sans Flutter) retrouve **le même** coffre que l'app
/// desktop sans dépendre du paquet app.
///
/// ## Hors Linux : approximation assumée sur macOS seulement
///
/// Sous Linux l'emplacement est **normalisé** (XDG Base Directory) et unique.
/// Sous Windows également : `%LOCALAPPDATA%\magicpassword`, lu directement
/// depuis l'environnement — le CLI le retrouve donc **exactement** comme l'app
/// (qui applique la même règle, voir `windowsDataDirFrom` de
/// `app/lib/storage/vault_storage_io.dart`).
///
/// Sous macOS, l'app résout son dossier via `path_provider` →
/// `getApplicationDocumentsDirectory()` : le coffre y vit directement dans
/// `~/Documents`, sans sous-répertoire `magicpassword/`. Un CLI en Dart pur
/// n'a ni `path_provider` ni l'appel Win32/Cocoa derrière
/// (`SHGetKnownFolderPath`, GUID `FOLDERID_Documents`) : il ne peut que
/// *deviner*. Sur Windows la devinette ne sert plus qu'aux coffres **hérités**
/// laissés dans `%USERPROFILE%\Documents` (l'app les migre vers LOCALAPPDATA,
/// mais un CLI en avance sur la migration doit les retrouver), et elle échoue
/// quand Documents est **redirigé** — OneDrive, stratégie de domaine,
/// internationalisation du nom du dossier. D'où :
///
///   - [defaultVaultPaths] renvoie une **liste** d'emplacements par ordre de
///     priorité plutôt qu'un seul chemin, pour couvrir les cas plausibles ;
///   - `MAGICPASSWORD_VAULT` (ou `--vault`) reste l'échappatoire — c'est déjà
///     ce que l'app honore (`vaultPathFromArgs`), donc le CLI l'honore aussi ;
///   - un message d'erreur qui énumère les chemins essayés vaut mieux qu'un
///     « vault not found » sur un chemin que l'utilisateur ne connaît pas.
library;

/// Nom du fichier de coffre, partout.
const vaultFileName = 'magicpassword.mpvault';

/// Plateforme du processus.
///
/// **Injectée**, jamais lue depuis `dart:io` : la résolution reste une fonction
/// pure, testable depuis n'importe quel OS (la CI et les développeurs testent
/// sous Linux des chemins Windows/macOS).
enum VaultPlatform { linux, windows, macOS, other }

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
///
/// **Linux uniquement** (sémantique XDG historique) : sur une autre plateforme
/// utiliser [defaultVaultPaths], qui prend la plateforme en compte.
String? defaultVaultPath(Map<String, String> env) {
  final dir = linuxDataDirFrom(env);
  return dir == null ? null : _joinPosix(dir, vaultFileName);
}

// ── Windows ────────────────────────────────────────────────────────────────
//
// Les helpers `_…DirFrom` ci-dessous sont **privés** : ils ne servent qu'à
// [defaultVaultPaths], qui expose déjà la liste prête. Un appelant n'a rien à
// composer lui-même — et garder ces noms hors de l'API publique évite qu'ils
// deviennent un contrat (ils dépendent de variables d'environnement, pas du
// dossier Known Folder réel).

/// Dossier « Documents » de l'utilisateur sous Windows, deviné à partir de
/// `%USERPROFILE%` — **pas** le dossier connu réel (voir le doc de la
/// bibliothèque). `null` si `%USERPROFILE%` est absent.
String? _windowsDocumentsDirFrom(Map<String, String> env) {
  final profile = _nonEmpty(env['USERPROFILE']);
  if (profile == null) return null;
  return _joinWindows(profile, 'Documents');
}

/// Dossier « Documents » **redirigé** par OneDrive, si la variable existe.
///
/// La redirection OneDrive est le cas de redirection le plus courant sous
/// Windows : sans ce candidat, un coffre ouvert par l'app (qui interroge le
/// dossier Known Folder et obtient donc le chemin redirigé) serait introuvable.
String? _windowsOneDriveDocumentsDirFrom(Map<String, String> env) {
  // Les deux noms coexistent selon les versions de OneDrive.
  for (final key in const ['ONEDRIVE', 'ONEDRIVECONSUMER']) {
    final root = _nonEmpty(env[key]);
    if (root != null) return _joinWindows(root, 'Documents');
  }
  return null;
}

/// Emplacement « propre » d'une application Windows :
/// `%LOCALAPPDATA%\magicpassword`.
///
/// C'est **là où l'app dépose le coffre aujourd'hui** (Documents est un
/// dossier utilisateur — cloud OneDrive, sauvegardes, partage, « Controlled
/// folder access » — où un blob chiffré n'a rien à faire et où l'écriture
/// échoue sous Windows ; l'app Linux a déjà quitté Documents pour la même
/// raison). Ce candidat est donc **le premier**.
String? _windowsAppDataDirFrom(Map<String, String> env) {
  final base = _nonEmpty(env['LOCALAPPDATA']);
  if (base == null) return null;
  return _joinWindows(base, 'magicpassword');
}

// ── macOS ──────────────────────────────────────────────────────────────────

/// Dossier « Documents » de l'utilisateur sous macOS (`~/Documents`).
String? _macOSDocumentsDirFrom(Map<String, String> env) {
  final home = _absoluteHome(env);
  if (home == null) return null;
  return _joinPosix(home, 'Documents');
}

/// Emplacement « propre » d'une application macOS :
/// `~/Library/Application Support/magicpassword`.
String? _macOSAppSupportDirFrom(Map<String, String> env) {
  final home = _absoluteHome(env);
  if (home == null) return null;
  return _joinPosix(
    _joinPosix(_joinPosix(home, 'Library'), 'Application Support'),
    'magicpassword',
  );
}

String? _absoluteHome(Map<String, String> env) {
  final home = _nonEmpty(env['HOME']);
  if (home == null || !_isPosixAbsolute(home)) return null;
  return home;
}

String? _nonEmpty(String? value) {
  if (value == null) return null;
  final v = value.trim();
  return v.isEmpty ? null : v;
}

String _joinWindows(String a, String b) =>
    '${a.endsWith(r'\') ? a.substring(0, a.length - 1) : a}\\$b';

// ── Résolution ─────────────────────────────────────────────────────────────

/// Emplacements par défaut du coffre pour [env] sur [platform], **par ordre de
/// priorité** — le premier existant gagne (voir l'appelant).
///
/// Ordre : l'endroit où l'app dépose *aujourd'hui* le coffre d'abord, puis les
/// emplacements plausibles ensuite. Listée vide quand la plateforme est
/// inconnue ou que l'environnement ne permet rien (pas de HOME, etc.) :
/// l'appelant doit alors exiger `--vault`.
///
/// Doublons retirés, ordre conservé.
List<String> defaultVaultPaths(
  Map<String, String> env, {
  required VaultPlatform platform,
}) {
  final out = <String>[];
  void add(String? path) {
    if (path != null && path.isNotEmpty && !out.contains(path)) {
      out.add(path);
    }
  }

  // Séparateur du chemin **final** (dossier → fichier) : POSIX partout sauf
  // Windows. Les dossiers intermédiaires viennent de leurs propres helpers,
  // déjà cohérents avec leur plateforme.
  final sep = platform == VaultPlatform.windows ? r'\' : '/';
  String? file(String? dir) =>
      dir == null ? null : '$dir$sep$vaultFileName';

  switch (platform) {
    case VaultPlatform.linux:
      // Un seul emplacement normalisé : pas de candidat à départager.
      add(defaultVaultPath(env));

    case VaultPlatform.windows:
      add(file(_windowsAppDataDirFrom(env))); // où l'app dépose aujourd'hui
      add(file(_windowsDocumentsDirFrom(env))); // historique (coffre hérité)
      add(file(_windowsOneDriveDocumentsDirFrom(env))); // Documents redirigé

    case VaultPlatform.macOS:
      add(file(_macOSDocumentsDirFrom(env))); // où l'app est aujourd'hui
      add(file(_macOSAppSupportDirFrom(env))); // emplacement « propre »

    case VaultPlatform.other:
      break;
  }
  return out;
}

/// Étend un `~` en tête de [path] avec le `$HOME` de [env] (le shell ne le fait
/// pas pour une variable d'environnement). `~` seul → le dossier HOME.
///
/// Retourne [path] tel quel si aucun HOME n'est résolvable : on ne devine pas.
String expandTilde(String path, Map<String, String> env) {
  final trimmed = path.trim();
  if (trimmed != '~' && !trimmed.startsWith('~/')) return path;
  final home = _nonEmpty(env['HOME']);
  if (home == null) return path;
  final homeNoSlash =
      home.endsWith('/') ? home.substring(0, home.length - 1) : home;
  return trimmed == '~' ? homeNoSlash : '$homeNoSlash${trimmed.substring(1)}';
}