// Auto-verrouillage : ce qui compte comme « activité utilisateur ».
//
// Garde-fous de la remontée d'activité (`lib/lock/user_activity.dart` et
// `_AutoLockTicker` dans `lib/app.dart`). Sans eux, un formulaire rempli sans
// retoucher l'écran (clavier tactile Android/iOS, ou clavier physique) se
// verrouillait en pleine frappe — et le verrouillage détruit le
// sous-navigateur du coffre, donc le brouillon.
//
// Usage : flutter test test/auto_lock_activity_test.dart
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/app.dart';
import 'package:magicpassword/lock/user_activity.dart';
import 'package:magicpassword/state/group_controller.dart';
import 'package:magicpassword/state/settings.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_service.dart';

import 'support/temp_dir.dart';

/// KDF léger : les tests n'ont pas besoin des 64 Mio.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Délai d'auto-lock des tests : le minimum proposé (1 min).
const _timeout = Duration(minutes: 1);

void main() {
  late Directory tempDir;
  late VaultController vault;

  /// Le coffre avec une entrée, et l'app montée sur le coffre déverrouillé.
  Future<void> pumpApp(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = await Settings.load();
    settings.locale = const Locale('fr');
    settings.autoLockMinutes = _timeout.inMinutes;
    final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);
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
    await tester.pumpAndSettle();
    expect(vault.isUnlocked, isTrue);
  }

  /// Avance jusqu'à 40 s (donc avant le timeout de 60 s).
  Future<void> advanceToMiddle(WidgetTester tester) =>
      tester.pump(const Duration(seconds: 40));

  /// Vérifie l'état 30 s plus tard : 70 s au total, soit au-delà du timeout.
  Future<void> expectStillUnlocked(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 30));
    expect(
      vault.isUnlocked,
      isTrue,
      reason: 'l’interaction a bien repoussé la minuterie',
    );
  }

  setUp(() async {
    UserActivity.reset();
    tempDir = await Directory.systemTemp.createTemp('magicpassword-activity');
    final file = File(p.join(tempDir.path, 'vault.mpvault'));
    final created = await VaultFile.create('master', config: _fastConfig);
    created.rootGroup.createEntry()
      ..title = 'GitHub'
      ..password = 'pw-1';
    await file.writeAsBytes(await created.save(), flush: true);
    vault = VaultController(vaultPath: file.path);
    await vault.unlock('master');
  });

  tearDown(() async => deleteTempDir(tempDir));

  group('_AutoLockTicker — remontée d’activité', () {
    testWidgets('sans interaction, le coffre se verrouille', (tester) async {
      await pumpApp(tester);
      await advanceToMiddle(tester);
      await tester.pump(const Duration(seconds: 30));
      expect(vault.isUnlocked, isFalse);
    });

    testWidgets('un appui pointeur repousse la minuterie', (tester) async {
      await pumpApp(tester);
      await advanceToMiddle(tester);

      final gesture = await tester.startGesture(const Offset(10, 10));
      await gesture.cancel();

      await expectStillUnlocked(tester);
    });

    testWidgets('la frappe (clavier tactile / IME) repousse la minuterie', (
      tester,
    ) async {
      await pumpApp(tester);
      await advanceToMiddle(tester);

      // `enterText` simule le clavier tactile : mise à jour du champ par le
      // canal de saisie, sans aucun `PointerEvent` (c'est ce que fait l'IME
      // Android, qui est une fenêtre séparée).
      await tester.enterText(find.byType(EditableText).first, 'github');

      await expectStillUnlocked(tester);
    });

    testWidgets('une touche physique repousse la minuterie', (tester) async {
      await pumpApp(tester);
      // Un champ doit avoir le focus : les `KeyEvent` partent du nœud focalisé
      // et remontent la chaîne, ils ne sont pas diffusés à tout l'arbre.
      await tester.showKeyboard(find.byType(EditableText).first);
      await advanceToMiddle(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);

      await expectStillUnlocked(tester);
    });
  });

  group('champs de saisie', () {
    /// `lib/ui/unlock_screen.dart` est hors du shell déverrouillé : son champ
    /// vit sur l'écran de déblocage, où aucune minuterie ne tourne.
    const skip = {'lib/ui/unlock_screen.dart'};

    test('chaque champ de saisie signale son activité', () {
      final inputs = RegExp(r'\b(TextField|TextFormField|SearchBar)\(');
      var checked = 0;
      final offenders = <String>[];

      for (final file in Directory('lib/ui')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        // `p.split().join('/')` plutôt qu'un `replaceAll` sur `r'\\'` : sous
        // Windows le séparateur est un seul antislash, la chaîne brute
        // `r'\\'` en compte deux et ne remplaçait donc rien (le `skip` ne
        // matchait pas, `unlock_screen.dart` finissait en contrevenant).
        final path = p.split(p.relative(file.path)).join('/');
        if (skip.contains(path)) continue;
        final src = file.readAsStringSync();
        for (final match in inputs.allMatches(src)) {
          // Bloc d'arguments du widget (comptage naïf des parenthèses : les
          // chaînes littérales des décos n'en contiennent pas d'asymétrique).
          var depth = 0;
          var endIdx = match.end;
          for (; endIdx < src.length; endIdx++) {
            final c = src[endIdx];
            if (c == '(') depth++;
            if (c == ')') {
              if (depth == 0) break;
              depth--;
            }
          }
          final block = src.substring(match.end, endIdx);
          checked++;
          if (!block.contains('UserActivity.ping')) {
            final line = src.substring(0, match.start).split('\n').length;
            offenders.add('$path:$line');
          }
        }
      }

      expect(checked, greaterThanOrEqualTo(20), reason: 'balayage suspicieux');
      expect(
        offenders,
        isEmpty,
        reason: 'ces champs ne remontent pas leur activité '
            '(ajouter onChanged: … UserActivity.ping()): '
            '${offenders.join(', ')}',
      );
    });
  });
}
