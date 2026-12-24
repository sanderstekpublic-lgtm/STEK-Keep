import 'blackflag.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, visibleForTesting;
import 'package:sqlite_async/sqlite_async.dart';
import 'vault.dart';
import 'barghest.dart';

import 'ledger_crypto.dart';

part 'ledger_sync.dart';
part 'live_sync.dart';

// Columns allowed across the network. The Figure's active branch has a small,
// separate row so sending a message never republishes its entire Soul.
final _columns = {
  ...portableRecords,
  'heads': ['id', 'head'],
  'eras': ['id', 'generation'],
};

// Every setting the owner can choose follows them to each device: general
// ones, a Figure's voice, the model lists and the host limits, pins and manual
// blocks (host_health.dart). The same table also holds this device's own
// choices (Vault.deviceChoices), the birth date and cached per-model settings
// with their endpoints, which stay here.
const _portablePrefixes = [
  'room.option.',
  'voice.',
  'recommend.Actor.',
  'recommend.Director.',
  'recommend.Soul.',
  'host.',
];

String _portablePreference(String key) =>
    '(${_portablePrefixes.map((p) => "$key GLOB '$p*'").join(' OR ')})';

const _unsettled = Vault.waiting;

/// The settings that wait for the owner's choice, by name.
Stream<List<String>> unsettledSettings(Vault vault) => vault.db
    .watch(
      "SELECT key FROM preferences WHERE key GLOB '$_unsettled*' ORDER BY key",
    )
    .map(
      (rows) => [
        for (final row in rows)
          (row['key'] as String).substring(_unsettled.length),
      ],
    );

/// Ends that wait. With [mine] this device's choices go to every device,
/// otherwise the ones already here stay.
Future<void> settleSettings(Vault vault, {required bool mine}) =>
    vault.db.writeTransaction((tx) async {
      await Vault.forgetDeleted(tx);
      if (mine) {
        await tx.execute("""DELETE FROM preferences WHERE key IN (
          SELECT substr(key,${_unsettled.length + 1}) FROM preferences
          WHERE key GLOB '${_unsettled}voice.*' AND value='$_sample')""");
        await tx.execute("""INSERT INTO preferences
          SELECT substr(key,${_unsettled.length + 1}),value FROM preferences
          WHERE key GLOB '$_unsettled*' AND NOT (key GLOB '${_unsettled}voice.*' AND value='$_sample')
          ON CONFLICT(key) DO UPDATE SET value=excluded.value""");
      }
      await tx.execute("DELETE FROM preferences WHERE key GLOB '$_unsettled*'");
    });

// Reading with the saved sample is kept as no voice at all, so it waits for
// the owner as an empty one.
const _sample = '';

String _recordKey(String kind) => kind == 'preferences' ? 'key' : 'id';

// Records whose fields the owner edits one at a time on any device: a
// Figure's card and the shared profile. Offline edits to different fields of
// one of them are merged (VaultSync._merge) against the fields this device
// last agreed with the vault, kept in sync_bases. The Figure reference
// deletes that copy with the Figure; the profile is never deleted. The table
// is local: backups list their tables and never include it.
const _fieldMerged = {'figures', 'profile'};
const _fieldBases =
    'CREATE TABLE IF NOT EXISTS sync_bases(kind TEXT, id TEXT, '
    'figure TEXT REFERENCES figures ON DELETE CASCADE, fields TEXT NOT NULL, '
    'PRIMARY KEY(kind,id))';

// A custom endpoint and its credential stay on the device that entered them.
bool _isCustom(String kind, Map row) =>
    ModelRole.values.any((r) => r.table == kind) &&
    row['endpoint'] != null &&
    !isProviderRef(row['endpoint']);

typedef _Row = Map<String, dynamic>;
typedef _Reply = ({dynamic body, String? tag, int status});
const _stagingKey = String.fromEnvironment('KEEP_STAGING_WEB_KEY');
const _auth = 'https://identitytoolkit.googleapis.com/v1';
const _stagingDatabase = String.fromEnvironment('KEEP_STAGING_DATABASE');

enum SyncState { synced, pending, requiresAttention }

class SyncFailure implements Exception {
  final String detail;
  final DateTime observedAt = DateTime.now();

  SyncFailure(this.detail);

  @override
  String toString() => detail;
}

// syncedAt is the last exchange that succeeded since Keep opened this vault.
typedef SyncStatus = ({
  SyncState state,
  SyncFailure? lastFailure,
  DateTime? syncedAt,
});

// The error's own sentence, as failureText (appearance.dart) shows it. A
// SyncFailure holds text only, so Dart's class prefix is left out here.
String _cause(Object error) => switch (error) {
  StateError(:final message) => message,
  FormatException(:final message, source: null) => message,
  _ => error.toString(),
};

// A photo's transport text runs to tens of megabytes. Encoding it on the
// interface's isolate would stall typing and scrolling. These stay top level:
// a method's closure would carry the HTTP client to the worker.
const _large = 256 * 1024;
Future<Uint8List> _encoded(Object body) =>
    Isolate.run(() => utf8.encode(jsonEncode(body)));
Future<dynamic> _decoded(Uint8List raw) =>
    Isolate.run(() => jsonDecode(utf8.decode(raw)));

// A request Firebase answered and refused. It carries Firebase's own reason,
// which is the only thing that tells a disabled sign-in method from a wrong
// API key or from database rules that are not Keep's.
class SyncRefused extends StateError {
  final int status;
  final String? reason;
  bool get permissionDenied =>
      (status == 401 || status == 403) && reason == 'Permission denied';
  SyncRefused(String method, this.status, this.reason)
    : super(
        'Sync $method failed (HTTP $status${reason == null ? '' : ': $reason'}).',
      );
}

// Firebase Authentication answers {"error":{"message":…}} and the Realtime
// Database answers {"error":"…"}. Neither repeats the key or token it was sent.
@visibleForTesting
String? refusalReason(String body) {
  Object? error;
  try {
    error = (jsonDecode(body) as Map)['error'];
  } catch (_) {
    return null;
  }
  final text = switch (error) {
    String s => s,
    {'message': String s} => s,
    _ => null,
  };
  if (text == null || text.trim().isEmpty) return null;
  final line = text.replaceAll(RegExp(r'[\x00-\x1f\x7f]+'), ' ').trim();
  return line.length > 200 ? line.substring(0, 200) : line;
}

