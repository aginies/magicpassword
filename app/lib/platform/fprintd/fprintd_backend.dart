import 'dart:async';

import '../biometric_backend.dart';
import 'fprintd_client.dart';
import 'fprintd_client_real.dart';

/// Backend biométrique Linux : fprintd via D-Bus (`net.reactivated.Fprint`).
///
/// Machine à états de `authenticate` (vérifiée contre le source de fprintd
/// 1.94.3) :
///
/// ```
/// getDefaultDevice → (écouté AVANT VerifyStart) → claim → verifyStart
///   → attente du signal VerifyStatus terminal (ou annulation / timeout)
///   → finally : annulation de l'écoute, verifyStop (~1 s, avalé), release,
///     close
/// ```
///
/// Propriétés de robustesse offertes par fprintd lui-même :
/// - si notre connexion D-Bus meurt (crash de l'app), fprintd annule
///   l'action et libère le lecteur automatiquement (`_fprint_device_client_
///   vanished`) ;
/// - un statut terminal n'est émis qu'une fois (`verify_status_reported`) ;
/// - `VerifyStop` attend ~1 s (`VERIFY_STOP_DEVICE_WAIT`) pour laisser le
///   vrai résultat passer — d'où l'appel en `finally`, après résolution.
class FprintdBackend extends BiometricBackend {
  /// [clientFactory] est injectable pour les tests (fournit un faux
  /// [FprintdClient]) ; [timeout] aussi (les tests utilisent une valeur
  /// courte).
  FprintdBackend({FprintdClient Function()? clientFactory, Duration? timeout})
      : _clientFactory = clientFactory ?? FprintdClientReal.new,
        _timeout = timeout ?? const Duration(seconds: 60);

  final FprintdClient Function() _clientFactory;

  /// Durée maximale d'attente d'un statut terminal.
  final Duration _timeout;

  /// Statuts terminaux de `VerifyStatus` (fprintd `verify_result_to_name`).
  static const Set<String> _terminalStatuses = {
    'verify-match',
    'verify-no-match',
    'verify-unknown-error',
    'verify-disconnected',
  };

  // --- État d'une authentification en cours (une seule à la fois). ---

  /// Complété par le statut terminal, [cancel] ou le timeout (avec le
  /// statut terminal, ou `null` pour annulation/timeout).
  Completer<String?>? _done;
  StreamSubscription<(String, bool)>? _signalSub;

  /// Le lecteur nous appartient (`Claim` réussi) : tout signal
  /// `VerifyStatus` reçu est celui de notre action. Sert de garde d'écoute
  /// (avant le `Claim` réussi, le lecteur peut encore appartenir à un autre
  /// client, dont les signaux ne nous concernent pas).
  ///
  /// Volontairement séparé de [_verifyStarted] : sur un capteur « press »
  /// avec le doigt déjà posé, fprintd peut émettre le statut **terminal**
  /// pendant l'appel `VerifyStart` (le signal part avant la réponse D-Bus).
  /// Garder `_verifyStarted` comme seule garde perdrait ce statut et
  /// l'utilisateur attendrait le timeout.
  bool _ownsDevice = false;

  /// `VerifyStart` a été appelé : `VerifyStop` est nécessaire au nettoyage.
  bool _verifyStarted = false;
  bool _inFlight = false;

  @override
  Future<BiometricAvailability> availability() {
    return _inGuardedZone(() async {
      final client = _clientFactory();
      try {
        final path = await client.getDefaultDevice();
        if (path == null) return BiometricAvailability.unavailable;
        // `ListEnrolledFingers` ne nécessite pas de `Claim`
        // (`STATE_ANYTIME`) et lève `NoEnrolledPrints` si vide.
        final fingers = await client.listEnrolledFingers(path);
        return fingers.isEmpty
            ? BiometricAvailability.notEnrolled
            : BiometricAvailability.ready;
      } on FprintdException catch (e) {
        return switch (e.code) {
          FprintdError.noEnrolledPrints => BiometricAvailability.notEnrolled,
          _ => BiometricAvailability.unavailable,
        };
      } catch (_) {
        return BiometricAvailability.unavailable;
      } finally {
        try {
          await client.close();
        } catch (_) {}
      }
    });
  }

  /// Exécute [body] dans une zone qui capture les erreurs asynchrones non
  /// gérées et les ignore.
  ///
  /// Pourquoi : le paquet `dbus` a un défaut de `DBusClient.close()`. La
  /// fermeture n'attend pas la fin des trois `RemoveMatch` internes — le
  /// `cancel()` d'un flux broadcast ne patiente pas le `onCancel` du
  /// contrôleur (le SDK renvoie `null` de `_recordCancel`) — puis ferme le
  /// socket. Les `RemoveMatch` retardés reprennent ensuite et lèvent
  /// `DBusClosedException` ; comme personne n'écoute leur future, l'erreur
  /// devient **non gérée** : elle fait échouer les tests de façon instable
  /// et serait signalée en production.
  ///
  /// En exécutant tout le cycle de vie du client (création → close) dans
  /// cette zone, l'erreur est capturée par le handler et ignorée. Elle est
  /// sans conséquence : les correspondances sont de toute façon retirées par
  /// le serveur D-Bus à la fermeture de la connexion.
  Future<T> _inGuardedZone<T>(Future<T> Function() body) {
    return runZonedGuarded(body, (Object e, StackTrace st) {
      // Erreur asynchrone non gérée (DBusClosedException en retard, …) :
      // sans conséquence, ignorée.
    })!;
  }

