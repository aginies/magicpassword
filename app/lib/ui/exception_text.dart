import '../sync/http_transport.dart';

/// Message d'erreur d'un dialogue, depuis une exception **brute**.
///
/// Cousin de [failureText] (`ui/failure_text.dart`), qui traduit une [Failure]
/// déjà typée. Ici on n'a pas de [Failure] : les dialogues de connexion au
/// serveur attrapent `on Exception` et affichent tel quel. Sans cette fonction,
/// chaque dialogue réécrivait le même test — et un `SyncException` affiché par
/// `toString()` montre `SyncException(401): …`, alors que [SyncException.message]
/// est la phrase déjà lisible pour l'utilisateur.
///
/// Le repli sur [Object.toString] couvre tout le reste (erreurs de format, de
/// fichier, du moteur HTTP) : mieux vaut une ligne brute qu'un message vide.
String exceptionText(Object error) =>
    error is SyncException ? error.message : error.toString();