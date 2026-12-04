import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../sync/sync_service.dart';

/// Voile modal affiché pendant une opération de synchronisation **bloquante**
/// (pull, connexion/reconnexion, suppression de compte) : l'utilisateur voit
/// que le sync est en cours et ne peut rien modifier pendant ce temps.
///
/// Les push après sauvegarde locale ne sont pas bloquants (voir
/// [SyncService.isSyncBlocking]) : une édition ne doit pas attendre le
/// réseau, surtout hors ligne (timeout).
///
/// Se place au-dessus de la racine (`home:` dans `app.dart`) pour couvrir
/// l'écran de déverrouillage comme le coffre déverrouillé.
class SyncProgressGate extends StatelessWidget {
  const SyncProgressGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final sync = context.watch<SyncService>();
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    // [child] est TOUJOURS au même endroit dans l'arbre (premier enfant du
    // Stack) : l'apparition/disparition du voile n'ajoute/retire que les
    // éléments superposés. Si child changeait de position (enfant direct vs
    // enfant du Stack) quand isSyncBlocking basculerait, Flutter
    // démonterait/remonterait tout le sous-arbre — perdant le Navigateur,
    // les routes poussées (détail/édition) et les contrôleurs de texte
    // (ex. la recherche, qui apparaissait « vide » alors que la liste restait
    // filtrée, le query vivant dans le VaultController).
    return Stack(
      children: [
        child,
        if (sync.isSyncBlocking) ...[
          // Barrière modale : absorbe tous les événements pointeur.
          const ModalBarrier(dismissible: false, color: Colors.black45),
          Center(
            child: Card(
              // Couleur explicite : en thème AMOLED la carte par défaut
              // (#0A0A0A, élévation 0 par le thème) posée sur le fond noir
              // — lui-même assombri par la barrière — devient invisible :
              // on croyait à un écran noir figé plutôt qu'à un sync en
              // cours. `surfaceContainerHigh` garde le panneau lisible.
              color: scheme.surfaceContainerHigh,
              elevation: 8,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 24,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text(l10n.syncInProgress),
                  ],
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
