import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../l10n/app_localizations.dart';
import '../platform/biometric_backend.dart';
import '../platform/biometric_factory.dart';
import '../state/master_password_policy.dart';
import '../state/settings.dart';
import '../state/vault_controller.dart';
import '../sync/http_transport.dart';
import '../sync/sync_service.dart';
import 'vault_error_text.dart';
import 'widgets/busy_button.dart';
import 'widgets/dialog_error_text.dart';
import 'widgets/strength_meter.dart';

/// Écran de déblocage : mot de passe maître, ou création du coffre si
/// aucun fichier n'existe. Biométrie optionnelle (si disponible et activée).
class UnlockScreen extends StatefulWidget {
  const UnlockScreen({super.key});

  @override
  State<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends State<UnlockScreen> {
  final _passwordCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  bool _isCreating = false;
  bool _vaultExists = false;
  BiometricAvailability _biometricAvailability =
      BiometricAvailability.unavailable;
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  /// Indice de position du doigt (fprintd), affiché pendant l'authentification.
  String? _hint;

  static const _storage = FlutterSecureStorage();

  /// Backend biométrique de la plateforme (fprintd sur Linux, local_auth
  /// ailleurs). Créé une fois ; `cancel()` est appelé dans `dispose()`.
  late final BiometricBackend _biometric;

  @override
  void initState() {
    super.initState();
    _biometric = createBiometricBackend();
    _init();
  }

  Future<void> _init() async {
    // Chemin du contrôleur sur lequel on opère — pas le défaut plateforme :
    // dans l'app les deux confondent, en test le contrôleur pointe vers un
    // temporaire et l'écran doit refléter SON état (c'est lui que `unlock()`
    // ouvraura).
    final path = context.read<VaultController>().vaultPath;
    final exists = await VaultController.vaultExists(path: path);
    if (!mounted) return;
    // L'état du coffre d'abord : la sonde biométrique (D-Bus/fprintd sur
    // Linux) peut tarde — l'écran de création/déverrouillage doit s'afficher
    // sans attendre, le bouton biométrie complètera au retour.
    setState(() {
      _vaultExists = exists;
      _isCreating = !exists;
    });
    final availability = await _biometric.availability();
    if (!mounted) return;
    setState(() => _biometricAvailability = availability);
  }

  @override
  void dispose() {
    _biometric.cancel();
    _passwordCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    final password = _passwordCtrl.text;
    final vault = context.read<VaultController>();
    final settings = context.read<Settings>();

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      if (_isCreating) {
        await vault.create(password);
        // Stocke le mdp maître (chiffré par le keystore de la plateforme)
        // pour le déblocage biométrique si activé.
        if (settings.biometricEnabled) {
          await _storage.write(key: 'master_password', value: password);
        }
      } else {
        await vault.unlock(password);
        if (vault.isUnlocked && settings.biometricEnabled) {
          // Met à jour le mdp stocké (au cas où il a changé).
          await _storage.write(key: 'master_password', value: password);
        }
        _showVaultError(vault);
      }
      if (mounted) {
        // Le changement d'état (isUnlocked) fait basculer la racine.
        _passwordCtrl.clear();
        _confirmCtrl.clear();
      }
    } catch (e) {
      // `create()` relance : préférer l'erreur typée du contrôleur (traduite)
      // au `toString()` brut de l'exception. On attrape `Object` et non
      // `Exception` : les échecs de plateforme (`UnsupportedError`,
      // `RangeError`…) sont des `Error` — sans cette branche, le bouton
      // semblait ne rien faire.
      if (mounted) {
        final error = vault.error;
        setState(
          () => _error = error != null
              ? vaultErrorText(AppLocalizations.of(context), error)
              : e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Ouvre le dialogue « Récupérer depuis un serveur » (première ouverture).
  ///
  /// Quel qu'en soit l'issue, l'état réel est revérifié après coup : une
  /// récupération aboutie (ou échouée après téléchargement) a créé le fichier
  /// local — l'écran bascule alors en mode déverrouillage.
  Future<void> _openRecoverDialog() async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _ServerRecoverDialog(),
    );
    if (mounted) await _init();
  }

  /// Affiche (traduite) l'erreur retenue par le contrôleur.
  ///
  /// `unlock()` ne lève pas d'exception : il stocke la raison de l'échec
  /// (`VaultError`) — sans ce report, un mot de passe erroné ne produisait
  /// aucun message.
  void _showVaultError(VaultController vault) {
    if (vault.isUnlocked || !mounted) return;
    final error = vault.error;
    if (error == null) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _error = vaultErrorText(l10n, error));
  }

  Future<void> _biometricUnlock() async {
    final vault = context.read<VaultController>();
    final l10n = AppLocalizations.of(context);

    setState(() {
      _busy = true;
      _error = null;
      // Indice initial (fprintd) : le lecteur n'émet de statut que quand
      // le doigt est posé.
      _hint = l10n.fprintPlacingFinger;
    });

    try {
      final result = await _biometric.authenticate(
        reason: l10n.biometricReason,
        onHint: (hint) {
          if (mounted) setState(() => _hint = _hintText(hint, l10n));
        },
      );
      if (result != BiometricResult.success) {
        if (mounted) {
          setState(() {
            _hint = null;
            _error = _biometricErrorMessage(result, l10n);
          });
        }
        return;
      }
      final stored = await _storage.read(key: 'master_password');
      if (stored == null) {
        if (mounted) {
          setState(() {
            _hint = null;
            _error = l10n.biometricNoPassword;
          });
        }
        return;
      }
      await vault.unlock(stored);
      if (vault.isUnlocked && mounted) {
        _hint = null;
        _passwordCtrl.clear();
      } else {
        _showVaultError(vault);
      }
    } on Exception catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Bouton biométrique : déblocage si prêt, sinon dialogue d'enregistrement
  /// (aucune empreinte enregistrée sur Linux).
  void _onBiometricButton() {
    if (_biometricAvailability == BiometricAvailability.ready) {
      _biometricUnlock();
    } else {
      _showEnrollHintDialog();
    }
  }

  /// Texte localisé d'un statut non terminal de fprintd (position du doigt).
  String _hintText(String status, AppLocalizations l10n) {
    return switch (status) {
      'verify-retry-scan' => l10n.fprintRetryScan,
      'verify-swipe-too-short' => l10n.fprintSwipeTooShort,
      'verify-finger-not-centered' => l10n.fprintNotCentered,
      'verify-remove-and-retry' => l10n.fprintRemoveAndRetry,
      _ => l10n.fprintPlacingFinger,
    };
  }

  /// Message localisé d'un échec biométrique.
  String _biometricErrorMessage(
    BiometricResult result,
    AppLocalizations l10n,
  ) {
    return switch (result) {
      BiometricResult.noMatch => l10n.fprintNoMatch,
      BiometricResult.noReader => l10n.fprintNoDevice,
      BiometricResult.busy => l10n.fprintBusy,
      BiometricResult.denied => l10n.fprintDenied,
      BiometricResult.deviceError => l10n.fprintDeviceError,
      // Annulation / timeout / local_auth (échec non caractérisé).
      _ => l10n.biometricDenied,
    };
  }

  /// Dialogue affiché quand aucune empreinte n'est enregistrée (Linux) :
  /// oriente vers les réglages système, avec un bouton « Revérifier ».
  Future<void> _showEnrollHintDialog() async {
    final l10n = AppLocalizations.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.fprintEnrollHint),
        content: SizedBox(
          width: 320,
          child: Text(l10n.fprintEnrollWhere),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(ctx);
              await _recheckBiometric();
            },
            child: Text(l10n.fprintRecheck),
          ),
        ],
      ),
    );
  }

  /// Relance la vérification de disponibilité (après enregistrement d'une
  /// empreinte dans les réglages système).
  Future<void> _recheckBiometric() async {
    final availability = await _biometric.availability();
    if (mounted) setState(() => _biometricAvailability = availability);
  }

  /// Texte localisé du statut d'avancement (clé → chaîne).
  String _statusText(String? status, AppLocalizations l10n) {
    switch (status) {
      case 'loading':
        return l10n.unlockLoading;
      case 'decrypting':
        return l10n.unlockDecrypting;
      case 'creating':
        return l10n.unlockCreating;
      case 'encrypting':
        return l10n.unlockEncrypting;
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final settings = context.watch<Settings>();
    final l10n = AppLocalizations.of(context);
    final vault = context.watch<VaultController>();

    return Scaffold(
      // Numéro de version en bas de l'écran, centré horizontalement (même valeur
      // que « À propos »). On utilise un Row (hauteur = hauteur du texte) et non
      // un Center, qui serait avide en hauteur et écraserait le formulaire.
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                kAppVersion,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Logo de l'app (icône de l'application, coins arrondis
                    // comme un pictogramme) plutôt qu'une icône générique.
                    ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Image.asset(
                        'assets/logo.png',
                        width: 96,
                        height: 96,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      l10n.appName,
                      style: Theme.of(context).textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _isCreating ? l10n.createVault : l10n.enterMaster,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 32),
                    TextFormField(
                      controller: _passwordCtrl,
                      obscureText: _obscure,
                      autofocus: _isCreating,
                      enabled: !_busy,
                      textInputAction: _isCreating
                          ? TextInputAction.next
                          : TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: l10n.masterPassword,
                        prefixIcon: const Icon(Icons.vpn_key),
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                          onPressed: () => setState(() => _obscure = !_obscure),
                        ),
                      ),
                      // Le minimum ne s'applique qu'à la création : un coffre
                      // créé avant cette règle doit rester ouvrable.
                      validator: (v) {
                        if (!_isCreating) {
                          return (v == null || v.isEmpty) ? l10n.required : null;
                        }
                        return switch (checkMasterPassword(v)) {
                          null => null,
                          MasterPasswordIssue.empty => l10n.required,
                          MasterPasswordIssue.tooShort =>
                            l10n.masterPasswordTooShort,
                        };
                      },
                      onChanged: _isCreating ? (_) => setState(() {}) : null,
                      onFieldSubmitted: _isCreating ? null : (_) => _submit(),
                    ),
                    if (_isCreating) ...[
                      const SizedBox(height: 8),
                      StrengthMeterWidget(
                        password: _passwordCtrl.text,
                        visible: _passwordCtrl.text.isNotEmpty,
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _confirmCtrl,
                        obscureText: true,
                        enabled: !_busy,
                        textInputAction: TextInputAction.done,
                        decoration: InputDecoration(
                          labelText: l10n.confirmPassword,
                          prefixIcon: const Icon(Icons.vpn_key_outlined),
                        ),
                        validator: (v) => (v != _passwordCtrl.text)
                            ? l10n.passwordMismatch
                            : null,
                        onFieldSubmitted: (_) => _submit(),
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _error!,
                        style: TextStyle(color: scheme.error),
                        textAlign: TextAlign.center,
                      ),
                    ],
                    const SizedBox(height: 24),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _busy ? null : _submit,
                        icon: _busy
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Icon(
                                _isCreating ? Icons.add_alert : Icons.lock_open,
                              ),
                        label: Text(
                          _isCreating ? l10n.createVaultBtn : l10n.unlock,
                        ),
                      ),
                    ),
                    // Première ouverture : au lieu de créer un coffre neuf, on
                    // peut récupérer celui déjà stocké sur un serveur de sync
                    // (blob chiffré téléchargé, puis déverrouillé avec SON mot
                    // de passe maître — voir [_ServerRecoverDialog]).
                    if (_isCreating) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _openRecoverDialog,
                        icon: const Icon(Icons.cloud_download),
                        label: Text(l10n.recoverFromServerBtn),
                      ),
                    ],
                    if (_vaultExists &&
                        settings.biometricEnabled &&
                        _biometricAvailability !=
                            BiometricAvailability.unavailable) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _onBiometricButton,
                        icon: const Icon(Icons.fingerprint),
                        label: Text(
                          _biometricAvailability ==
                                  BiometricAvailability.ready
                              ? l10n.biometricUnlock
                              : l10n.fprintSetup,
                        ),
                      ),
                    ],
                    // Indice de position du doigt (fprintd) pendant la
                    // vérification en cours.
                    if (_busy && _hint != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _hint!,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    // Statut d'avancement (chargement, déchiffrement, …) :
                    // visible pendant que le coffre s'ouvre ou se crée.
                    if (_busy && vault.status != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _statusText(vault.status, l10n),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Dialogue « Récupérer depuis un serveur » (première ouverture).
///
/// Connecte au serveur de sync ([SyncService.connect] : session + pull), le
/// coffre serveur — s'il existe — **remplace le fichier local** (blob chiffré,
/// jamais déchiffré ici), puis déverrouille le coffre récupéré avec **son**
/// mot de passe maître. Au succès : le dialogue se ferme et la racine bascule
/// sur le coffre (l'état `isUnlocked` du contrôleur fait le reste).
///
/// Échecs gérés sans fermer le dialogue : champs conservés, erreur affichée
/// en dessous (même convention que le dialogue de connexion des réglages).
class _ServerRecoverDialog extends StatefulWidget {
  const _ServerRecoverDialog();

  @override
  State<_ServerRecoverDialog> createState() => _ServerRecoverDialogState();
}

class _ServerRecoverDialogState extends State<_ServerRecoverDialog> {
  final _urlCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _serverPwCtrl = TextEditingController();
  final _masterPwCtrl = TextEditingController();

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _emailCtrl.dispose();
    _serverPwCtrl.dispose();
    _masterPwCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context);
    final url = _urlCtrl.text.trim();
    final email = _emailCtrl.text.trim();
    final serverPw = _serverPwCtrl.text;
    final masterPw = _masterPwCtrl.text;
    if (url.isEmpty ||
        email.isEmpty ||
        serverPw.isEmpty ||
        masterPw.isEmpty) {
      setState(() => _error = l10n.required);
      return;
    }
    final sync = context.read<SyncService>();
    final vault = context.read<VaultController>();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      // Connexion + téléchargement : un coffre serveur plus récent remplace
      // le fichier local (blob chiffré — voir [SyncService.pullIfNeeded]).
      await sync.connect(url, email, serverPw);
      if (!await VaultController.vaultExists(path: vault.vaultPath)) {
        // Le compte n'a pas de coffre sur le serveur : rien à récupérer.
        if (mounted) {
          setState(() {
            _busy = false;
            _error = l10n.recoverNoVault;
          });
        }
        return;
      }
      // Déverrouille le coffre récupéré avec SON mot de passe maître.
      await vault.unlock(masterPw);
      if (!vault.isUnlocked) {
        if (mounted) {
          setState(() {
            _busy = false;
            // `unlock()` ne lève pas : il retient la raison de l'échec.
            final error = vault.error;
            if (error != null) _error = vaultErrorText(l10n, error);
          });
        }
        return;
      }
      if (mounted) Navigator.pop(context);
    } on Exception catch (e) {
      // Le dialogue reste ouvert : les champs conservent les valeurs saisies,
      // l'erreur s'affiche en dessous.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is SyncException ? e.message : e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.recoverDialogTitle),
      // Défilable : la note sur les deux mots de passe dépasse sur un
      // petit écran.
      scrollable: true,
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _urlCtrl,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'https://…',
                hintText: 'https://sync.example.com',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _emailCtrl,
              enabled: !_busy,
              decoration: InputDecoration(labelText: l10n.syncEmail),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _serverPwCtrl,
              enabled: !_busy,
              obscureText: true,
              decoration: InputDecoration(labelText: l10n.syncPassword),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _masterPwCtrl,
              enabled: !_busy,
              obscureText: true,
              decoration: InputDecoration(labelText: l10n.masterPassword),
            ),
            const SizedBox(height: 12),
            Text(l10n.recoverNote,
                style: Theme.of(context).textTheme.bodySmall),
            DialogErrorText(_error),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        BusyFilledButton(
          busy: _busy,
          label: l10n.recoverBtn,
          onPressed: _submit,
        ),
      ],
    );
  }
}
