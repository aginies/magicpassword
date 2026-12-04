import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Tests of the merge between a CSV import and a real vault.
///
/// Light KDF (16 MiB, 2 iterations) for fast tests.

final _fastConfig = const VaultConfig(kdfMemoryKiB: 16 * 1024);

Future<UnlockedVault> _createVault() =>
    VaultFile.create('master password', config: _fastConfig);

Entry _add(UnlockedVault vault, String url, String user, String? pass) {
  final entry = vault.rootGroup.createEntry()
    ..title = '$user@$url'
    ..url = url
    ..username = user;
  if (pass != null) entry.password = pass;
  return entry;
}

void main() {
  test('classifies additions, duplicates and conflicts', () async {
    final vault = await _createVault();
    _add(vault, 'https://example.com', 'alice', 'same');
    _add(vault, 'https://other.com', 'bob', 'old');

    const incoming = <ImportedEntry>[
      // same host/user/password (different case and www.)
      ImportedEntry(
        title: 'Example',
        url: 'https://www.example.com/login',
        username: 'Alice',
        password: 'same',
      ),
      // same account, different password
      ImportedEntry(
        title: 'Other',
        url: 'other.com',
        username: 'bob',
        password: 'new',
      ),
      // unknown to the vault
      ImportedEntry(
        title: 'Fresh',
        url: 'https://fresh.io',
        username: 'carol',
        password: 'pw',
      ),
      // neither URL nor user → always an addition
      ImportedEntry(
        title: 'Sans URL',
        url: '',
        username: '',
        password: 'pw',
      ),
    ];

    final plan = planImport(
      existing: vault.rootGroup.allEntries,
      incoming: incoming,
    );

    expect(plan.length, 4);
    expect(plan.addCount, 2);
    expect(plan.duplicateCount, 1);
    expect(plan.conflictCount, 1);
    expect(plan.duplicates.single.entry.title, 'Example');
    expect(plan.conflicts.single.entry.title, 'Other');
    expect(plan.conflicts.single.existing?.username, 'bob');
    expect(plan.additions.map((i) => i.entry.title), ['Fresh', 'Sans URL']);
  });

  test('a vault entry without a password is a conflict, not an addition',
      () async {
    final vault = await _createVault();
    _add(vault, 'https://example.com', 'alice', null);

    final plan = planImport(
      existing: vault.rootGroup.allEntries,
      incoming: const [
        ImportedEntry(
          title: 'Example',
          url: 'https://example.com',
          username: 'alice',
          password: 'pw',
        ),
      ],
    );
    expect(plan.conflictCount, 1);
    expect(plan.conflicts.single.existing?.password, isNull);
  });

  test('default selection: additions only, conflicts on request', () async {
    final vault = await _createVault();
    _add(vault, 'https://example.com', 'alice', 'old');

    final plan = planImport(
      existing: vault.rootGroup.allEntries,
      incoming: const [
        ImportedEntry(
          title: 'Conflit',
          url: 'https://example.com',
          username: 'alice',
          password: 'new',
        ),
        ImportedEntry(
          title: 'Ajout',
          url: 'https://fresh.io',
          username: 'carol',
          password: 'pw',
        ),
      ],
    );

    expect(plan.selection().map((i) => i.entry.title), ['Ajout']);
    expect(plan.selection(includeConflicts: true).map((i) => i.entry.title), [
      'Conflit',
      'Ajout',
    ]);
  });

  test('idempotent import: re-importing the same file offers nothing',
      () async {
    final vault = await _createVault();
    const entries = <ImportedEntry>[
      ImportedEntry(
        title: 'A',
        url: 'https://a.example',
        username: 'alice',
        password: 'pw',
      ),
      ImportedEntry(
        title: 'B',
        url: 'https://b.example',
        username: 'bob',
        password: 'pw2',
      ),
    ];

    // 1st import: two additions.
    final first = planImport(existing: const [], incoming: entries);
    expect(first.addCount, 2);
    for (final item in first.selection()) {
      _add(vault, item.entry.url, item.entry.username, item.entry.password);
    }

    // 2nd pass on the same file: everything is a duplicate.
    final second = planImport(
      existing: vault.rootGroup.allEntries,
      incoming: entries,
    );
    expect(second.addCount, 0);
    expect(second.duplicateCount, 2);
    expect(second.selection(), isEmpty);
  });

  test('round trip: plan → vault → export → plan', () async {
    final vault = await _createVault();
    const imported = <ImportedEntry>[
      ImportedEntry(
        title: 'GitHub',
        url: 'https://github.com',
        username: 'aginies',
        password: 'S3cr3t, "quoted"',
        notes: 'note',
      ),
    ];
    for (final item in planImport(existing: const [], incoming: imported)
        .selection()) {
      final entry = _add(
        vault,
        item.entry.url,
        item.entry.username,
        item.entry.password,
      )..notes = item.entry.notes;
      expect(entry.password, 'S3cr3t, "quoted"');
    }

    // Export from the vault, then re-import: nothing left to do.
    final exported = exportPasswordCsv(
      vault.rootGroup.allEntries.map(
        (e) => ImportedEntry(
          title: e.title,
          url: e.url,
          username: e.username,
          password: e.password ?? '',
          notes: e.notes,
        ),
      ),
    );
    final reparsed = parsePasswordCsv(exported);
    final plan = planImport(
      existing: vault.rootGroup.allEntries,
      incoming: reparsed.entries,
    );
    expect(plan.addCount, 0);
    expect(plan.duplicateCount, 1);
  });
}
