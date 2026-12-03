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

/// Stateful child: [last] keeps a reference to the current State, to detect an
/// unmount/remount (a new instance means the state was lost).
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

/// Regression: when the blocking sync veil appears/disappears, the child must
/// stay at the same place in the tree. Before the fix, [SyncProgressGate]
/// returned `child` as is (no veil) or `child` inside a Stack (with a veil):
/// switching changed the position of the element, and Flutter unmounted and
/// remounted the whole subtree — losing the Navigator, the pushed routes
/// (detail/edit) and the text controllers (the search box appeared "empty"
/// while the list stayed filtered, the query living in the VaultController).
void main() {
  testWidgets('the sync veil does not destroy the children state', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    // The login stays pending until [loginGate] is completed: this keeps
    // isSyncBlocking at true, then flips it to false (401 failure).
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

    // A blocking sync starts (login pending): the veil appears.
    final connect = sync.connect('http://127.0.0.1:1', 'a@b.c', 'pw');
    await tester.pump();
    expect(sync.isSyncBlocking, isTrue);
    expect(find.text('Synchronisation en cours…'), findsOneWidget);
    // The child state is preserved while the veil is up.
    expect(_ProbeState.last, same(firstState));

    // The sync ends (401 failure): the veil disappears.
    loginGate.complete(http.Response('{"error":"invalid credentials"}', 401));
    await expectLater(connect, throwsA(isA<SyncAuthException>()));
    await tester.pump();
    expect(sync.isSyncBlocking, isFalse);
    expect(find.text('Synchronisation en cours…'), findsNothing);
    // The child is the same one (no remount) and its state is intact.
    expect(_ProbeState.last, same(firstState));
    expect(find.text('count: 1'), findsOneWidget);
  });

  // AMOLED theme: the veil card was painted with the theme's default colour
  // (#0A0A0A, elevation 0) on a black background itself darkened by the
  // barrier → invisible panel, hence a "black screen" during a blocking sync.
  // The card must keep an explicit, readable surface.
  testWidgets('the veil stays visible in the AMOLED theme', (tester) async {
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
