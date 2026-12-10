import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Petit magasin clé/valeur « secret » : le keystore de la plateforme
/// (Keystore Android, Keychain iOS/macOS, libsecret/DPAPI ailleurs).
///
/// Abstract pour les tests : [_BoundSecretStore] s'en sert sans toucher au
/// plugin natif.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// [SecretStore] adossé à `flutter_secure_storage`.
///
/// Sur Android/iOS, la valeur est chiffrée par le keystore matériel ; l'app
/// protège en plus l'**usage** de ce secret par une authentification
/// biométrique (voir l'écran de déverrouillage et les réglages).
class KeystoreSecretStore implements SecretStore {
  const KeystoreSecretStore([this._storage = const FlutterSecureStorage()]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Un secret du compte de sync, **lié au serveur et à l'e-mail**, dans le
/// trousseau de la plateforme.
///
/// C'est toute la logique commune à [SyncCredentials] et [SyncTokenStore] :
/// une entrée JSON `{serverUrl, email, <field>}`, écrite sous [key], relue
/// seulement si le compte correspond. Ces deux classes ne diffèrent que par
/// leur clé de trousseau et le nom du champ — d'où cette implémentation
/// unique, et deux façades fines.
///
/// Politique commune (les deux secrets la partagent) :
/// - une valeur **vide** n'est jamais écrite ;
/// - un trousseau **indisponible ou bloqué** ne fait jamais échouer `read`
///   (`null`) ni `clear`, mais `save` laisse remonter l'erreur — l'UI doit
///   savoir que la mémorisation n'a pas abouti ;
/// - chaque appel est borné par [timeout] (voir le commentaire de `timeout`).
class _BoundSecretStore {
  // Positional: a named parameter may not start with an underscore.
  const _BoundSecretStore(
    this._store,
    this._key,
    this._field,
    this.timeout,
  );

  final SecretStore _store;

  /// Clé de l'entrée dans le trousseau (une par type de secret).
  final String _key;

  /// Nom du champ portant la valeur dans l'entrée JSON.
  final String _field;
  /// Durée maximale d'un aller-retour avec le keystore :
  /// `flutter_secure_storage` (libsecret/Keychain) peut rester **bloqué**
  /// quand le trousseau est verrouillé sans agent de déverrouillage, et un
  /// appel qui ne rend jamais la main gelait le dialogue de reconnexion
  /// (voile/écran noir figé) ou le démarrage.
  final Duration timeout;

  /// Mémorise [value] pour le compte ([serverUrl], [email]).
  ///
  /// Une valeur vide n'est pas enregistrée : effacer un secret est l'affaire
  /// de [clear], pas d'une écriture.
  Future<void> save({
    required String serverUrl,
    required String email,
    required String value,
  }) async {
    if (value.isEmpty) return;
    await _store
        .write(
          _key,
          jsonEncode({'serverUrl': serverUrl, 'email': email, _field: value}),
        )
        .timeout(timeout);
  }

  /// Valeur mémorisée pour ce compte, ou `null` s'il n'y en a pas (jamais
  /// mémorisé, autre serveur/e-mail, entrée illisible ou keystore
  /// indisponible).
  Future<String?> read({
    required String serverUrl,
    required String email,
  }) async {
    final String? raw;
    try {
      raw = await _store.read(_key).timeout(timeout);
    } catch (_) {
      // Keystore cassé / verrouillé / plugin absent (tests, plateforme non
      // couverte) : traité comme « pas de secret » plutôt que de faire
      // échouer l'appelant. On attrape large (`Object`) : le keystore natif
      // remonte aussi des `Error` (binding non initialisé).
      return null;
    }
    if (raw == null || raw.isEmpty) return null;
    final Map<String, dynamic> json;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      json = decoded;
    } on FormatException {
      // Entrée corrompue (format changé, écriture partielle) : ignorée.
      return null;
    }
    if (json['serverUrl'] != serverUrl || json['email'] != email) return null;
    final value = json[_field];
    return value is String && value.isNotEmpty ? value : null;
  }

  /// Oublie le secret (déconnexion, changement de secret, compte supprimé,
  /// biométrie désactivée).
  ///
  /// N'échoue pas : l'effacement est une précaution, il ne doit pas faire
  /// échouer la déconnexion.
  Future<void> clear() async {
    try {
      await _store.delete(_key).timeout(timeout);
    } catch (_) {
      // Rien à faire : le secret restera illisible pour un autre compte, et
      // sera écrasé au prochain enregistrement.
    }
  }
}

/// Mot de passe du **compte de sync** (serveur), mémorisé pour se reconnecter
/// par biométrie.
///
/// À ne pas confondre avec le mot de passe maître du coffre (`master_password`,
/// géré par l'écran de déverrouillage) : le compte de sync est un compte
/// serveur distinct, et son mot de passe ne déchiffre rien — il ne sert qu'à
/// obtenir un jeton de session.
///
/// Le secret est lié au **serveur et à l'e-mail** enregistrés : changer de
/// compte ne réutilise donc jamais silencieusement l'ancien mot de passe
/// (l'appelant obtient `null` et redemande la saisie).
class SyncCredentials {
  /// [timeout] borne chaque appel au keystore (voir [_BoundSecretStore]).
  SyncCredentials({SecretStore? store, this.timeout = const Duration(seconds: 5)})
    : _store = _BoundSecretStore(
        store ?? const KeystoreSecretStore(),
        'sync_password',
        'password',
        timeout,
      );

