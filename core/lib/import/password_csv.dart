/// Import / export des mots de passe au format CSV des navigateurs.
///
/// Les navigateurs savent exporter leurs mots de passe en CSV (Chrome/Edge/
/// Brave, Firefox, Safari) ; c'est la seule voie stable pour les récupérer
/// (lire `Login Data`/`logins.json` dépend du trousseau de l'OS et casse à
/// chaque changement). Ce module fait l'aller-retour :
///
/// - [parsePasswordCsv] : CSV → [CsvImportResult] (format détecté + entrées) ;
/// - [exportPasswordCsv] : entrées → CSV au format Chrome (importable par
///   Chrome, Edge, Brave, Firefox et Safari).
///
/// Aucune dépendance Flutter : testable seul, et réutilisable par le serveur.
///
/// ## Ce qui n'est jamais fait
///
/// - Le mot de passe n'est **jamais** `trim()`é (un espace en fin de mot de
///   passe est significatif) ; seuls titre, URL et utilisateur le sont.
/// - Rien n'est écrit dans un coffre ici : la fusion est calculée par
///   `planImport` (`import_plan.dart`), l'app se charge de l'écriture.
/// - Une clé privée passkey n'est **jamais** écrite par [exportPasswordCsv],
///   même si l'entrée en porte une : la retenue est décidée dans `core` pour
///   qu'aucun appelant ne puisse l'oublier, et signalée par un marqueur
///   `passkey: withheld` (voir [exportPasswordCsv]). L'import, lui, la lit
///   toujours : les exports tiers en portent, et les jeter silencieusement
///   laisserait l'utilisateur sans sa clé.
library;

import 'dart:convert';

import '../vault/entry.dart';

/// Format reconnu d'un export CSV de mots de passe.
///
/// Les libellés affichables ne sont **pas** ici : l'app les traduit (l10n).
enum PasswordCsvFormat {
  /// Chrome, Edge, Brave, Vivaldi : `name,url,username,password,note`.
  chrome,

  /// Firefox : `url,username,password,httpRealm,formActionOrigin,guid,…`.
  firefox,

  /// Safari (Trousseau → exporter) : `Title,URL,Username,Password,Notes,…`.
  safari,

  /// Bitwarden : `folder,favorite,type,name,…,login_uri,login_username,…`.
  bitwarden,

  /// KeePass 1.x/2.x : `Account,Login Name,Password,Web Site,Comments`.
  keepass,

  /// En-tête inconnu mais avec les colonnes minimales (url/utilisateur/mdp).
  generic,
}

/// Une entrée lue dans un CSV, avant fusion avec le coffre.
class ImportedEntry {
  const ImportedEntry({
    required this.title,
    required this.url,
    required this.username,
    required this.password,
    this.notes = '',
    this.apiKey = '',
    this.otpAuth = '',
    this.entryType = '',
    this.passkeyRelyingParty = '',
    this.passkeyUsername = '',
    this.passkeyCredentialId = '',
    this.passkeyUserHandle = '',
    this.passkeyPrivateKeyPem = '',
    this.customFields = const <String, String>{},
  });

  /// Titre (nom du site, libellé du compte) ; jamais vide après parsing
  /// (repli sur l'hôte de [url]).
  final String title;

  /// URL normalisée : schéma `https://` ajouté s'il manquait.
  final String url;

  final String username;

  /// Mot de passe **non trimé** ; vide si la ligne n'en portait pas (elle est
  /// alors ignorée par le parsing, voir [CsvImportResult.skipped]).
  final String password;

  final String notes;

  /// Clé API extraite de la note (format d'export MagicPassword : ligne
  /// `apiKey: …`) ; `''` si la source n'en portait pas.
  final String apiKey;

  /// Chaîne `otpauth://…` si l'export en contenait une (Safari, Bitwarden).
  final String otpAuth;

  /// Type d'entrée indiqué par la source (ex. colonne `type` d'un export
  /// Bitwarden), en nom d'[EntryType] ; `''` si la source n'en portait pas.
  ///
  /// La détection complète (note, URL, champs) est faite par
  /// [detectEntryType] au moment de la fusion, pas ici.
  final String entryType;

  /// Attributs passkey extraits de la note (convention KeePassXC
  /// `KPEX_PASSKEY_*` ou format d'export MagicPassword `passkeyXxx: …`) ;
  /// `''` si la source n'en portait pas. Voir [extractPasskeyFromNotes].
  final String passkeyRelyingParty;
  final String passkeyUsername;
  final String passkeyCredentialId;
  final String passkeyUserHandle;