/// What a refused step of [VaultSync.checkProject] means, as the change to
/// make in the Firebase console. [step] is `sign-in`, `vault` (the read Keep's
/// rules allow) or `outside` (the read they refuse, which [status] 200 shows
/// was allowed).
@visibleForTesting
String projectProblem(
  String step,
  int status,
  String? reason, {
  String? signedInto,
  String? database,
}) {
  final said = reason == null ? 'HTTP $status' : '$reason, HTTP $status';
  if (step == 'sign-in') {
    final r = reason ?? '';
    if (r.contains('API key not valid') || r.contains('API_KEY_INVALID')) {
      return 'Firebase does not recognize this web API key. Copy it again from the project’s settings.';
    }
    if (r.contains('CONFIGURATION_NOT_FOUND')) {
      return 'This Firebase project has no Authentication yet. Open Authentication, choose Get started and enable Email/Password.';
    }
    if (r.contains('OPERATION_NOT_ALLOWED') ||
        r.contains('PASSWORD_LOGIN_DISABLED')) {
      return 'Email/Password sign-in is off in this Firebase project. Enable it under Authentication → Sign-in method.';
    }
    if (r.contains('ADMIN_ONLY_OPERATION')) {
      return 'This Firebase project does not let a device create its own login. Under Authentication → Settings → User actions, allow sign-up.';
    }
    return 'Firebase refused this device’s sign-in ($said). Check the web API key and that Email/Password sign-in is enabled.';
  }
  if (step == 'outside' && status == 200) {
    return 'This database’s rules let a signed-in device read outside its own vault. In the database’s Rules tab, replace everything with Keep’s rules file and choose Publish.';
  }
  if (status == 404) {
    return 'Firebase has no Realtime Database at this URL. Create one under Build → Realtime Database, or copy the URL again from its Data tab.';
  }
  if (status == 401 || status == 403) {
    if (reason != 'Permission denied') {
      return 'The database refused this project’s sign-in ($said). The web API key and the database must belong to the same Firebase project.';
    }
    // A database answers a login from another project exactly as it answers
    // rules that are not Keep's. Its name tells the two apart only when it is
    // the project's own default name.
    const rules =
        'In the database’s Rules tab, replace everything with Keep’s rules file and choose Publish.';
    if (signedInto == null ||
        database == null ||
        database == signedInto ||
        database.startsWith('$signedInto-')) {
      return 'This database’s rules are not Keep’s. $rules';
    }
    return 'The web API key belongs to the Firebase project $signedInto, and the database $database refused its sign-in. If the database is in another project, copy the web API key from that project’s settings. If it is in $signedInto, its rules are not Keep’s. $rules';
  }
  return 'The database refused Keep’s check ($said).';
}

/// The Firebase project that issued a sign-in token: its `aud` claim.
@visibleForTesting
String? tokenProject(String token) {
  try {
    final parts = token.split('.');
    final claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    final aud = (claims as Map)['aud'];
    return aud is String && RegExp(r'^[a-z0-9-]{1,64}$').hasMatch(aud)
        ? aud
        : null;
  } catch (_) {
    return null;
  }
}

// One coordinator per open vault. Sync serializes membership changes, pulls,
// publications and writing leases; the room and Device sync page share it.
// A second independent coordinator could start a conflicting operation against
// the same local profile. The database owns durable pairing and content; this
// object's transport cache and status are not the source of persisted truth.
class VaultSync {
  final Vault vault;
  final _status = ValueNotifier<SyncStatus?>(null);
  ValueListenable<SyncStatus?> get status => _status;
  String? _code, _token, _uid;
  HttpClient? _client;
  void close() {
    automatic.close();
    _client?.close(force: true);
    _client = null;
    _changes.dispose();
    _status.dispose();
    oldRules.dispose();
  }

  String _database = _stagingKey.isEmpty ? '' : _stagingDatabase,
      _webKey = _stagingDatabase.isEmpty ? '' : _stagingKey;
  bool _loadedProject = false;
  Future<String> project() async {
    if (!_loadedProject) {
      final saved = await _secret('.project');
      if (saved != null) {
        final p = jsonDecode(saved);
        _database = p['url'];
        _webKey = p['key'];
      }
      _loadedProject = true;
    }
    return _database;
  }

  Future<void> configure(String address, String webKey) =>
      _exclusive(() => _configure(address, webKey));

  Future<void> _configure(String address, String webKey) async {
    if (await pairingCode() != null) {
      throw StateError('Change the project in an unpaired vault.');
    }
    final uri = Uri.parse(address.trim()), key = webKey.trim();
    if (uri.scheme != 'https' ||
        uri.hasPort ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/') ||
        !(uri.host.endsWith('.firebaseio.com') ||
            uri.host.endsWith('.firebasedatabase.app')) ||
        key.isEmpty) {
      throw const FormatException(
        'Enter a Firebase Realtime Database HTTPS URL and its web API key.',
      );
    }
    await _keep('.project', jsonEncode({'url': uri.origin, 'key': key}));
    _database = uri.origin;
    _webKey = key;
    _loadedProject = true;
    _token = _uid = null;
    _device = null;
    _serverOffset = null;
    _timeUncertain = true;
  }

  /// Tries the saved project the way pairing will use it, before a vault
  /// depends on it. This device signs in with the login pairing would create
  /// anyway, then makes one read Keep's rules allow and one they refuse. It
  /// writes nothing to the database. The first step that fails throws what to
  /// change in the Firebase console.
  Future<void> checkProject() => _exclusive(() async {
    if (await pairingCode() != null) {
      throw StateError('This vault is already paired through its project.');
    }
    Future<_Reply?> step(String name, Future<_Reply> Function() call) async {
      try {
        return await call();
      } on SyncRefused catch (e) {
        if (name == 'outside' && e.permissionDenied) return null;
        throw StateError(
          projectProblem(
            name,
            e.status,
            e.reason,
            signedInto: _token == null ? null : tokenProject(_token!),
            database: Uri.parse(_database).host.split('.').first,
          ),
        );
      } on Exception catch (e) {
        if (e is! IOException &&
            e is! TimeoutException &&
            e is! FormatException) {
          rethrow;
        }
        throw StateError(
          name == 'sign-in'
              ? 'Could not reach Firebase to sign in. Check this device’s connection. (${_cause(e)})'
              : 'Could not reach ${Uri.parse(_database).host}. Check the Realtime Database URL and this device’s connection. (${_cause(e)})',
        );
      }
    }

    SyncDevice? device;
    await step('sign-in', () async {
      device = await _identity();
      return (body: null, tag: null, status: 200);
    });
    Uri at(String path, [Map<String, String> more = const {}]) => Uri.parse(
      '$_database/$path.json',
    ).replace(queryParameters: {'auth': _token!, ...more});
    // Keep's rules let a device look for its own vault before creating it.
    await step(
      'vault',
      () => _request('GET', at('islands3/${device!.uid}/control')),
    );
    // They refuse every read outside a vault. Rules left open answer it.
    final open = await step(
      'outside',
      () => _request('GET', at('', {'shallow': 'true'})),
    );
    if (open != null) throw StateError(projectProblem('outside', 200, null));
  });

