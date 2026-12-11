/// Échecs de l'application : **un seul type** (`Failure`), **une seule nature**
/// ([FailureKind]) + **un seul détail** technique, traduits par **un seul
/// formateur** (`ui/failure_text.dart`).
///
/// Avant cette unification, quatre conventions coexistaient (`VaultError`,
/// `GroupException`, la hiérarchie `SyncException`, `FprintdException`) et deux
/// formateurs d'UI parallèles — quatre façons d'échouer = quatre endroits où
/// oublier de traduire ou de journaliser le détail.
///
/// ## Frontières avec les exceptions de transport
///
/// Les exceptions *techniques* (réseau, plateforme) ne deviennent des
/// [Failure] qu'à une **frontière de contrôleur**, jamais plus bas :
///
/// - `SyncException` et ses sous-classes (levées par `sync/`) sont traduites
///   en [Failure] par `GroupController._run` (et par les écrans de sync, qui
///   affichent alors le message serveur brut — pas de traduction possible d'un
///   message libre) ;
/// - `FprintdException` (levée par `platform/fprintd/`) est traduite en
///   `BiometricResult` par le backend (`_mapError`) avant d'atteindre l'UI.
///
/// Un [Failure] décrit donc toujours un **fait utilisateur** (« code de
/// partage illisible », « coffre corrompu »), jamais un message D-Bus ou HTTP.
library;

import 'package:flutter/foundation.dart';

/// Nature d'un échec utilisateur, toutes frontières confondues.
///
/// Les valeurs sont préfixées par leur domaine (`vault*`, `group*`) : un seul
/// enum, mais on sait de quel écran vient l'échec.
enum FailureKind {
  // --- coffre personnel -------------------------------------------------

  /// Aucun fichier de coffre à l'emplacement attendu.
  vaultMissing,

  /// Mot de passe maître refusé par le fichier.
  vaultWrongPassword,

  /// Fichier présent mais illisible (en-tête, HMAC, déchiffrement).
  vaultCorrupt,

  /// La création du coffre a échoué (écriture disque, KDF…).
  vaultCreateFailed,

  /// L'ouverture a échoué pour une autre raison que ci-dessus.
  vaultOpenFailed,

  /// La sauvegarde a échoué (disque plein, permissions…).
  vaultSaveFailed,

  /// Le changement de mot de passe maître a échoué.
  vaultChangePasswordFailed,

  // --- groupes de partage ------------------------------------------------

  /// Pas de session de sync : les groupes passent par le même serveur.
  groupNotConnected,

  /// Code de partage illisible (faute de recopie, QR abîmé).
  groupInvalidCode,

  /// Le compte n'est pas (encore) membre : le propriétaire doit l'ajouter.
  groupNotMember,

  /// Clé de groupe absente du trousseau / du coffre ouvert.
  groupKeyMissing,

  /// La clé du groupe a tourné depuis la dernière réception.
  groupKeyStale,

  /// Le coffre du groupe n'a pas encore été créé (création interrompue).
  groupNoBlob,

  /// Conflit de version (le serveur a une version plus récente).
  groupConflict,

  /// La clé ne déchiffre pas ce groupe : resscanner le QR.
  groupWrongKey,

  /// Serveur injoignable (erreur réseau traduite par la frontière).
  groupNetwork,

  /// Le serveur a refusé l'opération (4xx/5xx, rôle insuffisant).
  groupServer,

  /// Hors ligne : l'opération d'écriture a besoin du serveur (le groupe est
  /// ouvert depuis la copie locale, ou la liste est une copie périmée).
  groupOffline,

  /// Aucune copie locale de ce groupe (jamais synchronisé sur cet appareil,
  /// ou cache vidé) : le téléchargement initial passe par le serveur.
  groupNoCache,
}

/// Échec utilisateur : une nature traduisible ([kind]) + un détail technique
/// optionnel ([detail], message d'exception ou de serveur, **jamais traduit**).
///
/// Le détail est **journalisé à la construction** (mode debug) et **affiché
/// entre parenthèses** par le formateur d'UI : il n'est jamais perdu deux fois.
class Failure implements Exception {
  Failure(this.kind, [this.detail = '']) {
    // Le détail est documenté « pour les logs » : il est journalisé ici, à la
    // construction — l'endroit où l'échec naît et où le contexte technique
    // (message serveur, versions de clé) est encore complet. `debugPrint` est
    // muet en release (discipline « zéro debugPrint en prod » du dépôt) : en
    // release, le détail reste visible par l'utilisateur via le formateur —
    // jamais perdu deux fois.
    if (kDebugMode && detail.isNotEmpty) {
      debugPrint('Failure: $this');
    }
  }

  /// Nature de l'échec (traduite par l'UI, jamais affichée brute).
  final FailureKind kind;

  /// Message brut de l'exception sous-jacente, s'il y en a un. Affiché entre
  /// parenthèses, après la phrase traduite : utile au diagnostic, jamais
  /// présenté comme le message principal.
  final String detail;

  @override
  String toString() => 'Failure(${kind.name})${detail.isEmpty ? '' : ': $detail'}';
}