  /// Clé privée au format PEM, **jamais écrite par [exportPasswordCsv]**.
  ///
  /// Le champ n'existe que dans le sens de l'import : une source tierce (une
  /// convention KeePassXC, un export MagicPassword antérieur) peut la porter et
  /// le coffre la conserve. La politique « une clé privée ne sort jamais en
  /// clair dans un CSV » est appliquée **ici**, dans `core`, et non chez les
  /// appelants : aucun appelant ne peut donc la contourner.
  final String passkeyPrivateKeyPem;

  /// `true` si la ligne porte au moins un attribut passkey : une telle ligne
  /// est conservée même sans mot de passe (c'est le seul contenu qui lui est
  /// propre).
  bool get hasPasskeyData =>
      passkeyRelyingParty.isNotEmpty ||
      passkeyUsername.isNotEmpty ||
      passkeyCredentialId.isNotEmpty ||
      passkeyUserHandle.isNotEmpty ||
      passkeyPrivateKeyPem.isNotEmpty;

  /// Colonnes inconnues du parseur, conservées telles quelles (rien n'est
  /// perdu silencieusement).
  final Map<String, String> customFields;

  /// Clé de fusion avec le coffre : hôte normalisé + utilisateur en minuscules.
  ///
  /// Voir [matchKeyOf] ; deux entrées de même clé et même mot de passe sont des
  /// doublons, de même clé et mot de passe différent un conflit.
  String get matchKey => matchKeyOf(url: url, username: username);

  @override
  String toString() => 'ImportedEntry($title, $url, $username)';
}

/// Erreur de format : le fichier n'est pas un export de mots de passe lisible.
class CsvFormatException implements Exception {
  CsvFormatException(this.message);

  final String message;

  @override
  String toString() => 'CsvFormatException: $message';
}

/// Résultat du parsing d'un export.
class CsvImportResult {
  const CsvImportResult({
    required this.format,
    required this.entries,
    required this.skipped,
    required this.warnings,
    required this.delimiter,
  });

  final PasswordCsvFormat format;

  /// Entrées retenues, dédoublonnées **dans le fichier** (même [ImportedEntry.matchKey]
  /// et même mot de passe).
  final List<ImportedEntry> entries;

  /// Lignes ignorées : sans mot de passe, sans clé API, sans TOTP, sans
  /// attribut passkey, sans note ni champ personnalisé (ou vides).
  final int skipped;

  /// Messages techniques non bloquants (ex. colonnes inconnues), en anglais :
  /// l'app décide quoi en montrer.
  final List<String> warnings;

  /// Séparateur détecté (`,` par défaut, `;` pour un export Excel européen).
  final String delimiter;

  /// Nombre de lignes de données retenues ou ignorées (les doublons exacts
  /// du fichier, retirés avant comptage, n'y figurent pas : voir [warnings]).
  int get total => entries.length + skipped;

  @override
  String toString() =>
      'CsvImportResult(${format.name}, ${entries.length} entrées, '
      '$skipped ignorées)';
}

// ---------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------

/// Alias de colonnes (normalisées : minuscules, sans espace ni ponctuation).
const Map<String, List<String>> _fieldAliases = <String, List<String>>{
  'title': <String>['name', 'title', 'account'],
  'url': <String>['url', 'website', 'loginuri', 'uri', 'origin'],
  'username': <String>[
    'username',
    'loginname',
    'loginusername',
    'user',
    'login',
  ],
  'password': <String>['password', 'loginpassword'],
  'notes': <String>['note', 'notes', 'comments', 'extra'],
  'otp': <String>['otpauth', 'logintotp', 'otp', 'totp'],
};

/// Colonnes connues mais sans intérêt pour un coffre MagicPassword :
/// métadonnées du navigateur, ou champs propres au gestionnaire source.
const Set<String> _ignoredColumns = <String>{
  'httprealm',
  'formactionorigin',
  'guid',
  'timecreated',
  'timelastused',
  'timepasswordchanged',
  'type',
  'folder',
  'favorite',
  'reprompt',
  'fields',
  'android',
};

