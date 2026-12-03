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

/// Light KDF for fast tests (same logic as the default).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Wraps a screen in a localised MaterialApp (French, the default in tests), so
/// that `AppLocalizations.of(context)` is available.
Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

/// Fake url_launcher platform: records the launched URLs instead of talking to
/// the system.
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
    test('http/https: openable', () {
      expect(
        openableUrl('https://github.com')?.toString(),
        'https://github.com',
      );
      expect(openableUrl('http://example.com/login?x=1')?.host, 'example.com');
    });

    test('no scheme: treated as https', () {
      expect(openableUrl('example.com')?.toString(), 'https://example.com');
      expect(openableUrl('example.com/login')?.path, '/login');
    });

    test('other schemes: not openable (server, database)', () {
      expect(openableUrl('ssh://root@host'), isNull);
      expect(openableUrl('mariadb://app@db:3306/billing'), isNull);
      expect(openableUrl('mongodb://app@cluster/shop'), isNull);
    });

    test('empty or invalid: not openable', () {
      expect(openableUrl(''), isNull);
      expect(openableUrl('   '), isNull);
      expect(openableUrl('http://'), isNull);
    });
  });

  group('clickable URL', () {
    late _FakeUrlLauncherPlatform fakeLauncher;

    setUp(() {
      fakeLauncher = _FakeUrlLauncherPlatform();
      UrlLauncherPlatform.instance = fakeLauncher;
    });

    testWidgets('detail: the button opens the URL in the browser', (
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

    testWidgets('detail: URL without scheme opened as https', (tester) async {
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

    testWidgets('detail: ssh:// URL has no open button', (tester) async {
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

    testWidgets('list: tapping the URL opens the browser', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..username = 'alice'
        ..url = 'https://github.com';
      await tester.pumpWidget(
        _app(EntryTile(entry: entry, onTap: () {}, onFavorite: () {})),
      );
      await tester.tap(find.text('https://github.com'));
      await tester.pump();
      expect(fakeLauncher.launched, [Uri.parse('https://github.com')]);
    });

    testWidgets('list: ssh:// URL is not clickable', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'Serveur'
        ..url = 'ssh://root@host';
      await tester.pumpWidget(
        _app(EntryTile(entry: entry, onTap: () {}, onFavorite: () {})),
      );
      // The text is displayed, but tapping launches nothing.
      await tester.tap(find.text('ssh://root@host'));
      await tester.pump();
      expect(fakeLauncher.launched, isEmpty);
    });
  });
}
