import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// Ligne libellé / valeur, style partagé.
///
/// La valeur est dans un [Flexible] alignée à droite : une valeur longue
/// (ex. le résumé KEM) se retourne au lieu de déborder.
class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Theme.of(context)
                .textTheme
                .bodyMedium
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(width: 16),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// Les 4 lignes d'info PQC (KEM hybride, au repos, KDF, format).
///
/// Partagées entre l'écran Réglages (dans une carte) et l'écran À propos
/// (sous un titre) : une seule source pour ces libellés.
class PqcInfoRows extends StatelessWidget {
  const PqcInfoRows({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      children: [
        InfoRow(label: l10n.kemHybrid, value: l10n.kemValue),
        InfoRow(label: l10n.atRest, value: l10n.atRestValue),
        InfoRow(label: l10n.kdf, value: l10n.kdfValue),
        InfoRow(label: l10n.format, value: l10n.formatValue),
      ],
    );
  }
}
