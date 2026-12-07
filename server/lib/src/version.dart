/// Version du serveur, affichée par l'option `--version`.
///
/// Doit rester en phase avec la `version` de `pubspec.yaml` : un test
/// (`test/version_test.dart`) le vérifie à chaque CI, donc un décalage
/// casse le build plutôt que de passer inaperçu.
const String kServerVersion = '0.9.22';
