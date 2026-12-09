import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/device_label.dart';
import '../storage/vault_storage.dart';
import 'group_client.dart';
import 'sync_client.dart';
import 'sync_credentials.dart';
import 'sync_state.dart';

/// Orchestration de la synchronisation (offline-first, « la plus récente
/// gagne »).
///
/// Le sync opère sur le **blob chiffré** (enveloppe MPQ1), pas sur le contenu :
/// - [pullIfNeeded] / [pullNow] : remplacent le fichier local si le serveur est
///   plus récent (avant le déverrouillage, aucun mot de passe maître requis) ;
/// - [pushAfterSave] : pousse le blob **immédiatement après chaque sauvegarde
///   locale** ; à la connexion, le coffre local est aussi poussé si le serveur
///   n'a rien de plus récent (premier appareil connecté).
///
/// La minuterie de synchro automatique ne fait que des **pulls** — jamais de
/// push périodique. Seul un push déclenché par une sauvegarde mais **échoué**
/// (hors ligne, timeout) est rejoué au tick suivant / au retour au premier
/// plan : toute modification finit par atteindre le serveur sans attendre la
/// prochaine édition. Voir [_pullThenRetryPush].
///
/// État persisté (SharedPreferences) : `sync.serverUrl`, `sync.email`,
/// `sync.version`, `sync.timestamp`, `sync.token`, et la dernière
/// adresse/email saisies (`sync.lastUrl`, `sync.lastEmail`) pour pré-remplir
/// le dialogue de connexion (mémorisées même après une déconnexion ; effacées
/// à la suppression du compte).
///
/// ⚠️ Le jeton de session est stocké en clair dans SharedPreferences pour la
/// simplicité du MVP. En production, le passer dans `flutter_secure_storage`
/// (le mot de passe maître n'est JAMAIS stocké : E2E).
///
/// Seule exception au « aucun mot de passe stocké » : le mot de passe du
/// **compte de sync** (qui ne déchiffre rien, il ne sert qu'à obtenir un jeton)
/// est mémorisé dans le keystore de la plateforme quand l'utilisateur active la
/// reconnexion par biométrie — voir [SyncCredentials] et
/// [reconnectWithStoredPassword].
/// Résultat d'un « Synchroniser » manuel ([SyncService.syncNow]).
enum SyncNowResult {
  /// Le serveur était plus récent : le local a été remplacé (pull).
  pulled,

  /// Le local a été poussé au serveur (le serveur n'avait rien de plus
  /// récent) : les changements locaux sont désormais sur le serveur.
  pushed,

  /// Les deux côtés étaient déjà à jour (ou erreur — voir [SyncService.error]).
  upToDate,
}

class SyncService extends ChangeNotifier with WidgetsBindingObserver {
  SyncService({
    required this._vaultPath,
    required this._prefs,
    SyncClient Function(String serverUrl)? clientFactory,
    SyncCredentials? credentials,
    SyncTokenStore? tokens,
    GroupClient Function(String serverUrl, String token)? groupClientFactory,
  }) : _clientFactory = clientFactory ?? _defaultClientFactory,
       _credentials = credentials ?? SyncCredentials(),
       _tokens = tokens ?? SyncTokenStore(),
       _groupClientFactory = groupClientFactory ?? _defaultGroupClientFactory {
    // Pré-résout le nom d'appareil (canal natif Android / `/etc/os-release`
    // Linux) pour que la première connexion l'ait déjà en cache : le login
    // lit [resolveDeviceLabelSync], qui n'attend jamais cette résolution.
    unawaited(resolveDeviceLabel());
  }

  static SyncClient _defaultClientFactory(String url) => SyncClient(url);

  static GroupClient _defaultGroupClientFactory(String url, String token) =>
      GroupClient(url, token: token);

  /// Intervalles proposés pour la synchro automatique (minutes) : 1, 2, 5, 10.
  static const List<int> autoSyncIntervalOptions = [1, 2, 5, 10];

  static const _kServerUrl = 'sync.serverUrl';
  static const _kEmail = 'sync.email';
  static const _kVersion = 'sync.version';
  static const _kTimestamp = 'sync.timestamp';
  static const _kLastSyncAt = 'sync.lastSyncAt';
  // Legacy (avant 12/2026) : le jeton de session était stocké en clair ici
  // (XML lisible sur Android). Il vit désormais dans le trousseau
  // ([SyncTokenStore]) ; cette clé n'est plus qu'un relais de migration, relu
  // une dernière fois par [restoreSession] puis supprimée.
  static const _kToken = 'sync.token';
  // Dernière adresse/email saisies dans le dialogue de connexion : pré-remplissent
  // le dialogue suivant, même après une déconnexion (on ne re-saisit que le mot
  // de passe). Effacées uniquement à la suppression du compte.
  static const _kLastUrl = 'sync.lastUrl';
  static const _kLastEmail = 'sync.lastEmail';
  // Synchro automatique : activée par défaut, à un intervalle réglable
  // (1/2/5/10 min). Ne s'exécute que si le coffre est déverrouillé (pas de
  // sync quand il faut saisir le mot de passe maître).
  static const _kAutoSync = 'sync.autoSync';
  static const _kAutoSyncInterval = 'sync.autoSyncInterval';
  // Reconnexion par biométrie : le mot de passe du compte est mémorisé dans le
  // keystore (voir [SyncCredentials]) et relu après une authentification
  // biométrique. Désactivé par défaut (rien n'est stocké sans accord).
  static const _kBiometricReconnect = 'sync.biometricReconnect';

  final String _vaultPath;
  final SharedPreferences _prefs;
  final SyncClient Function(String serverUrl) _clientFactory;
  final SyncCredentials _credentials;
  final SyncTokenStore _tokens;
  final GroupClient Function(String serverUrl, String token) _groupClientFactory;

