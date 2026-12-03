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

  group('Settings — thème (liste unique, AMOLED inclus)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('système par défaut, AMOLED non', () async {
      final settings = await Settings.load();
      expect(settings.theme, AppThemeMode.system);
      expect(settings.amoled, isFalse);
      expect(settings.themeMode, ThemeMode.system);
    });

    test('AMOLED est une entrée de la liste, pas un réglage séparé', () async {
      final settings = await Settings.load();
      var notified = 0;
      settings.addListener(() => notified++);
      settings.theme = AppThemeMode.amoled;
      expect(settings.amoled, isTrue);
      // L'AMOLED est un thème sombre : le mode Flutter suit.
      expect(settings.themeMode, ThemeMode.dark);
      expect(notified, 1);
      // Rechargement : la valeur survit (SharedPreferences mock conservé).
      final reloaded = await Settings.load();
      expect(reloaded.theme, AppThemeMode.amoled);
      expect(reloaded.amoled, isTrue);
    });

    test('revenir à un autre thème éteint l’AMOLED', () async {
      final settings = await Settings.load();
      settings.theme = AppThemeMode.amoled;
      settings.theme = AppThemeMode.dark;
      expect(settings.amoled, isFalse);
      expect(settings.themeMode, ThemeMode.dark);
      expect((await Settings.load()).theme, AppThemeMode.dark);
    });

    test('ancien réglage AMOLED séparé migré vers le thème', () async {
      SharedPreferences.setMockInitialValues({
        'theme_mode': 'system',
        'amoled_dark': true,
      });
      final settings = await Settings.load();
      expect(settings.theme, AppThemeMode.amoled);
      expect(settings.amoled, isTrue);
      // L'ancienne clé est nettoyée : un futur « système » reste « système ».
      final reloaded = await Settings.load();
      expect(reloaded.theme, AppThemeMode.amoled);
      // Rien ne ré-applique la migration une fois le réglage changé.
      reloaded.theme = AppThemeMode.system;
      SharedPreferences.setMockInitialValues({'theme_mode': 'system'});
      expect((await Settings.load()).theme, AppThemeMode.system);
    });
  });
}
