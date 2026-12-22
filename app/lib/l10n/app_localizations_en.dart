// Fichier GÉNÉRÉ par `flutter gen-l10n` — ne jamais l'éditer à la main.
// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'MagicPassword';

  @override
  String get vault => 'Vault';

  @override
  String get newEntry => 'New entry';

  @override
  String get addFromQr => 'Add from a 2FA QR code';

  @override
  String get scanOtpQr => 'Scan the 2FA QR code';

  @override
  String get otpQrInvalid =>
      'This QR code is not a valid 2FA URI (otpauth://).';

  @override
  String get searchHint => 'Search…';

  @override
  String filterAllCount(int count) {
    return 'All ($count)';
  }

  @override
  String filterFilteredCount(int count) {
    return 'Filtered ($count)';
  }

  @override
  String get filterFavorites => 'Favorites';

  @override
  String filterReusedCount(int count) {
    return 'Reused ($count)';
  }

  @override
  String reusedGroup(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Password shared by $count entries',
      one: 'Password shared by 1 entry',
    );
    return '$_temp0';
  }

  @override
  String get filterTag => 'Tag';

  @override
  String get filterType => 'Filter by type';

  @override
  String get filterTypeAll => 'All types';

  @override
  String get emptyNoResults => 'No results';

  @override
  String get emptyNoResultsHint => 'Try another term or filter.';

  @override
  String get emptyVault => 'Empty vault';

  @override
  String get emptyVaultHint => 'Tap “New entry” to get started.';

  @override
  String get lock => 'Lock';

  @override
  String get unlock => 'Unlock';

  @override
  String get favorite => 'Favorite';

  @override
  String get addFavorite => 'Add to favorites';

  @override
  String get removeFavorite => 'Remove from favorites';

  @override
  String get noTitle => '(untitled)';

  @override
  String get required => 'Required';

  @override
  String get cancel => 'Cancel';

  @override
  String get delete => 'Delete';

  @override
  String get duplicate => 'Duplicate';

  @override
  String get entryDuplicated => 'Entry duplicated';

  @override
  String get titleCopySuffix => '(copy)';

  @override
  String entryDeleted(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entries deleted',
      one: 'Entry deleted',
    );
    return '$_temp0';
  }

  @override
  String get edit => 'Edit';

  @override
  String get copy => 'Copy';

  @override
  String copied(Object label) {
    return '$label copied';
  }

  @override
  String get openInBrowser => 'Open in browser';

  @override
  String get openInBrowserFailed => 'Could not open the browser.';

  @override
  String get show => 'Show';

  @override
  String get hide => 'Hide';

  @override
  String get about => 'About';

  @override
  String get settings => 'Settings';

  @override
  String get appearance => 'Appearance';

  @override
  String get theme => 'Theme';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get themeAmoled => 'AMOLED dark';

  @override
  String get language => 'Language';

  @override
  String get languageSystem => 'System';

  @override
  String get languageFrench => 'Français';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageGerman => 'Deutsch';

  @override
  String get textSize => 'Text size';

  @override
  String get textSizeHint =>
      'Enlarges or shrinks all text in the app, on top of the system setting.';

  @override
  String get textSizeDecrease => 'Smaller text';

  @override
  String get textSizeIncrease => 'Larger text';

  @override
  String get security => 'Security';

  @override
  String get biometric => 'Biometric';

  @override
  String get biometricHint => 'Unlock with fingerprint / Face ID';

  @override
  String get biometricUnavailable => 'Not available on this device';

  @override
  String get autoLock => 'Auto-lock';

  @override
  String get never => 'Never';

  @override
  String minutes(int m) {
    return '$m min';
  }

  @override
  String get kemHybrid => 'Hybrid KEM';

  @override
  String get kemValue => 'ML-KEM-768 + X25519';

  @override
  String get atRest => 'At-rest encryption';

  @override
  String get atRestValue => 'AES-256-GCM';

  @override
  String get kdf => 'KDF';

  @override
  String get kdfValue => 'Argon2d';

  @override
  String get format => 'Format';

  @override
  String get formatValue => 'KDBX4 (MPQ1 envelope)';

  @override
  String get data => 'Data';

  @override
  String get importExport => 'Import/Export';

  @override
  String get exportData => 'Export to a browser (CSV)';

  @override
  String get exportDataHint =>
      'Chrome format — importable by Chrome, Edge, Brave, Firefox and Safari.';

  @override
  String get exportTitle => 'Export to a browser';

  @override
  String get exportWarning =>
      'The CSV holds your passwords in plain text. Import it into the browser, then delete it.';

  @override
  String get exportAction => 'Export';

  @override
  String exportDone(Object path) {
    return 'CSV written to $path';
  }

  @override
  String get exportCancelled => 'Export cancelled';

  @override
  String exportError(Object detail) {
    return 'Export failed: $detail';
  }

  @override
  String get exportNothing => 'The vault is empty: nothing to export.';

  @override
  String exportSkippedGnupg(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count GnuPG entries will not be exported',
      one: '1 GnuPG entry will not be exported',
    );
    return '$_temp0 (keys never leave the vault in clear).';
  }

  @override
  String exportWithheldPasskey(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count passkeys will not be exported',
      one: '1 passkey will not be exported',
    );
    return '$_temp0 (a passkey\'s private key *is* the login credential: the entries are exported, without their passkey).';
  }

  @override
  String get vaultSize => 'Vault size';

  @override
  String vaultSizeDetail(String used, String remaining, String limit) {
    return '$used used — $remaining left (sync limit: $limit).';
  }

  @override
  String get importData => 'Import from a browser';

  @override
  String get importDataHint =>
      'Chrome, Edge, Brave, Firefox, Safari, KeePass (CSV).';

  @override
  String get importTitle => 'Import passwords';

  @override
  String get importIntro =>
      'The browser CSV is read on this device, then merged into the vault. Nothing goes over the network.';

  @override
  String get importHowTo =>
      'Browser: Settings → Passwords → Export to CSV. Delete the file afterwards: it is plain text.';

  @override
  String get importChooseFile => 'Choose a CSV file…';

  @override
  String get importChangeFile => 'Change file';

  @override
  String importFileSummary(Object name, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count rows',
      one: '1 row',
    );
    return '$name · $_temp0';
  }

  @override
  String get importFormatGeneric => 'Other (url / username / password columns)';

  @override
  String importAdd(int count) {
    return '$count to add';
  }

  @override
  String importDuplicate(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count duplicates',
      one: '1 duplicate',
    );
    return '$_temp0';
  }

  @override
  String importConflict(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count conflicts',
      one: '1 conflict',
    );
    return '$_temp0';
  }

  @override
  String importSkipped(int count) {
    return '$count skipped';
  }

  @override
  String get importSkippedHint => 'Empty rows or rows with no usable content.';

  @override
  String get importConflictHint =>
      'Same account, different password: if checked, the row becomes a separate entry — nothing is overwritten.';

  @override
  String get importTargetGroup => 'Destination group';

  @override
  String importGroupDefault(Object date) {
    return 'Browser import $date';
  }

  @override
  String get importSelectAll => 'Select all';

  @override
  String importSelected(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count selected',
      one: '1 selected',
    );
    return '$_temp0';
  }

  @override
  String importAction(int count) {
    return 'Import $count';
  }

  @override
  String importDone(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entries imported',
      one: '1 entry imported',
    );
    return '$_temp0';
  }

  @override
  String importError(Object detail) {
    return 'Unreadable file: $detail';
  }

  @override
  String get kdbxImportTitle => 'Import a KDBX file';

  @override
  String get kdbxImportHint =>
      'Reads a KeePassXC / KeePass export (.kdbx) or a MagicPassword vault (.kdbx) on this device, then merges it losslessly into the vault: typed fields (card, identity, GnuPG, passkey), custom fields and favourites are kept. Nothing goes over the network.';

  @override
  String get kdbxImportPick => 'Choose a KDBX file…';

  @override
  String get kdbxImportChangeFile => 'Change file';

  @override
  String get kdbxImportPassword => 'File password';

  @override
  String get kdbxImportParse => 'Read file';

  @override
  String get kdbxImportWrongPassword =>
      'Wrong password (or unreadable envelope).';

  @override
  String kdbxImportError(String detail) {
    return 'Import failed: $detail';
  }

  @override
  String kdbxImportSummary(String name, int adds, int dups, int conf) {
    String _temp0 = intl.Intl.pluralLogic(
      adds,
      locale: localeName,
      other: '$adds new entries',
      one: '1 new entry',
    );
    String _temp1 = intl.Intl.pluralLogic(
      dups,
      locale: localeName,
      other: '$dups duplicates',
      one: '1 duplicate',
    );
    String _temp2 = intl.Intl.pluralLogic(
      conf,
      locale: localeName,
      other: '$conf conflicts',
      one: '1 conflict',
    );
    return '$name · $_temp0 · $_temp1 · $_temp2';
  }

  @override
  String get attachmentsSection => 'Attachments';

  @override
  String get attachmentAdd => 'Add a file';

  @override
  String attachmentAddError(String detail) {
    return 'Could not add the file: $detail';
  }

  @override
  String get attachmentSave => 'Save to disk';

  @override
  String attachmentSaved(String path) {
    return 'Attachment saved to $path';
  }

  @override
  String get attachmentSaveCancelled => 'Save cancelled';

  @override
  String attachmentSaveError(String detail) {
    return 'Could not save the attachment: $detail';
  }

  @override
  String get attachmentRemove => 'Remove';

  @override
  String get attachmentRemoveTitle => 'Remove attachment';

  @override
  String attachmentRemoveConfirm(String name) {
    return 'Remove \"$name\" from this entry? The file itself is not deleted from any disk — only from the vault.';
  }

  @override
  String get attachmentView => 'View image';

  @override
  String get attachmentViewText => 'View text';

  @override
  String attachmentTooLarge(String name, String size, String limit) {
    return '\"$name\" ($size) exceeds the per-attachment size limit ($limit).';
  }

  @override
  String attachmentVaultLimit(String name, String size, String limit) {
    return 'Adding \"$name\" ($size) would push the vault past the sync limit ($limit). Remove other attachments first.';
  }

  @override
  String kdbxImportVaultLimit(String size, String limit) {
    return 'Import impossible: the file\'s attachments ($size) would push the vault past the sync limit ($limit).';
  }

  @override
  String get exportKdbx => 'Export vault (encrypted backup, .mpvault)';

  @override
  String get exportKdbxHint =>
      'Full lossless encrypted backup (MagicPassword format, not standard KDBX): reopens with your master password.';

  @override
  String exportKdbxDone(String path) {
    return 'Vault exported to $path';
  }

  @override
  String get author => 'Author';

  @override
  String get typeWeb => 'Web';

  @override
  String get typeCard => 'Card';

  @override
  String get typeIdentity => 'Identity';

  @override
  String get typeBankAccount => 'Bank account';

  @override
  String get typeServer => 'Server';

  @override
  String get typeDatabase => 'Database';

  @override
  String get typeApiKey => 'API key';

  @override
  String get typeGnupg => 'GnuPG key';

  @override
  String get typeOther => 'Other';

  @override
  String get typeField => 'Type';

  @override
  String get shareTitle => 'Share';

  @override
  String get shareSend => 'Send';

  @override
  String get shareReceive => 'Receive';

  @override
  String get shareSecretChoice => 'Secret to share';

  @override
  String get shareSecretPassword => 'Password';

  @override
  String get shareSecretOtp => 'TOTP URI';

  @override
  String get shareSecretApiKey => 'API key';

  @override
  String get shareScanRecipientKey => 'Scan the recipient\'s key';

  @override
  String get shareRecipientKeyHint =>
      'The recipient shows their public key first (Receive mode).';

  @override
  String get shareSealedQr => 'QR for the recipient to scan';

  @override
  String get shareSealedHint =>
      'The recipient scans this QR (Receive mode) to get the secret.';

  @override
  String get shareMyKeyQr => 'Your public key';

  @override
  String get shareMyKeyHint =>
      'The sender scans this QR, then sends you the encrypted QR.';

  @override
  String get shareScanSenderQr => 'Scan the sender\'s encrypted QR';

  @override
  String get shareReceivedSecret => 'Received secret';

  @override
  String get shareScan => 'Scan';

  @override
  String get torchToggle => 'Torch';

  @override
  String get close => 'Close';

  @override
  String get sharePaste => 'Paste';

  @override
  String get sharePasteHint => 'QR content (base64)';

  @override
  String get shareErrorInvalid => 'Invalid QR';

  @override
  String get shareErrorDecrypt => 'Decryption failed (wrong key?)';

  @override
  String get shareNothing => 'Nothing to share (no password or TOTP).';

  @override
  String get titleField => 'Title *';

  @override
  String get urlField => 'URL';

  @override
  String get usernameField => 'Username';

  @override
  String get passwordField => 'Password';

  @override
  String get apiKey => 'API key';

  @override
  String get passkeySection => 'Passkey';

  @override
  String get passkeyBadge => 'Entry with passkey';

  @override
  String get passkeyRelyingParty => 'Relying party (site)';

  @override
  String get passkeyUsername => 'Passkey username';

  @override
  String get passkeyCredentialId => 'Credential ID';

  @override
  String get passkeyUserHandle => 'User handle';

  @override
  String get passkeyPrivateKey => 'Private key';

  @override
  String get passkeyPrivateKeyStored => 'stored in the vault (encrypted)';

  @override
  String get passkeyAdd => 'Add a passkey';

  @override
  String get passkeyRemove => 'Remove passkey';

  @override
  String get gnupgSection => 'GnuPG key';

  @override
  String get gnupgPublicKey => 'Public key';

  @override
  String get gnupgPrivateKey => 'Private key';

  @override
  String get gnupgPublicKeyStored => 'ASCII-armored block (not secret)';

  @override
  String get gnupgPassphrase => 'Passphrase';

  @override
  String get gnupgFingerprint => 'Fingerprint';

  @override
  String get gnupgImportFile => 'Import from file…';

  @override
  String get gnupgImportPublic => 'Public key imported';

  @override
  String get gnupgImportPrivate => 'Private key imported';

  @override
  String get gnupgImportBoth => 'Public and private keys imported';

  @override
  String gnupgImportError(Object detail) {
    return 'Unrecognized file: $detail';
  }

  @override
  String get gnupgPrivateStored => 'stored in the vault (encrypted)';

  @override
  String get gnupgSameVaultWarning =>
      'The private key and its passphrase are in the same vault: anyone who opens the vault gets both.';

  @override
  String get generate => 'Generate';

  @override
  String get generateOverwriteTitle => 'Replace the password?';

  @override
  String get generateOverwriteMessage =>
      'The current password will be replaced by a generated one.';

  @override
  String chars(int length) {
    return '$length chars';
  }

  @override
  String get genLower => 'lowercase';

  @override
  String get genUpper => 'uppercase';

  @override
  String get genDigits => 'digits';

  @override
  String get genSymbols => 'symbols';

  @override
  String get cardSection => 'Credit card';

  @override
  String get cardName => 'Cardholder';

  @override
  String get cardNumber => 'Number';

  @override
  String get cardExpiry => 'Expiry';

  @override
  String get cardCvv => 'CVV';

  @override
  String get cardBank => 'Bank';

  @override
  String get cardType => 'Type';

  @override
  String get identitySection => 'Identity';

  @override
  String get fullName => 'Full name';

  @override
  String get firstName => 'First name';

  @override
  String get lastName => 'Last name';

  @override
  String get jobTitle => 'Job title';

  @override
  String get organization => 'Organization';

  @override
  String get email => 'E-mail';

  @override
  String get phone => 'Phone';

  @override
  String get street => 'Street';

  @override
  String get city => 'City';

  @override
  String get zip => 'Postal code';

  @override
  String get country => 'Country';

  @override
  String get passportNumber => 'Passport number';

  @override
  String get nationalIdNumber => 'National ID number';

  @override
  String get totpSection => '2FA code (TOTP)';

  @override
  String get totpUriField => 'otpauth:// URI';

  @override
  String get totpUriHint => 'Paste the otpauth:// URI (or scan the QR)';

  @override
  String get totpUriInvalid => 'Invalid otpauth:// URI';

  @override
  String get totpCode => '2FA code';

  @override
  String get customFields => 'Custom fields';

  @override
  String get addField => 'Add a field';

  @override
  String get fieldName => 'Name';

  @override
  String get fieldValue => 'Value';

  @override
  String get tagsField => 'Tags (space-separated)';

  @override
  String get notesField => 'Notes';

  @override
  String get save => 'Save';

  @override
  String get create => 'Create';

  @override
  String get vaultLocked => 'Vault locked.';

  @override
  String get entry => 'Entry';

  @override
  String get deleteEntryTitle => 'Delete this entry?';

  @override
  String deleteEntryMsg(Object title) {
    return '“$title” will be moved to the trash.';
  }

  @override
  String selectCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count selected',
      one: '1 selected',
    );
    return '$_temp0';
  }

  @override
  String get selectAll => 'Select all';

  @override
  String get deselectAll => 'Deselect all';

  @override
  String get done => 'Done';

  @override
  String get deleteSelectedTitle => 'Delete selected entries?';

  @override
  String deleteSelectedMsg(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entries will be moved to the trash.',
      one: '1 entry will be moved to the trash.',
    );
    return '$_temp0';
  }

  @override
  String get trash => 'Trash';

  @override
  String trashCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count deleted entries',
      one: '1 deleted entry',
    );
    return '$_temp0';
  }

  @override
  String get trashEmpty => 'Trash is empty';

  @override
  String get trashEmptyHint =>
      'Deleted entries appear here. You can restore them or delete them forever.';

  @override
  String trashWasIn(Object group) {
    return 'Was in: $group';
  }

  @override
  String get trashRestore => 'Restore';

  @override
  String get trashRestored => 'Entry restored';

  @override
  String get trashDeleteForever => 'Delete forever';

  @override
  String trashDeleteForeverConfirm(Object title) {
    return '“$title” will be deleted forever. This action is irreversible.';
  }

  @override
  String get trashDeleted => 'Entry deleted forever';

  @override
  String get trashEmptyAction => 'Empty trash';

  @override
  String trashEmptyConfirm(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count entries will be deleted forever.',
      one: '1 entry will be deleted forever.',
    );
    return '$_temp0 This action is irreversible.';
  }

  @override
  String get trashEmptied => 'Trash emptied';

  @override
  String get address => 'Address';

  @override
  String get createVault => 'Create a new vault';

  @override
  String get enterMaster => 'Enter the master password';

  @override
  String get unlockLoading => 'Loading vault…';

  @override
  String get unlockDecrypting => 'Decrypting…';

  @override
  String get unlockCreating => 'Creating vault…';

  @override
  String get unlockEncrypting => 'Encrypting…';

  @override
  String get masterPassword => 'Master password';

  @override
  String get confirmPassword => 'Confirm the password';

  @override
  String get passwordMismatch => 'Passwords do not match';

  @override
  String get masterPasswordTooShort => 'At least 8 characters';

  @override
  String get createVaultBtn => 'Create the vault';

  @override
  String get biometricUnlock => 'Unlock with biometrics';

  @override
  String get biometricReason => 'Unlock MagicPassword';

  @override
  String get biometricDenied => 'Biometrics denied.';

  @override
  String get biometricNoPassword =>
      'No password stored for biometrics. Unlock once with your master password to store it.';

  @override
  String get fprintNoDevice => 'No fingerprint reader detected.';

  @override
  String get fprintNotEnrolled => 'No fingerprint enrolled.';

  @override
  String get fprintSetup => 'Set up fingerprint';

  @override
  String get fprintBusy => 'Fingerprint reader is busy.';

  @override
  String get fprintDenied => 'Access to the fingerprint reader was denied.';

  @override
  String get fprintNoMatch => 'Fingerprint not recognized.';

  @override
  String get fprintDeviceError => 'Fingerprint reader error.';

  @override
  String get fprintPlacingFinger => 'Place your finger on the reader…';

  @override
  String get fprintRetryScan => 'Please try again.';

  @override
  String get fprintSwipeTooShort => 'Swipe too short, try again.';

  @override
  String get fprintNotCentered => 'Finger not centered, try again.';

  @override
  String get fprintRemoveAndRetry => 'Remove your finger and try again.';

  @override
  String get fprintEnrollHint =>
      'Enroll a fingerprint in your system settings.';

  @override
  String get fprintEnrollWhere =>
      'GNOME: Settings → System → Users → Fingerprint\nKDE: System Settings → Fingerprint\nor in a terminal: fprintd-enroll [-f finger]';

  @override
  String get fprintRecheck => 'Re-check';

  @override
  String get strengthVeryWeak => 'Very weak';

  @override
  String get strengthWeak => 'Weak';

  @override
  String get strengthOkay => 'Okay';

  @override
  String get strengthStrong => 'Strong';

  @override
  String get strengthVeryStrong => 'Very strong';

  @override
  String get aboutTitle => 'About MagicPassword';

  @override
  String get aboutPqc => 'Post-quantum cryptography (PQC)';

  @override
  String get aboutLicense => 'License';

  @override
  String get licenseValue => 'GPL-3.0';

  @override
  String get aboutLinks => 'Links';

  @override
  String get aboutProject => 'Project';

  @override
  String get aboutProjectValue => 'GitHub';

  @override
  String get aboutPrivacy => 'Privacy';

  @override
  String get aboutPrivacyValue => 'Policy';

  @override
  String get syncConnect => 'Connect';

  @override
  String get syncDisconnect => 'Disconnect';

  @override
  String get syncPassword => 'Password';

  @override
  String get syncStatusOff => 'Off';

  @override
  String get syncLastSync => 'Last sync';

  @override
  String get sync => 'Synchronization';

  @override
  String get syncConnectHint =>
      'Sync your vault to a server (end-to-end encrypted).';

  @override
  String get recoverFromServerBtn => 'Retrieve an existing vault';

  @override
  String get recoverDialogTitle => 'Retrieve from a server';

  @override
  String get recoverBtn => 'Retrieve';

  @override
  String get recoverNote =>
      'Two different passwords: the account one opens the server session; the master password encrypts the vault (the server never sees it) and unlocks the app after retrieval.';

  @override
  String get recoverNoVault =>
      'No vault on this server. Check the URL and the account, or create a new vault.';

  @override
  String get syncMasterPasswordNote =>
      'Two different passwords: the server account password (above) signs you in, the master password unlocks the vault. After syncing, the vault you unlock is the one on the server: its master password applies, including after a change made on another device. Without it the vault cannot be recovered — not even by the server.';

  @override
  String get syncMasterPasswordNoteTitle => 'Master password and server';

  @override
  String get syncConnected => 'Connected to server';

  @override
  String get syncServerAddress => 'Server address';

  @override
  String get syncChangePassword => 'Change server password';

  @override
  String get syncChangePasswordHint => 'Password used to sign in to the server';

  @override
  String get syncCurrentPassword => 'Current password';

  @override
  String get syncServerNewer => 'Server has newer data';

  @override
  String get syncNow => 'Sync now';

  @override
  String get syncAuto => 'Auto-sync';

  @override
  String get syncAutoInterval => 'Sync interval';

  @override
  String get syncInProgress => 'Syncing…';

  @override
  String get syncPulledNewer => 'Vault updated from the server';

  @override
  String get syncPushedLocal => 'Changes sent to the server';

  @override
  String get syncUpToDate => 'Vault already up to date';

  @override
  String get syncEmail => 'Email';

  @override
  String get syncCreateAccount => 'Create account';

  @override
  String get syncRegistrationToken => 'Registration token';

  @override
  String get syncRegistrationTokenHint =>
      'if your server requires one (REGISTRATION_TOKEN)';

  @override
  String get syncCheckingServer => 'Checking server…';

  @override
  String get syncServerOk => 'Server reachable';

  @override
  String get syncServerUnreachable => 'Server unreachable';

  @override
  String get syncOffline => 'Offline';

  @override
  String get syncSessionExpired => 'Session expired — tap to reconnect.';

  @override
  String get syncReconnect => 'Reconnect';

  @override
  String get syncNeedReconnect => 'need to reconnect';

  @override
  String get syncReconnectHint =>
      'Your session has expired. Enter your password to reconnect.';

  @override
  String get syncBiometric => 'Reconnect with biometrics';

  @override
  String get syncBiometricHint =>
      'Renew the session with fingerprint / Face ID instead of typing the account password again.';

  @override
  String get syncBiometricStore => 'Account password';

  @override
  String get syncBiometricStoreHint =>
      'Entered once: it is kept in the device secure keystore and read back after a biometric check.';

  @override
  String get syncBiometricReconnect => 'Reconnect with biometrics';

  @override
  String get syncBiometricReason =>
      'Confirm your identity to reconnect to the server';

  @override
  String get syncBiometricNoPassword =>
      'No password stored yet: type it once to store it.';

  @override
  String get syncBiometricStale =>
      'The stored password was refused (it changed on another device): type it again.';

  @override
  String get syncBiometricFailed => 'Biometrics refused.';

  @override
  String get syncBiometricStoreFailed =>
      'Could not store the password in the device keystore.';

  @override
  String get syncDeleteAccount => 'Delete account';

  @override
  String get syncDeleteAccountHint =>
      'Deletes the account and the vault stored on the server.';

  @override
  String get syncDeleteAccountConfirm =>
      'Permanently delete the account and the vault stored on the server? This action cannot be undone.';

  @override
  String get syncAccountDeleted => 'Account deleted from server';

  @override
  String get breachCheck => 'Breach check (Have I Been Pwned)';

  @override
  String get breachCheckHint =>
      'Checks your passwords against the \"Pwned Passwords\" database in k-anonymity: only the first 5 characters of the SHA-1 hash leave the device — never the password itself. Adds a \"Breached\" filter to the vault.';

  @override
  String get filterBreached => 'Breached';

  @override
  String get breachScanFailed => 'Breach check unavailable (network).';

  @override
  String get breachScanFailedHint => 'Check your connection, then try again.';

  @override
  String get breachScanning => 'Checking for breaches…';

  @override
  String get breachScanningHint => 'Results appear as they are confirmed.';

  @override
  String get vaultHistory => 'Vault history';

  @override
  String get vaultHistoryHint =>
      'Previous versions kept on the server, restorable one by one.';

  @override
  String get vaultHistoryEmpty => 'No version stored yet.';

  @override
  String get vaultHistoryUnsupported =>
      'This server does not support vault history.';

  @override
  String get vaultHistoryRestore => 'Restore';

  @override
  String vaultHistoryRestoreConfirm(int version) {
    return 'Restore version $version? The current vault (server and devices) will be replaced by this version.';
  }

  @override
  String get vaultHistoryRestored => 'Version restored';

  @override
  String get vaultHistoryRestoreFailed => 'Restore failed.';

  @override
  String get devices => 'Devices';

  @override
  String get yourDevices => 'Your devices';

  @override
  String get yourDevicesHint => 'Sessions signed in to your sync account.';

  @override
  String get deviceCurrent => 'This device';

  @override
  String get deviceUnknown => 'Device';

  @override
  String get deviceRevoke => 'Revoke';

  @override
  String deviceRevokeConfirm(String label) {
    return 'Revoke the \"$label\" session? That device will be signed out.';
  }

  @override
  String get deviceRevoked => 'Session revoked';

  @override
  String get deviceAlreadyRevoked => 'Session already revoked.';

  @override
  String get deviceRename => 'Rename';

  @override
  String get deviceRenameHint =>
      'Give this device a name so you can recognise it later.';

  @override
  String get deviceRenamed => 'Device renamed';

  @override
  String get devicesUnsupported =>
      'This server does not support session management.';

  @override
  String get changePassword => 'Change password';

  @override
  String get changePasswordHint => 'Change the vault master password';

  @override
  String get newPassword => 'New password';

  @override
  String get confirmNewPassword => 'Confirm new password';

  @override
  String get passwordChanged => 'Password changed';

  @override
  String get vaultErrorMissing => 'No vault found.';

  @override
  String get vaultErrorWrongPassword => 'Incorrect master password.';

  @override
  String get vaultErrorCorrupt => 'Corrupted vault.';

  @override
  String get vaultErrorCreateFailed => 'Vault creation failed.';

  @override
  String get vaultErrorOpenFailed => 'Vault opening failed.';

  @override
  String get vaultErrorSaveFailed => 'Vault saving failed.';

  @override
  String get vaultErrorChangePasswordFailed =>
      'Changing the master password failed.';

  @override
  String vaultErrorWithDetail(String message, String detail) {
    return '$message ($detail)';
  }

  @override
  String get groupsTitle => 'Shared groups';

  @override
  String get groupsTab => 'Groups';

  @override
  String get groupsHint =>
      'A group is a shared KDBX vault: the key comes as a QR code and never goes through the server.';

  @override
  String get groupsEmpty => 'No groups yet.';

  @override
  String get groupCreate => 'Create a group';

  @override
  String get groupCreateHint =>
      'The group is created on the sync server; you own it.';

  @override
  String get groupNameLabel => 'Group name';

  @override
  String get groupJoin => 'Join a group';

  @override
  String get groupJoinHint =>
      'Scan the owner\'s QR code, or paste the share code.';

  @override
  String get groupJoinHintPaste =>
      'Paste the share code given by the group owner.';

  @override
  String get groupScanQr => 'Scan a QR code';

  @override
  String get groupScanHint =>
      'Point the camera at the QR code shown on the owner\'s phone.';

  @override
  String get groupCodeLabel => 'Share code';

  @override
  String get groupCodeInvalid => 'Unreadable code.';

  @override
  String get groupJoinAction => 'Join';

  @override
  String get groupLeave => 'Leave group';

  @override
  String get groupLeaveConfirm =>
      'The group stays for the other members; your local copy of the key is forgotten.';

  @override
  String get groupMembers => 'Members';

  @override
  String get groupRoleOwner => 'owner';

  @override
  String get groupRoleMember => 'member';

  @override
  String get groupAddMember => 'Add a member';

  @override
  String get groupAddMemberHint =>
      'The account must already exist on the sync server.';

  @override
  String get groupEmailLabel => 'Email address';

  @override
  String get groupRevoke => 'Revoke';

  @override
  String get groupRevokeConfirm =>
      'The member is removed and the key rotates: the remaining members must scan the new QR code.';

  @override
  String get groupShareQr => 'Share QR code';

  @override
  String get groupShareQrHint =>
      'Pass it to the members — never to the server.';

  @override
  String get qrEnlarge => 'Enlarge';

  @override
  String get groupNoKey => 'No key for this group: scan the owner\'s QR code.';

  @override
  String get groupEntriesEmpty => 'No entries in this group.';

  @override
  String get groupUnshare => 'Remove from group';

  @override
  String groupUnshareMsg(String title) {
    return '“$title” is removed from the group for every member. Your personal entry is not touched.';
  }

  @override
  String get groupUnshared => 'Removed from the group.';

  @override
  String get groupKeyRotated =>
      'The group key changed (a member was revoked): scan the new QR code.';

  @override
  String get groupErrNotConnected =>
      'Connect the sync server (Settings → Sync) to use groups.';

  @override
  String get groupErrNotMember =>
      'Your account is not a member yet: the owner must add it first.';

  @override
  String get groupErrNetwork => 'Server unreachable.';

  @override
  String get groupErrServer => 'The server refused the operation.';

  @override
  String get groupErrOffline => 'Offline — this action requires the server.';

  @override
  String get groupErrNoCache =>
      'No local copy of this group: connect to the server to download it.';

  @override
  String groupOfflineList(String date) {
    return 'Offline — list from $date.';
  }

  @override
  String groupOfflineReadonly(String date) {
    return 'Offline — read-only (local copy from $date).';
  }

  @override
  String get groupMembersOffline => 'The member list is unavailable offline.';

  @override
  String get groupErrWrongKey =>
      'The key does not decrypt this group: scan the QR code again.';

  @override
  String get groupConflictReloaded =>
      'The group was modified elsewhere: the newest version was loaded.';

  @override
  String get groupNoGroupsForShare => 'Create or join a group first.';

  @override
  String get shareInGroup => 'Share into a group…';

  @override
  String get shareInGroupTotpWarning =>
      'This entry holds a TOTP secret: it is copied as-is into the group.';

  @override
  String groupSharedIn(String name) {
    return 'Shared in “$name”.';
  }

  @override
  String get groupErrNoBlob =>
      'The group vault has not been created yet (interrupted creation).';

  @override
  String get retry => 'Retry';

  @override
  String get groupJoined => 'Group joined.';

  @override
  String groupCreated(String name) {
    return 'Group “$name” created — show its QR code to invite members.';
  }

  @override
  String get groupMemberAdded => 'Member added.';
}
