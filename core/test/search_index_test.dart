import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Index de recherche des entrées.
///
/// La recherche plein texte est appelée à chaque frappe, sur l'isolate UI : elle
/// ne doit toucher ni à `toLowerCase()` ni aux champs personnalisés de chaque
/// entrée à ce rythme. `Entry.searchText` (mémoïsé, invalidé à l'écriture) est
/// la seule chaîne parcourue — ces tests verrouillent les deux propriétés
/// (mémoïsation *et* invalidation), puis un seuil de temps large.
///
/// Light KDF for fast tests (same logic as the default).
const _fastConfig = VaultConfig(kdfMemoryKiB: 16 * 1024);

void main() {
  test('searchText est mémoïsé (même chaîne pour un nouveau wrapper)', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    vault.rootGroup.createEntry()
      ..title = 'GitHub'
      ..username = 'alice'
      ..url = 'https://github.com';

    // Chaque accès à `entries` alloue de nouveaux wrappers : le mémo est porté
    // par l'objet KDBX sous-jacent, donc il survit.
    final first = vault.entries.first.searchText;
    final second = vault.entries.first.searchText;
    expect(identical(first, second), isTrue, reason: 'mémoïsé');
    expect(first, contains('github'));
    expect(first, contains('alice'));
    expect(first, isNot(contains('GitHub')), reason: 'en minuscules');
  });

  test('searchText est invalidé par une écriture', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry()..title = 'Ancien';
    expect(entry.searchText, contains('ancien'));

    entry.title = 'Nouveau';
    expect(entry.searchText, contains('nouveau'));
    expect(entry.searchText, isNot(contains('ancien')));

    // Un champ personnalisé compte aussi (le mémo couvre tout le texte).
    entry.setCustomField('Serveur', 'db-prod');
    expect(entry.searchText, contains('db-prod'));

    // Écrire la même valeur ne casse pas le mémo.
    final before = entry.searchText;
    entry.title = 'Nouveau';
    expect(identical(entry.searchText, before), isTrue);
  });

  test('la recherche couvre tags, champs personnalisés et passkey', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final entry = vault.rootGroup.createEntry()
      ..title = 'Compte'
      ..tags = 'travail,perso'
      ..passkeyRelyingParty = 'example.com';
    entry.setCustomField('Compte', 'billing-42');

    for (final query in ['travail', 'billing-42', 'example.com', 'compte']) {
      expect(
        vault.search(query).map((e) => e.title),
        contains('Compte'),
        reason: '« $query » doit trouver l\'entrée',
      );
    }
    expect(vault.search('inexistant'), isEmpty);
    // Tous les mots doivent correspondre.
    expect(vault.search('compte facture'), isEmpty);
  });

  test('recherche : 5 000 entrées sous 10 ms (index mémoïsé)', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    for (var i = 0; i < 5000; i++) {
      vault.rootGroup.createEntry()
        ..title = 'Site $i'
        ..username = 'user$i@example.com'
        ..url = 'https://site$i.example.com'
        ..notes = 'note $i';
    }

    // Première passe : construction du texte indexable de chaque entrée.
    final cold = Stopwatch()..start();
    expect(vault.search('site 4242'), hasLength(1));
    cold.stop();

    // Passes suivantes : seules les comparaisons de sous-chaînes restent.
    final warm = Stopwatch()..start();
    for (var i = 0; i < 10; i++) {
      expect(vault.search('user4242@example.com'), hasLength(1));
    }
    warm.stop();
    final perPass = warm.elapsedMicroseconds / 10 / 1000;

    // Seuil volontairement large (≥ 10× la mesure locale) : il attrape une
    // régression d'algorithme, pas la lenteur d'une machine de CI.
    expect(
      perPass,
      lessThan(10),
      reason: 'une passe de recherche sur 5 000 entrées : '
          '${perPass.toStringAsFixed(2)} ms (à froid : '
          '${cold.elapsedMilliseconds} ms)',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}
