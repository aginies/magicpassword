import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:http/testing.dart';

import 'package:magicpassword/sync/http_transport.dart';

/// Un client qui rend la main **avec les en-têtes seulement** : le corps arrive
/// sur un flux qui ne produit jamais rien. C'est le scénario d'un serveur qui
/// répond `200` puis bloque — celui que `_http.send()` ne bornait pas.
class _StallingClient extends http.BaseClient {
  _StallingClient();

  int sends = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends += 1;
    final controller = StreamController<List<int>>();
    return Future.value(
      http.StreamedResponse(
        controller.stream,
        200,
        // Un content-length non nul pousse `fromStream` à attendre la fin.
        contentLength: 1000,
        headers: {'content-type': 'application/json'},
      ),
    );
  }
}

void main() {
  const short = Duration(milliseconds: 50);

  test('send() borne la lecture du corps, pas seulement les en-têtes', () async {
    final client = _StallingClient();
    final transport = SyncTransport(
      'https://x',
      httpClient: client,
      timeout: short,
    );

    // Sans timeout sur la lecture, cet appel n'aboutit jamais : le corps ne
    // vient pas et `Response.fromStream()` attendrait une fin invisible.
    await expectLater(
      transport.send('GET', 'ping'),
      throwsA(isA<SyncNetworkException>()),
    );
    expect(client.sends, 1);
  });

  test('requestTimeout remplace le timeout par défaut', () async {
    final transport = SyncTransport(
      'https://x',
      httpClient: _StallingClient(),
      timeout: const Duration(seconds: 30),
    );

    final watch = Stopwatch()..start();
    await expectLater(
      transport.send(
        'GET',
        'probe',
        requestTimeout: Duration(milliseconds: 20),
      ),
      throwsA(isA<SyncNetworkException>()),
    );
    watch.stop();

    // La sonde de joignabilité doit répondre vite : on vérifie qu'elle ne tombe
    // pas sous le timeout par défaut de 30 s.
    expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
  });

  test('un serveur injoignable devient SyncNetworkException', () async {
    final transport = SyncTransport(
      'https://127.0.0.1:1',
      timeout: short,
    );
    await expectLater(
      transport.send('GET', 'ping'),
      throwsA(isA<SyncNetworkException>()),
    );
  });

  test('un corps complet est renvoyé tel quel', () async {
    final transport = SyncTransport(
      'https://x',
      httpClient: MockClient(
        (_) async => http.Response('{"ok":true}', 200),
      ),
      timeout: short,
    );

    final res = await transport.send('GET', 'ping');
    expect(res.statusCode, 200);
    expect(res.body, '{"ok":true}');
  });
}