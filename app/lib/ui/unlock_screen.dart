import 'dart:io' show Platform;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';
import 'package:provider/provider.dart';

import '../app_version.dart';
import '../l10n/app_localizations.dart';
import '../state/settings.dart';
import '../state/vault_controller.dart';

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
  bool _biometricAvailable = false;
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  static const _storage = FlutterSecureStorage();

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final exists = await VaultController.vaultExists();
    bool bio = false;
    try {
      final la = LocalAuthentication();
      bio = await la.canCheckBiometrics;
    } catch (_) {
      bio = false;
    }
    if (!mounted) return;
    setState(() {
      _vaultExists = exists;
      _isCreating = !exists;
      _biometricAvailable = bio;
    });
  }

  @override
  void dispose() {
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
      }
      if (mounted) {
        // Le changement d'état (isUnlocked) fait basculer la racine.
        _passwordCtrl.clear();
        _confirmCtrl.clear();
      }
    } on Exception catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _biometricUnlock() async {
    final vault = context.read<VaultController>();
    final la = LocalAuthentication();
    final l10n = AppLocalizations.of(context);

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final ok = await la.authenticate(
        localizedReason: l10n.biometricReason,
        // Windows Hello ne supporte pas biometricOnly (le plugin lève
        // UnsupportedError) : le PIN peut servir de repli — comportement de
        // la plateforme. Biométrie stricte ailleurs (Android/iOS/macOS).
        biometricOnly: !Platform.isWindows,
      );
      if (!ok) {
        if (mounted) setState(() => _error = l10n.biometricDenied);
        return;
      }
      final stored = await _storage.read(key: 'master_password');
      if (stored == null) {
        if (mounted) {
          setState(() => _error = l10n.biometricNoPassword);
        }
        return;
      }
      await vault.unlock(stored);
      if (vault.isUnlocked && mounted) {
        _passwordCtrl.clear();
      }
    } on Exception catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
                      validator: (v) =>
                          (v == null || v.isEmpty) ? l10n.required : null,
                      onFieldSubmitted: _isCreating ? null : (_) => _submit(),
                    ),
                    if (_isCreating) ...[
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
                    if (_vaultExists &&
                        _biometricAvailable &&
                        settings.biometricEnabled) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _biometricUnlock,
                        icon: const Icon(Icons.fingerprint),
                        label: Text(l10n.biometricUnlock),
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