  int _expiresAtTick = 0;
  // The tick stands still while a phone or an Ubuntu laptop sleeps. The
  // sign-in expires all the same.
  DateTime _expiresAt = DateTime(0);
  Future<void> _tail = Future<void>.value();
  Future<void> get settled => _tail;

  // UI commands, resume sync and reflection share a single local identity,
  // witness and outbox. Serialize their complete operations, including an
  // admission mailbox or recovery token temporarily used before pairing.
  // A failed operation reaches its own caller without poisoning the next one.
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  final _changes = ValueNotifier<int>(0);
  int get remoteChanges => _changes.value;
  ValueListenable<int> get changes => _changes;
  late final automatic = _AutomaticSync(this);
  bool _tracked = false;
  String get _slot => _slotFor(vault.profile);
  static String _slotFor(String profile) => 'keep.vaults.sync.$profile';

  // What a confirmed Retire needs to finish: the project, the vault's address
  // and this device's login, by profile. It holds no content. It is not part of
  // the vault's own slot, so deleting the vault here does not cancel it.
  static const _retirements = 'keep.vaults.retirement.';
  String get _retirement => '$_retirements${vault.profile}';

  // Secure storage entries that belong to the current pairing. The saved
  // project survives leaving a vault.
  static const _pairingSecrets = [
    '.invite',
    '.recovery-stage',
    '.recovery-display',
    '.leaving',
    '.retiring',
  ];

  // An exit the owner confirmed ('.leaving', '.retiring') is repeated until the
  // project has it. Kept in memory too, because every sync asks for both.
  final _jobs = <String, String?>{};
  Future<String?> _job(String name) async =>
      _jobs.containsKey(name) ? _jobs[name] : _jobs[name] = await _secret(name);
  Future<void> _setJob(String name, String? value) async {
    value == null ? await _drop(name) : await _keep(name, value);
    _jobs[name] = value;
  }

  Future<String?> _secret(String suffix) => secure.read(key: '$_slot$suffix');
  Future<void> _drop(String suffix) => secure.delete(key: '$_slot$suffix');
  Future<String> _keep(String suffix, String value) async {
    await secure.write(key: '$_slot$suffix', value: value);
    return value;
  }

  static Future<void> removeLocalRestoreCredentials(String profile) async {
    for (final suffix in [..._pairingSecrets, '.project']) {
      await secure.delete(key: '${_slotFor(profile)}$suffix');
    }
  }

  final void Function(Set<String>)? forgetEvidence;
  VaultSync(this.vault, {this.forgetEvidence});

  static const _promptRecords = {
    'messages',
    'attachments',
    'memories',
    'diaries',
  };
  Future<String?> pairingCode() async => (await vault.db.getOptional(
    'SELECT epoch FROM sync_meta WHERE paired=1',
  ))?['epoch'];

  SyncDevice? _device;
  LedgerKeys? _keys;
  final _clock = Stopwatch()..start();
  int? _serverOffset;

  int? _sweptAt;

  /// The project's database rules are from before K1.0 and refuse to delete a
  /// finished reservation (sync/database.rules.json, `leases`).
  final oldRules = ValueNotifier<bool>(false);
  bool _timeUncertain = true;

  // What the project last said about this device's access. Either one is
  // final: nothing this device still has to send can be accepted.
  bool _retired = false, _removed = false;

  /// This installation's member ID once it has signed in to the project.
  String? get deviceId => _uid;
  Iterable<String> get otherMembers =>
      (_keys?.roster.members.keys ?? const <String>[]).where(
        (uid) => uid != _uid,
      );

  Future<SyncDevice> _identity() async {
    // A profile can inspect invitations from different projects before it
    // joins. Do not expose the same signing key or Firebase login to both.
    if (_device != null &&
        _token != null &&
        _clock.elapsedMilliseconds < _expiresAtTick &&
        DateTime.now().isBefore(_expiresAt)) {
      return _device!;
    }
    final url = await project();
    if (_webKey.isEmpty) {
      throw StateError(
        'Enter the Firebase project’s database URL and web API key.',
      );
    }
    final seed = await _loginSeed(url);
    final result = await _account(seed, register: true);
    _token = result['idToken'];
    _uid = result['localId'];
    _expiresAtTick =
        _clock.elapsedMilliseconds + const Duration(minutes: 50).inMilliseconds;
    _expiresAt = DateTime.now().add(const Duration(minutes: 50));
    return _device ??= await SyncDevice.open(_uid!, seed);
  }

  Future<String> _loginSeed(String url) async => wire64(
    deriveKey(
      (await vault.db.get('SELECT seed FROM sync_meta'))['seed'],
      'project/$url',
    ),
  );

  Future<String> pair([String? invitation]) => _exclusive(() async {
    if (await pairingCode() != null) {
      throw StateError('This vault is already paired.');
    }
    return _pairLedger(invitation);
  });

  Future<Map> _account(String identity, {required bool register}) async {
    final body = {
      'email':
          '${base64Url.encode(deriveKey(identity, 'account')).substring(0, 32)}@keep.invalid',
      'password': base64Url.encode(deriveKey(identity, 'login')),
      'returnSecureToken': true,
    };
    Future<Map> auth(String action) async => (await _request(
      'POST',
      Uri.parse('$_auth/accounts:$action?key=$_webKey'),
      body: body,
    )).body;
    try {
      return await auth('signInWithPassword');
    } on SyncRefused catch (e) {
      if (!register || e.status != 400) rethrow;
      return auth('signUp');
    }
  }

