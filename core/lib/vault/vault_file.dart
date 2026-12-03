import 'dart:convert' show utf8;
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:kdbx/kdbx.dart';
import 'package:pqcrypto/pqcrypto.dart' hide sha256;
import 'package:pointycastle/api.dart';
import 'package:pointycastle/key_derivators/api.dart';
import 'package:pointycastle/key_derivators/argon2.dart';

import '../pqc/aes_gcm.dart';
import '../pqc/hkdf.dart' as mpq;
import '../pqc/hybrid_kem.dart';
import '../pqc/x25519.dart';
import 'envelope.dart';
import 'entry.dart';
import 'group.dart';

/// Coffre MagicPassword : KDBX4 enveloppé d'une couche PQC.
///
/// ```
/// mot de passe
///   └─ Argon2d (1×, sel partagé) ──► clé KDF
///        ├─ clé KEM hybride (ML-KEM-768 + X25519)  [dérivée, vérifiée]
///        └─ clé du KDBX4 interne (cache, pas de 2e KDF)
/// KDBX4 interne : AES-256, MasterSeed tourné à chaque sauvegarde
/// Enveloppe : AES-256-GCM(sessionKey) sur le KDBX4, nonce frais à chaque sauvegarde
/// ```
///
/// À l'ouverture : un seul Argon2d. La vérification du mot de passe est la
/// comparaison des clés publiques KEM dérivées (échec →
/// [WrongPasswordException]) ; la déchiffrement AES-GCM interne est le
/// détecteur de tamponnement (tag).
///
/// À la sauvegarde : zéro KDF (clé en cache), encapsulation KEM éphémère
/// fraîche, nonce GCM frais.
class VaultFile {
  VaultFile._();

  // Contextes HKDF (stables, versionnés avec le format).
  static final Uint8List _kemSeedInfo =
      Uint8List.fromList('mpq1-kem-seed'.codeUnits);
  static final Uint8List _x25519Info =
      Uint8List.fromList('mpq1-x25519'.codeUnits);

  static final KyberKem _kem = KyberKem(KyberLevel.kem768);

  static final KdbxFormat _kdbx = KdbxFormat();

  // -------------------------------------------------------------------
  // Création
  // -------------------------------------------------------------------

  /// Crée un nouveau coffre avec le mot de passe maître [password].
  static Future<UnlockedVault> create(
    String password, {
    String name = 'MagicPassword',
    VaultConfig config = const VaultConfig(),
  }) async {
    final outerSalt = _random(Envelope.saltLength);
    final argon = _deriveKdf(password, outerSalt, config);
    final (pk, _) = _deriveKemKeyPair(argon);

    // Header KDBX4 : KDF = Argon2 avec le même sel et les mêmes paramètres
    // que la couche externe → le KDBX4 interne reste ouvrable avec le mot de
    // passe maître par un logiciel tiers (KeePassXC).
    //
    // `M` est stocké en **octets** dans le header : c'est l'unité du format
    // KDBX4 (KeePass 2.x `Argon2Kdf.DefaultMemory = 64 * 1024 * 1024`) ; le
    // KDF divise par la taille de bloc Argon2 (1024) avant l'appel.
    final header = KdbxHeader.createV4();
    final kdf = header.readKdfParameters;
    KdfField.salt.write(kdf, outerSalt);
    KdfField.memory.write(kdf, config.kdfMemoryKiB * 1024);
    KdfField.iterations.write(kdf, config.kdfIterations);
    KdfField.parallelism.write(kdf, config.kdfParallelism);
    KdfField.version.write(kdf, config.kdfVersion);
    header.writeKdfParameters(kdf);

    final cached = CachedKeyCredentials(
      transformedKey: argon,
      kdfFingerprint: header.kdfFingerprint,
    );
    final file = _kdbx.create(cached, name, header: header);
    return UnlockedVault(
      file: file,
      cachedKey: cached,
      envelope: EnvelopeHeader(
        version: Envelope.currentVersion,
        kdfMemoryKiB: config.kdfMemoryKiB,
        kdfIterations: config.kdfIterations,
        kdfParallelism: config.kdfParallelism,
        kdfVersion: config.kdfVersion,
        outerSalt: outerSalt,
        kemPublicKey: pk,
      ),
    );
  }

