import 'package:intl/intl.dart';

/// Formate un timestamp de sync (millisecondes depuis l'époque) en date + heure
/// lisible, dans la langue [localeTag] (ex. `'fr'`, `'en'`, `'de'`).
///
/// Renvoie `''` si [ts] est nul ou négatif (aucun sync effectué). Un format
/// fixe (`yyyy-MM-dd HH:mm`) sert de repli si la locale n'est pas reconnue.
String formatSyncTime(int ts, String localeTag) {
  if (ts <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ts);
  try {
    return DateFormat.yMd(localeTag).add_Hms().format(dt);
  } catch (_) {
    return DateFormat('yyyy-MM-dd HH:mm').format(dt);
  }
}

/// Variante compacte de [formatSyncTime] : date + heure **sans les secondes**,
/// pour un affichage court (topbar). Même repli et même comportement sur
/// timestamp invalide (`''`).
String formatSyncTimeCompact(int ts, String localeTag) {
  if (ts <= 0) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(ts);
  try {
    return DateFormat.yMd(localeTag).add_Hm().format(dt);
  } catch (_) {
    return DateFormat('yyyy-MM-dd HH:mm').format(dt);
  }
}
