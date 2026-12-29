import 'package:magicpassword_core/magicpassword_core.dart';
import 'package:test/test.dart';

/// Default vault location per platform.
///
/// These are pure functions over an injected environment, so every platform's
/// paths are tested from any host OS — including the Windows and macOS branches,
/// which the Linux CI runners can never exercise for real.
void main() {
  group('linuxDataDirFrom (XDG)', () {
    test('XDG_DATA_HOME wins', () {
      expect(
        linuxDataDirFrom({'XDG_DATA_HOME': '/data/alice'}),
        '/data/alice/magicpassword',
      );
    });

    test('falls back to ~/.local/share', () {
      expect(
        linuxDataDirFrom({'HOME': '/home/alice'}),
        '/home/alice/.local/share/magicpassword',
      );
    });

    test('relative XDG_DATA_HOME is ignored (the spec forbids it)', () {
      expect(
        linuxDataDirFrom({'XDG_DATA_HOME': 'relative', 'HOME': '/home/alice'}),
        '/home/alice/.local/share/magicpassword',
      );
    });

    test('null without an absolute HOME', () {
      expect(linuxDataDirFrom(const {}), isNull);
      expect(linuxDataDirFrom({'HOME': ''}), isNull);
      expect(linuxDataDirFrom({'HOME': 'relative'}), isNull);
    });
  });

  group('defaultVaultPaths', () {
    test('linux: one normalised location', () {
      expect(
        defaultVaultPaths({'HOME': '/home/alice'}, platform: VaultPlatform.linux),
        ['/home/alice/.local/share/magicpassword/magicpassword.mpvault'],
      );
    });

    test('linux: nothing without HOME', () {
      expect(defaultVaultPaths(const {}, platform: VaultPlatform.linux), isEmpty);
    });

    test(r'windows: %LOCALAPPDATA%\magicpassword first (where the app puts it now)', () {
      final paths = defaultVaultPaths(
        {'LOCALAPPDATA': r'C:\Users\alice\AppData\Local'},
        platform: VaultPlatform.windows,
      );
      expect(
        paths,
        [r'C:\Users\alice\AppData\Local\magicpassword\magicpassword.mpvault'],
      );
      // The separator must be Windows', not POSIX.
      expect(paths.every((p) => p.contains(r'\')), isTrue);
      expect(
        paths.every((p) => p.endsWith(r'\magicpassword.mpvault')),
        isTrue,
      );
    });

    test('windows: OneDrive-redirected Documents and %USERPROFILE% after', () {
      final paths = defaultVaultPaths(
        {
          'USERPROFILE': r'C:\Users\alice',
          'ONEDRIVE': r'D:\OneDrive',
          'LOCALAPPDATA': r'C:\Users\alice\AppData\Local',
        },
        platform: VaultPlatform.windows,
      );
      expect(paths, [
        r'C:\Users\alice\AppData\Local\magicpassword\magicpassword.mpvault',
        r'C:\Users\alice\Documents\magicpassword.mpvault',
        r'D:\OneDrive\Documents\magicpassword.mpvault',
      ]);
    });

    test('windows: ONEDRIVECONSUMER is accepted too', () {
      final paths = defaultVaultPaths(
        {'USERPROFILE': r'C:\Users\a', 'ONEDRIVECONSUMER': r'E:\OneDrive'},
        platform: VaultPlatform.windows,
      );
      expect(paths, contains(r'E:\OneDrive\Documents\magicpassword.mpvault'));
    });

    test('windows: trailing separator on the env value is not doubled', () {
      final paths = defaultVaultPaths(
        {'USERPROFILE': r'C:\Users\alice\'},
        platform: VaultPlatform.windows,
      );
      expect(paths.first, r'C:\Users\alice\Documents\magicpassword.mpvault');
    });

    test('windows: empty USERPROFILE yields nothing', () {
      expect(
        defaultVaultPaths({'USERPROFILE': '  '}, platform: VaultPlatform.windows),
        isEmpty,
      );
    });

    test('macOS: Documents first, then Application Support', () {
      final paths = defaultVaultPaths(
        {'HOME': '/Users/alice'},
        platform: VaultPlatform.macOS,
      );
      expect(paths, [
        '/Users/alice/Documents/magicpassword.mpvault',
        '/Users/alice/Library/Application Support/magicpassword/magicpassword.mpvault',
      ]);
      expect(paths.last.contains('Application Support/magicpassword'), isTrue);
    });

    test('other: nothing — the caller must require --vault', () {
      expect(
        defaultVaultPaths({'HOME': '/home/alice'}, platform: VaultPlatform.other),
        isEmpty,
      );
    });

    test('duplicates are collapsed, order preserved', () {
      // HOME == USERPROFILE == Documents makes two identical candidates.
      final paths = defaultVaultPaths(
        {'USERPROFILE': r'C:\Users\alice', 'ONEDRIVE': r'C:\Users\alice'},
        platform: VaultPlatform.windows,
      );
      expect(paths, [r'C:\Users\alice\Documents\magicpassword.mpvault']);
    });

    test('defaultVaultPath stays Linux-flavoured for back-compat', () {
      expect(
        defaultVaultPath({'HOME': '/home/alice'}),
        '/home/alice/.local/share/magicpassword/magicpassword.mpvault',
      );
    });
  });

  group('expandTilde', () {
    test('~ alone and ~/x', () {
      expect(expandTilde('~', {'HOME': '/home/alice'}), '/home/alice');
      expect(
        expandTilde('~/vaults/x.mpvault', {'HOME': '/home/alice'}),
        '/home/alice/vaults/x.mpvault',
      );
    });

    test('leaves other paths and a missing HOME alone', () {
      expect(expandTilde('/abs/x', {'HOME': '/home/alice'}), '/abs/x');
      expect(expandTilde('mid/~/x', {'HOME': '/home/alice'}), 'mid/~/x');
      expect(expandTilde('~/x', const {}), '~/x');
      expect(expandTilde('~', {'HOME': '  '}), '~');
    });

    test('does not double a trailing separator', () {
      expect(expandTilde('~', {'HOME': '/home/alice/'}), '/home/alice');
      expect(
        expandTilde('~/x', {'HOME': '/home/alice/'}),
        '/home/alice/x',
      );
    });
  });
}