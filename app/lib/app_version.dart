/// Version de l'app, affichée dans l'écran « À propos ».
///
/// Doit rester en phase avec la `version` de `pubspec.yaml` : un test
/// (`test/app_version_test.dart`) le vérifie à chaque CI, donc un décalage
/// casse le build plutôt que de passer inaperçu.
const String kAppVersion = '0.9.24';
