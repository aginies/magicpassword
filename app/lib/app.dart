import 'package:flutter/services.dart' show KeyDownEvent, KeyRepeatEvent;
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'l10n/app_localizations.dart';
import 'l10n/delegates.dart';
import 'lock/auto_lock.dart';
import 'lock/user_activity.dart';
import 'platform/secure_clipboard.dart';
import 'state/group_controller.dart';
import 'state/settings.dart';
import 'state/vault_controller.dart';
import 'ui/about_screen.dart';
import 'ui/groups_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/text_scale.dart';
import 'ui/theme.dart';
import 'ui/unlock_screen.dart';
import 'ui/vault_screen.dart';
import 'ui/widgets/sync_progress.dart';

/// Racine de l'app : bascule entre l'écran de déblocage et le coffre
/// déverrouillé (deux onglets : Coffre / Réglages).
class MagicPasswordApp extends StatelessWidget {
  const MagicPasswordApp({super.key});

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<Settings>();
    return MaterialApp(
      title: 'MagicPassword',
      debugShowCheckedModeBanner: false,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: settings.locale,
      theme: AppTheme.light(),
      darkTheme: AppTheme.dark(amoled: settings.amoled),
      themeMode: settings.themeMode,
      // Taille du texte des réglages (Apparence), appliquée par-dessus celle
      // du système : elle couvre aussi les dialogues, les menus et le voile
      // de sync, tous construits sous ce `builder`.
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final textScaler = settings.textScale == 1
            ? media.textScaler
            : ScaledTextScaler(media.textScaler, settings.textScale);
        return MediaQuery(
          data: media.copyWith(textScaler: textScaler),
          child: child ?? const SizedBox.shrink(),
        );
      },
      // Voile modal pendant les opérations de sync bloquantes (pull,
      // connexion) : couvre l'écran de déverrouillage comme le coffre.
      home: const SyncProgressGate(child: RootShell()),
    );
  }
}

/// Coquille racine : déblocage ou coffre déverrouillé.
///
/// Elle surveille le passage déverrouillé → verrouillé pour refermer les
/// surfaces modales vivant **au-dessus** d'elle : `showDialog`,
/// `showModalBottomSheet` et les menus poussent leur route sur le navigateur
/// **racine**, pas dans la coquille. Sans ce nettoyage, un dialogue
/// (changement de mot de passe, connexion au serveur, confirmation de
/// suppression…) resterait affiché par-dessus l'écran de déverrouillage après
/// un auto-verrouillage. Les routes poussées *dans* la coquille (détail,
/// édition) sont, elles, détruites avec `UnlockedShell`.
class RootShell extends StatefulWidget {
  const RootShell({super.key});

  @override
  State<RootShell> createState() => _RootShellState();
}

class _RootShellState extends State<RootShell> {
  VaultController? _vault;
  bool _wasUnlocked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final vault = context.read<VaultController>();
    if (identical(vault, _vault)) return;
    _vault?.removeListener(_onVaultChanged);
    _vault = vault;
    _wasUnlocked = vault.isUnlocked;
    vault.addListener(_onVaultChanged);
  }

  @override
  void dispose() {
    _vault?.removeListener(_onVaultChanged);
    super.dispose();
  }

  void _onVaultChanged() {
    final unlocked = _vault?.isUnlocked ?? false;
    if (unlocked == _wasUnlocked) return;
    _wasUnlocked = unlocked;
    if (unlocked) return;
    // Verrouillage : refermer les modales du navigateur racine. Au frame
    // suivant — on peut être au milieu d'une notification ou d'un build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context, rootNavigator: true).popUntil((r) => r.isFirst);
    });
  }

  @override
  Widget build(BuildContext context) {
    final unlocked = context.watch<VaultController>().isUnlocked;
    return unlocked ? const UnlockedShell() : const UnlockScreen();
  }
}

/// Coffre déverrouillé : quatre onglets (Coffre / Groupes / Réglages / À propos).
class UnlockedShell extends StatefulWidget {
  const UnlockedShell({super.key});

  @override
  State<UnlockedShell> createState() => _UnlockedShellState();
}

class _UnlockedShellState extends State<UnlockedShell> {
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    final vault = context.watch<VaultController>();
    final settings = context.watch<Settings>();
    final l10n = AppLocalizations.of(context);

