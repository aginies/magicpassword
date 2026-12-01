import 'package:zxcvbn/zxcvbn.dart';

/// Suggestions d'amélioration d'un mot de passe.
///
/// Notre propre type : `zxcvbn` n'exporte pas sa classe `Feedback`
/// (seul `src/result.dart` l'est), on évite donc d'exposer un type interne
/// d'un autre package — et à chaque consommateur de l'importer via
/// `package:zxcvbn/src/feedback.dart`.
///
/// ## Langue des textes : qui traduit quoi
///
/// [warning] et [suggestions] sont les chaînes de zxcvbn, **en anglais et
/// reprises telles quelles** (« This is a top-10 common password », « Add
/// another word or two. Uncommon words are better. »…). Le cœur ne les traduit
/// pas :
///
/// - ce sont des phrases libres, pas des clés : une table de traduction dans
///   le cœur casserait à chaque mise à jour de zxcvbn ;
/// - la localisation relève de l'app (fichiers ARB Flutter, phase 2), qui
///   connaît la langue de l'utilisateur — pas d'un package de coffre ;
/// - l'app qui veut du français affiche ses propres textes à partir de
///   [StrengthResult.level] et de [StrengthResult.score], et n'utilise ces
///   chaînes que si l'anglais lui convient.
///
/// ## Défauts amont à ne pas subir
///
/// Ces chaînes viennent de zxcvbn 1.0.0 et ne sont pas toujours bien formées :
/// dans `lib/src/feedback.dart` (amont, lignes 13-16) une virgule manque, si
/// bien que `default_feedback.suggestions[0]` vaut
/// « Use a few words, avoid common phrasesNo need for symbols, digits, or
/// uppercase letters » — deux phrases collées. Une app qui affiche ces textes
/// doit les traiter comme du contenu non garanti (ou ne pas les afficher).
class StrengthFeedback {
  const StrengthFeedback({
    this.warning = '',
    this.suggestions = const [],
  });

  /// Avertissement principal, en anglais (chaîne vide s'il n'y en a pas).
  final String warning;

  /// Suggestions d'amélioration, en anglais, dans l'ordre de pertinence.
  /// Liste non modifiable.
  final List<String> suggestions;

  /// Vrai si zxcvbn n'a rien à dire (mot de passe jugé suffisamment fort).
  bool get isEmpty => warning.isEmpty && suggestions.isEmpty;

  @override
  String toString() =>
      'StrengthFeedback{warning=$warning, suggestions=$suggestions}';
}

/// Résultat de l'évaluation de la robustesse d'un mot de passe (zxcvbn).
///
/// Ne contient **pas** le mot de passe évalué : un résultat peut vivre aussi
/// longtemps que l'écran qui l'affiche, et retenir un secret en clair dans un
/// objet de plus longue durée que l'évaluation n'apporte rien. L'appelant a
/// déjà la valeur qu'il vient de saisir.
class StrengthResult {
  const StrengthResult({
    required this.score,
    required this.guesses,
    required this.guessesLog10,
    required this.crackTimesDisplay,
    required this.feedback,
  });

  /// Score de robustesse : 0 (très faible) à 4 (fort).
  final double score;

  /// Nombre estimé de guesses pour trouver le mot de passe par brute force.
  final int guesses;

  /// `log10(guesses)`.
  final double guessesLog10;

  /// Temps d'attaque estimé, par scénario zxcvbn — **en anglais**, clés comme
  /// valeurs, repris tel quel de zxcvbn.
  ///
  /// Clés (identifiants de scénario zxcvbn) :
  /// `online_throttling_100_per_hour`, `online_no_throttling_10_per_second`,
  /// `offline_slow_hashing_1e4_per_second`,
  /// `offline_fast_hashing_1e10_per_second`.
  /// Valeurs : « less than a second », « 2 minutes », « centuries »… avec des
  /// pluriels parfois fautifs chez zxcvbn (« 10 secondss », sa fonction
  /// `display_time` ajoute un « s » à une chaîne déjà au pluriel). Une app qui
  /// affiche ces durées a intérêt à les recalculer à partir de [guesses]
  /// plutôt qu'à montrer ces chaînes.
  final Map<String, String>? crackTimesDisplay;

  /// Suggestions d'amélioration (avertissement + suggestions de zxcvbn).
  /// Vide ([StrengthFeedback.isEmpty]) si le mot de passe est jugé fort.
  final StrengthFeedback feedback;

  /// Niveau de robustesse dérivé du score zxcvbn : une bande par valeur
  /// entière du score (0 à 4).
  StrengthLevel get level => switch (score) {
        < 1 => StrengthLevel.veryWeak,
        < 2 => StrengthLevel.weak,
        < 3 => StrengthLevel.okay,
        < 4 => StrengthLevel.strong,
        _ => StrengthLevel.veryStrong,
      };

  @override
  String toString() =>
      'StrengthResult{score=$score, level=$level, guesses=$guesses}';
}

/// Niveau de robustesse d'un mot de passe.
///
/// Une bande par score zxcvbn, seuils exacts de `guesses_to_score`
/// (zxcvbn `lib/src/time_estimates.dart`) :
///
/// | Niveau | Score | Guesses |
/// |---|---|---|
/// | [veryWeak] | 0 | < 10³ |
/// | [weak] | 1 | < 10⁶ |
/// | [okay] | 2 | < 10⁸ |
/// | [strong] | 3 | < 10¹⁰ |
/// | [veryStrong] | 4 | ≥ 10¹⁰ |
///
/// Pour le mètre visuel, utiliser [index] (0 à 4) : l'ordre de déclaration suit
/// celui du score, donc `index` est un indice de couleur/segment suffisant —
/// inutile de dupliquer un `colorIndex` maison.
enum StrengthLevel {
  /// Score 0 : devinable quasi instantanément (mot de passe du top commun,
  /// motif simple, répétition).
  veryWeak,

