import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magicpassword/platform/device_label.dart';

/// Nom du canal natif Android — doit rester synchrone avec [deviceLabelChannelName].
const MethodChannel _channel = MethodChannel('magicpassword/device_label');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseOsReleaseName', () {
    test('PRETTY_NAME entre guillemets doubles', () {
      expect(
        parseOsReleaseName('''
ID=fedora
NAME=Fedora
VERSION="41 (Workstation Edition)"
PRETTY_NAME="Fedora Linux 41 (Workstation Edition)"
'''),
        'Fedora Linux 41 (Workstation Edition)',
      );
    });

    test('PRETTY_NAME entre guillemets simples', () {
      expect(
        parseOsReleaseName("PRETTY_NAME='Debian GNU/Linux 12 (bookworm)'\n"),
        'Debian GNU/Linux 12 (bookworm)',
      );
    });

    test('valeur sans guillemets', () {
      expect(parseOsReleaseName('PRETTY_NAME=Arch Linux\n'), 'Arch Linux');
    });

    test('repli sur NAME si PRETTY_NAME absent', () {
      expect(
        parseOsReleaseName('ID=opensuse-tumbleweed\nNAME=openSUSE Tumbleweed\n'),
        'openSUSE Tumbleweed',
      );
    });

    test('PRETTY_NAME vide → NAME', () {
      expect(
        parseOsReleaseName('PRETTY_NAME=""\nNAME=Alpine Linux\n'),
        'Alpine Linux',
      );
    });

    test('aucune des deux clés → null', () {
      expect(parseOsReleaseName('ID=fedora\nVERSION_ID=41\n'), isNull);
    });

    test('lignes sans « = » ignorées', () {
      expect(parseOsReleaseName('garbage\nPRETTY_NAME=X\n'), 'X');
    });
  });

  group('formatAndroidLabel', () {
    test('fabricant + modèle', () {
      expect(formatAndroidLabel('Google', 'Pixel 8'), 'Google Pixel 8');
    });

    test('pas de doublon si le modèle commence déjà par le fabricant', () {
      expect(formatAndroidLabel('Google', 'Google Pixel 8'), 'Google Pixel 8');
    });

    test('préfixe fabricant insensible à la casse', () {
      expect(formatAndroidLabel('samsung', 'Samsung Galaxy S23'),
          'Samsung Galaxy S23');
    });

    test('fabricant seul / modèle seul', () {
      expect(formatAndroidLabel('Samsung', null), 'Samsung');
      expect(formatAndroidLabel(null, 'SM-S911B'), 'SM-S911B');
    });

    test('rien des deux → chaîne vide', () {
      expect(formatAndroidLabel(null, null), '');
      expect(formatAndroidLabel('  ', '  '), '');
    });
  });

  group('resolveDeviceLabel', () {
    tearDown(() {
      resetDeviceLabelCache();
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, null);
    });

    test('Android : constructeur + modèle via le canal natif', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
        expect(call.method, 'deviceInfo');
        return {'manufacturer': 'Google', 'model': 'Pixel 8'};
      });
      expect(await resolveDeviceLabel(), 'Google Pixel 8');
    });

    test('Android : canal indisponible → repli « Android »', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      // Aucun handler mocké : invokeMethod lève MissingPluginException,
      // avalée par le repli — la connexion ne casse jamais.
      expect(await resolveDeviceLabel(), 'Android');
    });

    test('Android : label tronqué au plafond serveur (64 caractères)',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
        return {'manufacturer': 'M', 'model': 'x' * 100};
      });
      expect(await resolveDeviceLabel(), hasLength(64));
    });

    test('Linux : lit /etc/os-release de la machine (ou repli)', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final label = await resolveDeviceLabel();
      // Contenu hôte dépendant : on vérifie le contrat (non vide, plafonné),
      // pas la valeur — la parsing est couvert par parseOsReleaseName.
      expect(label, isNotEmpty);
      expect(label, hasLength(lessThanOrEqualTo(64)));
    });

    test('plateforme sans résolveur dédié : nom de plateforme', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(await resolveDeviceLabel(), 'Windows');
    });

    test('mis en cache : un seul appel au canal natif', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
        calls++;
        return {'manufacturer': 'Google', 'model': 'Pixel 8'};
      });
      await resolveDeviceLabel();
      await resolveDeviceLabel();
      expect(calls, 1);
    });

    test('lecture synchrone : nom de plateforme tant que non résolu',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      // Rien résolu encore (aucune I/O lancée) : la connexion utiliserait
      // « Linux » sans attendre.
      expect(resolveDeviceLabelSync(), 'Linux');

      // Résolution simulée par le canal natif Android…
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_channel, (call) async {
        return {'manufacturer': 'Google', 'model': 'Pixel 8'};
      });
      await resolveDeviceLabel();
      // …et la lecture synchrone le renvoie dès qu'il est abouti.
      expect(resolveDeviceLabelSync(), 'Google Pixel 8');
    });

    test('lecture synchrone : le repli est aussi mis en cache', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      // Canal indisponible (aucun handler mocké) : MissingPluginException
      // avalée → le repli « Android » est résolu et synchroniquement lisible.
      await resolveDeviceLabel();
      expect(resolveDeviceLabelSync(), 'Android');
    });
  });
}