    return _AutoLockTicker(
      timeout: settings.autoLockDuration,
      enabled: !settings.autoLockNever,
      onLock: () {
        vault.lock();
        context.read<GroupController>().lock();
        SecureClipboard.clearIfSecretPresent();
      },
      // Sous-navigateur dédié au coffre déverrouillé : les routes poussées
      // (détail, édition) vivent ici, pas sur le navigateur racine. Au
      // verrouillage, RootShell remplace UnlockedShell par UnlockScreen et ce
      // sous-navigateur (toutes ses routes) est détruit — plus d'écran
      // d'édition orphelin sur un coffre verrouillé (crash « vault is locked »).
      child: Navigator(
        initialRoute: '/',
        onGenerateRoute: (settings) => MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: IndexedStack(
              index: _index,
              children: [
                const VaultScreen(),
                // Groupes de partage : sa place est dans la barre du bas, à
                // côté du coffre — on y partage des entrées, c'est un usage de
                // tous les jours, pas un réglage. L'onglet reste visible même
                // sans compte de sync : l'écran explique alors quoi configurer
                // (et l'IndexedStack garde des index stables).
                GroupsScreen(active: _index == 1),
                const SettingsScreen(),
                const AboutScreen(),
              ],
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _index,
              onDestinationSelected: (i) => setState(() => _index = i),
              // Icônes seules : la barre passait l'essentiel de sa hauteur
              // sous des libellés (« Coffre », « Réglages », « À propos »).
              // Ils restent exposés en info-bulle et pour les lecteurs
              // d'écran (le `label` d'une destination sert de sémantique).
              labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
              height: 64,
              destinations: [
                NavigationDestination(
                  icon: const Icon(Icons.lock_outline),
                  selectedIcon: const Icon(Icons.lock),
                  label: l10n.vault,
                ),
                NavigationDestination(
                  // Même glyphe dans les deux états : le « groups » plein
                  // (selectedIcon) est illisible à 24 px — la silhouette du
                  // personnage central se referme en un pavé plein et les
                  // deux personnages de côté tombent à quelques pixels
                  // gris : l'onglet ouvert ne montre plus qu'une barre
                  // verticale. L'outlined reste net, et la pastille
                  // d'indicateur + la couleur onSecondaryContainer suffisent
                  // à marquer la sélection.
                  icon: const Icon(Icons.groups_outlined),
                  label: l10n.groupsTab,
                ),
                NavigationDestination(
                  icon: const Icon(Icons.settings_outlined),
                  selectedIcon: const Icon(Icons.settings),
                  label: l10n.settings,
                ),
                NavigationDestination(
                  icon: const Icon(Icons.info_outline),
                  selectedIcon: const Icon(Icons.info),
                  label: l10n.about,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Widget qui redémarre la minuterie d'auto-lock à chaque interaction.
///
/// Deux sources d'activité, car aucune ne suffit seule :
///  - les `PointerEvent` du sous-arbre (appuis, glissements, défilements) ;
///  - les touches : `KeyEvent` d'un clavier physique — ils remontent la chaîne
///    de focus, un `Listener` ne les voit pas ; ils sont donc captés par le
///    `Focus` racine de ce widget ;
///  - la frappe au clavier tactile (Android/iOS), qui ne produit ni l'un ni
///    l'autre : les champs de saisie signalent leurs modifications par
///    [UserActivity.ping] (voir `lib/lock/user_activity.dart`).
class _AutoLockTicker extends StatefulWidget {
  const _AutoLockTicker({
    required this.timeout,
    required this.enabled,
    required this.onLock,
    required this.child,
  });

  final Duration timeout;
  final bool enabled;
  final VoidCallback onLock;
  final Widget child;

  @override
  State<_AutoLockTicker> createState() => _AutoLockTickerState();
}

class _AutoLockTickerState extends State<_AutoLockTicker> {
  late AutoLock _autoLock;
  DateTime _lastReset = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void initState() {
    super.initState();
    UserActivity.beats.addListener(_onActivity);
    _rebuildTimer();
  }

  @override
  void didUpdateWidget(covariant _AutoLockTicker old) {
    super.didUpdateWidget(old);
    if (old.timeout != widget.timeout || old.enabled != widget.enabled) {
      _rebuildTimer();
    }
  }

  void _rebuildTimer() {
    _autoLock = AutoLock(
      timeout: widget.enabled ? widget.timeout : Duration.zero,
      onLock: widget.onLock,
    );
    _autoLock.reset();
  }

  /// Toute interaction (pointeur, touche physique, frappe) redémarre la
  /// minuterie : le timer ne « court » que pendant l'inactivité réelle.
  /// Throttlé à 1 reset/s pour ne pas recréer le Timer à chaque mouvement de
  /// souris (le timeout est en minutes, bien plus grand que la fenêtre).
  void _onActivity() {
    final now = DateTime.now();
    if (now.difference(_lastReset) < const Duration(seconds: 1)) return;
    _lastReset = now;
    _autoLock.reset();
  }

  @override
  void dispose() {
    UserActivity.beats.removeListener(_onActivity);
    _autoLock.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Clavier physique : les `KeyEvent` partent du nœud focalisé et remontent
    // la chaîne de focus, donc ce nœud ancêtre les reçoit. `canRequestFocus:
    // false` + `skipTraversal` : il ne prend jamais le focus et ne perturbe pas
    // la navigation au clavier. `ignored` laisse l'événement suivre son chemin
    // (champ de saisie, raccourcis).
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent || event is KeyRepeatEvent) _onActivity();
        return KeyEventResult.ignored;
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _onActivity(),
        onPointerMove: (_) => _onActivity(),
        onPointerUp: (_) => _onActivity(),
        child: widget.child,
      ),
    );
  }
}
