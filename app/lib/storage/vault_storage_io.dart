import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'vault_storage_base.dart';

/// Nom du fichier du coffre.
const vaultFileName = 'magicpassword.mpvault';

/// Nombre de sauvegardes locales conservées à côté du coffre.
///
/// Les utilisateurs sans synchronisation n'ont aucune autre file de
/// sécurité : le serveur garde un historique append-only, mais un coffre
/// non synchronisé n'en a pas. Cinq copies tournantes couvrent les derniers
/// états sans multiplier le disque.
const vaultBackupCount = 5;

/// Chemin de la sauvegarde [age] (1 = la plus récente) du coffre
/// [vaultPath].
///
/// Le nom est volontairement distinct de [vaultFileName] : la migration
/// héritée ([moveVaultFile]) ne déplace que le coffre exact, jamais ses
/// sauvegardes ; et aucun autre code ne « voit » ces fichiers — l'export CSV
/// est construit en mémoire, `defaultVaultPaths` est une fonction pure des
/// variables d'environnement, et rien ne liste le répertoire du coffre.
String vaultBackupPath(String vaultPath, int age) => '$vaultPath.bak-$age';

/// Fait tourner les sauvegardes locales après une écriture réussie de
/// [vaultPath] : la copie courante devient la plus récente (`.bak-1`),
/// chaque sauvegarde vieillit d'un cran, et celle qui dépasse
/// [vaultBackupCount] est supprimée.
///
/// Lève si le disque refuse : c'est au caller de décider de l'importance
/// (l'app l'enveloppe en best-effort — voir [VaultStorage.writeBytes]).
Future<void> rotateVaultBackups(String vaultPath) async {
  // 1. La plus ancienne fait place.
  final oldest = File(vaultBackupPath(vaultPath, vaultBackupCount));
  if (oldest.existsSync()) oldest.deleteSync();
  // 2. Chaque sauvegarde vieillit d'un cran (de la plus vieille à la plus
  //    récente : chaque cible vient d'être libérée par l'itération
  //    précédente). Un cran manquant au milieu est simplement sauté.
  for (var age = vaultBackupCount - 1; age >= 1; age--) {
    final from = File(vaultBackupPath(vaultPath, age));
    if (from.existsSync()) {
      from.renameSync(vaultBackupPath(vaultPath, age + 1));
    }
  }
  // 3. L'état courant devient la sauvegarde la plus récente.
  final bytes = File(vaultPath).readAsBytesSync();
  await _atomicWriteFile(vaultBackupPath(vaultPath, 1), bytes);
}

/// Écrit [bytes] dans [path] de façon **atomique** : fichier temporaire dans
/// le même répertoire, `flush`, resserrement des droits, puis `rename` sur
/// [path].
///
/// Le coffre est un unique blob chiffré : une écriture in-place (`writeAsBytes`)
/// tronque d'abord la cible, donc un crash ou une coupure de courant en cours
/// d'écriture l'aurait perdu définitivement. Ici, un crash laisse au pire un
/// temporaire orphelin — la cible précédente reste intacte.
///
/// Le `rename` remplace une cible existante (POSIX : `rename(2)` ; Windows :
/// `MoveFileEx` avec `MOVEFILE_REPLACE_EXISTING` dans le SDK Dart) — le test
/// « réécrire ne relâche pas les droits » l'exerce en CI Windows.
///
/// Les droits du fichier final sont ceux du temporaire, qui naît sous l'umask
/// du processus : le resserrement a donc lieu **avant** le `rename`. C'est
/// aussi ce qui corrige, à la prochaine sauvegarde, un coffre hérité en 0644.
Future<void> _atomicWriteFile(String path, Uint8List bytes) async {
  final file = File(path);
  file.parent.createSync(recursive: true);
  // Nom unique : le compteur (incrémenté de façon synchrone, avant tout
  // `await`) sépare les écritures concurrentes du processus ; l'horloge et
  // l'aléatoire séparent les processus (dart:io n'expose pas le PID).
  final tmp = File(
    '$path.tmp-${_IoVaultStorage._tmpSeq++}-${DateTime.now().microsecondsSinceEpoch}-${_IoVaultStorage._random.nextInt(1 << 30)}',
  );
  try {
    await tmp.writeAsBytes(bytes, flush: true);
    restrictVaultFilePermissions(tmp.path);
    await tmp.rename(path);
  } catch (_) {
    try {
      tmp.deleteSync();
    } catch (_) {
      // Temporaire orphelin : chiffré, nom quasi unique, inoffensif.
    }
    rethrow;
  }
}