  final _BoundSecretStore _store;

  /// Durée maximale d'un aller-retour avec le keystore.
  final Duration timeout;

  /// Enregistre [password] pour le compte ([serverUrl], [email]).
  ///
  /// Un mot de passe vide n'est pas enregistré (effacer est le rôle de
  /// [clear], appelé par l'UI). Laisse remonter les erreurs du keystore :
  /// l'UI doit savoir que la biométrie ne pourra pas servir.
  Future<void> save({
    required String serverUrl,
    required String email,
    required String password,
  }) => _store.save(serverUrl: serverUrl, email: email, value: password);

  /// Mot de passe enregistré pour ce compte, ou `null` s'il n'y en a pas
  /// (jamais enregistré, autre serveur/e-mail, entrée illisible ou keystore
  /// indisponible).
  Future<String?> read({
    required String serverUrl,
    required String email,
  }) => _store.read(serverUrl: serverUrl, email: email);

  /// Oublie le mot de passe enregistré (déconnexion, changement de mot de
  /// passe, compte supprimé, biométrie désactivée).
  Future<void> clear() => _store.clear();
}

/// Jeton de session (Bearer) du compte de sync, mémorisé pour restaurer la
/// session au démarrage.
///
/// Vit dans le même trousseau que le mot de passe ([SyncCredentials] /
/// `flutter_secure_storage`) et **plus dans `SharedPreferences`** : sur Android,
/// ces préférences sont un XML en clair dans l'espace privé de l'app — un jeton
/// y survivrait à un vol de fichier (sauvegarde, root) et resterait valable 24 h.
///
/// Le jeton est lié au serveur et à l'e-mail comme le mot de passe : un jeton
/// mémorisé pour un compte n'est jamais restauré silencieusement pour un autre.
class SyncTokenStore {
  /// [timeout] borne chaque appel au keystore, comme pour [SyncCredentials]
  /// (un trousseau verrouillé sans agent de déverrouillage peut ne jamais
  /// répondre — une session ne doit pas pouvoir figer le démarrage pour ça).
  SyncTokenStore({SecretStore? store, this.timeout = const Duration(seconds: 5)})
    : _store = _BoundSecretStore(
        store ?? const KeystoreSecretStore(),
        'sync_token',
        'token',
        timeout,
      );

  final _BoundSecretStore _store;

  /// Durée maximale d'un aller-retour avec le keystore.
  final Duration timeout;

  /// Mémorise [token] pour le compte ([serverUrl], [email]).
  Future<void> save({
    required String serverUrl,
    required String email,
    required String token,
  }) => _store.save(serverUrl: serverUrl, email: email, value: token);

  /// Jeton mémorisé pour ce compte, ou `null` s'il n'y en a pas (jamais
  /// mémorisé, autre serveur/e-mail, entrée illisible ou keystore indisponible
  /// — même politique que [SyncCredentials.read]).
  Future<String?> read({
    required String serverUrl,
    required String email,
  }) => _store.read(serverUrl: serverUrl, email: email);

  /// Oublie le jeton (déconnexion, session expirée/révoquée, compte supprimé).
  Future<void> clear() => _store.clear();
}