  /// Callback appelé quand un pull a **remplacé le fichier local** par une
  /// version serveur plus récente. L'app s'en sert pour recharger le coffre
  /// déjà déverrouillé : sans ça, l'UI afficherait les anciennes entrées et
  /// le prochain save écraserait les données tirées (bug du 2e appareil qui
  /// « ne reçoit jamais » les mises à jour). Voir le câblage dans `main.dart`.
  Future<void> Function()? onLocalReplaced;

  SyncClient? _client;
  String? _token;
  bool _busy = false;
  bool _blocking = false;
  String? _error;
  bool _serverNewer = false;

  /// Un push déclenché par une sauvegarde a échoué (réseau, session expirée) :
  /// le blob local n'est pas sur le serveur. Rejoué au prochain tick / retour
  /// au premier plan (après le pull), puis effacé dès qu'un push aboutit ou
  /// qu'un pull remplace le local.
  bool _pushPending = false;

  /// Réessai différé d'un push refusé par le verrou d'un autre appareil (423).
  ///
  /// Le verrou dure au plus 60 s (TTL serveur) et un appareil qui pousse libère
  /// le sien en finissant : un court délai suffit souvent. Mais on ne **dort**
  /// pas sur le chemin de la sauvegarde (`VaultController.save` attend
  /// `onSaved`) : on rend la main avec [pushPending] et on relance le push
  /// depuis un timer.
  Timer? _pushRetryTimer;

  /// Tentatives de verrou restantes (voir [_pushLockAttempts]) — réarmées dès
  /// qu'un verrou s'acquiert, pour qu'une future contention reparte de zéro.
  int _pushLockAttemptsLeft = _pushLockAttempts;

  /// Délai avant le réessai différé d'un push refusé (423).
  static const _pushRetryDelay = Duration(seconds: 2);

  /// Nombre de tentatives d'acquisition du verrou avant de laisser le push en
  /// attente au prochain tick / retour au premier plan (le verrou peut durer
  /// 60 s : boucler toutes les 2 s serait inutilement bavard). Même borné que
  /// l'extension (`PUSH_LOCK_ATTEMPTS`).
  static const _pushLockAttempts = 3;

  /// Dernier checksum **connu côté serveur** (pull ou push réussi).
  ///
  /// Deux économies : le tick de synchro s'arrête sur `GET /api/vault/meta`
  /// quand le serveur n'est pas plus récent, et une sauvegarde dont le blob est
  /// identique à celui déjà stocké (favori re-basculé, pull qui vient de
  /// remplacer le local) ne repart pas sur le réseau.
  String? _lastPushedChecksum;

  // --- synchro automatique -------------------------------------------------

  /// État de verrouillage du coffre, communiqué par l'app via [setVaultUnlocked].
  /// La synchro automatique (minuterie + retour au premier plan) ne s'exécute
  /// que si le coffre est déverrouillé : pas de sync quand il faut saisir le
  /// mot de passe maître.
  bool _vaultUnlocked = false;

  /// Minuterie de la synchro automatique (intervalle réglable). Créée quand la
  /// synchro auto est activée ET qu'une session est active ET que le coffre est
  /// déverrouillé ; annulée dans les autres cas.
  Timer? _autoSyncTimer;

  // --- état --------------------------------------------------------------

  String? get serverUrl => _prefs.getString(_kServerUrl);
  String? get email => _prefs.getString(_kEmail);

  /// Dernière adresse/email saisies dans le dialogue de connexion : le
  /// dialogue suivant les pré-remplit pour éviter de tout re-saisir, y compris
  /// après une déconnexion. Le mot de passe n'est jamais persisté.
  String? get lastUrl => _prefs.getString(_kLastUrl);
  String? get lastEmail => _prefs.getString(_kLastEmail);

  int get version => _prefs.getInt(_kVersion) ?? 0;
  int get timestamp => _prefs.getInt(_kTimestamp) ?? 0;

  /// Heure locale (ms) du dernier sync effectif (push stocké ou pull d'une
  /// version plus récente). `0` si aucun sync n'a eu lieu.
  int get lastSyncAt => _prefs.getInt(_kLastSyncAt) ?? 0;
  bool get isConfigured =>
      (serverUrl?.isNotEmpty ?? false) && (email?.isNotEmpty ?? false);

  /// Une session (jeton) est active en mémoire. `false` si la session a expiré
  /// : l'app garde la config (serveur + email) mais doit se reconnecter.
  bool get isAuthenticated => _token != null;
  bool get isBusy => _busy;

  /// État de connexion au serveur, dérivé de [isConfigured],
  /// [isAuthenticated] et [error] — source unique partagée par l'indicateur
  /// de topbar et la pastille des réglages (voir [SyncState]).
  SyncState get state => SyncState.of(
    configured: isConfigured,
    authenticated: isAuthenticated,
    hasError: _error != null,
  );

  /// Client des **groupes de partage** pour la session courante : même serveur,
  /// même jeton que la sync du coffre. `null` si l'app n'est pas connectée
  /// (les groupes en ont besoin : le blob du groupe vit sur le serveur).
  GroupClient? openGroupClient() {
    final url = serverUrl;
    final token = _token;
    if (url == null || url.isEmpty || token == null) return null;
    return _groupClientFactory(url, token);
  }

  /// Opération de sync **bloquante** en cours (pull, connexion, suppression
  /// de compte) : l'app affiche un voile modal et refuse les modifications
  /// pendant ce temps. Les push après sauvegarde locale ne sont PAS bloquants
  /// (sinon chaque édition attendrait le réseau, jusqu'au timeout hors ligne).
  bool get isSyncBlocking => _blocking;

  String? get error => _error;

  /// Le serveur a une version plus récente que le local (conflit non résolu).
  bool get serverHasNewer => _serverNewer;

