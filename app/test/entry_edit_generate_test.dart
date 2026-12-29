import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_edit_screen.dart';

import 'support/fast_config.dart';
import 'support/pump.dart';

/// Le bouton « Générer » du formulaire d'entrée écrase le mot de passe
/// existant : en édition, un dialogue de confirmation doit le demander pour
/// ne pas effacer un mot de passe d'un simple clic. En création (ou champ
/// vide), rien à perdre — pas de dialogue.
void main() {
  /// Le TextField dont l'étiquette est « Mot de passe ».
  Finder passwordField() {
    return find.byWidgetPredicate(
      (w) => w is TextField &&
          w.decoration?.labelText == 'Mot de passe',
    );
  }

  String passwordText(WidgetTester tester) {
    return tester.widget<TextField>(passwordField()).controller!.text;
  }

  Future<void> pumpEdit(
    WidgetTester tester, {
    Entry? entry,
  }) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<VaultController>.value(
        value: VaultController(),
        child: testApp(EntryEditScreen(entry: entry)),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('génération de mot de passe', () {
    testWidgets(
      'édition : confirmation avant d\'écraser le mot de passe existant',
      (tester) async {
        final vault = await VaultFile.create('master', config: fastConfig);
        final entry = vault.rootGroup.createEntry()
          ..title = 'GitHub'
          ..password = 'ancien-mot-de-passe';
        await pumpEdit(tester, entry: entry);

        await tester.tap(find.byIcon(Icons.auto_awesome));
        await tester.pumpAndSettle();

        // Le dialogue de confirmation s'ouvre…
        expect(find.text('Remplacer le mot de passe ?'), findsOneWidget);
        // …et le mot de passe n'est PAS encore écrasé.
        expect(passwordText(tester), 'ancien-mot-de-passe');

        // « Annuler » : rien ne change.
        await tester.tap(find.text('Annuler'));
        await tester.pumpAndSettle();
        expect(passwordText(tester), 'ancien-mot-de-passe');

        // Nouvelle tentative, cette fois confirmée : le champ est remplacé.
        await tester.tap(find.byIcon(Icons.auto_awesome));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Générer'));
        await tester.pumpAndSettle();
        final generated = passwordText(tester);
        expect(generated, isNot('ancien-mot-de-passe'));
        expect(generated, isNotEmpty);
      },
    );

    testWidgets('création : pas de confirmation, remplissage direct', (
      tester,
    ) async {
      await pumpEdit(tester);

      await tester.tap(find.byIcon(Icons.auto_awesome));
      await tester.pumpAndSettle();

      expect(find.text('Remplacer le mot de passe ?'), findsNothing);
      expect(passwordText(tester), isNotEmpty);
    });

    testWidgets(
      'édition, champ vidé par l\'utilisateur : pas de confirmation',
      (tester) async {
        final vault = await VaultFile.create('master', config: fastConfig);
        final entry = vault.rootGroup.createEntry()
          ..title = 'GitHub'
          ..password = 'ancien-mot-de-passe';
        await pumpEdit(tester, entry: entry);

        // L'utilisateur a déjà effacé le mot de passe : rien à perdre.
        await tester.enterText(passwordField(), '');
        await tester.pumpAndSettle();
        expect(passwordText(tester), isEmpty);

        await tester.tap(find.byIcon(Icons.auto_awesome));
        await tester.pumpAndSettle();

        expect(find.text('Remplacer le mot de passe ?'), findsNothing);
        expect(passwordText(tester), isNotEmpty);
      },
    );
  });
}
