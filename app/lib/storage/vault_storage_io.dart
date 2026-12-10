import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'vault_storage_base.dart';

/// Nom du fichier du coffre.
const vaultFileName = 'magicpassword.mpvault';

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
    // Sous Linux le coffre vit dans le dossier de données de l'app
    // (`~/.local/share/magicpassword`), pas dans `~/Documents` : Documents est
    // un dossier *utilisateur* (cloud, sauvegardes, partage) où un blob
    // chiffré n'a rien à faire, et path_provider y résolvait
    // `getApplicationDocumentsDirectory()` — il créait même un `~/Documents`
    // vide quand il n'existait pas.
    //
    // Ailleurs (Android/iOS/Windows/macOS) on garde le comportement
    // historique : le répertoire Documents de l'application.
    final candidates = <String>[
      if (Platform.isLinux) ?linuxDataDirFrom(Platform.environment),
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

  /// Ancien emplacement du coffre (<= 0.9.5 sous Linux) : le répertoire
  /// Documents de l'utilisateur. `null` s'il n'est pas résolvable.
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
    final file = File(path);
    // Le mode ne se change qu'à la création : les écritures suivantes
    // conservent celui déjà en place — et inutile de relancer un processus
    // à chaque enregistrement.
    final isNew = !file.existsSync();
    await file.writeAsBytes(bytes, flush: true);
    if (isNew) restrictVaultFilePermissions(path);
  }

  @override
  Future<void> delete(String path) async {
    final file = File(path);
    if (file.existsSync()) await file.delete();
  }
}
