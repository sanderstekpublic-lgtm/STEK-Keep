import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';

// The device-key library ships beside Keep.exe, in the Linux bundle's lib/
// directory, or as an Android JNI library. All use the ABI in barghest.def.
String get deviceKeyLibrary {
  final bundle = File(Platform.resolvedExecutable).parent.path;
  return switch (Platform.operatingSystem) {
    'windows' => '$bundle/keep-sodium.dll',
    'linux' => '$bundle/lib/libkeep_sodium.so',
    _ => 'libkeep_sodium.so',
  };
}

final _sodium = (() {
  final lib = DynamicLibrary.open(deviceKeyLibrary);
  if (lib.lookupFunction<Int32 Function(), int Function()>('sodium_init')() <
      0) {
    throw StateError('Could not initialize device-key protection.');
  }
  return lib;
})();
typedef _Native =
    Int32 Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
typedef _Call = int Function(Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>);
final _keypair = _sodium.lookupFunction<_Native, _Call>(
  'crypto_kem_xwing_seed_keypair',
);
final _enc = _sodium.lookupFunction<_Native, _Call>('crypto_kem_xwing_enc');
final _dec = _sodium.lookupFunction<_Native, _Call>('crypto_kem_xwing_dec');
// The native X-Wing ABI receives bare pointers and implicit byte lengths.
// Validate before crossing that boundary. Return Dart-owned copies from the
// arena and wipe the temporary secret buffers before releasing it.
Pointer<Uint8> _copy(Arena arena, List<int> bytes, int expected) {
  if (bytes.length != expected) {
    throw const FormatException('Invalid X-Wing key or envelope size.');
  }
  final p = arena<Uint8>(expected);
  p.asTypedList(expected).setAll(0, bytes);
  return p;
}

Uint8List kemPublic(List<int> seed) => using((a) {
  final pk = a<Uint8>(1216), sk = a<Uint8>(32), s = _copy(a, seed, 32);
  try {
    if (_keypair(pk, sk, s) != 0) {
      throw StateError('Could not derive the device public key.');
    }
    return Uint8List.fromList(pk.asTypedList(1216));
  } finally {
    sk.asTypedList(32).fillRange(0, 32, 0);
    s.asTypedList(32).fillRange(0, 32, 0);
  }
});
(Uint8List, Uint8List) kemSeal(List<int> public) => using((a) {
  final ct = a<Uint8>(1120), ss = a<Uint8>(32);
  try {
    if (_enc(ct, ss, _copy(a, public, 1216)) != 0) {
      throw StateError('Could not wrap the epoch key.');
    }
    return (
      Uint8List.fromList(ct.asTypedList(1120)),
      Uint8List.fromList(ss.asTypedList(32)),
    );
  } finally {
    ss.asTypedList(32).fillRange(0, 32, 0);
  }
});
Uint8List kemOpen(List<int> seed, List<int> envelope) => using((a) {
  final ss = a<Uint8>(32), sk = _copy(a, seed, 32);
  try {
    if (_dec(ss, _copy(a, envelope, 1120), sk) != 0) {
      throw const FormatException('Invalid device envelope.');
    }
    return Uint8List.fromList(ss.asTypedList(32));
  } finally {
    ss.asTypedList(32).fillRange(0, 32, 0);
    sk.asTypedList(32).fillRange(0, 32, 0);
  }
});
