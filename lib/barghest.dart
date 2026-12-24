import 'dart:convert';
import 'device_keys.dart';
import 'ledger_crypto.dart' show wire64;
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' as c;

// The signing and hybrid KEM keys have separate derivation labels. The
// public admission carries both keys so a member can authenticate edits and
// receive new epochs without sharing its Firebase login.
List<int> deriveKey(String seed, String purpose) =>
    Hmac(sha256, utf8.encode(seed)).convert(utf8.encode(purpose)).bytes;
final _sign = c.Ed25519();

class SyncDevice {
  final String uid;
  final c.SimpleKeyPair signing;
  final List<int> exchange;
  final String publicSign, publicExchange;
  SyncDevice._(
    this.uid,
    this.signing,
    this.exchange,
    this.publicSign,
    this.publicExchange,
  );
  static Future<SyncDevice> open(String uid, String seed) async {
    final s = await _sign.newKeyPairFromSeed(deriveKey(seed, 'barghest/sign'));
    final x = deriveKey(seed, 'barghest/xwing');
    return SyncDevice._(
      uid,
      s,
      x,
      wire64((await s.extractPublicKey()).bytes),
      wire64(kemPublic(x)),
    );
  }

  String get admission => 'KD2.$uid.$publicSign.$publicExchange';
}