/// Parse un export CSV de mots de passe, quel que soit le navigateur.
///
/// [input] : contenu texte du fichier (UTF-8, BOM toléré).
/// [formatHint] : force un format au lieu de la détection par en-tête (utile
/// pour un fichier à en-tête renommé).
///
/// Lève [CsvFormatException] si le fichier est vide, illisible ou sans colonne
/// de mot de passe — jamais d'import silencieusement faux.
CsvImportResult parsePasswordCsv(String input, {PasswordCsvFormat? formatHint}) {
  var text = input;
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  if (text.trim().isEmpty) throw CsvFormatException('empty file');

  final delimiter = _sniffDelimiter(text);
  final rows = _parseRows(text, delimiter);
  if (rows.isEmpty) throw CsvFormatException('no row found');

  final headers = rows.first
      .map(_normalizeHeader)
      .toList(growable: false);
  final columns = _mapColumns(headers);
  if (!columns.containsKey('password')) {
    throw CsvFormatException(
      'no password column (found: ${headers.join(', ')})',
    );
  }
  final format = formatHint ?? _detectFormat(headers);
  // Bitwarden porte le type d'entrée dans une colonne `type` dédiée.
  final typeColumn = _findColumnIndex(headers, 'type');

  final entries = <ImportedEntry>[];
  final seen = <String>{};
  final warnings = <String>[];
  var skipped = 0;
  var duplicated = 0;

  for (final row in rows.skip(1)) {
    final password = _cell(row, columns['password']);
    final url = _normalizeUrl(_cell(row, columns['url']));
    final username = _cell(row, columns['username']).trim();
    // La clé API, l'URI TOTP et les attributs passkey voyagent dans la note
    // (format d'export MagicPassword) : on les extrait avant de décider si
    // la ligne a un contenu à conserver.
    final (apiKey, notesAfterKey) = extractApiKeyFromNotes(
      _cell(row, columns['notes']).trim(),
    );
    final (noteOtp, notesAfterOtp) = extractOtpAuthFromNotes(notesAfterKey);
    final passkey = extractPasskeyFromNotes(notesAfterOtp);
    final notes = passkey.notes;
    // Colonne TOTP dédiée (Safari, Bitwarden) prioritaire, sinon la note.
    final otpColumn = _cell(row, columns['otp']).trim();
    final otpAuth = otpColumn.isNotEmpty ? otpColumn : noteOtp;
    final customFields = _customFields(row, headers, columns);
    // On ne garde une ligne que si elle porte un secret (mot de passe, clé
    // API, TOTP, passkey) ou un contenu (note, champ personnalisé) : les
    // lignes sans aucun de ces éléments (ex. « mot de passe » vide, sans
    // note) sont sautées.
    if (password.isEmpty &&
        apiKey.isEmpty &&
        otpAuth.isEmpty &&
        !passkey.hasData &&
        notes.isEmpty &&
        customFields.isEmpty) {
      skipped++;
      continue;
    }
    final title = _cell(row, columns['title']).trim();
    final entry = ImportedEntry(
      title: title.isEmpty ? _hostOf(url) : title,
      url: url,
      username: username,
      password: password,
      notes: notes,
      apiKey: apiKey,
      otpAuth: otpAuth,
      entryType:
          _mapSourceType(typeColumn == null ? '' : _cell(row, typeColumn)),
      passkeyRelyingParty: passkey.relyingParty,
      passkeyUsername: passkey.username,
      passkeyCredentialId: passkey.credentialId,
      passkeyUserHandle: passkey.userHandle,
      passkeyPrivateKeyPem: passkey.privateKeyPem,
      customFields: customFields,
    );
    if (entry.matchKey.isNotEmpty &&
        !seen.add(
          // L'identifiant de credential distingue deux passkeys du même
          // compte (même hôte + utilisateur, même mot de passe vide).
          '${entry.matchKey}\u0000${entry.password}\u0000${entry.apiKey}'
          '\u0000${entry.passkeyCredentialId}',
        )) {
      duplicated++;
      continue;
    }
    entries.add(entry);
  }

  if (skipped > 0) warnings.add('$skipped row(s) without password skipped');
  if (duplicated > 0) warnings.add('$duplicated duplicate row(s) in file');

  return CsvImportResult(
    format: format,
    entries: entries,
    skipped: skipped,
    warnings: warnings,
    delimiter: delimiter,
  );
}

/// Détecte le séparateur sur la première ligne (`,` par défaut, `;` pour un
/// export tableur européen).
String _sniffDelimiter(String text) {
  final firstLine = text.split('\n').first;
  var commas = 0;
  var semicolons = 0;
  var inQuotes = false;
  for (var i = 0; i < firstLine.length; i++) {
    final c = firstLine[i];
    if (c == '"') {
      inQuotes = !inQuotes;
    } else if (!inQuotes && c == ',') {
      commas++;
    } else if (!inQuotes && c == ';') {
      semicolons++;
    }
  }
  return semicolons > commas ? ';' : ',';
}