  /// Une modification locale attend d'être poussée (push échoué, en attente
  /// de rejouabilité). `false` dès que le serveur a la dernière version.
  bool get pushPending => _pushPending;

  /// Synchro automatique activée (défaut : oui).
  bool get autoSyncEnabled => _prefs.getBool(_kAutoSync) ?? true;

  /// Intervalle de la synchro automatique, en minutes (défaut : 5).
  /// Valeurs proposées par l'UI : 1, 2, 5, 10.
  int get autoSyncIntervalMinutes => _prefs.getInt(_kAutoSyncInterval) ?? 5;

  /// Active/désactive la synchro automatique et fixe son intervalle (minutes).
  /// Persiste les deux réglages, redémarre la minuterie et notifie l'UI.
  Future<void> setAutoSync(bool enabled, int intervalMinutes) async {
    await _prefs.setBool(_kAutoSync, enabled);
    await _prefs.setInt(_kAutoSyncInterval, intervalMinutes);
    _syncAutoSyncTimer();
    notifyListeners();
  }

  /// Informe le service de l'état de verrouillage du coffre (appelé par l'app
  /// à chaque changement d'état, et une fois au démarrage).
  ///
  /// - `true` : si la synchro auto est activée et qu'une session est active,
  ///   synchronise immédiatement (pull, ou push du local si le serveur est
  ///   vide) puis démarre la minuterie périodique.
  /// - `false` : arrête la minuterie — pas de sync quand le coffre est
  ///   verrouillé (il faut saisir le mot de passe maître).
  ///
  /// Idempotent : un appel répété avec la même valeur ne fait rien.
  void setVaultUnlocked(bool unlocked) {
    if (unlocked == _vaultUnlocked) return;
    _vaultUnlocked = unlocked;
    if (unlocked) {
      _syncAutoSyncTimer();
      // Sync immédiat à l'ouverture (pull, ou push du local si le serveur est
      // vide) — seulement si la synchro auto est activée : sinon l'utilisateur
      // ne veut que des sync manuels (bouton « Synchroniser »).
      if (autoSyncEnabled) {
        unawaited(_syncNow());
      }
    } else {
      _stopAutoSyncTimer();
    }
  }

  /// « Synchroniser » de la synchro automatique : tire un coffre serveur plus
  /// récent, ou pousse le local si le serveur n'a rien de plus récent (premier
  /// appareil, serveur neuf). Non bloquant, avale les erreurs (le sync auto ne
  /// doit jamais gêner l'utilisateur) : l'état [error] reste consultable.
  Future<void> _syncNow() async {
    if (!isAuthenticated) return;
    try {
      final pulled = await pullIfNeeded(blocking: false);
      if (!pulled && _error == null) {
        await _pushLocalVault();
      }
    } catch (_) {
      // Le sync automatique ne doit jamais faire planter l'app.
    }
  }

  /// (Re)démarre la minuterie de la synchro automatique selon l'état courant :
  /// elle ne « court » que si la synchro auto est activée, qu'une session est
  /// active et que le coffre est déverrouillé.
  void _syncAutoSyncTimer() {
    _stopAutoSyncTimer();
    if (!autoSyncEnabled || !isAuthenticated || !_vaultUnlocked) return;
    _autoSyncTimer = Timer.periodic(
      Duration(minutes: autoSyncIntervalMinutes),
      (_) => _autoSyncTick(),
    );
  }

