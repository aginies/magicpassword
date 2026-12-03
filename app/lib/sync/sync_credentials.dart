import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Petit magasin clé/valeur « secret » : le keystore de la plateforme
/// (Keystore Android, Keychain iOS/macOS, libsecret/DPAPI ailleurs).
///
/// Abstract pour les tests : [SyncCredentials] s'en sert sans toucher au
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
  /// [timeout] borne chaque appel au keystore : `flutter_secure_storage`
  /// (libsecret/Keychain) peut rester **bloqué** quand le trousseau est
  /// verrouillé sans agent de déverrouillage, et un appel qui ne rend jamais
  /// la main gelait le dialogue de reconnexion (voile/écran noir figé).
  SyncCredentials({SecretStore? store, this.timeout = const Duration(seconds: 5)})
    : _store = store ?? const KeystoreSecretStore();

  static const _key = 'sync_password';

  final SecretStore _store;

  /// Durée maximale d'un aller-retour avec le keystore.
  final Duration timeout;

  /// Enregistre [password] pour le compte ([serverUrl], [email]).
  ///
  /// Un mot de passe vide n'est pas enregistré (efface l'entrée existante :
  /// c'est ce que fait déjà [clear] côté appelant). Laisse remonter les
  /// erreurs du keystore : l'UI doit savoir que la biométrie ne pourra pas
  /// servir.
  Future<void> save({
    required String serverUrl,
    required String email,
    required String password,
  }) async {
    if (password.isEmpty) return;
    await _store
        .write(
          _key,
          jsonEncode({
            'serverUrl': serverUrl,
            'email': email,
            'password': password,
          }),
        )
        .timeout(timeout);
  }

  /// Mot de passe enregistré pour ce compte, ou `null` s'il n'y en a pas
  /// (jamais enregistré, autre serveur/e-mail, entrée illisible ou keystore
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
      // couverte) : traité comme « pas de mot de passe » plutôt que de faire
      // échouer le dialogue de reconnexion. On attrape large (`Object`) : le
      // keystore natif remonte aussi des `Error` (binding non initialisé).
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
    final url = json['serverUrl'];
    final mail = json['email'];
    final password = json['password'];
    if (url != serverUrl || mail != email) return null;
    return password is String && password.isNotEmpty ? password : null;
  }

  /// Oublie le mot de passe enregistré (déconnexion, changement de mot de
  /// passe, compte supprimé, biométrie désactivée).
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