  /// Tests answer every request from an in-memory project. The exchange,
  /// its signatures and its encryption run unchanged above this point.
  @visibleForTesting
  static Future<({int status, String body, String? etag, DateTime date})>
  Function(String method, Uri url, String? body, String? match)?
  wire;

  /// How long a request may go without an answer or a further piece of one.
  @visibleForTesting
  static Duration silence = const Duration(minutes: 2);

  /// Tests publish a deletion the way RC 1.0.16 and earlier did, as a marker
  /// with no whole list, to build the history that an upgraded vault holds.
  @visibleForTesting
  static bool publishAsBefore = false;

  /// The names the project holds under `frames` or `objects` for this vault.
  @visibleForTesting
  Future<Set<String>> stored(String collection) => _exclusive(() async {
    await _identity();
    final held = (await _get(collection)).body as Map? ?? const {};
    return held.keys.cast<String>().toSet();
  });

  /// The fields this device seals when it publishes one of its records. The
  /// project holds them encrypted, so this is where a test reads them.
  @visibleForTesting
  Future<Map?> sealedFields(String kind, String id) => vault.db.readTransaction(
    (tx) async =>
        (await _pack(
              tx,
              await tx.get('SELECT * FROM sync_rows WHERE kind=? AND id=?', [
                kind,
                id,
              ]),
            ))['fields']
            as Map?,
  );

  // A recovery reads and writes with the recovery account's own token.
  Uri _url(String path, [String? auth]) => Uri.parse(
    '$_database/islands3/${_code!.split('.')[1]}${path.isEmpty ? '' : '/$path'}.json',
  ).replace(queryParameters: {'auth': auth ?? _token!});
  Future<_Reply> _request(
    String method,
    Uri url, {
    Object? body,
    String? match,
    bool tag = false,
    bool large = false,
  }) async {
    if (_interrupted) throw TimeoutException('Sync paused by Android.');
    final answer = wire;
    if (answer != null) {
      final res = await answer(
        method,
        url,
        body == null ? null : jsonEncode(body),
        match,
      );
      if (url.origin == _database && res.status == 200) _observeTime(res.date);
      if (res.status != 412 && (res.status < 200 || res.status >= 300)) {
        throw SyncRefused(method, res.status, refusalReason(res.body));
      }
      return (
        body: res.body.isEmpty ? null : jsonDecode(res.body),
        tag: tag ? res.etag : null,
        status: res.status,
      );
    }
    final client = _client ??= (privateClient()
      ..connectionTimeout = const Duration(seconds: 8));
    try {
      final sent = body == null
          ? null
          : large
          ? await _encoded(body)
          : utf8.encode(jsonEncode(body));
      final req = await privateRequest(
        client,
        method,
        url,
        json: sent != null,
        etag: tag,
        match: match,
      ).timeout(silence);
      if (sent != null) req.add(sent);
      // The reply starts after the whole body has gone out, and HttpClient
      // reports no progress before that. A photo over a slow uplink needs time
      // for its size: 32 KiB a second is allowed. What arrives is limited by
      // silence, not by its total time.
      final res = await req.close().timeout(
        silence + Duration(seconds: (sent?.length ?? 0) ~/ (32 * 1024)),
      );
      final date = res.headers.date;
      if (date != null && url.origin == _database && res.statusCode == 200) {
        _observeTime(date);
      }
      final bytes = BytesBuilder(copy: false);
      await for (final part in res.timeout(silence)) {
        if (bytes.length + part.length > 96 * 1024 * 1024) {
          throw const FormatException(
            'Sync response exceeds the supported size.',
          );
        }
        bytes.add(part);
      }
      final raw = bytes.takeBytes();
      if (res.statusCode != 412 &&
          (res.statusCode < 200 || res.statusCode >= 300)) {
        throw SyncRefused(
          method,
          res.statusCode,
          refusalReason(utf8.decode(raw)),
        );
      }
      if (tag && res.statusCode == 200 && res.headers.value('etag') == null) {
        throw StateError(
          'The sync server did not provide a conditional write token.',
        );
      }
      return (
        body: raw.isEmpty
            ? null
            : raw.length > _large
            ? await _decoded(raw)
            : jsonDecode(utf8.decode(raw)),
        tag: res.headers.value('etag'),
        status: res.statusCode,
      );
    } on HttpException catch (e) {
      throw HttpException(
        'Sync transport failed for ${url.host}: ${e.message.split('?').first}',
      );
    } on TimeoutException {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
      rethrow;
    }
  }

  Future<_Reply> _get(String path, {bool etag = false, String? auth}) =>
      _request('GET', _url(path, auth), tag: etag);

