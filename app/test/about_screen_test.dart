import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/ui/about_screen.dart';

/// Écran « À propos » : identité, résumé PQC (la section PQC des réglages
/// ayant été retirée, c'est ici la seule source de ces libellés) et liens —
/// licence (GPL-3.0 → gnu.org), projet (GitHub), confidentialité.
void main() {
  Future<void> pumpAbout(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1000, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('fr'),
        home: const AboutScreen(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('shows identity, PQC rows and the three links', (
    tester,
  ) async {
    await pumpAbout(tester);
    expect(find.text('À propos de MagicPassword'), findsOneWidget);
    expect(find.text('Antoine Giniès'), findsOneWidget);
    // PQC : toujours affiché ici (section retirée des réglages).
    expect(find.text('Chiffrement post-quantique (PQC)'), findsOneWidget);
    expect(find.text('KEM hybride'), findsOneWidget);
    // Liens : licence, projet, confidentialité.
    expect(find.text('Liens'), findsOneWidget);
    expect(find.text('Licence'), findsOneWidget);
    expect(find.text('GPL-3.0'), findsOneWidget);
    expect(find.text('Projet'), findsOneWidget);
    expect(find.text('Confidentialité'), findsOneWidget);
  });

  group('link rows', () {
    late _FakeUrlLauncherPlatform launcher;

    setUp(() {
      launcher = _FakeUrlLauncherPlatform();
      UrlLauncherPlatform.instance = launcher;
    });

    testWidgets('tapping each row opens the right URL', (tester) async {
      await pumpAbout(tester);
      await tester.tap(find.text('Licence'));
      await tester.pump();
      await tester.tap(find.text('Projet'));
      await tester.pump();
      await tester.tap(find.text('Confidentialité'));
      await tester.pump();
      expect(
        launcher.launched,
        [
          Uri.parse('https://www.gnu.org/licenses/gpl-3.0.en.html'),
          Uri.parse('https://github.com/aginies/magicpassword'),
          Uri.parse(
            'https://github.com/aginies/magicpassword/blob/master/PRIVACY.md',
          ),
        ],
      );
    });

    testWidgets('browser failure shows a snackbar, no crash', (
      tester,
    ) async {
      UrlLauncherPlatform.instance = _FakeUrlLauncherPlatform(success: false);
      await pumpAbout(tester);
      await tester.tap(find.text('Licence'));
      await tester.pumpAndSettle();
      expect(find.text("Impossible d'ouvrir le navigateur."), findsOneWidget);
    });
  });
}

/// Fake url_launcher platform : enregistre les URLs lancées (ou échoue,
/// comme un téléphone sans navigateur).
class _FakeUrlLauncherPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements UrlLauncherPlatform {
  _FakeUrlLauncherPlatform({this.success = true});

  final bool success;
  final launched = <Uri>[];

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    if (success) launched.add(Uri.parse(url));
    return success;
  }
}