  /// Score 1 : devinable par une attaque en ligne ou un dictionnaire courant.
  weak,

  /// Score 2 : correct, mais à portée d'une attaque hors ligne lente.
  okay,

  /// Score 3 : sûr contre une attaque hors ligne lente (< 10¹⁰ guesses).
  strong,

  /// Score 4 : très sûr (≥ 10¹⁰ guesses), y compris contre un hachage rapide
  /// hors ligne.
  veryStrong,
}

/// Mètre de force de mots de passe, basé sur le package `zxcvbn`.
///
/// Purement en mémoire : ne touche ni au coffre, ni au disque.
///
/// ### Coût et cycle de vie
///
/// `zxcvbn` construit ses dictionnaires de fréquences (listes de ~774 Ko dans
/// `lib/src/frequency_lists.dart`) au **premier** [evaluate] : ~30 ms mesurés,
/// une seule fois par isolat (Dart VM x64) ; un second mètre ne repaie rien.
/// Une évaluation à dictionnaires chauds coûte ~0,2 à 0,8 ms. D'où :
///
/// - utiliser [StrengthMeter.shared] plutôt qu'un mètre par écran ;
/// - appeler [warmUp] au démarrage de l'app, **avant `runApp`** (sur l'isolate
///   principal) : les ~30 ms sont alors payées au démarrage, pas au premier
///   appui sur une touche. Les dictionnaires étant par isolat, un warmUp dans
///   un isolat de fond ne réchaufferait pas celui de l'UI — d'où « avant
///   `runApp` » et non « hors du thread UI ».
///
/// ### Choix de la dépendance
///
/// `zxcvbn` 1.0.0 (port Dart du zxcvbn de Dropbox) est retenu parce qu'il est
/// 100 % Dart pur et sans dépendance : l'exigence « zéro C / zéro FFI » du
/// projet. Contreparties acceptées en connaissance de cause :
///
/// - son pubspec déclare `sdk: '>=2.12.0 <3.0.0'` : jamais mis à jour pour
///   Dart 3. pub le résout quand même (la borne basse ≥ 2.12 suffit), mais la
///   maintenance amont est à surveiller à chaque montée de SDK ;
/// - sa classe `Feedback` n'est pas exportée par `package:zxcvbn/zxcvbn.dart`
///   → d'où notre wrapper [StrengthFeedback] ;
/// - `Zxcvbn.evaluate` écrit dans un dictionnaire **global** (`user_inputs`) :
///   sans effet tant que l'appel reste synchrone dans un seul isolat, à revoir
///   si l'évaluation devenait concurrente ;
/// - `evaluate('')` lève une `RangeError` chez zxcvbn : [evaluate] la court-
///   circuite et renvoie un score de 0 ;
/// - les ~774 Ko de listes pèsent sur le bundle Flutter (surtout web) : à
///   mesurer avant de généraliser, et envisager un port plus léger si besoin.
///
/// Le plan initial citait `zxcvbnm` à la place — voir
/// `plan/2026-11-26_magicpassword-mvp.md`.
class StrengthMeter {
  StrengthMeter();

  /// Mètre partagé : `zxcvbn` est initialisé paresseusement, une seule
  /// instance suffit pour toute l'app (et pour tout l'isolat).
  static final StrengthMeter shared = StrengthMeter();

  Zxcvbn? _zxcvbn;

  Zxcvbn get _engine => _zxcvbn ??= Zxcvbn();

  /// Pré-construit les dictionnaires de `zxcvbn` (~30 ms, une fois par
  /// isolat) pour que le premier [evaluate] de l'utilisateur soit immédiat.
  ///
  /// À appeler au démarrage, hors du thread UI. Sans effet si c'est déjà fait.
  void warmUp() {
    if (_zxcvbn == null) evaluate(_warmUpPassword);
  }

  static const String _warmUpPassword = 'warm up';

  /// Évalue [password].
  ///
  /// [userInputs] : contexte propre à l'utilisateur (nom, e-mail, titre de
  /// l'entrée…) — un mot de passe qui y figure score bien plus bas.
  ///
  /// Un mot de passe vide renvoie un résultat à score 0 ([StrengthLevel.
  /// veryWeak]) sans appeler zxcvbn, qui lève une `RangeError` sur `''`.
  StrengthResult evaluate(
    String password, {
    List<String> userInputs = const [],
  }) {
    if (password.isEmpty) {
      return const StrengthResult(
        score: 0,
        guesses: 1,
        guessesLog10: 0,
        crackTimesDisplay: null,
        feedback: StrengthFeedback(),
      );
    }
    final result = _engine.evaluate(password, userInputs: userInputs);
    // `result.feedback` est du type interne `Feedback` de zxcvbn : on le lit
    // sans nommer le type (pas d'import de `src/`) et on le convertit.
    final feedback = result.feedback;
    return StrengthResult(
      score: result.score ?? 0,
      guesses: result.guesses,
      guessesLog10: result.guesses_log10,
      crackTimesDisplay: result.crack_times_display,
      feedback: StrengthFeedback(
        warning: feedback.warning ?? '',
        suggestions: List.unmodifiable(feedback.suggestions ?? const []),
      ),
    );
  }
}
