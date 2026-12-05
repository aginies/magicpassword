import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Vérification de fuites de mots de passe — **k-anonymat** (API « Pwned
/// Passwords » de Have I Been Pwned).
///
/// Principe : on ne jamais envoyer le mot de passe (ni son hachage complet).
/// On envoie les **5 premiers caractères** du SHA-1 (le « préfixe »), le
/// serveur renvoie tous les suffixes connus pour ce préfixe avec leur nombre
/// d'occurrences, et on compare le suffixe complet **localement**. Fuite
/// possible côté serveur : au plus 5 caractères hexadécimaux (1 million de
/// combinaisons) — jamais le mot de passe, jamais le hachage entier.
///
/// Ce fichier est **transport-agnostic** : [BreachChecker] prend en
/// paramètre une fonction de récupération des plages (`prefix` → corps de la
/// réponse). C'est à l'appelant de brancher HTTP (ou un faux en test) : le
/// cœur reste pur, sans dépendance réseau.
///
/// ```dart
/// final checker = BreachChecker((prefix) async {
///   final res = await http.get(Uri.parse('https://api.pwnedpasswords.com/range/$prefix'));
///   if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
///   return res.body;
/// });
/// final result = await checker.check('mot-de-passe');
/// if (result.breached) print('vu ${result.count} fois');
/// ```

/// SHA-1 en hexadécimal (minuscules), ce que demande l'API k-anonymat.
String sha1Hex(String value) => sha1.convert(utf8.encode(value)).toString();

/// Longueur du préfixe k-anonymat envoyé au serveur (5 caractères hex).
const int kBreachPrefixLength = 5;

/// Préfixe k-anonymat d'un SHA-1 hexadécimal (les [kBreachPrefixLength]
/// premiers caractères, en majuscules — l'API les accepte indifféremment).
String breachPrefix(String sha1Hex) =>
    sha1Hex.substring(0, kBreachPrefixLength).toUpperCase();

/// Nombre d'occurrences du mot de passe dont le SHA-1 est [sha1Hex] dans le
/// corps d'une réponse « range ».
///
/// Format de la réponse : une ligne par suffixe connu, `SUFFIXE:NOMBRE`
/// (séparateur `:`, retours à la ligne `\n` ou `\r\n`). Renvoie `0` si le
/// suffixe est absent (mot de passe non fuité selon la base) ou si une ligne
/// est malformée (elle est ignorée : une réponse tronquée ne doit pas faire
/// planer l'appelant).
int breachCountIn(String body, String sha1Hex) {
  final suffix = sha1Hex.substring(kBreachPrefixLength).toUpperCase();
  for (final line in const LineSplitter().convert(body)) {
    final sep = line.indexOf(':');
    if (sep <= 0) continue;
    if (line.substring(0, sep).trim().toUpperCase() != suffix) continue;
    return int.tryParse(line.substring(sep + 1).trim()) ?? 0;
  }
  return 0;
}

/// Résultat d'une vérification de fuite pour un mot de passe.
class BreachResult {
  const BreachResult({required this.breached, this.count = 0});

  /// Vrai si le mot de passe figure dans la base (fuité).
  final bool breached;

  /// Nombre d'occurrences connues (0 si [breached] est faux ou inconnu).
  final int count;

  @override
  String toString() => 'BreachResult{breached=$breached, count=$count}';
}

/// Récupère le corps d'une réponse « range » pour un préfixe donné
/// (toutes les lignes `SUFFIXE:NOMBRE` connues pour ce préfixe).
///
/// Doit lever en cas d'erreur réseau ou de statut inattendu : [BreachChecker]
/// propage l'erreur (échec fermé côté appelant, qui décide de son repli).
typedef BreachRangeFetcher = Future<String> Function(String prefix);

/// Client k-anonymat « Pwned Passwords » : vérifie un ou plusieurs mots de
/// passe sans jamais laisser quitter l'appareil autre chose que le préfixe
/// (5 caractères hexadécimaux) du SHA-1.
///
/// - **déduplication par préfixe** : [checkMany] ne fait qu'une requête par
///   préfixe distinct, quels que soient les mots de passe partagés ;
/// - **cache mémoire** des réponses par préfixe (valable pour la session :
///   la base ne change pas à cette vitesse) — [clearCache] pour la vider ;
/// - **par lots** ([checkMany] `batchSize`) : les préfixes sont téléchargés
///   par paquets de N requêtes en vol, et [checkMany] `onProgress` rend la
///   main après chaque lot avec les résultats trouvés **jusque-là** — un
///   gros coffre s'affiche donc progressivement au lieu d'attendre la fin
///   du scan. Défaut : 1 (une requête à la fois, par politesse envers le
///   service public).
class BreachChecker {
  BreachChecker(this._fetch);

  final BreachRangeFetcher _fetch;

  /// Réponses déjà téléchargées, par préfixe (future en vol compris : deux
  /// mots de passe du même préfixe lancés de pair ne téléchargent pas deux
  /// fois).
  final Map<String, Future<String>> _cache = {};

  /// Vide le cache des réponses (confidentialité, tests).
  void clearCache() => _cache.clear();

  Future<String> _bodyFor(String prefix) => _cache.putIfAbsent(
        prefix,
        () async {
          try {
            return await _fetch(prefix);
          } catch (_) {
            // Une requête en échec ne doit **pas** empoisonner le cache : la
            // laisser y rester tuerait ce préfixe pour toute la session sur
            // une panne passagère (rate-limit 429 de HIBP, timeout, coupure
            // réseau). On l'évince et on propage — le prochain scan la
            // retélécharge. (`removeWhere` plutôt que `remove` : la valeur
            // retirée est un Future, et `remove` le laisserait « non attendu »
            // — c'est justement celui-ci, qui vient d'échouer.)
            _cache.removeWhere((key, _) => key == prefix);
            rethrow;
          }
        },
      );

  /// Vérifie [password] : renvoie [BreachResult] (levée si la récupération
  /// de la plage échoue).
  Future<BreachResult> check(String password) async {
    final hex = sha1Hex(password);
    final body = await _bodyFor(breachPrefix(hex));
    final count = breachCountIn(body, hex);
    return BreachResult(breached: count > 0, count: count);
  }

  /// Vérifie [passwords] en une requête par **préfixe distinct**.
  ///
  /// Renvoie la carte `mot de passe → nombre d'occurrences` pour les seuls
  /// mots de passe **fuités** (les mots de passe vides sont ignorés). En cas
  /// d'erreur de transport, lève : l'appelant applique son échec fermé
  /// (mieux vaut « aucune fuite détectée » affiché qu'une liste fausse) —
  /// mais les lots déjà terminés ont peut-être déjà été remis via
  /// [onProgress], que l'appelant peut conserver.
  ///
  /// [batchSize] : nombre de requêtes de plage **en vol en même temps**
  /// (les préfixes sont parcourus par paquets de [batchSize], chaque paquet
  /// étant téléchargé en parallèle). `onProgress`, si fourni, est appelé
  /// après chaque lot avec une **copie** des fuites trouvées jusque-là et
  /// la progression (`done` préfixes terminés sur [total]) : l'appelant
  /// affiche les résultats au fil de l'eau, sans attendre le dernier lot.
  Future<Map<String, int>> checkMany(
    Iterable<String> passwords, {
    int batchSize = 1,
    void Function(Map<String, int> foundSoFar, int done, int total)?
        onProgress,
  }) async {
    final unique = <String>{
      for (final p in passwords)
        if (p.isNotEmpty) p,
    };
    if (unique.isEmpty) return const {};

    // Un futur par préfixe distinct : les mots de passe qui le partagent
    // attendent le même téléchargement.
    final byPrefix = <String, List<String>>{};
    final hexOf = <String, String>{};
    for (final p in unique) {
      final hex = sha1Hex(p);
      hexOf[p] = hex;
      byPrefix.putIfAbsent(breachPrefix(hex), () => []).add(p);
    }

    final prefixes = byPrefix.entries.toList();
    final total = prefixes.length;
    final step = batchSize < 1 ? 1 : batchSize;
    final counts = <String, int>{};
    var done = 0;
    for (var i = 0; i < total; i += step) {
      final end = i + step > total ? total : i + step;
      final batch = prefixes.sublist(i, end);
      // Le lot entier en parallèle ; si une requête échoue, [Future.wait]
      // propage l'erreur (échec fermé côté appelant) — les lots précédents
      // ont déjà été remis via [onProgress].
      final bodies = await Future.wait(
        [for (final entry in batch) _bodyFor(entry.key)],
      );
      for (var b = 0; b < batch.length; b++) {
        for (final p in batch[b].value) {
          final n = breachCountIn(bodies[b], hexOf[p]!);
          if (n > 0) counts[p] = n;
        }
      }
      done = end;
      onProgress?.call(Map.of(counts), done, total);
    }
    return counts;
  }
}