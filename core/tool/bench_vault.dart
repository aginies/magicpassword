// Mesure des chemins coûteux du cœur : création, ouverture, sauvegarde et
// recherche, sur un coffre synthétique.
//
// Usage :
//   dart run tool/bench_vault.dart [entrées] [--kdf=fast]
//
// `--kdf=fast` utilise 16 Mio × 1 (comme les tests) pour mesurer la crypto des
// données sans payer le KDF de production ; par défaut, les paramètres réels du
// coffre personnel (128 Mio × 2) sont utilisés — c'est ce que paie un
// déverrouillage.
//
// Sert de garde-fou lisible en CI (job non bloquant) : une régression de l'ordre
// de grandeur se voit dans la sortie avant d'atteindre un utilisateur.

import 'dart:io';
import 'dart:typed_data';

import 'package:magicpassword_core/magicpassword_core.dart';

const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024, kdfIterations: 1);
const _password = 'bench-master-password';

/// Mesure [body] et renvoie sa durée en millisecondes.
Future<double> _time(Future<void> Function() body) async {
  final sw = Stopwatch()..start();
  await body();
  sw.stop();
  return sw.elapsedMicroseconds / 1000;
}

String _fmt(double ms) => '${ms.toStringAsFixed(1)} ms'.padLeft(9);

Future<void> main(List<String> args) async {
  final count = int.tryParse(args.where((a) => !a.startsWith('--')).join()) ?? 2000;
  final fast = args.contains('--kdf=fast');
  final config = fast ? _fastConfig : const VaultConfig();
  final label = fast ? '16 Mio × 1' : '128 Mio × 2 (production)';

  stdout.writeln('MagicPassword — mesure du cœur');
  stdout.writeln('  entrées : $count');
  stdout.writeln('  KDF     : $label');
  stdout.writeln('  plateforme : ${Platform.operatingSystem} '
      '(${Platform.numberOfProcessors} cœurs)');
  stdout.writeln('');

  // 1) Création (un KDF + sérialisation initiale).
  late UnlockedVault vault;
  final createMs = await _time(() async {
    vault = await VaultFile.create(_password, config: config);
  });

  // 2) Remplissage (hors mesure de la crypto : c'est du montage de test).
  final fillSw = Stopwatch()..start();
  for (var i = 0; i < count; i++) {
    final entry = vault.rootGroup.createEntry()
      ..title = 'Site $i'
      ..username = 'user$i@example.com'
      ..url = 'https://site$i.example.com'
      ..password = 'mot-de-passe-$i-${'x' * 8}'
      ..notes = 'note de test pour l\'entrée $i';
    if (i % 10 == 0) entry.tags = 'groupe${i % 5}';
  }
  fillSw.stop();

  // 3) Sauvegarde (sérialisation KDBX4 + enveloppe) — le coût d'un clic
  //    « favori » avant le dirty check.
  late Uint8List blob;
  final saveMs = await _time(() async {
    blob = await vault.save();
  });

  // 4) Ouverture (KDF + envelope + parsing KDBX).
  final openMs = await _time(() async {
    vault = await VaultFile.open(blob, _password);
  });

  // 5) Recherche : première passe (construction du texte indexable) puis
  //    passes chaudes (ce que paie une frappe).
  const query = 'user4242@example.com';
  final coldMs = await _time(() async => vault.search(query));
  final warmMs = await _time(() async {
    for (var i = 0; i < 10; i++) {
      vault.search(query);
    }
  });

  stdout.writeln('  création (KDF)            ${_fmt(createMs)}');
  stdout.writeln('  ouverture (KDF + parse)   ${_fmt(openMs)}');
  stdout.writeln('  sauvegarde (blob ${blob.length ~/ 1024} Ko)  ${_fmt(saveMs)}');
  stdout.writeln('  recherche à froid         ${_fmt(coldMs)}');
  stdout.writeln('  recherche à chaud (÷10)   ${_fmt(warmMs / 10)}');
  stdout.writeln(
    '  montage des entrées       ${_fmt(fillSw.elapsedMicroseconds / 1000)}'
    '  (hors mesure)',
  );
  stdout.writeln('');

  // Le débit d'écriture utile : ce que l'utilisateur attend d'une sauvegarde.
  final kbps = (blob.length / 1024) / (saveMs / 1000);
  stdout.writeln('  débit de sauvegarde       ${kbps.toStringAsFixed(0)} Ko/s');
}