  void _stopAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = null;
  }

  /// Tick de la minuterie : **pull** d'un coffre serveur plus récent, puis
  /// rejeu d'un push de sauvegarde échoué le cas échéant (jamais de push
  /// périodique : les push appartiennent aux sauvegardes, le tick ne fait
  /// qu'achever celui qui n'a pas pu partir). Gardes-fous : synchro auto
  /// activée, session active, coffre déverrouillé, rien d'autre en cours.
  void _autoSyncTick() {
    if (!autoSyncEnabled || !isAuthenticated || _busy || !_vaultUnlocked) return;
    unawaited(_pullThenRetryPush());
  }

  /// Pull d'abord ; si rien n'a remplacé le local et qu'un push de sauvegarde
  /// est en attente (échec réseau précédent), le rejouer. C'est le seul
  /// « push » de la synchro automatique — il achève une sauvegarde, il ne
  /// pousse jamais rien de neuf périodiquement.
  Future<void> _pullThenRetryPush() async {
    final pulled = await pullIfNeeded(blocking: false);
    if (!pulled && _pushPending && isAuthenticated && !_busy) {
      await _pushLocalVault();
    }
  }

  /// Programme le réessai différé d'un push refusé par le verrou d'un autre
  /// appareil (423) — voir [_pushRetryTimer]. Un seul timer actif : deux
  /// sauvegardes rapprochées ne multiplient pas les relances.
  ///
  /// Borné à [_pushLockAttempts] tentatives : au-delà, le push reste simplement
  /// [pushPending] et sera rejoué par le tick de synchro / le retour au premier
  /// plan — le coffre n'est bloqué que par le TTL du verrou de l'autre appareil.
  void _schedulePushRetry() {
    if (_pushLockAttemptsLeft <= 0) {
      _pushLockAttemptsLeft = _pushLockAttempts;
      return;
    }
    _pushLockAttemptsLeft--;
    _pushRetryTimer?.cancel();
    _pushRetryTimer = Timer(_pushRetryDelay, () {
      _pushRetryTimer = null;
      // Rien à rejouer si le push est déjà passé (tick de synchro, retour au
      // premier plan) ou si une autre opération est en cours.
      if (!_pushPending || !isAuthenticated || _busy) return;
      unawaited(_pushLocalVault());
    });
  }

  // --- cycle de vie : pull au retour au premier plan -----------------------

  bool _observing = false;
  int _lastResumePullAt = 0;

  /// Intervalle minimal entre deux pulls « retour au premier plan » : évite
  /// de mitrailler le serveur quand l'utilisateur bascule vite entre les apps.
  static const _resumePullMinInterval = Duration(seconds: 30);

  /// Observe le cycle de vie de l'app : à chaque retour au premier plan
  /// (`resumed`), tente de tirer un coffre serveur plus récent. C'est ce qui
  /// permet à un second appareil de recevoir les mises à jour sans redémarrer
  /// l'app. À appeler une fois au démarrage (voir `main.dart`).
  void observeAppLifecycle() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // Synchro automatique : activée, session active, coffre déverrouillé (pas
    // de sync quand il faut saisir le mot de passe maître).
    if (!autoSyncEnabled || !isAuthenticated || _busy || !_vaultUnlocked) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastResumePullAt < _resumePullMinInterval.inMilliseconds) return;
    _lastResumePullAt = now;
    // Pull (+ rejeu d'un push échoué) ; gère ses propres erreurs.
    unawaited(_pullThenRetryPush());
  }

  @override
  void dispose() {
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    _stopAutoSyncTimer();
    _pushRetryTimer?.cancel();
    _pushRetryTimer = null;
    super.dispose();
  }

  // --- connexion ---------------------------------------------------------

  /// Se connecte (login) ou crée un compte (register) sur [serverUrl].
  ///
  /// [registrationToken] : jeton d'inscription, utilisé uniquement si
  /// [register] est vrai et si le serveur l'exige.
  Future<void> connect(String serverUrl, String email, String password,
      {bool register = false, String registrationToken = ''}) async {
    _setBusy(true, blocking: true);
    try {
      final client = _clientFactory(serverUrl);
      // Mémorise l'adresse + email (jamais le mot de passe) pour pré-remplir
      // le dialogue de connexion, y compris après une déconnexion.
      await _prefs.setString(_kLastUrl, serverUrl);
      await _prefs.setString(_kLastEmail, email);
      final label = resolveDeviceLabelSync();
      final token = register
          ? await client.register(email, password,
              registrationToken: registrationToken, deviceLabel: label)
          : await client.login(email, password, deviceLabel: label);
      _client = client;
      _token = token;
      await _prefs.setString(_kServerUrl, serverUrl);
      await _prefs.setString(_kEmail, email);
      await _rememberToken(serverUrl, email, token);
      await _rememberPassword(password);
      _error = null;
      _serverNewer = false;
      notifyListeners();
    } on SyncException catch (e) {
      // L'adresse + email sont déjà mémorisées (voir plus haut) pour
      // pré-remplir le prochain dialogue ; seul le mot de passe n'est jamais
      // stocké.
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
    // Connexion réussie : récupérer le coffre serveur plus récent (si présent)
    // sans action manuelle de l'utilisateur. Gère son propre état [isBusy].
    // Si le serveur n'a rien de plus récent, pousser le coffre local : sans
    // ça, un serveur neuf resterait vide jusqu'à la première modification.
    final pulled = await pullIfNeeded();
    if (!pulled) await _pushLocalVault();
    // Session active : (re)démarre la minuterie de la synchro automatique
    // (ne « court » que si le coffre est déverrouillé, cf. [_syncAutoSyncTimer]).
    _syncAutoSyncTimer();
  }

  /// Se reconnecte (login) avec le serveur + email déjà configurés, en
  /// fournissant le mot de passe. Utilisé quand la session a expiré (l'app
  /// garde la config mais a perdu le jeton).
  ///
  /// **Sans voile modal** ([blocking]) : la reconnexion est toujours pilotée
  /// par un dialogue (barre supérieure ou réglages) qui affiche déjà son
  /// propre indicateur et bloque les interactions. Superposer le voile plein
  /// écran ne donnait aucun retour de plus et, en thème AMOLED, assombrissait
  /// toute l'app derrière le scrim du dialogue jusqu'à un écran noir.
  Future<void> reconnect(String password) async {
    final url = serverUrl;
    final email = this.email;
    if (url == null || url.isEmpty || email == null || email.isEmpty) {
      throw SyncException('sync non configuré');
    }
    _setBusy(true);
    try {
      final client = _clientFactory(url);
      final token = await client.login(
          email, password, deviceLabel: resolveDeviceLabelSync());
      _client = client;
      _token = token;
      await _rememberToken(url, email, token);
      await _rememberPassword(password);
      _error = null;
      _serverNewer = false;
      notifyListeners();
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
    // Reconnexion réussie : récupérer le coffre serveur plus récent, ou
    // pousser le coffre local si le serveur n'en a pas de plus récent.
    // Non bloquant, pour la même raison que le login (le dialogue porte le
    // retour visuel).
    final pulled = await pullIfNeeded(blocking: false);
    if (!pulled) await _pushLocalVault();
    _syncAutoSyncTimer();
  }

  // --- reconnexion par biométrie -----------------------------------------

  /// Reconnexion par biométrie activée (réglage persisté).
  ///
  /// Ne gouverne que la **mémorisation** du mot de passe du compte : la
  /// lecture est toujours conditionnée par une authentification biométrique
  /// côté UI, jamais par un simple appel. Désactivé par défaut.
  bool get biometricReconnect => _prefs.getBool(_kBiometricReconnect) ?? false;

  set biometricReconnect(bool value) {
    if (biometricReconnect == value) return;
    _prefs.setBool(_kBiometricReconnect, value);
    notifyListeners();
  }

  /// Un mot de passe est-il mémorisé pour le compte courant ?
  ///
  /// Faux si la sync n'est pas configurée, si rien n'a été enregistré, ou si
  /// l'entrée concerne un autre serveur / e-mail.
  Future<bool> get hasStoredPassword async {
    final url = serverUrl;
    final mail = email;
    if (url == null || url.isEmpty || mail == null || mail.isEmpty) {
      return false;
    }
    return await _credentials.read(serverUrl: url, email: mail) != null;
  }

  /// Mémorise [password] pour le compte courant (action de réglage explicite :
  /// l'utilisateur vient de le saisir pour la biométrie).
  Future<void> rememberPassword(String password) async {
    final url = serverUrl;
    final mail = email;
    if (url == null || url.isEmpty || mail == null || mail.isEmpty) {
      throw SyncException('sync non configuré');
    }
    await _credentials.save(serverUrl: url, email: mail, password: password);
  }

  /// Oublie le mot de passe mémorisé (biométrie désactivée, déconnexion).
  Future<void> forgetStoredPassword() => _credentials.clear();

  /// Se reconnecte avec le mot de passe mémorisé, **déjà** débloqué par une
  /// authentification biométrique côté UI.
  ///
  /// Renvoie `false` si aucun mot de passe n'est mémorisé pour ce compte (à
  /// l'appelant de demander la saisie). Laisse remonter [SyncException] en cas
  /// d'échec ; si le serveur refuse le mot de passe mémorisé (401 : il a changé
  /// depuis un autre appareil), le secret est oublié avant de relancer — sinon
  /// la même empreinte redonnerait la même erreur indéfiniment.
  Future<bool> reconnectWithStoredPassword() async {
    final url = serverUrl;
    final mail = email;
    if (url == null || url.isEmpty || mail == null || mail.isEmpty) {
      return false;
    }
    final stored = await _credentials.read(serverUrl: url, email: mail);
    if (stored == null) return false;
    try {
      await reconnect(stored);
    } on SyncAuthException {
      await _credentials.clear();
      rethrow;
    }
    return true;
  }

  /// Mémorise [password] si la reconnexion biométrique est activée, l'oublie
  /// sinon. Best effort : un keystore indisponible ne doit pas faire échouer une
  /// connexion ou un changement de mot de passe déjà accepté par le serveur.
  Future<void> _rememberPassword(String password) async {
    try {
      if (!biometricReconnect) {
        await _credentials.clear();
        return;
      }
      await rememberPassword(password);
    } catch (_) {
      // Ignoré (y compris les `Error` du plugin : binding absent en test) : la
      // biométrie ne proposera simplement pas de reconnexion.
    }
  }

  /// Mémorise le jeton de session dans le trousseau (et plus dans
  /// `SharedPreferences`, clair sur Android). Best effort, même politique que
  /// [_rememberPassword] : un keystore indisponible ne doit pas faire échouer
  /// une connexion déjà acceptée par le serveur — la session vit en mémoire,
  /// et au prochain démarrage l'app redemandera simplement le mot de passe.
  Future<void> _rememberToken(String url, String mail, String token) async {
    try {
      await _tokens.save(serverUrl: url, email: mail, token: token);
    } catch (_) {
      // Ignoré (y compris les `Error` du plugin : binding absent en test).
    }
  }

  /// Change le mot de passe du compte sur le serveur. Exige le mot de passe
  /// courant [currentPassword] et le nouveau [newPassword].
  ///
  /// Le jeton de session courant reste valide (le serveur le préserve) : pas de
  /// reconnexion. Les autres appareils sont déconnectés par le serveur. Lève
  /// [SyncException] (401) si le mot de passe courant est erroné.
  Future<void> changePassword(String currentPassword, String newPassword) async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) {
      throw SyncException('sync non configuré');
    }
    _setBusy(true, blocking: true);
    try {
      await client.changePassword(token, currentPassword, newPassword);
      // Le mot de passe mémorisé pour la biométrie vient d'être remplacé :
      // sans cette mise à jour, la prochaine reconnexion par empreinte
      // échouerait (mot de passe périmé) et le secret serait effacé.
      await _rememberPassword(newPassword);
      _error = null;
      notifyListeners();
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  // --- historique du coffre & sessions (« Vos appareils ») ------------------

  /// Historique des versions du coffre serveur (du plus récent au plus
  /// ancien), **ou `null` si le serveur ne prend pas en charge l'historique**
  /// (404 : serveur ancien — l'écran « Historique » se masque alors).
  Future<List<VaultHistoryEntry>?> fetchVaultHistory() async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) {
      throw SyncException('sync non configuré');
    }
    return client.vaultHistory(token);
  }

  /// Restaure une version de l'historique comme coffre courant côté serveur.
  ///
  /// Le serveur réassigne un timestamp monotone neuf : [pullIfNeeded] est
  /// appelé juste après pour remplacer immédiatement le fichier local (et
  /// recharger le coffre déverrouillé via `onLocalReplaced`) — les autres
  /// appareils tireront la version restaurée à leur prochain sync.
  /// Renvoie `false` si la version est introuvable (404) ; lève
  /// [SyncException] si le réseau ou la session tombe.
  Future<bool> restoreVaultVersion(int id) async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) {
      throw SyncException('sync non configuré');
    }
    _setBusy(true, blocking: true);
    VaultMetaInfo? restored;
    try {
      restored = await client.restoreVault(token, id);
      _error = null;
      notifyListeners();
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
    if (restored == null) return false;
    // Le serveur vient de réassigner un timestamp plus récent que tout ce que
    // cet appareil a vu : un pull remplace le local sans condition supplémentaire.
    await pullIfNeeded();
    return true;
  }

  /// Sessions du compte (« Vos appareils »), **ou `null` si le serveur ne
  /// prend pas en charge la gestion des sessions** (404 : serveur ancien —
  /// l'écran se masque).
  Future<List<SessionInfo>?> fetchSessions() async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) {
      throw SyncException('sync non configuré');
    }
    return client.sessions(token);
  }

  /// Révoque une session par id (« Vos appareils »). Renvoie `false` si
  /// l'id est inconnu (déjà révoquée, ou pas une session de ce compte).
  /// La session courante ne peut pas se révoquer elle-même depuis cet écran
  /// (le bouton « Se déconnecter » s'en charge) : un 401 ici perd la session
  /// comme n'importe quel jeton expiré.
  Future<bool> revokeSession(int id) async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) {
      throw SyncException('sync non configuré');
    }
    _setBusy(true, blocking: true);
    try {
      final revoked = await client.revokeSession(token, id);
      _error = null;
      notifyListeners();
      return revoked;
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Renomme une session par id (« Vos appareils ») : nom personnalisé pour
  /// identifier un appareil avant de le révoquer. Renvoie `false` si l'id est
  /// inconnu (pas une session de ce compte, ou serveur ancien).
  Future<bool> renameSession(int id, String label) async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) {
      throw SyncException('sync non configuré');
    }
    _setBusy(true, blocking: true);
    try {
      final renamed = await client.renameSession(token, id, label);
      _error = null;
      notifyListeners();
      return renamed;
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
  }

  /// Efface la session (jeton) mais PAS la config (serveur + email). Utilisé
  /// quand le jeton est expiré/invalidé : l'app se souvient du serveur et de
  /// l'email, et demande juste de se reconnecter (mot de passe).
  Future<void> _clearSession() async {
    _client = null;
    _token = null;
    _lastPushedChecksum = null;
    _stopAutoSyncTimer();
    // Jeton : trousseau (emplacement courant) + ancienne clé prefs (machines
    // migrées, ou migration échouée : la valeur legacy ne survit pas ici).
    await _tokens.clear();
    await _prefs.remove(_kToken);
  }

  /// Coupe la connexion et efface la config active (serveur + email) et l'état
  /// de sync, pas le fichier du coffre. Action utilisateur (« Se déconnecter »).
  /// La dernière adresse/email ([lastUrl]/[lastEmail]) est **conservée** :
  /// l'app se souvient du serveur et de l'email, et la prochaine connexion ne
  /// demande que le mot de passe.
  ///
  /// La session est d'abord révoquée côté serveur (`DELETE /api/session`) :
  /// sans cet appel, un jeton copié (sauvegarde de l'appareil, autre profil)
  /// resterait valable jusqu'à son expiration, 24 h. Un échec réseau n'empêche
  /// pas la déconnexion locale — rester connecté parce que le serveur ne
  /// répond pas serait pire que de laisser une session expirer.
  Future<void> disconnect() async {
    final client = _client;
    final token = _token;
    if (client != null && token != null) {
      try {
        await client.logout(token);
      } on SyncException {
        // Hors ligne, 5xx, jeton déjà expiré : on continue.
      }
    }
    await _clearSession();
    await _credentials.clear();
    await _prefs.remove(_kServerUrl);
    await _prefs.remove(_kEmail);
    await _prefs.remove(_kVersion);
    await _prefs.remove(_kTimestamp);
    await _prefs.remove(_kLastSyncAt);
    _error = null;
    _serverNewer = false;
    _pushPending = false;
    _lastPushedChecksum = null;
    notifyListeners();
  }

  /// Vérifie si [url] est joignable (indicateur rouge/vert du dialogue de
  /// connexion). Crée un client éphémère pour l'URL saisie — indépendant de la
  /// session courante.
  Future<bool> checkUrlReachable(String url) async {
    final trimmed = url.trim();
    if (!isAllowedServerUrl(trimmed)) {
      return false;
    }
    final client = _clientFactory(trimmed);
    try {
      return await client.isReachable();
    } finally {
      client.close();
    }
  }

  /// Supprime le compte (et le coffre stocké) côté serveur, puis efface tout
  /// l'état local. Action utilisateur (« Supprimer le compte »).
  Future<void> deleteAccount() async {
    final client = _client;
    final token = _token;
    _setBusy(true, blocking: true);
    try {
      if (client != null && token != null) {
        await client.deleteAccount(token);
      }
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      rethrow;
    } finally {
      _setBusy(false);
    }
    // Compte supprimé : on efface la config, l'état de sync ET la dernière
    // adresse/email (elles n'ont plus de sens sans compte).
    await disconnect();
    await _prefs.remove(_kLastUrl);
    await _prefs.remove(_kLastEmail);
    _stopAutoSyncTimer();
    notifyListeners();
  }

  /// Restaure la session depuis le stockage (au démarrage). Renvoie `true` si
  /// une session a été restaurée.
  ///
  /// Le jeton vit dans le trousseau ([SyncTokenStore]). Les installations
  /// anciennes l'avaient dans `SharedPreferences` en clair : la valeur legacy
  /// est migrée ici (réécriture sécurisée + suppression de l'ancienne clé).
  /// Si le trousseau est indisponible, la valeur legacy est **conservée** —
  /// la migration sera réessayée au lancement suivant, mieux vaut un jeton
  /// encore en prefs qu'une session perdue.
  Future<bool> restoreSession() async {
    final url = serverUrl;
    final mail = email;
    final configured =
        url != null && url.isNotEmpty && mail != null && mail.isNotEmpty;
    var token =
        configured ? await _tokens.read(serverUrl: url, email: mail) : null;
    if (token == null && configured) {
      final legacy = _prefs.getString(_kToken);
      if (legacy != null && legacy.isNotEmpty) {
        token = legacy;
        try {
          await _tokens.save(serverUrl: url, email: mail, token: legacy);
          await _prefs.remove(_kToken);
        } catch (_) {
          // Trousseau indisponible : on garde la valeur legacy (cf. doc).
        }
      }
    }
    if (url == null || url.isEmpty || token == null || token.isEmpty) return false;
    _client = _clientFactory(url);
    _token = token;
    notifyListeners();
    // Session restaurée : la minuterie ne « court » que si le coffre est
    // déverrouillé (ici, au démarrage, il est verrouillé — elle démarrera à
    // l'ouverture via [setVaultUnlocked]).
    _syncAutoSyncTimer();
    return true;
  }

  // --- synchronisation ---------------------------------------------------

  /// Tire un coffre serveur plus récent que le fichier local, s'il y en a un :
  /// au démarrage, il remplace le local. À appeler **avant** le déverrouillage.
  ///
  /// Renvoie `true` si le fichier local a été remplacé par une version serveur
  /// plus récente — le connecteur s'en sert pour décider s'il faut pousser le
  /// local à la place ([_pushLocalVault]).
  ///
  /// [blocking] contrôle le voile modal : `false` pour le sync de démarrage en
  /// arrière-plan (l'UI reste utilisable, ex. pour déverrouiller le coffre hors
  /// ligne pendant que le sync se fait).
  Future<bool> pullIfNeeded({bool blocking = true}) async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) return false;
    _setBusy(true, blocking: blocking);
    try {
      // 1) État du coffre serveur **sans le blob**. La très grande majorité des
      //    ticks s'arrêtent ici : quelques dizaines d'octets au lieu de
      //    l'enveloppe entière (≈100 Ko toutes les 2 min avec l'intervalle par
      //    défaut, pour un coffre qui n'a pas bougé).
      final meta = await client.pullMeta(token);
      if (meta == null) {
        _error = null;
        _lastPushedChecksum = null; // le serveur n'a rien
        notifyListeners();
        return false; // pas de coffre côté serveur
      }
      _lastPushedChecksum = meta.checksum;
      if (meta.timestamp <= timestamp) {
        _error = null;
        notifyListeners();
        return false; // le serveur n'est pas plus récent : rien à tirer
      }

      // 2) Le serveur est plus récent : on télécharge l'enveloppe et on
      //    remplace le fichier local.
      final remote = await client.pull(token);
      if (remote == null) {
        _error = null;
        _lastPushedChecksum = null;
        notifyListeners();
        return false;
      }
      await _writeLocal(remote.blob);
      await _prefs.setInt(_kVersion, remote.version);
      await _prefs.setInt(_kTimestamp, remote.timestamp);
      await _prefs.setInt(_kLastSyncAt, DateTime.now().millisecondsSinceEpoch);
      _serverNewer = false;
      // Le local vient d'être remplacé par le serveur : un push en attente
      // n'a plus lieu d'être (la version serveur gagne, « la plus récente
      // gagne »).
      _pushPending = false;
      // Le fichier local est désormais identique au blob serveur : inutile de
      // le repousser à la prochaine sauvegarde s'il n'a pas changé.
      _lastPushedChecksum = remote.checksum;
      // Le fichier local vient d'être remplacé : l'app doit recharger le
      // coffre s'il est déverrouillé (sinon l'UI reste sur les vieilles
      // données et le prochain save écraserait le pull).
      await onLocalReplaced?.call();
      notifyListeners();
      return true;
    } on SyncAuthException catch (e) {
      // Jeton expiré/invalidé : on perd la session (jeton) mais on GARDE la
      // config (serveur + email). L'app se souvient du serveur et demande de
      // se reconnecter (mot de passe). On n'efface PAS la config (sinon
      // l'app « oublie » le serveur au redémarrage).
      await _clearSession();
      _error = e.message;
      _serverNewer = false;
      notifyListeners();
      return false;
    } on SyncException catch (e) {
      _error = e.message;
      notifyListeners();
      return false;
    } finally {
      _setBusy(false);
    }
  }

  /// Pousse le fichier local (s'il existe) vers le serveur si le serveur n'a
  /// rien de plus récent. Sans ça, un appareil qui se connecte avec un coffre
  /// déjà rempli n'enverrait rien avant sa première modification — le serveur
  /// resterait vide (`PULL … 404 no vault`) et les autres appareils n'auraient
  /// rien à synchroniser. Appelé à la connexion/reconnexion, et au démarrage
  /// (soigne les sessions établies avant la 0.3.1 et les éditions hors-ligne).
  /// Renvoie `true` si un push a réellement eu lieu.
  Future<bool> _pushLocalVault() async {
    if (!vaultStorage.exists(_vaultPath)) return false;
    return pushAfterSave(vaultStorage.readBytes(_vaultPath));
  }

  /// Après une sauvegarde locale : pousse le blob [blob] **immédiatement** (le
  /// fichier local a déjà été écrit par le contrôleur), sous le **verrou de
  /// push** (`lock → pull → push → unlock`, même protocole que l'extension) :
  /// un appareil qui pousse n'est ni écrasé ni écrasant. En cas de conflit
  /// (serveur plus récent), ne surcharge pas le local et signale
  /// [serverHasNewer]. En cas d'échec réseau/session, marque [pushPending] :
  /// le push sera rejoué au prochain tick / retour au premier plan.
  /// Renvoie `true` si un push a réellement été envoyé et accepté ; `false`
  /// si rien n'a été poussé (déjà à jour, conflit, ou erreur — voir [error]).
  Future<bool> pushAfterSave(Uint8List blob) async {
    final client = _client;
    final token = _token;
    if (client == null || token == null) return false;
    _setBusy(true);
    try {
      final checksum = vaultChecksum(blob);
      // Le serveur détient déjà exactement ce blob : rien à envoyer (et rien à
      // réessayer). Cas courant : un pull vient de remplacer le local, ou
      // l'utilisateur re-bascule un favori qu'il venait de basculer.
      // Vérifié AVANT le verrou : un cycle lock/unlock pour rien serait du
      // trafic gaspillé (et une fenêtre de 423 inutile pour les autres).
      if (checksum == _lastPushedChecksum) {
        _pushPending = false;
        _error = null;
        notifyListeners();
        return false;
      }

      // 1) Verrou de push. 423 : un autre appareil synchronise — on rend la
      //    main immédiatement ([pushPending]) et on relance le push plus tard
      //    (voir [_schedulePushRetry]), sans bloquer la sauvegarde qui vient
      //    de terminer sur une attente de quelques secondes.
      var locked = false;
      try {
        await client.lockVault(token);
        locked = true;
        // Verrou acquis : le budget de tentatives est remis à neuf (une future
        // contention repartira de zéro).
        _pushLockAttemptsLeft = _pushLockAttempts;
      } on SyncVaultLockedException catch (e) {
        _pushPending = true;
        _error = e.lockedBy.isNotEmpty
            ? 'Un autre appareil (${e.lockedBy}) synchronise le coffre — '
                'nouvelle tentative dans un instant.'
            : e.message;
        notifyListeners();
        _schedulePushRetry();
        return false;
      }

      // Un push accepté libère le verrou côté serveur : le `finally` ci-dessous
      // ne fera pas d'aller-retour de confirmation inutile.
      var pushed = false;
      try {
        // 2) Pull sous verrou : le serveur ne doit pas avoir reçu de version
        //    plus récente entre notre dernier pull et ce push. Sinon on ne
        //    l'écrase pas (la résolution est un pull — même sémantique que
        //    [SyncConflictException]).
        final serverMeta = await client.pullMeta(token);
        if (serverMeta != null && serverMeta.timestamp > timestamp) {
          _serverNewer = true;
          _pushPending = false;
          _lastPushedChecksum = null;
          notifyListeners();
          return false;
        }
        final meta = VaultMeta(
          blob: blob,
          version: version + 1,
          timestamp: DateTime.now().millisecondsSinceEpoch,
          checksum: checksum,
        );
        final result = await client.push(token, meta);
        // Succès : le serveur a libéré le verrou automatiquement (le
        // `finally` ci-dessous ne fera que reconfirmer, de façon idempotente).
        await _prefs.setInt(_kVersion, result.version);
        await _prefs.setInt(_kTimestamp, result.timestamp);
        await _prefs.setInt(_kLastSyncAt, DateTime.now().millisecondsSinceEpoch);
        _serverNewer = false;
        _pushPending = false;
        _lastPushedChecksum = result.checksum;
        _error = null;
        notifyListeners();
        pushed = true;
        return true;
      } on SyncConflictException {
        // Le serveur a une version plus récente : on ne surcharge pas le local.
        // La résolution est un pull (qui effacera pushPending en remplaçant le
        // local) — pas un rejeu du push. Le contenu serveur est inconnu : on
        // oublie le dernier checksum pour ne pas sauter un push utile.
        _serverNewer = true;
        _pushPending = false;
        _lastPushedChecksum = null;
        notifyListeners();
        return false;
      } finally {
        // Libération best-effort du verrou : sur échec du push (réseau, 5xx,
        // conflit détecté sous verrou), sans cela le coffre resterait bloqué
        // jusqu'au TTL (60 s) pour tous les autres appareils. Au succès, le PUT
        // l'a déjà libéré : on économise l'aller-retour de confirmation.
        if (locked && !pushed) {
          try {
            await client.unlockVault(token);
          } on SyncException {
            // Hors ligne / jeton perdu : le TTL libérera le verrou.
          }
        }
      }
    } on SyncAuthException catch (e) {
      // Jeton expiré : même traitement que le pull — session perdue, config
      // conservée. Le push reste en attente : la reconnexion poussera le local.
      await _clearSession();
      _pushPending = true;
      _error = e.message;
      notifyListeners();
      return false;
    } on SyncVaultLockedException catch (e) {
      // 423 au push lui-même : notre verrou a expiré en cours de route (push
      // lent) et un autre appareil l'a repris. On ne force pas : au tick
      // suivant, le pull remplacera le local puis le push repartira proprement.
      _pushPending = true;
      _error = e.message;
      notifyListeners();
      return false;
    } on SyncException catch (e) {
      // Réseau/timeout : la modification n'est pas sur le serveur → à rejouer.
      _pushPending = true;
      _error = e.message;
      notifyListeners();
      return false;
    } finally {
      _setBusy(false);
    }
  }

  /// « Synchroniser » manuel (bouton de la topbar et des réglages) : pull
  /// d'un coffre serveur plus récent, puis push du local si le serveur n'a
  /// rien de plus récent. Contrairement à [pullNow], cela propage aussi les
  /// changements locaux non encore poussés (push de sauvegarde resté en
  /// attente après un échec réseau) : le bouton met les deux côtés à jour,
  /// pas seulement le local. En cas d'erreur, renvoie [SyncNowResult.upToDate]
  /// (l'erreur reste dans [error]).
  Future<SyncNowResult> syncNow() async {
    if (!isAuthenticated) return SyncNowResult.upToDate;
    final pulled = await pullIfNeeded();
    if (pulled) return SyncNowResult.pulled;
    if (_error != null) return SyncNowResult.upToDate;
    return (await _pushLocalVault())
        ? SyncNowResult.pushed
        : SyncNowResult.upToDate;
  }

  /// Force un pull (bouton « Synchroniser »). Renvoie `true` si le local a été
  /// remplacé par une version serveur plus récente.
  ///
  /// Même chemin que [pullIfNeeded] (voile modal compris) : l'état du serveur
  /// est interrogé d'abord, le blob n'est téléchargé que s'il est plus récent.
  Future<bool> pullNow() => pullIfNeeded();

  Future<void> _writeLocal(Uint8List blob) async {
    await vaultStorage.writeBytes(_vaultPath, blob);
  }

  void _setBusy(bool busy, {bool blocking = false}) {
    _busy = busy;
    _blocking = busy && blocking;
    notifyListeners();
  }
}
