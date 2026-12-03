import 'package:flutter/foundation.dart';

/// Vrai si la plateforme a une caméra utilisable par `mobile_scanner`
/// (scan de QR code) : **smartphone / tablette**, c'est-à-dire Android et iOS.
///
/// Ailleurs on ne propose pas le scan :
/// - **web** : pas d'accès caméra fiable depuis l'app (et `mobile_scanner`
///   passe par un flux vidéo navigateur) ;
/// - **Linux / Windows** : `mobile_scanner` n'a pas d'implémentation, un bouton
///   « scanner » n'y ferait qu'ouvrir un écran cassé (c'était le cas avant) ;
/// - **macOS** : techniquement possible (webcam), volontairement exclu pour
///   rester sur « smartphone » — ajouter `TargetPlatform.macOS` ici le jour où
///   c'est voulu.
///
/// Les replis manuels (coller une URI `otpauth://`) restent disponibles
/// partout.
bool get hasCamera =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);
