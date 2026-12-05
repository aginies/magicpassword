import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Nom d'appareil lisible envoyé au serveur de synchronisation à la
/// connexion/reconnexion (`deviceLabel`, ≤ 64 caractères côté serveur), affiché
/// par « Vos appareils » pour reconnaître un appareil avant de le révoquer.
///
/// Résolution par plateforme :
/// - **Android** : `Build.MANUFACTURER` + `Build.MODEL` via le canal natif
///   [deviceLabelChannelName] (« Google Pixel 8 ») — aucune permission ;
/// - **Linux** : `PRETTY_NAME` de `/etc/os-release` (« Fedora Linux 41
///   (Workstation Edition) ») ;
/// - **ailleurs** (et en repli sur le moindre échec) : nom de la plateforme.
///
/// Le label est purement cosmétique : tout échec (canal natif indisponible,
/// `/etc/os-release` illisible) retombe silencieusement sur le nom de
/// plateforme — la connexion ne casse jamais pour un label.
const String deviceLabelChannelName = 'magicpassword/device_label';

/// Plafond appliqué côté serveur (`Db` : label tronqué à 64 caractères) — on
/// tronque aussi ici pour que ce que voit l'utilisateur corresponde à ce qui
/// est stocké.
const int _maxLabelLength = 64;

final MethodChannel _channel = MethodChannel(deviceLabelChannelName);

Future<String>? _cached;
String? _resolved;

/// Résout le nom d'appareil (canal natif Android / `/etc/os-release` Linux),
/// une seule fois, puis **met en cache**. Déclenché en fire-and-forget à la
/// construction de `SyncService` : les connexions lisent
/// [resolveDeviceLabelSync] et n'attendent jamais cette résolution.
Future<String> resolveDeviceLabel() => _cached ??= _resolve();

/// Lecture **synchrone** du label : le nom résolu si la résolution a abouti,
/// sinon le nom de plateforme. La connexion l'utilise sans attendre — un
/// label cosmétique ne doit jamais retenir un login (et sous FakeAsync, les
/// tests widget, une I/O réelle ne complète jamais sans `runAsync`).
String resolveDeviceLabelSync() => _resolved ?? _platformName();

/// Vide le cache (tests).
@visibleForTesting
void resetDeviceLabelCache() {
  _cached = null;
  _resolved = null;
}

Future<String> _resolve() async {
  String? label;
  try {
    label = await switch (defaultTargetPlatform) {
      TargetPlatform.android => _androidLabel(),
      TargetPlatform.linux => _linuxLabel(),
      _ => Future<String?>.value(null),
    };
  } catch (_) {
    // Canal natif ou fichier en échec : repli sur le nom de plateforme — la
    // connexion ne casse ni ne bloque jamais pour un label cosmétique.
  }
  final resolved = (label == null || label.trim().isEmpty)
      ? _platformName()
      : label.trim();
  _resolved = resolved.length > _maxLabelLength
      ? resolved.substring(0, _maxLabelLength)
      : resolved;
  return _resolved!;
}

/// `{manufacturer, model}` du canal natif (`MainActivity.kt`) → « Google
/// Pixel 8 ». Lève [MissingPluginException] hors Android natif — avalée par
/// [_resolve].
Future<String?> _androidLabel() async {
  final info = await _channel.invokeMethod<Map<Object?, Object?>>(
      'deviceInfo');
  return formatAndroidLabel(info?['manufacturer'] as String?,
      info?['model'] as String?);
}

/// `PRETTY_NAME` de `/etc/os-release` ; `null` si fichier absent ou illisible
/// (l'enveloppe [Future] propage l'erreur, [_resolve] la retombe en repli).
Future<String?> _linuxLabel() async {
  final file = File('/etc/os-release');
  if (!await file.exists()) return null;
  return parseOsReleaseName(await file.readAsString());
}

/// Nom de la plateforme seul — le label historique, repli partout.
String _platformName() => switch (defaultTargetPlatform) {
      TargetPlatform.android => 'Android',
      TargetPlatform.iOS => 'iOS',
      TargetPlatform.macOS => 'macOS',
      TargetPlatform.windows => 'Windows',
      TargetPlatform.linux => 'Linux',
      _ => 'Appareil',
    };

/// Lit un contenu `/etc/os-release` : préfère `PRETTY_NAME`, repli sur `NAME`.
/// Gère les valeurs entre guillemets doubles **ou** simples ; `null` si aucune
/// des deux clés n'y est (ou toutes vides).
@visibleForTesting
String? parseOsReleaseName(String content) {
  String? pretty;
  String? name;
  for (final line in const LineSplitter().convert(content)) {
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    final key = line.substring(0, eq).trim();
    if (key != 'PRETTY_NAME' && key != 'NAME') continue;
    var value = line.substring(eq + 1).trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    if (key == 'PRETTY_NAME' && (pretty == null || pretty.isEmpty)) {
      pretty = value;
    }
    if (key == 'NAME' && (name == null || name.isEmpty)) name = value;
  }
  if (pretty != null && pretty.trim().isNotEmpty) return pretty.trim();
  if (name != null && name.trim().isNotEmpty) return name.trim();
  return null;
}

/// « Google Pixel 8 » : fabricant + modèle, **sans doublon** si le modèle
/// commence déjà par le fabricant (insensible à la casse). Chaîne vide si rien
/// des deux — l'appelant retombe alors sur le nom de plateforme.
@visibleForTesting
String formatAndroidLabel(String? manufacturer, String? model) {
  final m = (model ?? '').trim();
  final f = (manufacturer ?? '').trim();
  if (m.isEmpty) return f;
  if (f.isEmpty) return m;
  if (m.toLowerCase().startsWith(f.toLowerCase())) return m;
  return '$f $m';
}