  // Capture changes at the storage boundary so editor saves, cascades, restore
  // operations and ordinary turns share one replication mechanism. Tracking
  // the UI's Save actions instead would omit dependent deletes and every
  // writer outside that UI. The record column list determines the update
  // trigger's scope: the active head & Figure identity remain separate edits.
  // Deletion settlement and the unified ledger both moved through here;
  // paired schemas and triggers need inspection when fields change.
  static Future<void> trackContent(SqliteWriteContext tx) async {
    // A paired vault persists its triggers across upgrades. Generate each
    // definition once, replacing only stale ones in this transaction.
    final installed = {
      for (final row in await tx.getAll(
        "SELECT name,sql FROM sqlite_schema WHERE type='trigger' AND name GLOB 'sync_*'",
      ))
        row['name']: row['sql'],
    };
    // No device waits for a deletion made while the vault is not paired, so
    // nothing records it. A first pull is not that: it still needs the marks.
    const unpaired = '(SELECT epoch IS NULL AND pulling=0 FROM sync_meta)';
    for (final MapEntry(key: kind, value: cols) in _columns.entries) {
      var seed = false;
      // Settings that begin to sync in a vault already paired. Revision 0 says
      // the owner has not chosen between the devices yet (_accept).
      final joining =
          kind == 'preferences' &&
          installed.containsKey('sync_preferences_INSERT');
      if (kind == 'preferences') await vaultOptions(tx);
      final table = kind == 'heads' ? 'figures' : kind, key = _recordKey(kind);
      // Child rows carry their Figure in a foreign key. Singleton records
      // carry their owner in the primary key. The receiver checks this same
      // rule against the payload in _accept.
      final owner = cols.contains('figure') ? 'figure' : key;
      String portable(String column) =>
          kind == 'preferences' ? _portablePreference(column) : '1';
      final updated = cols.where((c) => c != key).join(',');
      for (final event in ['INSERT', 'UPDATE OF $updated', 'DELETE']) {
        final deleted = event == 'DELETE', ref = deleted ? 'OLD' : 'NEW';
        // Applied peer rows are not local edits. Deletions are always
        // stamped: a pull's cascades and settled references remove rows the
        // peer never saw, and _accept then overwrites the applied row's stamp.
        final gate = deleted ? '1' : '(SELECT pulling FROM sync_meta)=0';
        final name = 'sync_${kind}_${event.split(' ').first}';
        // A setting no other device has seen yet stays at revision 0 however
        // often it changes here, so the first exchange still finds it waiting.
        final next = kind == 'preferences' && !deleted
            ? 'v+(v>0 OR dirty=0)'
            : 'v+1';
        final definition =
            """CREATE TRIGGER $name AFTER $event ON $table
            WHEN $gate AND ${portable('$ref.$key')} BEGIN
            INSERT INTO sync_rows VALUES('$kind',$ref.$key,$ref.$owner,1,(SELECT device FROM sync_meta),${deleted ? 1 : 0},1)
            ON CONFLICT(kind,id) DO UPDATE SET v=$next,writer=excluded.writer,gone=excluded.gone,dirty=1;${deleted ? '''
            DELETE FROM sync_rows WHERE kind='$kind' AND id=OLD.$key AND $unpaired;
            DELETE FROM ledger_objects WHERE name='${kind}_'||OLD.$key AND $unpaired;''' : ''} END""";
        if (installed[name] == definition) continue;
        if (installed.containsKey(name)) await tx.execute('DROP TRIGGER $name');
        await tx.execute(definition);
        if (event == 'INSERT') seed = true;
      }
      if (!seed) continue;
      await tx.execute(
        "INSERT OR IGNORE INTO sync_rows SELECT ?,$key,$owner,${joining ? 0 : 1},(SELECT device FROM sync_meta),0,1 FROM $table WHERE ${portable(key)}",
        [kind],
      );
    }
  }

  /// Gives the chats in Director mode, which each device kept outside its
  /// options, their shared name.
  static Future<void> vaultOptions(SqliteWriteContext tx) async {
    await tx.execute(
      '''INSERT OR IGNORE INTO preferences SELECT '${Vault.directingKey}',json_group_array(figure)
         FROM (SELECT figure FROM room_state WHERE directing=1 ORDER BY figure) HAVING count(*)>0''',
    );
  }

  /// The voice records of the Figures that read with their saved sample here,
  /// before a pull brings another device's choice.
  static Future<Set<String>> _sampleVoices(SqliteWriteContext tx) async => {
    for (final row in await tx.getAll(
      """SELECT DISTINCT figure FROM assets WHERE kind='voice sample'
         AND NOT EXISTS(SELECT 1 FROM preferences WHERE key='voice.'||figure)
         AND NOT EXISTS(SELECT 1 FROM sync_rows WHERE kind='preferences' AND id='voice.'||figure)""",
    ))
      'preferences_voice.${row['figure']}',
  };

  static Future<void> _askAboutSample(SqliteWriteContext tx, String name) =>
      tx.execute('INSERT OR REPLACE INTO preferences VALUES(?,?)', [
        '$_unsettled${name.substring('preferences_'.length)}',
        _sample,
      ]);

  /// Creates sync_bases in a paired vault (schema 29, vault.dart) and fills
  /// it for every Figure and profile row that has no edit waiting to be sent.
  /// Such a row holds exactly what the vault agreed, so its own fields are
  /// the base. A row with a pending edit (made under RC 1.2) gets none and
  /// keeps the whole-record rule until its next acknowledgement.
  static Future<void> keepFieldBases(SqliteWriteContext tx) async {
    await tx.execute(_fieldBases);
    for (final kind in _fieldMerged) {
      final cols = _columns[kind]!.map((c) => 't.$c AS $c').join(',');
      for (final row in await tx.getAll(
        'SELECT $cols FROM $kind t JOIN sync_rows s '
        'ON s.kind=? AND s.id=t.id AND s.dirty=0 AND s.gone=0',
        [kind],
      )) {
        await _keepBase(tx, kind, row['id'], {...row});
      }
    }
  }

  static Future<void> _keepBase(
    SqliteWriteContext tx,
    String kind,
    String id,
    Map? fields,
  ) => fields == null
      ? tx.execute('DELETE FROM sync_bases WHERE kind=? AND id=?', [kind, id])
      : tx.execute('INSERT OR REPLACE INTO sync_bases VALUES(?,?,?,?)', [
          kind,
          id,
          kind == 'figures' ? id : null,
          jsonEncode(fields),
        ]);

  // The hosted slot serializes writers, including manual writers on different
  // devices. Only the vault transaction owns completion. A lease ends after ten
  // minutes at most, so another device can retry after a process dies between
  // inference and commit, and releasing it deletes it (_ledgerLease).
  Future<String?> writingLease(String id, {String? release}) =>
      _exclusive(() async {
        if (await pairingCode() == null) return 'local';
        await _converge();
        return _reportFailure(() => _ledgerLease(id, release));
      });

  bool _interrupted = false, _syncing = false;

  // The OS may withdraw a background job's network window. Stop its
  // HTTP operation without advancing a witness or discarding pending edits.
  void interruptSync() {
    if (!_syncing) return;
    _interrupted = true;
    _client?.close(force: true);
    _client = null;
  }

  Future<void> sync() => _exclusive(() async {
    _syncing = true;
    _interrupted = false;
    try {
      if (await _reportFailure(retiring)) {
        _code ??= await pairingCode();
        await _reportFailure(_retireLedger);
      } else if (await _reportFailure(leaving)) {
        if (!await _finishLeaving()) throw _status.value!.lastFailure!;
      } else {
        await _converge();
      }
    } finally {
      _syncing = _interrupted = false;
    }
  });
  Future<T> _reportFailure<T>(Future<T> Function() action) async {
    try {
      return await action();
    } catch (e, stack) {
      // Dart reports a connect deadline as a SocketException and a connection
      // lost after it opened as an HttpException. TLS, server rejection and
      // Barghest verification failures need separate attention.
      final state =
          _interrupted ||
              e is SocketException ||
              e is HttpException ||
              e is TimeoutException ||
              e is SyncRefused && e.status >= 500
          ? SyncState.pending
          : SyncState.requiresAttention;
      var detail = _cause(e);
      for (final secret in [_token, _webKey]) {
        if (secret != null && secret.isNotEmpty) {
          detail = detail.replaceAll(secret, '[credential redacted]');
        }
      }
      final failure = SyncFailure(detail);
      _status.value = (
        state: state,
        lastFailure: failure,
        syncedAt: _status.value?.syncedAt,
      );
      Error.throwWithStackTrace(failure, stack);
    }
  }

