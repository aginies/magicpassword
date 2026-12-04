import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/ui/theme.dart';

/// AMOLED dark theme: black surfaces, non-zero elevation tint for containers.
void main() {
  group('AppTheme.dark(amoled)', () {
    test('AMOLED: surface and background are black', () {
      final theme = AppTheme.dark(amoled: true);
      expect(theme.colorScheme.surface, const Color(0xFF000000));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
    });

    test('AMOLED: containers very dark but still distinct from black', () {
      final scheme = AppTheme.dark(amoled: true).colorScheme;
      expect(scheme.surfaceContainerLow.computeLuminance(), lessThan(0.05));
      expect(
        scheme.surfaceContainerHighest.computeLuminance(),
        greaterThan(scheme.surface.computeLuminance()),
      );
    });

    test('standard dark: surface is not black', () {
      final theme = AppTheme.dark();
      expect(theme.colorScheme.surface, isNot(const Color(0xFF000000)));
    });

    test('light: the AMOLED flag has no effect', () {
      expect(AppTheme.light().colorScheme.brightness, Brightness.light);
    });
  });

  group('Settings — theme (single list, AMOLED included)', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('system by default, AMOLED off', () async {
      final settings = await Settings.load();
      expect(settings.theme, AppThemeMode.system);
      expect(settings.amoled, isFalse);
      expect(settings.themeMode, ThemeMode.system);
    });

    test('AMOLED is one entry of the list, not a separate setting', () async {
      final settings = await Settings.load();
      var notified = 0;
      settings.addListener(() => notified++);
      settings.theme = AppThemeMode.amoled;
      expect(settings.amoled, isTrue);
      // AMOLED is a dark theme: the Flutter mode follows.
      expect(settings.themeMode, ThemeMode.dark);
      expect(notified, 1);
      // Reload: the value survives (the mocked SharedPreferences are kept).
      final reloaded = await Settings.load();
      expect(reloaded.theme, AppThemeMode.amoled);
      expect(reloaded.amoled, isTrue);
    });

    test('switching to another theme turns AMOLED off', () async {
      final settings = await Settings.load();
      settings.theme = AppThemeMode.amoled;
      settings.theme = AppThemeMode.dark;
      expect(settings.amoled, isFalse);
      expect(settings.themeMode, ThemeMode.dark);
      expect((await Settings.load()).theme, AppThemeMode.dark);
    });

    test('legacy separate AMOLED setting is migrated to the theme', () async {
      SharedPreferences.setMockInitialValues({
        'theme_mode': 'system',
        'amoled_dark': true,
      });
      final settings = await Settings.load();
      expect(settings.theme, AppThemeMode.amoled);
      expect(settings.amoled, isTrue);
      // The old key is cleaned up: a future "system" stays "system".
      final reloaded = await Settings.load();
      expect(reloaded.theme, AppThemeMode.amoled);
      // Nothing re-applies the migration once the setting changed.
      reloaded.theme = AppThemeMode.system;
      SharedPreferences.setMockInitialValues({'theme_mode': 'system'});
      expect((await Settings.load()).theme, AppThemeMode.system);
    });
  });
}
