import 'package:material_ui/material_ui.dart';

import '../app_version.dart';
import '../l10n/app_localizations.dart';
import 'open_url.dart';
import 'widgets/pqc_info.dart';
import 'widgets/section_title.dart';

/// Écran « À propos » : identité de l'app, résumé de la couche de
/// chiffrement post-quantique et liens (licence, projet, confidentialité).
/// Atteignable depuis la barre du bas (à droite, à côté de Coffre / Réglages).
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.aboutTitle)),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Center(
            child: Column(
              children: [
                Icon(Icons.lock, size: 64, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 8),
                Text(
                  l10n.appName,
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Text(
                  kAppVersion,
                  style: Theme.of(context)
                      .textTheme
                      .bodyMedium
                      ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          InfoRow(label: l10n.author, value: 'Antoine Giniès'),
          const SizedBox(height: 24),
          SectionTitle(l10n.aboutPqc),
          const PqcInfoRows(),
          const SizedBox(height: 16),
          // Liens : licence (texte complet sur gnu.org), dépôt du projet et
          // politique de confidentialité — ouverts dans le navigateur par
          // défaut (échec → snackbar, pas de crash).
          SectionTitle(l10n.aboutLinks),
          InfoRow(
            label: l10n.aboutLicense,
            value: l10n.licenseValue,
            onTap: () => openInBrowser(
              context,
              'https://www.gnu.org/licenses/gpl-3.0.en.html',
            ),
          ),
          InfoRow(
            label: l10n.aboutProject,
            value: l10n.aboutProjectValue,
            onTap: () => openInBrowser(
              context,
              'https://github.com/aginies/magicpassword',
            ),
          ),
          InfoRow(
            label: l10n.aboutPrivacy,
            value: l10n.aboutPrivacyValue,
            onTap: () => openInBrowser(
              context,
              'https://github.com/aginies/magicpassword/blob/master/PRIVACY.md',
            ),
          ),
        ],
      ),
    );
  }
}