/// Découpe un CSV en lignes de champs (RFC 4180) : champs entre guillemets,
/// `""` échappé, séparateurs et sauts de ligne à l'intérieur d'un champ.
List<List<String>> _parseRows(String text, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var rowHasContent = false;
  var i = 0;

  void endField() {
    row.add(field.toString());
    field.clear();
  }

  void endRow() {
    endField();
    // Une ligne composée d'un seul champ vide n'apporte rien.
    if (rowHasContent || row.any((f) => f.isNotEmpty)) rows.add(row);
    row = <String>[];
    rowHasContent = false;
  }

  while (i < text.length) {
    final c = text[i];
    if (inQuotes) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      field.write(c);
      i++;
      continue;
    }
    if (c == '"') {
      inQuotes = true;
      rowHasContent = true;
      i++;
      continue;
    }
    if (c == delimiter) {
      endField();
      rowHasContent = true;
      i++;
      continue;
    }
    if (c == '\r' || c == '\n') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      endRow();
      i++;
      continue;
    }
    field.write(c);
    if (c.trim().isNotEmpty) rowHasContent = true;
    i++;
  }
  if (field.isNotEmpty || row.isNotEmpty || rowHasContent) endRow();

  return rows;
}

/// Normalise un nom de colonne : minuscules, sans espace ni ponctuation.
String _normalizeHeader(String header) =>
    header.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// Associe chaque champ logique à son index de colonne.
Map<String, int> _mapColumns(List<String> headers) {
  final columns = <String, int>{};
  for (final alias in _fieldAliases.entries) {
    for (var i = 0; i < headers.length; i++) {
      if (alias.value.contains(headers[i])) {
        columns[alias.key] = i;
        break;
      }
    }
  }
  return columns;
}

/// Index de la colonne dont l'en-tête normalisé vaut [header], ou `null`.
int? _findColumnIndex(List<String> headers, String header) {
  for (var i = 0; i < headers.length; i++) {
    if (headers[i] == header) return i;
  }
  return null;
}

/// Traduit la valeur de la colonne `type` d'un export Bitwarden en nom
/// d'[EntryType] (ou `''` si absente/inconnue).
String _mapSourceType(String raw) {
  switch (raw.trim().toLowerCase()) {
    case 'login':
      return EntryType.web.name;
    case 'card':
      return EntryType.card.name;
    case 'identity':
      return EntryType.identity.name;
    case 'secure_note':
    case 'note':
      return EntryType.other.name;
    default:
      return '';
  }
}

/// Détecte le format d'export à partir de l'en-tête.
PasswordCsvFormat _detectFormat(List<String> headers) {
  final set = headers.toSet();
  if (set.contains('httprealm') ||
      set.contains('formactionorigin') ||
      set.contains('timepasswordchanged')) {
    return PasswordCsvFormat.firefox;
  }
  if (set.contains('loginpassword') && set.contains('loginusername')) {
    return PasswordCsvFormat.bitwarden;
  }
  if (set.contains('website') && set.contains('loginname')) {
    return PasswordCsvFormat.keepass;
  }
  // Safari : « Title,… » ; Chrome et dérivés : « name,… ».
  if (set.contains('title')) return PasswordCsvFormat.safari;
  if (set.contains('name')) return PasswordCsvFormat.chrome;
  // En-tête inconnu : la présence d'une colonne mot de passe (contrôlée par
  // l'appelant) suffit à importer, d'où le repli générique.
  return PasswordCsvFormat.generic;
}

/// Lit une cellule (chaîne vide si la ligne est plus courte que l'en-tête).
/// Si la cellule a été échappée pour neutraliser l'injection de formules
/// (apostrophe suivie de '=', '+', '-', '@', etc.), l'apostrophe de garde est retirée.
String _cell(List<String> row, int? index) {
  if (index == null || index >= row.length) return '';
  final val = row[index];
  if (val.length >= 2 &&
      val.startsWith("'") &&
      (val[1] == '=' ||
          val[1] == '+' ||
          val[1] == '-' ||
          val[1] == '@' ||
          val[1] == '\t' ||
          val[1] == '\r')) {
    return val.substring(1);
  }
  return val;
}

/// Colonnes inconnues du parseur, conservées (nom d'origine → valeur).
Map<String, String> _customFields(
  List<String> row,
  List<String> headers,
  Map<String, int> columns,
) {
  final known = columns.values.toSet();
  final custom = <String, String>{};
  for (var i = 0; i < headers.length && i < row.length; i++) {
    final header = headers[i];
    if (known.contains(i) || header.isEmpty || _ignoredColumns.contains(header)) {
      continue;
    }
    final value = row[i].trim();
    if (value.isEmpty) continue;
    custom[header] = value;
  }
  return custom;
}

