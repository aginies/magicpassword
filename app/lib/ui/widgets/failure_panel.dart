import 'package:material_ui/material_ui.dart';

/// Échec centré : une icône, le message d'erreur et un bouton « Réessayer ».
///
/// Utilisé par la liste des groupes et le détail d'un groupe ; les deux
/// n'en différaient que par l'icône (un groupe au code périmé affiche une clé
/// barrée) et par l'action de reprise.
///
/// Le bouton n'est pas optionnel : après un échec de sync, la seule reprise
/// possible est un nouvel essai, et l'oublier rendait l'écran mort.
class FailurePanel extends StatelessWidget {
  const FailurePanel({
    super.key,
    required this.icon,
    required this.message,
    required this.retryLabel,
    required this.onRetry,
  });

  final IconData icon;

  /// Message déjà localisé (voir `failureText`).
  final String message;

  final String retryLabel;

  /// Relance l'opération échouée (rafraîchir la liste, rouvrir le groupe…).
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              icon: const Icon(Icons.refresh),
              label: Text(retryLabel),
              onPressed: onRetry,
            ),
          ],
        ),
      ),
    );
  }
}