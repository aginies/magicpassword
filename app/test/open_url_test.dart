import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:provider/provider.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/open_url.dart';
import 'package:magicpassword/ui/widgets/entry_tile.dart';

/// KDF allégé pour des tests rapides (logique identique au défaut).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Enveloppe un écran dans un MaterialApp localisé (français par défaut dans
/// les tests), pour que `AppLocalizations.of(context)` soit disponible.
Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

/// Plateforme url_launcher factice : enregistre les URLs lancées au lieu de
/// parler au système.
class _FakeUrlLauncherPlatform extends Fake
    with MockPlatformInterfaceMixin
    implements UrlLauncherPlatform {
  final launched = <Uri>[];

  @override
  Future<bool> canLaunch(String url) async => true;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(Uri.parse(url));
    return true;
  }
}

void main() {
  group('openableUrl', () {
    test('http/https : ouvrable', () {
      expect(
        openableUrl('https://github.com')?.toString(),
        'https://github.com',
      );
      expect(openableUrl('http://example.com/login?x=1')?.host, 'example.com');
    });

    test('sans schéma : traitée comme https', () {
      expect(openableUrl('example.com')?.toString(), 'https://example.com');
      expect(openableUrl('example.com/login')?.path, '/login');
    });

    test('autres schémas : non ouvrable (serveur, base de données)', () {
      expect(openableUrl('ssh://root@host'), isNull);
      expect(openableUrl('mariadb://app@db:3306/billing'), isNull);
      expect(openableUrl('mongodb://app@cluster/shop'), isNull);
    });

    test('vide ou invalide : non ouvrable', () {
      expect(openableUrl(''), isNull);
      expect(openableUrl('   '), isNull);
      expect(openableUrl('http://'), isNull);
    });
  });

  group('URL cliquable', () {
    late _FakeUrlLauncherPlatform fakeLauncher;

    setUp(() {
      fakeLauncher = _FakeUrlLauncherPlatform();
      UrlLauncherPlatform.instance = fakeLauncher;
    });

    testWidgets('détail : le bouton ouvre l’URL dans le navigateur', (
      tester,
    ) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..password = 's3cr3t!';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: entry)),
        ),
      );
      expect(find.byIcon(Icons.open_in_new), findsOneWidget);
      await tester.tap(find.byIcon(Icons.open_in_new));
      await tester.pump();
      expect(fakeLauncher.launched, [Uri.parse('https://github.com')]);
    });

    testWidgets('détail : URL sans schéma ouverte en https', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'Example'
        ..url = 'example.com';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: entry)),
        ),
      );
      await tester.tap(find.byIcon(Icons.open_in_new));
      await tester.pump();
      expect(fakeLauncher.launched, [Uri.parse('https://example.com')]);
    });

    testWidgets('détail : URL ssh:// sans bouton d’ouverture', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'Serveur'
        ..url = 'ssh://root@host';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: entry)),
        ),
      );
      expect(find.byIcon(Icons.open_in_new), findsNothing);
    });

    testWidgets('liste : cliquer sur l’URL ouvre le navigateur', (
      tester,
    ) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..username = 'alice'
        ..url = 'https://github.com';
      await tester.pumpWidget(
        _app(
          EntryTile(entry: entry, onTap: () {}, onFavorite: () {}),
        ),
      );
      await tester.tap(find.text('https://github.com'));
      await tester.pump();
      expect(fakeLauncher.launched, [Uri.parse('https://github.com')]);
    });

    testWidgets('liste : URL ssh:// non cliquable', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'Serveur'
        ..url = 'ssh://root@host';
      await tester.pumpWidget(
        _app(
          EntryTile(entry: entry, onTap: () {}, onFavorite: () {}),
        ),
      );
      // Le texte est affiché, mais aucun lancement au tap.
      await tester.tap(find.text('ssh://root@host'));
      await tester.pump();
      expect(fakeLauncher.launched, isEmpty);
    });
  });
}