/// Sous-répertoire du coffre dans le dossier de données de l'utilisateur.
const _appDirName = 'magicpassword';

VaultStorage createVaultStorage() => _IoVaultStorage();

/// Restreint le coffre à son propriétaire (`chmod 0600`), **au mieux**.
///
/// Sans cela le fichier naît sous l'umask du processus (souvent `0022`, donc
/// `0644`) : un autre utilisateur de la machine pourrait lire le blob. Il est
/// chiffré, donc ce n'est pas une fuite — c'est de la défense en
/// profondeur, et un coffre qui n'attire pas l'attention.
///
/// `dart:io` n'expose aucun moyen de créer un fichier avec un mode donné ni
/// de le changer, d'où l'appel à `chmod`. « Au mieux » = jamais bloquant : un
/// échec (chmod absent, système de fichiers sans bits Unix) ne doit pas
/// empêcher d'enregistrer le coffre.
///
/// N'a d'effet que sur Linux/macOS. Ailleurs :
/// - Windows n'a pas de bits de permission POSIX ; les ACL sont héritées du
///   répertoire, et le Documents de l'application est déjà scopé utilisateur ;
/// - Android/iOS sandboxent l'app : personne d'autre ne lit son stockage.
void restrictVaultFilePermissions(String path) {
  if (!Platform.isLinux && !Platform.isMacOS) return;
  try {
    Process.runSync('chmod', ['0600', path]);
  } catch (_) {
    // chmod introuvable ou refusé : le coffre reste chiffré.
  }
}

/// Dossier de données de l'app sous Linux, selon la XDG Base Directory
/// Specification : `$XDG_DATA_HOME/magicpassword` (défaut
/// `~/.local/share/magicpassword`).
///
/// [XDG_DATA_HOME] relatif est ignoré (la spec l'interdit) ; `null` si HOME
/// manque ou n'est pas absolu.
///
/// Les chemins sont assemblés avec le contexte **POSIX** et non celui de
/// l'hôte : XDG est une spécification Unix, et cette fonction est aussi
/// exécutée là où Linux n'est pas la plateforme courante (tests unitaires sous
/// Windows, où `p.join` produirait `\data\alice\magicpassword`).
String? linuxDataDirFrom(Map<String, String> env) {
  final posix = p.posix;
  final xdgDataHome = env['XDG_DATA_HOME'];
  if (xdgDataHome != null &&
      xdgDataHome.isNotEmpty &&
      posix.isAbsolute(xdgDataHome)) {
    return posix.join(xdgDataHome, _appDirName);
  }
  final home = env['HOME'];
  if (home == null || home.isEmpty || !posix.isAbsolute(home)) return null;
  return posix.join(home, '.local', 'share', _appDirName);
}

/// Dossier de données de l'app sous Windows : `%LOCALAPPDATA%\magicpassword`.
///
/// C'est l'équivalent Windows du dossier XDG sous Linux : un dossier
/// *d'application* (local, hors sync cloud, hors sauvegardes) où un blob
/// chiffré a sa place. Documents n'en a pas : c'est un dossier *utilisateur*
/// — synchronisé par OneDrive, sauvegardé, soumis au « Controlled folder
/// access » de Defender (qui bloque l'écriture des applis non listées) —
/// précisément ce qui empêchait de créer/écrire le coffre par défaut sous
/// Windows (« OS Error : Access is denied » / « … is being used by another
/// process »). Même raison que le départ de `~/Documents` sous Linux.
///
/// `%LOCALAPPDATA%` manquant → `null` (l'appelant retombe sur Documents,
/// comportement historique). Chemins assemblés avec le contexte **Windows**
/// (testable hors Windows), comme [linuxDataDirFrom] avec POSIX.
String? windowsDataDirFrom(Map<String, String> env) {
  final localAppData = env['LOCALAPPDATA']?.trim();
  if (localAppData == null || localAppData.isEmpty) return null;
  return p.windows.join(localAppData, _appDirName);
}

