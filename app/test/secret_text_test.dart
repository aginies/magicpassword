import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/widgets/secret_text.dart';

/// KDF allégé pour des tests rapides (logique identique au défaut).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Enveloppe un écran dans un MaterialApp localisé (français par défaut).
/// `EntryDetailScreen` fournit son propre `Scaffold` (pas de scroll parent,
/// qui lui donnerait une hauteur non bornée).
Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

/// Écran étroit de téléphone (320 dp de large).
void _narrowScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('SecretText', () {
    testWidgets('masqué : pastilles sur une seule ligne, fin en « … »', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const SecretText(value: 's3cr3t-tres-long', visible: false)),
      );
      final text = tester.widget<Text>(find.byType(Text));
      expect(text.data, '•' * 's3cr3t-tres-long'.length);
      expect(text.data, isNot(contains('s3cr3t')));
      expect(text.maxLines, 1);
      expect(text.overflow, TextOverflow.ellipsis);
    });

    testWidgets('révélé : texte en entier, aucune limite de lignes', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(const SecretText(value: 's3cr3t-tres-long', visible: true)),
      );
      final text = tester.widget<Text>(find.text('s3cr3t-tres-long'));
      expect(text.maxLines, isNull);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(text.softWrap, isNot(false));
      // Chasse fixe : les caractères ambigus restent distinguables.
      expect(text.style?.fontFamily, 'monospace');
    });
  });

  group('EntryDetailScreen — secret révélé sur écran étroit', () {
    testWidgets('mot de passe long : révéler l’affiche en entier '
        '(plusieurs lignes, pas de « … »)', (tester) async {
      _narrowScreen(tester);
      final vault = await VaultFile.create('master', config: _fastConfig);
      final password = 'Tr0ub4dor&3-Tr0ub4dor&3-Tr0ub4dor&3-ab';
      expect(password.length, greaterThan(30));
      final entry = vault.rootGroup.createEntry()
        ..title = 'Banque'
        ..password = password;

      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: entry)),
        ),
      );

      // Masqué : pastilles, une ligne.
      expect(find.text(password), findsNothing);
      final hidden = tester.widget<Text>(find.text('•' * password.length));
      expect(hidden.maxLines, 1);

      // Révéler.
      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pumpAndSettle();

      final found = find.text(password);
      expect(found, findsOneWidget);
      final text = tester.widget<Text>(found);
      expect(text.maxLines, isNull, reason: 'pas de troncature à 1 ligne');
      expect(text.overflow, isNot(TextOverflow.ellipsis));

      // Le secret occupe plus d'une ligne : il tient donc dans la largeur
      // étroite au lieu d'être coupé.
      final size = tester.getSize(found);
      final lineHeight = SecretText.revealedStyle.fontSize! *
          SecretText.revealedStyle.height!;
      expect(
        size.height,
        greaterThan(lineHeight * 1.5),
        reason: 'secret attendu sur plusieurs lignes, hauteur ${size.height}',
      );
      expect(size.width, lessThanOrEqualTo(320));

      // Re-masquer fonctionne toujours.
      await tester.tap(find.byIcon(Icons.visibility_off_outlined));
      await tester.pumpAndSettle();
      expect(find.text(password), findsNothing);
      expect(find.text('•' * password.length), findsOneWidget);
    });
  });
}
