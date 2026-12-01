import 'dart:typed_data';

/// Pure-Dart Argon2 interface.
///
/// Fork note: this replaces the `argon2_ffi_base` API surface that kdbx
/// depends on, so the package has zero C / zero FFI. The only implementation
/// in this fork is [PointyCastleArgon2] (pointycastle, pure Dart).
abstract class Argon2 {
  const Argon2();

  /// Flag whether it is a native (ffi) implementation, or dart.
  bool get isFfi;

  /// Whether this is actually implemented or throws [UnimplementedError].
  bool get isImplemented;

  Uint8List argon2(Argon2Arguments args);

  Future<Uint8List> argon2Async(Argon2Arguments args);
}

class Argon2Arguments {
  Argon2Arguments(this.key, this.salt, this.memory, this.iterations,
      this.length, this.parallelism, this.type, this.version);

  final Uint8List key;
  final Uint8List salt;
  final int memory;
  final int iterations;
  final int length;
  final int parallelism;
  final int type;
  final int version;
}