  // -------------------------------------------------------------------
  // Ouverture
  // -------------------------------------------------------------------

  /// Ouvre un coffre avec le mot de passe maître [password].
  ///
  /// Lève [WrongPasswordException] si le mot de passe est incorrect,
  /// [CorruptVaultException] si le fichier est illisible,
  /// [UnsupportedVaultException] si le format est inconnu.
  static Future<UnlockedVault> open(Uint8List bytes, String password) async {
    final (header, kemCt, nonce, ciphertext, aad) = Envelope.parse(bytes);

    // 1) Le seul KDF de l'ouverture.
    final argon = _deriveKdf(
      password,
      header.outerSalt,
      VaultConfig(
        kdfMemoryKiB: header.kdfMemoryKiB,
        kdfIterations: header.kdfIterations,
        kdfParallelism: header.kdfParallelism,
        kdfVersion: header.kdfVersion,
      ),
    );

    // 2) Vérification du mot de passe : les clés publiques dérivées doivent
    //    correspondre à celles stockées dans l'enveloppe.
    final (pk, sk) = _deriveKemKeyPair(argon);
    if (!_constantTimeEqual(pk, header.kemPublicKey)) {
      throw const WrongPasswordException();
    }

    // 3) Décapsulation KEM → session key.
    final Uint8List ss;
    try {
      ss = HybridKem.decapsulate(sk, kemCt);
    } on Exception {
      throw const WrongPasswordException(
        'authentication failed (wrong password or tampered vault)',
      );
    }

    // 4) Déchiffrement AES-GCM du KDBX4 interne (tag = détecteur de
    //    tamponnement, y compris sur l'en-tête lié via AAD).
    final Uint8List inner;
    try {
      inner = AesGcm.decrypt(ss, nonce, ciphertext, aad: aad);
    } on InvalidCipherTextException {
      throw const WrongPasswordException(
        'authentication failed (wrong password or tampered vault)',
      );
    }

    // 5) Ouverture du KDBX4 interne avec la clé KDF en cache (pas de 2e KDF).
    final KdbxFile file;
    try {
      final fingerprint = KdbxFormat.kdbx4KdfFingerprint(inner);
      file = await _kdbx.read(
        inner,
        CachedKeyCredentials(transformedKey: argon, kdfFingerprint: fingerprint),
      );
    } on KdbxException catch (e) {
      throw CorruptVaultException('inner KDBX4: $e', cause: e);
    }

    return UnlockedVault(
      file: file,
      cachedKey: CachedKeyCredentials(
        transformedKey: argon,
        kdfFingerprint: file.kdfFingerprint,
      ),
      envelope: EnvelopeHeader(
        version: header.version,
        kdfMemoryKiB: header.kdfMemoryKiB,
        kdfIterations: header.kdfIterations,
        kdfParallelism: header.kdfParallelism,
        kdfVersion: header.kdfVersion,
        outerSalt: header.outerSalt,
        kemPublicKey: header.kemPublicKey,
      ),
    );
  }

  // -------------------------------------------------------------------
  // Sauvegarde
  // -------------------------------------------------------------------

  /// Sauvegarde le coffre ouvert : zéro KDF, encapsulation KEM éphémère
  /// fraîche, nonce GCM frais, MasterSeed du KDBX4 tourné.
  static Future<Uint8List> save(UnlockedVault vault) async {
    return _seal(
      vault.file,
      vault.envelope.outerSalt,
      vault.envelope.kemPublicKey,
      VaultConfig(
        kdfMemoryKiB: vault.envelope.kdfMemoryKiB,
        kdfIterations: vault.envelope.kdfIterations,
        kdfParallelism: vault.envelope.kdfParallelism,
        kdfVersion: vault.envelope.kdfVersion,
      ),
    );
  }

  // -------------------------------------------------------------------
  // Interne
  // -------------------------------------------------------------------

