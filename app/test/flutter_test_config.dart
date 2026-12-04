import 'dart:async';

import 'package:magicpassword_core/magicpassword_core.dart';

/// Configuration globale de la suite de tests de l'app (chargée par
/// `flutter test` avant chaque fichier de `app/test/`).
///
/// [VaultFile] exécute le KDF (Argon2d, ≈1 s aux paramètres par défaut) et le
/// chiffrement d'enveloppe dans un isolate de travail, pour ne jamais bloquer
/// l'isolate UI. C'est le bon comportement en production, mais il est
/// incompatible avec `testWidgets` : le corps d'un test de widget tourne dans
/// une zone `FakeAsync`, où les messages d'isolate — pompés par la boucle
/// d'événements **réelle** — n'arrivent jamais. Tout `await VaultFile.create()`
/// ou `VaultFile.open()` y resterait pendu, et le test échouerait en « did not
/// complete » au bout de plusieurs minutes.
///
/// On force donc le calcul synchrone ici : les tests de widgets restent rapides
/// et déterministes. Le chemin d'isolate (le vrai code de production) est
/// couvert par `core/test/vault_isolate_test.dart`, qui tourne sous `dart test`
/// sans zone `FakeAsync`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  VaultFile.debugRunOnCallerIsolate = true;
  await testMain();
}
