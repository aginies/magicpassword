// Fichier GÉNÉRÉ par `flutter gen-l10n` — ne jamais l'éditer à la main.
// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for German (`de`).
class AppLocalizationsDe extends AppLocalizations {
  AppLocalizationsDe([String locale = 'de']) : super(locale);

  @override
  String get appName => 'MagicPassword';

  @override
  String get vault => 'Tresor';

  @override
  String get newEntry => 'Neuer Eintrag';

  @override
  String get addFromQr => 'Aus 2FA-QR-Code hinzufügen';

  @override
  String get scanOtpQr => '2FA-QR-Code scannen';

  @override
  String get otpQrInvalid =>
      'Dieser QR-Code ist keine gültige 2FA-URI (otpauth://).';

  @override
  String get searchHint => 'Suchen…';

  @override
  String filterAllCount(int count) {
    return 'Alle ($count)';
  }

  @override
  String filterFilteredCount(int count) {
    return 'Gefiltert ($count)';
  }

  @override
  String get filterFavorites => 'Favoriten';

  @override
  String filterReusedCount(int count) {
    return 'Wiederverwendet ($count)';
  }

  @override
  String reusedGroup(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Passwort von $count Einträgen geteilt',
      one: 'Passwort von 1 Eintrag geteilt',
    );
    return '$_temp0';
  }

  @override
  String get filterTag => 'Tag';

  @override
  String get filterType => 'Nach Typ filtern';

  @override
  String get filterTypeAll => 'Alle Typen';

  @override
  String get emptyNoResults => 'Keine Ergebnisse';

  @override
  String get emptyNoResultsHint =>
      'Versuchen Sie einen anderen Begriff oder Filter.';

  @override
  String get emptyVault => 'Leerer Tresor';

  @override
  String get emptyVaultHint =>
      'Tippen Sie auf „Neuer Eintrag“, um zu beginnen.';

  @override
  String get lock => 'Sperren';

  @override
  String get unlock => 'Entsperren';

  @override
  String get favorite => 'Favorit';

  @override
  String get addFavorite => 'Zu Favoriten hinzufügen';

  @override
  String get removeFavorite => 'Aus Favoriten entfernen';

  @override
  String get noTitle => '(ohne Titel)';

  @override
  String get required => 'Erforderlich';

  @override
  String get cancel => 'Abbrechen';

  @override
  String get delete => 'Löschen';

  @override
  String get duplicate => 'Duplizieren';

  @override
  String get entryDuplicated => 'Eintrag dupliziert';

  @override
  String get titleCopySuffix => '(Kopie)';

  @override
  String entryDeleted(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Einträge gelöscht',
      one: 'Eintrag gelöscht',
    );
    return '$_temp0';
  }

  @override
  String get edit => 'Bearbeiten';

  @override
  String get copy => 'Kopieren';

  @override
  String copied(Object label) {
    return '$label kopiert';
  }

  @override
  String get openInBrowser => 'Im Browser öffnen';

  @override
  String get openInBrowserFailed => 'Browser konnte nicht geöffnet werden.';

  @override
  String get show => 'Anzeigen';

  @override
  String get hide => 'Ausblenden';

  @override
  String get about => 'Über';

  @override
  String get settings => 'Einstellungen';

  @override
  String get appearance => 'Aussehen';

  @override
  String get theme => 'Design';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Hell';

  @override
  String get themeDark => 'Dunkel';

  @override
  String get themeAmoled => 'AMOLED-Dunkel';

  @override
  String get language => 'Sprache';

  @override
  String get languageSystem => 'System';

  @override
  String get languageFrench => 'Français';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageGerman => 'Deutsch';

  @override
  String get textSize => 'Textgröße';

  @override
  String get textSizeHint =>
      'Vergrößert oder verkleinert den gesamten Text der App, zusätzlich zur Systemeinstellung.';

  @override
  String get textSizeDecrease => 'Text verkleinern';

  @override
  String get textSizeIncrease => 'Text vergrößern';

  @override
  String get security => 'Sicherheit';

  @override
  String get biometric => 'Biometrie';

  @override
  String get biometricHint => 'Entsperren per Fingerabdruck / Face ID';

  @override
  String get biometricUnavailable => 'Auf diesem Gerät nicht verfügbar';

  @override
  String get autoLock => 'Auto-Sperre';

  @override
  String get never => 'Nie';

  @override
  String minutes(int m) {
    return '$m Min';
  }

  @override
  String get kemHybrid => 'Hybrider KEM';

  @override
  String get kemValue => 'ML-KEM-768 + X25519';

  @override
  String get atRest => 'Verschlüsselung im Ruhezustand';

  @override
  String get atRestValue => 'AES-256-GCM';

  @override
  String get kdf => 'KDF';

  @override
  String get kdfValue => 'Argon2d';

  @override
  String get format => 'Format';

  @override
  String get formatValue => 'KDBX4 (MPQ1-Hülle)';

  @override
  String get data => 'Daten';

  @override
  String get importExport => 'Import/Export';

  @override
  String get exportData => 'In einen Browser exportieren (CSV)';

  @override
  String get exportDataHint =>
      'Chrome-Format — importierbar in Chrome, Edge, Brave, Firefox und Safari.';

  @override
  String get exportTitle => 'In einen Browser exportieren';

  @override
  String get exportWarning =>
      'Die CSV enthält die Passwörter im Klartext. Importiere sie im Browser und lösche sie danach.';

  @override
  String get exportAction => 'Exportieren';

  @override
  String exportDone(Object path) {
    return 'CSV geschrieben nach $path';
  }

  @override
  String get exportCancelled => 'Export abgebrochen';

  @override
  String exportError(Object detail) {
    return 'Export fehlgeschlagen: $detail';
  }

  @override
  String get exportNothing => 'Der Tresor ist leer: nichts zu exportieren.';

  @override
  String exportSkippedGnupg(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count GnuPG-Einträge werden nicht exportiert',
      one: '1 GnuPG-Eintrag wird nicht exportiert',
    );
    return '$_temp0 (Schlüssel verlassen den Tresor niemals im Klartext).';
  }

  @override
  String exportWithheldPasskey(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Passkeys werden nicht exportiert',
      one: '1 Passkey wird nicht exportiert',
    );
    return '$_temp0 (der private Schlüssel eines Passkeys *ist* die Anmeldungsangabe: die Einträge werden exportiert, ohne ihr Passkey).';
  }

  @override
  String get vaultSize => 'Tresorgroesse';

  @override
  String vaultSizeDetail(String used, String remaining, String limit) {
    return '$used belegt — $remaining frei (Sync-Limit: $limit).';
  }

  @override
  String get importData => 'Aus einem Browser importieren';

  @override
  String get importDataHint =>
      'Chrome, Edge, Brave, Firefox, Safari, KeePass (CSV).';

  @override
  String get importTitle => 'Passwörter importieren';

  @override
  String get importIntro =>
      'Die CSV des Browsers wird auf dem Gerät gelesen und dann mit dem Tresor zusammengeführt. Nichts geht über das Netz.';

  @override
  String get importHowTo =>
      'Browser: Einstellungen → Passwörter → Als CSV exportieren. Lösche die Datei danach: sie ist im Klartext.';

  @override
  String get importChooseFile => 'CSV-Datei wählen…';

  @override
  String get importChangeFile => 'Datei wechseln';

  @override
  String importFileSummary(Object name, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Zeilen',
      one: '1 Zeile',
    );
    return '$name · $_temp0';
  }

  @override
  String get importFormatGeneric =>
      'Andere (Spalten url / Benutzer / Passwort)';

  @override
  String importAdd(int count) {
    return '$count hinzufügen';
  }

  @override
  String importDuplicate(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Duplikate',
      one: '1 Duplikat',
    );
    return '$_temp0';
  }

  @override
  String importConflict(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Konflikte',
      one: '1 Konflikt',
    );
    return '$_temp0';
  }

  @override
  String importSkipped(int count) {
    return '$count übersprungen';
  }

  @override
  String get importSkippedHint =>
      'Leere Zeilen oder Zeilen ohne verwertbaren Inhalt.';

  @override
  String get importConflictHint =>
      'Gleiches Konto, anderes Passwort: wenn angehakt, wird die Zeile ein eigener Eintrag — nichts wird überschrieben.';

  @override
  String get importTargetGroup => 'Zielgruppe';

  @override
  String importGroupDefault(Object date) {
    return 'Browser-Import $date';
  }

  @override
  String get importSelectAll => 'Alle auswählen';

  @override
  String importSelected(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ausgewählt',
      one: '1 ausgewählt',
    );
    return '$_temp0';
  }

  @override
  String importAction(int count) {
    return '$count importieren';
  }

  @override
  String importDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Einträge importiert',
      one: '1 Eintrag importiert',
    );
    return '$_temp0';
  }

  @override
  String importError(Object detail) {
    return 'Datei unlesbar: $detail';
  }

  @override
  String get kdbxImportTitle => 'KDBX-Datei importieren';

  @override
  String get kdbxImportHint =>
      'Liest einen KeePassXC-/KeePass-Export (.kdbx) oder einen MagicPassword-Coffer (.kdbx) auf diesem Gerät und fügt ihn verlustfrei zusammen: typisierte Felder (Karte, Identität, GnuPG, Passkey), eigene Felder und Favoriten bleiben erhalten. Nichts verlässt das Gerät.';

  @override
  String get kdbxImportPick => 'KDBX-Datei wählen…';

  @override
  String get kdbxImportChangeFile => 'Datei ändern';

  @override
  String get kdbxImportPassword => 'Dateikennwort';

  @override
  String get kdbxImportParse => 'Datei lesen';

  @override
  String get kdbxImportWrongPassword =>
      'Falsches Kennwort (oder unlesbare Hülle).';

  @override
  String kdbxImportError(String detail) {
    return 'Import fehlgeschlagen: $detail';
  }

  @override
  String kdbxImportSummary(String name, int adds, int dups, int conf) {
    String _temp0 = intl.Intl.pluralLogic(
      adds,
      locale: localeName,
      other: '$adds neue Einträge',
      one: '1 neuer Eintrag',
    );
    String _temp1 = intl.Intl.pluralLogic(
      dups,
      locale: localeName,
      other: '$dups Duplikate',
      one: '1 Duplikat',
    );
    String _temp2 = intl.Intl.pluralLogic(
      conf,
      locale: localeName,
      other: '$conf Konflikte',
      one: '1 Konflikt',
    );
    return '$name · $_temp0 · $_temp1 · $_temp2';
  }

  @override
  String get attachmentsSection => 'Anhänge';

  @override
  String get attachmentAdd => 'Datei hinzufügen';

  @override
  String attachmentAddError(String detail) {
    return 'Datei konnte nicht hinzugefügt werden: $detail';
  }

  @override
  String get attachmentSave => 'Auf Datenträger speichern';

  @override
  String attachmentSaved(String path) {
    return 'Anhang gespeichert: $path';
  }

  @override
  String get attachmentSaveCancelled => 'Speichern abgebrochen';

  @override
  String attachmentSaveError(String detail) {
    return 'Anhang konnte nicht gespeichert werden: $detail';
  }

  @override
  String get attachmentRemove => 'Entfernen';

  @override
  String get attachmentRemoveTitle => 'Anhang entfernen';

  @override
  String attachmentRemoveConfirm(String name) {
    return '„$name“ aus diesem Eintrag entfernen? Die Datei wird nur aus dem Coffer entfernt, nicht von einem Datenträger.';
  }

  @override
  String get attachmentView => 'Bild anzeigen';

  @override
  String get attachmentViewText => 'Text anzeigen';

  @override
  String attachmentTooLarge(String name, String size, String limit) {
    return '„$name“ ($size) überschreitet die maximale Größe pro Anhang ($limit).';
  }

  @override
  String attachmentVaultLimit(String name, String size, String limit) {
    return 'Das Hinzufügen von „$name“ ($size) würde die Synchronisierungsgrenze des Tresors ($limit) überschreiten. Entfernen Sie zuerst andere Anhänge.';
  }

  @override
  String kdbxImportVaultLimit(String size, String limit) {
    return 'Import nicht möglich: Die Anhänge der Datei ($size) würden die Synchronisierungsgrenze des Tresors ($limit) überschreiten.';
  }

  @override
  String get exportKdbx =>
      'Coffer exportieren (verschlüsseltes Backup, .mpvault)';

  @override
  String get exportKdbxHint =>
      'Vollständiges verschlüsseltes Backup (MagicPassword-Format, kein standard-KDBX): öffnet sich mit Ihrem Hauptschlüssel wieder.';

  @override
  String exportKdbxDone(String path) {
    return 'Coffer exportiert nach $path';
  }

  @override
  String get author => 'Autor';

  @override
  String get typeWeb => 'Web';

  @override
  String get typeCard => 'Karte';

  @override
  String get typeIdentity => 'Identität';

  @override
  String get typeBankAccount => 'Bankkonto';

  @override
  String get typeServer => 'Server';

  @override
  String get typeDatabase => 'Datenbank';

  @override
  String get typeApiKey => 'API-Schlüssel';

  @override
  String get typeGnupg => 'GnuPG-Schlüssel';

  @override
  String get typeOther => 'Sonstiges';

  @override
  String get typeField => 'Typ';

  @override
  String get shareTitle => 'Teilen';

  @override
  String get shareSend => 'Senden';

  @override
  String get shareReceive => 'Empfangen';

  @override
  String get shareSecretChoice => 'Zu teilendes Geheimnis';

  @override
  String get shareSecretPassword => 'Passwort';

  @override
  String get shareSecretOtp => 'TOTP-URI';

  @override
  String get shareSecretApiKey => 'API-Schlüssel';

  @override
  String get shareScanRecipientKey => 'Schlüssel des Empfängers scannen';

  @override
  String get shareRecipientKeyHint =>
      'Der Empfänger zeigt zuerst seinen öffentlichen Schlüssel (Modus « Empfangen »).';

  @override
  String get shareSealedQr => 'QR zum Scannen für den Empfänger';

  @override
  String get shareSealedHint =>
      'Der Empfänger scannt diesen QR (Modus « Empfangen »), um das Geheimnis zu erhalten.';

  @override
  String get shareMyKeyQr => 'Ihr öffentlicher Schlüssel';

  @override
  String get shareMyKeyHint =>
      'Der Absender scannt diesen QR, dann senden Sie den verschlüsselten QR.';

  @override
  String get shareScanSenderQr => 'Verschlüsselten QR des Absenders scannen';

  @override
  String get shareReceivedSecret => 'Empfangenes Geheimnis';

  @override
  String get shareScan => 'Scannen';

  @override
  String get torchToggle => 'Lampe';

  @override
  String get close => 'Schließen';

  @override
  String get sharePaste => 'Einfügen';

  @override
  String get sharePasteHint => 'QR-Inhalt (base64)';

  @override
  String get shareErrorInvalid => 'Ungültiger QR';

  @override
  String get shareErrorDecrypt =>
      'Entschlüsselung fehlgeschlagen (falscher Schlüssel?)';

  @override
  String get shareNothing => 'Nichts zu teilen (kein Passwort oder TOTP).';

  @override
  String get titleField => 'Titel *';

  @override
  String get urlField => 'URL';

  @override
  String get usernameField => 'Benutzername';

  @override
  String get passwordField => 'Passwort';

  @override
  String get apiKey => 'API-Schlüssel';

  @override
  String get passkeySection => 'Passkey';

  @override
  String get passkeyBadge => 'Eintrag mit Passkey';

  @override
  String get passkeyRelyingParty => 'Anbieter (Relying Party)';

  @override
  String get passkeyUsername => 'Passkey-Benutzername';

  @override
  String get passkeyCredentialId => 'Credential-ID';

  @override
  String get passkeyUserHandle => 'User-Handle';

  @override
  String get passkeyPrivateKey => 'Privater Schlüssel';

  @override
  String get passkeyPrivateKeyStored => 'im Tresor gespeichert (verschlüsselt)';

  @override
  String get passkeyAdd => 'Passkey hinzufügen';

  @override
  String get passkeyRemove => 'Passkey entfernen';

  @override
  String get gnupgSection => 'GnuPG-Schlüssel';

  @override
  String get gnupgPublicKey => 'Öffentlicher Schlüssel';

  @override
  String get gnupgPrivateKey => 'Privater Schlüssel';

  @override
  String get gnupgPublicKeyStored => 'ASCII-Panzerblock (nicht geheim)';

  @override
  String get gnupgPassphrase => 'Passphrase';

  @override
  String get gnupgFingerprint => 'Fingerabdruck';

  @override
  String get gnupgImportFile => 'Aus Datei importieren…';

  @override
  String get gnupgImportPublic => 'Öffentlicher Schlüssel importiert';

  @override
  String get gnupgImportPrivate => 'Privater Schlüssel importiert';

  @override
  String get gnupgImportBoth =>
      'Öffentlicher und privater Schlüssel importiert';

  @override
  String gnupgImportError(Object detail) {
    return 'Datei nicht erkannt: $detail';
  }

  @override
  String get gnupgPrivateStored => 'im Tresor gespeichert (verschlüsselt)';

  @override
  String get gnupgSameVaultWarning =>
      'Privater Schlüssel und Passphrase liegen im gleichen Tresor: wer den Tresor öffnet, erhält beides.';

  @override
  String get generate => 'Generieren';

  @override
  String get generateOverwriteTitle => 'Passwort ersetzen?';

  @override
  String get generateOverwriteMessage =>
      'Das aktuelle Passwort wird durch ein generiertes Passwort ersetzt.';

  @override
  String chars(int length) {
    return '$length Zeichen';
  }

  @override
  String get genLower => 'Kleinbuchstaben';

  @override
  String get genUpper => 'Großbuchstaben';

  @override
  String get genDigits => 'Ziffern';

  @override
  String get genSymbols => 'Symbole';

  @override
  String get cardSection => 'Kreditkarte';

  @override
  String get cardName => 'Karteninhaber';

  @override
  String get cardNumber => 'Nummer';

  @override
  String get cardExpiry => 'Gültig bis';

  @override
  String get cardCvv => 'CVV';

  @override
  String get cardBank => 'Bank';

  @override
  String get cardType => 'Typ';

  @override
  String get identitySection => 'Identität';

  @override
  String get fullName => 'Vollständiger Name';

  @override
  String get firstName => 'Vorname';

  @override
  String get lastName => 'Nachname';

  @override
  String get jobTitle => 'Position';

  @override
  String get organization => 'Organisation';

  @override
  String get email => 'E-Mail';

  @override
  String get phone => 'Telefon';

  @override
  String get street => 'Straße';

  @override
  String get city => 'Stadt';

  @override
  String get zip => 'Postleitzahl';

  @override
  String get country => 'Land';

  @override
  String get passportNumber => 'Passportnummer';

  @override
  String get nationalIdNumber => 'Ausweisnummer';

  @override
  String get totpSection => '2FA-Code (TOTP)';

  @override
  String get totpUriField => 'otpauth://-URI';

  @override
  String get totpUriHint => 'otpauth://-URI einfügen (oder QR scannen)';

  @override
  String get totpUriInvalid => 'Ungültige otpauth://-URI';

  @override
  String get totpCode => '2FA-Code';

  @override
  String get customFields => 'Eigene Felder';

  @override
  String get addField => 'Feld hinzufügen';

  @override
  String get fieldName => 'Name';

  @override
  String get fieldValue => 'Wert';

  @override
  String get tagsField => 'Tags (durch Leerzeichen getrennt)';

  @override
  String get notesField => 'Notizen';

  @override
  String get save => 'Speichern';

  @override
  String get create => 'Erstellen';

  @override
  String get vaultLocked => 'Tresor gesperrt.';

  @override
  String get entry => 'Eintrag';

  @override
  String get deleteEntryTitle => 'Diesen Eintrag löschen?';

  @override
  String deleteEntryMsg(Object title) {
    return '„$title“ wird in den Papierkorb verschoben.';
  }

  @override
  String selectCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count ausgewählt',
      one: '1 ausgewählt',
    );
    return '$_temp0';
  }

  @override
  String get selectAll => 'Alle auswählen';

  @override
  String get deselectAll => 'Auswahl aufheben';

  @override
  String get done => 'Fertig';

  @override
  String get deleteSelectedTitle => 'Ausgewählte Einträge löschen?';

  @override
  String deleteSelectedMsg(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Einträge werden in den Papierkorb verschoben.',
      one: '1 Eintrag wird in den Papierkorb verschoben.',
    );
    return '$_temp0';
  }

  @override
  String get trash => 'Papierkorb';

  @override
  String trashCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count gelöschte Einträge',
      one: '1 gelöschter Eintrag',
    );
    return '$_temp0';
  }

  @override
  String get trashEmpty => 'Papierkorb ist leer';

  @override
  String get trashEmptyHint =>
      'Gelöschte Einträge erscheinen hier. Sie können sie wiederherstellen oder endgültig löschen.';

  @override
  String trashWasIn(Object group) {
    return 'War in: $group';
  }

  @override
  String get trashRestore => 'Wiederherstellen';

  @override
  String get trashRestored => 'Eintrag wiederhergestellt';

  @override
  String get trashDeleteForever => 'Endgültig löschen';

  @override
  String trashDeleteForeverConfirm(Object title) {
    return '„$title“ wird endgültig gelöscht. Diese Aktion ist unwiderruflich.';
  }

  @override
  String get trashDeleted => 'Eintrag endgültig gelöscht';

  @override
  String get trashEmptyAction => 'Papierkorb leeren';

  @override
  String trashEmptyConfirm(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count Einträge werden endgültig gelöscht.',
      one: '1 Eintrag wird endgültig gelöscht.',
    );
    return '$_temp0 Diese Aktion ist unwiderruflich.';
  }

  @override
  String get trashEmptied => 'Papierkorb geleert';

  @override
  String get address => 'Adresse';

  @override
  String get createVault => 'Neuen Tresor erstellen';

  @override
  String get enterMaster => 'Masterpasswort eingeben';

  @override
  String get unlockLoading => 'Tresor wird geladen…';

  @override
  String get unlockDecrypting => 'Entschlüsselung…';

  @override
  String get unlockCreating => 'Tresor wird erstellt…';

  @override
  String get unlockEncrypting => 'Verschlüsselung…';

  @override
  String get masterPassword => 'Masterpasswort';

  @override
  String get confirmPassword => 'Passwort bestätigen';

  @override
  String get passwordMismatch => 'Die Passwörter stimmen nicht überein';

  @override
  String get masterPasswordTooShort => 'Mindestens 8 Zeichen';

  @override
  String get createVaultBtn => 'Tresor erstellen';

  @override
  String get biometricUnlock => 'Per Biometrie entsperren';

  @override
  String get biometricReason => 'MagicPassword entsperren';

  @override
  String get biometricDenied => 'Biometrie abgelehnt.';

  @override
  String get biometricNoPassword =>
      'Kein Passwort für Biometrie gespeichert. Einmal mit dem Masterpasswort entsperren, um es zu speichern.';

  @override
  String get fprintNoDevice => 'Kein Fingerabdruck-Lesegerät erkannt.';

  @override
  String get fprintNotEnrolled => 'Kein Fingerabdruck registriert.';

  @override
  String get fprintSetup => 'Fingerabdruck einrichten';

  @override
  String get fprintBusy => 'Fingerabdruck-Lesegerät ist beschäftigt.';

  @override
  String get fprintDenied => 'Zugriff auf das Lesegerät wurde verweigert.';

  @override
  String get fprintNoMatch => 'Fingerabdruck nicht erkannt.';

  @override
  String get fprintDeviceError => 'Fehler des Fingerabdruck-Lesegeräts.';

  @override
  String get fprintPlacingFinger => 'Legen Sie Ihren Finger auf das Lesegerät…';

  @override
  String get fprintRetryScan => 'Bitte versuchen Sie es erneut.';

  @override
  String get fprintSwipeTooShort =>
      'Wischbewegung zu kurz, bitte erneut versuchen.';

  @override
  String get fprintNotCentered =>
      'Finger nicht zentriert, bitte erneut versuchen.';

  @override
  String get fprintRemoveAndRetry =>
      'Entfernen Sie Ihren Finger und versuchen Sie es erneut.';

  @override
  String get fprintEnrollHint =>
      'Registrieren Sie einen Fingerabdruck in den Systemeinstellungen.';

  @override
  String get fprintEnrollWhere =>
      'GNOME: Einstellungen → System → Benutzer → Fingerabdruck\nKDE: Systemeinstellungen → Fingerabdruck\noder im Terminal: fprintd-enroll [-f finger]';

  @override
  String get fprintRecheck => 'Erneut prüfen';

  @override
  String get strengthVeryWeak => 'Sehr schwach';

  @override
  String get strengthWeak => 'Schwach';

  @override
  String get strengthOkay => 'Okay';

  @override
  String get strengthStrong => 'Stark';

  @override
  String get strengthVeryStrong => 'Sehr stark';

  @override
  String get aboutTitle => 'Über MagicPassword';

  @override
  String get aboutPqc => 'Post-Quantum-Kryptographie (PQC)';

  @override
  String get aboutLicense => 'Lizenz';

  @override
  String get licenseValue => 'GPL-3.0';

  @override
  String get aboutLinks => 'Links';

  @override
  String get aboutProject => 'Projekt';

  @override
  String get aboutProjectValue => 'GitHub';

  @override
  String get aboutPrivacy => 'Datenschutz';

  @override
  String get aboutPrivacyValue => 'Richtlinie';

  @override
  String get syncConnect => 'Verbinden';

  @override
  String get syncDisconnect => 'Trennen';

  @override
  String get syncPassword => 'Passwort';

  @override
  String get syncStatusOff => 'Aus';

  @override
  String get syncLastSync => 'Letzte Synchronisierung';

  @override
  String get sync => 'Synchronisation';

  @override
  String get syncConnectHint =>
      'Synchronisieren Sie Ihren Tresor mit einem Server (Ende-zu-Ende verschlüsselt).';

  @override
  String get recoverFromServerBtn => 'Vorhandenen Tresor wiederherstellen';

  @override
  String get recoverDialogTitle => 'Von einem Server wiederherstellen';

  @override
  String get recoverBtn => 'Wiederherstellen';

  @override
  String get recoverNote =>
      'Zwei unterschiedliche Passwörter: das Kontopasswort öffnet die Serversitzung; das Master-Passwort verschlüsselt den Tresor (der Server sieht es nie) und entriegelt die App nach der Wiederherstellung.';

  @override
  String get recoverNoVault =>
      'Keinen Tresor auf diesem Server. Adresse und Konto prüfen oder einen neuen Tresor erstellen.';

  @override
  String get syncMasterPasswordNote =>
      'Zwei verschiedene Passwörter: das Passwort des Serverkontos (oben) meldet Sie an, das Master-Passwort entsperrt den Tresor. Nach der Synchronisierung ist der Tresor auf dem Server maßgeblich: es gilt sein Master-Passwort, auch nach einer Änderung auf einem anderen Gerät. Ohne es ist der Tresor nicht wiederherstellbar — auch nicht durch den Server.';

  @override
  String get syncMasterPasswordNoteTitle => 'Master-Passwort und Server';

  @override
  String get syncConnected => 'Mit Server verbunden';

  @override
  String get syncServerAddress => 'Server-Adresse';

  @override
  String get syncChangePassword => 'Serverpasswort ändern';

  @override
  String get syncChangePasswordHint => 'Passwort für die Anmeldung am Server';

  @override
  String get syncCurrentPassword => 'Aktuelles Passwort';

  @override
  String get syncServerNewer => 'Der Server hat neuere Daten';

  @override
  String get syncNow => 'Jetzt synchronisieren';

  @override
  String get syncAuto => 'Automatische Synchronisierung';

  @override
  String get syncAutoInterval => 'Synchronisationsintervall';

  @override
  String get syncInProgress => 'Synchronisierung läuft…';

  @override
  String get syncPulledNewer => 'Tresor vom Server aktualisiert';

  @override
  String get syncPushedLocal => 'Änderungen an den Server gesendet';

  @override
  String get syncUpToDate => 'Tresor ist bereits aktuell';

  @override
  String get syncEmail => 'E-Mail';

  @override
  String get syncCreateAccount => 'Konto erstellen';

  @override
  String get syncRegistrationToken => 'Registrierungstoken';

  @override
  String get syncRegistrationTokenHint =>
      'falls der Server einen verlangt (REGISTRATION_TOKEN)';

  @override
  String get syncCheckingServer => 'Server wird geprüft…';

  @override
  String get syncServerOk => 'Server erreichbar';

  @override
  String get syncServerUnreachable => 'Server nicht erreichbar';

  @override
  String get syncOffline => 'Offline';

  @override
  String get syncSessionExpired =>
      'Sitzung abgelaufen — tippen Sie zum Wiederverbinden.';

  @override
  String get syncReconnect => 'Wieder verbinden';

  @override
  String get syncNeedReconnect => 'erneut verbinden';

  @override
  String get syncReconnectHint =>
      'Ihre Sitzung ist abgelaufen. Geben Sie Ihr Passwort ein, um sich wieder zu verbinden.';

  @override
  String get syncBiometric => 'Mit Biometrie wieder verbinden';

  @override
  String get syncBiometricHint =>
      'Sitzung per Fingerabdruck / Face ID erneuern, statt das Kontopasswort erneut einzugeben.';

  @override
  String get syncBiometricStore => 'Kontopasswort';

  @override
  String get syncBiometricStoreHint =>
      'Einmal eingegeben: Es wird im sicheren Schlüsselspeicher des Geräts abgelegt und nach einer biometrischen Prüfung gelesen.';

  @override
  String get syncBiometricReconnect => 'Mit Biometrie wieder verbinden';

  @override
  String get syncBiometricReason =>
      'Identität bestätigen, um sich wieder mit dem Server zu verbinden';

  @override
  String get syncBiometricNoPassword =>
      'Kein Passwort gespeichert: Geben Sie es einmal ein, um es zu speichern.';

  @override
  String get syncBiometricStale =>
      'Das gespeicherte Passwort wurde abgelehnt (auf einem anderen Gerät geändert): Geben Sie es erneut ein.';

  @override
  String get syncBiometricFailed => 'Biometrie abgelehnt.';

  @override
  String get syncBiometricStoreFailed =>
      'Das Passwort konnte nicht im Schlüsselspeicher des Geräts abgelegt werden.';

  @override
  String get syncDeleteAccount => 'Konto löschen';

  @override
  String get syncDeleteAccountHint =>
      'Löscht das Konto und den auf dem Server gespeicherten Tresor.';

  @override
  String get syncDeleteAccountConfirm =>
      'Konto und den auf dem Server gespeicherten Tresor endgültig löschen? Diese Aktion kann nicht rückgängig gemacht werden.';

  @override
  String get syncAccountDeleted => 'Konto vom Server gelöscht';

  @override
  String get breachCheck => 'Leck-Prüfung (Have I Been Pwned)';

  @override
  String get breachCheckHint =>
      'Vergleicht Ihre Passwörter in k-Anonymität mit der „Pwned Passwords“-Datenbank: Nur die ersten 5 Zeichen des SHA-1-Hashes verlassen das Gerät — niemals das Passwort selbst. Fügt dem Tresor den Filter „Kompromittiert“ hinzu.';

  @override
  String get filterBreached => 'Kompromittiert';

  @override
  String get breachScanFailed => 'Leck-Prüfung nicht möglich (Netzwerk).';

  @override
  String get breachScanFailedHint => 'Verbindung prüfen und erneut versuchen.';

  @override
  String get breachScanning => 'Nach Lecks wird gesucht…';

  @override
  String get breachScanningHint =>
      'Die Ergebnisse werden nach und nach angezeigt.';

  @override
  String get vaultHistory => 'Tresor-Verlauf';

  @override
  String get vaultHistoryHint =>
      'Frühere Versionen auf dem Server gespeichert, einzeln wiederherstellbar.';

  @override
  String get vaultHistoryEmpty => 'Noch keine Version gespeichert.';

  @override
  String get vaultHistoryUnsupported =>
      'Dieser Server unterstützt keinen Tresor-Verlauf.';

  @override
  String get vaultHistoryRestore => 'Wiederherstellen';

  @override
  String vaultHistoryRestoreConfirm(int version) {
    return 'Version $version wiederherstellen? Der aktuelle Tresor (Server und Geräte) wird durch diese Version ersetzt.';
  }

  @override
  String get vaultHistoryRestored => 'Version wiederhergestellt';

  @override
  String get vaultHistoryRestoreFailed => 'Wiederherstellung fehlgeschlagen.';

  @override
  String get devices => 'Geräte';

  @override
  String get yourDevices => 'Ihre Geräte';

  @override
  String get yourDevicesHint => 'Mit Ihrem Sync-Konto angemeldete Sitzungen.';

  @override
  String get deviceCurrent => 'Dieses Gerät';

  @override
  String get deviceUnknown => 'Gerät';

  @override
  String get deviceRevoke => 'Widerrufen';

  @override
  String deviceRevokeConfirm(String label) {
    return 'Sitzung „$label“ widerrufen? Dieses Gerät wird abgemeldet.';
  }

  @override
  String get deviceRevoked => 'Sitzung widerrufen';

  @override
  String get deviceAlreadyRevoked => 'Sitzung bereits widerrufen.';

  @override
  String get deviceRename => 'Umbenennen';

  @override
  String get deviceRenameHint =>
      'Gib diesem Gerät einen Namen, um es später wiederzuerkennen.';

  @override
  String get deviceRenamed => 'Gerät umbenannt';

  @override
  String get devicesUnsupported =>
      'Dieser Server unterstützt keine Sitzungsverwaltung.';

  @override
  String get changePassword => 'Passwort ändern';

  @override
  String get changePasswordHint => 'Master-Passwort des Tresors ändern';

  @override
  String get newPassword => 'Neues Passwort';

  @override
  String get confirmNewPassword => 'Neues Passwort bestätigen';

  @override
  String get passwordChanged => 'Passwort geändert';

  @override
  String get vaultErrorMissing => 'Kein Tresor gefunden.';

  @override
  String get vaultErrorWrongPassword => 'Falsches Master-Passwort.';

  @override
  String get vaultErrorCorrupt => 'Beschädigter Tresor.';

  @override
  String get vaultErrorCreateFailed =>
      'Der Tresor konnte nicht erstellt werden.';

  @override
  String get vaultErrorOpenFailed => 'Der Tresor konnte nicht geöffnet werden.';

  @override
  String get vaultErrorSaveFailed =>
      'Der Tresor konnte nicht gespeichert werden.';

  @override
  String get vaultErrorChangePasswordFailed =>
      'Das Master-Passwort konnte nicht geändert werden.';

  @override
  String vaultErrorWithDetail(String message, String detail) {
    return '$message ($detail)';
  }

  @override
  String get groupsTitle => 'Geteilte Gruppen';

  @override
  String get groupsTab => 'Gruppen';

  @override
  String get groupsHint =>
      'Eine Gruppe ist ein geteilter KDBX-Tresor: der Schlüssel kommt per QR-Code und geht nie über den Server.';

  @override
  String get groupsEmpty => 'Noch keine Gruppen.';

  @override
  String get groupCreate => 'Gruppe erstellen';

  @override
  String get groupCreateHint =>
      'Die Gruppe wird auf dem Sync-Server erstellt; Sie sind Eigentümer.';

  @override
  String get groupNameLabel => 'Gruppenname';

  @override
  String get groupJoin => 'Gruppe beitreten';

  @override
  String get groupJoinHint =>
      'Scannen Sie den QR-Code des Eigentümers oder fügen Sie den Freigabecode ein.';

  @override
  String get groupJoinHintPaste =>
      'Fügen Sie den Freigabecode ein, den der Gruppeneigentümer weitergegeben hat.';

  @override
  String get groupScanQr => 'QR-Code scannen';

  @override
  String get groupScanHint =>
      'Richten Sie die Kamera auf den QR-Code auf dem Telefon des Eigentümers.';

  @override
  String get groupCodeLabel => 'Freigabecode';

  @override
  String get groupCodeInvalid => 'Code nicht lesbar.';

  @override
  String get groupJoinAction => 'Beitreten';

  @override
  String get groupLeave => 'Gruppe verlassen';

  @override
  String get groupLeaveConfirm =>
      'Die Gruppe bleibt für die anderen Mitglieder; Ihre lokale Schlüsselkopie wird vergessen.';

  @override
  String get groupMembers => 'Mitglieder';

  @override
  String get groupRoleOwner => 'Eigentümer';

  @override
  String get groupRoleMember => 'Mitglied';

  @override
  String get groupAddMember => 'Mitglied hinzufügen';

  @override
  String get groupAddMemberHint =>
      'Das Konto muss bereits auf dem Sync-Server existieren.';

  @override
  String get groupEmailLabel => 'E-Mail-Adresse';

  @override
  String get groupRevoke => 'Widerrufen';

  @override
  String get groupRevokeConfirm =>
      'Das Mitglied wird entfernt und der Schlüssel rotiert: die übrigen Mitglieder müssen den neuen QR-Code scannen.';

  @override
  String get groupShareQr => 'Freigabe-QR';

  @override
  String get groupShareQrHint =>
      'An die Mitglieder weitergeben – niemals an den Server.';

  @override
  String get qrEnlarge => 'Vergrößern';

  @override
  String get groupNoKey =>
      'Kein Schlüssel für diese Gruppe: Scannen Sie den QR-Code des Eigentümers.';

  @override
  String get groupEntriesEmpty => 'Keine Einträge in dieser Gruppe.';

  @override
  String get groupUnshare => 'Aus der Gruppe entfernen';

  @override
  String groupUnshareMsg(String title) {
    return '„$title“ wird für alle Mitglieder aus der Gruppe entfernt. Der persönliche Eintrag bleibt unberührt.';
  }

  @override
  String get groupUnshared => 'Aus der Gruppe entfernt.';

  @override
  String get groupKeyRotated =>
      'Der Gruppenschlüssel hat sich geändert (ein Mitglied wurde widerrufen): Scannen Sie den neuen QR-Code.';

  @override
  String get groupErrNotConnected =>
      'Verbinden Sie den Sync-Server (Einstellungen → Sync), um Gruppen zu nutzen.';

  @override
  String get groupErrNotMember =>
      'Ihr Konto ist noch kein Mitglied: Der Eigentümer muss es zuerst hinzufügen.';

  @override
  String get groupErrNetwork => 'Server nicht erreichbar.';

  @override
  String get groupErrServer => 'Der Server hat den Vorgang abgelehnt.';

  @override
  String get groupErrOffline => 'Offline — diese Aktion benötigt den Server.';

  @override
  String get groupErrNoCache =>
      'Keine lokale Kopie dieses Gruppens: verbinde dich mit dem Server, um sie herunterzuladen.';

  @override
  String groupOfflineList(String date) {
    return 'Offline — Liste vom $date.';
  }

  @override
  String groupOfflineReadonly(String date) {
    return 'Offline — nur Lesen (lokale Kopie vom $date).';
  }

  @override
  String get groupMembersOffline =>
      'Die Mitgliederliste ist offline nicht verfügbar.';

  @override
  String get groupErrWrongKey =>
      'Der Schlüssel entschlüsselt diese Gruppe nicht: Scannen Sie den QR-Code erneut.';

  @override
  String get groupConflictReloaded =>
      'Die Gruppe wurde anderswo geändert: die neueste Version wurde geladen.';

  @override
  String get groupNoGroupsForShare =>
      'Erstellen Sie zuerst eine Gruppe oder treten Sie einer bei.';

  @override
  String get shareInGroup => 'In eine Gruppe teilen…';

  @override
  String get shareInGroupTotpWarning =>
      'Dieser Eintrag enthält ein TOTP-Secret: es wird unverändert in die Gruppe kopiert.';

  @override
  String groupSharedIn(String name) {
    return 'Geteilt in „$name“.';
  }

  @override
  String get groupErrNoBlob =>
      'Der Gruppentresor wurde noch nicht erstellt (Erstellung unterbrochen).';

  @override
  String get retry => 'Erneut versuchen';

  @override
  String get groupJoined => 'Gruppe beigetreten.';

  @override
  String groupCreated(String name) {
    return 'Gruppe „$name“ erstellt – zeigen Sie den QR-Code, um Mitglieder einzuladen.';
  }

  @override
  String get groupMemberAdded => 'Mitglied hinzugefügt.';
}
