import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:magicpassword/ui/mono_font.dart';
import 'package:magicpassword/ui/widgets/secret_text.dart';

void main() {
  group('MonoFont — chasse fixe réellement peinte', () {
    test('ne retient jamais l\'alias générique « monospace » sur desktop', () {
      // Sur Linux, `fontFamily: 'monospace'` donne des métriques correctes
      // mais ne peint aucun glyphe (voir la doc de [MonoFont]) : les secrets
      // révélés étaient invisibles. Hors Android, la sonde doit choisir une
      // famille concrète ou renoncer — jamais l'alias.
      if (Platform.isAndroid) {
        // Android : l'alias est un vrai fichier de police, il se peint.
        expect(MonoFont.candidates, contains('monospace'));
      } else {
        expect(MonoFont.candidates, isNot(contains('monospace')));
        expect(MonoFont.family, isNot('monospace'));
      }
    });

    test('la famille retenue est bien à chasse fixe', () {
      final family = MonoFont.family;
      if (family == null) return; // aucune chasse fixe installée : dégradation
      double width(String text) {
        final painter = TextPainter(
          text: TextSpan(
            text: text,
            style: TextStyle(fontSize: 16, fontFamily: family),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        return painter.width;
      }

      expect(width('iiii'), greaterThan(0));
      // « i » et « M » de même largeur = chasse fixe effective (une famille
      // absente retombe sur la police par défaut, proportionnelle).
      expect(width('iiii'), closeTo(width('MMMM'), 0.01));
    });

    test('style() transporte corps, interligne et interlettrage', () {
      final style = MonoFont.style(fontSize: 12, height: 1.4, letterSpacing: 0.5);
      expect(style.fontSize, 12);
      expect(style.height, 1.4);
      expect(style.letterSpacing, 0.5);
      expect(style.fontFamily, MonoFont.family);
    });
  });

  group('SecretText', () {
    testWidgets('masqué : des pastilles sur une ligne', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: SecretText(value: 'hunter2', visible: false)),
        ),
      );
      expect(find.text('•••••••'), findsOneWidget);
      expect(find.text('hunter2'), findsNothing);
    });

    testWidgets('révélé : le secret, dans une police visible', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: SecretText(value: 'hunter2', visible: true)),
        ),
      );
      expect(find.text('hunter2'), findsOneWidget);
      final text = tester.widget<Text>(find.text('hunter2'));
      // La régression Linux : `fontFamily: 'monospace'` peignait du vide.
      expect(text.style?.fontFamily, isNot('monospace'));
      expect(text.style?.fontFamily, MonoFont.family);
      expect(text.softWrap, isTrue);
    });
  });
}