  static Future<Uint8List> _seal(
    KdbxFile file,
    Uint8List outerSalt,
    Uint8List pk,
    VaultConfig config,
  ) async {
    final Uint8List inner;
    try {
      inner = await file.save();
    } on KdbxException catch (e) {
      throw CorruptVaultException('inner KDBX4 save: $e', cause: e);
    }
    final (ct, ss) = HybridKem.encapsulate(pk);
    final nonce = _random(12);
    final header = EnvelopeHeader(
      version: Envelope.currentVersion,
      kdfMemoryKiB: config.kdfMemoryKiB,
      kdfIterations: config.kdfIterations,
      kdfParallelism: config.kdfParallelism,
      kdfVersion: config.kdfVersion,
      outerSalt: outerSalt,
      kemPublicKey: pk,
    );
    final aad = Envelope.encodeHeader(header, ct, nonce);
    final ciphertext = AesGcm.encrypt(ss, nonce, inner, aad: aad);
    return Envelope.encode(
      header,
      ct,
      nonce,
      ciphertext,
    );
  }

  /// Argon2d (pointycastle) — l'unique KDF du coffre.
  ///
  /// Entrée : la clé composite KDBX4 `SHA-256(SHA-256(UTF-8(mot de passe)))`,
  /// identique à `Credentials.composite(...).compositeKey()` du fork kdbx,
  /// donc le KDBX4 interne reste ouvrable avec le seul mot de passe par un
  /// logiciel tiers.
  ///
  /// Variante Argon2d et non Argon2id : le format KDBX4/KeePass 2.x ne définit
  /// que l'Argon2d (`Argon2Kdf.cs` appelle l'implémentation de référence avec
  /// `Argon2_d`), et le fork ne pase pas d'autre type au KDF. Utiliser
  /// Argon2id ici rendrait le KDBX4 interne indéchiffrable ailleurs, ou
  /// imposerait un second KDF (double coût au déverrouillage) : on garde un
  /// seul KDF, donc la variante compatible avec le format.
  static Uint8List _deriveKdf(
    String password,
    Uint8List salt,
    VaultConfig config,
  ) {
    // L'entrée du KDF est la clé composite KDBX4, calculée comme KeePass :
    // KeyData = SHA-256(mot de passe UTF-8), composite = SHA-256(KeyData).
    // C'est ce que fait `Credentials.composite(...).compositeKey()` du fork ;
    // on le reproduit ici pour que le KDBX4 interne s'ouvre avec le seul mot
    // de passe par n'importe quel lecteur KDBX4.
    final keyData =
        Uint8List.fromList(sha256.convert(utf8.encode(password)).bytes);
    final input = Uint8List.fromList(sha256.convert(keyData).bytes);
    final generator = Argon2BytesGenerator()
      ..init(
        Argon2Parameters(
          Argon2Parameters.ARGON2_d,
          salt,
          desiredKeyLength: 32,
          iterations: config.kdfIterations,
          memory: config.kdfMemoryKiB,
          lanes: config.kdfParallelism,
          version: config.kdfVersion,
        ),
      );
    return generator.process(input);
  }

  /// Dérive la paire de clés KEM hybride de la clé KDF (déterministe).
  static (Uint8List pk, Uint8List sk) _deriveKemKeyPair(Uint8List argon) {
    final zeros = Uint8List(32);
    final seed64 = mpq.Hkdf.derive(
      ikm: argon,
      salt: zeros,
      info: _kemSeedInfo,
      length: 64,
    );
    final (ek, dk) = _kem.generateKeyPair(seed64);
    final xsk = mpq.Hkdf.derive(
      ikm: argon,
      salt: zeros,
      info: _x25519Info,
      length: 32,
    );
    final xpk = X25519.publicKeyFromSecret(xsk);
    final pk = Uint8List(HybridKem.publicKeyLen)
      ..setRange(0, HybridKem.ekLen, ek)
      ..setRange(HybridKem.ekLen, HybridKem.publicKeyLen, xpk);
    final sk = Uint8List(HybridKem.secretKeyLen)
      ..setRange(0, HybridKem.dkLen, dk)
      ..setRange(HybridKem.dkLen, HybridKem.secretKeyLen, xsk);
    return (pk, sk);
  }

  static Uint8List _random(int length) {
    final rng = Random.secure();
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = rng.nextInt(256);
    }
    return out;
  }

  static bool _constantTimeEqual(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}

/// Coffre déverrouillé en mémoire.
///
/// Conserver cette instance pendant toute la session déverrouillée : la
/// sauvegarde ne relance aucun KDF.
///
/// Appeler [lock] pour effacer la clé KDF en mémoire.
class UnlockedVault {
  UnlockedVault({
    required KdbxFile file,
    required this.cachedKey,
    required this.envelope,
  }) : _file = file;