  @override
  Future<BiometricResult> authenticate({
    void Function(String hint)? onHint,
    String? reason,
  }) {
    return _inGuardedZone(
      () => _authenticate(onHint: onHint, reason: reason),
    );
  }

  Future<BiometricResult> _authenticate({
    void Function(String hint)? onHint,
    String? reason,
  }) async {
    if (_inFlight) return BiometricResult.cancelled;
    _inFlight = true;

    final client = _clientFactory();
    final done = Completer<String?>();
    _done = done;
    _verifyStarted = false;
    _ownsDevice = false;

    String? devicePath;
    var claimed = false;

    // Timeout : sans statut terminal dans le délai → échec (le lecteur
    // reste utilisable par l'OS après le cleanup du finally).
    final timer = Timer(_timeout, () {
      if (!done.isCompleted) done.complete(null);
    });

    try {
      devicePath = await client.getDefaultDevice();
      if (devicePath == null) {
        throw const FprintdException(
          FprintdError.noDevice,
          'No fingerprint reader',
        );
      }

      // Étape 1 : écouter les signaux AVANT `Claim`/`VerifyStart` (fprintd
      // peut émettre dès la réclamation ; même schéma que swaylock-fprintd).
      // Les signaux reçus avant le `Claim` réussi sont ignorés (ils viennent
      // d'un autre client).
      final signalSub = client.verifyStatusStream(devicePath).listen(
        (status) {
          if (!done.isCompleted && _ownsDevice) {
            _onStatus(status, done, onHint);
          }
        },
        onError: (Object _) {
          // Erreur de transport sur le flux (fprintd mort, …) : échec.
          if (!done.isCompleted) done.complete(null);
        },
      );
      _signalSub = signalSub;

      // Étape 2 : réclamer le lecteur pour l'utilisateur appelant.
      await client.claim(devicePath);
      claimed = true;
      // Le lecteur est à nous : d'éventuels `VerifyStatus` sont les nôtres,
      // même s'ils arrivent avant le retour de `VerifyStart`.
      _ownsDevice = true;

      // Étape 3 : démarrer la vérification ("any").
      await client.verifyStart(devicePath);
      _verifyStarted = true;

      // Étape 4 : attendre le statut terminal (ou annulation / timeout).
      final terminal = await done.future;
      return _mapResult(terminal);
    } on FprintdException catch (e) {
      return _mapError(e);
    } finally {
      timer.cancel();
      await _signalSub?.cancel();
      _signalSub = null;
      if (_verifyStarted && devicePath != null) {
        // `VerifyStop` peut bloquer ~1 s ; l'authentification est déjà
        // résolue, on l'ignore donc (fire-and-forget, erreurs avalées).
        unawaited(
          client.verifyStop(devicePath).catchError((Object _) {}),
        );
      }
      if (claimed && devicePath != null) {
        unawaited(client.release(devicePath).catchError((Object _) {}));
      }
      try {
        await client.close();
      } catch (_) {
        // La connexion peut déjà être fermée (fprintd mort, …) : on n'a
        // rien d'autre à faire.
      }
      _done = null;
      _ownsDevice = false;
      _verifyStarted = false;
      _inFlight = false;
    }
  }

  @override
  void cancel() {
    final done = _done;
    if (done != null && !done.isCompleted) done.complete(null);
    // Le timer est annulé dans le `finally` de `authenticate`.
  }

  /// Traite un signal `VerifyStatus(result, done)`.
  void _onStatus(
    (String, bool) status,
    Completer<String?> done,
    void Function(String hint)? onHint,
  ) {
    final (result, isDone) = status;
    if (isDone || _terminalStatuses.contains(result)) {
      done.complete(result);
    } else {
      // Statut non terminal : indice de position du doigt.
      onHint?.call(result);
    }
  }

  /// Traduit un statut terminal en [BiometricResult].
  BiometricResult _mapResult(String? terminal) {
    return switch (terminal) {
      'verify-match' => BiometricResult.success,
      'verify-no-match' => BiometricResult.noMatch,
      'verify-unknown-error' || 'verify-disconnected' =>
        BiometricResult.deviceError,
      _ => BiometricResult.cancelled, // annulation / timeout
    };
  }

  /// Traduit une erreur [FprintdException] (claim / verifyStart / …) en
  /// [BiometricResult].
  BiometricResult _mapError(FprintdException e) {
    return switch (e.code) {
      FprintdError.noDevice || FprintdError.serviceUnavailable =>
        BiometricResult.noReader,
      FprintdError.alreadyInUse => BiometricResult.busy,
      FprintdError.permissionDenied => BiometricResult.denied,
      FprintdError.noEnrolledPrints => BiometricResult.cancelled,
      _ => BiometricResult.deviceError,
    };
  }
}
