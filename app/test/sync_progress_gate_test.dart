import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:magicpassword/l10n/app_localizations.dart';
import 'package:magicpassword/l10n/delegates.dart';
import 'package:magicpassword/sync/sync_client.dart';
import 'package:magicpassword/sync/sync_service.dart';
import 'package:magicpassword/ui/theme.dart';
import 'package:magicpassword/ui/widgets/sync_progress.dart';

/// Enfant avec état : [last] garde une référence au State courant pour
/// détecter un démontage/remontage (nouvelle instance = état perdu).
class _Probe extends StatefulWidget {
  const _Probe();

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  int count = 0;
  static _ProbeState? last;

  @override
  void initState() {
    super.initState();
    last = this;
  }

  @override
  void dispose() {
    if (identical(last, this)) last = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: () => setState(() => count++),
      child: Text('count: $count'),
    );
  }
}

/// Régression : quand le voile de sync bloquant apparaît/disparaît, l'enfant
/// doit rester au même endroit dans l'arbre. Avant la correction,
/// [SyncProgressGate] retournait `child` tel quel (sans voile) ou `child`
/// dans un Stack (avec voile) : le basculement changeait la position de
/// l'élément, Flutter démonterait/remonterait tout le sous-arbre — perdant
/// le Navigateur, les routes poussées (détail/édition) et les contrôleurs
/// de texte (la recherche apparaissait « vide » alors que la liste restait
/// filtrée, le query vivant dans le VaultController).
void main() {
  testWidgets('le voile de sync ne détruit pas l\'état des enfants', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    // Le login reste en attente tant que [loginGate] n'est pas complété :
    // on peut ainsi maintenir isSyncBlocking à true, puis le faire basculer
    // à false (échec 401).
    final loginGate = Completer<http.Response>();
    final sync = SyncService(
      vaultPath: '${Directory.systemTemp.path}/gate-test-vault.mpv',
      prefs: prefs,
      clientFactory: (url) => SyncClient(
        url,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/login') {
            return loginGate.future;
          }
          return http.Response('{"error":"not found"}', 404);
        }),
      ),
    );
    addTearDown(sync.dispose);

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('fr'),
        home: ChangeNotifierProvider<SyncService>.value(
          value: sync,
          child: const SyncProgressGate(child: _Probe()),
        ),
      ),
    );

    final firstState = _ProbeState.last;
    expect(firstState, isNotNull);
    await tester.tap(find.byType(TextButton));
    await tester.pump();
    expect(firstState!.count, 1);
    expect(find.text('Synchronisation en cours…'), findsNothing);

    // Un sync bloquant démarre (login en attente) : le voile apparaît.
    final connect = sync.connect('http://127.0.0.1:1', 'a@b.c', 'pw');
    await tester.pump();
    expect(sync.isSyncBlocking, isTrue);
    expect(find.text('Synchronisation en cours…'), findsOneWidget);
    // L'état de l'enfant est préservé pendant le voile.
    expect(_ProbeState.last, same(firstState));

    // Le sync se termine (échec 401) : le voile disparaît.
    loginGate.complete(http.Response('{"error":"invalid credentials"}', 401));
    await expectLater(connect, throwsA(isA<SyncAuthException>()));
    await tester.pump();
    expect(sync.isSyncBlocking, isFalse);
    expect(find.text('Synchronisation en cours…'), findsNothing);
    // L'enfant est le même (pas de remontage) et son état est intact.
    expect(_ProbeState.last, same(firstState));
    expect(find.text('count: 1'), findsOneWidget);
  });

  // Thème AMOLED : la carte du voile était peinte avec la couleur par défaut
  // du thème (#0A0A0A, élévation 0) sur un fond noir lui-même assombri par la
  // barrière → panneau invisible, donc « écran noir » pendant un sync
  // bloquant. La carte doit garder une surface explicite et lisible.
  testWidgets('le voile reste visible en thème AMOLED', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final loginGate = Completer<http.Response>();
    final sync = SyncService(
      vaultPath: '${Directory.systemTemp.path}/gate-amoled-vault.mpv',
      prefs: prefs,
      clientFactory: (url) => SyncClient(
        url,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/login') {
            return loginGate.future;
          }
          return http.Response('{"error":"not found"}', 404);
        }),
      ),
    );
    addTearDown(sync.dispose);

    final theme = AppTheme.dark(amoled: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('fr'),
        home: ChangeNotifierProvider<SyncService>.value(
          value: sync,
          child: const SyncProgressGate(child: _Probe()),
        ),
      ),
    );

    final connect = sync.connect('http://127.0.0.1:1', 'a@b.c', 'pw');
    await tester.pump();
    expect(find.text('Synchronisation en cours…'), findsOneWidget);
    final card = tester.widget<Card>(find.byType(Card));
    expect(card.color, theme.colorScheme.surfaceContainerHigh);
    expect(card.color, isNot(theme.colorScheme.surface));

    loginGate.complete(http.Response('{"error":"invalid credentials"}', 401));
    await expectLater(connect, throwsA(isA<SyncAuthException>()));
    await tester.pump();
  });
}
