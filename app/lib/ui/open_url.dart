import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';

/// Normalise une URL du coffre et dit si elle est ouvrable dans un navigateur.
///
/// Renvoie l'[Uri] à ouvrir, ou `null` si elle ne l'est pas :
/// - chaîne vide → `null` ;
/// - sans schéma (`example.com`, `example.com/login`) → traitée comme
///   `https://` (c'est le format le plus courant dans les exports) ;
/// - seuls les schémas `http` / `https` sont ouvrables : le coffre peut
///   contenir `ssh://`, `mongodb://`, `mariadb://`, etc. (entrées serveur /
///   base de données), qu'un navigateur ne peut pas ouvrir.
Uri? openableUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return null;
  final uri = trimmed.contains('://')
      ? Uri.tryParse(trimmed)
      : Uri.tryParse('https://$trimmed');
  if (uri == null) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  if (uri.host.isEmpty) return null;
  return uri;
}

/// Ouvre [url] dans le navigateur par défaut (http/https uniquement, voir
/// [openableUrl]).
///
/// Échec (pas de navigateur, URL invalide) → snackbar, pas de crash. Le
/// contexte est vérifié avec `mounted` avant d'afficher quoi que ce soit.
Future<void> openInBrowser(BuildContext context, String url) async {
  final l10n = AppLocalizations.of(context);
  final uri = openableUrl(url);
  if (uri == null) return;
  bool launched = false;
  try {
    launched = await launchUrl(
      uri,
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {
    launched = false;
  }
  if (!launched && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.openInBrowserFailed)),
    );
  }
}
