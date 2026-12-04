import 'package:magicpassword_core/magicpassword_core.dart';

/// KDF allégé pour les tests.
///
/// 16 Mio de mémoire pour Argon2d au lieu des 128 Mio par défaut : c'est le
/// même chemin de code, seule la mémoire change — mais un fichier de test qui
/// ouvre une vingtaine de coffres ne passe pas son temps à dériver Argon2.
///
/// La valeur vit ici pour qu'un fichier ne diverge pas silencieusement des
/// autres : deux tests qui ne montent pas le même KDF ne comparent plus la
/// même chose.
const VaultConfig fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);