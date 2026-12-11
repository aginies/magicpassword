import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// Ligne libellé / valeur, style partagé.
///
/// La valeur est dans un [Flexible] alignée à droite : une valeur longue
/// (ex. le résumé KEM) se retourne au lieu de déborder.
///
/// [onTap] optionnel : la ligne devient cliquable (icône « ouvrir » à
/// droite) — utilisé par l'écran À propos pour les liens (licence, projet,
/// confidentialité).
class InfoRow extends StatelessWidget {
  const InfoRow({super.key, required this.label, required this.value, this.onTap});

  final String label;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final row = Padding(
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
          if (onTap != null) ...[
            const SizedBox(width: 8),
            Icon(Icons.open_in_new, size: 16, color: scheme.onSurfaceVariant),
          ],
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(onTap: onTap, child: row);
  }
}

/// Les 4 lignes d'info PQC (KEM hybride, au repos, KDF, format).
///
/// Affichées sur l'écran À propos (la section PQC des réglages a été
/// retirée — l'À propos est la seule source de ces libellés).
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