/// Ajoute `https://` à une URL sans schéma (les CSV du navigateur en donnent
/// souvent sans, ex. `example.com/login`).
String _normalizeUrl(String raw) {
  final url = raw.trim();
  if (url.isEmpty) return '';
  // `android://<hash>@com.example.app` (export Chrome Android) reste tel quel.
  if (url.contains('://')) return url;
  return 'https://$url';
}

/// Hôte d'une URL, sans `www.` ni port (chaîne vide si indéterminable).
String _hostOf(String url) {
  if (url.trim().isEmpty) return '';
  final uri = Uri.tryParse(url.contains('://') ? url : 'https://$url');
  final host = uri?.host ?? '';
  return host.toLowerCase().replaceFirst(RegExp(r'^www\.'), '');
}

/// Clé de fusion d'une entrée : hôte normalisé + utilisateur en minuscules.
///
/// Deux entrées de même clé désignent le même compte chez le même site ; le
/// mot de passe décide ensuite entre doublon et conflit. Une entrée sans URL
/// ni utilisateur a une clé vide : elle ne fusionne avec rien.
String matchKeyOf({required String url, required String username}) {
  final host = _hostOf(url);
  final user = username.trim().toLowerCase();
  if (host.isEmpty && user.isEmpty) return '';
  return '$host\u0000$user';
}

// ---------------------------------------------------------------------------
// Détection du type d'entrée
// ---------------------------------------------------------------------------

/// Schémas d'URL considérés comme bases de données.
const Set<String> _databaseSchemes = <String>{
  'postgres', 'postgresql', 'mysql', 'mariadb', 'mongodb', 'mongodb+srv',
  'redis', 'rediss', 'sqlite', 'sqlite3', 'mssql', 'clickhouse',
  'cockroachdb', 'elasticsearch', 'opensearch',
};

/// Schémas d'URL considérés comme serveurs.
const Set<String> _serverSchemes = <String>{
  'ssh', 'sftp', 'ftp', 'ftps', 'vnc', 'rdp',
};

/// Clés de note (format d'export MagicPassword) caractéristiques d'une carte.
const Set<String> _cardNoteKeys = <String>{
  'cardnumber', 'cardname', 'cardcvv', 'cardexpirationdate',
  'cardbank', 'cardtype', 'cardcompany',
};

/// Clés de note caractéristiques d'une identité.
const Set<String> _identityNoteKeys = <String>{
  'fullname', 'passportnumber', 'nationalidnumber', 'street', 'city',
  'zipcode', 'firstname', 'lastname', 'organization', 'jobtitle', 'cellphone',
};

/// Déduit le [EntryType] d'une ligne importée.
///
/// Priorité :
/// 1. `android://…` → [EntryType.other] (application mobile) ;
/// 2. type explicite de la source ([ImportedEntry.entryType], ex. colonne
///    `type` de Bitwarden) ;
/// 3. ligne `type: <valeur>` dans la note (format d'export MagicPassword) ;
/// 4. schéma d'URL de base de données (`postgres://`, `mysql://`, …) ;
/// 5. champs carte dans la note (`cardNumber: …`, …) ;
/// 6. champs identité dans la note (`fullName: …`, …) ;
/// 7. URL de serveur (schéma `ssh://`, … ou hôte adresse IP) ;
/// 8. clé API (champ dédié [ImportedEntry.apiKey] ou ligne `apiKey:` de la
///    note) — une entrée sans autre marqueur n'est pas une entrée web ;
/// 9. repli [EntryType.web].
EntryType detectEntryType(ImportedEntry entry) {
  if (entry.url.startsWith('android://')) return EntryType.other;
  final explicit = EntryType.tryParse(entry.entryType);
  if (explicit != null) return explicit;

  final noteLines = entry.notes.split('\n');
  for (final line in noteLines) {
    final idx = line.indexOf(':');
    if (idx <= 0) continue;
    final key = line.substring(0, idx).trim().toLowerCase();
    if (key == 'type') {
      final t = EntryType.tryParse(line.substring(idx + 1).trim());
      if (t != null) return t;
    }
  }

  final scheme = _urlScheme(entry.url);
  if (scheme != null) {
    if (_databaseSchemes.contains(scheme)) return EntryType.database;
    if (_serverSchemes.contains(scheme)) return EntryType.server;
  }

  final keys = _noteKeys(noteLines);
  if (keys.any(_cardNoteKeys.contains)) return EntryType.card;
  if (keys.any(_identityNoteKeys.contains)) return EntryType.identity;

  if (scheme == null || scheme.startsWith('http')) {
    if (_isIpHost(entry.url)) return EntryType.server;
  }

  // Clé API : champ dédié ([ImportedEntry.apiKey], rempli par
  // [extractApiKeyFromNotes]) ou ligne `apiKey:` restée dans la note.
  // Placé après les marqueurs plus spécifiques (carte, identité, serveur) :
  // une entrée serveur qui porte aussi une clé API reste un serveur.
  if (entry.apiKey.isNotEmpty || keys.contains('apikey')) {
    return EntryType.apiKey;
  }
  return EntryType.web;
}