  final KdbxFile _file;

  /// Clé KDF en cache (pour les sauvegardes sans re-dérivation).
  ///
  /// Mutable : [changePassword] la remplace par la clé dérivée du nouveau mot
  /// de passe (l'ancienne est mise à zéro).
  CachedKeyCredentials cachedKey;

  /// En-tête de l'enveloppe (sel, clé publique KEM, paramètres KDF).
  ///
  /// Mutable : [changePassword] remplace la clé publique KEM par celle dérivée
  /// du nouveau mot de passe.
  EnvelopeHeader envelope;

  bool _isLocked = false;

  /// Indique si le coffre a été verrouillé.
  bool get isLocked => _isLocked;

  void _checkUnlocked() {
    if (_isLocked) {
      throw StateError('vault is locked');
    }
  }

  /// Fichier KDBX4 interne brut.
  ///
  /// Échappatoire vers l'API du package kdbx (meta, binaires, merge,
  /// `kdfFingerprint`…). Pour l'arbre des groupes et des entrées, passer par
  /// [rootGroup] : c'est le seul point d'entrée prévu, avec
  /// [Entry.kdbxEntry] et [Group.kdbxGroup] comme autres échappatoires.
  KdbxFile get file {
    _checkUnlocked();
    return _file;
  }

  /// Nom du coffre.
  String get name => file.body.meta.databaseName.get() ?? '';

  // -----------------------------------------------------------------
  // API typée (Entry / Group)
  // -----------------------------------------------------------------

  /// Racine du coffre (wrapper typé) — **le seul point d'entrée sur l'arbre**.
  ///
  /// Il n'y a pas d'autre accesseur de racine : pour l'API brute, voir
  /// [file], [Entry.kdbxEntry] et [Group.kdbxGroup].
  Group get rootGroup => Group(file.body.rootGroup);

  /// Corbeille (recycle bin) KDBX4, null tant qu'aucune suppression n'a eu
  /// lieu.
  ///
  /// [Group.removeEntry] et [Group.removeGroup] y déplacent leur objet ; la
  /// corbeille est exclue de [entries], [groups] et [search].
  Group? get recycleBin {
    final trash = file.recycleBin;
    return trash == null ? null : Group(trash);
  }

  /// Entrées de la corbeille, sous-groupes inclus (wrapper typé).
  ///
  /// Même ordre post-fixe que [entries]. Vide si la corbeille n'existe pas.
  List<Entry> get trashEntries {
    final trash = file.recycleBin;
    if (trash == null) return const [];
    return trash.getAllEntries().map((e) => Entry(e)).toList();
  }

  /// Restaure [entry] — retirée de la corbeille — dans son groupe d'origine,
  /// ou à la racine si ce groupe n'existe plus (supprimé à son tour, ou qui
  /// est lui-même dans la corbeille).
  ///
  /// [entry] doit se trouver dans la corbeille ; sinon [ArgumentError]. Le
  /// fichier est laissé sale : c'est à l'appelant de [save].
  void restoreEntry(Entry entry) {
    final kdbxEntry = entry.kdbxEntry;
    if (!kdbxEntry.isInRecycleBin()) {
      throw ArgumentError.value(entry, 'entry', 'is not in the recycle bin');
    }
    final previous = kdbxEntry.previousParentGroup.get();
    KdbxGroup? target;
    if (previous != null) {
      try {
        target = file.findGroupByUuid(previous);
      } on StateError {
        target = null;
      }
    }
    if (target == null || _isInRecycleBin(target)) {
      target = file.body.rootGroup;
    }
    file.move(kdbxEntry, target);
  }

  /// Supprime **définitivement** [entry] : irréversible, et écrit un
  /// enregistrement de suppression que la synchronisation rejouera partout.
  ///
  /// [entry] doit se trouver dans la corbeille ; sinon [ArgumentError]. Le
  /// fichier est laissé sale : c'est à l'appelant de [save].
  void deleteEntryPermanently(Entry entry) {
    final kdbxEntry = entry.kdbxEntry;
    if (!kdbxEntry.isInRecycleBin()) {
      throw ArgumentError.value(entry, 'entry', 'is not in the recycle bin');
    }
    file.deletePermanently(kdbxEntry);
  }

