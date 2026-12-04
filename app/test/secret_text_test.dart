import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/mono_font.dart';
import 'package:magicpassword/ui/widgets/secret_text.dart';

/// Light KDF for fast tests (same logic as the default).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Wraps a screen in a localised MaterialApp (French, the default in tests).
/// `EntryDetailScreen` provides its own `Scaffold` (no parent scroll view, which
/// would give it an unbounded height).
Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

/// Narrow phone screen (320 dp wide).
void _narrowScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  group('SecretText', () {
    testWidgets('hidden: bullets on a single line, ending with "…"', (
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

    testWidgets('revealed: full text, no line limit', (tester) async {
      await tester.pumpWidget(
        _app(const SecretText(value: 's3cr3t-tres-long', visible: true)),
      );
      final text = tester.widget<Text>(find.text('s3cr3t-tres-long'));
      expect(text.maxLines, isNull);
      expect(text.overflow, isNot(TextOverflow.ellipsis));
      expect(text.softWrap, isNot(false));
      // Monospace: ambiguous characters stay distinguishable — via la sonde
      // [MonoFont] et non l'alias « monospace », qui ne peint rien sur Linux
      // (le secret révélé apparaissait vide).
      expect(text.style?.fontFamily, MonoFont.family);
      expect(text.style?.fontFamily, isNot('monospace'));
    });
  });

  group('EntryDetailScreen — secret revealed on a narrow screen', () {
    testWidgets('long password: revealing shows it entirely '
        '(several lines, no "…")', (tester) async {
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

      // Hidden: bullets, one line.
      expect(find.text(password), findsNothing);
      final hidden = tester.widget<Text>(find.text('•' * password.length));
      expect(hidden.maxLines, 1);

      // Reveal.
      await tester.tap(find.byIcon(Icons.visibility_outlined));
      await tester.pumpAndSettle();

      final found = find.text(password);
      expect(found, findsOneWidget);
      final text = tester.widget<Text>(found);
      expect(text.maxLines, isNull, reason: 'no truncation to 1 line');
      expect(text.overflow, isNot(TextOverflow.ellipsis));

      // The secret spans more than one line: it therefore fits the narrow
      // width instead of being cut off.
      final size = tester.getSize(found);
      final lineHeight =
          SecretText.revealedStyle.fontSize! * SecretText.revealedStyle.height!;
      expect(
        size.height,
        greaterThan(lineHeight * 1.5),
        reason: 'secret expected on several lines, height ${size.height}',
      );
      expect(size.width, lessThanOrEqualTo(320));

      // Hiding again still works.
      await tester.tap(find.byIcon(Icons.visibility_off_outlined));
      await tester.pumpAndSettle();
      expect(find.text(password), findsNothing);
      expect(find.text('•' * password.length), findsOneWidget);
    });
  });
}
