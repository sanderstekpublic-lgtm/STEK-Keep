import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart' as crypt;
import 'barghest.dart';
import 'device_keys.dart';

// Signed data and encrypted data are versioned wire contracts, not local
// implementation details. Preserve canonical serialization, purpose binding
// and authenticated decoding across both platforms. Changes to the encoding,
// key derivation or roster representation require explicit interoperability
// review; changing only one side can make intact paired vaults unreadable.
// Use the protection audit for the guarantees and their limits.
const ledgerGenesis = 'genesis';
final _aead = crypt.Xchacha20.poly1305Aead(), _signature = crypt.Ed25519();
String wire64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
Uint8List wireBytes(String text) {
  try {
    return base64Url.decode(base64Url.normalize(text));
  } on FormatException {
    // The decoder's own message quotes the text, which can be a secret.
    throw const FormatException(
      'This code is damaged or incomplete. Copy it again.',
    );
  }
}

List<int> canonical(Object? value) => utf8.encode(jsonEncode(value));
String commitment(Object? value) =>
    wire64(sha256.convert(canonical(value)).bytes);
bool validDigest(Object? value) =>
    value is String && RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(value);
// A history position: the genesis marker at zero, otherwise a frame digest.
bool validHead(Object? n, Object? hash) =>
    n is int && n >= 0 && (n == 0 ? hash == ledgerGenesis : validDigest(hash));