/// Résout l'emplacement du coffre imposé par l'utilisateur : argument
/// `--vault <chemin>` / `--vault=<chemin>` (prioritaire), sinon la variable
/// d'environnement `MAGICPASSWORD_VAULT`. `null` si aucun (→ emplacement par
/// défaut). Un `~` en tête de chemin est étendu avec `HOME`.
///
/// Fonction pure (environnement injecté) pour les tests.
String? vaultPathFromArgs(List<String> args, Map<String, String> environment) {
  String? value;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--vault' || arg == '--vault-path') {
      if (i + 1 < args.length) value = args[++i];
    } else if (arg.startsWith('--vault=')) {
      value = arg.substring('--vault='.length);
    }
  }
  value = value?.trim();
  if (value == null || value.isEmpty) {
    value = environment['MAGICPASSWORD_VAULT']?.trim();
  }
  if (value == null || value.isEmpty) return null;

  // Expansion de `~` (le shell ne le fait pas pour la variable d'environnement).
  if (value == '~' || value.startsWith('~/')) {
    final home = environment['HOME'];
    if (home != null && home.isNotEmpty) {
      value = value == '~' ? home : '$home/${value.substring(2)}';
    }
  }
  return value;
}

/// Déplace le coffre hérité de [from] vers [to].
///
/// No-op (et `false`) si [from] est absent ou si [to] existe déjà : on
/// n'écrase jamais un coffre existant. Le répertoire cible est créé au besoin.
/// Renvoie `true` si le fichier a été déplacé.
bool moveVaultFile(String from, String to) {
  if (p.equals(from, to)) return false;
  final source = File(from);
  final target = File(to);
  if (!source.existsSync() || target.existsSync()) return false;
  try {
    target.parent.createSync(recursive: true);
  } catch (_) {
    return false;
  }
  try {
    // Même volume : simple renommage (atomique, conserve les droits). Le
    // renommage préserve le mode de la source — y compris un `0644` hérité
    // d'une version antérieure — donc on resserre après coup.
    source.renameSync(to);
    restrictVaultFilePermissions(to);
    return true;
  } on FileSystemException {
    // Volumes différents (EXDEV) : copie puis suppression de la source.
  }
  try {
    target.writeAsBytesSync(source.readAsBytesSync(), flush: true);
    // La copie repart de l'umask du processus et **oublie les droits de la
    // source** : sans cette ligne, déplacer le coffre entre deux volumes le
    // rendait lisible par les autres utilisateurs.
    restrictVaultFilePermissions(to);
  } catch (_) {
    return false;
  }
  try {
    source.deleteSync();
  } catch (_) {
    // Copie réussie : la source reste, sans conséquence pour le coffre.
  }
  return true;
}

/// Implémentation disque (desktop / mobile).
class _IoVaultStorage implements VaultStorage {
  String? _dir;
  String? _customPath;

  /// Compteur d'unicité des temporaires dans le processus (avec l'horloge et
  /// l'aléatoire, deux écritures concurrentes ne partagent jamais un nom).
  static int _tmpSeq = 0;

  static final Random _random = Random();