  Future<void> _converge() => _reportFailure(() async {
    // A scanned invitation uses this client for its admission mailbox before
    // the owner consents to merge. Background sync only follows a saved pair.
    final saved = await pairingCode();
    if (saved == null) {
      _status.value = null;
      return;
    }
    _code = saved;
    await _exchangeLedger();
    await _sweepTemporary();
    _matched();
  });

  void _matched() => _status.value = (
    state: SyncState.synced,
    lastFailure: _status.value?.lastFailure,
    syncedAt: DateTime.now(),
  );

  int _order(String key) {
    if (key.startsWith('figures_')) return 0;
    if (key.startsWith('portraitCrops_') ||
        key.startsWith('favorites_') ||
        key.startsWith('heads_')) {
      return 2;
    }
    return 1;
  }

  // A deletion always outranks content. Concurrent edits use (revision, device) as the tie-break.
  int _compare(_Row a, _Row b) {
    if (a['gone'] != b['gone']) return a['gone'] == true ? 1 : -1;
    final rev = (a['v'] as int).compareTo(b['v'] as int);
    return rev != 0
        ? rev
        : (a['writer'] as String).compareTo(b['writer'] as String);
  }

  _Row _stamp(Map row) => {
    'v': row['v'],
    'writer': row['writer'],
    'gone': row['gone'] == 1,
    'figure': row['figure'],
  };
  // Apply verified record state, using the same conflict rule regardless of
  // arrival order. A deletion waiting here is not a reversible visibility
  // toggle; an edit from elsewhere cannot restore the record. Draft
  // route settings and private credentials are not equivalent to portable
  // route changes. Preserve the distinction so receiving a redacted route
  // cannot overwrite the recipient's own local endpoint configuration.
  Future<bool> _accept(
    SqliteWriteContext tx,
    String key,
    _Row r,
    Set<String> invalidated, {
    // Figures whose history was erased here, which the sender had not seen.
    Set<String> erasedHere = const {},
  }) async {
    final cut = key.indexOf('_');
    if (cut < 1) throw const FormatException('Invalid sync record.');
    final kind = key.substring(0, cut), id = key.substring(cut + 1);
    final cols =
        _columns[kind] ?? (throw const FormatException('Unknown sync record.'));
    final primary = _recordKey(kind);
    if (kind == 'preferences' &&
        (r['figure'] != id || !_portablePrefixes.any(id.startsWith))) {
      throw const FormatException('Device-local preference in sync record.');
    }
    final old = await tx.getOptional(
      'SELECT * FROM sync_rows WHERE kind=? AND id=?',
      [kind, id],
    );
    // Sent by RC 2.1.3 and 2.1.4. This device keeps its own, and no revision
    // of the shared one (Vault.keepPortraitLayout).
    if (old == null &&
        kind == 'preferences' &&
        Vault.portraitLayout.keys.any((name) => id == 'room.option.$name')) {
      return false;
    }
    final owner = r['figure'] as String;
    if (old != null) {
      if (old['figure'] != owner) {
        throw const FormatException('Sync record changed its owning Figure.');
      }
      final waiting =
          kind == 'preferences' && old['v'] == 0 && old['dirty'] == 1;
      final order = waiting && r['writer'] != old['writer']
          ? 1
          : _compare(r, _stamp(old));
      if (waiting && order > 0) {
        await tx.execute(
          "INSERT OR REPLACE INTO preferences SELECT '$_unsettled'||key,value FROM preferences WHERE key=? AND value IS NOT ?",
          [id, r['gone'] == true ? null : (r['fields'] as Map)['value']],
        );
      }
      if (order != 0 && _fieldMerged.contains(kind)) {
        final merged = await _merge(tx, kind, id, r, old, theirs: order > 0);
        if (merged != null) return merged;
      }
      if (order <= 0) {
        // A signed frame carrying our current revision acknowledges the edit
        // even if the app quit before its publisher saw the HTTP success.
        if (order == 0 && old['dirty'] == 1) {
          // A setting at revision 0 keeps it when it changes on the way out.
          final resend =
              waiting &&
              r['gone'] != true &&
              await tx.getOptional(
                    'SELECT 1 FROM preferences WHERE key=? AND value IS NOT ?',
                    [id, (r['fields'] as Map)['value']],
                  ) !=
                  null;
          await tx.execute(
            'UPDATE sync_rows SET ${resend ? 'v=1' : 'dirty=0'} WHERE kind=? AND id=?',
            [kind, id],
          );
          // What was sent is now what the vault agreed.
          if (_fieldMerged.contains(kind)) {
            await _keepBase(
              tx,
              kind,
              id,
              r['gone'] == true ? null : r['fields'] as Map,
            );
          }
        }
        return false;
      }
      if (_promptRecords.contains(kind)) invalidated.add(owner);
    }
    final row = r['gone'] == true
        ? null
        : Map<String, dynamic>.from(r['fields'] as Map);
    if (row != null && (row[primary] != id || (row['figure'] ?? id) != owner)) {
      throw const FormatException('Sync record identity mismatch.');
    }
    if (row != null && row.containsKey('body64')) {
      row['body'] = base64Decode(row.remove('body64'));
    }
    // A record of a deleted Figure is dead on arrival, and so are its What Ifs,
    // its voice setting and a message of a history erased here. References
    // stranded by other peer deletions are settled once per pull
    // (_settleReferences).
    final of = switch (kind) {
      'figures' => row?['parentFigure'],
      'preferences' => id.startsWith('voice.') ? id.substring(6) : null,
      _ => owner,
    };
    final orphan =
        kind == 'messages' && old == null && erasedHere.contains(owner) ||
        of != null &&
            await tx.getOptional(
                  "SELECT 1 FROM sync_rows WHERE kind='figures' AND id=? AND gone=1",
                  [of],
                ) !=
                null;
    if (row == null || orphan) {
      if (kind != 'heads') {
        await tx.execute('DELETE FROM $kind WHERE $primary=?', [id]);
      }
    } else if (kind == 'heads') {
      await tx.execute('UPDATE figures SET head=? WHERE id=?', [
        row['head'],
        id,
      ]);
    } else {
      if (kind == 'assets') SoulCompile.validateAsset(row);
      if ((kind == 'memories' || kind == 'diaries') &&
          row.containsKey('sources')) {
        final sources = row['sources'];
        final ids = sources is String ? jsonDecode(sources) : null;
        if (ids is! List || ids.any((id) => id is! String)) {
          throw FormatException('Invalid source list in $kind.');
        }
      }
      if (_isCustom(kind, row)) {
        final local = await tx.getOptional(
          "SELECT * FROM $kind WHERE id=? AND endpoint!=''",
          [id],
        );
        row.addAll(
          local != null && !isProviderRef(local['endpoint'])
              ? ModelSettings.from(local).fields
              : privateModel,
        );
      }
      final writable = [
        for (final c in cols)
          if (row.containsKey(c) && !(kind == 'recollections' && c == 'id')) c,
      ];
      final update = writable
          .where((c) => c != primary)
          .map((c) => '$c=excluded.$c')
          .join(',');
      await tx.execute(
        'INSERT INTO $kind(${writable.join(',')}) VALUES(${List.filled(writable.length, '?').join(',')}) ON CONFLICT($primary) DO UPDATE SET $update',
        [for (final c in writable) row[c]],
      );
    }
    // An orphaned record is stored as deleted here. The next whole list this
    // device publishes leaves it out.
    await tx.execute('INSERT OR REPLACE INTO sync_rows VALUES(?,?,?,?,?,?,?)', [
      kind,
      id,
      owner,
      r['v'],
      r['writer'],
      row == null || orphan ? 1 : 0,
      row != null && orphan ? 1 : 0,
    ]);
    if (_fieldMerged.contains(kind)) {
      await _keepBase(
        tx,
        kind,
        id,
        row == null || orphan ? null : r['fields'] as Map,
      );
    }
    return true;
  }

