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

void main() {
  group('UnlockScreen', () {
    testWidgets('affiche le numéro de version en bas de l’écran', (tester) async {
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
    testWidgets('affiche 5 segments et le libellé du niveau', (tester) async {
      await tester.pumpWidget(
        _app(Scaffold(body: StrengthMeterWidget(password: 'a'))),
      );
      // 5 segments de mètre.
      expect(find.byType(AnimatedContainer), findsNWidgets(5));
      // Libellé du niveau (très faible pour 'a').
      expect(find.text('Très faible'), findsOneWidget);
    });

    testWidgets('mot de passe fort → niveau fort', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: StrengthMeterWidget(
              password: 'correct-horse-battery-staple-9X!',
            ),
          ),
        ),
      );
      // Un mot de passe aléatoire long doit scorer fort / très fort.
      expect(
        find.text('Fort').evaluate().isNotEmpty ||
            find.text('Très fort').evaluate().isNotEmpty,
        isTrue,
      );
    });

    testWidgets('visible=false ne rend rien', (tester) async {
      await tester.pumpWidget(
        _app(
          Scaffold(body: StrengthMeterWidget(password: 'abc', visible: false)),
        ),
      );
      expect(find.byType(AnimatedContainer), findsNothing);
    });
  });

  group('AutoLock', () {
    test('déclenche onLock après le timeout', () async {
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

    test('reset redémarre la minuterie', () async {
      var count = 0;
      final al = AutoLock(
        timeout: const Duration(milliseconds: 40),
        onLock: () => count++,
      );
      al.reset();
      await Future<void>.delayed(const Duration(milliseconds: 25));
      al.reset(); // redémarre
      await Future<void>.delayed(const Duration(milliseconds: 25));
      // Pas encore déclenché (50 ms < 40 ms depuis le reset).
      expect(count, 0);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(count, 1);
    });

    test('timeout nul ne déclenche jamais', () async {
      var locked = false;
      final al = AutoLock(timeout: Duration.zero, onLock: () => locked = true);
      al.reset();
      expect(al.isArmed, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(locked, isFalse);
    });
  });

  group('EntryEditScreen — champs de connexion par type', () {
    testWidgets('web : utilisateur + mot de passe affichés', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
    });

    testWidgets('carte : utilisateur + mot de passe masqués', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      // Ouvre le dropdown de type et sélectionne « Carte ».
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Carte'));
      await tester.pumpAndSettle();
      expect(find.text('Utilisateur'), findsNothing);
      expect(find.text('Mot de passe'), findsNothing);
      expect(find.text('Numéro'), findsOneWidget);
    });

    testWidgets('identité : utilisateur + mot de passe masqués', (
      tester,
    ) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      // Ouvre le dropdown de type et sélectionne « Identité ».
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Identité'));
      await tester.pumpAndSettle();
      expect(find.text('Utilisateur'), findsNothing);
      expect(find.text('Mot de passe'), findsNothing);
      expect(find.text('Nom complet'), findsOneWidget);
    });

    testWidgets('serveur : champs de connexion affichés (nouveaux types)', (
      tester,
    ) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Serveur'));
      await tester.pumpAndSettle();
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
    });

    testWidgets('clé API : type de plein droit, secret affiché en premier', (
      tester,
    ) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      await tester.tap(find.byType(DropdownButtonFormField<EntryType>));
      await tester.pumpAndSettle();
      // Le type « Clé API » figure dans la liste des types (comme Web, Carte…).
      await tester.tap(find.text('Clé API').last);
      await tester.pumpAndSettle();

      // Le champ secret de la clé passe avant le mot de passe, et les champs
      // de connexion restent disponibles (endpoint, compte, second secret).
      // Deux occurrences de « Clé API » : le type sélectionné dans la liste
      // déroulante et le libellé du champ secret.
      expect(find.text('Clé API'), findsNWidgets(2));
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Clé API').last).dy,
        lessThan(tester.getTopLeft(find.text('Mot de passe')).dy),
      );
    });

    testWidgets('options de génération masquées jusqu’au clic « Générer »', (
      tester,
    ) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      // Par défaut : ni slider de longueur, ni cases de caractères.
      expect(find.byType(Slider), findsNothing);
      expect(find.text('minuscules'), findsNothing);
      // Clic sur « Générer » : un mdp est posé et les options apparaissent.
      await tester.tap(find.byTooltip('Générer'));
      await tester.pump();
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('minuscules'), findsOneWidget);
    });

    testWidgets('champ URI otpauth:// présent (section 2FA)', (tester) async {
      await tester.pumpWidget(_app(EntryEditScreen()));
      expect(find.text('Code 2FA (TOTP)'), findsOneWidget);
      expect(find.text('URI otpauth://'), findsOneWidget);
    });
  });

  group('EntryDetailScreen — bloc mot de passe conditionnel', () {
    testWidgets('carte sans mdp : pas de bloc mot de passe', (tester) async {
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

    testWidgets('web avec mdp : bloc mot de passe affiché', (tester) async {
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

    testWidgets('identité : numéro passeport et CNI affichés', (tester) async {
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

    testWidgets('TOTP : code 6 chiffres + compte à rebours affichés', (
      tester,
    ) async {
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
      // Libellé « Code 2FA ».
      expect(find.text('Code 2FA'), findsOneWidget);
      // Le code est affiché « 123 456 » (6 chiffres, espacés en deux moitiés).
      final texts = find
          .byType(Text)
          .evaluate()
          .map((w) => (w.widget as Text).data ?? '');
      expect(
        texts.any((t) => RegExp(r'^\d{3} \d{3}$').hasMatch(t)),
        isTrue,
        reason: 'code TOTP 6 chiffres attendu, trouvé: $texts',
      );
      // Le compte à rebours affiche un nombre de secondes (1..30).
      expect(
        texts.any((t) => RegExp(r'^([1-9]|1\d|2\d|30)$').hasMatch(t)),
        isTrue,
        reason: 'seconde du compte à rebours attendue, trouvé: $texts',
      );
    });

    testWidgets('sans otpAuth : pas de carte TOTP', (tester) async {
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

  group('RootShell — verrouillage détruit les routes poussées', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      // Vrai coffre (config KDF rapide) sur un fichier temporaire.
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      await file.writeAsBytes(await created.save(), flush: true);
      vault = VaultController(vaultPath: file.path);
      await vault.unlock('master');
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
    });

    /// Pompe l'app complète avec les 3 providers (Settings, VaultController,
    /// SyncService) — la coquille (IndexedStack) construit aussi Réglages.
    Future<void> pumpApp(WidgetTester tester, Settings settings) async {
      final prefs = await SharedPreferences.getInstance();
      final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<Settings>.value(value: settings),
            ChangeNotifierProvider<VaultController>.value(value: vault),
            ChangeNotifierProvider<SyncService>.value(value: sync),
          ],
          child: const MagicPasswordApp(),
        ),
      );
    }

    testWidgets('pas d’écran d’édition orphelin après verrouillage', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0; // auto-lock désactivé (verrouillage manuel)
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Coffre déverrouillé → coquille avec le bouton d'ajout : une icône
      // « + » (tooltip = libellé), sans texte dans le bouton.
      expect(find.byTooltip('Nouvelle entrée'), findsOneWidget);

      // On pousse l'écran d'édition (sur le sous-navigateur du coffre).
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      expect(find.text('Nouvelle entrée'), findsOneWidget);

      // Verrouillage : le sous-navigateur (et l'écran d'édition) est détruit,
      // on retombe sur l'écran de déblocage.
      vault.lock();
      await tester.pumpAndSettle();
      expect(find.text('Nouvelle entrée'), findsNothing);
      expect(find.text('Mot de passe maître'), findsOneWidget);
    });

    testWidgets('le verrouillage referme les dialogues ouverts', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0; // verrouillage manuel, pas de minuterie
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Comme tout `showDialog` de l'app : la route est poussée sur le
      // navigateur RACINE, donc au-dessus de la coquille.
      showDialog<void>(
        context: tester.element(find.byType(VaultScreen)),
        builder: (_) => const AlertDialog(title: Text('Dialogue de test')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Dialogue de test'), findsOneWidget);

      // Auto-verrouillage (ou bouton « verrouiller ») : le dialogue ne doit pas
      // rester affiché par-dessus la demande de mot de passe.
      vault.lock();
      await tester.pumpAndSettle();

      expect(find.text('Dialogue de test'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Mot de passe maître'), findsOneWidget);
    });

    testWidgets('le verrouillage referme aussi une feuille modale', (
      tester,
    ) async {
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

    testWidgets('verrouiller sans dialogue ne casse rien', (tester) async {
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

    testWidgets('bascule d’onglet fonctionne (scaffold du sous-navigateur)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Onglet Coffre par défaut : pas de contenu Réglages.
      expect(find.text('Auto-verrouillage'), findsNothing);

      // On bascule sur l'onglet Réglages (destination de la NavigationBar).
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text('Réglages'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Auto-verrouillage'), findsOneWidget);
    });

    testWidgets('barre du bas compacte : icônes seules, libellés masqués', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Plus de texte sous les icônes : la barre ne prend plus la moitié de
      // l'écran en hauteur.
      final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
      expect(bar.labelBehavior, NavigationDestinationLabelBehavior.alwaysHide);
      expect(tester.getSize(find.byType(NavigationBar)).height, 64);

      // Les libellés restent dans l'arbre (info-bulle + lecteurs d'écran)
      // mais sont fondus à zéro : « Coffre », « Réglages », « À propos » ne
      // s'affichent pas.
      for (final label in ['Coffre', 'Réglages', 'À propos']) {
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
      // Accessibilité conservée : chaque destination garde son libellé, pour
      // l'info-bulle d'appui long et pour les lecteurs d'écran.
      final tips = tester
          .widgetList<Tooltip>(
            find.descendant(
              of: find.byType(NavigationBar),
              matching: find.byType(Tooltip),
            ),
          )
          .map((t) => t.message)
          .toList();
      expect(tips, ['Coffre', 'Réglages', 'À propos']);
    });

    testWidgets('onglet « À propos » (barre du bas) ouvre la page', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // L'onglet « À propos » est présent dans la barre du bas (à droite).
      final aboutTab = find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('À propos'),
      );
      expect(aboutTab, findsOneWidget);

      // On l'ouvre : la page À propos s'affiche.
      await tester.tap(aboutTab);
      await tester.pumpAndSettle();
      expect(find.text('À propos de MagicPassword'), findsOneWidget);
      expect(find.text('ML-KEM-768 + X25519'), findsOneWidget);
      expect(find.text('Antoine Giniès'), findsOneWidget);
    });

    testWidgets('changement de langue (EN) met à jour l’interface', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final settings = await Settings.load();
      settings.autoLockMinutes = 0;
      settings.locale = const Locale('fr');

      await pumpApp(tester, settings);

      // Français par défaut : le « + » porte le libellé en tooltip (le bouton
      // n'affiche plus de texte).
      expect(find.byTooltip('Nouvelle entrée'), findsOneWidget);

      // Bascule sur l'anglais : l'interface se met à jour.
      settings.locale = const Locale('en');
      await tester.pumpAndSettle();
      expect(find.byTooltip('New entry'), findsOneWidget);
      expect(find.byTooltip('Nouvelle entrée'), findsNothing);
    });
  });

  group('ShareScreen — partage de secret par QR', () {
    testWidgets('envoyer : collage d’une clé du destinataire → QR chiffré', (
      tester,
    ) async {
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

      // Mode Envoyer par défaut : sélecteur de secret + scan/coller.
      expect(find.text('Secret à partager'), findsOneWidget);

      // Génère une clé de destinataire valide (keyPayload en base64).
      final (pk, _) = QrShare.newIdentity();
      final keyB64 = base64.encode(QrShare.keyPayload(pk));

      // Ouvre le repli « Coller », colle la clé, valide.
      await tester.tap(find.byType(ExpansionTile));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), keyB64);
      await tester.tap(find.widgetWithText(FilledButton, 'Coller'));
      await tester.pumpAndSettle();

      // Le QR chiffré apparaît.
      expect(find.text('QR à faire scanner au destinataire'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
    });

    testWidgets('recevoir : clé publique affichée + scan/coller', (tester) async {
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

      // Bascule sur Recevoir : notre clé publique est affichée.
      await tester.tap(find.text('Recevoir'));
      await tester.pumpAndSettle();
      expect(find.text('Votre clé publique'), findsOneWidget);
      expect(find.byType(QrImageView), findsOneWidget);
      expect(find.text('Scannez le QR chiffré de l’émetteur'), findsOneWidget);
    });
  });

  group('VaultScreen — logo dans la barre (responsive)', () {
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
      await tempDir.delete(recursive: true);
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

    testWidgets('étroit (smartphone) : logo seul, titre masqué', (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpVault(tester);

      expect(logo(), findsOneWidget);
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNull);
    });

    testWidgets('large (tablette/bureau) : logo + titre', (tester) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await pumpVault(tester);

      expect(logo(), findsOneWidget);
      expect(tester.widget<AppBar>(find.byType(AppBar)).title, isNotNull);
    });
  });

  group('VaultScreen — filtre par type à droite de la recherche', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      // Trois entrées de types différents (dont un type sans champ distinctif).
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
      // L'écran ouvre par défaut sur « Favoris » ; ce groupe teste le filtre
      // par type, on se place donc sur « Tout ».
      vault.setFilter(EntryFilter.all);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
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

    testWidgets('défaut « tous les types » : tout est listé', (tester) async {
      await pumpVault(tester);

      expect(find.byType(EntryTypeFilterButton), findsOneWidget);
      expect(vault.typeFilter, isNull);
      expect(find.byType(EntryTile), findsNWidgets(3));
    });

    testWidgets('sélectionner un type restreint la liste', (tester) async {
      await pumpVault(tester);

      await tester.tap(find.byType(EntryTypeFilterButton));
      await tester.pumpAndSettle();
      // Menu : l'entrée « Tous les types » + un item par type.
      expect(find.text('Tous les types'), findsOneWidget);

      await tester.tap(find.text('Serveur'));
      await tester.pumpAndSettle();

      expect(vault.typeFilter, EntryType.server);
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
      expect(find.text('GitHub'), findsNothing);

      // Retour à « Tous les types ».
      await tester.tap(find.byType(EntryTypeFilterButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tous les types'));
      await tester.pumpAndSettle();

      expect(vault.typeFilter, isNull);
      expect(find.byType(EntryTile), findsNWidgets(3));
    });

    testWidgets('le filtre par type se combine avec la recherche', (
      tester,
    ) async {
      await pumpVault(tester);

      vault.setSearchQuery('prod'); // ne matche que « Serveur prod »
      vault.setTypeFilter(EntryType.identity);
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsNothing);

      vault.setTypeFilter(EntryType.server);
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
    });
  });

  group('VaultScreen — compteur sur la puce « Tous »', () {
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
      await tempDir.delete(recursive: true);
    });

    testWidgets('affiche le nombre total d’entrées entre parenthèses',
        (tester) async {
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

    testWidgets('recherche active : « Filtrés (N) » au lieu du total',
        (tester) async {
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

      // « github » ne matche que l'entrée GitHub.
      await tester.enterText(find.byType(EditableText), 'github');
      await tester.pumpAndSettle();

      expect(find.text('Filtrés (1)'), findsOneWidget);
      expect(find.text('Tous (2)'), findsNothing);

      // Le X de la barre de recherche restaure le total.
      await tester.tap(find.byIcon(Icons.clear));
      await tester.pumpAndSettle();
      expect(find.text('Tous (2)'), findsOneWidget);
    });

    testWidgets('saisir une recherche bascule sur l’onglet « Tous »',
        (tester) async {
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

      // Écran ouvert sur « Favoris » : aucune des deux entrées n'en fait
      // partie, la liste est vide.
      expect(vault.filter, EntryFilter.favorites);
      expect(find.byType(EntryTile), findsNothing);

      await tester.enterText(find.byType(EditableText), 'github');
      await tester.pumpAndSettle();

      // La recherche n'est plus bornée à l'onglet courant : elle bascule sur
      // « Tous » et trouve l'entrée.
      expect(vault.filter, EntryFilter.all);
      expect(
        tester.widget<FilterChip>(
          find.widgetWithText(FilterChip, 'Favoris'),
        ).selected,
        isFalse,
      );
      expect(
        tester.widget<FilterChip>(
          find.widgetWithText(FilterChip, 'Filtrés (1)'),
        ).selected,
        isTrue,
      );
      expect(find.text('GitHub'), findsOneWidget);
    });
  });

  group('VaultScreen — filtre par tag', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      // Quatre entrées : tags multiples, tag unique, tag commun, sans tag.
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
      // Défaut « Favoris » ; ce groupe teste le filtre par tag → « Tout ».
      vault.setFilter(EntryFilter.all);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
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

    test('allTags : distincts et triés', () {
      expect(vault.allTags, ['banque', 'import', 'travail']);
    });

    test('setTagFilter restreint la liste visible', () {
      expect(vault.visibleEntries, hasLength(4));
      vault.setTagFilter('travail');
      expect(
        vault.visibleEntries.map((e) => e.title),
        ['GitHub', 'Serveur prod'],
      );
      vault.setTagFilter('');
      expect(vault.visibleEntries, hasLength(4));
    });

    testWidgets('défaut « Tag » : tout est listé', (tester) async {
      await pumpVault(tester);

      expect(vault.tagFilter, isEmpty);
      // Le dropdown affiche son libellé par défaut.
      expect(find.text('Tag'), findsOneWidget);
      expect(find.byType(EntryTile), findsNWidgets(4));
    });

    testWidgets('le filtre par tag est en fin de ligne (après « Réutilisés »)',
        (tester) async {
      await pumpVault(tester);

      double x(Finder f) => tester.getTopLeft(f).dx;
      final favorites = find.widgetWithText(FilterChip, 'Favoris');
      final all = find.widgetWithText(FilterChip, 'Tous (4)');
      final reused = find.widgetWithText(FilterChip, 'Réutilisés (0)');
      final tag = find.byType(DropdownButton<String>);
      expect(reused, findsOneWidget);
      expect(tag, findsOneWidget);

      // Ordre de la rangée : Favoris, Tous, Réutilisés, puis le tag.
      expect(x(favorites), lessThan(x(all)));
      expect(x(all), lessThan(x(reused)));
      expect(x(reused), lessThan(x(tag)));
    });

    testWidgets('sélectionner un tag restreint la liste', (tester) async {
      await pumpVault(tester);

      await tester.tap(find.text('Tag'));
      await tester.pumpAndSettle();
      // Menu : l'item « Tag » + un item par tag distinct.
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

      // Retour à « Tag » : rouvrir le menu (le bouton affiche le tag
      // sélectionné), puis choisir l'item « Tag ».
      await tester.tap(find.text('travail').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tag'));
      await tester.pumpAndSettle();

      expect(vault.tagFilter, isEmpty);
      expect(find.byType(EntryTile), findsNWidgets(4));
    });

    testWidgets('le filtre par tag se combine avec la recherche', (
      tester,
    ) async {
      await pumpVault(tester);

      vault.setSearchQuery('prod'); // ne matche que « Serveur prod »
      vault.setTagFilter('banque');
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsNothing);

      vault.setTagFilter('travail');
      await tester.pumpAndSettle();
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Serveur prod'), findsOneWidget);
    });
  });

  group('VaultScreen — sélection (appui long) + suppression en lot', () {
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
      // Défaut « Favoris » ; ce groupe teste la sélection → « Tout ».
      vault.setFilter(EntryFilter.all);
    });

    tearDown(() async {
      await tempDir.delete(recursive: true);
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

    testWidgets('appui long → mode sélection (cases + barre)', (tester) async {
      await pumpVault(tester);
      expect(find.byType(Checkbox), findsNothing);

      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();

      // Mode sélection : une case par entrée, compteur à 1, GitHub cochée.
      expect(find.byType(Checkbox), findsNWidgets(3));
      expect(find.text('1 sélectionnée'), findsOneWidget);
      final ghBox = find.descendant(
        of: find.widgetWithText(Card, 'GitHub'),
        matching: find.byType(Checkbox),
      );
      expect(tester.widget<Checkbox>(ghBox).value, isTrue);
    });

    testWidgets('sélection multiple puis suppression avec confirmation', (
      tester,
    ) async {
      await pumpVault(tester);
      expect(vault.allEntries, hasLength(3));

      // GitHub (appui long) + Banque (tap) → 2 sélectionnées.
      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Banque'));
      await tester.pumpAndSettle();
      expect(find.text('2 sélectionnées'), findsOneWidget);

      // Supprimer → boîte de confirmation.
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

      // Confirmer : les 2 entrées partent à la corbeille, mode sélection fini.
      // La sortie du mode sélection est synchrone (avant le save) : après
      // pumpAndSettle, plus de cases à cocher et la liste reflète la suppression.
      await tester.tap(find.text('Supprimer'));
      await tester.pumpAndSettle();
      expect(vault.allEntries, hasLength(1));
      expect(vault.allEntries.single.title, 'Serveur');
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('2 sélectionnées'), findsNothing);
    });

    testWidgets('« Terminé » quitte le mode sélection sans supprimer', (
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

    testWidgets('« Tout sélectionner » coche puis décoche tout', (tester) async {
      await pumpVault(tester);
      await tester.longPress(find.text('GitHub'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Tout sélectionner'));
      await tester.pumpAndSettle();
      expect(find.text('3 sélectionnées'), findsOneWidget);

      // Re-tap : tout désélectionner → retour au mode normal.
      await tester.tap(find.byTooltip('Tout désélectionner'));
      await tester.pumpAndSettle();
      expect(find.byType(Checkbox), findsNothing);
    });
  });

  group('VaultScreen — onglet « Réutilisés » (regroupement)', () {
    late VaultController vault;
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('magicpassword-test');
      final file = File(p.join(tempDir.path, 'test.mpvault'));
      final created = await VaultFile.create('master', config: _fastConfig);
      // Trois entrées au même mot de passe (dans le désordre alphabétique) et
      // une entrée unique : seule la première doit former un groupe.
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
      await tempDir.delete(recursive: true);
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

    /// Position verticale du widget [finder] dans la liste.
    double dy(WidgetTester tester, Finder finder) =>
        tester.getTopLeft(finder).dy;

    testWidgets('entrées au même mot de passe → un groupe, côte à côte', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.tap(find.text('Réutilisés (3)'));
      await tester.pumpAndSettle();

      expect(vault.filter, EntryFilter.reused);
      // Un seul en-tête : le groupe de 3 (« Serveur » est unique, donc absent).
      expect(
        find.text('Mot de passe partagé par 3 entrées'),
        findsOneWidget,
      );
      expect(find.byType(EntryTile), findsNWidgets(3));

      // Membres adjacents et triés par titre, juste sous l'en-tête (et non
      // dans l'ordre du coffre).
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

    testWidgets('une recherche qui isole un membre retire l’en-tête', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.tap(find.text('Réutilisés (3)'));
      await tester.pumpAndSettle();
      expect(find.text('Mot de passe partagé par 3 entrées'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'zulu');
      await tester.pumpAndSettle();

      // Un seul membre visible : plus de doublon à signaler, mais l'entrée
      // reste listée.
      expect(find.text('Mot de passe partagé par 3 entrées'), findsNothing);
      expect(find.byType(EntryTile), findsOneWidget);
      expect(find.text('Zulu'), findsOneWidget);
    });
  });

  group('VaultScreen — boutons d’ajout (« + » et QR 2FA)', () {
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

    tearDown(() async => tempDir.delete(recursive: true));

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

    testWidgets('le bouton d’ajout est une simple icône « + »', (tester) async {
      await pumpVault(tester);

      // Plus de FAB étendu : le libellé n'est plus affiché, il ne reste que
      // l'icône (et le libellé en tooltip, pour l'accessibilité/le survol).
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
      expect(find.widgetWithText(FloatingActionButton, 'Nouvelle entrée'),
          findsNothing);
    });

    testWidgets('le bouton QR 2FA est présent (plateforme à caméra)', (
      tester,
    ) async {
      await pumpVault(tester);

      // `flutter test` simule Android → `hasCamera` est vrai, le bouton QR
      // est proposé au-dessus du « + ».
      expect(find.byIcon(Icons.qr_code_scanner), findsOneWidget);
      expect(find.byTooltip('Ajouter depuis un QR code 2FA'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNWidgets(2));
    });

    testWidgets('toucher le « + » ouvre le formulaire de création', (
      tester,
    ) async {
      await pumpVault(tester);
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      expect(find.byType(EntryEditScreen), findsOneWidget);
      // Le formulaire de création s'ouvre, titre obligatoire en tête.
      expect(find.text('Titre *'), findsOneWidget);
    });
  });

  group('EntryEditScreen — création préremplie depuis un QR 2FA', () {
    testWidgets('titre, identifiant, URL et URI OTP sont remplis', (
      tester,
    ) async {
      final draft = draftFromOtpAuthUri(
        'otpauth://totp/GitHub:alice@github.com'
        '?secret=JBSWY3DPEHPK3PXP&issuer=GitHub',
      );
      expect(draft, isNotNull);
      await tester.pumpWidget(_app(EntryEditScreen(draft: draft)));

      // Champs du formulaire préremplis (l'utilisateur n'a plus qu'à saisir
      // le mot de passe, absent du QR).
      expect(find.text('GitHub'), findsWidgets); // titre + entrée du dropdown
      expect(find.text('alice@github.com'), findsOneWidget);
      expect(find.text('https://github.com'), findsOneWidget);
      expect(
        find.textContaining('otpauth://totp/GitHub:alice@github.com'),
        findsOneWidget,
      );
      // Type « Web » sélectionné, champs de connexion affichés.
      expect(find.text('Web'), findsOneWidget);
      expect(find.text('Utilisateur'), findsOneWidget);
      expect(find.text('Mot de passe'), findsOneWidget);
    });

    testWidgets('un brouillon avec entry= est refusé (assert)', (
      tester,
    ) async {
      final vault = await VaultFile.create('master', config: _fastConfig);
      final entry = vault.rootGroup.createEntry()..title = 'X';
      expect(
        () => EntryEditScreen(entry: entry, draft: EntryDraft()),
        throwsAssertionError,
      );
    });
  });
}