/// Retire de [notes] les lignes `type: <valeur>` dont la valeur est un nom
/// d'[EntryType] connu (consommées par [detectEntryType], à ne pas réécrire à
/// l'export). Les autres lignes `type: …` (notes utilisateur) sont conservées.
String stripTypeNoteLines(String notes) {
  final kept = <String>[];
  for (final line in notes.split('\n')) {
    final idx = line.indexOf(':');
    if (idx > 0 &&
        line.substring(0, idx).trim().toLowerCase() == 'type' &&
        EntryType.tryParse(line.substring(idx + 1).trim()) != null) {
      continue;
    }
    kept.add(line);
  }
  return kept.join('\n');
}

/// Schéma d'une URL (minuscules, sans `://`), ou `null` si absent.
String? _urlScheme(String url) {
  final idx = url.indexOf('://');
  if (idx <= 0) return null;
  return url.substring(0, idx).toLowerCase();
}

/// Extrait la ligne `apiKey: <valeur>` d'une note (format d'export
/// MagicPassword) et la retire de la note.
///
/// Renvoie `(apiKey, notesRestantes)` ; `apiKey` est `''` si la note n'en
/// contenait pas. Sans cela, une entrée qui n'a qu'une clé API (pas de mot de
/// passe) serait perdue à l'import, et l'aller-retour export → import ne
/// restaurerait pas le champ dédié.
(String apiKey, String notes) extractApiKeyFromNotes(String notes) {
  var apiKey = '';
  final kept = <String>[];
  for (final line in notes.split('\n')) {
    final idx = line.indexOf(':');
    if (idx > 0 && line.substring(0, idx).trim().toLowerCase() == 'apikey') {
      if (apiKey.isEmpty) apiKey = line.substring(idx + 1).trim();
      continue;
    }
    kept.add(line);
  }
  return (apiKey, kept.join('\n'));
}

/// Extrait la ligne `otpauth: <valeur>` d'une note (format d'export
/// MagicPassword) et la retire de la note.
///
/// Miroir de [extractApiKeyFromNotes] pour l'URI TOTP : sans cela, une entrée
/// qui n'a qu'un TOTP (pas de mot de passe) serait perdue à l'import au format
/// Chrome (pas de colonne TOTP), et l'aller-retour ne restaurerait pas le champ
/// 2FA. Renvoie `(otpAuth, notesRestantes)` ; `otpAuth` est `''` si la note
/// n'en contenait pas.
(String otpAuth, String notes) extractOtpAuthFromNotes(String notes) {
  var otpAuth = '';
  final kept = <String>[];
  for (final line in notes.split('\n')) {
    final idx = line.indexOf(':');
    if (idx > 0 && line.substring(0, idx).trim().toLowerCase() == 'otpauth') {
      if (otpAuth.isEmpty) otpAuth = line.substring(idx + 1).trim();
      continue;
    }
    kept.add(line);
  }
  return (otpAuth, kept.join('\n'));
}

/// Attributs passkey extraits d'une note.
typedef PasskeyNotes = ({
  String relyingParty,
  String username,
  String credentialId,
  String userHandle,
  String privateKeyPem,
  String notes,
});

extension PasskeyNotesData on PasskeyNotes {
  /// `true` si au moins un attribut est non vide.
  bool get hasData =>
      relyingParty.isNotEmpty ||
      username.isNotEmpty ||
      credentialId.isNotEmpty ||
      userHandle.isNotEmpty ||
      privateKeyPem.isNotEmpty;
}