  // Offline edits to different fields of one Figure, or of the profile, on
  // two devices. Without a common ancestor the (revision, device) rule kept
  // one whole record and silently dropped the other device's field. The base
  // is what this device last agreed with the vault (sync_bases): a field
  // changed on one side only takes that side's value, a field both changed
  // keeps the rule's winner ([theirs] is true when the arriving revision
  // outranks this device's pending one). A result that differs from both
  // sides is stored as this device's own edit one revision above both, so it
  // is published and every peer, RC 1.2 included, applies it as an ordinary
  // newer revision. An RC 1.2 device that receives a revision while its own
  // edit is pending still keeps one whole record. Deletions are not merged:
  // they keep their precedence in _compare. Returns null when _accept's own
  // rule applies unchanged.
  Future<bool?> _merge(
    SqliteWriteContext tx,
    String kind,
    String id,
    _Row r,
    Map old, {
    required bool theirs,
  }) async {
    if (r['gone'] == true || old['gone'] == 1 || old['dirty'] != 1) {
      return null;
    }
    final arriving = r['fields'] as Map, primary = _recordKey(kind);
    if (arriving[primary] != id) {
      throw const FormatException('Sync record identity mismatch.');
    }
    final self = (await tx.get('SELECT device FROM sync_meta'))['device'];
    if (r['writer'] == self) {
      // This device's own earlier revision, now in signed history: a peer's
      // next edit starts from it, not from the older base.
      await _keepBase(tx, kind, id, arriving);
      return null;
    }
    final stored = await tx.getOptional(
      'SELECT fields FROM sync_bases WHERE kind=? AND id=?',
      [kind, id],
    );
    if (stored == null) return null;
    final base = jsonDecode(stored['fields']) as Map;
    final mine = (await _pack(tx, old))['fields'] as Map;
    // A column the arriving fields lack (a writer of an older schema) was
    // not changed there.
    final merged = {
      for (final c in _columns[kind]!)
        c: !arriving.containsKey(c) || arriving[c] == base[c]
            ? mine[c]
            : mine[c] == base[c] || theirs
            ? arriving[c]
            : mine[c],
    };
    bool same(Map side) => merged.entries.every((e) => side[e.key] == e.value);
    if (theirs && same(arriving)) return null;
    // The other side's revision is now the agreed one: this device's pending
    // edit will replace it, and a peer's next edit starts from it.
    await _keepBase(tx, kind, id, arriving);
    if (!theirs && same(mine)) return false;
    final edited = [
      for (final c in _columns[kind]!)
        if (c != primary) c,
    ];
    await tx.execute(
      'UPDATE $kind SET ${edited.map((c) => '$c=?').join(',')} WHERE $primary=?',
      [for (final c in edited) merged[c], id],
    );
    // The pull holds sync_meta.pulling, so the update above is not stamped
    // by the trigger: stamp the merge here.
    final v = r['v'] as int, local = old['v'] as int;
    await tx.execute(
      'UPDATE sync_rows SET v=?,writer=?,dirty=1 WHERE kind=? AND id=?',
      [(v > local ? v : local) + 1, self, kind, id],
    );
    return true;
  }

  // A peer's deletion can strand local references the peer never saw: an
  // offline reply under an erased or withdrawn message, a crop of a deleted
  // photo, an attachment of a deleted turn, a What If room whose parent
  // has not been sent. Settle them with each foreign key's own
  // action: the room detaches (SET NULL); any other record is deleted and its
  // DELETE trigger marks it for the next whole list. A deleted reply strands
  // its own replies, so repeat until nothing is stranded. Without this the
  // deferred constraint fails the pull's commit on every later attempt.
  static Future<void> _settleReferences(
    SqliteWriteContext tx, {
    required bool checkpoint,
  }) async {
    for (;;) {
      final stranded = await tx.getAll(
        '''SELECT s."table",s.rowid,s.parent,f."from" AS link
        FROM pragma_foreign_key_check s JOIN pragma_foreign_key_list(s."table") f
        ON f.id=s.fkid AND (f."to" IS NULL OR f."to"='id')''',
      );
      if (stranded.isEmpty) return;
      for (final s in stranded) {
        final table = s['table'], parent = s['parent'], link = s['link'];
        if (table != 'figures' && !checkpoint) {
          // An omitted parent is not proof of a deletion. The transaction
          // must retain local rows and its old witness on incomplete history.
          final row = await tx.getOptional(
            'SELECT EXISTS(SELECT 1 FROM sync_rows '
            'WHERE kind=? AND id=child."$link" AND gone=1) AS removed '
            'FROM "$table" child WHERE child.rowid=?',
            [parent, s['rowid']],
          );
          // An earlier deletion can already have cascaded to this row.
          if (row == null) continue;
          if (row['removed'] != 1) {
            throw FormatException(
              'Missing $parent for $table in signed history.',
            );
          }
        }
        await tx.execute(
          table == 'figures'
              ? 'UPDATE figures SET "$link"=NULL WHERE rowid=?'
              : 'DELETE FROM "$table" WHERE rowid=?',
          [s['rowid']],
        );
      }
    }
  }

