// Fichier GÉNÉRÉ par `flutter gen-l10n` — ne jamais l'éditer à la main.
// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for French (`fr`).
class AppLocalizationsFr extends AppLocalizations {
  AppLocalizationsFr([String locale = 'fr']) : super(locale);

  @override
  String get appName => 'MagicPassword';

  @override
  String get vault => 'Coffre';

  @override
  String get newEntry => 'Nouvelle entrée';

  @override
  String get addFromQr => 'Ajouter depuis un QR code 2FA';

  @override
  String get scanOtpQr => 'Scanner le QR code 2FA';

  @override
  String get otpQrInvalid =>
      'Ce QR code n\'est pas une URI 2FA (otpauth://) valide.';

  @override
  String get searchHint => 'Rechercher…';

  @override
  String filterAllCount(int count) {
    return 'Tous ($count)';
  }

  @override
  String filterFilteredCount(int count) {
    return 'Filtrés ($count)';
  }

  @override
  String get filterFavorites => 'Favoris';

  @override
  String filterReusedCount(int count) {
    return 'Réutilisés ($count)';
  }

  @override
  String reusedGroup(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Mot de passe partagé par $count entrées',
      one: 'Mot de passe partagé par 1 entrée',
    );
    return '$_temp0';
  }

  @override
  String get filterTag => 'Tag';

  @override
  String get filterType => 'Filtrer par type';

  @override
  String get filterTypeAll => 'Tous les types';

  @override
  String get emptyNoResults => 'Aucun résultat';

  @override
  String get emptyNoResultsHint => 'Essayez un autre terme ou filtre.';

  @override
  String get emptyVault => 'Coffre vide';

  @override
  String get emptyVaultHint =>
      'Appuyez sur « Nouvelle entrée » pour commencer.';

  @override
  String get lock => 'Verrouiller';

  @override
  String get unlock => 'Déverrouiller';

  @override
  String get favorite => 'Favori';

  @override
  String get addFavorite => 'Ajouter aux favoris';

  @override
  String get removeFavorite => 'Retirer des favoris';

  @override
  String get noTitle => '(sans titre)';

  @override
  String get required => 'Requis';

  @override
  String get cancel => 'Annuler';

  @override
  String get delete => 'Supprimer';

  @override
  String get duplicate => 'Dupliquer';

  @override
  String get entryDuplicated => 'Entrée dupliquée';

  @override
  String get titleCopySuffix => '(copie)';

  @override
  String entryDeleted(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entrées supprimées',
      one: 'Entrée supprimée',
    );
    return '$_temp0';
  }

  @override
  String get edit => 'Modifier';

  @override
  String get copy => 'Copier';

  @override
  String copied(Object label) {
    return '$label copié';
  }

  @override
  String get openInBrowser => 'Ouvrir dans le navigateur';

  @override
  String get openInBrowserFailed => 'Impossible d\'ouvrir le navigateur.';

  @override
  String get show => 'Afficher';

  @override
  String get hide => 'Masquer';

  @override
  String get about => 'À propos';

  @override
  String get settings => 'Réglages';

  @override
  String get appearance => 'Apparence';

  @override
  String get theme => 'Thème';

  @override
  String get themeSystem => 'Système';

  @override
  String get themeLight => 'Clair';

  @override
  String get themeDark => 'Sombre';

  @override
  String get themeAmoled => 'Sombre AMOLED';

  @override
  String get language => 'Langue';

  @override
  String get languageSystem => 'Système';

  @override
  String get languageFrench => 'Français';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageGerman => 'Deutsch';

  @override
  String get textSize => 'Taille du texte';

  @override
  String get textSizeHint =>
      'Agrandit ou réduit tout le texte de l’app, par-dessus le réglage du système.';

  @override
  String get textSizeDecrease => 'Réduire le texte';

  @override
  String get textSizeIncrease => 'Agrandir le texte';

  @override
  String get security => 'Sécurité';

  @override
  String get biometric => 'Biométrie';

  @override
  String get biometricHint => 'Déverrouiller par empreinte / Face ID';

  @override
  String get biometricUnavailable => 'Non disponible sur cet appareil';

  @override
  String get autoLock => 'Auto-verrouillage';

  @override
  String get never => 'Jamais';

  @override
  String minutes(int m) {
    return '$m min';
  }

  @override
  String get kemHybrid => 'KEM hybride';

  @override
  String get kemValue => 'ML-KEM-768 + X25519';

  @override
  String get atRest => 'Chiffrement au repos';

  @override
  String get atRestValue => 'AES-256-GCM';

  @override
  String get kdf => 'KDF';

  @override
  String get kdfValue => 'Argon2d';

  @override
  String get format => 'Format';

  @override
  String get formatValue => 'KDBX4 (enveloppe MPQ1)';

  @override
  String get data => 'Données';

  @override
  String get importExport => 'Import/Export';

  @override
  String get exportData => 'Exporter vers un navigateur (CSV)';

  @override
  String get exportDataHint =>
      'Format Chrome, importable par Chrome, Edge, Brave, Firefox et Safari.';

  @override
  String get exportTitle => 'Exporter vers un navigateur';

  @override
  String get exportWarning =>
      'Le CSV contient les mots de passe en clair. Importe-le dans le navigateur, puis supprime-le.';

  @override
  String get exportAction => 'Exporter';

  @override
  String exportDone(Object path) {
    return 'CSV écrit dans $path';
  }

  @override
  String get exportCancelled => 'Export annulé';

  @override
  String exportError(Object detail) {
    return 'Export impossible : $detail';
  }

  @override
  String get exportNothing => 'Le coffre est vide : rien à exporter.';

  @override
  String exportSkippedGnupg(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entrées GnuPG ne seront pas exportées',
      one: '1 entrée GnuPG ne sera pas exportée',
    );
    return '$_temp0 (les clés ne quittent jamais le coffre en clair).';
  }

  @override
  String exportWithheldPasskey(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count passkeys ne seront pas exportés',
      one: '1 passkey ne sera pas exporté',
    );
    return '$_temp0 (la clé privée d\'un passkey *est* l\'identifiant de connexion : les entrées sont exportées, sans leur passkey).';
  }

  @override
  String get vaultSize => 'Taille du coffre';

  @override
  String vaultSizeDetail(String used, String remaining, String limit) {
    return '$used utilisés — $remaining restants (limite de synchro : $limit).';
  }

  @override
  String get importData => 'Importer depuis un navigateur';

  @override
  String get importDataHint =>
      'Chrome, Edge, Brave, Firefox, Safari, KeePass (CSV).';

  @override
  String get importTitle => 'Importer des mots de passe';

  @override
  String get importIntro =>
      'Le CSV du navigateur est lu sur l\'appareil, puis fusionné avec le coffre. Rien n\'est envoyé sur le réseau.';

  @override
  String get importHowTo =>
      'Navigateur : Paramètres → Mots de passe → Exporter en CSV. Supprime le fichier ensuite : il est en clair.';

  @override
  String get importChooseFile => 'Choisir un fichier CSV…';

  @override
  String get importChangeFile => 'Changer de fichier';

  @override
  String importFileSummary(Object name, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count lignes',
      one: '1 ligne',
      zero: '0 lignes',
    );
    return '$name · $_temp0';
  }

  @override
  String get importFormatGeneric =>
      'Autre (colonnes url / utilisateur / mot de passe)';

  @override
  String importAdd(int count) {
    return '$count à ajouter';
  }

  @override
  String importDuplicate(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count doublons',
      one: '1 doublon',
      zero: '0 doublons',
    );
    return '$_temp0';
  }

  @override
  String importConflict(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count conflits',
      one: '1 conflit',
      zero: '0 conflits',
    );
    return '$_temp0';
  }

  @override
  String importSkipped(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ignorées',
      one: '1 ignorée',
      zero: '0 ignorées',
    );
    return '$_temp0';
  }

  @override
  String get importSkippedHint =>
      'Lignes vides ou sans aucun contenu exploitable.';

  @override
  String get importConflictHint =>
      'Même compte, autre mot de passe : cochée, la ligne devient une entrée séparée — le coffre n\'écrase rien.';

  @override
  String get importTargetGroup => 'Groupe de destination';

  @override
  String importGroupDefault(Object date) {
    return 'Import navigateur $date';
  }

  @override
  String get importSelectAll => 'Tout sélectionner';

  @override
  String importSelected(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sélectionnées',
      one: '1 sélectionnée',
      zero: '0 sélectionnées',
    );
    return '$_temp0';
  }

  @override
  String importAction(int count) {
    return 'Importer $count';
  }

  @override
  String importDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entrées importées',
      one: '1 entrée importée',
      zero: '0 entrées importées',
    );
    return '$_temp0';
  }

  @override
  String importError(Object detail) {
    return 'Fichier illisible : $detail';
  }

  @override
  String get kdbxImportTitle => 'Importer un fichier KDBX';

  @override
  String get kdbxImportHint =>
      'Lit un export KeePassXC / KeePass (.kdbx) ou un coffre MagicPassword (.kdbx) sur cet appareil, puis le fusionne sans perte dans le coffre : champs typés (carte, identité, GnuPG, passkey), champs personnalisés et favoris sont conservés. Rien ne passe par le réseau.';

  @override
  String get kdbxImportPick => 'Choisir un fichier KDBX…';

  @override
  String get kdbxImportChangeFile => 'Changer de fichier';

  @override
  String get kdbxImportPassword => 'Mot de passe du fichier';

  @override
  String get kdbxImportParse => 'Lire le fichier';

  @override
  String get kdbxImportWrongPassword =>
      'Mot de passe incorrect (ou enveloppe illisible).';

  @override
  String kdbxImportError(String detail) {
    return 'Échec de l\'import : $detail';
  }

  @override
  String kdbxImportSummary(String name, int adds, int dups, int conf) {
    String _temp0 = intl.Intl.pluralLogic(
      adds,
      locale: localeName,
      other: '$adds nouvelles entrées',
      one: '1 nouvelle entrée',
      zero: '0 nouvelle entrée',
    );
    String _temp1 = intl.Intl.pluralLogic(
      dups,
      locale: localeName,
      other: '$dups doublons',
      one: '1 doublon',
      zero: '0 doublon',
    );
    String _temp2 = intl.Intl.pluralLogic(
      conf,
      locale: localeName,
      other: '$conf conflits',
      one: '1 conflit',
      zero: '0 conflit',
    );
    return '$name · $_temp0 · $_temp1 · $_temp2';
  }

  @override
  String get attachmentsSection => 'Pièces jointes';

  @override
  String get attachmentAdd => 'Ajouter un fichier';

  @override
  String attachmentAddError(String detail) {
    return 'Ajout du fichier impossible : $detail';
  }

  @override
  String get attachmentSave => 'Enregistrer sur le disque';

  @override
  String attachmentSaved(String path) {
    return 'Pièce jointe enregistrée : $path';
  }

  @override
  String get attachmentSaveCancelled => 'Enregistrement annulé';

  @override
  String attachmentSaveError(String detail) {
    return 'Enregistrement de la pièce jointe impossible : $detail';
  }

  @override
  String get attachmentRemove => 'Retirer';

  @override
  String get attachmentRemoveTitle => 'Retirer la pièce jointe';

  @override
  String attachmentRemoveConfirm(String name) {
    return 'Retirer « $name » de cette entrée ? Le fichier n\'est supprimé d\'aucun disque — seulement du coffre.';
  }

  @override
  String get attachmentView => 'Afficher l\'image';

  @override
  String get attachmentViewText => 'Afficher le texte';

  @override
  String attachmentTooLarge(String name, String size, String limit) {
    return '« $name » ($size) dépasse la taille maximale par pièce jointe ($limit).';
  }

  @override
  String attachmentVaultLimit(String name, String size, String limit) {
    return 'Ajouter « $name » ($size) ferait dépasser au coffre la limite de synchronisation ($limit). Retirez d\'abord d\'autres pièces jointes.';
  }

  @override
  String kdbxImportVaultLimit(String size, String limit) {
    return 'Import impossible : les pièces jointes du fichier ($size) feraient dépasser au coffre la limite de synchronisation ($limit).';
  }

  @override
  String get exportKdbx => 'Exporter le coffre (sauvegarde chiffrée, .mpvault)';

  @override
  String get exportKdbxHint =>
      'Sauvegarde complète et chiffrée (format MagicPassword, pas un KDBX standard) : se rouvre avec votre mot de passe maître.';

  @override
  String exportKdbxDone(String path) {
    return 'Coffre exporté vers $path';
  }

  @override
  String get author => 'Auteur';

  @override
  String get typeWeb => 'Web';

  @override
  String get typeCard => 'Carte';

  @override
  String get typeIdentity => 'Identité';

  @override
  String get typeBankAccount => 'Compte bancaire';

  @override
  String get typeServer => 'Serveur';

  @override
  String get typeDatabase => 'Base de données';

  @override
  String get typeApiKey => 'Clé API';

  @override
  String get typeGnupg => 'Clé GnuPG';

  @override
  String get typeOther => 'Autre';

  @override
  String get typeField => 'Type';

  @override
  String get shareTitle => 'Partage';

  @override
  String get shareSend => 'Envoyer';

  @override
  String get shareReceive => 'Recevoir';

  @override
  String get shareSecretChoice => 'Secret à partager';

  @override
  String get shareSecretPassword => 'Mot de passe';

  @override
  String get shareSecretOtp => 'URI TOTP';

  @override
  String get shareSecretApiKey => 'Clé API';

  @override
  String get shareScanRecipientKey => 'Scannez la clé du destinataire';

  @override
  String get shareRecipientKeyHint =>
      'Le destinataire affiche d’abord sa clé publique (mode « Recevoir »).';

  @override
  String get shareSealedQr => 'QR à faire scanner au destinataire';

  @override
  String get shareSealedHint =>
      'Le destinataire scanne ce QR (mode « Recevoir ») pour récupérer le secret.';

  @override
  String get shareMyKeyQr => 'Votre clé publique';

  @override
  String get shareMyKeyHint =>
      'L’émetteur scanne ce QR, puis vous envoie le QR chiffré.';

  @override
  String get shareScanSenderQr => 'Scannez le QR chiffré de l’émetteur';

  @override
  String get shareReceivedSecret => 'Secret reçu';

  @override
  String get shareScan => 'Scanner';

  @override
  String get torchToggle => 'Lampe';

  @override
  String get close => 'Fermer';

  @override
  String get sharePaste => 'Coller';

  @override
  String get sharePasteHint => 'Contenu du QR (base64)';

  @override
  String get shareErrorInvalid => 'QR invalide';

  @override
  String get shareErrorDecrypt => 'Déchiffrement impossible (mauvaise clé ?)';

  @override
  String get shareNothing => 'Rien à partager (ni mot de passe ni TOTP).';

  @override
  String get titleField => 'Titre *';

  @override
  String get urlField => 'URL';

  @override
  String get usernameField => 'Utilisateur';

  @override
  String get passwordField => 'Mot de passe';

  @override
  String get apiKey => 'Clé API';

  @override
  String get passkeySection => 'Passkey';

  @override
  String get passkeyBadge => 'Entrée avec passkey';

  @override
  String get passkeyRelyingParty => 'Site (relying party)';

  @override
  String get passkeyUsername => 'Utilisateur passkey';

  @override
  String get passkeyCredentialId => 'Identifiant de credential';

  @override
  String get passkeyUserHandle => 'User handle';

  @override
  String get passkeyPrivateKey => 'Clé privée';

  @override
  String get passkeyPrivateKeyStored => 'stockée dans le coffre (chiffrée)';

  @override
  String get passkeyAdd => 'Ajouter une passkey';

  @override
  String get passkeyRemove => 'Retirer la passkey';

  @override
  String get gnupgSection => 'Clé GnuPG';

  @override
  String get gnupgPublicKey => 'Clé publique';

  @override
  String get gnupgPrivateKey => 'Clé privée';

  @override
  String get gnupgPublicKeyStored => 'bloc ASCII-armored (non secret)';

  @override
  String get gnupgPassphrase => 'Phrase secrète';

  @override
  String get gnupgFingerprint => 'Empreinte';

  @override
  String get gnupgImportFile => 'Importer depuis un fichier…';

  @override
  String get gnupgImportPublic => 'Clé publique importée';

  @override
  String get gnupgImportPrivate => 'Clé privée importée';

  @override
  String get gnupgImportBoth => 'Clé publique et clé privée importées';

  @override
  String gnupgImportError(Object detail) {
    return 'Fichier non reconnu : $detail';
  }

  @override
  String get gnupgPrivateStored => 'stockée dans le coffre (chiffrée)';

  @override
  String get gnupgSameVaultWarning =>
      'La clé privée et sa passphrase sont dans le même coffre : quiconque ouvre le coffre obtient les deux.';

  @override
  String get generate => 'Générer';

  @override
  String get generateOverwriteTitle => 'Remplacer le mot de passe ?';

  @override
  String get generateOverwriteMessage =>
      'Le mot de passe actuel sera remplacé par un mot de passe généré.';

  @override
  String chars(int length) {
    return '$length car.';
  }

  @override
  String get genLower => 'minuscules';

  @override
  String get genUpper => 'majuscules';

  @override
  String get genDigits => 'chiffres';

  @override
  String get genSymbols => 'symboles';

  @override
  String get cardSection => 'Carte bancaire';

  @override
  String get cardName => 'Titulaire';

  @override
  String get cardNumber => 'Numéro';

  @override
  String get cardExpiry => 'Expiration';

  @override
  String get cardCvv => 'CVV';

  @override
  String get cardBank => 'Banque';

  @override
  String get cardType => 'Type';

  @override
  String get identitySection => 'Identité';

  @override
  String get fullName => 'Nom complet';

  @override
  String get firstName => 'Prénom';

  @override
  String get lastName => 'Nom';

  @override
  String get jobTitle => 'Poste';

  @override
  String get organization => 'Organisation';

  @override
  String get email => 'E-mail';

  @override
  String get phone => 'Téléphone';

  @override
  String get street => 'Rue';

  @override
  String get city => 'Ville';

  @override
  String get zip => 'Code postal';

  @override
  String get country => 'Pays';

  @override
  String get passportNumber => 'Numéro passeport';

  @override
  String get nationalIdNumber => 'Numéro CNI';

  @override
  String get totpSection => 'Code 2FA (TOTP)';

  @override
  String get totpUriField => 'URI otpauth://';

  @override
  String get totpUriHint => 'Collez l\'URI otpauth:// (ou scannez le QR)';

  @override
  String get totpUriInvalid => 'URI otpauth:// invalide';

  @override
  String get totpCode => 'Code 2FA';

  @override
  String get customFields => 'Champs personnalisés';

  @override
  String get addField => 'Ajouter un champ';

  @override
  String get fieldName => 'Nom';

  @override
  String get fieldValue => 'Valeur';

  @override
  String get tagsField => 'Tags (séparés par des espaces)';

  @override
  String get notesField => 'Notes';

  @override
  String get save => 'Enregistrer';

  @override
  String get create => 'Créer';

  @override
  String get vaultLocked => 'Coffre verrouillé.';

  @override
  String get entry => 'Entrée';

  @override
  String get deleteEntryTitle => 'Supprimer cette entrée ?';

  @override
  String deleteEntryMsg(Object title) {
    return '« $title » sera déplacée vers la corbeille.';
  }

  @override
  String selectCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count sélectionnées',
      one: '1 sélectionnée',
    );
    return '$_temp0';
  }

  @override
  String get selectAll => 'Tout sélectionner';

  @override
  String get deselectAll => 'Tout désélectionner';

  @override
  String get done => 'Terminé';

  @override
  String get deleteSelectedTitle => 'Supprimer les entrées sélectionnées ?';

  @override
  String deleteSelectedMsg(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entrées seront déplacées vers la corbeille.',
      one: '1 entrée sera déplacée vers la corbeille.',
    );
    return '$_temp0';
  }

  @override
  String get trash => 'Corbeille';

  @override
  String trashCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entrées supprimées',
      one: '1 entrée supprimée',
    );
    return '$_temp0';
  }

  @override
  String get trashEmpty => 'Corbeille vide';

  @override
  String get trashEmptyHint =>
      'Les entrées supprimées apparaissent ici. Vous pouvez les restaurer ou les supprimer définitivement.';

  @override
  String trashWasIn(Object group) {
    return 'Était dans : $group';
  }

  @override
  String get trashRestore => 'Restaurer';

  @override
  String get trashRestored => 'Entrée restaurée';

  @override
  String get trashDeleteForever => 'Supprimer définitivement';

  @override
  String trashDeleteForeverConfirm(Object title) {
    return '« $title » sera supprimée définitivement. Cette action est irréversible.';
  }

  @override
  String get trashDeleted => 'Entrée supprimée définitivement';

  @override
  String get trashEmptyAction => 'Vider la corbeille';

  @override
  String trashEmptyConfirm(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entrées seront supprimées définitivement.',
      one: '1 entrée sera supprimée définitivement.',
    );
    return '$_temp0 Cette action est irréversible.';
  }

  @override
  String get trashEmptied => 'Corbeille vidée';

  @override
  String get address => 'Adresse';

  @override
  String get createVault => 'Créer un nouveau coffre';

  @override
  String get enterMaster => 'Saisir le mot de passe maître';

  @override
  String get unlockLoading => 'Chargement du coffre…';

  @override
  String get unlockDecrypting => 'Déchiffrement…';

  @override
  String get unlockCreating => 'Création du coffre…';

  @override
  String get unlockEncrypting => 'Chiffrement…';

  @override
  String get masterPassword => 'Mot de passe maître';

  @override
  String get confirmPassword => 'Confirmer le mot de passe';

  @override
  String get passwordMismatch => 'Les mots de passe ne correspondent pas';

  @override
  String get masterPasswordTooShort => 'Au moins 8 caractères';

  @override
  String get createVaultBtn => 'Créer le coffre';

  @override
  String get biometricUnlock => 'Déverrouiller par biométrie';

  @override
  String get biometricReason => 'Déverrouiller MagicPassword';

  @override
  String get biometricDenied => 'Biométrie refusée.';

  @override
  String get biometricNoPassword =>
      'Aucun mot de passe stocké pour la biométrie. Déverrouillez une fois avec votre mot de passe maître pour l\'enregistrer.';

  @override
  String get fprintNoDevice => 'Aucun lecteur d\'empreintes détecté.';

  @override
  String get fprintNotEnrolled => 'Aucune empreinte enregistrée.';

  @override
  String get fprintSetup => 'Configurer l\'empreinte';

  @override
  String get fprintBusy => 'Lecteur d\'empreintes occupé.';

  @override
  String get fprintDenied => 'Accès au lecteur refusé.';

  @override
  String get fprintNoMatch => 'Empreinte non reconnue.';

  @override
  String get fprintDeviceError => 'Erreur du lecteur d\'empreintes.';

  @override
  String get fprintPlacingFinger => 'Placez votre doigt sur le lecteur…';

  @override
  String get fprintRetryScan => 'Veuillez réessayer.';

  @override
  String get fprintSwipeTooShort => 'Balayage trop court, réessayez.';

  @override
  String get fprintNotCentered => 'Doigt mal centré, réessayez.';

  @override
  String get fprintRemoveAndRetry => 'Retirez votre doigt et réessayez.';

  @override
  String get fprintEnrollHint =>
      'Enregistrez une empreinte dans les paramètres système.';

  @override
  String get fprintEnrollWhere =>
      'GNOME : Paramètres → Système → Utilisateurs → Empreinte\nKDE : Configuration du système → Empreinte digitale\nou en terminal : fprintd-enroll [-f doigt]';

  @override
  String get fprintRecheck => 'Revérifier';

  @override
  String get strengthVeryWeak => 'Très faible';

  @override
  String get strengthWeak => 'Faible';

  @override
  String get strengthOkay => 'Correct';

  @override
  String get strengthStrong => 'Fort';

  @override
  String get strengthVeryStrong => 'Très fort';

  @override
  String get aboutTitle => 'À propos de MagicPassword';

  @override
  String get aboutPqc => 'Chiffrement post-quantique (PQC)';

  @override
  String get aboutLicense => 'Licence';

  @override
  String get licenseValue => 'GPL-3.0';

  @override
  String get aboutLinks => 'Liens';

  @override
  String get aboutProject => 'Projet';

  @override
  String get aboutProjectValue => 'GitHub';

  @override
  String get aboutPrivacy => 'Confidentialité';

  @override
  String get aboutPrivacyValue => 'Politique';

  @override
  String get syncConnect => 'Se connecter';

  @override
  String get syncDisconnect => 'Se déconnecter';

  @override
  String get syncPassword => 'Mot de passe';

  @override
  String get syncStatusOff => 'Désactivée';

  @override
  String get syncLastSync => 'Dernière synchro';

  @override
  String get sync => 'Synchronisation';

  @override
  String get syncConnectHint =>
      'Synchronisez votre coffre sur un serveur (chiffré de bout en bout).';

  @override
  String get recoverFromServerBtn => 'Récupérer un coffre existant';

  @override
  String get recoverDialogTitle => 'Récupérer depuis un serveur';

  @override
  String get recoverBtn => 'Récupérer';

  @override
  String get recoverNote =>
      'Deux mots de passe distincts : celui du compte ouvre la session serveur ; le mot de passe maître chiffre le coffre (le serveur ne le voit jamais) et le déverrouille après récupération.';

  @override
  String get recoverNoVault =>
      'Aucun coffre sur ce serveur. Vérifiez l\'adresse et le compte, ou créez un nouveau coffre.';

  @override
  String get syncMasterPasswordNote =>
      'Deux mots de passe différents : celui du compte serveur (ci-dessus) sert à se connecter, le mot de passe maître sert à déverrouiller le coffre. Après la synchro, le coffre déverrouillé est celui du serveur : c\'est donc son mot de passe maître qui s\'applique, y compris s\'il a été changé depuis un autre appareil. Sans lui, le coffre est irrécupérable — même par le serveur.';

  @override
  String get syncMasterPasswordNoteTitle => 'Mot de passe maître et serveur';

  @override
  String get syncConnected => 'Connecté au serveur';

  @override
  String get syncServerAddress => 'Adresse du serveur';

  @override
  String get syncChangePassword => 'Changer le mot de passe du serveur';

  @override
  String get syncChangePasswordHint => 'Mot de passe de connexion au serveur';

  @override
  String get syncCurrentPassword => 'Mot de passe actuel';

  @override
  String get syncServerNewer => 'Le serveur a des données plus récentes';

  @override
  String get syncNow => 'Synchroniser maintenant';

  @override
  String get syncAuto => 'Synchro automatique';

  @override
  String get syncAutoInterval => 'Intervalle de synchro';

  @override
  String get syncInProgress => 'Synchronisation en cours…';

  @override
  String get syncPulledNewer => 'Coffre mis à jour depuis le serveur';

  @override
  String get syncPushedLocal => 'Changements envoyés au serveur';

  @override
  String get syncUpToDate => 'Coffre déjà à jour';

  @override
  String get syncEmail => 'E-mail';

  @override
  String get syncCreateAccount => 'Créer un compte';

  @override
  String get syncRegistrationToken => 'Jeton d\'inscription';

  @override
  String get syncRegistrationTokenHint =>
      'si le serveur l\'exige (REGISTRATION_TOKEN)';

  @override
  String get syncCheckingServer => 'Vérification du serveur…';

  @override
  String get syncServerOk => 'Serveur joignable';

  @override
  String get syncServerUnreachable => 'Serveur injoignable';

  @override
  String get syncOffline => 'Hors ligne';

  @override
  String get syncSessionExpired =>
      'Session expirée — touchez pour vous reconnecter.';

  @override
  String get syncReconnect => 'Se reconnecter';

  @override
  String get syncNeedReconnect => 'reconnexion requise';

  @override
  String get syncReconnectHint =>
      'La session a expiré. Saisissez votre mot de passe pour vous reconnecter.';

  @override
  String get syncBiometric => 'Reconnexion par biométrie';

  @override
  String get syncBiometricHint =>
      'Renouveler la session par empreinte / Face ID au lieu de ressaisir le mot de passe du compte.';

  @override
  String get syncBiometricStore => 'Mot de passe du compte';

  @override
  String get syncBiometricStoreHint =>
      'Saisi une seule fois : il est enregistré dans le trousseau sécurisé de l\'appareil et relu après une authentification biométrique.';

  @override
  String get syncBiometricReconnect => 'Reconnecter par biométrie';

  @override
  String get syncBiometricReason =>
      'Confirmez votre identité pour vous reconnecter au serveur';

  @override
  String get syncBiometricNoPassword =>
      'Aucun mot de passe enregistré : saisissez-le une fois pour l\'enregistrer.';

  @override
  String get syncBiometricStale =>
      'Le mot de passe enregistré a été refusé (il a changé depuis un autre appareil) : saisissez-le à nouveau.';

  @override
  String get syncBiometricFailed => 'Biométrie refusée.';

  @override
  String get syncBiometricStoreFailed =>
      'Impossible d\'enregistrer le mot de passe dans le trousseau de l\'appareil.';

  @override
  String get syncDeleteAccount => 'Supprimer le compte';

  @override
  String get syncDeleteAccountHint =>
      'Supprime le compte et le coffre stocké sur le serveur.';

  @override
  String get syncDeleteAccountConfirm =>
      'Supprimer définitivement le compte et le coffre stocké sur le serveur ? Cette action est irréversible.';

  @override
  String get syncAccountDeleted => 'Compte supprimé du serveur';

  @override
  String get breachCheck => 'Vérification des fuites (Have I Been Pwned)';

  @override
  String get breachCheckHint =>
      'Compare vos mots de passe à la base « Pwned Passwords » en k-anonymat : seuls les 5 premiers caractères du hachage SHA-1 quittent l\'appareil — jamais le mot de passe lui-même. Ajoute le filtre « Compromis » au coffre.';

  @override
  String get filterBreached => 'Compromis';

  @override
  String get breachScanFailed => 'Vérification des fuites impossible (réseau).';

  @override
  String get breachScanFailedHint =>
      'Vérifiez votre connexion, puis réessayez.';

  @override
  String get breachScanning => 'Recherche des fuites en cours…';

  @override
  String get breachScanningHint =>
      'Les résultats s\'affichent au fur et à mesure.';

  @override
  String get vaultHistory => 'Historique du coffre';

  @override
  String get vaultHistoryHint =>
      'Versions précédentes conservées sur le serveur, restaurables une par une.';

  @override
  String get vaultHistoryEmpty => 'Aucune version stockée pour l\'instant.';

  @override
  String get vaultHistoryUnsupported =>
      'Ce serveur ne prend pas en charge l\'historique du coffre.';

  @override
  String get vaultHistoryRestore => 'Restaurer';

  @override
  String vaultHistoryRestoreConfirm(int version) {
    return 'Restaurer la version $version ? Le coffre courant (serveur et appareils) sera remplacé par cette version.';
  }

  @override
  String get vaultHistoryRestored => 'Version restaurée';

  @override
  String get vaultHistoryRestoreFailed => 'Restauration impossible.';

  @override
  String get devices => 'Appareils';

  @override
  String get yourDevices => 'Vos appareils';

  @override
  String get yourDevicesHint =>
      'Sessions connectées à votre compte de synchronisation.';

  @override
  String get deviceCurrent => 'Cet appareil';

  @override
  String get deviceUnknown => 'Appareil';

  @override
  String get deviceRevoke => 'Révoquer';

  @override
  String deviceRevokeConfirm(String label) {
    return 'Révoquer la session « $label » ? Cet appareil sera déconnecté.';
  }

  @override
  String get deviceRevoked => 'Session révoquée';

  @override
  String get deviceAlreadyRevoked => 'Session déjà révoquée.';

  @override
  String get deviceRename => 'Renommer';

  @override
  String get deviceRenameHint =>
      'Donnez un nom à cet appareil pour l\'identifier plus tard.';

  @override
  String get deviceRenamed => 'Appareil renommé';

  @override
  String get devicesUnsupported =>
      'Ce serveur ne prend pas en charge la gestion des sessions.';

  @override
  String get changePassword => 'Changer le mot de passe';

  @override
  String get changePasswordHint => 'Modifier le mot de passe maître du coffre';

  @override
  String get newPassword => 'Nouveau mot de passe';

  @override
  String get confirmNewPassword => 'Confirmer le nouveau mot de passe';

  @override
  String get passwordChanged => 'Mot de passe modifié';

  @override
  String get vaultErrorMissing => 'Aucun coffre trouvé.';

  @override
  String get vaultErrorWrongPassword => 'Mot de passe incorrect.';

  @override
  String get vaultErrorCorrupt => 'Coffre corrompu.';

  @override
  String get vaultErrorCreateFailed => 'Échec de la création du coffre.';

  @override
  String get vaultErrorOpenFailed => 'Échec de l’ouverture du coffre.';

  @override
  String get vaultErrorSaveFailed => 'Échec de la sauvegarde du coffre.';

  @override
  String get vaultErrorChangePasswordFailed =>
      'Échec du changement de mot de passe.';

  @override
  String vaultErrorWithDetail(String message, String detail) {
    return '$message ($detail)';
  }

  @override
  String get groupsTitle => 'Groupes de partage';

  @override
  String get groupsTab => 'Groupes';

  @override
  String get groupsHint =>
      'Un groupe est un coffre KDBX partagé : la clé arrive par QR et ne transite jamais par le serveur.';

  @override
  String get groupsEmpty => 'Aucun groupe pour l\'instant.';

  @override
  String get groupCreate => 'Créer un groupe';

  @override
  String get groupCreateHint =>
      'Le groupe est créé sur le serveur de sync ; vous en êtes propriétaire.';

  @override
  String get groupNameLabel => 'Nom du groupe';

  @override
  String get groupJoin => 'Rejoindre un groupe';

  @override
  String get groupJoinHint =>
      'Scannez le QR du propriétaire, ou collez le code de partage.';

  @override
  String get groupJoinHintPaste =>
      'Collez le code de partage fourni par le propriétaire du groupe.';

  @override
  String get groupScanQr => 'Scanner un QR code';

  @override
  String get groupScanHint =>
      'Visez le QR code affiché sur le téléphone du propriétaire.';

  @override
  String get groupCodeLabel => 'Code de partage';

  @override
  String get groupCodeInvalid => 'Code illisible.';

  @override
  String get groupJoinAction => 'Rejoindre';

  @override
  String get groupLeave => 'Quitter le groupe';

  @override
  String get groupLeaveConfirm =>
      'Le groupe reste pour les autres membres ; votre copie locale de la clé sera oubliée.';

  @override
  String get groupMembers => 'Membres';

  @override
  String get groupRoleOwner => 'propriétaire';

  @override
  String get groupRoleMember => 'membre';

  @override
  String get groupAddMember => 'Ajouter un membre';

  @override
  String get groupAddMemberHint =>
      'Le compte doit déjà exister sur le serveur de sync.';

  @override
  String get groupEmailLabel => 'Adresse e-mail';

  @override
  String get groupRevoke => 'Révoquer';

  @override
  String get groupRevokeConfirm =>
      'Le membre est retiré et la clé tourne : les autres membres devront scanner le nouveau QR.';

  @override
  String get groupShareQr => 'QR de partage';

  @override
  String get groupShareQrHint =>
      'À transmettre aux membres — jamais au serveur.';

  @override
  String get qrEnlarge => 'Agrandir';

  @override
  String get groupNoKey =>
      'Aucune clé pour ce groupe : scannez le QR du propriétaire.';

  @override
  String get groupEntriesEmpty => 'Aucune entrée dans ce groupe.';

  @override
  String get groupUnshare => 'Retirer du groupe';

  @override
  String groupUnshareMsg(String title) {
    return '« $title » est retirée du groupe pour tous les membres. Votre entrée personnelle n\'est pas touchée.';
  }

  @override
  String get groupUnshared => 'Retirée du groupe.';

  @override
  String get groupKeyRotated =>
      'La clé du groupe a changé (un membre a été révoqué) : scannez le nouveau QR.';

  @override
  String get groupErrNotConnected =>
      'Connectez le serveur de sync (Réglages → Sync) pour utiliser les groupes.';

  @override
  String get groupErrNotMember =>
      'Votre compte n\'est pas encore membre : le propriétaire doit d\'abord l\'ajouter.';

  @override
  String get groupErrNetwork => 'Serveur injoignable.';

  @override
  String get groupErrServer => 'Le serveur a refusé l\'opération.';

  @override
  String get groupErrOffline =>
      'Hors ligne — cette action nécessite le serveur.';

  @override
  String get groupErrNoCache =>
      'Aucune copie locale de ce groupe : connectez-vous au serveur pour le télécharger.';

  @override
  String groupOfflineList(String date) {
    return 'Hors ligne — liste du $date.';
  }

  @override
  String groupOfflineReadonly(String date) {
    return 'Hors ligne — lecture seule (copie locale du $date).';
  }

  @override
  String get groupMembersOffline =>
      'La liste des membres est indisponible hors ligne.';

  @override
  String get groupErrWrongKey =>
      'La clé ne déchiffre pas ce groupe : scannez à nouveau le QR.';

  @override
  String get groupConflictReloaded =>
      'Le groupe a été modifié ailleurs : la version la plus récente a été chargée.';

  @override
  String get groupNoGroupsForShare => 'Créez ou rejoignez d\'abord un groupe.';

  @override
  String get shareInGroup => 'Partager dans un groupe…';

  @override
  String get shareInGroupTotpWarning =>
      'Cette entrée contient un code TOTP : il sera copié tel quel dans le groupe.';

  @override
  String groupSharedIn(String name) {
    return 'Partagé dans « $name ».';
  }

  @override
  String get groupErrNoBlob =>
      'Le coffre du groupe n\'a pas encore été créé (création interrompue).';

  @override
  String get retry => 'Réessayer';

  @override
  String get groupJoined => 'Groupe rejoint.';

  @override
  String groupCreated(String name) {
    return 'Groupe « $name » créé — affichez son QR pour inviter des membres.';
  }

  @override
  String get groupMemberAdded => 'Membre ajouté.';
}