/// Extrait les attributs passkey d'une note et les retire de celle-ci.
///
/// Deux notations sont reconnues, pour couvrir les deux sources réelles de
/// passkeys en CSV :
/// - le format d'export MagicPassword : `passkeyRelyingParty: …`,
///   `passkeyUsername: …`, `passkeyCredentialId: …`, `passkeyUserHandle: …`,
///   `passkeyPrivateKeyPem: …` (la clé privée y est encodée en base64, une
///   seule ligne) ;
/// - la convention KeePassXC `KPEX_PASSKEY_*` (exports tiers qui déversent
///   les champs personnalisés dans la note) : `KPEX_PASSKEY_RELYING_PARTY: …`,
///   etc. La clé privée y est un PEM multiligne : les lignes suivantes sont
///   capturées jusqu'à `-----END …-----`.
///
/// Renvoie un [PasskeyNotes] dont `notes` est la note sans les lignes
/// consommées ; chaque attribut est `''` si la note n'en portait pas. Sans
/// cette extraction, une entrée qui n'a qu'un passkey (pas de mot de passe)
/// serait perdue à l'import, et l'aller-retour export → import ne
/// restaurerait pas les attributs.
PasskeyNotes extractPasskeyFromNotes(String notes) {
  var relyingParty = '';
  var username = '';
  var credentialId = '';
  var userHandle = '';
  var privateKeyPem = '';
  final lines = notes.split('\n');
  final kept = <String>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final idx = line.indexOf(':');
    if (idx <= 0) {
      kept.add(line);
      continue;
    }
    final key = line.substring(0, idx).trim().toLowerCase();
    final value = line.substring(idx + 1).trim();
    switch (key) {
      case 'passkeyrelyingparty':
      case 'kpex_passkey_relying_party':
        if (relyingParty.isEmpty) relyingParty = value;
        break;
      case 'passkeyusername':
      case 'kpex_passkey_username':
        if (username.isEmpty) username = value;
        break;
      case 'passkeycredentialid':
      case 'kpex_passkey_credential_id':
        if (credentialId.isEmpty) credentialId = value;
        break;
      case 'passkeyuserhandle':
      case 'kpex_passkey_user_handle':
        if (userHandle.isEmpty) userHandle = value;
        break;
      case 'passkeyprivatekeypem':
      case 'kpex_passkey_private_key_pem':
        if (privateKeyPem.isEmpty) {
          if (value.startsWith('-----BEGIN')) {
            // PEM multiligne (notation KPEX) : capture les lignes suivantes
            // jusqu'à la ligne de fin `-----END …-----`. Le corps du PEM est
            // du base64 (pas de tirets), la détection de fin est sûre.
            final pem = StringBuffer(value);
            while (i + 1 < lines.length) {
              i++;
              pem.write('\n');
              pem.write(lines[i]);
              if (lines[i].endsWith('-----')) break;
            }
            privateKeyPem = pem.toString();
          } else if (key == 'passkeyprivatekeypem') {
            // Format d'export MagicPassword : la clé privée est encodée en
            // base64 pour tenir sur une ligne. On la décode (si l'encodage
            // est invalide, on garde la valeur brute : rien n'est perdu).
            try {
              privateKeyPem = utf8.decode(base64Decode(value));
            } on FormatException {
              privateKeyPem = value;
            }
          } else {
            privateKeyPem = value;
          }
        }
        break;
      default:
        kept.add(line);
    }
  }
  return (
    relyingParty: relyingParty,
    username: username,
    credentialId: credentialId,
    userHandle: userHandle,
    privateKeyPem: privateKeyPem,
    notes: kept.join('\n'),
  );
}

/// Hôte de l'URL est-il une adresse IP (v4 ou v6) ?
bool _isIpHost(String url) {
  final uri = Uri.tryParse(url.contains('://') ? url : 'https://$url');
  final host = uri?.host ?? '';
  if (host.isEmpty) return false;
  if (host.contains(':')) return true; // IPv6 (éventuellement entre [])
  return RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
}

/// Ensemble des clés `clé: valeur` présentes dans les lignes de note.
Set<String> _noteKeys(List<String> lines) {
  final keys = <String>{};
  for (final line in lines) {
    final idx = line.indexOf(':');
    if (idx <= 0) continue;
    keys.add(line.substring(0, idx).trim().toLowerCase());
  }
  return keys;
}

// ---------------------------------------------------------------------------
// Export
// ---------------------------------------------------------------------------

/// En-tête du CSV produit : format Chrome, importable par Chrome, Edge, Brave,
/// Firefox et Safari.
///
/// Privé : l'en-tête est une detail du format émis par [exportPasswordCsv], pas
/// un contrat que les appelants composent eux-mêmes.
const List<String> _exportCsvHeader = <String>[
  'name',
  'url',
  'username',
  'password',
  'note',
];

