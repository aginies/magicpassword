import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../lock/user_activity.dart';
import '../../platform/biometric_backend.dart';
import '../../platform/biometric_factory.dart';
import '../../sync/sync_client.dart';
import '../../sync/sync_service.dart';

/// Dialogue de reconnexion au serveur de sync (session expirée).
///
/// La config (adresse + e-mail) est déjà connue : on ne demande que le mot de
/// passe du **compte** — ou rien du tout si la reconnexion par biométrie est
/// activée et qu'un mot de passe est mémorisé (empreinte / Face ID débloque le
/// secret, voir `SyncCredentials`).
///
/// Ouvert depuis les réglages (« Se reconnecter ») et depuis l'indicateur
/// « Hors ligne » de la barre supérieure.
///
/// [biometric] est injectable pour les tests ; à défaut, le backend de la
/// plateforme est créé puis libéré ici.
Future<void> showSyncReconnectDialog(
  BuildContext context, {
  BiometricBackend? biometric,
}) async {
  final sync = context.read<SyncService>();
  final l10n = AppLocalizations.of(context);
  final backend = biometric ?? createBiometricBackend();
  final ownsBackend = biometric == null;

  // Sonde biométrique lancée mais **pas attendue** : le dialogue doit
  // s'ouvrir immédiatement (un tap sur « Hors ligne » sans réaction donne
  // l'impression d'une app figée). Le bouton empreinte apparaît si — et
  // quand — la sonde répond.
  final canBiometric = _probeBiometric(sync, backend);

  if (context.mounted) {
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => _SyncReconnectDialog(
          sync: sync,
          l10n: l10n,
          backend: backend,
          canBiometric: canBiometric,
        ),
      );
    } finally {
      if (ownsBackend) backend.cancel();
    }
  }
}

/// Délai au-delà duquel on renonce à proposer la biométrie.
const _probeTimeout = Duration(seconds: 2);

/// `true` seulement si le réglage est actif, qu'un mot de passe est mémorisé
/// pour ce compte et que le matériel est prêt.
///
/// Ne lève jamais et ne bloque jamais durablement : les deux appels peuvent
/// rester suspendus (D-Bus fprintd sans service, trousseau verrouillé sans
/// agent de déverrouillage) — on retombe alors sur « pas de biométrie », la
/// saisie du mot de passe restant toujours possible.
Future<bool> _probeBiometric(SyncService sync, BiometricBackend backend) async {
  if (!sync.biometricReconnect) return false;
  try {
    final ready = await backend.availability().timeout(_probeTimeout);
    if (ready != BiometricAvailability.ready) return false;
    return await sync.hasStoredPassword.timeout(_probeTimeout);
  } catch (_) {
    return false;
  }
}

class _SyncReconnectDialog extends StatefulWidget {
  const _SyncReconnectDialog({
    required this.sync,
    required this.l10n,
    required this.backend,
    required this.canBiometric,
  });

  final SyncService sync;
  final AppLocalizations l10n;
  final BiometricBackend backend;

  /// Résultat de la sonde biométrique (voir [_probeBiometric]) : le bouton
  /// empreinte n'apparaît que s'il vaut `true`.
  final Future<bool> canBiometric;

  @override
  State<_SyncReconnectDialog> createState() => _SyncReconnectDialogState();
}

class _SyncReconnectDialogState extends State<_SyncReconnectDialog> {
  final _pwCtrl = TextEditingController();
  bool _busy = false;
  bool _canBiometric = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.canBiometric.then((available) {
      if (mounted && available) setState(() => _canBiometric = true);
    });
  }

  @override
  void dispose() {
    _pwCtrl.dispose();
    super.dispose();
  }

  /// Ferme le dialogue via le navigateur qui l'héberge (sa propre route).
  ///
  /// Jamais de `pop()` sur autre chose : une route de trop fermée laisserait
  /// la racine sans écran (fond noir).
  void _close() {
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  /// Reconnexion avec le mot de passe saisi.
  Future<void> _submit() async {
    final pw = _pwCtrl.text;
    if (pw.isEmpty) {
      setState(() => _error = widget.l10n.required);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.sync.reconnect(pw);
      _close();
    } on Exception catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is SyncException ? e.message : e.toString();
        });
      }
    } catch (e) {
      // `Error` inattendu (bug, plugin natif) : on rend la main plutôt que de
      // laisser le bouton bloqué sur son indicateur de progression.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  /// Reconnexion par biométrie : authentification, puis lecture du mot de passe
  /// mémorisé (jamais exposé à l'UI).
  Future<void> _submitBiometric() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.backend.authenticate(
        reason: widget.l10n.syncBiometricReason,
      );
      if (result != BiometricResult.success) {
        if (mounted) {
          setState(() {
            _busy = false;
            _error = _biometricError(result);
          });
        }
        return;
      }
      final ok = await widget.sync.reconnectWithStoredPassword();
      if (!mounted) return;
      if (!ok) {
        // Réglage actif mais aucun secret lisible (keystore vidé depuis,
        // autre compte) : on renvoie vers la saisie.
        setState(() {
          _busy = false;
          _error = widget.l10n.syncBiometricNoPassword;
        });
        return;
      }
      _close();
    } on SyncAuthException {
      // Secret périmé (mot de passe changé ailleurs) : le service l'a oublié.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = widget.l10n.syncBiometricStale;
        });
      }
    } on Exception catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is SyncException ? e.message : e.toString();
        });
      }
    } catch (e) {
      // Idem `_submit` : jamais de bouton bloqué sur un `Error` natif.
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  /// Message localisé d'un échec biométrique (fprintd distingue les cas,
  /// `local_auth` renvoie seulement « annulé »).
  String _biometricError(BiometricResult result) =>
      switch (result) {
        BiometricResult.noMatch => widget.l10n.fprintNoMatch,
        BiometricResult.noReader => widget.l10n.fprintNoDevice,
        BiometricResult.busy => widget.l10n.fprintBusy,
        BiometricResult.denied => widget.l10n.fprintDenied,
        BiometricResult.deviceError => widget.l10n.fprintDeviceError,
        _ => widget.l10n.syncBiometricFailed,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = widget.l10n;
    return AlertDialog(
      title: Text(l10n.syncReconnect),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.sync.serverUrl ?? '',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              onChanged: (_) => UserActivity.ping(),
              controller: _pwCtrl,
              decoration: InputDecoration(labelText: l10n.syncPassword),
              obscureText: true,
              enabled: !_busy,
              autofocus: !_canBiometric,
              onSubmitted: (_) => _busy ? null : _submit(),
            ),
            if (_canBiometric) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _submitBiometric,
                icon: const Icon(Icons.fingerprint),
                label: Text(l10n.syncBiometricReconnect),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : _close,
          child: Text(l10n.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(l10n.syncReconnect),
        ),
      ],
    );
  }
}
