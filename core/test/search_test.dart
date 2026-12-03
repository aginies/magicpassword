import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Full-text search and duplicate detection tests.
///
/// Light KDF (16 MiB, 2 iterations) for fast tests.
final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

/// Vault with 3 entries: GitHub, Gmail (same password as GitHub) and Banque.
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
  gmail.password = 's3cr3t!'; // duplicate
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
  test('search: full text, case-insensitive', () async {
    final vault = await _createVault();
    expect(vault.search('github').length, 1);
    expect(vault.search('github').first.title, 'GitHub');

    expect(vault.search('GITHUB').length, 1);

    // Match on the URL
    expect(vault.search('mail.google.com').length, 1);
    expect(vault.search('mail.google.com').first.title, 'Gmail');

    // Match on the notes
    expect(vault.search('bancaire').length, 1);
    expect(vault.search('bancaire').first.title, 'Banque');
  });

  test('search: multiple words, all must match', () async {
    final vault = await _createVault();
    // "github dev": GitHub title + "dev" notes
    expect(vault.search('github dev').length, 1);
    expect(vault.search('github dev').first.title, 'GitHub');

    // "github mail": no entry has both tokens
    expect(vault.search('github mail').length, 0);
  });

  test('search: empty query returns everything', () async {
    final vault = await _createVault();
    expect(vault.search('').length, 3);
    expect(vault.search('   ').length, 3);
  });

  test('search: matches the custom fields', () async {
    final vault = await _createVault();
    vault.entries.first.setCustomField('Company', 'Acme Corp');
    expect(vault.search('Acme').length, 1);
    expect(vault.search('Acme').first.title, 'GitHub');
  });

  test('search: no result', () async {
    final vault = await _createVault();
    expect(vault.search('xyzzy').length, 0);
  });

  test('duplicates: detects reused passwords', () async {
    final vault = await _createVault();
    final dupes = vault.duplicatePasswords();
    expect(dupes.length, 1); // one group of duplicates
    expect(dupes.first.length, 2); // GitHub and Gmail share "s3cr3t!"
  });

  test('duplicates: none', () async {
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

  test('duplicates: ignores entries without a password', () async {
    final vault = await VaultFile.create('master', config: _fastConfig);
    final root = vault.rootGroup;
    final a = root.createEntry();
    a.title = 'A';
    a.password = 'p1';
    final b = root.createEntry();
    b.title = 'B';
    // no password
    expect(vault.duplicatePasswords(), <List<Entry>>[]);
  });
}
