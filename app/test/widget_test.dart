import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/app.dart';
import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/lock/auto_lock.dart';
import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/state/otp_entry.dart';
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/entry_detail_screen.dart';
import 'package:magicpassword/ui/vault_screen.dart';
import 'package:magicpassword/ui/widgets/entry_tile.dart';
import 'package:magicpassword/ui/widgets/entry_type_filter.dart';
import 'package:magicpassword/ui/entry_edit_screen.dart';
import 'package:magicpassword/ui/share_screen.dart';
import 'package:magicpassword/ui/unlock_screen.dart';
import 'package:magicpassword/app_version.dart';
import 'package:magicpassword/ui/widgets/strength_meter.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'support/temp_dir.dart';

/// Light KDF for fast tests (same logic as the default).
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Wraps a screen in a localized MaterialApp (French by default in the tests),
/// so that `AppLocalizations.of(context)` is available.
Widget _app(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

void main() {
  group('UnlockScreen', () {
    testWidgets('shows the version number at the bottom of the screen', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      final vault = VaultController(vaultPath: 'test-nonexistent.mpvault');
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<Settings>.value(value: settings),
            ChangeNotifierProvider<VaultController>.value(value: vault),
          ],
          child: _app(const UnlockScreen()),
        ),
      );
      expect(find.text(kAppVersion), findsOneWidget);
    });
  });

  group('StrengthMeterWidget', () {
    testWidgets('shows 5 segments and the level label', (tester) async {
      await tester.pumpWidget(
        _app(Scaffold(body: StrengthMeterWidget(password: 'a'))),
      );
      // 5 meter segments.
      expect(find.byType(AnimatedContainer), findsNWidgets(5));
      // Level label (very weak for 'a').
      expect(find.text('Très faible'), findsOneWidget);
    });

    testWidgets('strong password → strong level', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: StrengthMeterWidget(
              password: 'correct-horse-battery-staple-9X!',
            ),
          ),
        ),
      );
      // A long random password must score strong / very strong.
      expect(
        find.text('Fort').evaluate().isNotEmpty ||
            find.text('Très fort').evaluate().isNotEmpty,
        isTrue,
      );
    });

    testWidgets('visible=false renders nothing', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(body: StrengthMeterWidget(password: 'abc', visible: false)),
        ),
      );
      expect(find.byType(AnimatedContainer), findsNothing);
    });
  });

  group('AutoLock', () {
    test('fires onLock after the timeout', () async {
      var locked = false;
      final al = AutoLock(
        timeout: const Duration(milliseconds: 30),
        onLock: () => locked = true,
      );
      al.reset();
      expect(al.isArmed, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(locked, isTrue);
    });

    test('reset restarts the timer', () async {
      var count = 0;
      final al = AutoLock(
        timeout: const Duration(milliseconds: 40),
        onLock: () => count++,
      );
      al.reset();
      await Future<void>.delayed(const Duration(milliseconds: 25));
      al.reset(); // restart
      await Future<void>.delayed(const Duration(milliseconds: 25));
      // Not fired yet (50 ms > 40 ms since the reset).
      expect(count, 0);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(count, 1);
    });

    test('zero timeout never fires', () async {
      var locked = false;
      final al = AutoLock(timeout: Duration.zero, onLock: () => locked = true);
      al.reset();
      expect(al.isArmed, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(locked, isFalse);
    });
  });

  group('EntryEditScreen — login fields per type', () {
    testWidgets('web: username + password shown', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
    });

    testWidgets('card: username + password hidden', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      // Open the type dropdown and select "Carte".
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Carte'));
      await tester.pumpAndSettle();
      expect(find.text('Utilisateur'), findsNothing);
      expect(find.text('Mot de passe'), findsNothing);
      expect(find.text('Numéro'), findsOneWidget);
    });

    testWidgets('identity: username + password hidden', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      // Open the type dropdown and select "Identité".
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Identité'));
      await tester.pumpAndSettle();
      expect(find.text('Utilisateur'), findsNothing);
      expect(find.text('Mot de passe'), findsNothing);
      expect(find.text('Nom complet'), findsOneWidget);
    });

    testWidgets('server: login fields shown (new types)', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Serveur'));
      await tester.pumpAndSettle();
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
    });

    testWidgets('API key: full-fledged type, secret shown first', (
      tester,
    ) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      // The "Clé API" type appears in the type list (like Web, Carte…).
      await tester.tap(find.text('Clé API').last);
      await tester.pumpAndSettle();

      // The key secret field comes before the password, and the login fields
      // remain available (endpoint, account, second secret).
      // Two occurrences of "Clé API": the type selected in the dropdown and
      // the label of the secret field.
      expect(find.text('Clé API'), findsNWidgets(2));
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Clé API').last).dy,
        lessThan(tester.getTopLeft(find.text('Mot de passe')).dy),
      );
    });

    testWidgets('generation options hidden until "Générer" is tapped', (
      tester,
    ) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      // By default: no length slider, no character checkboxes.
      expect(find.byType(Slider), findsNothing);
      expect(find.text('minuscules'), findsNothing);
      // Tapping "Générer": a password is set and the options appear.
      await tester.tap(find.byTooltip('Générer'));
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('minuscules'), findsOneWidget);
    });

    testWidgets('otpauth:// field present (2FA section)', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      expect(find.text('Code 2FA (TOTP)'), findsOneWidget);
      expect(find.text('URI otpauth://'), findsOneWidget);
    });
  });

  group('EntryDetailScreen — conditional password block', () {
    testWidgets('card without a password: no password block', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final card = vault.rootGroup.createEntry()
        ..title = 'CB'
        ..cardNumber = '4111111111111111';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: card)),
        ),
      );
      expect(find.byType(StrengthMeterWidget), findsNothing);
      expect(find.text('Numéro'), findsOneWidget);
    });

    testWidgets('web with a password: password block shown', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final web = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..password = 's3cr3t!';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: web)),
        ),
      );
      expect(find.byType(StrengthMeterWidget), findsOneWidget);
    });

    testWidgets('identity: passport and national ID numbers shown', (
      tester,
    ) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final id = vault.rootGroup.createEntry()
        ..title = 'Identité'
        ..fullName = 'Agnes Dupont'
        ..passportNumber = 'P1234567'
        ..nationalIdNumber = '123456789';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: id)),
        ),
      );
      expect(find.text('Numéro passeport'), findsOneWidget);
      expect(find.text('P1234567'), findsOneWidget);
      expect(find.text('Numéro CNI'), findsOneWidget);
      expect(find.text('123456789'), findsOneWidget);
    });

    testWidgets('TOTP: 6-digit code + countdown shown', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..otpAuth =
            'otpauth://totp/GitHub:alice?secret=JBSWY3DPEHPK3PXP&digits=6&period=30';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: entry)),
        ),
      );
      // "Code 2FA" label.
      expect(find.text('Code 2FA'), findsOneWidget);
      // The code is displayed as "123 456" (6 digits, split in two halves).
      final texts = find
          .byType(Text)
          .evaluate()
          .map((w) => (w.widget as Text).data ?? '');
      expect(
        texts.any((t) => RegExp(r'^\d{3} \d{3}$').hasMatch(t)),
        isTrue,
        reason: 'expected a 6-digit TOTP code, found: $texts',
      );
      // The countdown shows a number of seconds (1..30).
      expect(
        texts.any((t) => RegExp(r'^([1-9]|1\d|2\d|30)$').hasMatch(t)),
        isTrue,
        reason: 'expected the countdown seconds, found: $texts',
      );
    });

    testWidgets('without otpAuth: no TOTP card', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..password = 's3cr3t!';
      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(EntryDetailScreen(entry: entry)),
        ),
      );
      expect(find.text('Code 2FA'), findsNothing);
    });
  });

  group('RootShell — locking destroys the pushed routes', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      // Real vault (fast KDF config) on a temporary file.
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    /// Pumps the whole app with the 3 providers (Settings, VaultController,
    /// SyncService) — the shell (IndexedStack) also builds Settings.
    Future<void> pumpApp(WidgetTester tester, Settings settings) async {
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      // Comme `main.dart` : le shell construit tous les onglets d'un coup
      // (IndexedStack), donc l'onglet « Groupes » a besoin du contrôleur.
      final groups = GroupController(
        clientFactory: sync.openGroupClient,
        selfEmail: () => sync.email,
      );
      addTearDown(groups.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<Settings>.value(value: settings),
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
            ChangeNotifierProvider<GroupController>.value(value: groups),
          ],
          child: const MagicPasswordApp(),
        ),
      );
    }

    testWidgets('no orphan edit screen after locking', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0; // auto-lock off (manual locking)
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Vault unlocked → shell with the add button: a "+" icon (tooltip =
      // label), with no text in the button.
      expect(find.byTooltip('Nouvelle entrée'), findsOneWidget);

      // Push the edit screen (on the vault's sub-navigator).
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      expect(find.text('Nouvelle entrée'), findsOneWidget);

      // Locking: the sub-navigator (and the edit screen) is destroyed, we fall
      // back to the unlock screen.
      vault.lock();
      await tester.pumpAndSettle();
      expect(find.text('Nouvelle entrée'), findsNothing);
      expect(find.text('Mot de passe maître'), findsOneWidget);
    });

    testWidgets('locking closes the open dialogs', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0; // manual locking, no timer
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Like every `showDialog` in the app: the route is pushed on the ROOT
      // navigator, hence above the shell.
      showDialog<void>(
        context: tester.element(find.byType(VaultScreen)),
        builder: (_) => const AlertDialog(title: Text('Dialogue de test')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Dialogue de test'), findsOneWidget);

      // Auto-lock (or the "lock" button): the dialog must not stay on top of
      // the password prompt.
      vault.lock();
      await tester.pumpAndSettle();

      expect(find.text('Dialogue de test'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Mot de passe maître'), findsOneWidget);
    });

    testWidgets('locking also closes a modal sheet', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      showModalBottomSheet<void>(
        context: tester.element(find.byType(VaultScreen)),
        builder: (_) => const SizedBox(
          height: 120,
          child: Center(child: Text('Feuille de test')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Feuille de test'), findsOneWidget);

      vault.lock();
      await tester.pumpAndSettle();

      expect(find.text('Feuille de test'), findsNothing);
      expect(find.text('Mot de passe maître'), findsOneWidget);
    });

    testWidgets('locking without any dialog breaks nothing', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);
      vault.lock();
      await tester.pumpAndSettle();

      expect(find.text('Mot de passe maître'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tab switching works (sub-navigator scaffold)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Vault tab by default: no Settings content.
      expect(find.text('Auto-verrouillage'), findsNothing);

      // Switch to the Settings tab (NavigationBar destination).
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Réglages'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Auto-verrouillage'), findsOneWidget);
    });

    testWidgets('Groupes : onglet entre Coffre et Réglages', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Position : vault, groups, settings, about (de gauche à droite).
      double cx(String label) => tester
          .getCenter(
            find.descendant(
              of: find.byType(NavigationBar),
              matching: find.text(label),
            ),
          )
          .dx;
      expect(cx('Coffre'), lessThan(cx('Groupes')));
      expect(cx('Groupes'), lessThan(cx('Réglages')));

      // L'onglet ouvre la gestion des groupes (l'écran, pas une route).
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Groupes'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Groupes de partage'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
    });

    testWidgets('Groupes : glyphe lisible une fois l\'onglet ouvert', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Groupes'),
        ),
      );
      await tester.pumpAndSettle();

      // Onglet ouvert comme fermé, la barre garde l'icône « outlined » : le
      // glyphe plein `Icons.groups` se réduit à une barre verticale à 24 px
      // (les deux personnages latéraux disparaissent).
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.byIcon(Icons.groups_outlined),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.byIcon(Icons.groups),
        ),
        findsNothing,
      );
    });

    testWidgets('compact bottom bar: icons only, labels hidden', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // No more text under the icons: the bar no longer takes half of the
      // screen height.
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.labelBehavior, NavigationDestinationLabelBehavior.alwaysHide);
      expect(tester.getSize(find.byType(NavigationBar)).height, 64);

      // The labels stay in the tree (tooltip + screen readers) but are faded
      // to zero: "Coffre", "Groupes", "Réglages", "À propos" do not show.
      for (final label in ['Coffre', 'Groupes', 'Réglages', 'À propos']) {
        final fade = tester.widget<FadeTransition>(
          find
              .ancestor(
                of: find.descendant(
                  of: find.byType(NavigationBar),
                  matching: find.text(label),
                ),
                matching: find.byType(FadeTransition),
              )
              .first,
        );
        expect(fade.opacity.value, 0, reason: label);
      }
      // Accessibility kept: each destination keeps its label, for the long-press
      // tooltip and for screen readers.
      final tips = tester
          .widgetList<Tooltip>(
            find.descendant(
              of: find.byType(NavigationBar),
              matching: find.byType(Tooltip),
            ),
          )
          .map((t) => t.message)
          .toList();
      // Order: vault, groups, settings, about.
      expect(tips, ['Coffre', 'Groupes', 'Réglages', 'À propos']);
    });

    testWidgets('"À propos" tab (bottom bar) opens the page', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // The "À propos" tab is present in the bottom bar (on the right).
      final aboutTab = find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('À propos'),
      );
      expect(aboutTab, findsOneWidget);

      // Open it: the About page is shown.
      await tester.tap(aboutTab);
      await tester.pumpAndSettle();
      expect(find.text('À propos de MagicPassword'), findsOneWidget);
      expect(find.text('ML-KEM-768 + X25519'), findsOneWidget);
      expect(find.text('Antoine Giniès'), findsOneWidget);
    });

    testWidgets('language switch (EN) updates the interface', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // French by default: the "+" carries the label as a tooltip (the button
      // no longer displays any text).
      expect(find.byTooltip('Nouvelle entrée'), findsOneWidget);

      // Switch to English: the interface updates.
      settings.locale = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.byTooltip('New entry'), findsOneWidget);
      expect(find.byTooltip('Nouvelle entrée'), findsNothing);
    });
  });

  group('ShareScreen — secret sharing over QR', () {
    testWidgets('send: pasting a recipient key → encrypted QR', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..password = 's3cret';

      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(ShareScreen(entry: entry)),
        ),
      );

      // Send mode by default: secret picker + scan/paste.
      expect(find.text('Secret à partager'), findsOneWidget);

      // Generate a valid recipient key (keyPayload in base64).
      final (pk, _) = QrShare.newIdentity();
      final keyB64 = base64.encode(QrShare.keyPayload(pk));

      // Open the "Coller" expansion, paste the key, validate.
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), keyB64);
      await tester.tap(find.widgetWithText(FilledButton, 'Coller'));
      await tester.pumpAndSettle();

      // The encrypted QR appears.
      expect(find.text('QR à faire scanner au destinataire'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
    });

    testWidgets('receive: public key shown + scan/paste', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()
        ..title = 'GitHub'
        ..password = 's3cret';

      await tester.pumpWidget(
        ChangeNotifierProvider<VaultController>.value(
          value: VaultController(),
          child: _app(ShareScreen(entry: entry)),
        ),
      );

      // Switch to Receive: our public key is shown.
      await tester.tap(find.text('Recevoir'));
      await tester.pumpAndSettle();
      expect(find.text('Votre clé publique'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('Scannez le QR chiffré de l’émetteur'), findsOneWidget);
    });
  });

  group('VaultScreen — logo in the app bar (responsive)', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      created.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..entryType = 'web'
        ..password = 'pw-web-1234';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Future<void> pumpVault(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    Finder logo() => find.byWidgetPredicate(
      (w) =>
          w is Image &&
          w.image is AssetImage &&
          (w.image as AssetImage).assetName == 'assets/logo.png',
    );

    testWidgets('narrow (smartphone): logo only, title hidden', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpVault(tester);

      expect(logo(), findsOneWidget);
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
    });

    testWidgets('wide (tablet/desktop): logo + title', (tester) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpVault(tester);

      expect(logo(), findsOneWidget);
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNotNull);
    });
  });

  group('VaultScreen — type filter to the right of the search', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      // Three entries of different types (including a type without a
      // distinctive field).
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      created.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..entryType = 'web'
        ..password = 'pw-web-1234';
      created.rootGroup.createEntry()
        ..title = 'Passeport'
        ..entryType = 'identity'
        ..fullName = 'Jane Doe';
      created.rootGroup.createEntry()
        ..title = 'Serveur prod'
        ..entryType = 'server'
        ..password = 'pw-srv-1234';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
      // The screen opens on "Favoris" by default; this group tests the type
      // filter, so we start on "Tout".
      vault.setFilter(EntryFilter.all);
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Future<void> pumpVault(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('default "all types": everything is listed', (tester) async {
      await pumpVault(tester);

      expect(find.byType(EntryTypeFilterButton), findsOneWidget);
      expect(vault.typeFilter, isNull);
      expect(find.byType(EntryTile), findsNWidgets(3));
    });

    testWidgets('selecting a type restricts the list', (tester) async {
      await pumpVault(tester);

      await tester.tap(find.byType(EntryTypeFilterButton));
      await tester.pumpAndSettle();
      // Menu: the "Tous les types" item + one item per type.
      expect(find.text('Tous les types'), findsOneWidget);

      await tester.tap(find.text('Serveur'));
      await tester.pumpAndSettle();

      expect(vault.typeFilter, EntryType.server);
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
      expect(find.text('GitHub'), findsNothing);

      // Back to "Tous les types".
      await tester.tap(find.byType(EntryTypeFilterButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tous les types'));
      await tester.pumpAndSettle();

      expect(vault.typeFilter, isNull);
      expect(find.byType(EntryTile), findsNWidgets(3));
    });

    testWidgets('the type filter combines with the search', (tester) async {
      await pumpVault(tester);

      vault.setSearchQuery('prod'); // only matches "Serveur prod"
      vault.setTypeFilter(EntryType.identity);
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsNothing);

      vault.setTypeFilter(EntryType.server);
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
    });
  });

  group('VaultScreen — counter on the "Tous" chip', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      created.rootGroup.createEntry()
        ..title = 'GitHub'
        ..entryType = 'web'
        ..password = 'pw-1234';
      created.rootGroup.createEntry()
        ..title = 'Passeport'
        ..entryType = 'identity'
        ..fullName = 'Jane Doe';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    testWidgets('shows the total number of entries in parentheses', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Tous (2)'), findsOneWidget);
    });

    testWidgets('active search: "Filtrés (N)" instead of the total', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Tous (2)'), findsOneWidget);

      // "github" only matches the GitHub entry.
      await tester.enterText(find.byType(EditableText), 'github');
      await tester.pumpAndSettle();

      expect(find.text('Filtrés (1)'), findsOneWidget);
      expect(find.text('Tous (2)'), findsNothing);

      // The X in the search bar restores the total.
      await tester.tap(find.byIcon(Icons.clear));
      await tester.pumpAndSettle();
      expect(find.text('Tous (2)'), findsOneWidget);
    });

    testWidgets('typing a search switches to the "Tous" tab', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Screen opened on "Favoris": neither entry belongs to it, the list is
      // empty.
      expect(vault.filter, EntryFilter.favorites);
      expect(find.byType(EntryTile), findsNothing);

      await tester.enterText(find.byType(EditableText), 'github');
      await tester.pumpAndSettle();

      // The search is no longer bound to the current tab: it switches to "Tous"
      // and finds the entry.
      expect(vault.filter, EntryFilter.all);
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'Favoris'))
            .selected,
        isFalse,
      );
      expect(
        tester
            .widget<FilterChip>(find.widgetWithText(FilterChip, 'Filtrés (1)'))
            .selected,
        isTrue,
      );
      expect(find.text('GitHub'), findsOneWidget);
    });
  });

  group('VaultScreen — tag filter', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      // Four entries: multiple tags, single tag, shared tag, no tag.
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      created.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..password = 'pw-web-1234'
        ..tags = 'import travail';
      created.rootGroup.createEntry()
        ..title = 'Banque'
        ..url = 'https://www.mabank.com'
        ..password = 'pw-bnk-1234'
        ..tags = 'import banque';
      created.rootGroup.createEntry()
        ..title = 'Serveur prod'
        ..url = 'https://10.0.0.5'
        ..password = 'pw-srv-1234'
        ..tags = 'travail';
      created.rootGroup.createEntry()
        ..title = 'Sans tag'
        ..url = 'https://example.com'
        ..password = 'pw-xxx-1234';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
      // Default "Favoris"; this group tests the tag filter → "Tout".
      vault.setFilter(EntryFilter.all);
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Future<void> pumpVault(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    test('allTags: distinct and sorted', () {
      expect(vault.allTags, ['banque', 'import', 'travail']);
    });

    test('setTagFilter restricts the visible list', () {
      expect(vault.visibleEntries, hasLength(4));
      vault.setTagFilter('travail');
      expect(vault.visibleEntries.map((e) => e.title), [
        'GitHub',
        'Serveur prod',
      ]);
      vault.setTagFilter('');
      expect(vault.visibleEntries, hasLength(4));
    });

    testWidgets('default "Tag": everything is listed', (tester) async {
      await pumpVault(tester);

      expect(vault.tagFilter, isEmpty);
      // The dropdown shows its default label.
      expect(find.text('Tag'), findsOneWidget);
      expect(find.byType(EntryTile), findsNWidgets(4));
    });

    testWidgets(
      'the tag filter is at the end of the row (after "Réutilisés")',
      (tester) async {
        await pumpVault(tester);

        double x(Finder f) => tester.getTopLeft(f).dx;
        final favorites = find.widgetWithText(FilterChip, 'Favoris');
        final all = find.widgetWithText(FilterChip, 'Tous (4)');
        final reused = find.widgetWithText(FilterChip, 'Réutilisés (0)');
        final tag = find.byType(DropdownButton<String>);
        expect(reused, findsOneWidget);
        expect(tag, findsOneWidget);

        // Row order: Favoris, Tous, Réutilisés, then the tag.
        expect(x(favorites), lessThan(x(all)));
        expect(x(all), lessThan(x(reused)));
        expect(x(reused), lessThan(x(tag)));
      },
    );

    testWidgets('selecting a tag restricts the list', (tester) async {
      await pumpVault(tester);

      await tester.tap(find.text('Tag'));
      await tester.pumpAndSettle();
      // Menu: the "Tag" item + one item per distinct tag.
      expect(find.text('import'), findsOneWidget);
      expect(find.text('travail'), findsOneWidget);
      expect(find.text('banque'), findsOneWidget);

      await tester.tap(find.text('travail'));
      await tester.pumpAndSettle();

      expect(vault.tagFilter, 'travail');
      expect(find.byType(EntryTile), findsNWidgets(2));
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
      expect(find.text('Banque'), findsNothing);
      expect(find.text('Sans tag'), findsNothing);

      // Back to "Tag": reopen the menu (the button shows the selected tag),
      // then pick the "Tag" item.
      await tester.tap(find.text('travail').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tag'));
      await tester.pumpAndSettle();

      expect(vault.tagFilter, isEmpty);
      expect(find.byType(EntryTile), findsNWidgets(4));
    });

    testWidgets('the tag filter combines with the search', (tester) async {
      await pumpVault(tester);

      vault.setSearchQuery('prod'); // only matches "Serveur prod"
      vault.setTagFilter('banque');
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsNothing);

      vault.setTagFilter('travail');
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
    });
  });

  group('VaultScreen — selection (long press) + bulk delete', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      created.rootGroup.createEntry()
        ..title = 'GitHub'
        ..url = 'https://github.com'
        ..password = 'pw-1';
      created.rootGroup.createEntry()
        ..title = 'Banque'
        ..url = 'https://bank.com'
        ..password = 'pw-2';
      created.rootGroup.createEntry()
        ..title = 'Serveur'
        ..url = 'https://srv.com'
        ..password = 'pw-3';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
      // Default "Favoris"; this group tests the selection → "Tout".
      vault.setFilter(EntryFilter.all);
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Future<void> pumpVault(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('long press → selection mode (checkboxes + bar)', (
      tester,
    ) async {
      await pumpVault(tester);
      expect(find.byType(Checkbox), findsNothing);

      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();

      // Selection mode: one checkbox per entry, counter at 1, GitHub checked.
      expect(find.byType(Checkbox), findsNWidgets(3));
      expect(find.text('1 sélectionnée'), findsOneWidget);
      final ghBox = find.descendant(
        of: find.widgetWithText(Card, 'GitHub'),
        matching: find.byType(Checkbox),
      );
      expect(tester.widget<Checkbox>(ghBox).value, isTrue);
    });

    testWidgets('multiple selection then delete with confirmation', (
      tester,
    ) async {
      await pumpVault(tester);
      expect(vault.allEntries, hasLength(3));

      // GitHub (long press) + Banque (tap) → 2 selected.
      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Banque'));
      await tester.pumpAndSettle();
      expect(find.text('2 sélectionnées'), findsOneWidget);

      // Delete → confirmation dialog.
      await tester.tap(find.byTooltip('Supprimer'));
      await tester.pumpAndSettle();
      expect(
        find.text('Supprimer les entrées sélectionnées ?'),
        findsOneWidget,
      );
      expect(
        find.text('2 entrées seront déplacées vers la corbeille.'),
        findsOneWidget,
      );

      // Confirm: both entries go to the recycle bin, selection mode ends.
      // Leaving selection mode is synchronous (before the save): after
      // pumpAndSettle, no more checkboxes and the list reflects the deletion.
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      expect(vault.allEntries, hasLength(1));
      expect(vault.allEntries.single.title, 'Serveur');
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('2 sélectionnées'), findsNothing);
    });

    testWidgets('"Terminé" leaves selection mode without deleting', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNWidgets(3));

      await tester.tap(find.byTooltip('Terminé'));
      await tester.pumpAndSettle();

      expect(find.byType(Checkbox), findsNothing);
      expect(vault.allEntries, hasLength(3));
    });

    testWidgets('"Tout sélectionner" checks then unchecks everything', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Tout sélectionner'));
      await tester.pumpAndSettle();
      expect(find.text('3 sélectionnées'), findsOneWidget);

      // Tap again: deselect everything → back to normal mode.
      await tester.tap(find.byTooltip('Tout désélectionner'));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
    });
  });

  group('VaultScreen — "Réutilisés" tab (grouping)', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      // Three entries sharing the same password (in reverse alphabetical order)
      // and one unique entry: only the first ones must form a group.
      for (final title in ['GitHub', 'Banque', 'Zulu']) {
        created.rootGroup.createEntry()
          ..title = title
          ..url = 'https://${title.toLowerCase()}.com'
          ..password = 'mot-de-passe-partage';
      }
      created.rootGroup.createEntry()
        ..title = 'Serveur'
        ..url = 'https://srv.com'
        ..password = 'mot-de-passe-unique';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await deleteTempDir(tempDir);
    });

    Future<void> pumpVault(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Vertical position of the [finder] widget in the list.
    double dy(WidgetTester tester, Finder finder) =>
        tester.getTopLeft(finder).dy;

    testWidgets('entries sharing a password → one group, side by side', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.tap(find.text('Réutilisés (3)'));
      await tester.pumpAndSettle();

      expect(vault.filter, EntryFilter.reused);
      // A single header: the group of 3 ("Serveur" is unique, hence absent).
      expect(find.text('Mot de passe partagé par 3 entrées'), findsOneWidget);
      expect(find.byType(EntryTile), findsNWidgets(3));

      // Members are adjacent and sorted by title, right under the header (not
      // in vault order).
      final header = find.text('Mot de passe partagé par 3 entrées');
      expect(dy(tester, header), lessThan(dy(tester, find.text('Banque'))));
      expect(
        dy(tester, find.text('Banque')),
        lessThan(dy(tester, find.text('GitHub'))),
      );
      expect(
        dy(tester, find.text('GitHub')),
        lessThan(dy(tester, find.text('Zulu'))),
      );
    });

    testWidgets('a search isolating one member removes the header', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.tap(find.text('Réutilisés (3)'));
      await tester.pumpAndSettle();
      expect(find.text('Mot de passe partagé par 3 entrées'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'zulu');
      await tester.pumpAndSettle();

      // A single visible member: nothing left to report, but the entry is still
      // listed.
      expect(find.text('Mot de passe partagé par 3 entrées'), findsNothing);
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Zulu'), findsOneWidget);
    });
  });

  group('VaultScreen — add buttons ("+" and 2FA QR)', () {
    late Directory tempDir;
    late VaultController vault;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('mp-add');
      final file = File(p.join(tempDir.path, 'v.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      created.rootGroup.createEntry()
        ..title = 'GitHub'
        ..password = 'pw-1234';
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async => deleteTempDir(tempDir));

    Future<void> pumpVault(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: _app(const VaultScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('the add button is a plain "+" icon', (tester) async {
      await pumpVault(tester);

      // No more extended FAB: the label is no longer displayed, only the icon
      // is left (and the label as a tooltip, for accessibility/hover).
      final fab = find.ancestor(
        of: find.byIcon(Icons.add),
        matching: find.byType(FloatingActionButton),
      );
      expect(fab, findsOneWidget);
      expect(
        find.descendant(of: fab, matching: find.byType(Text)),
        findsNothing,
      );
      expect(find.byTooltip('Nouvelle entrée'), findsOneWidget);
      expect(
        find.widgetWithText(FloatingActionButton, 'Nouvelle entrée'),
        findsNothing,
      );
    });

    testWidgets('the 2FA QR button is present (platform with a camera)', (
      tester,
    ) async {
      await pumpVault(tester);

      // `flutter test` simulates Android → `hasCamera` is true, the QR button
      // is offered above the "+".
      expect(find.byIcon(Icons.qr_code_scanner), findsOneWidget);
      expect(find.byTooltip('Ajouter depuis un QR code 2FA'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNWidgets(2));
    });

    testWidgets('tapping the "+" opens the creation form', (tester) async {
      await pumpVault(tester);
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      expect(find.byType(EntryEditScreen), findsOneWidget);
      // The creation form opens, the title is mandatory and comes first.
      expect(find.text('Titre *'), findsOneWidget);
    });
  });

  group('EntryEditScreen — creation pre-filled from a 2FA QR', () {
    testWidgets('title, username, URL and OTP URI are filled', (tester) async {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/GitHub:alice@github.com'
        '?secret=JBSWY3DPEHPK3PXP&issuer=GitHub',
      );
      expect(draft, isNotNull);
      await tester.pumpWidget(_app(EntryEditScreen(draft: draft)));

      // Form fields pre-filled (the user only has to type the password, absent
      // from the QR code).
      expect(find.text('GitHub'), findsWidgets); // title + dropdown item
      expect(find.text('alice@github.com'), findsOneWidget);
      expect(find.text('https://github.com'), findsOneWidget);
      expect(
        find.textContaining('otpauth://totp/GitHub:alice@github.com'),
        findsOneWidget,
      );
      // "Web" type selected, login fields shown.
      expect(find.text('Web'), findsOneWidget);
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
    });

    testWidgets('a draft with entry= is rejected (assert)', (tester) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()..title = 'X';
      expect(
        () => EntryEditScreen(entry: entry, draft: EntryDraft()),
        throwsAssertionError,
      );
    });
  });
}
