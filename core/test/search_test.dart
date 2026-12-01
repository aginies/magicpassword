import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests de la recherche plein texte et de la détection de doublons.
///
/// KDF allégé (16 MiB, 2 itérations) pour des tests rapides.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Coffre avec 3 entrées : GitHub, Gmail (même mdp que GitHub) et Banque.
Future<UnlockedVault> _createVault() async {
  final vault = await VaultFile.create('master', config: _fastConfig);
  final root = vault.rootGroup;

  final github = root.createEntry();
  github.title = 'GitHub';
  github.url = 'https://github.com';
  github.username = 'aginies';
  github.password = 's3cr3t!';
  github.notes = 'mon repo dev';

  final gmail = root.createEntry();
  gmail.title = 'Gmail';
  gmail.url = 'https://mail.google.com';
  gmail.username = 'aginies@gmail.com';
  gmail.password = 's3cr3t!'; // doublon
  gmail.notes = 'mail';

  final bank = root.createEntry();
  bank.title = 'Banque';
  bank.url = 'https://bank.fr';
  bank.username = 'client';
  bank.password = 'other!';
  bank.notes = 'compte bancaire';

  return vault;
}

void main() {
  test('recherche : plein texte, insensible à la casse', () async {
    final vault = await _createVault();
    expect(vault.search('github').length, 1);
    expect(vault.search('github').first.title, 'GitHub');

    expect(vault.search('GITHUB').length, 1);

    // Match sur l'URL
    expect(vault.search('mail.google.com').length, 1);
    expect(vault.search('mail.google.com').first.title, 'Gmail');

    // Match sur les notes
    expect(vault.search('bancaire').length, 1);
    expect(vault.search('bancaire').first.title, 'Banque');
  });

  test('recherche : multi-mots, tous les mots doivent matcher', () async {
    final vault = await _createVault();
    // « github dev » : titre GitHub + notes « dev »
    expect(vault.search('github dev').length, 1);
    expect(vault.search('github dev').first.title, 'GitHub');

    // « github mail » : aucun entré n'a les deux tokens
    expect(vault.search('github mail').length, 0);
  });

  test('recherche : requête vide retourne tout', () async {
    final vault = await _createVault();
    expect(vault.search('').length, 3);
    expect(vault.search('   ').length, 3);
  });

  test('recherche : matche les champs personnalisés', () async {
    final vault = await _createVault();
    vault.entries.first.setCustomField('Company', 'Acme Corp');
    expect(vault.search('Acme').length, 1);
    expect(vault.search('Acme').first.title, 'GitHub');
  });

  test('recherche : pas de résultat', () async {
    final vault = await _createVault();
    expect(vault.search('xyzzy').length, 0);
  });

  test('doublons : détecte les mots de passe réutilisés', () async {
    final vault = await _createVault();
    final dupes = vault.duplicatePasswords();
    expect(dupes.length, 1); // un groupe de doublons
    expect(dupes.first.length, 2); // GitHub et Gmail partagent « s3cr3t! »
  });

  test('doublons : aucun doublon', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final root = vault.rootGroup;
    final a = root.createEntry();
    a.title = 'A';
    a.password = 'p1';
    final b = root.createEntry();
    b.title = 'B';
    b.password = 'p2';
    expect(vault.duplicatePasswords(), <List<Entry>>[]);
  });

  test('doublons : ignore les entrées sans mot de passe', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final root = vault.rootGroup;
    final a = root.createEntry();
    a.title = 'A';
    a.password = 'p1';
    final b = root.createEntry();
    b.title = 'B';
    // pas de mot de passe
    expect(vault.duplicatePasswords(), <List<Entry>>[]);
  });
}
