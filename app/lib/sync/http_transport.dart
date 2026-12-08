import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Exceptions de synchronisation.
///
/// Vivent ici, et non dans [SyncClient], parce que les **deux** clients d'API —
/// coffre ([SyncClient]) et groupes de partage ([GroupClient]) — les lèvent et
/// les rattrapent : c'est le vocabulaire d'erreur du transport, pas celui d'un
/// client. [sync_client.dart] les ré-exporte pour ne pas imposer un nouvel
/// import aux appelants.
class SyncException implements Exception {
  SyncException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => 'SyncException($status): $message';
}

/// Jeton refusé : identifiants invalides, ou session expirée.
class SyncAuthException extends SyncException {
  SyncAuthException(super.message, [super.status]);
}

/// 409 : conflit (email déjà pris, ou coffre serveur plus récent).
class SyncConflictException extends SyncException {
  SyncConflictException(super.message, this.currentBlob, [super.status = 409]);
  final Uint8List? currentBlob;
}

/// 423 : le coffre est verrouillé par un autre appareil (protocole
/// `lock → pull → push → unlock`). [lockedBy] est le label de session du
/// détenteur (« Vos appareils »), `''` si inconnu ; [expiresAt] en
/// millisecondes epoch — le plus tôt où le verrou pourra être repris.
class SyncVaultLockedException extends SyncException {
  SyncVaultLockedException(
    String message, {
    this.lockedBy = '',
    this.expiresAt = 0,
  }) : super(message, 423);
  final String lockedBy;
  final int expiresAt;
}

/// Erreur réseau (pas de serveur, timeout, DNS, …).
class SyncNetworkException extends SyncException {
  SyncNetworkException(String message) : super(message, null);
}

/// URL de serveur acceptable : **https obligatoire** — le mot de passe serveur
/// et le jeton Bearer transitent dans les requêtes ; en http ils seraient
/// lisibles sur le réseau en clair. `http` n'est toléré que sur localhost (dev/tests).
bool isAllowedServerUrl(String url) {
  final trimmed = url.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return false;
  if (uri.scheme == 'https') return true;
  if (uri.scheme == 'http') {
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1' || host == '::1';
  }
  return false;
}

/// Nettoie et valide une URL de serveur (barres finales retirées).
///
/// Lève [SyncException] si [isAllowedServerUrl] la refuse.
String normalizeServerUrl(String url) {
  final trimmed = url.trim().replaceFirst(RegExp(r'/+$'), '');
  if (!isAllowedServerUrl(trimmed)) {
    throw SyncException(
      'URL de serveur refusée : https:// requis (http:// toléré uniquement sur localhost)',
    );
  }
  return trimmed;
}

/// Plumbing HTTP bas niveau partagé par les clients de synchronisation.
///
/// [SyncClient] (coffre) et [GroupClient] (groupes de partage) parlent au
/// **même serveur**, avec le **même jeton**, et faisaient deux fois le même
/// travail : URL, en-têtes JSON, `jsonEncode` du corps, timeout,
/// `Response.fromStream`, et la même traduction d'erreur. Ce qui les opposait —
/// `client.post()` d'un côté, `client.send(Request)` de l'autre — produit le
/// même flux : `BaseClient.post()` construit un `Request` puis appelle `send()`
/// + `Response.fromStream()`.
///
/// Une classe plutôt que des fonctions libres : l'URL normalisée, le client et
/// le timeout sont l'état commun, et `close()` doit refermer le client.
///
/// Ce qui **differait vraiment** — les statuts traduits en erreur
/// d'authentification — reste à appeler : voir [requireOk].
class SyncTransport {
  SyncTransport(
    String serverUrl, {
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 15),
  }) : serverUrl = normalizeServerUrl(serverUrl),
       _http = httpClient ?? http.Client();

  /// URL de base, normalisée (sans barre finale, https garanti).
  final String serverUrl;

  /// Timeout par requête : sans lui, un serveur injoignable (IP blackholée)
  /// bloquerait indéfiniment l'appelant — `SyncService.pullIfNeeded` est appelé
  /// dans `main()` avant `runApp`, donc le lancement de l'app lui-même.
  ///
  /// Il borne l'**échange entier** (envoi + lecture du corps), pas seulement
  /// l'établissement de la connexion : voir [send].
  final Duration timeout;

  final http.Client _http;

  /// En-têtes d'une requête JSON (corps et réponse).
  static const Map<String, String> jsonHeaders = {
    'content-type': 'application/json',
    'accept': 'application/json',
  };

  /// En-têtes d'une requête authentifiée par jeton de session.
  static Map<String, String> authHeaders(String token) => {
    'authorization': 'Bearer $token',
    ...jsonHeaders,
  };

  Uri uri(String path) => Uri.parse('$serverUrl/$path');

  /// Envoie une requête et renvoie sa réponse **sans en juger le statut** :
  /// à [requireOk] (ou à un test sur [http.Response.statusCode]) de trancher.
  ///
  /// [body] est encodé en JSON ici, pas par l'appelant. [headers] remplace les
  /// en-têtes JSON par défaut (`const {}` pour une requête anonyme).
  /// [requestTimeout] remplace [timeout] pour une sonde de joignabilité, qui
  /// doit répondre vite.
  ///
  /// Toute panne (refus, DNS, timeout) devient [SyncNetworkException] :
  /// l'appelant n'a qu'un seul type d'erreur réseau à gérer.
  ///
  /// Le timeout couvre l'**échange entier**, en-têtes comprises *et* lecture du
  /// corps : `_http.send()` rend la main dès les en-têtes reçus, si bien qu'un
  /// timeout posé sur lui seul laisserait `Response.fromStream()` sans borne —
  /// un serveur qui envoie ses en-têtes puis bloque son corps figerait
  /// l'appelant indéfiniment. D'où le `Future` englobant les deux phases, sur
  /// lequel le timeout est posé une seule fois.
  Future<http.Response> send(
    String method,
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? headers,
    Duration? requestTimeout,
  }) async {
    final request = http.Request(method, uri(path))
      ..headers.addAll(headers ?? jsonHeaders);
    if (body != null) request.body = jsonEncode(body);
    try {
      final Future<http.Response> exchange = () async {
        final streamed = await _http.send(request);
        return http.Response.fromStream(streamed);
      }();
      return await exchange.timeout(requestTimeout ?? timeout);
    } catch (e) {
      throw SyncNetworkException('réseau : $e');
    }
  }

  /// Lève si [res] n'est pas 2xx, avec le message du serveur.
  ///
  /// Le message vient du champ `error` du corps JSON (sinon `HTTP <statut>`) :
  /// c'est ce que l'UI affiche tel quel. [authStatuses] liste les statuts
  /// traduits en [SyncAuthException] ; les autres montent en [SyncException].
  void requireOk(http.Response res, {Set<int> authStatuses = const {401}}) {
    if (res.statusCode >= 200 && res.statusCode < 300) return;
    String message;
    try {
      message =
          (jsonDecode(res.body) as Map<String, dynamic>)['error'] as String? ??
          'HTTP ${res.statusCode}';
    } catch (_) {
      message = 'HTTP ${res.statusCode}';
    }
    if (authStatuses.contains(res.statusCode)) {
      throw SyncAuthException(message, res.statusCode);
    }
    throw SyncException(message, res.statusCode);
  }

  /// Ferme le client HTTP sous-jacent (libère les connexions).
  void close() => _http.close();
}
