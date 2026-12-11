import 'dart:convert';
import 'dart:typed_data';

import 'package:kdbx/kdbx.dart';

import 'group.dart';

/// Type d'entrée (serveur, carte, identité, …).
///
/// Source de vérité partagée entre le cœur et l'app. Stocké dans le coffre
/// comme une chaîne (champ KDBX `EntryType`) : les valeurs stockées sont les
/// [name] de cet enum. [EntryType.parse] mappe une chaîne stockée vers l'enum
/// avec un repli sûr ([EntryType.other]) pour une valeur inconnue — renommer
/// une valeur ne casse donc pas les entrées existantes (elles basculent sur le
/// repli), au lieu de planter silencieusement.
enum EntryType {
  web,
  card,
  identity,
  bankAccount,
  server,
  database,

  /// Clé API / jeton d'accès (secret autonome, souvent sans mot de passe).
  /// Type de plein droit comme [web] ou [server] : une clé API n'est pas un
  /// « champ personnalisé », elle a sa propre catégorie, son icône et son
  /// formulaire (voir `Entry.apiKey`).
  apiKey,

  /// Clé GnuPG : clé publique, clé privée et phrase secrète (voir
  /// `Entry.gnupgPublicKey`…). Matériel stocké et synchronisé ; l'app ne
  /// l'utilise pas (signer/vérifier/chiffrer : c'est gpg qui le fait).
  ///
  /// Jamais exporté en CSV (décision 2026-12-09, voir le plan
  /// `plan/2026-12-09_gnupg.md`) : la sortie supported est le fichier .asc.
  gnupg,
  other;

  /// Mappe une valeur stockée vers l'enum.
  ///
  /// `null`/vide → [web] (type par défaut d'une nouvelle entrée) ; inconnue →
  /// [other].
  static EntryType parse(String? value) {
    final t = tryParse(value);
    if (t != null) return t;
    return (value == null || value.isEmpty) ? web : other;
  }

  /// Mappe une valeur stockée vers l'enum, ou `null` si elle est vide ou
  /// inconnue (permet un repli sur la détection par champs côté app).
  static EntryType? tryParse(String? value) {
    if (value == null || value.isEmpty) return null;
    for (final t in values) {
      if (t.name == value) return t;
    }
    return null;
  }

  /// Valeur à stocker dans le coffre (le [name] de l'enum).
  String toStorage() => name;
}

/// Entrée typée d'un coffre.
///
/// Wrapper léger autour de [KdbxEntry] qui expose les champs standard du
/// format KDBX4 (titre, URL, utilisateur, mot de passe, notes, tags, OTP,
/// carte bancaire, identité), les champs personnalisés et le flag favori.
///
/// Le mot de passe est stocké en [ProtectedValue] (chiffrement au repos du
/// format KDBX4) ; les autres champs en [PlainValue]. Les setters sont
/// idempotents : reposer la même valeur ne marque pas l'entrée comme modifiée.
///
/// ## Convention « vide == absent »
///
/// Une seule règle pour tous les champs, quel que soit leur type Dart :
///
/// - écrire la valeur vide (`''` pour les champs texte non nullables, `null`
///   pour [password] et [otpAuth]) **supprime** le champ s'il existe et ne fait
///   rien s'il est déjà absent — un champ vide n'est jamais écrit dans le
///   fichier ;
/// - lire un champ absent renvoie sa valeur d'absence : `''` pour les getters
///   non nullables, `null` pour [password] et [otpAuth] ;
/// - `null` et `''` sont donc synonymes à l'écriture : `entry.title = ''` ne
///   crée pas un champ `Title` vide, elle l'enlève.
///
/// Un champ écrit **vide par un autre logiciel** se lit `''` (nos setters ne le
/// suppriment pas tant qu'on n'y touche pas) : [password] peut donc renvoyer
/// `''` sur un fichier tiers, jamais sur un champ posé par MagicPassword.
///
/// ## Wrapper jetable
///
/// Comme [Group] : chaque accès à une liste (`Group.entries`,
/// `UnlockedVault.entries`…) alloue de nouveaux [Entry]. [==] et [hashCode]
/// passent par l'objet [KdbxEntry] sous-jacent (donc par son uuid) — les
/// comparaisons et les `Set`/`Map` fonctionnent, l'identité Dart (`identical`)
/// n'est pas stable.
class Entry {
  Entry(this._entry);

  final KdbxEntry _entry;

  /// Mémo du texte de recherche de l'entrée (voir [searchText]).
  ///
  /// Porté par l'objet KDBX sous-jacent et non par le wrapper : les [Entry]
  /// sont jetables (chaque accès à une liste en alloue de nouveaux), l'objet
  /// réel vit aussi longtemps que le coffre. Invalidé par [_setString], seul
  /// chemin d'écriture d'un champ texte.
  static final Expando<String> _searchText = Expando<String>('mp-search');

  /// Accès sous-jacent (échapement vers l'API brute du package kdbx).
  KdbxEntry get kdbxEntry => _entry;

