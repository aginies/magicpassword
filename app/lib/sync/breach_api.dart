import 'package:http/http.dart' as http;
import 'package:magicpassword_core/magicpassword_core.dart';

import '../state/vault_controller.dart';

/// Client « Pwned Passwords » (Have I Been Pwned) — vérification de fuites
/// en **k-anonymat**.
///
/// Le cœur ([BreachChecker], dans `core/lib/vault/breach.dart`) est
/// transport-agnostic ; ce fichier ne fait que brancher HTTP. Rappel du
/// protocole : pour chaque mot de passe, seuls les **5 premiers caractères**
/// du SHA-1 (le préfixe) sont envoyés à l'API ; le mot de passe lui-même et
/// son hachage complet ne quittent **jamais** l'appareil. La comparaison du
/// suffixe se fait localement.
///
/// Fonctionnalité **opt-in** : elle n'est déclenchée que si
/// `Settings.breachCheckEnabled` est vrai *et* que l'utilisateur choisit le
/// filtre « Compromis » de l'écran du coffre (voir [VaultController]).

/// Base de l'API publique des plages « Pwned Passwords ».
const String breachRangeApiBase = 'https://api.pwnedpasswords.com/range/';

/// Timeout par requête de plage : sans lui, une IP blackholée figerait le
/// scan (et donc l'indicateur de filtre) indéfiniment.
const Duration breachRequestTimeout = Duration(seconds: 15);

/// Nombre de préfixes téléchargés **en parallèle par lot** : petit pour que
/// les résultats partiels s'affichent vite (coffre énorme) et qu'une panne
/// se signale tôt, assez grand pour que le scan avance d'un cran à chaque
/// lot.
const int breachBatchSize = 10;

/// Crée le scanner « fuites » branché sur l'API publique.
///
/// [client] est injectable pour les tests (aucun réseau) ; sinon un client
/// [http.Client] est créé pour la durée de vie de l'app. Les réponses par
/// préfixe sont cachées en mémoire pour la session (voir [BreachChecker]) :
/// un re-scan après modification ne re-télécharge que les nouveautées.
///
/// Le scan est **incrémental** : par lots de [breachBatchSize] requêtes, et
/// `onProgress` est rappelé après chaque lot avec les résultats cumulés —
/// l'UI affiche les fuites au fil de l'eau au lieu de geler jusqu'au
/// dernier lot.
///
/// Renvoie le scanner **et** son `clearCache` (vidage du cache des réponses
/// par préfixe) : l'app le branche sur le verrouillage du coffre
/// (`VaultController.onBreachCacheClear`) — hygiène mémoire : le cache
/// survivrait sinon à toute la session.
({BreachScan scan, void Function() clearCache}) createBreachScanner(
    {http.Client? client}) {
  final httpClient = client ?? http.Client();
  final checker = BreachChecker((prefix) async {
    final request = http.Request('GET', Uri.parse('$breachRangeApiBase$prefix'))
      ..headers.addAll(const {'accept': 'text/plain'});
    final Future<http.Response> exchange = () async {
      final streamed = await httpClient.send(request);
      return http.Response.fromStream(streamed);
    }();
    final res = await exchange.timeout(breachRequestTimeout);
    if (res.statusCode != 200) {
      // 403 : User-Agent bloqué, 429 : rate-limit, 5xx : panne — toutes des
      // erreurs de transport pour l'appelant (échec fermé côté contrôleur).
      throw Exception('breach API HTTP ${res.statusCode}');
    }
    return res.body;
  });
  return (
    scan: (passwords, {onProgress}) => checker.checkMany(
          passwords,
          batchSize: breachBatchSize,
          onProgress: onProgress,
        ),
    clearCache: checker.clearCache,
  );
}