import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:magicpassword_core/magicpassword_core.dart' show StrengthMeter;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'state/group_controller.dart';
import 'state/settings.dart';
import 'state/vault_controller.dart';
import 'storage/group_cache.dart';
import 'storage/vault_storage_io.dart' show vaultPathFromArgs;
import 'sync/breach_api.dart';
import 'sync/sync_service.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();

  // Chemin du coffre : dossier de données de l'app (`~/.local/share/
  // magicpassword` sous Linux), avec migration d'un coffre resté dans
  // Documents. `--vault <chemin>` (ou la variable d'environnement
  // `MAGICPASSWORD_VAULT`) permet d'imposer un emplacement précis — utile
  // pour un coffre portable, un disque chiffré dédié ou les tests.
  final customVaultPath = vaultPathFromArgs(args, Platform.environment);
  await VaultController.initVaultPath(vaultPath: customVaultPath);

  // Pré-construit les dictionnaires zxcvbn (~30 ms, une fois) pour que le
  // premier mètre de force soit immédiat.
  StrengthMeter.shared.warmUp();

  final settings = await Settings.load();
  final prefs = await SharedPreferences.getInstance();

  // Contrôleur du coffre (source de vérité).
  final vault = VaultController();

  // Service de sync : opère sur le blob chiffré (E2E), avant le
  // déverrouillage. Après chaque sauvegarde locale, pousse le blob.
  final sync = SyncService(vaultPath: vault.vaultPath, prefs: prefs);

  // Contrôleur des groupes de partage : un groupe est un coffre KDBX partagé
  // (même protocole que la sync du coffre) ; la clé du groupe arrive par QR et
  // reste dans le keystore de la plateforme. Elle est aussi déposée sur le
  // serveur **scellée** avec la clé du coffre personnel (`vaultKey`) : les
  // autres appareils du même compte la retrouvent sans rescanner le QR.
  // Cache local des groupes (lecture hors ligne) : même résolution de
  // dossier que le coffre personnel, sous-répertoire `groups/`.
  final groupCache = await GroupCache.defaultDir();

  final groups = GroupController(
    clientFactory: sync.openGroupClient,
    selfEmail: () => sync.email,
    vaultKey: () => vault.keyMaterial,
    // Chaque rechargement de la liste des groupes purge les tags
    // `partagé:<groupe>` orphelins du coffre personnel (groupe supprimé ou
    // quitté) : sinon l'entrée continuerait d'afficher un partage fantôme.
    onGroupsSynced: (names) => vault.pruneSharedTags(names),
    cache: groupCache,
  );

  vault.onSaved = sync.pushAfterSave;

  // Vérification des fuites (opt-in) : scanner k-anonymat branché sur l'API
  // publique « Pwned Passwords ». Seuls les 5 premiers caractères du SHA-1
  // de chaque mot de passe peuvent quitter l'appareil, et uniquement si
  // l'utilisateur active le réglage *et* choisit le filtre « Compromis ».
  final breach = createBreachScanner();
  vault.breachScanner = breach.scan;
  // Verrouillage → vidage du cache des réponses k-anonymat (hygiène
  // mémoire) : il survivrait sinon à toute la session.
  vault.onBreachCacheClear = breach.clearCache;
  vault.breachCheckEnabled = settings.breachCheckEnabled;
  settings.addListener(
      () => vault.breachCheckEnabled = settings.breachCheckEnabled);

  // Un pull a remplacé le fichier local par un coffre serveur plus récent :
  // si le coffre est déverrouillé, le recharger avec le mot de passe maître
  // retenu en mémoire (transparent, aucun re-verrouillage). Si le rechargement
  // échoue (mot de passe changé à distance sur un autre appareil), reverrouiller
  // immédiatement pour forcer la réauthentification de l'utilisateur.
  sync.onLocalReplaced = () async {
    if (!vault.isUnlocked) return;
    try {
      if (await vault.reloadAfterExternalChange()) return;
    } catch (_) {
      // Nouveau fichier chiffré avec un autre mot de passe maître (changé sur
      // un autre appareil) : re-verrouillage immédiat.
    }
    vault.lock();
  };

  // Tire un coffre serveur plus récent à chaque retour au premier plan
  // (réception des mises à jour sur un second appareil, sans redémarrage).
  sync.observeAppLifecycle();

  // Informe le service de sync de l'état de verrouillage du coffre à chaque
  // changement : la synchro automatique (minuterie + retour au premier plan)
  // ne s'exécute que si le coffre est déverrouillé — pas de sync quand il faut
  // saisir le mot de passe maître. À l'ouverture, un sync immédiat est lancé.
  vault.addListener(() => sync.setVaultUnlocked(vault.isUnlocked));

  // Le coffre du groupe est déchiffré avec la clé du groupe : au verrouillage
  // du coffre personnel, on efface aussi ce contenu et la clé de la mémoire.
  vault.addListener(() {
    if (!vault.isUnlocked) groups.closeGroup();
  });

  // Restaure la session de sync (local, rapide) avant l'UI.
  await sync.restoreSession();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: vault),
        ChangeNotifierProvider.value(value: sync),
        ChangeNotifierProvider.value(value: groups),
      ],
      child: const MagicPasswordApp(),
    ),
  );
}
