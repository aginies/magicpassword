# kdbx fork (MagicPassword)

Fork of [kdbx 2.7.0](https://github.com/authpass/kdbx.dart) (GPL-3.0, © authpass).

**English** · [Français](FORK.fr.md)

## What changes

- **Zero C / zero FFI**: the `argon2_ffi_base` dependency (dynamic linking
  against `libargon2`) is removed.
  - `lib/src/internal/argon2.dart`: `Argon2` + `Argon2Arguments` interface
    (API surface identical to `argon2_ffi_base`'s, without FFI).
  - `lib/src/internal/pointycastle_argon2.dart`: pure Dart implementation
    (pointycastle `Argon2BytesGenerator`) — already present upstream, it is now
    the only implementation and the default of `KdbxFormat`.
- `bin/` and `example/` removed (the binary used `argon2_ffi_base`).
- `pubspec.yaml`: `argon2_ffi_base` and `args` dependencies dropped.
- Tests: `test/internal/test_utils.dart` uses `KdbxFormat()` (pointycastle
  Argon2) instead of the FFI implementation.

## Static analysis: zero baseline

`dart analyze` must report **no diagnostic** in this fork — the root CI enforces
it. The 21 infos inherited from upstream were therefore addressed:

- 15 × `deprecated_member_use`: `.text` replaced by `.innerText` on XML nodes.
  It is word-for-word equivalent — in `xml` 6.6.1, `XmlValueBase.text` is
  defined as `XmlStringExtension(this).innerText`
  (`lib/src/xml/mixins/has_value.dart`). Definitely not `.value`, which only
  returns the text of direct children and would change behaviour.
- 3 × `directives_ordering` and 2 × `unnecessary_import`: imports reordered /
  redundant ones removed, no effect on the code.
- 1 × `library_private_types_in_public_api`: **waived once** by a commented
  `// ignore:` on `KdbxBody.writeV4` (`lib/src/kdbx_format.dart`), which takes a
  private `_KeysV4`. Fixing it would require renaming a public method or making
  `_KeysV4` public: diverging from upstream for nothing, since the method is
  only called from its own library.

Rule going forward: any change to the fork must leave `dart analyze` clean. A
new `// ignore:` must be one-off and commented — no rule disabled globally in
`analysis_options.yaml`.

## KDBX4 compliance fixes

The upstream fork wrote files only it could read back. Fixed here, validated
against `pykeepass` 4.2 in both directions:

- **Header** (`lib/src/kdbx_header.dart`): an in-house "v4 magic"
  (`0x04DBAB67` + major/minor + reserved u16) had been introduced; it is
  removed. All files, KDBX3 as well as KDBX4, now start with `FileMagic`
  (`0x9AA2D903`), `Sig2Kdbx` (`0xB54BFB67`), minor (u16), major (u16) — the
  layout of `KdbxFile.ReadHeader` (KeePass 2.x).
- **KDBX3-only header fields**: `TransformSeed` (5), `TransformRounds` (6),
  `ProtectedStreamKey` (8), `StreamStartBytes` (9), `InnerRandomStreamID` (10)
  are no longer written into a KDBX4 file (they cause an immediate rejection in
  KeePassXC/pykeepass). In KDBX4 the AES-KDF parameters live in `KdfParameters`
  (11). Corollary: the v3 → v4 conversion (`KdbxHeader.upgrade`) drops these
  fields, and the resulting KDBX4 is standard
  (`test/kdbx4_header_interop_test.dart`).
- **Argon2**: the KDBX4 KDF is **Argon2d** (type 0), the only variant of the
  KeePass format. The header's memory `M` is in **bytes** and is divided by 1024
  (Argon2 block size) before the call — commented in `key_encrypter_kdf.dart`.
- `lib/kdbx.dart` also exports `ReaderHelper` / `WriterHelper` (needed to call
  `KdbxHeader.read` from the outside).

## Provenance

Upstream code: https://github.com/authpass/kdbx.dart (tag v2.7.0).
License: GPL-3.0, see `LICENSE`.

The MagicPassword project as a whole is GPL-3.0-or-later: this fork is consumed
by `core/` through a path dependency, which makes the package and any application
embedding it a derivative work. See the `LICENSE` at the repository root and the
"License" section of [`README.md`](../../README.md).