  /// Groupe parent, null si l'entrée a été retirée du coffre.
  Group? get group {
    final p = _entry.parent;
    return p == null ? null : Group(p);
  }

  // -----------------------------------------------------------------
  // Champs standard
  // -----------------------------------------------------------------

  String get title => _string(KdbxKeyCommon.TITLE) ?? '';
  set title(String value) => _setString(KdbxKeyCommon.TITLE, value);

  String get url => _string(KdbxKeyCommon.URL) ?? '';
  set url(String value) => _setString(KdbxKeyCommon.URL, value);

  String get username => _string(KdbxKeyCommon.USER_NAME) ?? '';
  set username(String value) => _setString(KdbxKeyCommon.USER_NAME, value);

  /// Mot de passe : `null` s'il n'existe pas ; stocké en [ProtectedValue].
  ///
  /// Poser `null` **ou** `''` supprime le champ (voir la convention
  /// « vide == absent ») : un mot de passe vide n'a pas de sens ici.
  String? get password => _string(KdbxKeyCommon.PASSWORD);
  set password(String? value) =>
      _setString(KdbxKeyCommon.PASSWORD, value, protect: true);

  /// Clé API (secret, stocké en [ProtectedValue] comme le mot de passe).
  ///
  /// `''` si absent. Poser `''` supprime le champ (convention « vide ==
  /// absent »). Sert aux entrées dont le secret d'accès est une clé API
  /// plutôt qu'un mot de passe (API, tokens, …).
  String get apiKey => _string(_apiKeyKey) ?? '';
  set apiKey(String value) => _setString(_apiKeyKey, value, protect: true);

  String get notes => _string(_notesKey) ?? '';
  set notes(String value) => _setString(_notesKey, value);

  String get tags => _string(_tagsKey) ?? '';
  set tags(String value) => _setString(_tagsKey, value);

  /// Chaîne d'authentification TOTP, au format `otpauth://...` (si présente).
  ///
  /// Stockée en [ProtectedValue] comme le mot de passe : la graine TOTP est un
  /// secret (elle produit les codes du second facteur).
  String? get otpAuth => _string(KdbxKeyCommon.OTP);
  set otpAuth(String? value) =>
      _setString(KdbxKeyCommon.OTP, value, protect: true);

  /// Catégorie d'entrée MagicPassword : `web`, `card`, `identity`,
  /// `bankAccount`, `server`, `database`, `apiKey`, `other`.
  ///
  /// Persistance de la catégorie choisie dans le formulaire (indispensable
  /// pour les types sans champ distinctif, ex. serveur / base de données).
  /// `''` si absent (entrée créée avant ce champ) : [resolvedType] re-détecte
  /// alors le type à partir des champs remplis.
  String get entryType => _string(_entryTypeKey) ?? '';
  set entryType(String value) => _setString(_entryTypeKey, value);

  /// Type effectif de l'entrée : la valeur persistée de [entryType] lorsqu'elle
  /// est connue, sinon une détection à partir des champs remplis (carte,
  /// identité, web, clé API), avec repli sur [EntryType.other].
  ///
  /// Le type persisté est prioritaire : c'est le seul moyen de distinguer les
  /// types sans champ distinctif (serveur, base de données, compte bancaire).
  /// La détection ne sert donc qu'aux entrées écrites avant l'introduction du
  /// champ `EntryType` (ou dont la valeur est inconnue).
  EntryType get resolvedType {
    final stored = EntryType.tryParse(entryType);
    if (stored != null) return stored;
    if (cardNumber.isNotEmpty || cardName.isNotEmpty) return EntryType.card;
    if (fullName.isNotEmpty || email.isNotEmpty) return EntryType.identity;
    if (url.isNotEmpty) return EntryType.web;
    // Dernier repli avant [EntryType.other] : une entrée qui ne porte qu'une
    // clé API est une clé API. (Placé après `url` pour ne pas reclasser les
    // entrées web qui ont une clé API dans la note.)
    if (apiKey.isNotEmpty) return EntryType.apiKey;
    return EntryType.other;
  }

  // --- Carte bancaire ---
  String get cardName => _string(_cardNameKey) ?? '';
  set cardName(String value) => _setString(_cardNameKey, value);

  String get cardNumber => _string(_cardNumberKey) ?? '';
  set cardNumber(String value) => _setString(_cardNumberKey, value);

  String get cardExpirationDate => _string(_cardExpirationDateKey) ?? '';
  set cardExpirationDate(String value) =>
      _setString(_cardExpirationDateKey, value);

  String get cardCVV => _string(_cardCVVKey) ?? '';
  set cardCVV(String value) => _setString(_cardCVVKey, value);

  String get cardBank => _string(_cardBankKey) ?? '';
  set cardBank(String value) => _setString(_cardBankKey, value);

  String get cardType => _string(_cardTypeKey) ?? '';
  set cardType(String value) => _setString(_cardTypeKey, value);

