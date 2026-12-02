import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:magicpassword_core/magicpassword_core.dart' show StrengthMeter;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'state/settings.dart';
import 'state/vault_controller.dart';
import 'sync/sync_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Chemin du coffre (répertoire documents de l'app).
  await VaultController.initVaultPath();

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
  vault.onSaved = sync.pushAfterSave;

  // Un pull a remplacé le fichier local par un coffre serveur plus récent :
  // si le coffre est déverrouillé, le recharger — d'abord avec le mot de passe
  // maître retenu en mémoire (transparent, aucun re-verrouillage), sinon avec
  // celui du stockage sécurisé (biométrie), et en dernier recours
  // reverrouiller (le prochain déverrouillage lira le nouveau fichier). Sans
  // ça, l'UI resterait sur les anciennes entrées et le prochain save
  // écraserait les données tirées du serveur.
  sync.onLocalReplaced = () async {
    if (!vault.isUnlocked) return;
    try {
      if (await vault.reloadAfterExternalChange()) return;
    } catch (_) {
      // Nouveau fichier chiffré avec un autre mot de passe maître (changé sur
      // un autre appareil) : on tombe aux replis, puis au re-verrouillage.
    }
    String? stored;
    try {
      stored = await const FlutterSecureStorage().read(key: 'master_password');
    } catch (_) {}
    if (stored != null && stored.isNotEmpty) {
      try {
        await vault.reloadFromDisk(stored);
        return;
      } catch (_) {}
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

  // Restaure la session de sync (local, rapide) avant l'UI.
  await sync.restoreSession();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settings),
        ChangeNotifierProvider.value(value: vault),
        ChangeNotifierProvider.value(value: sync),
      ],
      child: const MagicPasswordApp(),
    ),
  );
}