  Future<_Row> _pack(SqliteReadContext tx, Map local) async {
    final r = _stamp(local), kind = local['kind'] as String;
    if (r['gone'] != true) {
      final row = {
        ...await tx.get(
          'SELECT ${_columns[kind]!.join(',')} FROM ${kind == 'heads' ? 'figures' : kind} WHERE ${_recordKey(kind)}=?',
          [local['id']],
        ),
      };
      if (_isCustom(kind, row)) row.addAll(privateModel);
      if (row['body'] is Uint8List) {
        row['body64'] = base64Encode(row.remove('body'));
      }
      r['fields'] = row;
    }
    return r;
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Removes a paired device from the vault, with everything it left hosted.
  Future<void> removeMember(String uid) => _exclusive(() async {
    _code ??= await pairingCode();
    if (_code == null) throw StateError('Pair this vault first.');
    await _changeLedger(remove: uid);
  });

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Disconnects this device: sends what it has not sent, erases what it still
  /// owes the project, and deletes its waiting provider copy and its login.
  /// Only this device's journal names some of that. False when the project
  /// cannot be reached. Every later sync then tries again until it is done.
  Future<bool> leave() => _exclusive(() async {
    if (await pairingCode() == null) {
      await _forgetLedger();
      return true;
    }
    // Retiring also disconnects, and a finished disconnect would drop it.
    if (await _job('.retiring') != null) {
      _code ??= await pairingCode();
      try {
        await _reportFailure(_retireLedger);
        return true;
      } on SyncFailure {
        return false;
      }
    }
    if (await _job('.leaving') == null) {
      await _setJob('.leaving', '1');
    }
    _syncing = true;
    _interrupted = false;
    try {
      return await _finishLeaving();
    } finally {
      _syncing = _interrupted = false;
    }
  });

  /// Whether this device is disconnecting, or retiring the vault, and has not
  /// reached the project yet.
  Future<bool> leaving() async => await _job('.leaving') != null;
  Future<bool> retiring() async => await _job('.retiring') != null;

  Future<bool> _finishLeaving() async {
    try {
      try {
        await _converge();
        await _reportFailure(() async {
          // Only this device's own secret names an invitation it left open.
          await _withdrawInvitation();
          await _request(
            'DELETE',
            _url('objects/${_providerRef(_code!, _uid!)}'),
          );
        });
      } on SyncFailure {
        if (!_retired && !_removed) rethrow;
      }
      await _reportFailure(_deleteLogin);
    } on SyncFailure {
      return false;
    }
    await _forgetLedger(former: !_retired);
    return true;
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Deletes the hosted vault. Once confirmed it is repeated until the project
  /// no longer holds it.
  Future<void> retire() => _exclusive(() async {
    _code ??= await pairingCode();
    if (_code == null) return;
    await _setJob('.retiring', _code);
    await _reportFailure(_retireLedger);
  });

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Finishes the confirmed retirements of the vaults that are not open, also
  /// of one whose local files are deleted. A record goes only when the project
  /// has confirmed that the vault is gone. True while any is left.
  Future<bool> finishRetirements() async {
    var waiting = false;
    for (final key in (await retirements()).keys) {
      // In turn with abandonExit, so that one the owner stopped does not start.
      await _exclusive(() async {
        final record = await secure.read(key: key);
        if (record == null) return;
        final sync = VaultSync(vault);
        try {
          await sync._retireFrom(jsonDecode(record) as List);
          await secure.delete(key: key);
        } catch (_) {
          waiting = true;
        } finally {
          sync.close();
        }
      });
    }
    return waiting;
  }

  Future<void> _retireFrom(List record) async {
    final [String url, String key, String code, String seed] = record;
    _database = url;
    _webKey = key;
    _code = code;
    // Keep can have stopped between deleting this login and its record. A new
    // login can still see that the vault is gone.
    final login = await _account(seed, register: true);
    _token = login['idToken'];
    _uid = login['localId'];
    await _deleteHosted();
    try {
      await _deleteAccount(_token!);
    } on SyncRefused catch (e) {
      if (e.status >= 500) rethrow;
    }
  }

  /// The unfinished retirements of vaults that are not open, by record, with
  /// the host of the project that has yet to confirm each.
  Future<Map<String, String>> retirements() async => {
    for (final MapEntry(:key, :value) in (await secure.under(
      _retirements,
    )).entries)
      if (key != _retirement) key: Uri.parse(jsonDecode(value)[0]).host,
  };

  /// The owner's own choice to stop an exit the project has not confirmed: this
  /// vault's, or one of [retirements]. The vault is disconnected here, so that
  /// opening it neither resumes the exit nor syncs again.
  Future<void> abandonExit([String? record]) => _exclusive(() async {
    if (record == null) return _forgetLedger();
    final profile = record.substring(_retirements.length);
    if (!(await Vault.profiles()).contains(profile)) {
      return secure.delete(key: record);
    }
    final other = await Vault.open(
      profile: profile,
      savedRestore: profile != 'studio',
    );
    final sync = VaultSync(other);
    try {
      await sync.abandonExit();
    } finally {
      sync.close();
      await other.close();
    }
  });

  Future<void> cleanup() => _exclusive(() async {
    _code ??= await pairingCode();
    if (_code == null) throw StateError('Pair this vault first.');
    await _reportFailure(() => _exchangeLedger(replace: true));
    _matched();
  });
}
