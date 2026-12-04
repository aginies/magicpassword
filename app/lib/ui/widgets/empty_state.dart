import 'package:material_ui/material_ui.dart';

/// État vide centré : une icône, un titre, une invite.
///
/// Utilisé par le coffre (« aucun résultat ») et par la corbeille (« vide ») ;
/// les deux n'en différaient que par le texte et la taille du titre.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.hint,
    this.titleTextStyle,
  });

  final IconData icon;
  final String title;
  final String hint;

  /// Style du titre ; [TextTheme.titleMedium] par défaut.
  final TextStyle? titleTextStyle;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 64, color: scheme.outline),
            const SizedBox(height: 16),
            Text(
              title,
              style: titleTextStyle ?? Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              hint,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