  String get cardCompany => _string(_cardCompanyKey) ?? '';
  set cardCompany(String value) => _setString(_cardCompanyKey, value);

  // --- Identité ---
  String get fullName => _string(_fullNameKey) ?? '';
  set fullName(String value) => _setString(_fullNameKey, value);

  String get firstName => _string(_firstNameKey) ?? '';
  set firstName(String value) => _setString(_firstNameKey, value);

  String get lastName => _string(_lastNameKey) ?? '';
  set lastName(String value) => _setString(_lastNameKey, value);

  String get jobTitle => _string(_jobTitleKey) ?? '';
  set jobTitle(String value) => _setString(_jobTitleKey, value);

  String get job => _string(_jobKey) ?? '';
  set job(String value) => _setString(_jobKey, value);

  String get organization => _string(_organizationKey) ?? '';
  set organization(String value) => _setString(_organizationKey, value);

  String get email => _string(_emailKey) ?? '';
  set email(String value) => _setString(_emailKey, value);

  String get cellPhone => _string(_cellPhoneKey) ?? '';
  set cellPhone(String value) => _setString(_cellPhoneKey, value);

  String get street => _string(_streetKey) ?? '';
  set street(String value) => _setString(_streetKey, value);

  String get city => _string(_cityKey) ?? '';
  set city(String value) => _setString(_cityKey, value);

  String get state => _string(_stateKey) ?? '';
  set state(String value) => _setString(_stateKey, value);

  String get zipCode => _string(_zipCodeKey) ?? '';
  set zipCode(String value) => _setString(_zipCodeKey, value);

  String get country => _string(_countryKey) ?? '';
  set country(String value) => _setString(_countryKey, value);

  /// Numéro de passeport.
  String get passportNumber => _string(_passportNumberKey) ?? '';
  set passportNumber(String value) =>
      _setString(_passportNumberKey, value);

  /// Numéro de pièce d'identité nationale (CNI, carte d'identité, …).
  String get nationalIdNumber => _string(_nationalIdNumberKey) ?? '';
  set nationalIdNumber(String value) =>
      _setString(_nationalIdNumberKey, value);

  // --- GnuPG ---

  /// Empreinte de la clé (hexadécimal), en clair : sert à l'affichage et à la
  /// recherche, ce n'est pas un secret.
  String get gnupgFingerprint => _string(_gnupgFingerprintKey) ?? '';
  set gnupgFingerprint(String value) =>
      _setString(_gnupgFingerprintKey, value);

  /// Clé publique au format ASCII-armored (`-----BEGIN PGP PUBLIC KEY
  /// BLOCK-----`), en clair : une clé publique n'est pas un secret.
  String get gnupgPublicKey => _string(_gnupgPublicKeyKey) ?? '';
  set gnupgPublicKey(String value) => _setString(_gnupgPublicKeyKey, value);

  /// Phrase secrète de la clé privée, stockée protégée comme un mot de passe.
  String get gnupgPassphrase => _string(_gnupgPassphraseKey) ?? '';
  set gnupgPassphrase(String value) =>
      _setString(_gnupgPassphraseKey, value, protect: true);

  /// Clé privée au format ASCII-armored
  /// (`-----BEGIN PGP PRIVATE KEY BLOCK-----`), stockée protégée. Volontairement
  /// **exclue** de [searchText] (comme [passkeyPrivateKeyPem]) : son contenu ne
  /// doit jamais nourrir l'index de recherche.
  String get gnupgPrivateKey => _string(_gnupgPrivateKeyKey) ?? '';
  set gnupgPrivateKey(String value) =>
      _setString(_gnupgPrivateKeyKey, value, protect: true);

  /// `true` si l'entrée porte du matériel GnuPG (au moins un champ rempli).
  /// Sert notamment à exclure ces entrées de l'export CSV en clair.
  bool get hasGnupg =>
      gnupgFingerprint.isNotEmpty ||
      gnupgPublicKey.isNotEmpty ||
      gnupgPassphrase.isNotEmpty ||
      gnupgPrivateKey.isNotEmpty;

  // -----------------------------------------------------------------
  // Passkey (attributs KPEX_PASSKEY_*, convention KeePassXC)
  // -----------------------------------------------------------------

  /// `true` si l'entrée porte un passkey complet : identifiant de credential
  /// **et** clé privée. C'est le critère du badge dans la liste ; un passkey
  /// partiel reste affiché dans le détail (voir [hasAnyPasskey]) et conservé.
  bool get hasPasskey =>
      passkeyCredentialId.isNotEmpty && passkeyPrivateKeyPem.isNotEmpty;

  /// `true` si l'entrée porte AU MOINS un attribut de passkey (relying party,
  /// utilisateur, credential ID, user handle ou clé privée). Critère d'affichage
  /// de la section du détail et d'ouverture du formulaire d'édition : un
  /// passkey partiel doit rester visible et corrigeable, pas invisible.
  bool get hasAnyPasskey =>
      passkeyRelyingParty.isNotEmpty ||
      passkeyUsername.isNotEmpty ||
      passkeyCredentialId.isNotEmpty ||
      passkeyUserHandle.isNotEmpty ||
      passkeyPrivateKeyPem.isNotEmpty;

