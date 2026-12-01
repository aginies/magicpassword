import 'dart:async';

import 'package:flutter/foundation.dart';

/// Minuterie d'auto-verrouillage : redémarre à chaque interaction
/// utilisateur, déclenche [onLock] après [timeout] d'inactivité.
class AutoLock {
  AutoLock({required this.timeout, required this.onLock});

  /// Délai d'inactivité avant verrouillage.
  final Duration timeout;

  /// Callback appelé au verrouillage.
  final VoidCallback onLock;

  Timer? _timer;

  bool get isArmed => _timer != null;

  /// (Re)démarre la minuterie. Sans effet si [timeout] est nul.
  void reset() {
    _timer?.cancel();
    _timer = null;
    if (timeout <= Duration.zero) return;
    _timer = Timer(timeout, () {
      _timer = null;
      onLock();
    });
  }

  /// Annule la minuterie sans déclencher le verrouillage.
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