  @override
  Future<void> init({String? vaultPath}) async {
    // Emplacement imposé (`--vault` / MAGICPASSWORD_VAULT) : on crée le
    // répertoire parent et c'est tout — pas de résolution XDG ni de migration
    // héritée, l'utilisateur a choisi où vit son coffre.
    final custom = vaultPath?.trim();
    if (custom != null && custom.isNotEmpty) {
      _customPath = custom;
      try {
        Directory(p.dirname(custom)).createSync(recursive: true);
      } catch (_) {
        // Répertoire parent non créable : l'erreur remontera à la première
        // écriture (création du coffre), sans blocage du démarrage.
      }
      return;
    }
    // Le coffre vit dans le dossier de données de l'**application**, pas
    // dans Documents : Documents est un dossier *utilisateur* (cloud,
    // sauvegardes, partage) où un blob chiffré n'a rien à faire. Sous Linux :
    // `~/.local/share/magicpassword` (XDG). Sous Windows :
    // `%LOCALAPPDATA%\magicpassword`, hors sync OneDrive et hors « Controlled
    // folder access » de Defender — deux sources réelles d'« OS Error » à la
    // création/écriture du coffre par défaut dans Documents.
    //
    // Android/iOS/macOS gardent le comportement historique : le répertoire
    // Documents de l'application (sandbox de l'OS sur mobile).
    //
    // Documents reste candidat de **repli** (profil sans LOCALAPPDATA) et
    // sert de source à [_migrateLegacyVault] : un coffre resté dans l'ancien
    // emplacement est déplacé une fois vers le nouveau.
    final candidates = <String>[
      if (Platform.isLinux)
        ?linuxDataDirFrom(Platform.environment)
      else if (Platform.isWindows)
        ?windowsDataDirFrom(Platform.environment),
      ?await _documentsDirPath(),
      Directory.current.path,
    ];

    for (final dir in candidates) {
      try {
        Directory(dir).createSync(recursive: true);
        _dir = dir;
        break;
      } catch (_) {
        // Répertoire non créable → candidat suivant.
      }
    }
    _dir ??= Directory.current.path;

    await _migrateLegacyVault();
  }

  /// Ancien emplacement du coffre : le répertoire Documents de l'utilisateur.
  /// Sous Linux c'est l'emplacement d'avant 0.9.5 ; sous Windows c'est celui
  /// quitté au profit de `%LOCALAPPDATA%`. `null` s'il n'est pas résolvable.
  /// Sert aussi de candidat de repli dans [init].
  Future<String?> _documentsDirPath() async {
    try {
      return (await getApplicationDocumentsDirectory()).path;
    } catch (_) {
      // path_provider_linux >= 2.2 résout Documents via l'exécutable
      // `xdg-user-dir` (paquet xdg-user-dirs). S'il est absent,
      // getApplicationDocumentsDirectory() lève
      // MissingPlatformDirectoryException (aucun fallback ~/Documents,
      // contrairement aux versions antérieures). Repli ~/Documents, sans le
      // créer : on ne fabrique pas un dossier utilisateur.
      final home = Platform.environment['HOME'];
      if (home == null || home.isEmpty) return null;
      return p.join(home, 'Documents');
    }
  }

  /// Déplace un coffre resté dans Documents vers son emplacement actuel
  /// (`defaultVaultPath`), une seule fois : dès que la cible existe, plus rien
  /// ne bouge.
  Future<void> _migrateLegacyVault() async {
    final docs = await _documentsDirPath();
    if (docs == null) return;
    moveVaultFile(p.join(docs, vaultFileName), defaultVaultPath);
  }

  @override
  String get defaultVaultPath =>
      _customPath ?? p.join(_dir ?? Directory.current.path, vaultFileName);

  @override
  bool exists(String path) => File(path).existsSync();

  @override
  Uint8List readBytes(String path) =>
      Uint8List.fromList(File(path).readAsBytesSync());

  @override
  Future<void> writeBytes(String path, Uint8List bytes) async {
    await _atomicWriteFile(path, bytes);
    // Sauvegarde locale best-effort : c'est une protection, pas une
    // dépendance — un échec (disque presque plein, dossier en lecture
    // seule) ne doit pas faire échouer l'enregistrement qui vient de
    // réussir. L'échec est silencieux par design : aucun canal de
    // journaling ici, et l'utilisateur garde les sauvegardes antérieures.
    try {
      await rotateVaultBackups(path);
    } catch (_) {
      // Voir ci-dessus.
    }
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (file.existsSync()) await file.delete();
    // Les sauvegardes partent avec le coffre : « supprimer le coffre » doit
    // vraiment le supprimer, pas le laisser survivre en N copies.
    for (var age = 1; age <= vaultBackupCount; age++) {
      final backup = File(vaultBackupPath(path, age));
      if (backup.existsSync()) backup.deleteSync();
    }
  }
}