  /// Identifiant du site (relying party), ex. `example.com`.
  String get passkeyRelyingParty => _string(_passkeyRelyingPartyKey) ?? '';
  set passkeyRelyingParty(String value) =>
      _setString(_passkeyRelyingPartyKey, value);

  /// Identifiant de l'utilisateur pour le passkey (souvent un e-mail).
  String get passkeyUsername => _string(_passkeyUsernameKey) ?? '';
  set passkeyUsername(String value) =>
      _setString(_passkeyUsernameKey, value);

  /// Identifiant de credential (base64), stocké protégé comme chez
  /// KeePassXC.
  String get passkeyCredentialId => _string(_passkeyCredentialIdKey) ?? '';
  set passkeyCredentialId(String value) =>
      _setString(_passkeyCredentialIdKey, value, protect: true);

  /// Clé privée du passkey au format PEM, stockée protégée.
  String get passkeyPrivateKeyPem => _string(_passkeyPrivateKeyPemKey) ?? '';
  set passkeyPrivateKeyPem(String value) =>
      _setString(_passkeyPrivateKeyPemKey, value, protect: true);

  /// User handle (base64), stocké protégé.
  String get passkeyUserHandle => _string(_passkeyUserHandleKey) ?? '';
  set passkeyUserHandle(String value) =>
      _setString(_passkeyUserHandleKey, value, protect: true);

  // -----------------------------------------------------------------
  // Pièces jointes (binaires KDBX)
  // -----------------------------------------------------------------

