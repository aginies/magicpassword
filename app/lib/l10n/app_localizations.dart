// Fichier GÉNÉRÉ par `flutter gen-l10n` — ne jamais l'éditer à la main.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:intl/intl.dart' as intl;

import 'app_localizations_de.dart';
import 'app_localizations_en.dart';
import 'app_localizations_fr.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'l10n/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale)
    : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate =
      _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegate, GlobalCupertinoLocalizations.delegate,
  /// and GlobalWidgetsLocalizations.delegate.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[
    Locale('fr'),
    Locale('en'),
    Locale('de'),
  ];

  /// No description provided for @appName.
  ///
  /// In fr, this message translates to:
  /// **'MagicPassword'**
  String get appName;

  /// No description provided for @vault.
  ///
  /// In fr, this message translates to:
  /// **'Coffre'**
  String get vault;

  /// No description provided for @newEntry.
  ///
  /// In fr, this message translates to:
  /// **'Nouvelle entrée'**
  String get newEntry;

  /// No description provided for @addFromQr.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter depuis un QR code 2FA'**
  String get addFromQr;

  /// No description provided for @scanOtpQr.
  ///
  /// In fr, this message translates to:
  /// **'Scanner le QR code 2FA'**
  String get scanOtpQr;

  /// No description provided for @otpQrInvalid.
  ///
  /// In fr, this message translates to:
  /// **'Ce QR code n\'est pas une URI 2FA (otpauth://) valide.'**
  String get otpQrInvalid;

  /// No description provided for @searchHint.
  ///
  /// In fr, this message translates to:
  /// **'Rechercher…'**
  String get searchHint;

  /// No description provided for @filterAllCount.
  ///
  /// In fr, this message translates to:
  /// **'Tous ({count})'**
  String filterAllCount(int count);

  /// No description provided for @filterFilteredCount.
  ///
  /// In fr, this message translates to:
  /// **'Filtrés ({count})'**
  String filterFilteredCount(int count);

  /// No description provided for @filterFavorites.
  ///
  /// In fr, this message translates to:
  /// **'Favoris'**
  String get filterFavorites;

  /// No description provided for @filterReusedCount.
  ///
  /// In fr, this message translates to:
  /// **'Réutilisés ({count})'**
  String filterReusedCount(int count);

  /// No description provided for @reusedGroup.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{Mot de passe partagé par 1 entrée} other{Mot de passe partagé par {count} entrées}}'**
  String reusedGroup(int count);

  /// No description provided for @filterTag.
  ///
  /// In fr, this message translates to:
  /// **'Tag'**
  String get filterTag;

  /// No description provided for @filterType.
  ///
  /// In fr, this message translates to:
  /// **'Filtrer par type'**
  String get filterType;

  /// No description provided for @filterTypeAll.
  ///
  /// In fr, this message translates to:
  /// **'Tous les types'**
  String get filterTypeAll;

  /// No description provided for @emptyNoResults.
  ///
  /// In fr, this message translates to:
  /// **'Aucun résultat'**
  String get emptyNoResults;

  /// No description provided for @emptyNoResultsHint.
  ///
  /// In fr, this message translates to:
  /// **'Essayez un autre terme ou filtre.'**
  String get emptyNoResultsHint;

  /// No description provided for @emptyVault.
  ///
  /// In fr, this message translates to:
  /// **'Coffre vide'**
  String get emptyVault;

  /// No description provided for @emptyVaultHint.
  ///
  /// In fr, this message translates to:
  /// **'Appuyez sur « Nouvelle entrée » pour commencer.'**
  String get emptyVaultHint;

  /// No description provided for @lock.
  ///
  /// In fr, this message translates to:
  /// **'Verrouiller'**
  String get lock;

  /// No description provided for @unlock.
  ///
  /// In fr, this message translates to:
  /// **'Déverrouiller'**
  String get unlock;

  /// No description provided for @favorite.
  ///
  /// In fr, this message translates to:
  /// **'Favori'**
  String get favorite;

  /// No description provided for @addFavorite.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter aux favoris'**
  String get addFavorite;

  /// No description provided for @removeFavorite.
  ///
  /// In fr, this message translates to:
  /// **'Retirer des favoris'**
  String get removeFavorite;

  /// No description provided for @noTitle.
  ///
  /// In fr, this message translates to:
  /// **'(sans titre)'**
  String get noTitle;

  /// No description provided for @required.
  ///
  /// In fr, this message translates to:
  /// **'Requis'**
  String get required;

  /// No description provided for @cancel.
  ///
  /// In fr, this message translates to:
  /// **'Annuler'**
  String get cancel;

  /// No description provided for @delete.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer'**
  String get delete;

  /// No description provided for @duplicate.
  ///
  /// In fr, this message translates to:
  /// **'Dupliquer'**
  String get duplicate;

  /// No description provided for @entryDuplicated.
  ///
  /// In fr, this message translates to:
  /// **'Entrée dupliquée'**
  String get entryDuplicated;

  /// No description provided for @titleCopySuffix.
  ///
  /// In fr, this message translates to:
  /// **'(copie)'**
  String get titleCopySuffix;

  /// No description provided for @entryDeleted.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{Entrée supprimée} other{{count} entrées supprimées}}'**
  String entryDeleted(int count);

  /// No description provided for @edit.
  ///
  /// In fr, this message translates to:
  /// **'Modifier'**
  String get edit;

  /// No description provided for @copy.
  ///
  /// In fr, this message translates to:
  /// **'Copier'**
  String get copy;

  /// No description provided for @copied.
  ///
  /// In fr, this message translates to:
  /// **'{label} copié'**
  String copied(Object label);

  /// No description provided for @openInBrowser.
  ///
  /// In fr, this message translates to:
  /// **'Ouvrir dans le navigateur'**
  String get openInBrowser;

  /// No description provided for @openInBrowserFailed.
  ///
  /// In fr, this message translates to:
  /// **'Impossible d\'ouvrir le navigateur.'**
  String get openInBrowserFailed;

  /// No description provided for @show.
  ///
  /// In fr, this message translates to:
  /// **'Afficher'**
  String get show;

  /// No description provided for @hide.
  ///
  /// In fr, this message translates to:
  /// **'Masquer'**
  String get hide;

  /// No description provided for @about.
  ///
  /// In fr, this message translates to:
  /// **'À propos'**
  String get about;

  /// No description provided for @settings.
  ///
  /// In fr, this message translates to:
  /// **'Réglages'**
  String get settings;

  /// No description provided for @appearance.
  ///
  /// In fr, this message translates to:
  /// **'Apparence'**
  String get appearance;

  /// No description provided for @theme.
  ///
  /// In fr, this message translates to:
  /// **'Thème'**
  String get theme;

  /// No description provided for @themeSystem.
  ///
  /// In fr, this message translates to:
  /// **'Système'**
  String get themeSystem;

  /// No description provided for @themeLight.
  ///
  /// In fr, this message translates to:
  /// **'Clair'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In fr, this message translates to:
  /// **'Sombre'**
  String get themeDark;

  /// No description provided for @themeAmoled.
  ///
  /// In fr, this message translates to:
  /// **'Sombre AMOLED'**
  String get themeAmoled;

  /// No description provided for @language.
  ///
  /// In fr, this message translates to:
  /// **'Langue'**
  String get language;

  /// No description provided for @languageSystem.
  ///
  /// In fr, this message translates to:
  /// **'Système'**
  String get languageSystem;

  /// No description provided for @languageFrench.
  ///
  /// In fr, this message translates to:
  /// **'Français'**
  String get languageFrench;

  /// No description provided for @languageEnglish.
  ///
  /// In fr, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// No description provided for @languageGerman.
  ///
  /// In fr, this message translates to:
  /// **'Deutsch'**
  String get languageGerman;

  /// No description provided for @textSize.
  ///
  /// In fr, this message translates to:
  /// **'Taille du texte'**
  String get textSize;

  /// No description provided for @textSizeHint.
  ///
  /// In fr, this message translates to:
  /// **'Agrandit ou réduit tout le texte de l’app, par-dessus le réglage du système.'**
  String get textSizeHint;

  /// No description provided for @textSizeDecrease.
  ///
  /// In fr, this message translates to:
  /// **'Réduire le texte'**
  String get textSizeDecrease;

  /// No description provided for @textSizeIncrease.
  ///
  /// In fr, this message translates to:
  /// **'Agrandir le texte'**
  String get textSizeIncrease;

  /// No description provided for @security.
  ///
  /// In fr, this message translates to:
  /// **'Sécurité'**
  String get security;

  /// No description provided for @biometric.
  ///
  /// In fr, this message translates to:
  /// **'Biométrie'**
  String get biometric;

  /// No description provided for @biometricHint.
  ///
  /// In fr, this message translates to:
  /// **'Déverrouiller par empreinte / Face ID'**
  String get biometricHint;

  /// No description provided for @biometricUnavailable.
  ///
  /// In fr, this message translates to:
  /// **'Non disponible sur cet appareil'**
  String get biometricUnavailable;

  /// No description provided for @autoLock.
  ///
  /// In fr, this message translates to:
  /// **'Auto-verrouillage'**
  String get autoLock;

  /// No description provided for @never.
  ///
  /// In fr, this message translates to:
  /// **'Jamais'**
  String get never;

  /// No description provided for @minutes.
  ///
  /// In fr, this message translates to:
  /// **'{m} min'**
  String minutes(int m);

  /// No description provided for @kemHybrid.
  ///
  /// In fr, this message translates to:
  /// **'KEM hybride'**
  String get kemHybrid;

  /// No description provided for @kemValue.
  ///
  /// In fr, this message translates to:
  /// **'ML-KEM-768 + X25519'**
  String get kemValue;

  /// No description provided for @atRest.
  ///
  /// In fr, this message translates to:
  /// **'Chiffrement au repos'**
  String get atRest;

  /// No description provided for @atRestValue.
  ///
  /// In fr, this message translates to:
  /// **'AES-256-GCM'**
  String get atRestValue;

  /// No description provided for @kdf.
  ///
  /// In fr, this message translates to:
  /// **'KDF'**
  String get kdf;

  /// No description provided for @kdfValue.
  ///
  /// In fr, this message translates to:
  /// **'Argon2d'**
  String get kdfValue;

  /// No description provided for @format.
  ///
  /// In fr, this message translates to:
  /// **'Format'**
  String get format;

  /// No description provided for @formatValue.
  ///
  /// In fr, this message translates to:
  /// **'KDBX4 (enveloppe MPQ1)'**
  String get formatValue;

  /// No description provided for @data.
  ///
  /// In fr, this message translates to:
  /// **'Données'**
  String get data;

  /// No description provided for @importExport.
  ///
  /// In fr, this message translates to:
  /// **'Import/Export'**
  String get importExport;

  /// No description provided for @exportData.
  ///
  /// In fr, this message translates to:
  /// **'Exporter vers un navigateur (CSV)'**
  String get exportData;

  /// No description provided for @exportDataHint.
  ///
  /// In fr, this message translates to:
  /// **'Format Chrome, importable par Chrome, Edge, Brave, Firefox et Safari.'**
  String get exportDataHint;

  /// No description provided for @exportTitle.
  ///
  /// In fr, this message translates to:
  /// **'Exporter vers un navigateur'**
  String get exportTitle;

  /// No description provided for @exportWarning.
  ///
  /// In fr, this message translates to:
  /// **'Le CSV contient les mots de passe en clair. Importe-le dans le navigateur, puis supprime-le.'**
  String get exportWarning;

  /// No description provided for @exportAction.
  ///
  /// In fr, this message translates to:
  /// **'Exporter'**
  String get exportAction;

  /// No description provided for @exportDone.
  ///
  /// In fr, this message translates to:
  /// **'CSV écrit dans {path}'**
  String exportDone(Object path);

  /// No description provided for @exportCancelled.
  ///
  /// In fr, this message translates to:
  /// **'Export annulé'**
  String get exportCancelled;

  /// No description provided for @exportError.
  ///
  /// In fr, this message translates to:
  /// **'Export impossible : {detail}'**
  String exportError(Object detail);

  /// No description provided for @exportNothing.
  ///
  /// In fr, this message translates to:
  /// **'Le coffre est vide : rien à exporter.'**
  String get exportNothing;

  /// No description provided for @exportSkippedGnupg.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{1 entrée GnuPG ne sera pas exportée} other{{count} entrées GnuPG ne seront pas exportées}} (les clés ne quittent jamais le coffre en clair).'**
  String exportSkippedGnupg(int count);

  /// No description provided for @exportWithheldPasskey.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{1 passkey ne sera pas exporté} other{{count} passkeys ne seront pas exportés}} (la clé privée d\'un passkey *est* l\'identifiant de connexion : les entrées sont exportées, sans leur passkey).'**
  String exportWithheldPasskey(int count);

  /// No description provided for @vaultSize.
  ///
  /// In fr, this message translates to:
  /// **'Taille du coffre'**
  String get vaultSize;

  /// No description provided for @vaultSizeDetail.
  ///
  /// In fr, this message translates to:
  /// **'{used} utilisés — {remaining} restants (limite de synchro : {limit}).'**
  String vaultSizeDetail(String used, String remaining, String limit);

  /// No description provided for @importData.
  ///
  /// In fr, this message translates to:
  /// **'Importer depuis un navigateur'**
  String get importData;

  /// No description provided for @importDataHint.
  ///
  /// In fr, this message translates to:
  /// **'Chrome, Edge, Brave, Firefox, Safari, KeePass (CSV).'**
  String get importDataHint;

  /// No description provided for @importTitle.
  ///
  /// In fr, this message translates to:
  /// **'Importer des mots de passe'**
  String get importTitle;

  /// No description provided for @importIntro.
  ///
  /// In fr, this message translates to:
  /// **'Le CSV du navigateur est lu sur l\'appareil, puis fusionné avec le coffre. Rien n\'est envoyé sur le réseau.'**
  String get importIntro;

  /// No description provided for @importHowTo.
  ///
  /// In fr, this message translates to:
  /// **'Navigateur : Paramètres → Mots de passe → Exporter en CSV. Supprime le fichier ensuite : il est en clair.'**
  String get importHowTo;

  /// No description provided for @importChooseFile.
  ///
  /// In fr, this message translates to:
  /// **'Choisir un fichier CSV…'**
  String get importChooseFile;

  /// No description provided for @importChangeFile.
  ///
  /// In fr, this message translates to:
  /// **'Changer de fichier'**
  String get importChangeFile;

  /// No description provided for @importFileSummary.
  ///
  /// In fr, this message translates to:
  /// **'{name} · {count, plural, =0{0 lignes} =1{1 ligne} other{{count} lignes}}'**
  String importFileSummary(Object name, int count);

  /// No description provided for @importFormatGeneric.
  ///
  /// In fr, this message translates to:
  /// **'Autre (colonnes url / utilisateur / mot de passe)'**
  String get importFormatGeneric;

  /// No description provided for @importAdd.
  ///
  /// In fr, this message translates to:
  /// **'{count} à ajouter'**
  String importAdd(int count);

  /// No description provided for @importDuplicate.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =0{0 doublons} =1{1 doublon} other{{count} doublons}}'**
  String importDuplicate(int count);

  /// No description provided for @importConflict.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =0{0 conflits} =1{1 conflit} other{{count} conflits}}'**
  String importConflict(int count);

  /// No description provided for @importSkipped.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =0{0 ignorées} =1{1 ignorée} other{{count} ignorées}}'**
  String importSkipped(int count);

  /// No description provided for @importSkippedHint.
  ///
  /// In fr, this message translates to:
  /// **'Lignes vides ou sans aucun contenu exploitable.'**
  String get importSkippedHint;

  /// No description provided for @importConflictHint.
  ///
  /// In fr, this message translates to:
  /// **'Même compte, autre mot de passe : cochée, la ligne devient une entrée séparée — le coffre n\'écrase rien.'**
  String get importConflictHint;

  /// No description provided for @importTargetGroup.
  ///
  /// In fr, this message translates to:
  /// **'Groupe de destination'**
  String get importTargetGroup;

  /// No description provided for @importGroupDefault.
  ///
  /// In fr, this message translates to:
  /// **'Import navigateur {date}'**
  String importGroupDefault(Object date);

  /// No description provided for @importSelectAll.
  ///
  /// In fr, this message translates to:
  /// **'Tout sélectionner'**
  String get importSelectAll;

  /// No description provided for @importSelected.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =0{0 sélectionnées} =1{1 sélectionnée} other{{count} sélectionnées}}'**
  String importSelected(int count);

  /// No description provided for @importAction.
  ///
  /// In fr, this message translates to:
  /// **'Importer {count}'**
  String importAction(int count);

  /// No description provided for @importDone.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =0{0 entrées importées} =1{1 entrée importée} other{{count} entrées importées}}'**
  String importDone(int count);

  /// No description provided for @importError.
  ///
  /// In fr, this message translates to:
  /// **'Fichier illisible : {detail}'**
  String importError(Object detail);

  /// No description provided for @kdbxImportTitle.
  ///
  /// In fr, this message translates to:
  /// **'Importer un fichier KDBX'**
  String get kdbxImportTitle;

  /// No description provided for @kdbxImportHint.
  ///
  /// In fr, this message translates to:
  /// **'Lit un export KeePassXC / KeePass (.kdbx) ou un coffre MagicPassword (.kdbx) sur cet appareil, puis le fusionne sans perte dans le coffre : champs typés (carte, identité, GnuPG, passkey), champs personnalisés et favoris sont conservés. Rien ne passe par le réseau.'**
  String get kdbxImportHint;

  /// No description provided for @kdbxImportPick.
  ///
  /// In fr, this message translates to:
  /// **'Choisir un fichier KDBX…'**
  String get kdbxImportPick;

  /// No description provided for @kdbxImportChangeFile.
  ///
  /// In fr, this message translates to:
  /// **'Changer de fichier'**
  String get kdbxImportChangeFile;

  /// No description provided for @kdbxImportPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe du fichier'**
  String get kdbxImportPassword;

  /// No description provided for @kdbxImportParse.
  ///
  /// In fr, this message translates to:
  /// **'Lire le fichier'**
  String get kdbxImportParse;

  /// No description provided for @kdbxImportWrongPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe incorrect (ou enveloppe illisible).'**
  String get kdbxImportWrongPassword;

  /// No description provided for @kdbxImportError.
  ///
  /// In fr, this message translates to:
  /// **'Échec de l\'import : {detail}'**
  String kdbxImportError(String detail);

  /// No description provided for @kdbxImportSummary.
  ///
  /// In fr, this message translates to:
  /// **'{name} · {adds, plural, =0{0 nouvelle entrée} =1{1 nouvelle entrée} other{{adds} nouvelles entrées}} · {dups, plural, =0{0 doublon} =1{1 doublon} other{{dups} doublons}} · {conf, plural, =0{0 conflit} =1{1 conflit} other{{conf} conflits}}'**
  String kdbxImportSummary(String name, int adds, int dups, int conf);

  /// No description provided for @attachmentsSection.
  ///
  /// In fr, this message translates to:
  /// **'Pièces jointes'**
  String get attachmentsSection;

  /// No description provided for @attachmentAdd.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter un fichier'**
  String get attachmentAdd;

  /// No description provided for @attachmentAddError.
  ///
  /// In fr, this message translates to:
  /// **'Ajout du fichier impossible : {detail}'**
  String attachmentAddError(String detail);

  /// No description provided for @attachmentSave.
  ///
  /// In fr, this message translates to:
  /// **'Enregistrer sur le disque'**
  String get attachmentSave;

  /// No description provided for @attachmentSaved.
  ///
  /// In fr, this message translates to:
  /// **'Pièce jointe enregistrée : {path}'**
  String attachmentSaved(String path);

  /// No description provided for @attachmentSaveCancelled.
  ///
  /// In fr, this message translates to:
  /// **'Enregistrement annulé'**
  String get attachmentSaveCancelled;

  /// No description provided for @attachmentSaveError.
  ///
  /// In fr, this message translates to:
  /// **'Enregistrement de la pièce jointe impossible : {detail}'**
  String attachmentSaveError(String detail);

  /// No description provided for @attachmentRemove.
  ///
  /// In fr, this message translates to:
  /// **'Retirer'**
  String get attachmentRemove;

  /// No description provided for @attachmentRemoveTitle.
  ///
  /// In fr, this message translates to:
  /// **'Retirer la pièce jointe'**
  String get attachmentRemoveTitle;

  /// No description provided for @attachmentRemoveConfirm.
  ///
  /// In fr, this message translates to:
  /// **'Retirer « {name} » de cette entrée ? Le fichier n\'est supprimé d\'aucun disque — seulement du coffre.'**
  String attachmentRemoveConfirm(String name);

  /// No description provided for @attachmentView.
  ///
  /// In fr, this message translates to:
  /// **'Afficher l\'image'**
  String get attachmentView;

  /// No description provided for @attachmentViewText.
  ///
  /// In fr, this message translates to:
  /// **'Afficher le texte'**
  String get attachmentViewText;

  /// Pièce jointe refusée : le fichier dépasse le plafond par fichier (250 Ko).
  ///
  /// In fr, this message translates to:
  /// **'« {name} » ({size}) dépasse la taille maximale par pièce jointe ({limit}).'**
  String attachmentTooLarge(String name, String size, String limit);

  /// No description provided for @attachmentVaultLimit.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter « {name} » ({size}) ferait dépasser au coffre la limite de synchronisation ({limit}). Retirez d\'abord d\'autres pièces jointes.'**
  String attachmentVaultLimit(String name, String size, String limit);

  /// No description provided for @kdbxImportVaultLimit.
  ///
  /// In fr, this message translates to:
  /// **'Import impossible : les pièces jointes du fichier ({size}) feraient dépasser au coffre la limite de synchronisation ({limit}).'**
  String kdbxImportVaultLimit(String size, String limit);

  /// No description provided for @exportKdbx.
  ///
  /// In fr, this message translates to:
  /// **'Exporter le coffre (sauvegarde chiffrée, .mpvault)'**
  String get exportKdbx;

  /// No description provided for @exportKdbxHint.
  ///
  /// In fr, this message translates to:
  /// **'Sauvegarde complète et chiffrée (format MagicPassword, pas un KDBX standard) : se rouvre avec votre mot de passe maître.'**
  String get exportKdbxHint;

  /// No description provided for @exportKdbxDone.
  ///
  /// In fr, this message translates to:
  /// **'Coffre exporté vers {path}'**
  String exportKdbxDone(String path);

  /// No description provided for @author.
  ///
  /// In fr, this message translates to:
  /// **'Auteur'**
  String get author;

  /// No description provided for @typeWeb.
  ///
  /// In fr, this message translates to:
  /// **'Web'**
  String get typeWeb;

  /// No description provided for @typeCard.
  ///
  /// In fr, this message translates to:
  /// **'Carte'**
  String get typeCard;

  /// No description provided for @typeIdentity.
  ///
  /// In fr, this message translates to:
  /// **'Identité'**
  String get typeIdentity;

  /// No description provided for @typeBankAccount.
  ///
  /// In fr, this message translates to:
  /// **'Compte bancaire'**
  String get typeBankAccount;

  /// No description provided for @typeServer.
  ///
  /// In fr, this message translates to:
  /// **'Serveur'**
  String get typeServer;

  /// No description provided for @typeDatabase.
  ///
  /// In fr, this message translates to:
  /// **'Base de données'**
  String get typeDatabase;

  /// No description provided for @typeApiKey.
  ///
  /// In fr, this message translates to:
  /// **'Clé API'**
  String get typeApiKey;

  /// No description provided for @typeGnupg.
  ///
  /// In fr, this message translates to:
  /// **'Clé GnuPG'**
  String get typeGnupg;

  /// No description provided for @typeOther.
  ///
  /// In fr, this message translates to:
  /// **'Autre'**
  String get typeOther;

  /// No description provided for @typeField.
  ///
  /// In fr, this message translates to:
  /// **'Type'**
  String get typeField;

  /// No description provided for @shareTitle.
  ///
  /// In fr, this message translates to:
  /// **'Partage'**
  String get shareTitle;

  /// No description provided for @shareSend.
  ///
  /// In fr, this message translates to:
  /// **'Envoyer'**
  String get shareSend;

  /// No description provided for @shareReceive.
  ///
  /// In fr, this message translates to:
  /// **'Recevoir'**
  String get shareReceive;

  /// No description provided for @shareSecretChoice.
  ///
  /// In fr, this message translates to:
  /// **'Secret à partager'**
  String get shareSecretChoice;

  /// No description provided for @shareSecretPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe'**
  String get shareSecretPassword;

  /// No description provided for @shareSecretOtp.
  ///
  /// In fr, this message translates to:
  /// **'URI TOTP'**
  String get shareSecretOtp;

  /// No description provided for @shareSecretApiKey.
  ///
  /// In fr, this message translates to:
  /// **'Clé API'**
  String get shareSecretApiKey;

  /// No description provided for @shareScanRecipientKey.
  ///
  /// In fr, this message translates to:
  /// **'Scannez la clé du destinataire'**
  String get shareScanRecipientKey;

  /// No description provided for @shareRecipientKeyHint.
  ///
  /// In fr, this message translates to:
  /// **'Le destinataire affiche d’abord sa clé publique (mode « Recevoir »).'**
  String get shareRecipientKeyHint;

  /// No description provided for @shareSealedQr.
  ///
  /// In fr, this message translates to:
  /// **'QR à faire scanner au destinataire'**
  String get shareSealedQr;

  /// No description provided for @shareSealedHint.
  ///
  /// In fr, this message translates to:
  /// **'Le destinataire scanne ce QR (mode « Recevoir ») pour récupérer le secret.'**
  String get shareSealedHint;

  /// No description provided for @shareMyKeyQr.
  ///
  /// In fr, this message translates to:
  /// **'Votre clé publique'**
  String get shareMyKeyQr;

  /// No description provided for @shareMyKeyHint.
  ///
  /// In fr, this message translates to:
  /// **'L’émetteur scanne ce QR, puis vous envoie le QR chiffré.'**
  String get shareMyKeyHint;

  /// No description provided for @shareScanSenderQr.
  ///
  /// In fr, this message translates to:
  /// **'Scannez le QR chiffré de l’émetteur'**
  String get shareScanSenderQr;

  /// No description provided for @shareReceivedSecret.
  ///
  /// In fr, this message translates to:
  /// **'Secret reçu'**
  String get shareReceivedSecret;

  /// No description provided for @shareScan.
  ///
  /// In fr, this message translates to:
  /// **'Scanner'**
  String get shareScan;

  /// No description provided for @torchToggle.
  ///
  /// In fr, this message translates to:
  /// **'Lampe'**
  String get torchToggle;

  /// No description provided for @close.
  ///
  /// In fr, this message translates to:
  /// **'Fermer'**
  String get close;

  /// No description provided for @sharePaste.
  ///
  /// In fr, this message translates to:
  /// **'Coller'**
  String get sharePaste;

  /// No description provided for @sharePasteHint.
  ///
  /// In fr, this message translates to:
  /// **'Contenu du QR (base64)'**
  String get sharePasteHint;

  /// No description provided for @shareErrorInvalid.
  ///
  /// In fr, this message translates to:
  /// **'QR invalide'**
  String get shareErrorInvalid;

  /// No description provided for @shareErrorDecrypt.
  ///
  /// In fr, this message translates to:
  /// **'Déchiffrement impossible (mauvaise clé ?)'**
  String get shareErrorDecrypt;

  /// No description provided for @shareNothing.
  ///
  /// In fr, this message translates to:
  /// **'Rien à partager (ni mot de passe ni TOTP).'**
  String get shareNothing;

  /// No description provided for @titleField.
  ///
  /// In fr, this message translates to:
  /// **'Titre *'**
  String get titleField;

  /// No description provided for @urlField.
  ///
  /// In fr, this message translates to:
  /// **'URL'**
  String get urlField;

  /// No description provided for @usernameField.
  ///
  /// In fr, this message translates to:
  /// **'Utilisateur'**
  String get usernameField;

  /// No description provided for @passwordField.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe'**
  String get passwordField;

  /// No description provided for @apiKey.
  ///
  /// In fr, this message translates to:
  /// **'Clé API'**
  String get apiKey;

  /// No description provided for @passkeySection.
  ///
  /// In fr, this message translates to:
  /// **'Passkey'**
  String get passkeySection;

  /// No description provided for @passkeyBadge.
  ///
  /// In fr, this message translates to:
  /// **'Entrée avec passkey'**
  String get passkeyBadge;

  /// No description provided for @passkeyRelyingParty.
  ///
  /// In fr, this message translates to:
  /// **'Site (relying party)'**
  String get passkeyRelyingParty;

  /// No description provided for @passkeyUsername.
  ///
  /// In fr, this message translates to:
  /// **'Utilisateur passkey'**
  String get passkeyUsername;

  /// No description provided for @passkeyCredentialId.
  ///
  /// In fr, this message translates to:
  /// **'Identifiant de credential'**
  String get passkeyCredentialId;

  /// No description provided for @passkeyUserHandle.
  ///
  /// In fr, this message translates to:
  /// **'User handle'**
  String get passkeyUserHandle;

  /// No description provided for @passkeyPrivateKey.
  ///
  /// In fr, this message translates to:
  /// **'Clé privée'**
  String get passkeyPrivateKey;

  /// No description provided for @passkeyPrivateKeyStored.
  ///
  /// In fr, this message translates to:
  /// **'stockée dans le coffre (chiffrée)'**
  String get passkeyPrivateKeyStored;

  /// No description provided for @passkeyAdd.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter une passkey'**
  String get passkeyAdd;

  /// No description provided for @passkeyRemove.
  ///
  /// In fr, this message translates to:
  /// **'Retirer la passkey'**
  String get passkeyRemove;

  /// No description provided for @gnupgSection.
  ///
  /// In fr, this message translates to:
  /// **'Clé GnuPG'**
  String get gnupgSection;

  /// No description provided for @gnupgPublicKey.
  ///
  /// In fr, this message translates to:
  /// **'Clé publique'**
  String get gnupgPublicKey;

  /// No description provided for @gnupgPrivateKey.
  ///
  /// In fr, this message translates to:
  /// **'Clé privée'**
  String get gnupgPrivateKey;

  /// No description provided for @gnupgPublicKeyStored.
  ///
  /// In fr, this message translates to:
  /// **'bloc ASCII-armored (non secret)'**
  String get gnupgPublicKeyStored;

  /// No description provided for @gnupgPassphrase.
  ///
  /// In fr, this message translates to:
  /// **'Phrase secrète'**
  String get gnupgPassphrase;

  /// No description provided for @gnupgFingerprint.
  ///
  /// In fr, this message translates to:
  /// **'Empreinte'**
  String get gnupgFingerprint;

  /// No description provided for @gnupgImportFile.
  ///
  /// In fr, this message translates to:
  /// **'Importer depuis un fichier…'**
  String get gnupgImportFile;

  /// No description provided for @gnupgImportPublic.
  ///
  /// In fr, this message translates to:
  /// **'Clé publique importée'**
  String get gnupgImportPublic;

  /// No description provided for @gnupgImportPrivate.
  ///
  /// In fr, this message translates to:
  /// **'Clé privée importée'**
  String get gnupgImportPrivate;

  /// No description provided for @gnupgImportBoth.
  ///
  /// In fr, this message translates to:
  /// **'Clé publique et clé privée importées'**
  String get gnupgImportBoth;

  /// No description provided for @gnupgImportError.
  ///
  /// In fr, this message translates to:
  /// **'Fichier non reconnu : {detail}'**
  String gnupgImportError(Object detail);

  /// No description provided for @gnupgPrivateStored.
  ///
  /// In fr, this message translates to:
  /// **'stockée dans le coffre (chiffrée)'**
  String get gnupgPrivateStored;

  /// No description provided for @gnupgSameVaultWarning.
  ///
  /// In fr, this message translates to:
  /// **'La clé privée et sa passphrase sont dans le même coffre : quiconque ouvre le coffre obtient les deux.'**
  String get gnupgSameVaultWarning;

  /// No description provided for @generate.
  ///
  /// In fr, this message translates to:
  /// **'Générer'**
  String get generate;

  /// No description provided for @generateOverwriteTitle.
  ///
  /// In fr, this message translates to:
  /// **'Remplacer le mot de passe ?'**
  String get generateOverwriteTitle;

  /// No description provided for @generateOverwriteMessage.
  ///
  /// In fr, this message translates to:
  /// **'Le mot de passe actuel sera remplacé par un mot de passe généré.'**
  String get generateOverwriteMessage;

  /// No description provided for @chars.
  ///
  /// In fr, this message translates to:
  /// **'{length} car.'**
  String chars(int length);

  /// No description provided for @genLower.
  ///
  /// In fr, this message translates to:
  /// **'minuscules'**
  String get genLower;

  /// No description provided for @genUpper.
  ///
  /// In fr, this message translates to:
  /// **'majuscules'**
  String get genUpper;

  /// No description provided for @genDigits.
  ///
  /// In fr, this message translates to:
  /// **'chiffres'**
  String get genDigits;

  /// No description provided for @genSymbols.
  ///
  /// In fr, this message translates to:
  /// **'symboles'**
  String get genSymbols;

  /// No description provided for @cardSection.
  ///
  /// In fr, this message translates to:
  /// **'Carte bancaire'**
  String get cardSection;

  /// No description provided for @cardName.
  ///
  /// In fr, this message translates to:
  /// **'Titulaire'**
  String get cardName;

  /// No description provided for @cardNumber.
  ///
  /// In fr, this message translates to:
  /// **'Numéro'**
  String get cardNumber;

  /// No description provided for @cardExpiry.
  ///
  /// In fr, this message translates to:
  /// **'Expiration'**
  String get cardExpiry;

  /// No description provided for @cardCvv.
  ///
  /// In fr, this message translates to:
  /// **'CVV'**
  String get cardCvv;

  /// No description provided for @cardBank.
  ///
  /// In fr, this message translates to:
  /// **'Banque'**
  String get cardBank;

  /// No description provided for @cardType.
  ///
  /// In fr, this message translates to:
  /// **'Type'**
  String get cardType;

  /// No description provided for @identitySection.
  ///
  /// In fr, this message translates to:
  /// **'Identité'**
  String get identitySection;

  /// No description provided for @fullName.
  ///
  /// In fr, this message translates to:
  /// **'Nom complet'**
  String get fullName;

  /// No description provided for @firstName.
  ///
  /// In fr, this message translates to:
  /// **'Prénom'**
  String get firstName;

  /// No description provided for @lastName.
  ///
  /// In fr, this message translates to:
  /// **'Nom'**
  String get lastName;

  /// No description provided for @jobTitle.
  ///
  /// In fr, this message translates to:
  /// **'Poste'**
  String get jobTitle;

  /// No description provided for @organization.
  ///
  /// In fr, this message translates to:
  /// **'Organisation'**
  String get organization;

  /// No description provided for @email.
  ///
  /// In fr, this message translates to:
  /// **'E-mail'**
  String get email;

  /// No description provided for @phone.
  ///
  /// In fr, this message translates to:
  /// **'Téléphone'**
  String get phone;

  /// No description provided for @street.
  ///
  /// In fr, this message translates to:
  /// **'Rue'**
  String get street;

  /// No description provided for @city.
  ///
  /// In fr, this message translates to:
  /// **'Ville'**
  String get city;

  /// No description provided for @zip.
  ///
  /// In fr, this message translates to:
  /// **'Code postal'**
  String get zip;

  /// No description provided for @country.
  ///
  /// In fr, this message translates to:
  /// **'Pays'**
  String get country;

  /// No description provided for @passportNumber.
  ///
  /// In fr, this message translates to:
  /// **'Numéro passeport'**
  String get passportNumber;

  /// No description provided for @nationalIdNumber.
  ///
  /// In fr, this message translates to:
  /// **'Numéro CNI'**
  String get nationalIdNumber;

  /// No description provided for @totpSection.
  ///
  /// In fr, this message translates to:
  /// **'Code 2FA (TOTP)'**
  String get totpSection;

  /// No description provided for @totpUriField.
  ///
  /// In fr, this message translates to:
  /// **'URI otpauth://'**
  String get totpUriField;

  /// No description provided for @totpUriHint.
  ///
  /// In fr, this message translates to:
  /// **'Collez l\'URI otpauth:// (ou scannez le QR)'**
  String get totpUriHint;

  /// No description provided for @totpUriInvalid.
  ///
  /// In fr, this message translates to:
  /// **'URI otpauth:// invalide'**
  String get totpUriInvalid;

  /// No description provided for @totpCode.
  ///
  /// In fr, this message translates to:
  /// **'Code 2FA'**
  String get totpCode;

  /// No description provided for @customFields.
  ///
  /// In fr, this message translates to:
  /// **'Champs personnalisés'**
  String get customFields;

  /// No description provided for @addField.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter un champ'**
  String get addField;

  /// No description provided for @fieldName.
  ///
  /// In fr, this message translates to:
  /// **'Nom'**
  String get fieldName;

  /// No description provided for @fieldValue.
  ///
  /// In fr, this message translates to:
  /// **'Valeur'**
  String get fieldValue;

  /// No description provided for @tagsField.
  ///
  /// In fr, this message translates to:
  /// **'Tags (séparés par des espaces)'**
  String get tagsField;

  /// No description provided for @notesField.
  ///
  /// In fr, this message translates to:
  /// **'Notes'**
  String get notesField;

  /// No description provided for @save.
  ///
  /// In fr, this message translates to:
  /// **'Enregistrer'**
  String get save;

  /// No description provided for @create.
  ///
  /// In fr, this message translates to:
  /// **'Créer'**
  String get create;

  /// No description provided for @vaultLocked.
  ///
  /// In fr, this message translates to:
  /// **'Coffre verrouillé.'**
  String get vaultLocked;

  /// No description provided for @entry.
  ///
  /// In fr, this message translates to:
  /// **'Entrée'**
  String get entry;

  /// No description provided for @deleteEntryTitle.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer cette entrée ?'**
  String get deleteEntryTitle;

  /// No description provided for @deleteEntryMsg.
  ///
  /// In fr, this message translates to:
  /// **'« {title} » sera déplacée vers la corbeille.'**
  String deleteEntryMsg(Object title);

  /// No description provided for @selectCount.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{1 sélectionnée} other{{count} sélectionnées}}'**
  String selectCount(int count);

  /// No description provided for @selectAll.
  ///
  /// In fr, this message translates to:
  /// **'Tout sélectionner'**
  String get selectAll;

  /// No description provided for @deselectAll.
  ///
  /// In fr, this message translates to:
  /// **'Tout désélectionner'**
  String get deselectAll;

  /// No description provided for @done.
  ///
  /// In fr, this message translates to:
  /// **'Terminé'**
  String get done;

  /// No description provided for @deleteSelectedTitle.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer les entrées sélectionnées ?'**
  String get deleteSelectedTitle;

  /// No description provided for @deleteSelectedMsg.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{1 entrée sera déplacée vers la corbeille.} other{{count} entrées seront déplacées vers la corbeille.}}'**
  String deleteSelectedMsg(int count);

  /// No description provided for @trash.
  ///
  /// In fr, this message translates to:
  /// **'Corbeille'**
  String get trash;

  /// No description provided for @trashCount.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{1 entrée supprimée} other{{count} entrées supprimées}}'**
  String trashCount(int count);

  /// No description provided for @trashEmpty.
  ///
  /// In fr, this message translates to:
  /// **'Corbeille vide'**
  String get trashEmpty;

  /// No description provided for @trashEmptyHint.
  ///
  /// In fr, this message translates to:
  /// **'Les entrées supprimées apparaissent ici. Vous pouvez les restaurer ou les supprimer définitivement.'**
  String get trashEmptyHint;

  /// No description provided for @trashWasIn.
  ///
  /// In fr, this message translates to:
  /// **'Était dans : {group}'**
  String trashWasIn(Object group);

  /// No description provided for @trashRestore.
  ///
  /// In fr, this message translates to:
  /// **'Restaurer'**
  String get trashRestore;

  /// No description provided for @trashRestored.
  ///
  /// In fr, this message translates to:
  /// **'Entrée restaurée'**
  String get trashRestored;

  /// No description provided for @trashDeleteForever.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer définitivement'**
  String get trashDeleteForever;

  /// No description provided for @trashDeleteForeverConfirm.
  ///
  /// In fr, this message translates to:
  /// **'« {title} » sera supprimée définitivement. Cette action est irréversible.'**
  String trashDeleteForeverConfirm(Object title);

  /// No description provided for @trashDeleted.
  ///
  /// In fr, this message translates to:
  /// **'Entrée supprimée définitivement'**
  String get trashDeleted;

  /// No description provided for @trashEmptyAction.
  ///
  /// In fr, this message translates to:
  /// **'Vider la corbeille'**
  String get trashEmptyAction;

  /// No description provided for @trashEmptyConfirm.
  ///
  /// In fr, this message translates to:
  /// **'{count, plural, =1{1 entrée sera supprimée définitivement.} other{{count} entrées seront supprimées définitivement.}} Cette action est irréversible.'**
  String trashEmptyConfirm(int count);

  /// No description provided for @trashEmptied.
  ///
  /// In fr, this message translates to:
  /// **'Corbeille vidée'**
  String get trashEmptied;

  /// No description provided for @address.
  ///
  /// In fr, this message translates to:
  /// **'Adresse'**
  String get address;

  /// No description provided for @createVault.
  ///
  /// In fr, this message translates to:
  /// **'Créer un nouveau coffre'**
  String get createVault;

  /// No description provided for @enterMaster.
  ///
  /// In fr, this message translates to:
  /// **'Saisir le mot de passe maître'**
  String get enterMaster;

  /// No description provided for @unlockLoading.
  ///
  /// In fr, this message translates to:
  /// **'Chargement du coffre…'**
  String get unlockLoading;

  /// No description provided for @unlockDecrypting.
  ///
  /// In fr, this message translates to:
  /// **'Déchiffrement…'**
  String get unlockDecrypting;

  /// No description provided for @unlockCreating.
  ///
  /// In fr, this message translates to:
  /// **'Création du coffre…'**
  String get unlockCreating;

  /// No description provided for @unlockEncrypting.
  ///
  /// In fr, this message translates to:
  /// **'Chiffrement…'**
  String get unlockEncrypting;

  /// No description provided for @masterPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe maître'**
  String get masterPassword;

  /// No description provided for @confirmPassword.
  ///
  /// In fr, this message translates to:
  /// **'Confirmer le mot de passe'**
  String get confirmPassword;

  /// No description provided for @passwordMismatch.
  ///
  /// In fr, this message translates to:
  /// **'Les mots de passe ne correspondent pas'**
  String get passwordMismatch;

  /// No description provided for @masterPasswordTooShort.
  ///
  /// In fr, this message translates to:
  /// **'Au moins 8 caractères'**
  String get masterPasswordTooShort;

  /// No description provided for @createVaultBtn.
  ///
  /// In fr, this message translates to:
  /// **'Créer le coffre'**
  String get createVaultBtn;

  /// No description provided for @biometricUnlock.
  ///
  /// In fr, this message translates to:
  /// **'Déverrouiller par biométrie'**
  String get biometricUnlock;

  /// No description provided for @biometricReason.
  ///
  /// In fr, this message translates to:
  /// **'Déverrouiller MagicPassword'**
  String get biometricReason;

  /// No description provided for @biometricDenied.
  ///
  /// In fr, this message translates to:
  /// **'Biométrie refusée.'**
  String get biometricDenied;

  /// No description provided for @biometricNoPassword.
  ///
  /// In fr, this message translates to:
  /// **'Aucun mot de passe stocké pour la biométrie. Déverrouillez une fois avec votre mot de passe maître pour l\'enregistrer.'**
  String get biometricNoPassword;

  /// No description provided for @fprintNoDevice.
  ///
  /// In fr, this message translates to:
  /// **'Aucun lecteur d\'empreintes détecté.'**
  String get fprintNoDevice;

  /// No description provided for @fprintNotEnrolled.
  ///
  /// In fr, this message translates to:
  /// **'Aucune empreinte enregistrée.'**
  String get fprintNotEnrolled;

  /// No description provided for @fprintSetup.
  ///
  /// In fr, this message translates to:
  /// **'Configurer l\'empreinte'**
  String get fprintSetup;

  /// No description provided for @fprintBusy.
  ///
  /// In fr, this message translates to:
  /// **'Lecteur d\'empreintes occupé.'**
  String get fprintBusy;

  /// No description provided for @fprintDenied.
  ///
  /// In fr, this message translates to:
  /// **'Accès au lecteur refusé.'**
  String get fprintDenied;

  /// No description provided for @fprintNoMatch.
  ///
  /// In fr, this message translates to:
  /// **'Empreinte non reconnue.'**
  String get fprintNoMatch;

  /// No description provided for @fprintDeviceError.
  ///
  /// In fr, this message translates to:
  /// **'Erreur du lecteur d\'empreintes.'**
  String get fprintDeviceError;

  /// No description provided for @fprintPlacingFinger.
  ///
  /// In fr, this message translates to:
  /// **'Placez votre doigt sur le lecteur…'**
  String get fprintPlacingFinger;

  /// No description provided for @fprintRetryScan.
  ///
  /// In fr, this message translates to:
  /// **'Veuillez réessayer.'**
  String get fprintRetryScan;

  /// No description provided for @fprintSwipeTooShort.
  ///
  /// In fr, this message translates to:
  /// **'Balayage trop court, réessayez.'**
  String get fprintSwipeTooShort;

  /// No description provided for @fprintNotCentered.
  ///
  /// In fr, this message translates to:
  /// **'Doigt mal centré, réessayez.'**
  String get fprintNotCentered;

  /// No description provided for @fprintRemoveAndRetry.
  ///
  /// In fr, this message translates to:
  /// **'Retirez votre doigt et réessayez.'**
  String get fprintRemoveAndRetry;

  /// No description provided for @fprintEnrollHint.
  ///
  /// In fr, this message translates to:
  /// **'Enregistrez une empreinte dans les paramètres système.'**
  String get fprintEnrollHint;

  /// No description provided for @fprintEnrollWhere.
  ///
  /// In fr, this message translates to:
  /// **'GNOME : Paramètres → Système → Utilisateurs → Empreinte\nKDE : Configuration du système → Empreinte digitale\nou en terminal : fprintd-enroll [-f doigt]'**
  String get fprintEnrollWhere;

  /// No description provided for @fprintRecheck.
  ///
  /// In fr, this message translates to:
  /// **'Revérifier'**
  String get fprintRecheck;

  /// No description provided for @strengthVeryWeak.
  ///
  /// In fr, this message translates to:
  /// **'Très faible'**
  String get strengthVeryWeak;

  /// No description provided for @strengthWeak.
  ///
  /// In fr, this message translates to:
  /// **'Faible'**
  String get strengthWeak;

  /// No description provided for @strengthOkay.
  ///
  /// In fr, this message translates to:
  /// **'Correct'**
  String get strengthOkay;

  /// No description provided for @strengthStrong.
  ///
  /// In fr, this message translates to:
  /// **'Fort'**
  String get strengthStrong;

  /// No description provided for @strengthVeryStrong.
  ///
  /// In fr, this message translates to:
  /// **'Très fort'**
  String get strengthVeryStrong;

  /// No description provided for @aboutTitle.
  ///
  /// In fr, this message translates to:
  /// **'À propos de MagicPassword'**
  String get aboutTitle;

  /// No description provided for @aboutPqc.
  ///
  /// In fr, this message translates to:
  /// **'Chiffrement post-quantique (PQC)'**
  String get aboutPqc;

  /// No description provided for @aboutLicense.
  ///
  /// In fr, this message translates to:
  /// **'Licence'**
  String get aboutLicense;

  /// No description provided for @licenseValue.
  ///
  /// In fr, this message translates to:
  /// **'GPL-3.0'**
  String get licenseValue;

  /// No description provided for @aboutLinks.
  ///
  /// In fr, this message translates to:
  /// **'Liens'**
  String get aboutLinks;

  /// No description provided for @aboutProject.
  ///
  /// In fr, this message translates to:
  /// **'Projet'**
  String get aboutProject;

  /// No description provided for @aboutProjectValue.
  ///
  /// In fr, this message translates to:
  /// **'GitHub'**
  String get aboutProjectValue;

  /// No description provided for @aboutPrivacy.
  ///
  /// In fr, this message translates to:
  /// **'Confidentialité'**
  String get aboutPrivacy;

  /// No description provided for @aboutPrivacyValue.
  ///
  /// In fr, this message translates to:
  /// **'Politique'**
  String get aboutPrivacyValue;

  /// No description provided for @syncConnect.
  ///
  /// In fr, this message translates to:
  /// **'Se connecter'**
  String get syncConnect;

  /// No description provided for @syncDisconnect.
  ///
  /// In fr, this message translates to:
  /// **'Se déconnecter'**
  String get syncDisconnect;

  /// No description provided for @syncPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe'**
  String get syncPassword;

  /// No description provided for @syncStatusOff.
  ///
  /// In fr, this message translates to:
  /// **'Désactivée'**
  String get syncStatusOff;

  /// No description provided for @syncLastSync.
  ///
  /// In fr, this message translates to:
  /// **'Dernière synchro'**
  String get syncLastSync;

  /// No description provided for @sync.
  ///
  /// In fr, this message translates to:
  /// **'Synchronisation'**
  String get sync;

  /// No description provided for @syncConnectHint.
  ///
  /// In fr, this message translates to:
  /// **'Synchronisez votre coffre sur un serveur (chiffré de bout en bout).'**
  String get syncConnectHint;

  /// No description provided for @recoverFromServerBtn.
  ///
  /// In fr, this message translates to:
  /// **'Récupérer un coffre existant'**
  String get recoverFromServerBtn;

  /// No description provided for @recoverDialogTitle.
  ///
  /// In fr, this message translates to:
  /// **'Récupérer depuis un serveur'**
  String get recoverDialogTitle;

  /// No description provided for @recoverBtn.
  ///
  /// In fr, this message translates to:
  /// **'Récupérer'**
  String get recoverBtn;

  /// No description provided for @recoverNote.
  ///
  /// In fr, this message translates to:
  /// **'Deux mots de passe distincts : celui du compte ouvre la session serveur ; le mot de passe maître chiffre le coffre (le serveur ne le voit jamais) et le déverrouille après récupération.'**
  String get recoverNote;

  /// No description provided for @recoverNoVault.
  ///
  /// In fr, this message translates to:
  /// **'Aucun coffre sur ce serveur. Vérifiez l\'adresse et le compte, ou créez un nouveau coffre.'**
  String get recoverNoVault;

  /// No description provided for @syncMasterPasswordNote.
  ///
  /// In fr, this message translates to:
  /// **'Deux mots de passe différents : celui du compte serveur (ci-dessus) sert à se connecter, le mot de passe maître sert à déverrouiller le coffre. Après la synchro, le coffre déverrouillé est celui du serveur : c\'est donc son mot de passe maître qui s\'applique, y compris s\'il a été changé depuis un autre appareil. Sans lui, le coffre est irrécupérable — même par le serveur.'**
  String get syncMasterPasswordNote;

  /// No description provided for @syncMasterPasswordNoteTitle.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe maître et serveur'**
  String get syncMasterPasswordNoteTitle;

  /// No description provided for @syncConnected.
  ///
  /// In fr, this message translates to:
  /// **'Connecté au serveur'**
  String get syncConnected;

  /// No description provided for @syncServerAddress.
  ///
  /// In fr, this message translates to:
  /// **'Adresse du serveur'**
  String get syncServerAddress;

  /// No description provided for @syncChangePassword.
  ///
  /// In fr, this message translates to:
  /// **'Changer le mot de passe du serveur'**
  String get syncChangePassword;

  /// No description provided for @syncChangePasswordHint.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe de connexion au serveur'**
  String get syncChangePasswordHint;

  /// No description provided for @syncCurrentPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe actuel'**
  String get syncCurrentPassword;

  /// No description provided for @syncServerNewer.
  ///
  /// In fr, this message translates to:
  /// **'Le serveur a des données plus récentes'**
  String get syncServerNewer;

  /// No description provided for @syncNow.
  ///
  /// In fr, this message translates to:
  /// **'Synchroniser maintenant'**
  String get syncNow;

  /// No description provided for @syncAuto.
  ///
  /// In fr, this message translates to:
  /// **'Synchro automatique'**
  String get syncAuto;

  /// No description provided for @syncAutoInterval.
  ///
  /// In fr, this message translates to:
  /// **'Intervalle de synchro'**
  String get syncAutoInterval;

  /// No description provided for @syncInProgress.
  ///
  /// In fr, this message translates to:
  /// **'Synchronisation en cours…'**
  String get syncInProgress;

  /// No description provided for @syncPulledNewer.
  ///
  /// In fr, this message translates to:
  /// **'Coffre mis à jour depuis le serveur'**
  String get syncPulledNewer;

  /// No description provided for @syncPushedLocal.
  ///
  /// In fr, this message translates to:
  /// **'Changements envoyés au serveur'**
  String get syncPushedLocal;

  /// No description provided for @syncUpToDate.
  ///
  /// In fr, this message translates to:
  /// **'Coffre déjà à jour'**
  String get syncUpToDate;

  /// No description provided for @syncEmail.
  ///
  /// In fr, this message translates to:
  /// **'E-mail'**
  String get syncEmail;

  /// No description provided for @syncCreateAccount.
  ///
  /// In fr, this message translates to:
  /// **'Créer un compte'**
  String get syncCreateAccount;

  /// No description provided for @syncRegistrationToken.
  ///
  /// In fr, this message translates to:
  /// **'Jeton d\'inscription'**
  String get syncRegistrationToken;

  /// No description provided for @syncRegistrationTokenHint.
  ///
  /// In fr, this message translates to:
  /// **'si le serveur l\'exige (REGISTRATION_TOKEN)'**
  String get syncRegistrationTokenHint;

  /// No description provided for @syncCheckingServer.
  ///
  /// In fr, this message translates to:
  /// **'Vérification du serveur…'**
  String get syncCheckingServer;

  /// No description provided for @syncServerOk.
  ///
  /// In fr, this message translates to:
  /// **'Serveur joignable'**
  String get syncServerOk;

  /// No description provided for @syncServerUnreachable.
  ///
  /// In fr, this message translates to:
  /// **'Serveur injoignable'**
  String get syncServerUnreachable;

  /// No description provided for @syncOffline.
  ///
  /// In fr, this message translates to:
  /// **'Hors ligne'**
  String get syncOffline;

  /// No description provided for @syncSessionExpired.
  ///
  /// In fr, this message translates to:
  /// **'Session expirée — touchez pour vous reconnecter.'**
  String get syncSessionExpired;

  /// No description provided for @syncReconnect.
  ///
  /// In fr, this message translates to:
  /// **'Se reconnecter'**
  String get syncReconnect;

  /// No description provided for @syncNeedReconnect.
  ///
  /// In fr, this message translates to:
  /// **'reconnexion requise'**
  String get syncNeedReconnect;

  /// No description provided for @syncReconnectHint.
  ///
  /// In fr, this message translates to:
  /// **'La session a expiré. Saisissez votre mot de passe pour vous reconnecter.'**
  String get syncReconnectHint;

  /// No description provided for @syncBiometric.
  ///
  /// In fr, this message translates to:
  /// **'Reconnexion par biométrie'**
  String get syncBiometric;

  /// No description provided for @syncBiometricHint.
  ///
  /// In fr, this message translates to:
  /// **'Renouveler la session par empreinte / Face ID au lieu de ressaisir le mot de passe du compte.'**
  String get syncBiometricHint;

  /// No description provided for @syncBiometricStore.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe du compte'**
  String get syncBiometricStore;

  /// No description provided for @syncBiometricStoreHint.
  ///
  /// In fr, this message translates to:
  /// **'Saisi une seule fois : il est enregistré dans le trousseau sécurisé de l\'appareil et relu après une authentification biométrique.'**
  String get syncBiometricStoreHint;

  /// No description provided for @syncBiometricReconnect.
  ///
  /// In fr, this message translates to:
  /// **'Reconnecter par biométrie'**
  String get syncBiometricReconnect;

  /// No description provided for @syncBiometricReason.
  ///
  /// In fr, this message translates to:
  /// **'Confirmez votre identité pour vous reconnecter au serveur'**
  String get syncBiometricReason;

  /// No description provided for @syncBiometricNoPassword.
  ///
  /// In fr, this message translates to:
  /// **'Aucun mot de passe enregistré : saisissez-le une fois pour l\'enregistrer.'**
  String get syncBiometricNoPassword;

  /// No description provided for @syncBiometricStale.
  ///
  /// In fr, this message translates to:
  /// **'Le mot de passe enregistré a été refusé (il a changé depuis un autre appareil) : saisissez-le à nouveau.'**
  String get syncBiometricStale;

  /// No description provided for @syncBiometricFailed.
  ///
  /// In fr, this message translates to:
  /// **'Biométrie refusée.'**
  String get syncBiometricFailed;

  /// No description provided for @syncBiometricStoreFailed.
  ///
  /// In fr, this message translates to:
  /// **'Impossible d\'enregistrer le mot de passe dans le trousseau de l\'appareil.'**
  String get syncBiometricStoreFailed;

  /// No description provided for @syncDeleteAccount.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer le compte'**
  String get syncDeleteAccount;

  /// No description provided for @syncDeleteAccountHint.
  ///
  /// In fr, this message translates to:
  /// **'Supprime le compte et le coffre stocké sur le serveur.'**
  String get syncDeleteAccountHint;

  /// No description provided for @syncDeleteAccountConfirm.
  ///
  /// In fr, this message translates to:
  /// **'Supprimer définitivement le compte et le coffre stocké sur le serveur ? Cette action est irréversible.'**
  String get syncDeleteAccountConfirm;

  /// No description provided for @syncAccountDeleted.
  ///
  /// In fr, this message translates to:
  /// **'Compte supprimé du serveur'**
  String get syncAccountDeleted;

  /// No description provided for @breachCheck.
  ///
  /// In fr, this message translates to:
  /// **'Vérification des fuites (Have I Been Pwned)'**
  String get breachCheck;

  /// No description provided for @breachCheckHint.
  ///
  /// In fr, this message translates to:
  /// **'Compare vos mots de passe à la base « Pwned Passwords » en k-anonymat : seuls les 5 premiers caractères du hachage SHA-1 quittent l\'appareil — jamais le mot de passe lui-même. Ajoute le filtre « Compromis » au coffre.'**
  String get breachCheckHint;

  /// No description provided for @filterBreached.
  ///
  /// In fr, this message translates to:
  /// **'Compromis'**
  String get filterBreached;

  /// No description provided for @breachScanFailed.
  ///
  /// In fr, this message translates to:
  /// **'Vérification des fuites impossible (réseau).'**
  String get breachScanFailed;

  /// No description provided for @breachScanFailedHint.
  ///
  /// In fr, this message translates to:
  /// **'Vérifiez votre connexion, puis réessayez.'**
  String get breachScanFailedHint;

  /// No description provided for @breachScanning.
  ///
  /// In fr, this message translates to:
  /// **'Recherche des fuites en cours…'**
  String get breachScanning;

  /// No description provided for @breachScanningHint.
  ///
  /// In fr, this message translates to:
  /// **'Les résultats s\'affichent au fur et à mesure.'**
  String get breachScanningHint;

  /// No description provided for @vaultHistory.
  ///
  /// In fr, this message translates to:
  /// **'Historique du coffre'**
  String get vaultHistory;

  /// No description provided for @vaultHistoryHint.
  ///
  /// In fr, this message translates to:
  /// **'Versions précédentes conservées sur le serveur, restaurables une par une.'**
  String get vaultHistoryHint;

  /// No description provided for @vaultHistoryEmpty.
  ///
  /// In fr, this message translates to:
  /// **'Aucune version stockée pour l\'instant.'**
  String get vaultHistoryEmpty;

  /// No description provided for @vaultHistoryUnsupported.
  ///
  /// In fr, this message translates to:
  /// **'Ce serveur ne prend pas en charge l\'historique du coffre.'**
  String get vaultHistoryUnsupported;

  /// No description provided for @vaultHistoryRestore.
  ///
  /// In fr, this message translates to:
  /// **'Restaurer'**
  String get vaultHistoryRestore;

  /// No description provided for @vaultHistoryRestoreConfirm.
  ///
  /// In fr, this message translates to:
  /// **'Restaurer la version {version} ? Le coffre courant (serveur et appareils) sera remplacé par cette version.'**
  String vaultHistoryRestoreConfirm(int version);

  /// No description provided for @vaultHistoryRestored.
  ///
  /// In fr, this message translates to:
  /// **'Version restaurée'**
  String get vaultHistoryRestored;

  /// No description provided for @vaultHistoryRestoreFailed.
  ///
  /// In fr, this message translates to:
  /// **'Restauration impossible.'**
  String get vaultHistoryRestoreFailed;

  /// No description provided for @devices.
  ///
  /// In fr, this message translates to:
  /// **'Appareils'**
  String get devices;

  /// No description provided for @yourDevices.
  ///
  /// In fr, this message translates to:
  /// **'Vos appareils'**
  String get yourDevices;

  /// No description provided for @yourDevicesHint.
  ///
  /// In fr, this message translates to:
  /// **'Sessions connectées à votre compte de synchronisation.'**
  String get yourDevicesHint;

  /// No description provided for @deviceCurrent.
  ///
  /// In fr, this message translates to:
  /// **'Cet appareil'**
  String get deviceCurrent;

  /// No description provided for @deviceUnknown.
  ///
  /// In fr, this message translates to:
  /// **'Appareil'**
  String get deviceUnknown;

  /// No description provided for @deviceRevoke.
  ///
  /// In fr, this message translates to:
  /// **'Révoquer'**
  String get deviceRevoke;

  /// No description provided for @deviceRevokeConfirm.
  ///
  /// In fr, this message translates to:
  /// **'Révoquer la session « {label} » ? Cet appareil sera déconnecté.'**
  String deviceRevokeConfirm(String label);

  /// No description provided for @deviceRevoked.
  ///
  /// In fr, this message translates to:
  /// **'Session révoquée'**
  String get deviceRevoked;

  /// No description provided for @deviceAlreadyRevoked.
  ///
  /// In fr, this message translates to:
  /// **'Session déjà révoquée.'**
  String get deviceAlreadyRevoked;

  /// No description provided for @deviceRename.
  ///
  /// In fr, this message translates to:
  /// **'Renommer'**
  String get deviceRename;

  /// No description provided for @deviceRenameHint.
  ///
  /// In fr, this message translates to:
  /// **'Donnez un nom à cet appareil pour l\'identifier plus tard.'**
  String get deviceRenameHint;

  /// No description provided for @deviceRenamed.
  ///
  /// In fr, this message translates to:
  /// **'Appareil renommé'**
  String get deviceRenamed;

  /// No description provided for @devicesUnsupported.
  ///
  /// In fr, this message translates to:
  /// **'Ce serveur ne prend pas en charge la gestion des sessions.'**
  String get devicesUnsupported;

  /// No description provided for @changePassword.
  ///
  /// In fr, this message translates to:
  /// **'Changer le mot de passe'**
  String get changePassword;

  /// No description provided for @changePasswordHint.
  ///
  /// In fr, this message translates to:
  /// **'Modifier le mot de passe maître du coffre'**
  String get changePasswordHint;

  /// No description provided for @newPassword.
  ///
  /// In fr, this message translates to:
  /// **'Nouveau mot de passe'**
  String get newPassword;

  /// No description provided for @confirmNewPassword.
  ///
  /// In fr, this message translates to:
  /// **'Confirmer le nouveau mot de passe'**
  String get confirmNewPassword;

  /// No description provided for @passwordChanged.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe modifié'**
  String get passwordChanged;

  /// No description provided for @vaultErrorMissing.
  ///
  /// In fr, this message translates to:
  /// **'Aucun coffre trouvé.'**
  String get vaultErrorMissing;

  /// No description provided for @vaultErrorWrongPassword.
  ///
  /// In fr, this message translates to:
  /// **'Mot de passe incorrect.'**
  String get vaultErrorWrongPassword;

  /// No description provided for @vaultErrorCorrupt.
  ///
  /// In fr, this message translates to:
  /// **'Coffre corrompu.'**
  String get vaultErrorCorrupt;

  /// No description provided for @vaultErrorCreateFailed.
  ///
  /// In fr, this message translates to:
  /// **'Échec de la création du coffre.'**
  String get vaultErrorCreateFailed;

  /// No description provided for @vaultErrorOpenFailed.
  ///
  /// In fr, this message translates to:
  /// **'Échec de l’ouverture du coffre.'**
  String get vaultErrorOpenFailed;

  /// No description provided for @vaultErrorSaveFailed.
  ///
  /// In fr, this message translates to:
  /// **'Échec de la sauvegarde du coffre.'**
  String get vaultErrorSaveFailed;

  /// No description provided for @vaultErrorChangePasswordFailed.
  ///
  /// In fr, this message translates to:
  /// **'Échec du changement de mot de passe.'**
  String get vaultErrorChangePasswordFailed;

  /// No description provided for @vaultErrorWithDetail.
  ///
  /// In fr, this message translates to:
  /// **'{message} ({detail})'**
  String vaultErrorWithDetail(String message, String detail);

  /// No description provided for @groupsTitle.
  ///
  /// In fr, this message translates to:
  /// **'Groupes de partage'**
  String get groupsTitle;

  /// No description provided for @groupsTab.
  ///
  /// In fr, this message translates to:
  /// **'Groupes'**
  String get groupsTab;

  /// No description provided for @groupsHint.
  ///
  /// In fr, this message translates to:
  /// **'Un groupe est un coffre KDBX partagé : la clé arrive par QR et ne transite jamais par le serveur.'**
  String get groupsHint;

  /// No description provided for @groupsEmpty.
  ///
  /// In fr, this message translates to:
  /// **'Aucun groupe pour l\'instant.'**
  String get groupsEmpty;

  /// No description provided for @groupCreate.
  ///
  /// In fr, this message translates to:
  /// **'Créer un groupe'**
  String get groupCreate;

  /// No description provided for @groupCreateHint.
  ///
  /// In fr, this message translates to:
  /// **'Le groupe est créé sur le serveur de sync ; vous en êtes propriétaire.'**
  String get groupCreateHint;

  /// No description provided for @groupNameLabel.
  ///
  /// In fr, this message translates to:
  /// **'Nom du groupe'**
  String get groupNameLabel;

  /// No description provided for @groupJoin.
  ///
  /// In fr, this message translates to:
  /// **'Rejoindre un groupe'**
  String get groupJoin;

  /// No description provided for @groupJoinHint.
  ///
  /// In fr, this message translates to:
  /// **'Scannez le QR du propriétaire, ou collez le code de partage.'**
  String get groupJoinHint;

  /// No description provided for @groupJoinHintPaste.
  ///
  /// In fr, this message translates to:
  /// **'Collez le code de partage fourni par le propriétaire du groupe.'**
  String get groupJoinHintPaste;

  /// No description provided for @groupScanQr.
  ///
  /// In fr, this message translates to:
  /// **'Scanner un QR code'**
  String get groupScanQr;

  /// No description provided for @groupScanHint.
  ///
  /// In fr, this message translates to:
  /// **'Visez le QR code affiché sur le téléphone du propriétaire.'**
  String get groupScanHint;

  /// No description provided for @groupCodeLabel.
  ///
  /// In fr, this message translates to:
  /// **'Code de partage'**
  String get groupCodeLabel;

  /// No description provided for @groupCodeInvalid.
  ///
  /// In fr, this message translates to:
  /// **'Code illisible.'**
  String get groupCodeInvalid;

  /// No description provided for @groupJoinAction.
  ///
  /// In fr, this message translates to:
  /// **'Rejoindre'**
  String get groupJoinAction;

  /// No description provided for @groupLeave.
  ///
  /// In fr, this message translates to:
  /// **'Quitter le groupe'**
  String get groupLeave;

  /// No description provided for @groupLeaveConfirm.
  ///
  /// In fr, this message translates to:
  /// **'Le groupe reste pour les autres membres ; votre copie locale de la clé sera oubliée.'**
  String get groupLeaveConfirm;

  /// No description provided for @groupMembers.
  ///
  /// In fr, this message translates to:
  /// **'Membres'**
  String get groupMembers;

  /// No description provided for @groupRoleOwner.
  ///
  /// In fr, this message translates to:
  /// **'propriétaire'**
  String get groupRoleOwner;

  /// No description provided for @groupRoleMember.
  ///
  /// In fr, this message translates to:
  /// **'membre'**
  String get groupRoleMember;

  /// No description provided for @groupAddMember.
  ///
  /// In fr, this message translates to:
  /// **'Ajouter un membre'**
  String get groupAddMember;

  /// No description provided for @groupAddMemberHint.
  ///
  /// In fr, this message translates to:
  /// **'Le compte doit déjà exister sur le serveur de sync.'**
  String get groupAddMemberHint;

  /// No description provided for @groupEmailLabel.
  ///
  /// In fr, this message translates to:
  /// **'Adresse e-mail'**
  String get groupEmailLabel;

  /// No description provided for @groupRevoke.
  ///
  /// In fr, this message translates to:
  /// **'Révoquer'**
  String get groupRevoke;

  /// No description provided for @groupRevokeConfirm.
  ///
  /// In fr, this message translates to:
  /// **'Le membre est retiré et la clé tourne : les autres membres devront scanner le nouveau QR.'**
  String get groupRevokeConfirm;

  /// No description provided for @groupShareQr.
  ///
  /// In fr, this message translates to:
  /// **'QR de partage'**
  String get groupShareQr;

  /// No description provided for @groupShareQrHint.
  ///
  /// In fr, this message translates to:
  /// **'À transmettre aux membres — jamais au serveur.'**
  String get groupShareQrHint;

  /// No description provided for @qrEnlarge.
  ///
  /// In fr, this message translates to:
  /// **'Agrandir'**
  String get qrEnlarge;

  /// No description provided for @groupNoKey.
  ///
  /// In fr, this message translates to:
  /// **'Aucune clé pour ce groupe : scannez le QR du propriétaire.'**
  String get groupNoKey;

  /// No description provided for @groupEntriesEmpty.
  ///
  /// In fr, this message translates to:
  /// **'Aucune entrée dans ce groupe.'**
  String get groupEntriesEmpty;

  /// No description provided for @groupUnshare.
  ///
  /// In fr, this message translates to:
  /// **'Retirer du groupe'**
  String get groupUnshare;

  /// No description provided for @groupUnshareMsg.
  ///
  /// In fr, this message translates to:
  /// **'« {title} » est retirée du groupe pour tous les membres. Votre entrée personnelle n\'est pas touchée.'**
  String groupUnshareMsg(String title);

  /// No description provided for @groupUnshared.
  ///
  /// In fr, this message translates to:
  /// **'Retirée du groupe.'**
  String get groupUnshared;

  /// No description provided for @groupKeyRotated.
  ///
  /// In fr, this message translates to:
  /// **'La clé du groupe a changé (un membre a été révoqué) : scannez le nouveau QR.'**
  String get groupKeyRotated;

  /// No description provided for @groupErrNotConnected.
  ///
  /// In fr, this message translates to:
  /// **'Connectez le serveur de sync (Réglages → Sync) pour utiliser les groupes.'**
  String get groupErrNotConnected;

  /// No description provided for @groupErrNotMember.
  ///
  /// In fr, this message translates to:
  /// **'Votre compte n\'est pas encore membre : le propriétaire doit d\'abord l\'ajouter.'**
  String get groupErrNotMember;

  /// No description provided for @groupErrNetwork.
  ///
  /// In fr, this message translates to:
  /// **'Serveur injoignable.'**
  String get groupErrNetwork;

  /// No description provided for @groupErrServer.
  ///
  /// In fr, this message translates to:
  /// **'Le serveur a refusé l\'opération.'**
  String get groupErrServer;

  /// No description provided for @groupErrOffline.
  ///
  /// In fr, this message translates to:
  /// **'Hors ligne — cette action nécessite le serveur.'**
  String get groupErrOffline;

  /// No description provided for @groupErrNoCache.
  ///
  /// In fr, this message translates to:
  /// **'Aucune copie locale de ce groupe : connectez-vous au serveur pour le télécharger.'**
  String get groupErrNoCache;

  /// No description provided for @groupOfflineList.
  ///
  /// In fr, this message translates to:
  /// **'Hors ligne — liste du {date}.'**
  String groupOfflineList(String date);

  /// No description provided for @groupOfflineReadonly.
  ///
  /// In fr, this message translates to:
  /// **'Hors ligne — lecture seule (copie locale du {date}).'**
  String groupOfflineReadonly(String date);

  /// No description provided for @groupMembersOffline.
  ///
  /// In fr, this message translates to:
  /// **'La liste des membres est indisponible hors ligne.'**
  String get groupMembersOffline;

  /// No description provided for @groupErrWrongKey.
  ///
  /// In fr, this message translates to:
  /// **'La clé ne déchiffre pas ce groupe : scannez à nouveau le QR.'**
  String get groupErrWrongKey;

  /// No description provided for @groupConflictReloaded.
  ///
  /// In fr, this message translates to:
  /// **'Le groupe a été modifié ailleurs : la version la plus récente a été chargée.'**
  String get groupConflictReloaded;

  /// No description provided for @groupNoGroupsForShare.
  ///
  /// In fr, this message translates to:
  /// **'Créez ou rejoignez d\'abord un groupe.'**
  String get groupNoGroupsForShare;

  /// No description provided for @shareInGroup.
  ///
  /// In fr, this message translates to:
  /// **'Partager dans un groupe…'**
  String get shareInGroup;

  /// No description provided for @shareInGroupTotpWarning.
  ///
  /// In fr, this message translates to:
  /// **'Cette entrée contient un code TOTP : il sera copié tel quel dans le groupe.'**
  String get shareInGroupTotpWarning;

  /// No description provided for @groupSharedIn.
  ///
  /// In fr, this message translates to:
  /// **'Partagé dans « {name} ».'**
  String groupSharedIn(String name);

  /// No description provided for @groupErrNoBlob.
  ///
  /// In fr, this message translates to:
  /// **'Le coffre du groupe n\'a pas encore été créé (création interrompue).'**
  String get groupErrNoBlob;

  /// No description provided for @retry.
  ///
  /// In fr, this message translates to:
  /// **'Réessayer'**
  String get retry;

  /// No description provided for @groupJoined.
  ///
  /// In fr, this message translates to:
  /// **'Groupe rejoint.'**
  String get groupJoined;

  /// No description provided for @groupCreated.
  ///
  /// In fr, this message translates to:
  /// **'Groupe « {name} » créé — affichez son QR pour inviter des membres.'**
  String groupCreated(String name);

  /// No description provided for @groupMemberAdded.
  ///
  /// In fr, this message translates to:
  /// **'Membre ajouté.'**
  String get groupMemberAdded;
}

class _AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) =>
      <String>['de', 'en', 'fr'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'de':
      return AppLocalizationsDe();
    case 'en':
      return AppLocalizationsEn();
    case 'fr':
      return AppLocalizationsFr();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
