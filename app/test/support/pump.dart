import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/state/vault_controller.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/vault_screen.dart';

/// Un [MaterialApp] localisé en français — la locale des tests, puisque les
/// textes attendus sont français.
Widget testApp(Widget home) {
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('fr'),
    home: home,
  );
}

/// Ouvre l'écran du coffre sur [vault], avec un [SyncService] neuf.
///
/// Les préférences sont vidées d'abord : sinon un test hérite des valeurs
/// écrites par un précédent et l'écran affiché n'est plus celui qu'il croit.
Future<void> pumpVaultScreen(
  WidgetTester tester,
  VaultController vault,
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
      child: testApp(const VaultScreen()),
    ),
  );
  await tester.pumpAndSettle();
}