  /// Pièces jointes de l'entrée (fichiers KDBX `Binary`), triées par nom.
  ///
  /// Les binaires importés de KeePassXC vivaient dans le fichier sans être
  /// exposés par le wrapper [Entry] : ils restaient pourtant **préservés**
  /// (le fichier les sérialise tels quels). Cette API les rend lisibles et
  /// modifiables ; leur contenu ne nourrit jamais [searchText].
  List<EntryAttachment> get attachments {
    final result = <EntryAttachment>[];
    for (final entry in _entry.binaryEntries) {
      result.add(
        EntryAttachment(name: entry.key.key, bytes: entry.value.value),
      );
    }
    result.sort((a, b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  /// `true` si l'entrée porte au moins une pièce jointe.
  bool get hasAttachments => _entry.binaryEntries.isNotEmpty;

  /// Ajoute ou remplace la pièce jointe [name] (octets [bytes]).
  ///
  /// Remplacement par **nom** : une pièce du même nom est remplacée (les
  /// doublons sont conservés par les imports KeePassXC — `fichier (2).ext`
  /// — mais l'API d'édition vise la pièce nommée). Les octets sont stockés
  /// tels quels — chiffrés au repos par l'enveloppe du coffre.
  void setAttachment(String name, Uint8List bytes) {
    final clean = name.trim().isEmpty ? 'pièce-jointe' : name.trim();
    // Déjà présente sous ce nom ? On remplace (même octets = no-op).
    for (final entry in _entry.binaryEntries.toList()) {
      if (entry.key.key != clean) continue;
      final current = entry.value.value;
      if (_bytesEqual(current, bytes)) return;
      removeAttachment(clean);
      break;
    }
    _entry.createBinary(isProtected: false, name: clean, bytes: bytes);
  }

  /// Supprime la pièce jointe [name] (no-op si absente).
  void removeAttachment(String name) {
    for (final entry in _entry.binaryEntries.toList()) {
      if (entry.key.key == name) {
        _entry.removeBinary(entry.key);
      }
    }
  }

  static bool _bytesEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // -----------------------------------------------------------------
  // Champs personnalisés + favori
  // -----------------------------------------------------------------

  /// Tous les champs personnalisés (sauf les champs standard et le flag
  /// favori). Valeurs en clair.
  Map<String, String> get customFields {
    final result = <String, String>{};
    for (final entry in _entry.stringEntries) {
      final key = entry.key;
      if (_standardKeys.contains(key)) continue;
      if (key == _favoriteKey) continue;
      final text = entry.value?.getText();
      if (text != null) result[key.key] = text;
    }
    return result;
  }

  /// Définit un champ personnalisé.
  ///
  /// [value] `null` **ou vide** supprime le champ (convention
  /// « vide == absent »). Le champ est écrit en [PlainValue] : voir
  /// `README.fr.md`, « Limites connues ».
  void setCustomField(String name, String? value) =>
      _setString(KdbxKey(name), value);

  /// Supprime un champ personnalisé.
  void removeCustomField(String name) => setCustomField(name, null);

  /// Flag favori. Stocké en champ personnalisé `Favorite` (= `true`).
  ///
  /// Clé et valeur viennent de [_favoriteKey] / [_favoriteValue] : pas de
  /// chaîne en dur ici, un renommage ne peut pas désynchroniser le getter et
  /// le setter.
  bool get isFavorite => _string(_favoriteKey) == _favoriteValue;
  set isFavorite(bool value) =>
      setCustomField(_favoriteKey.key, value ? _favoriteValue : null);

  // -----------------------------------------------------------------
  // Recherche
  // -----------------------------------------------------------------

  /// Texte indexable de l'entrée : tous les champs où l'on cherche (titre,
  /// URL, identifiant, notes, tags, attributs passkey, champs personnalisés),
  /// concaténés en minuscules.
  ///
  /// Mémoïsé (voir [_searchText]) : la recherche appelait auparavant dix
  /// `toLowerCase()` par entrée **et par frappe**, alors que les champs ne
  /// changent qu'à l'édition. Coût d'une frappe : plus aucune allocation de
  /// chaîne tant que le coffre n'est pas modifié.
  String get searchText =>
      _searchText[_entry] ??= [
        title,
        url,
        username,
        notes,
        tags,
        passkeyRelyingParty,
        passkeyUsername,
        passkeyCredentialId,
        passkeyUserHandle,
        // Empreinte GnuPG seulement : jamais la clé privée ni la phrase
        // secrète (voir les getters gnupg).
        gnupgFingerprint,
        ...customFields.values,
      ].join('\n').toLowerCase();

  // -----------------------------------------------------------------
  // Accès générique (table [EntryField])
  // -----------------------------------------------------------------

  /// Lit le champ texte [field] (`''` s'il est absent).
  ///
  /// Passe par la même convention « vide == absent » que les getters typés
  /// (`title`, `cardNumber`…) : c'est ce qui permet à l'app d'énumérer les
  /// champs ([EntryField.values]) sans en recopier la liste.
  String readField(EntryField field) => _string(field.key) ?? '';

  /// Écrit le champ texte [field] (valeur vide = suppression du champ).
  void writeField(EntryField field, String value) =>
      _setString(field.key, value, protect: field.protected);

  // -----------------------------------------------------------------
  // Helpers internes
  // -----------------------------------------------------------------

  String? _string(KdbxKey key) => _entry.getString(key)?.getText();

  /// Pose [value] sur [key], en [ProtectedValue] si [protect], sans écrire
  /// quoi que ce soit quand la valeur ne change pas.
  ///
  /// Implémentation de la convention « vide == absent » : `null` et `''`
  /// valent absence, et suppriment donc le champ. Passer par ce helper pour
  /// tout champ texte garantit une sémantique unique — l'ancien code avait
  /// deux règles (les champs nullables supprimaient sur `null`, les autres
  /// créaient un champ vide sur `''`).
  void _setString(KdbxKey key, String? value, {bool protect = false}) {
    final target = (value == null || value.isEmpty) ? null : value;
    final current = _string(key);
    if (current == target) return;
    if (target == null && (current == null || current.isEmpty)) return;
    _entry.setString(
      key,
      target == null
          ? null
          : protect
          ? ProtectedValue.fromString(target)
          : PlainValue(target),
    );
    // Le texte de recherche contient ce champ : le mémo est périmé.
    _searchText[_entry] = null;
  }

  @override
  bool operator ==(Object other) =>
      other is Entry && other.kdbxEntry == kdbxEntry;

  @override
  int get hashCode => kdbxEntry.hashCode;

  @override
  String toString() =>
      'Entry{title=$title, url=$url, group=${group?.name}}';
}

/// Pièce jointe d'une entrée : nom de fichier + octets.
///
/// Value object jetable (comme [Entry]) : [bytes] est la copie interne du
/// binaire KDBX — ne pas le modifier sur place. Le décodage d'essai de
/// [isText] est mémoïsé par instance (un seul passage, au plus 1 Mo
/// décodés en UI) : c'est ce qui rend la classe non `const`.
class EntryAttachment {
  EntryAttachment({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;

  /// Résultat mémoïsé de [isText] : [decodedText] porte le texte décodé
  /// quand la pièce jointe est du texte lisible ; [_textChecked] distingue
  /// « calculé, pas du texte » de « non calculé ».
  String? _decodedText;
  bool _textChecked = false;

  /// Taille lisible (o, Ko, Mo…).
  String get humanSize {
    const units = <String>['o', 'Ko', 'Mo', 'Go'];
    var size = bytes.length.toDouble();
    var unit = 0;
    while (size >= 1024 && unit < units.length - 1) {
      size /= 1024;
      unit++;
    }
    final value = size >= 10 || unit == 0
        ? size.toStringAsFixed(0)
        : size.toStringAsFixed(1);
    return '$value ${units[unit]}';
  }

  /// `true` si les octets ressemblent à une image **décodable par Flutter**
  /// (JPEG, PNG, WebP, GIF) — détection par « magic bytes » en tête de
  /// fichier, pas par extension : les pièces jointes KDBX portent parfois
  /// des noms sans extension ou trompeurs.
  ///
  /// L'app s'en sert pour afficher une miniature et ouvrir un visionneur
  /// plein écran ; un format exotique (BMP, TIFF…) ou une image corrompue
  /// renvoie `false` et reste une pièce jointe classique.
  bool get isImage {
    final b = bytes;
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
      return true; // JPEG
    }
    if (b.length >= 8 &&
        b[0] == 0x89 &&
        b[1] == 0x50 &&
        b[2] == 0x4E &&
        b[3] == 0x47 &&
        b[4] == 0x0D &&
        b[5] == 0x0A &&
        b[6] == 0x1A &&
        b[7] == 0x0A) {
      return true; // PNG
    }
    if (b.length >= 12 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      return true; // WebP (« RIFF…WEBP »)
    }
    if (b.length >= 6 &&
        b[0] == 0x47 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x38 &&
        (b[4] == 0x37 || b[4] == 0x39) &&
        b[5] == 0x61) {
      return true; // GIF87a / GIF89a
    }
    return false;
  }

  /// `true` si les octets ressemblent à du texte lisible en UTF-8 : décodage
  /// strict sans erreur et proportion de caractères de contrôle (hors
  /// tabulation et retours à la ligne) inférieure à 1 %.
  ///
  /// Heuristique de prévisualisation, pas une garantie d'encodage : un texte
  /// Latin-1 invalide en UTF-8 ou un UTF-16 (plein de zéros) renvoie `false`
  /// — conservateur, la pièce jointe reste accessible via « enregistrer sur
  /// disque ». Le décodage d'essai est **mémoïsé** par instance : les
  /// rebuilds successifs d'une liste de pièces jointes ne re-décodent pas
  /// (un texte de plusieurs Mo ramerait l'UI) ; l'écran de détail borne
  /// par ailleurs la taille prévisualisée.
  bool get isText {
    if (!_textChecked) {
      _textChecked = true;
      final b = bytes;
      if (b.isEmpty) return false;
      try {
        final s = utf8.decode(b);
        var control = 0;
        for (final unit in s.codeUnits) {
          if (unit == 0x09 || unit == 0x0A || unit == 0x0D) continue;
          if (unit < 0x20 || unit == 0x7F) control++;
        }
        if (control * 100 < s.length) _decodedText = s;
      } on FormatException {
        // Pas de l'UTF-8 : pièce jointe classique.
      }
    }
    return _decodedText != null;
  }

  /// Texte décodé (mémoïsé par [isText]) : `null` si la pièce jointe n'est
  /// pas du texte UTF-8 lisible. Le visionneur plein écran l'utilise pour ne
  /// pas re-décoder à chaque rebuild.
  String? get decodedText => _decodedText;

  @override
  String toString() => 'EntryAttachment{$name, $humanSize}';
}

// -------------------------------------------------------------------
// Table des champs texte
// -------------------------------------------------------------------

/// Champs texte d'une entrée, dans l'ordre des formulaires.
///
/// Table **unique** de la correspondance champ ↔ clé KDBX : [Entry] aliase
/// chaque champ sur sa clé (getters typés documentés), l'app énumère
/// [values] pour construire un brouillon d'édition ([Entry.readField] /
/// [Entry.writeField]) au lieu de recopier la liste des champs dans
/// `fromEntry`, `applyTo` et les écrans. **Ajouter un champ d'entrée** =
/// une valeur ici + son getter/setter typé sur [Entry] ; le brouillon, la
/// copie et les écrans le prennent en compte sans autre modification.
///
/// [isFavorite] et les champs personnalisés n'en font pas partie (ce ne sont
/// pas des champs texte standard) : ils ont leur propre API.
enum EntryField {
  title,
  url,
  username,
  password,
  apiKey,
  notes,
  tags,
  otpAuth,
  entryType,
  cardName,
  cardNumber,
  cardExpirationDate,
  cardCVV,
  cardBank,
  cardType,
  cardCompany,
  fullName,
  firstName,
  lastName,
  jobTitle,
  job,
  organization,
  email,
  cellPhone,
  street,
  city,
  state,
  zipCode,
  country,
  passportNumber,
  nationalIdNumber,
  gnupgFingerprint,
  gnupgPublicKey,
  gnupgPassphrase,
  gnupgPrivateKey,
  passkeyRelyingParty,
  passkeyUsername,
  passkeyCredentialId,
  passkeyUserHandle,
  passkeyPrivateKeyPem;

  /// Clé KDBX du champ (voir le bloc « Clés des champs » plus bas).
  KdbxKey get key => switch (this) {
    EntryField.title => KdbxKeyCommon.TITLE,
    EntryField.url => KdbxKeyCommon.URL,
    EntryField.username => KdbxKeyCommon.USER_NAME,
    EntryField.password => KdbxKeyCommon.PASSWORD,
    EntryField.apiKey => _apiKeyKey,
    EntryField.notes => _notesKey,
    EntryField.tags => _tagsKey,
    EntryField.otpAuth => KdbxKeyCommon.OTP,
    EntryField.entryType => _entryTypeKey,
    EntryField.cardName => _cardNameKey,
    EntryField.cardNumber => _cardNumberKey,
    EntryField.cardExpirationDate => _cardExpirationDateKey,
    EntryField.cardCVV => _cardCVVKey,
    EntryField.cardBank => _cardBankKey,
    EntryField.cardType => _cardTypeKey,
    EntryField.cardCompany => _cardCompanyKey,
    EntryField.fullName => _fullNameKey,
    EntryField.firstName => _firstNameKey,
    EntryField.lastName => _lastNameKey,
    EntryField.jobTitle => _jobTitleKey,
    EntryField.job => _jobKey,
    EntryField.organization => _organizationKey,
    EntryField.email => _emailKey,
    EntryField.cellPhone => _cellPhoneKey,
    EntryField.street => _streetKey,
    EntryField.city => _cityKey,
    EntryField.state => _stateKey,
    EntryField.zipCode => _zipCodeKey,
    EntryField.country => _countryKey,
    EntryField.passportNumber => _passportNumberKey,
    EntryField.nationalIdNumber => _nationalIdNumberKey,
    EntryField.gnupgFingerprint => _gnupgFingerprintKey,
    EntryField.gnupgPublicKey => _gnupgPublicKeyKey,
    EntryField.gnupgPassphrase => _gnupgPassphraseKey,
    EntryField.gnupgPrivateKey => _gnupgPrivateKeyKey,
    EntryField.passkeyRelyingParty => _passkeyRelyingPartyKey,
    EntryField.passkeyUsername => _passkeyUsernameKey,
    EntryField.passkeyCredentialId => _passkeyCredentialIdKey,
    EntryField.passkeyUserHandle => _passkeyUserHandleKey,
    EntryField.passkeyPrivateKeyPem => _passkeyPrivateKeyPemKey,
  };

  /// `true` pour les champs stockés en [ProtectedValue] (chiffrés au repos
  /// dans le KDBX4), comme le mot de passe et les attributs de passkey.
  bool get protected => switch (this) {
    EntryField.password ||
    EntryField.apiKey ||
    // La graine TOTP produit les codes du second facteur : c'est un secret,
    // au même titre que le mot de passe (KeePassXC protège aussi son `otp`).
    EntryField.otpAuth ||
    EntryField.gnupgPassphrase ||
    EntryField.gnupgPrivateKey ||
    EntryField.passkeyCredentialId ||
    EntryField.passkeyUserHandle ||
    EntryField.passkeyPrivateKeyPem => true,
    _ => false,
  };
}

// -------------------------------------------------------------------
// Clés des champs (comparaison insensible à la casse via [KdbxKey]).
//
// ## Provenance — ce qui est standard et ce qui ne l'est pas
//
// **Standard KDBX4 / KeePass** (tout lecteur KDBX4 les comprend) :
// `Title`, `UserName`, `Password`, `URL`, `Notes` — les cinq champs de base du
// format, dont quatre viennent de [KdbxKeyCommon] du package kdbx.
//
// **Convention MagicPassword, NON vérifiée contre une implémentation de
// référence** : les blocs carte bancaire (`CardName`, `CardNumber`,
// `ExpirationDate`, `CardCVV`, `CardBank`, `CardType`, `CardCompany`),
// identité (`FullName` … `Country`), `Tags`, `Favorite` et `ApiKey`.
//
// **Convention KeePassXC** : les attributs passkey `KPEX_PASSKEY_*` — lu et
// écrit par KeePassXC, Strongbox, KeePassium et KeePassDX (testé dans
// `core/kdbx/test/kpex_custom_strings_test.dart`).
//
// Le format KDBX4 ne normalise que les cinq champs de base : tout le reste est
// un champ personnalisé libre (`String` de l'entrée). Ces noms sont donc lus
// comme du texte brut par KeePassXC/KeeWeb — le contenu est visible et
// interopérable, mais **rien ne garantit qu'un autre gestionnaire range les
// mêmes données sous les mêmes clés**, ni qu'il les présente comme une carte ou
// une identité. Plusieurs recherches (nov. 2026) n'ont pas permis d'établir un
// template de référence faisant autorité pour ces deux blocs.
//
// À trancher avant de publier l'app :
//
// 1. Vérifier ces noms contre KeePass 2.x (templates d'entrée), KeePassXC et
//    KeeWeb/kdbxweb, et contre les formats d'import visés (1Password, Dashlane,
//    Bitwarden, Chrome) — l'import/export CSV+KDBX est prévu au plan.
// 2. Corriger si besoin **avant** que des coffres utilisateurs existent :
//    un renommage de clé exige ensuite une migration (les anciens fichiers
//    garderaient les anciennes clés, visibles en champs personnalisés).
// 3. Le champ `otpAuth` suit [KdbxKeyCommon.OTP] (`OTPAuth`) — convention du
//    package kdbx, alors que KeePassXC stocke le TOTP dans `TOTP Seed` +
//    `TOTP Settings`. À aligner en phase 3 (TOTP), même sujet.
//
// Incohérence connue, volontaire pour l'instant : le getter `cardExpirationDate`
// mappe sur la clé `ExpirationDate` (sans préfixe `Card`), contrairement aux
// autres champs du bloc carte. Si le point 1 impose un autre nom, c'est ici
// qu'il change.
//
// Les noms eux-mêmes sont épinglés par un test aller-retour qui relit le KDBX4
// interne via le chemin standard d'un tiers
// (`core/test/interop_test.dart`, « les champs carte/identité survivent… »).
// -------------------------------------------------------------------

final KdbxKey _notesKey = KdbxKey('Notes');
final KdbxKey _tagsKey = KdbxKey('Tags');
final KdbxKey _entryTypeKey = KdbxKey('EntryType');
final KdbxKey _apiKeyKey = KdbxKey('ApiKey');

// Attributs passkey, convention KeePassXC (`KPEX_PASSKEY_*`) : c'est le
// format lu/écrit par KeePassXC, Strongbox, KeePassium et KeePassDX.
// MagicPassword les stocke tels quels pour l'interopérabilité (voir
// `core/kdbx/test/kpex_custom_strings_test.dart`) ; il ne les lit pas encore
// pour créer ou utiliser des passkeys.
final KdbxKey _passkeyRelyingPartyKey = KdbxKey('KPEX_PASSKEY_RELYING_PARTY');
final KdbxKey _passkeyUsernameKey = KdbxKey('KPEX_PASSKEY_USERNAME');
final KdbxKey _passkeyCredentialIdKey = KdbxKey('KPEX_PASSKEY_CREDENTIAL_ID');
final KdbxKey _passkeyPrivateKeyPemKey =
    KdbxKey('KPEX_PASSKEY_PRIVATE_KEY_PEM');
final KdbxKey _passkeyUserHandleKey = KdbxKey('KPEX_PASSKEY_USER_HANDLE');

final KdbxKey _cardNameKey = KdbxKey('CardName');
final KdbxKey _cardNumberKey = KdbxKey('CardNumber');
final KdbxKey _cardExpirationDateKey = KdbxKey('ExpirationDate');
final KdbxKey _cardCVVKey = KdbxKey('CardCVV');
final KdbxKey _cardBankKey = KdbxKey('CardBank');
final KdbxKey _cardTypeKey = KdbxKey('CardType');
final KdbxKey _cardCompanyKey = KdbxKey('CardCompany');

final KdbxKey _fullNameKey = KdbxKey('FullName');
final KdbxKey _firstNameKey = KdbxKey('FirstName');
final KdbxKey _lastNameKey = KdbxKey('LastName');
final KdbxKey _jobTitleKey = KdbxKey('JobTitle');
final KdbxKey _jobKey = KdbxKey('Job');
final KdbxKey _organizationKey = KdbxKey('Organization');
final KdbxKey _emailKey = KdbxKey('Email');
final KdbxKey _cellPhoneKey = KdbxKey('CellPhone');
final KdbxKey _streetKey = KdbxKey('Street');
final KdbxKey _cityKey = KdbxKey('City');
final KdbxKey _stateKey = KdbxKey('State');
final KdbxKey _zipCodeKey = KdbxKey('ZipCode');
final KdbxKey _countryKey = KdbxKey('Country');
final KdbxKey _passportNumberKey = KdbxKey('PassportNumber');
final KdbxKey _nationalIdNumberKey = KdbxKey('NationalIdNumber');

// Bloc GnuPG : convention MagicPassword (comme carte/identité), pas de
// template de référence tiers. La clé privée et la phrase secrète sont
// protégées (ProtectedValue) ; la clé publique et l'empreinte sont en clair.
final KdbxKey _gnupgFingerprintKey = KdbxKey('GnuPGFingerprint');
final KdbxKey _gnupgPublicKeyKey = KdbxKey('GnuPGPublicKey');
final KdbxKey _gnupgPassphraseKey = KdbxKey('GnuGPPassphrase');
final KdbxKey _gnupgPrivateKeyKey = KdbxKey('GnuPGPrivateKey');

final KdbxKey _favoriteKey = KdbxKey('Favorite');

/// Valeur du champ [_favoriteKey] quand l'entrée est favorite. Toute autre
/// valeur (y compris l'absence du champ) vaut « non favorite ».
const String _favoriteValue = 'true';

/// Clés considérées comme « champs standard » : tout le reste d'une entrée
/// (`stringEntries`) est un champ personnalisé. Dérivé de [EntryField] pour
/// qu'un nouveau champ n'ait pas à être ajouté deux fois (oubli silencieux :
/// il aurait été relu comme champ personnalisé).
final Set<KdbxKey> _standardKeys = {
  for (final field in EntryField.values) field.key,
};