/// Sérialise des entrées en CSV importable par un navigateur (format Chrome).
///
/// **Clair** : le résultat contient les mots de passe en clair, c'est le
/// format attendu par les navigateurs. L'appelant doit prévenir l'utilisateur
/// et ne pas laisser le fichier traîner.
///
/// **Tout** est écrit : aucune entrée n'est filtrée, y compris celles sans mot
/// de passe (identités, cartes, passkeys) qui sortent avec une colonne
/// `password` vide — un export qui perd des lignes en silence est pire qu'un
/// CSV incomplet côté navigateur. C'est à l'appelant de choisir ce qu'il passe
/// ici.
///
/// La chaîne OTP, les attributs passkey et les champs personnalisés sont
/// reportés dans la note : Chrome n'a pas de colonne dédiée, mais rien ne doit
/// disparaître.
///
/// **Une exception assumée à « tout est écrit » : la clé privée passkey.**
/// Un CSV de navigateur est un fichier en clair qui traîne (Téléchargements,
/// synchronisation cloud, sauvegardes) et une clé privée qui en sort n'est plus
/// révocable. [ImportedEntry.passkeyPrivateKeyPem] est donc ignorée par cet
/// exporteur, quelle que soit la valeur qu'on lui donne : la contrainte est
/// portée par `core` pour qu'aucun appelant n'ait à s'en souvenir (l'app
/// filtre en plus, par défense en profondeur, mais elle n'est pas le seul
/// consommateur de cette API). Un marqueur `passkey: withheld` signale la
/// retenue pour tenir l'invariant « rien ne disparaît en silence » ; cette clé
/// n'est pas reconnue par [extractPasskeyFromNotes], elle reste donc du texte
/// libre à l'import et ne redevient jamais du matériel de clé.
String exportPasswordCsv(Iterable<ImportedEntry> entries) {
  final out = StringBuffer();
  out.writeln(_exportCsvHeader.map(_csvEscape).join(','));
  for (final entry in entries) {
    final note = StringBuffer(entry.notes);
    void addLine(String line) {
      if (note.isNotEmpty) note.write('\n');
      note.write(line);
    }

    if (entry.otpAuth.isNotEmpty) {
      addLine('otpauth: ${entry.otpAuth}');
    }
    if (entry.apiKey.isNotEmpty) {
      addLine('apiKey: ${entry.apiKey}');
    }
    // Attributs passkey (convention KeePassXC) : une ligne par attribut.
    // Ce sont tous des identifiants publics — domaine, utilisateur,
    // identifiant de credential, handle — sauf la clé privée, voir plus bas.
    if (entry.passkeyRelyingParty.isNotEmpty) {
      addLine('passkeyRelyingParty: ${entry.passkeyRelyingParty}');
    }
    if (entry.passkeyUsername.isNotEmpty) {
      addLine('passkeyUsername: ${entry.passkeyUsername}');
    }
    if (entry.passkeyCredentialId.isNotEmpty) {
      addLine('passkeyCredentialId: ${entry.passkeyCredentialId}');
    }
    if (entry.passkeyUserHandle.isNotEmpty) {
      addLine('passkeyUserHandle: ${entry.passkeyUserHandle}');
    }
    if (entry.passkeyPrivateKeyPem.isNotEmpty) {
      addLine('passkey: withheld (private keys are never exported in clear)');
    }
    if (entry.customFields.isNotEmpty) {
      for (final field in entry.customFields.entries) {
        addLine('${field.key}: ${field.value}');
      }
    }
    // Type non web : reporté dans la note (pas de colonne dédiée dans le
    // format Chrome), pour que l'aller-retour export → import le conserve.
    if (entry.entryType.isNotEmpty && entry.entryType != EntryType.web.name) {
      addLine('type: ${entry.entryType}');
    }
    out.writeln(
      <String>[
        entry.title,
        entry.url,
        entry.username,
        entry.password,
        note.toString(),
      ].map(_csvEscape).join(','),
    );
  }
  return out.toString();
}

/// Échappe une valeur CSV : neutralise l'injection de formules tableur
/// (DDE / CSV injection) en préfixant d'une apostrophe les cellules qui
/// commencent par '=', '+', '-', '@', '\t' ou '\r'.
/// Double ensuite les guillemets et encadre le champ si nécessaire (RFC 4180).
String _csvEscape(String value) {
  var escaped = value;
  if (escaped.isNotEmpty &&
      (escaped.startsWith('=') ||
          escaped.startsWith('+') ||
          escaped.startsWith('-') ||
          escaped.startsWith('@') ||
          escaped.startsWith('\t') ||
          escaped.startsWith('\r'))) {
    escaped = "'$escaped";
  }
  if (escaped.contains('"') ||
      escaped.contains(',') ||
      escaped.contains('\n') ||
      escaped.contains('\r')) {
    return '"${escaped.replaceAll('"', '""')}"';
  }
  return escaped;
}
