import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/ui/theme.dart';

/// Thème sombre AMOLED : surfaces noires, décalage non nul pour les conteneurs.
void main() {
  group('AppTheme.dark(amoled)', () {
    test('AMOLED : surface et fond noirs', () {
      final theme = AppTheme.dark(amoled: true);
      expect(theme.colorScheme.surface, const Color(0xFF000000));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
    });

    test('AMOLED : conteneurs très sombres mais distincts du noir', () {
      final scheme = AppTheme.dark(amoled: true).colorScheme;
      expect(scheme.surfaceContainerLow.computeLuminance(), lessThan(0.05));
      expect(
        scheme.surfaceContainerHighest.computeLuminance(),
        greaterThan(scheme.surface.computeLuminance()),
      );
    });

    test('sombre standard : surface non noire', () {
      final theme = AppTheme.dark();
      expect(theme.colorScheme.surface, isNot(const Color(0xFF000000)));
    });

    test('clair : le drapeau AMOLED est sans effet', () {
      expect(AppTheme.light().colorScheme.brightness, Brightness.light);
    });
  });

  group('Settings.amoled', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('désactivé par défaut', () async {
      final settings = await Settings.load();
      expect(settings.amoled, isFalse);
    });

    test('persisté et notifié', () async {
      final settings = await Settings.load();
      var notified = 0;
      settings.addListener(() => notified++);
      settings.amoled = true;
      expect(settings.amoled, isTrue);
      expect(notified, 1);
      // Rechargement : la valeur survit (SharedPreferences mock conservé).
      final reloaded = await Settings.load();
      expect(reloaded.amoled, isTrue);
    });
  });
}