  /// Vide la corbeille : suppression **définitive** de toutes ses entrées
  /// (irréversible, synchronisée). La corbeille elle-même est conservée.
  ///
  /// Le fichier est laissé sale : c'est à l'appelant de [save].
  void emptyTrash() {
    final trash = file.recycleBin;
    if (trash == null) return;
    for (final entry in trash.getAllEntries()) {
      file.deletePermanently(entry);
    }
  }

  /// Vrai si [group] est la corbeille ou l'un de ses sous-groupes.
  bool _isInRecycleBin(KdbxGroup group) {
    final trash = file.recycleBin;
    if (trash == null) return false;
    return group == trash ||
        trash.getAllGroups().contains(group) ||
        group.getAllGroups().contains(trash);
  }

  /// Nom du groupe d'origine d'une entrée de la corbeille — celui où elle
  /// sera restaurée. Vide si c'était la racine ou si le groupe n'existe plus.
  String trashOriginalGroupName(Entry entry) {
    final kdbxEntry = entry.kdbxEntry;
    final prevUuid = kdbxEntry.previousParentGroup.get();
    if (prevUuid == null) return '';
    try {
      final group = file.findGroupByUuid(prevUuid);
      if (group == file.body.rootGroup) return '';
      return group.name.get() ?? '';
    } on StateError {
      return '';
    }
  }

  /// Toutes les entrées du coffre, sous-groupes inclus (wrapper typé),
  /// **corbeille exclue**.
  ///
  /// Ordre post-fixe (sous-groupes profonds d'abord, racine en dernier) et
  /// wrappers jetables — voir « Wrappers : identité et comparaison » sur
  /// [Group].
  List<Entry> get entries {
    final excluded = _recycleBinGroups;
    return file.body.rootGroup
        .getAllEntries()
        .where((e) => !excluded.contains(e.parent))
        .map((e) => Entry(e))
        .toList();
  }

  /// Tous les groupes du coffre (wrapper typé), la racine et la **corbeille**
  /// exclues.
  ///
  /// Même ordre post-fixe que [Group.allGroups] : les sous-groupes les plus
  /// profonds arrivent en premier.
  List<Group> get groups {
    final excluded = _recycleBinGroups;
    return file.body.rootGroup
        .getAllGroups()
        .where((g) => g != file.body.rootGroup && !excluded.contains(g))
        .map((g) => Group(g))
        .toList();
  }

  /// Les groupes de la corbeille, elle comprise — vide s'il n'y en a pas.
  Set<KdbxGroup> get _recycleBinGroups {
    final trash = file.recycleBin;
    return trash == null ? const {} : trash.getAllGroups().toSet();
  }

  /// Recherche plein texte. Chaque mot de [query] doit apparaître
  /// (insensible à la casse) dans au moins un des champs de l'entrée
  /// (titre, URL, utilisateur, notes, tags, champs personnalisés).
  /// Retourne toutes les entrées si [query] est vide.
  ///
  /// La corbeille n'est pas cherchée (comme KeePass, qui marque la corbeille
  /// `EnableSearching = false`) ; voir [recycleBin].
  List<Entry> search(String query) {
    final tokens = query
        .trim()
        .split(RegExp(r'\s+'))
        .where((t) => t.isNotEmpty)
        .map((t) => t.toLowerCase())
        .toList();
    if (tokens.isEmpty) return entries;
    return entries.where((entry) => _matchesQuery(entry, tokens)).toList();
  }

  /// Détecte les mots de passe réutilisés : chaque liste regroupée contient
  /// 2 entrées ou plus qui partagent exactement le même mot de passe.
  ///
  /// Les entrées sans mot de passe, ou au mot de passe vide, sont ignorées.
  /// Le regroupement se fait sur l'**empreinte SHA-256** (hexadécimal) du mot
  /// de passe, pas sur sa valeur en clair : la table de regroupement ne
  /// conserve aucun secret (un dump mémoire ou un journal n'en révèle rien), et
  /// l'appelant retrouve les valeurs via [Entry.password] s'il en a besoin.
  ///
  /// La clé est le digest en hexadécimal plutôt qu'un objet `Digest` : ce nom
  /// est porté à la fois par `package:crypto` et `package:pointycastle/api`.
  List<List<Entry>> duplicatePasswords() {
    final byDigest = <String, List<Entry>>{};
    for (final entry in entries) {
      final password = entry.password;
      if (password == null || password.isEmpty) continue;
      final digest = sha256.convert(utf8.encode(password)).toString();
      byDigest.putIfAbsent(digest, () => <Entry>[]).add(entry);
    }
    return byDigest.values.where((group) => group.length >= 2).toList();
  }

