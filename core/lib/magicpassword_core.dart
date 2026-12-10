/// MagicPassword — cœur du coffre en Dart pur (zéro C / zéro FFI).
///
/// ## Coffre
///
/// - [VaultFile] : création / ouverture / sauvegarde du coffre — un KDBX4
///   enveloppé d'une couche PQC (ML-KEM-768 + X25519, AES-256-GCM, en-tête
///   lié en AAD).
/// - [UnlockedVault] : coffre déverrouillé en mémoire. La sauvegarde ne
///   relance aucun KDF ; [UnlockedVault.lock] efface la clé KDF.
/// - [Envelope] / [EnvelopeHeader] : format binaire `MPQ1` et son en-tête.
/// - [VaultConfig] : durcissement du KDF (mémoire, itérations, parallélisme).
///
/// ## Modèle typé
///
/// - [Entry] : champs standard KDBX4 (titre, URL, utilisateur, mot de passe,
///   notes, tags, OTP), carte bancaire, identité, champs personnalisés, favori.
/// - [Group] : sous-groupes, entrées, CRUD. La suppression passe par la
///   corbeille KDBX4 ; la suppression définitive est un opt-in explicite.
/// - [UnlockedVault.search] (plein texte, multi-mots) et
/// - [UnlockedVault.duplicatePasswords] (mots de passe réutilisés).
///
/// Les échappatoires vers l'API basse sont [Entry.kdbxEntry] et
/// [Group.kdbxGroup].
///
/// ## Groupes de partage
///
/// - [GroupKeyCode] : la clé `K_g` d'un groupe, encodée en QR/code base32.
/// - [GroupKeySeal] : `K_g` scellée pour les **autres appareils du même
///   compte** (chiffrée sous la clé du coffre personnel, déposée sur le
///   serveur qui n'y lit rien).
///
/// ## Outils
///
/// - [PasswordGenerator] : générateur de mots de passe.
/// - [GnuPGArmor] : détection / validation structurelle des blocs GnuPG
///   ASCII-armored (clé publique / privée) stockés par [Entry].
/// - [StrengthMeter] : mètre de robustesse (zxcvbn) → [StrengthResult],
///   [StrengthLevel], [StrengthFeedback].
///
/// ## Import / export
///
/// - [parsePasswordCsv] / [exportPasswordCsv] : CSV des navigateurs
///   (Chrome, Firefox, Safari, Bitwarden, KeePass) ;
/// - [planImport] : classe un import en ajouts / doublons / conflits avant
///   toute écriture.
///
/// ## Primitives crypto
///
/// - [HybridKem] : KEM hybride ML-KEM-768 + X25519.
/// - [X25519] (RFC 7748), [Hkdf] (RFC 5869), [AesGcm] (AES-256-GCM).
///
/// Voir le `README.md` à la racine du dépôt pour l'architecture complète, le
/// format de l'enveloppe, le fork `core/kdbx` et les limites connues.
library;

export 'import/import_plan.dart';
export 'import/password_csv.dart';
export 'vault/kdbx_exchange.dart';
export 'vault/vault_path.dart';
export 'pqc/aes_gcm.dart';
export 'pqc/hkdf.dart';
export 'pqc/hybrid_kem.dart';
export 'pqc/x25519.dart';
export 'vault/breach.dart';
export 'vault/envelope.dart';
export 'vault/entry.dart';
export 'vault/generator.dart';
export 'vault/gnupg.dart';
export 'vault/group.dart';
export 'vault/group_key.dart';
export 'vault/group_key_seal.dart';
export 'vault/qr_share.dart';
export 'vault/strength.dart';
export 'vault/totp.dart';
export 'vault/vault_file.dart';