bool validSecret(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

/// Firebase may reorder object keys or represent a numeric array as an object.
/// The signed wire format uses positional lists and scalar values only. Local
/// maps are converted to lists, in a defined order, before signing.
Future<String> signRecord(SyncDevice device, List value) async => wire64(
  (await _signature.sign(canonical(value), keyPair: device.signing)).bytes,
);
Future<void> verifyRecord(String pub, List value, String signature) async {
  final key = crypt.SimplePublicKey(
    wireBytes(pub),
    type: crypt.KeyPairType.ed25519,
  );
  if (!await _signature.verify(
    canonical(value),
    signature: crypt.Signature(wireBytes(signature), publicKey: key),
  )) {
    throw const FormatException('The vault signature could not be verified.');
  }
}

// The AEAD is pure Dart. A record carrying a photo can fill a 64 MiB bucket,
// which would stall the interface for seconds. Larger payloads run on a
// worker; small metadata records stay inline to avoid isolate startup cost.
const _inlineBytes = 256 * 1024;

// Hash the same canonical string on both paths. A batch of photo digests
// otherwise blocks the UI even though encryption runs on workers.
Future<String> blobCommitment(String text) async => text.length > _inlineBytes
    ? Isolate.run(() => commitment(text))
    : commitment(text);

// Barghest's outer Island seal hides the lengths of metadata and small records
// too. The bucket covers nonce, authenticator, encoded length and zero padding.
// Binding the bucket and the purpose prevents reuse as another kind of object.
Future<String> sealField(List<int> key, List binding, Object value) async {
  final data = canonical(value);
  return data.length > _inlineBytes
      ? Isolate.run(() => _seal(key, binding, data))
      : _seal(key, binding, data);
}

Future<String> _seal(List<int> key, List binding, List<int> data) async {
  final required = data.length + 44;
  final bucket = 1 << (required - 1).bitLength.clamp(10, 26);
  if (required > bucket) {
    throw const FormatException('Vault field exceeds the supported size.');
  }
  final padded = Uint8List(bucket - 40);
  ByteData.sublistView(padded).setUint32(0, data.length);
  padded.setRange(4, 4 + data.length, data);
  final box = await _aead.encrypt(
    padded,
    secretKey: crypt.SecretKey(key),
    aad: canonical(['keep-island-3', bucket, ...binding]),
  );
  return wire64(box.concatenation());
}

Future<dynamic> openField(List<int> key, List binding, String encoded) async {
  if (encoded.length > (((1 << 26) + 2) ~/ 3) * 4) {
    throw const FormatException('Vault field exceeds the supported size.');
  }
  return encoded.length > _inlineBytes * 4 ~/ 3
      ? Isolate.run(() => _open(key, binding, encoded))
      : _open(key, binding, encoded);
}

Future<dynamic> _open(List<int> key, List binding, String encoded) async {
  final box = wireBytes(encoded), n = box.length;
  if (n < 1024 || n > (1 << 26) || n & (n - 1) != 0) {
    throw const FormatException('Invalid vault field bucket.');
  }
  final clear = await _aead.decrypt(
    crypt.SecretBox.fromConcatenation(box, nonceLength: 24, macLength: 16),
    secretKey: crypt.SecretKey(key),
    aad: canonical(['keep-island-3', n, ...binding]),
  );
  final data = clear is Uint8List ? clear : Uint8List.fromList(clear);
  final len = ByteData.sublistView(data).getUint32(0);
  if (len > data.length - 4 || data.skip(len + 4).any((byte) => byte != 0)) {
    throw const FormatException('Invalid vault field padding.');
  }
  return jsonDecode(utf8.decode(Uint8List.sublistView(data, 4, 4 + len)));
}

// A transfer carries something one member hands to one other member outside
// the shared history: today, provider connections with their API keys. It is
// sealed to the recipient's exchange key, so no other member and no one with
// the project can read it. X-Wing lets anyone encrypt to a public recipient,
// so the sender also signs the sealed box. The recipient checks that signature
// against the roster before trusting what the box says.
Future<List<String>> sealTransfer(
  SyncDevice from,
  String address,
  String recipient,
  Object value,
) async {
  final to = admissionFields(recipient);
  final (kem, secret) = kemSeal(wireBytes(to[3]));
  final sender = wire64(kem);
  final binding = ['transfer', address, to[1], from.uid, sender];
  final box = await sealField(secret, binding, value);
  return [
    from.uid,
    sender,
    box,
    await signRecord(from, [...binding, commitment(box)]),
  ];
}

Future<dynamic> openTransfer(
  SyncDevice to,
  String address,
  String author,
  List sent,
) async {
  final by = admissionFields(author);
  if (sent case [
    String from,
    String sender,
    String box,
    String signature,
  ] when from == by[1]) {
    final binding = ['transfer', address, to.uid, from, sender];
    await verifyRecord(by[2], [...binding, commitment(box)], signature);
    return openField(kemOpen(to.exchange, wireBytes(sender)), binding, box);
  }
  throw const FormatException('Invalid transfer.');
}

List<String> admissionFields(String value) {
  final parts = value.split('.');
  if (parts.length != 4 ||
      parts[0] != 'KD2' ||
      !RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(parts[1]) ||
      wireBytes(parts[2]).length != 32 ||
      wireBytes(parts[3]).length != 1216) {
    throw const FormatException('Invalid public device code.');
  }
  return parts;
}

String admissionFingerprint(String admission) => sha256
    .convert(canonical(admission))
    .toString()
    .substring(0, 12)
    .toUpperCase();

typedef LedgerEpoch = ({Map<String, String> members, int generation});

class LedgerRoster {
  final String address;
  final List<List> chain;
  final List<LedgerEpoch> _history;
  final String recovery;
  LedgerRoster._(this.address, this.chain, this._history, this.recovery);
  Map<String, String> get members => _history.last.members;
  int get generation => _history.last.generation;
  String get digest => commitment(chain.last);
  int get version => chain.length;
  String get recoveryUid => admissionFields(recovery)[1];

  // Trust begins with the founder in the invitation address. A signed change
  // can only spend authority held immediately before that change. This test
  // precedes installation of the new signer and recovery keys.
  static Future<LedgerRoster> verify(
    String address,
    List list, {
    List? pinned,
  }) async {
    if (list.isEmpty || list.length > 4096) {
      throw const FormatException('Invalid vault membership history.');
    }
    final chain = <List>[],
        history = <LedgerEpoch>[],
        members = <String, String>{};
    String recovery = '', last = ledgerGenesis;
    var generation = 0, seq = 0;
    for (final cert in list) {
      if (cert is! List ||
          cert.length != 2 ||
          cert[0] is! List ||
          cert[0].length != 10) {
        throw const FormatException('Invalid membership certificate.');
      }
      final b = cert[0] as List, index = chain.length;
      final uid = b[2] as String, op = b[3] as String, target = b[4] as String;
      if (!validDigest(b[9]) ||
          b[0] != index + 1 ||
          b[1] != last ||
          !validHead(b[7], b[8]) ||
          b[7] < seq) {
        throw const FormatException('Broken vault membership chain.');
      }
      String publicKey;
      if (index == 0) {
        final founder = admissionFields(target);
        if (op != 'create' ||
            uid != founder[1] ||
            address != 'KV3.${founder[1]}.${founder[2]}' ||
            b[7] != 0) {
          throw const FormatException('Invalid vault founder.');
        }
        publicKey = founder[2];
      } else if (op == 'recover') {
        final prior = admissionFields(recovery);
        if (uid != prior[1]) {
          throw const FormatException('Unrecognized recovery authority.');
        }
        publicKey = prior[2];
      } else {
        final known = members[uid];
        if (known == null) {
          throw const FormatException(
            'Membership change from an unapproved device.',
          );
        }
        publicKey = admissionFields(known)[2];
      }
      await verifyRecord(publicKey, ['membership', address, b], cert[1]);
      if (op == 'remove') {
        if (members.length <= 1 || members.remove(target) == null) {
          throw const FormatException('Invalid removal.');
        }
      } else if (index == 0 || op == 'add' || op == 'recover') {
        final device = admissionFields(target);
        if (op == 'recover') members.clear();
        if (members.containsKey(device[1]) || members.length >= 64) {
          throw const FormatException(
            'Duplicate device or vault membership limit reached.',
          );
        }
        members[device[1]] = target;
      } else if (op != 'replace-recovery') {
        throw const FormatException('Unknown membership operation.');
      }
      // Every operation except an admission replaces the epoch key.
      final requiredGeneration = generation + (op == 'add' ? 0 : 1);
      if (b[6] != requiredGeneration ||
          (index > 0 &&
              op != 'recover' &&
              op != 'replace-recovery' &&
              b[5] != recovery)) {
        throw const FormatException('Invalid vault epoch or recovery change.');
      }
      recovery = b[5] as String;
      if (members.containsKey(admissionFields(recovery)[1])) {
        throw const FormatException(
          'Recovery must be independent of device credentials.',
        );
      }
      generation = requiredGeneration;
      seq = b[7] as int;
      chain.add(cert);
      // Each revision needs its own membership snapshot. Frame verification can
      // consult an older revision after later certificates remove an author.
      history.add((members: Map.unmodifiable(members), generation: generation));
      last = commitment(cert);
    }
    if (pinned != null &&
        (pinned[0] > chain.length ||
            commitment(chain[(pinned[0] as int) - 1]) != pinned[1])) {
      throw StateError(
        'The stored membership witness disagrees with the server.',
      );
    }
    return LedgerRoster._(address, chain, history, recovery);
  }

  // A removed signer and an old encryption key can still authenticate past
  // work. The signed membership boundary fixes the last head at which that
  // identity and key were allowed to author anything.
  LedgerEpoch upTo(int revision, {int? sequence}) {
    if (revision < 1 ||
        revision > version ||
        sequence != null &&
            (sequence <= chain[revision - 1][0][7] ||
                revision < version && sequence > chain[revision][0][7])) {
      throw const FormatException(
        'Invalid vault membership at this history position.',
      );
    }
    return _history[revision - 1];
  }
}

class LedgerKeys {
  final LedgerRoster roster;
  final List<String> epochs;
  LedgerKeys(this.roster, this.epochs);

  // A change names its predecessor, author, epoch-key commitments and the last
  // authorized log head. The appended chain is verified before it is used.
  static Future<LedgerKeys> change(
    String address,
    List<List> prior,
    SyncDevice signer,
    String action,
    String target,
    String recovery,
    List<String> epochs,
    int sequence,
    String head,
  ) async {
    final body = [
      prior.length + 1,
      prior.isEmpty ? ledgerGenesis : commitment(prior.last),
      signer.uid,
      action,
      target,
      recovery,
      epochs.length,
      sequence,
      head,
      commitment(epochs),
    ];
    final cert = [
      body,
      await signRecord(signer, ['membership', address, body]),
    ];
    return LedgerKeys(
      await LedgerRoster.verify(address, [...prior, cert]),
      epochs,
    );
  }

  List<int> key(int gen, String purpose) {
    if (gen < 1 || gen > epochs.length) {
      throw const FormatException('Unknown vault epoch.');
    }
    return deriveKey(epochs[gen - 1], purpose);
  }

  Future<Map<String, dynamic>> grants() async {
    final grants = <String, dynamic>{};
    for (final admission in [...roster.members.values, roster.recovery]) {
      final p = admissionFields(admission);
      final (kem, secret) = kemSeal(wireBytes(p[3]));
      final sender = wire64(kem);
      grants[p[1]] = [
        sender,
        await sealField(
          secret,
          ['grant', roster.address, p[1], sender],
          [roster.chain, epochs],
        ),
      ];
    }
    return grants;
  }

  static Future<LedgerKeys> open(
    SyncDevice device,
    String address,
    List grant, {
    List? pinned,
  }) async {
    final sender = grant[0] as String;
    final secret = kemOpen(device.exchange, wireBytes(sender));
    final body =
        await openField(secret, [
              'grant',
              address,
              device.uid,
              sender,
            ], grant[1])
            as List;
    final roster = await LedgerRoster.verify(address, body[0], pinned: pinned);
    if ((roster.members[device.uid] ??
            (device.uid == roster.recoveryUid ? roster.recovery : null)) !=
        device.admission) {
      throw StateError('This installation is not a current member.');
    }
    final epochs = (body[1] as List).cast<String>();
    if (epochs.length != roster.generation || !epochs.every(validSecret)) {
      throw const FormatException('Invalid vault keyring.');
    }
    // X-Wing lets anyone encrypt to a public recipient. Only keys committed
    // by a legitimate roster signer are authoritative.
    for (final cert in roster.chain) {
      final b = cert[0] as List;
      if (commitment(epochs.take(b[6] as int).toList()) != b[9]) {
        throw const FormatException('Unendorsed vault epoch key.');
      }
    }
    return LedgerKeys(roster, epochs);
  }
}