  static bool _matchesQuery(Entry entry, List<String> tokens) {
    final haystacks = [
      entry.title,
      entry.url,
      entry.username,
      entry.notes,
      entry.tags,
      // Attributs passkey (champs standards, donc absents de customFields) :
      // le relying party et l'identifiant de credential sont les valeurs
      // qu'on cherche le plus.
      entry.passkeyRelyingParty,
      entry.passkeyUsername,
      entry.passkeyCredentialId,
      entry.passkeyUserHandle,
      ...entry.customFields.values,
    ]
        .map((s) => s.toLowerCase())
        .toList();
    return tokens.every((token) => haystacks.any((h) => h.contains(token)));
  }

  /// Sauvegarde le coffre (zéro KDF).
  Future<Uint8List> save() {
    _checkUnlocked();
    return VaultFile.save(this);
  }

  /// Change le mot de passe maître.
  ///
  /// Génère un nouveau sel KDF aléatoire, re-dérive la clé KDF et la paire de
  /// clés KEM hybride depuis [newPassword] avec les mêmes paramètres KDF que
  /// l'enveloppe courante, puis met à jour l'état en mémoire et l'en-tête KDBX4
  /// interne. L'ancienne clé KDF est mise à zéro.
  ///
  /// Le changement n'est persisté que par un [save] ultérieur : le fichier
  /// sur disque contient l'ancienne enveloppe (ancien mot de passe) tant que
  /// la sauvegarde n'a pas eu lieu. Un seul KDF est exécuté (celui du nouveau
  /// mot de passe).
  Future<void> changePassword(String newPassword) async {
    _checkUnlocked();
    final config = VaultConfig(
      kdfMemoryKiB: envelope.kdfMemoryKiB,
      kdfIterations: envelope.kdfIterations,
      kdfParallelism: envelope.kdfParallelism,
      kdfVersion: envelope.kdfVersion,
    );
    // 1) Nouveau sel KDF aléatoire et nouvelle clé KDF (l'unique KDF de l'opération).
    final newSalt = VaultFile._random(Envelope.saltLength);
    final newArgon = VaultFile._deriveKdf(newPassword, newSalt, config);
    // 2) Nouvelle paire de clés KEM (déterministe depuis la clé KDF).
    final (newPk, _) = VaultFile._deriveKemKeyPair(newArgon);
    // 3) Met à jour le sel KDF dans le header KDBX4 interne pour que le KDBX4
    //    interne reste ouvrable par un logiciel tiers avec le mot de passe maître.
    final kdf = file.header.readKdfParameters;
    KdfField.salt.write(kdf, newSalt);
    file.header.writeKdfParameters(kdf);
    // 4) Nouvelle clé en cache. Elle est installée sur le KdbxFile interne
    //    ([file.credentials]) : c'est elle que la sauvegarde utilise pour
    //    re-chiffrer le KDBX4 interne. L'ancienne clé est mise à zéro.
    final oldKey = cachedKey.transformedKey;
    final newCredentials = CachedKeyCredentials(
      transformedKey: newArgon,
      kdfFingerprint: file.header.kdfFingerprint,
    );
    file.credentials = newCredentials;
    cachedKey = newCredentials;
    oldKey.fillRange(0, oldKey.length, 0);
    envelope = EnvelopeHeader(
      version: envelope.version,
      kdfMemoryKiB: envelope.kdfMemoryKiB,
      kdfIterations: envelope.kdfIterations,
      kdfParallelism: envelope.kdfParallelism,
      kdfVersion: envelope.kdfVersion,
      outerSalt: newSalt,
      kemPublicKey: newPk,
    );
  }

  /// Verrouille le coffre et efface la clé KDF en mémoire (mise à zéro).
  void lock() {
    if (_isLocked) return;
    _isLocked = true;
    cachedKey.transformedKey.fillRange(0, cachedKey.transformedKey.length, 0);
  }
}
