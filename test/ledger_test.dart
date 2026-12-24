import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:keep/cloned_voice.dart';
import 'package:keep/voice.dart';
import 'package:keep/device_keys.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:keep/appearance.dart';
import 'package:keep/host_health.dart';
import 'package:keep/vault.dart';
import 'package:keep/sync.dart';
import 'package:keep/sync_page.dart';
import 'support/fakes.dart';

// Device sync between several vaults in one process. The exchange, its
// signatures and its encryption are the application's own. Only the network
// is replaced: every request is answered from the in-memory project below,
// which also shows exactly what a Firebase project would be left holding.
//
// The test runner needs the same native device-key library as the app.
//
// With KEEP_LEDGER_DATABASE and KEEP_LEDGER_WEB_KEY set, the same tests run
// against that Firebase project over the network, under its real rules, and
// retire each vault they made.

final _liveDatabase = Platform.environment['KEEP_LEDGER_DATABASE'] ?? '',
    _liveKey = Platform.environment['KEEP_LEDGER_WEB_KEY'] ?? '';
final _live = _liveDatabase.isNotEmpty && _liveKey.isNotEmpty;
final _database = _live
    ? _liveDatabase
    : 'https://unit-default-rtdb.firebaseio.com';

/// Sign-in and a Realtime Database tree, with conditional writes. An empty
/// node does not exist, as in Firebase. Security rules are not modelled.
class _Project {
  final accounts = <String, ({String password, String uid})>{};
  int _made = 0;
  final tree = <String, dynamic>{};
  final requests = <String>[];

  /// Uploads whose content Firebase would send back in its reply.
  final echoed = <String>[];

  /// Runs before a request is answered: what the owner does on a device
  /// while that device's request is on its way.
  Future<void> Function(String request)? during;

  Map<String, dynamic> get vault =>
      ((tree['islands3'] as Map?)?.values.single as Map).cast();
  Set<String> keys(String node) =>
      ((vault[node] as Map?)?.keys ?? const <String>[]).cast<String>().toSet();
  int count(String method, String part) => requests
      .where((r) => r.startsWith('$method ') && r.contains(part))
      .length;

  Future<({int status, String body, String? etag, DateTime date})> answer(
    String method,
    Uri url,
    String? body,
    String? match,
  ) async {
    await null;
    ({int status, String body, String? etag, DateTime date}) reply(
      int status,
      Object? value, [
      String? etag,
    ]) => (
      status: status,
      body: jsonEncode(value),
      etag: etag,
      date: DateTime.now(),
    );
    if (url.host == 'identitytoolkit.googleapis.com') {
      final sent = jsonDecode(body!) as Map;
      if (url.path.endsWith(':delete')) {
        accounts.removeWhere(
          (_, known) => 'token-${known.uid}' == sent['idToken'],
        );
        return reply(200, {});
      }
      final email = sent['email'] as String, password = sent['password'];
      final known = accounts[email];
      if (url.path.endsWith(':signUp')) {
        if (known != null) {
          return reply(400, {
            'error': {'message': 'EMAIL_EXISTS'},
          });
        }
        accounts[email] = (
          password: password,
          uid: 'uid${++_made}x${email.substring(0, 6)}',
        );
      } else if (known == null || known.password != password) {
        return reply(400, {
          'error': {'message': 'INVALID_LOGIN_CREDENTIALS'},
        });
      }
      final uid = accounts[email]!.uid;
      return reply(200, {'idToken': 'token-$uid', 'localId': uid});
    }
    expect(url.origin, _database);
    expect(url.path, endsWith('.json'));
    final path = url.path
        .substring(1, url.path.length - 5)
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    requests.add('$method ${path.join('/')}');
    await during?.call(requests.last);
    dynamic read() {
      dynamic node = tree;
      for (final key in path) {
        node = switch (node) {
          Map m => m[key],
          List l when int.tryParse(key) != null && int.parse(key) < l.length =>
            l[int.parse(key)],
          _ => null,
        };
      }
      return node;
    }

    String tag(dynamic node) =>
        node == null ? 'null_etag' : 'e${jsonEncode(node).hashCode}';
    void write(dynamic value) {
      final parents = <Map>[tree];
      for (final key in path.take(path.length - 1)) {
        parents.add(parents.last.putIfAbsent(key, () => <String, dynamic>{}));
      }
      if (value == null) {
        parents.last.remove(path.last);
      } else {
        parents.last[path.last] = value;
      }
      for (var i = parents.length - 1; i > 0; i--) {
        if (parents[i].isEmpty) parents[i - 1].remove(path[i - 1]);
      }
    }

    final now = read();
    switch (method) {
      case 'GET':
        if (url.queryParameters['shallow'] == 'true' && now is Map) {
          return reply(200, {for (final key in now.keys) key: true});
        }
        return reply(200, now, tag(now));
      case 'PUT':
        if (match != null && match != tag(now)) return reply(412, now);
        write(jsonDecode(body!));
        if (url.queryParameters['print'] == 'silent') {
          return (status: 204, body: '', etag: null, date: DateTime.now());
        }
        if (path.contains('objects') || path.contains('frames')) {
          echoed.add(requests.last);
        }
        return reply(200, read());
      case 'DELETE':
        if (match != null && match != tag(now)) return reply(412, now);
        write(null);
        return reply(200, null);
    }
    return reply(405, {'error': 'unsupported'});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final native = File(deviceKeyLibrary).existsSync();
  late Directory root;
  late _Project project;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('keep-ledger-');
    await Directory('${root.path}/support').create(recursive: true);
    await Directory('${root.path}/temp').create(recursive: true);
    PathProviderPlatform.instance = TempPaths(root.path);
    FlutterSecureStoragePlatform.instance = MemoryStore();
    project = _Project();
    VaultSync.wire = _live ? null : project.answer;
    if (_live) HttpOverrides.global = null;
    VaultSync.publishAsBefore = false;
  });
  tearDown(() async {
    VaultSync.wire = null;
    VaultSync.publishAsBefore = false;
    await root.delete(recursive: true);
  });

  Future<VaultSync> device(
    String profile, {
    void Function(Set<String>)? forgetEvidence,
  }) async {
    final vault = await Vault.open(profile: profile);
    final sync = VaultSync(vault, forgetEvidence: forgetEvidence);
    addTearDown(() async {
      await sync.settled;
      // A live run retires the vault it made. The devices close newest
      // first, and the first that is still a member retires it; the rest are
      // refused, which is the expected answer.
      if (_live && await sync.pairingCode() != null) {
        try {
          await sync.retire();
        } on Object {
          // Removed from the vault, or the vault is already retired.
        }
      }
      sync.close();
      await vault.close();
    });
    await sync.configure(_database, _live ? _liveKey : 'web-key');
    return sync;
  }

  Future<void> join(VaultSync member, VaultSync joiner) async {
    final invite = await member.inviteForDisplay();
    expect((await joiner.requestAdmission(invite)).approved, isFalse);
    await member.approvePending((await member.pendingAdmission())!);
    await joiner.pair(invite);
  }

  Future<void> figure(VaultSync d, String id) => d.vault.db.writeTransaction(
    (tx) => Figure(id: id, name: 'Figure $id', soul: 'Soul.').insert(tx),
  );
  Future<String> say(VaultSync d, String figure, String body) async {
    final room = await d.vault.figure(figure);
    return d.vault.append(
      figure,
      room.head,
      room.head,
      'user',
      body,
      generation: room.historyGeneration,
    );
  }

  // The owner's own deletions: take back the newest message, or Erase.
  Future<void> takeBack(VaultSync d, String figure) async {
    final head =
        (await d.vault.db.get('SELECT head FROM figures WHERE id=?', [
              figure,
            ]))['head']
            as String;
    expect(await d.vault.unsay(figure, head, draft: ''), isNotNull);
  }

  Future<List<String>> bodies(VaultSync d) async => [
    for (final row in await d.vault.db.getAll(
      'SELECT body FROM messages ORDER BY body',
    ))
      row['body'] as String,
  ];
  Future<List<String>> figures(VaultSync d) async => [
    for (final row in await d.vault.db.getAll(
      'SELECT id FROM figures ORDER BY id',
    ))
      row['id'] as String,
  ];
  // A record with a fixed name, which can be deleted and made again.
  const palette = 'room.option.palette';
  Future<void> prefer(VaultSync d, String value) => d.vault.db.execute(
    'INSERT INTO preferences VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',
    [palette, value],
  );
  Future<void> unprefer(VaultSync d) =>
      d.vault.db.execute('DELETE FROM preferences WHERE key=?', [palette]);
  Future<String?> preferred(VaultSync d) async =>
      (await d.vault.db.getOptional(
            'SELECT value FROM preferences WHERE key=?',
            [palette],
          ))?['value']
          as String?;

  Future<int> scalar(VaultSync d, String sql) async =>
      (await d.vault.db.get(sql)).values.single as int;
  Future<int> live(VaultSync d) =>
      scalar(d, 'SELECT count(*) FROM sync_rows WHERE gone=0');
  Future<int> markers(VaultSync d) =>
      scalar(d, 'SELECT count(*) FROM sync_rows WHERE gone=1');

  // The project holds one frame, and one object for each record that exists.
  Future<void> holdsOnlyWhatExists(VaultSync d) async {
    expect(await d.stored('frames'), hasLength(1));
    expect(await d.stored('objects'), hasLength(await live(d)));
    expect(await markers(d), 0);
    expect(await scalar(d, 'SELECT count(*) FROM ledger_witness'), 1);
    expect(
      await scalar(d, 'SELECT count(*) FROM ledger_objects WHERE name IS NULL'),
      0,
    );
  }

  group('device sync', skip: native ? null : 'Missing $deviceKeyLibrary', () {
    test(
      'an existing pair picks up saved playback choices without re-pairing',
      () async {
        final a = await device('a');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        // Recreate the old filter before saving the local choices.
        final db = a.vault.db;
        for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
          final name = 'sync_preferences_$event';
          final trigger =
              (await db.get('SELECT sql FROM sqlite_schema WHERE name=?', [
                    name,
                  ]))['sql']
                  as String;
          await db.execute('DROP TRIGGER $name');
          await db.execute(
            trigger.replaceAll(
              "GLOB 'room.option.*'",
              "IN ('room.option.palette')",
            ),
          );
        }
        await db.execute(
          "INSERT INTO preferences VALUES('room.option.speechRate','1.5')",
        );
        expect(
          await scalar(
            a,
            "SELECT count(*) FROM sync_rows WHERE id='room.option.speechRate'",
          ),
          0,
        );
        final upgraded = VaultSync(a.vault);
        addTearDown(upgraded.close);
        await upgraded.sync();
        await b.sync();
        expect(
          (await b.vault.db.get(
            "SELECT value FROM preferences WHERE key='room.option.speechRate'",
          ))['value'],
          '1.5',
        );
        await db.execute(
          "INSERT INTO preferences VALUES('room.option.readReplies','on')",
        );
        await db.execute(
          "UPDATE preferences SET value='1.1' WHERE key='room.option.speechRate'",
        );
        await upgraded.sync();
        await b.sync();
        expect(
          await scalar(
            b,
            "SELECT count(*) FROM preferences WHERE (key='room.option.speechRate' AND value='1.1') OR (key='room.option.readReplies' AND value='on')",
          ),
          2,
        );
      },
    );

    test(
      'discarding a reviewed transfer leaves a newer delivery intact',
      () async {
        final a = await device('a');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        final uid = b.deviceId!;
        late String receipt;
        Future<String?> read() async {
          final transfer = await b.syncAndCheckProviders(
            onReceipt: (value) => receipt = value,
          );
          return transfer?.accounts['name'] as String?;
        }

        await a.sendProviders(uid, {'name': 'first'});
        expect(await read(), 'first');
        await a.sendProviders(uid, {'name': 'second'});
        expect(await b.clearProviders(receipt), isFalse);
        expect(await read(), 'second');
        expect(await b.clearProviders(receipt), isTrue);
        expect(await read(), isNull);
        // Nothing to add is not a transfer. It can still be discarded.
        await a.sendProviders(uid, {});
        await expectLater(read(), throwsFormatException);
        expect(await b.clearProviders(receipt), isTrue);
      },
    );

    test(
      'a committed turn with a lost acknowledgement can still be taken back',
      () async {
        final a = await device('a');
        await figure(a, 'f');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await say(a, 'f', 'temporary');
        VaultSync.wire = (method, url, body, match) async {
          final response = await project.answer(method, url, body, match);
          if (method == 'PUT' &&
              url.path.endsWith('/control/head.json') &&
              response.status == 200) {
            VaultSync.wire = project.answer;
            throw const SocketException('Lost the response after commit.');
          }
          return response;
        };
        await expectLater(a.sync(), throwsA(isA<SyncFailure>()));
        await b.sync();
        expect(await bodies(b), ['temporary']);
        await takeBack(a, 'f');
        await a.sync();
        await b.sync();
        expect(await bodies(a), isEmpty);
        expect(await bodies(b), isEmpty);
        await holdsOnlyWhatExists(a);
        expect(await scalar(a, 'SELECT count(*) FROM ledger_publications'), 0);
      },
      skip: _live ? true : null,
    );

    test(
      'offline What If creations keep both histories and agree on room names',
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await b.sync();
        Future<String> create(Vault vault, String text) async {
          final id = await vault.createWhatIf(await vault.figure('f1'), text);
          await vault.append(id, null, null, 'user', text);
          return id;
        }

        final first = await create(a.vault, 'A storm');
        final second = await create(b.vault, 'A clear day');
        await a.sync();
        await b.sync();
        await a.sync();
        for (final vault in [a.vault, b.vault]) {
          final rooms = RoomGroup.from(await vault.figures()).single.rooms;
          expect(rooms.skip(1).map((r) => r.label), ['What If', 'What If 2']);
          for (final id in [first, second]) {
            final room = await vault.figure(id);
            expect(room.label, (await a.vault.figure(id)).label);
            expect(
              (await vault.history(id, room.head)).single.body,
              id == first ? 'A storm' : 'A clear day',
            );
          }
        }
      },
    );

    test('Pocket voice follows the Figure across paired vaults', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await a.vault.db.execute("""INSERT INTO preferences VALUES
        ('room.option.speechRate','1.25'),('room.option.readReplies','on'),
        ('room.option.refinement','full'),('voice.f1','Desktop speaker')""");
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      expect((await FigureVoice.load(b.vault, 'f1')).system, 'Desktop speaker');
      expect(
        await b.vault.db.getAll(
          "SELECT key,value FROM preferences WHERE key GLOB 'room.option.*' ORDER BY key",
        ),
        [
          {'key': 'room.option.readReplies', 'value': 'on'},
          {'key': 'room.option.refinement', 'value': 'full'},
          {'key': 'room.option.speechRate', 'value': '1.25'},
        ],
      );
      final pcm = Uint8List(48000 * 2 * 20);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = i & 255;
      }
      await VoiceSample(48000, pcm).save(a.vault, 'f1');
      await a.sync();
      await b.sync();
      final received = await FigureVoice.load(b.vault, 'f1');
      expect(received.system, isNull);
      expect(received.sample!.rate, 48000);
      expect(received.sample!.pcm, orderedEquals(pcm));

      await b.vault.db.execute(
        "INSERT INTO preferences VALUES('voice.f1','@system')",
      );
      await a.vault.db.execute(
        "UPDATE preferences SET value='0.9' WHERE key='room.option.speechRate'",
      );
      await a.sync();
      await b.sync();
      expect((await FigureVoice.load(b.vault, 'f1')).system, '@system');
      expect(
        (await b.vault.db.get(
          "SELECT value FROM preferences WHERE key='room.option.speechRate'",
        ))['value'],
        '0.9',
      );
      await received.sample!.save(b.vault, 'f1');
      await b.sync();
      await a.sync();
      await a.vault.db.execute("DELETE FROM assets WHERE kind='voice sample'");
      await a.sync();
      await b.sync();
      expect(
        (await FigureVoice.load(b.vault, 'f1', showSample: true)).sample,
        isNull,
      );
      await holdsOnlyWhatExists(b);
    });

    test(
      'an idle sync leaves the vault untouched but a new member updates the pin',
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await a.sync();
        await b.sync();
        await b.vault.db.execute(
          """CREATE TRIGGER reject_idle_write BEFORE UPDATE ON sync_meta
        WHEN old.rev IS new.rev AND old.digest IS new.digest
        BEGIN SELECT RAISE(ABORT,'unnecessary sync write'); END""",
        );
        await b.sync();
        final before = await scalar(b, 'SELECT rev FROM sync_meta');
        final c = await device('c');
        await join(a, c);
        await b.sync();
        expect(await scalar(b, 'SELECT rev FROM sync_meta'), before + 1);
      },
    );

    test(
      'a peer erase settles offline writing and preserves the owner’s pins',
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        final message = await say(a, 'f1', 'At the station.');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        final sources = jsonEncode([message]);
        await b.vault.db.execute(
          "INSERT INTO diaries VALUES('d','f1','old passage',1,?)",
          [sources],
        );
        for (final pinned in [0, 1]) {
          await b.vault.db.execute(
            """INSERT INTO memories(id,figure,kind,body,pinned,sources)
          VALUES(?,'f1','Figure interpretation','old memory',?,?)""",
            ['m$pinned', pinned, sources],
          );
        }
        await a.vault.eraseHistory('f1');
        final later = await say(a, 'f1', 'The next day.');
        await a.vault.db.execute(
          "INSERT INTO diaries VALUES('after','f1','new passage',2,?)",
          [
            jsonEncode([later]),
          ],
        );
        await a.sync();
        await b.sync();
        await a.sync();
        for (final peer in [a, b]) {
          expect(await peer.vault.db.getAll('SELECT body FROM diaries'), [
            {'body': 'new passage'},
          ]);
          final kept = (await peer.vault.memories('f1')).single;
          expect(kept.pinned, isTrue);
          expect(kept.sources, '[]');
        }
      },
    );

    test(
      'erase keeps the selected opening across devices and repeated resets',
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await a.vault.db.writeTransaction(
          (tx) => Vault.insertOpening(tx, 'f1', 'Original'),
        );
        final first = (await a.vault.figure('f1')).head;
        await a.vault.append('f1', null, first, 'assistant', 'Edited');
        await say(a, 'f1', 'Later');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await a.sync();
        await b.sync();
        await say(b, 'f1', 'Offline');
        for (final device in [a, b]) {
          await device.vault.eraseHistory('f1');
          await device.sync();
          await a.sync();
          await b.sync();
          for (final peer in [a, b]) {
            expect(await bodies(peer), ['Edited']);
            final room = await peer.vault.figure('f1');
            expect(
              (await peer.vault.history('f1', room.head)).single.body,
              'Edited',
            );
          }
        }
      },
    );

    test(
      'memory event dates sync independently of learning and clear on edit',
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await a.vault.db.execute(
          "INSERT INTO memories(id,figure,kind,body,pinned,learnedAt,eventDate) VALUES('date','f1','Observed event','Moved',0,123456,'2024-03-09')",
        );
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await a.sync();
        await b.sync();
        final m = (await b.vault.memories('f1')).single;
        expect(m.eventDate, '2024-03-09');
        expect(m.learnedAt, 123456);
        await b.vault.saveMemory(
          'f1',
          original: m,
          kind: m.kind,
          body: m.body,
          trigger: '',
          horizon: m.horizon,
          chapter: '',
          retired: false,
          eventDate: null,
        );
        await b.sync();
        await a.sync();
        final updated = (await a.vault.memories('f1')).single;
        expect(updated.eventDate, isNull);
        expect(updated.learnedAt, 123456);
      },
    );

    test(
      'peer edits and deletes invalidate only committed prompt evidence',
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await figure(a, 'f2');
        await a.vault.db.execute(
          "INSERT INTO diaries(id,figure,body,created) VALUES('d','f1','Before',1)",
        );
        await a.pair();
        final invalidated = <Set<String>>[];
        final b = await device('b', forgetEvidence: invalidated.add);
        await join(a, b);
        expect(invalidated, isEmpty);
        await a.vault.db.execute("UPDATE diaries SET body='After'");
        await a.sync();
        await b.vault.db.execute(
          "CREATE TRIGGER reject_pull BEFORE UPDATE ON sync_meta WHEN new.pulling=0 BEGIN SELECT RAISE(ABORT,'blocked'); END",
        );
        await expectLater(b.sync(), throwsA(isA<SyncFailure>()));
        expect(invalidated, isEmpty);
        await b.vault.db.execute('DROP TRIGGER reject_pull');
        await b.sync();
        expect(invalidated.removeLast(), {'f1'});
        await a.vault.db.execute('DELETE FROM diaries');
        await a.sync();
        await b.sync();
        expect(invalidated, [
          {'f1'},
        ]);
        expect(await scalar(b, 'SELECT count(*) FROM diaries'), 0);
      },
    );

    test('a deleted record leaves nothing in the project', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await figure(a, 'f2');
      await say(a, 'f1', 'one');
      await say(a, 'f1', 'two');
      await say(a, 'f2', 'other room');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await a.sync();
      await b.sync();
      expect(await bodies(b), ['one', 'other room', 'two']);
      final before = (await a.stored('objects'));

      await a.vault.eraseHistory('f1');
      await a.sync();
      await holdsOnlyWhatExists(a);
      expect(await bodies(a), ['other room']);
      // The content of both deleted messages is among what was erased.
      expect(
        before.difference((await a.stored('objects'))).length,
        greaterThan(1),
      );

      await b.sync();
      expect(await bodies(b), ['other room']);
      await holdsOnlyWhatExists(b);

      await a.vault.db.execute("DELETE FROM figures WHERE id='f2'");
      await a.sync();
      await b.sync();
      expect(await figures(b), ['f1']);
      expect(await bodies(b), isEmpty);
      await holdsOnlyWhatExists(a);
      await holdsOnlyWhatExists(b);
    });

    test('a device that was away keeps what it had not sent', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await figure(a, 'f2');
      await say(a, 'f1', 'kept');
      await say(a, 'f2', 'deleted on a');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await a.sync();
      await b.sync();

      // B is away: it writes in one room, edits and deletes in the other.
      await say(b, 'f1', 'written on b');
      await figure(b, 'f3');
      await say(b, 'f3', 'new room on b');
      await takeBack(a, 'f2');
      await say(a, 'f1', 'written on a');
      await a.sync();

      await b.sync();
      await a.sync();
      await b.sync();
      const all = ['kept', 'new room on b', 'written on a', 'written on b'];
      expect(await bodies(a), all);
      expect(await bodies(b), all);
      expect(await figures(a), ['f1', 'f2', 'f3']);
      expect(await markers(a), 0);
      expect(await markers(b), 0);
      expect((await a.stored('objects')), hasLength(await live(a)));
      expect(await live(a), await live(b));
    });

    test('a record deleted on one device and edited on another stays '
        'deleted', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await figure(a, 'f2');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await a.sync();
      await b.sync();
      await b.vault.db.execute(
        "UPDATE figures SET name='Renamed' WHERE id='f2'",
      );
      await say(b, 'f2', 'said to a deleted Figure');
      await a.vault.db.execute("DELETE FROM figures WHERE id='f2'");
      await a.sync();
      await b.sync();
      await a.sync();
      expect(await figures(a), ['f1']);
      expect(await figures(b), ['f1']);
      expect(await bodies(b), isEmpty);
      await b.sync();
      await holdsOnlyWhatExists(a);
      await holdsOnlyWhatExists(b);
    });

    test('a new device downloads what exists, not a history', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await a.pair();
      for (var i = 0; i < 80; i++) {
        await say(a, 'f1', 'line ${i.toString().padLeft(2, '0')}');
        await a.sync();
        expect((await a.stored('frames')).length, lessThanOrEqualTo(33));
      }
      final b = await device('b');
      project.requests.clear();
      await join(a, b);
      if (!_live) {
        expect(project.count('GET', '/frames/'), lessThanOrEqualTo(33));
      }
      expect(await bodies(b), await bodies(a));
      expect(await bodies(b), hasLength(80));
      // Unchanged records are not sealed and uploaded again for a list.
      expect((await a.stored('objects')), hasLength(await live(a)));
    });

    test('a vault paired before this version is cleared by the first sync '
        'after the update', () async {
      VaultSync.publishAsBefore = true;
      final a = await device('a');
      await figure(a, 'f1');
      await figure(a, 'f2');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      for (var i = 0; i < 40; i++) {
        await say(a, 'f1', 'line ${i.toString().padLeft(2, '0')}');
        await a.sync();
      }
      for (var i = 0; i < 30; i++) {
        await takeBack(a, 'f1');
        await a.sync();
      }
      await b.vault.db.execute("DELETE FROM figures WHERE id='f2'");
      await b.sync();
      await a.sync();
      // What RC 1.0.16 left behind: every frame, and a marker per deletion.
      expect((await a.stored('frames')).length, greaterThan(70));
      expect(await markers(a), greaterThan(30));
      expect(
        (await a.stored('objects')).length,
        greaterThan(await live(a) + 30),
      );
      for (final d in [a, b]) {
        await d.vault.db.execute('UPDATE ledger_objects SET gen=NULL');
      }

      VaultSync.publishAsBefore = false;
      await a.sync();
      await holdsOnlyWhatExists(a);
      expect(await bodies(a), hasLength(10));
      await b.sync();
      await holdsOnlyWhatExists(b);
      expect(await bodies(b), await bodies(a));
      expect(await figures(b), ['f1']);

      final c = await device('c');
      await join(a, c);
      expect(await bodies(c), await bodies(a));
      expect(await markers(c), 0);
    });

    test('an invitation from before a deletion asks for a fresh one', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await say(a, 'f1', 'one');
      await a.pair();
      await a.sync();
      final b = await device('b');
      final invite = await a.inviteForDisplay();
      await b.requestAdmission(invite);
      await a.approvePending((await a.pendingAdmission())!);
      await takeBack(a, 'f1');
      await a.sync();
      await expectLater(
        b.pair(invite),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Show a fresh pairing QR'),
          ),
        ),
      );
      expect(await b.pairingCode(), isNull);
      await b.pair(await a.inviteForDisplay());
      expect(await figures(b), ['f1']);
      expect(await bodies(b), isEmpty);
    });

    test('removing a device and later deletions leave the others in '
        'step', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await a.pair();
      final b = await device('b'), c = await device('c');
      await join(a, b);
      await join(a, c);
      await say(a, 'f1', 'one');
      await a.sync();
      await c.sync();
      await a.removeMember(c.deviceId!);
      await say(b, 'f1', 'after the removal');
      await b.sync();
      await a.sync();
      // The removed device is refused and keeps what it had.
      await expectLater(c.sync(), throwsA(isA<SyncFailure>()));
      expect(await bodies(c), ['one']);
      await a.vault.eraseHistory('f1');
      await a.sync();
      await b.sync();
      expect(await bodies(a), isEmpty);
      expect(await bodies(b), isEmpty);
      await holdsOnlyWhatExists(a);
      await say(b, 'f1', 'later');
      await b.sync();
      await a.sync();
      expect(await bodies(a), ['later']);
      final d = await device('d');
      await join(b, d);
      expect(await bodies(d), ['later']);
    });

    test('a record deleted and made again reaches a device that was away for '
        'both', () async {
      final a = await device('a');
      await figure(a, 'f1');
      for (final value in ['one', 'two', 'three']) {
        await prefer(a, value);
      }
      await a.pair();
      await a.sync();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      expect(await preferred(b), 'three');
      await unprefer(a);
      await a.sync();
      await holdsOnlyWhatExists(a);
      await prefer(a, 'again');
      await a.sync();
      await b.sync();
      expect(await preferred(b), 'again');
      await prefer(b, 'from b');
      await b.sync();
      await a.sync();
      expect(await preferred(a), 'from b');
      expect(await markers(a) + await markers(b), 0);
    });

    test('a record deleted on two devices and made again on one exists on '
        'both', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await prefer(a, 'one');
      await a.pair();
      await a.sync();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      await unprefer(b);
      await unprefer(a);
      await a.sync();
      await prefer(a, 'again');
      await a.sync();
      await b.sync();
      await a.sync();
      expect(await preferred(a), 'again');
      expect(await preferred(b), 'again');
      expect(await markers(a) + await markers(b), 0);
    });

    test(
      'a record made again while its deletion is on its way is kept',
      skip: _live ? 'needs a request held in flight' : null,
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await prefer(a, 'one');
        await a.pair();
        await a.sync();
        final b = await device('b');
        await join(a, b);
        await b.sync();
        await unprefer(a);
        var done = false;
        project.during = (request) async {
          if (!done &&
              request.startsWith('PUT ') &&
              request.endsWith('/control/head')) {
            done = true;
            await prefer(a, 'again');
          }
        };
        await a.sync();
        expect(done, isTrue);
        expect(await preferred(a), 'again');
        await a.sync();
        await b.sync();
        expect(await preferred(b), 'again');
        expect(await markers(a) + await markers(b), 0);
      },
    );

    test(
      'a replacement that did not go through leaves this device taking a '
      'deletion made elsewhere',
      skip: _live ? 'needs a request that fails' : null,
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await say(a, 'f1', 'one');
        await say(a, 'f1', 'two');
        await a.pair();
        await a.sync();
        final b = await device('b');
        await join(a, b);
        await b.sync();
        await takeBack(b, 'f1');
        await b.sync();
        project.during = (request) async {
          if (request.startsWith('PUT ') && request.endsWith('/control/head')) {
            throw const SocketException('The connection dropped.');
          }
        };
        await expectLater(a.cleanup(), throwsA(isA<SyncFailure>()));
        project.during = null;
        // Replacing puts this device's edits first, never what was deleted.
        expect(await bodies(a), ['one']);
        await a.sync();
        expect(await bodies(a), ['one']);
        await b.sync();
        expect(await bodies(b), ['one']);
        await holdsOnlyWhatExists(a);
      },
    );

    test('a device that disconnects sends its deletion and erases what it '
        'owes first', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await say(a, 'f1', 'one');
      await say(a, 'f1', 'two');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await a.sync();
      await b.sync();
      expect(await bodies(b), ['one', 'two']);

      await a.vault.eraseHistory('f1');
      await a.leave();
      expect(await a.pairingCode(), isNull);
      // Before any other device has synced, the project already holds one
      // frame and no ciphertext of the erased messages.
      expect(await b.stored('frames'), hasLength(1));
      await b.sync();
      expect(await bodies(b), isEmpty);
      await holdsOnlyWhatExists(b);
    });

    test(
      'a disconnect that cannot reach the project keeps its deletions until '
      'the project has them, however long that takes',
      skip: _live ? 'needs a request that fails' : null,
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await say(a, 'f1', 'one');
        await a.pair();
        await a.sync();
        final before = project.keys('objects').length;
        await a.vault.eraseHistory('f1');
        project.during = (request) async {
          throw const SocketException('The connection dropped.');
        };
        expect(await a.leave(), isFalse);
        expect(await a.leaving(), isTrue);
        await expectLater(a.sync(), throwsA(isA<SyncFailure>()));
        expect(await a.pairingCode(), isNotNull);
        final store = FlutterSecureStoragePlatform.instance;
        final name = (await store.readAll(
          options: const {},
        )).keys.singleWhere((key) => key.endsWith('.leaving'));
        // As a build that gave up after a day wrote it.
        await store.write(
          key: name,
          value:
              '${DateTime.now().subtract(const Duration(days: 30)).millisecondsSinceEpoch}',
          options: const {},
        );
        final restarted = VaultSync(a.vault);
        await expectLater(restarted.sync(), throwsA(isA<SyncFailure>()));
        expect(await restarted.leaving(), isTrue);
        expect(await markers(a), isNonZero);
        project.during = null;
        await restarted.sync();
        expect(await restarted.leaving(), isFalse);
        restarted.close();
        expect(project.keys('objects').length, lessThan(before));
        expect(await a.pairingCode(), isNull);
        expect(await bodies(a), isEmpty);
      },
    );

    test(
      'a retirement confirmed offline is finished by the open vault after the '
      'retired one is deleted here',
      () async {
        const profile = 'restore-0123456789ab';
        Future<Iterable<String>> kept() async =>
            (await FlutterSecureStoragePlatform.instance.readAll(
              options: const {},
            )).keys.where((key) => key.contains(profile));
        final open = await device('a');
        final vault = await Vault.open(profile: profile);
        await vault.markRestored();
        final sync = VaultSync(vault);
        await sync.configure(_database, _live ? _liveKey : 'web-key');
        await figure(sync, 'f1');
        await sync.pair();
        final b = await device('b');
        await join(sync, b);
        await sync.sync();
        await b.sync();
        final logins = project.accounts.length;
        VaultSync.wire = (_, _, _, _) async =>
            throw const SocketException('The connection dropped.');
        await expectLater(sync.retire(), throwsA(isA<SyncFailure>()));
        // Disconnecting as well does not take its place.
        expect(await sync.leave(), isFalse);
        await expectLater(sync.sync(), throwsA(isA<SyncFailure>()));
        expect(await sync.retiring(), isTrue);
        sync.close();
        await vault.deleteLocalRestore();
        expect(await kept(), hasLength(1));
        expect(await open.finishRetirements(), isTrue);
        // Neither a refused key nor refused access says the vault is gone.
        for (final (status, reason) in [
          (400, 'API key not valid. Please pass a valid API key.'),
          (400, 'INVALID_LOGIN_CREDENTIALS'),
          (401, 'Permission denied'),
          (404, 'Not found'),
        ]) {
          VaultSync.wire = (_, _, _, _) async => (
            status: status,
            body: jsonEncode({'error': reason}),
            etag: null,
            date: DateTime.now(),
          );
          expect(await open.finishRetirements(), isTrue, reason: reason);
          expect(await open.retirements(), hasLength(1), reason: reason);
        }
        VaultSync.wire = _live ? null : project.answer;
        await b.sync();

        expect(await open.finishRetirements(), isFalse);
        await expectLater(
          b.sync(),
          throwsA(
            isA<SyncFailure>().having(
              (e) => '$e',
              'message',
              contains('retired on another device'),
            ),
          ),
        );
        if (!_live) {
          expect(project.tree, isEmpty);
          expect(project.accounts, hasLength(logins - 1));
        }
        expect(await kept(), isEmpty);
        expect(await open.pairingCode(), isNull);
      },
    );

    test(
      'a retirement the owner stops from another vault does not resume when '
      'its own vault opens',
      skip: _live ? 'needs a request that fails' : null,
      () async {
        final open = await device('a');
        // The vault list names restored vaults only.
        const profile = 'restore-0123456789ab';
        var vault = await Vault.open(profile: profile);
        await vault.markRestored();
        var sync = VaultSync(vault);
        await sync.configure(_database, 'web-key');
        await figure(sync, 'f1');
        await sync.pair();
        await sync.sync();
        project.during = (request) async {
          throw const SocketException('The connection dropped.');
        };
        await expectLater(sync.retire(), throwsA(isA<SyncFailure>()));
        sync.close();
        await vault.close();
        await open.abandonExit((await open.retirements()).keys.single);
        expect(await open.retirements(), isEmpty);

        project.during = null;
        final hosted = jsonEncode(project.tree);
        expect(await open.finishRetirements(), isFalse);
        vault = await Vault.open(profile: profile, savedRestore: true);
        sync = VaultSync(vault);
        expect(await sync.retiring(), isFalse);
        expect(await sync.pairingCode(), isNull);
        project.requests.clear();
        await sync.sync();
        expect(project.requests, isEmpty);
        expect(jsonEncode(project.tree), hosted);
        expect(await scalar(sync, 'SELECT count(*) FROM figures'), 1);
        sync.close();
        await vault.close();
      },
    );

    test(
      'only the owner ends an exit whose project is gone',
      skip: _live ? 'needs a request that fails' : null,
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await a.pair();
        project.during = (request) async {
          throw const SocketException('The connection dropped.');
        };
        await expectLater(a.retire(), throwsA(isA<SyncFailure>()));
        // Choosing Disconnect next retires the vault once it can.
        expect(await a.leave(), isFalse);
        project.during = null;
        expect(await a.leave(), isTrue);
        expect(project.tree, isEmpty);

        await a.pair();
        project.during = (request) async {
          throw const SocketException('The connection dropped.');
        };
        await expectLater(a.retire(), throwsA(isA<SyncFailure>()));
        await a.abandonExit();
        expect(await a.pairingCode(), isNull);
        expect(await a.retiring(), isFalse);
        expect(await scalar(a, 'SELECT count(*) FROM figures'), 1);
        final kept = await FlutterSecureStoragePlatform.instance.readAll(
          options: const {},
        );
        expect(kept.keys.where((key) => key.contains('retirement')), isEmpty);
      },
    );

    test(
      'a paired vault the owner deletes is gone at once, without asking the '
      'project',
      skip: _live ? 'counts in-memory requests' : null,
      () async {
        const profile = 'restore-0123456789ab';
        final vault = await Vault.open(profile: profile);
        await vault.markRestored();
        final sync = VaultSync(vault);
        await sync.configure(_database, 'web-key');
        await sync.pair();
        sync.close();
        project.requests.clear();
        await vault.deleteLocalRestore();
        expect(project.requests, isEmpty);
        expect(await Vault.profiles(), isNot(contains(profile)));
        expect(
          Directory('${root.path}/support/vaults/$profile').existsSync(),
          isFalse,
        );
        final kept = await FlutterSecureStoragePlatform.instance.readAll(
          options: const {},
        );
        expect(kept.keys.where((key) => key.contains(profile)), isEmpty);
      },
    );

    test(
      'a disconnect confirmed offline erases what it owed once the project '
      'answers, and rejoining does not bring back what was deleted since',
      skip: _live ? 'needs a request that fails' : null,
      () async {
        final a = await device('a');
        await figure(a, 'f1');
        await figure(a, 'f2');
        await say(a, 'f1', 'one');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await a.sync();
        await b.sync();
        await b.vault.eraseHistory('f1');
        project.during = (request) async {
          throw const SocketException('The connection dropped.');
        };
        expect(await b.leave(), isFalse);
        project.during = null;
        final logins = project.accounts.length;
        await b.sync();
        expect(await b.pairingCode(), isNull);
        expect(project.accounts, hasLength(logins - 1));
        await a.sync();
        expect(await bodies(a), isEmpty);
        expect(await scalar(b, 'SELECT count(*) FROM figures'), 2);

        await a.vault.deleteFigure('f2');
        await a.sync();
        await figure(b, 'mine');
        await join(a, b);
        await a.sync();
        await b.sync();
        for (final d in [a, b]) {
          expect(
            await scalar(d, "SELECT count(*) FROM figures WHERE id='f2'"),
            0,
          );
          expect(
            await scalar(d, "SELECT count(*) FROM figures WHERE id='mine'"),
            1,
          );
        }
      },
    );

    testWidgets(
      'the Sync page shows a disconnect that has not reached the project and '
      'finishes it',
      skip: _live ? true : null,
      (tester) async {
        // The vault and the device keys answer on real time. Wait for them
        // without advancing the test's clock.
        Future<void> pumpUntil(
          bool Function() ready,
          String description,
        ) async {
          final elapsed = Stopwatch()..start();
          while (!ready()) {
            if (elapsed.elapsed > const Duration(seconds: 20)) {
              fail('Timed out waiting for $description');
            }
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 10)),
            );
            await tester.pump();
          }
        }

        Future<T> drain<T>(Future<T> operation, String description) async {
          var done = false;
          final result = operation.whenComplete(() => done = true);
          await pumpUntil(() => done, description);
          return result;
        }

        bool shown(String text) => find.text(text).evaluate().isNotEmpty;
        late Vault vault;
        late VaultSync a;
        await tester.runAsync(() async {
          vault = await Vault.open(profile: 'a');
          a = VaultSync(vault);
          await a.configure(_database, 'web-key');
          await figure(a, 'f1');
          await say(a, 'f1', 'one');
          await a.pair();
          await a.sync();
          // A retired vault that is no longer on this device.
          await secure.write(
            key: 'keep.vaults.retirement.restore-0123456789ab',
            value: jsonEncode([_database, 'web-key', 'KI3.gone', 'seed']),
          );
        });
        try {
          project.requests.clear();
          final answered = Completer<void>();
          project.during = (request) => answered.future;
          await tester.pumpWidget(
            MaterialApp(
              theme: keepTheme(KeepPalette.keep),
              home: SyncPage(a, () {}),
            ),
          );
          const disconnect = 'Disconnect this device';
          // The pairing is saved here, whatever the project takes to answer.
          await pumpUntil(() => shown(disconnect), 'the pairing');
          expect(find.byType(LinearProgressIndicator), findsOneWidget);
          expect(find.text('Create synced vault'), findsNothing);
          project.during = null;
          answered.complete();
          await pumpUntil(
            () =>
                shown(disconnect) &&
                find.byType(LinearProgressIndicator).evaluate().isEmpty,
            'the paired page',
          );
          expect(project.count('GET', '/control/head'), 1);
          project.during = (request) async {
            throw const SocketException('The connection dropped.');
          };
          await tester.ensureVisible(find.text('Show pairing QR'));
          await tester.pump();
          await tester.tap(find.text('Show pairing QR'));
          await pumpUntil(
            () => find
                .textContaining('This did not go through.')
                .evaluate()
                .isNotEmpty,
            'the failed invitation',
          );
          expect(
            find.ancestor(
              of: find.textContaining('This did not go through.'),
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.liveRegion == true,
              ),
            ),
            findsOneWidget,
          );
          await tester.pump(const Duration(milliseconds: 400));
          await tester.ensureVisible(find.text(disconnect));
          await tester.pump();
          await tester.tap(find.text(disconnect));
          await pumpUntil(
            () => shown('Disconnect this device?'),
            'the question',
          );
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(find.text('Disconnect'));
          await pumpUntil(
            () => shown('This device is disconnecting'),
            'the unfinished disconnect',
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(shown('Show pairing QR'), isFalse);
          expect(await tester.runAsync(a.pairingCode), isNotNull);
          project.during = null;
          await pumpUntil(
            () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
            'the page to settle',
          );
          await tester.ensureVisible(find.text('Try now'));
          await tester.pump();
          await tester.tap(find.text('Try now'));
          await pumpUntil(
            () => shown('Create synced vault'),
            'the unpaired page',
          );
          expect(await tester.runAsync(a.pairingCode), isNull);
          expect(shown('Another vault is being retired'), isTrue);
          await tester.ensureVisible(find.text('Stop trying'));
          await tester.pump();
          await tester.tap(find.text('Stop trying'));
          await pumpUntil(() => shown('Stop trying?'), 'the question');
          await tester.pump(const Duration(milliseconds: 400));
          await tester.tap(find.widgetWithText(FilledButton, 'Stop trying'));
          await pumpUntil(
            () => !shown('Another vault is being retired'),
            'the abandoned retirement',
          );
          await tester.pump(const Duration(milliseconds: 400));
          expect(await tester.runAsync(a.retirements), isEmpty);

          // A project that was typed and not saved is not the one Create uses.
          final create = find.text('Create synced vault');
          final address = find.widgetWithText(
            TextField,
            'Realtime Database URL',
          );
          project.during = null;
          project.requests.clear();
          await tester.ensureVisible(find.text(_database));
          await tester.pumpAndSettle();
          await tester.tap(find.text(_database));
          await tester.pumpAndSettle();
          await tester.enterText(
            address,
            'https://other-default-rtdb.firebaseio.com',
          );
          await tester.ensureVisible(create);
          await tester.pumpAndSettle();
          await tester.tap(create);
          await pumpUntil(
            () => find
                .textContaining('Choose Save project first.')
                .evaluate()
                .isNotEmpty,
            'the unsaved project',
          );
          expect(project.count('PUT', '/control'), 0);
          await tester.enterText(address, _database);

          // Membership can commit before the first upload loses connectivity.
          project.during = (request) async {
            if (request.startsWith('PUT ') && request.contains('/objects/')) {
              throw const SocketException('Offline during upload.');
            }
          };
          await tester.ensureVisible(create);
          await tester.pumpAndSettle();
          await tester.tap(create);
          await pumpUntil(
            () =>
                a.status.value?.state == SyncState.pending &&
                find.byType(LinearProgressIndicator).evaluate().isEmpty,
            'failed initial upload',
          );
          expect(await tester.runAsync(a.pairingCode), isNotNull);
          expect(create, findsNothing);
          expect(find.text('Save recovery code'), findsOneWidget);
          project.during = null;
          await tester.ensureVisible(find.text('Sync now'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Sync now'));
          await pumpUntil(
            () => shown('Last sync with host succeeded'),
            'successful retry',
          );
          expect(shown('Previous sync failure'), isTrue);
        } finally {
          project.during = null;
          await tester.pumpWidget(const SizedBox());
          await drain(a.settled, 'sync to settle');
          a.close();
          await drain(vault.close(), 'the vault to close');
        }
      },
    );

    test('Replace synced vault makes this device the vault and leaves one '
        'frame', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await say(a, 'f1', 'one');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await say(b, 'f1', 'not yet seen by a');
      await b.sync();
      await a.cleanup();
      await holdsOnlyWhatExists(a);
      await b.sync();
      expect(await bodies(b), ['one']);
      await holdsOnlyWhatExists(b);
    });

    test('the recovery code opens a vault whose history was erased', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await say(a, 'f1', 'one');
      await say(a, 'f1', 'two');
      await a.pair();
      final code = (await a.recoveryToShow())!;
      await a.sync();
      await takeBack(a, 'f1');
      await a.sync();
      await holdsOnlyWhatExists(a);
      final b = await device('b');
      await b.recoverProtected(code);
      await b.sync();
      expect(await bodies(b), ['one']);
    });

    test('a joining profile holding an older copy of a record adopts the '
        'vault copy', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await prefer(a, 'from the vault');
      await a.pair();
      // A restored backup and a choice made before joining: the same records
      // at the same first revision, written by a device that wins every tie.
      final b = await device('b');
      await b.vault.db.writeTransaction(
        (tx) =>
            Figure(id: 'f1', name: 'Stale copy', soul: 'Old soul.').insert(tx),
      );
      await figure(b, 'f2');
      await prefer(b, 'stale');
      await b.vault.db.execute(
        "UPDATE sync_meta SET device='ffffffffffffffffffffffffffffffff'",
      );
      await join(a, b);
      await a.sync();
      await b.sync();
      for (final d in [a, b]) {
        expect(
          (await d.vault.db.get(
            "SELECT name FROM figures WHERE id='f1'",
          ))['name'],
          'Figure f1',
        );
        expect(await preferred(d), 'from the vault');
        expect(await figures(d), ['f1', 'f2']);
      }
    });

    test('a private model connection stays on the device that entered '
        'it', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      const onB = ModelSettings(
        model: 'B model',
        endpoint: 'https://b.invalid/v1/chat/completions',
        pin: 'b-host',
      );
      const onA = ModelSettings(
        model: 'A model',
        endpoint: 'https://a.invalid/v1/chat/completions',
        pin: 'a-host',
      );
      await b.vault.saveModel('f1', onB);
      await b.sync();
      await a.sync();
      await a.vault.saveModel('f1', onA);
      // What leaves the device names neither the endpoint nor its credential.
      expect(
        await a.sealedFields('routes', 'f1'),
        allOf(
          containsPair('endpoint', ''),
          containsPair('pin', ''),
          containsPair('model', 'Custom model'),
        ),
      );
      await a.sync();
      await b.sync();
      expect(
        (await b.vault.modelFor(ModelRole.actor, 'f1')).fields,
        onB.fields,
      );
      expect(
        (await a.vault.modelFor(ModelRole.actor, 'f1')).fields,
        onA.fields,
      );
    });

    test('a deletion made before pulling a peer’s edit still wins', () async {
      final a = await device('a');
      await figure(a, 'f1');
      await figure(a, 'f2');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await a.sync();
      await b.sync();
      await b.vault.db.execute(
        "UPDATE figures SET name='Renamed' WHERE id='f2'",
      );
      await b.sync();
      // a deletes before it has seen the rename, which then arrives first.
      await a.vault.db.execute("DELETE FROM figures WHERE id='f2'");
      await a.sync();
      await b.sync();
      await a.sync();
      expect(await figures(a), ['f1']);
      expect(await figures(b), ['f1']);
      await b.sync();
      await holdsOnlyWhatExists(a);
      await holdsOnlyWhatExists(b);
    });

    // A paired device as RC 2.1.2 left it, with settings of its own that
    // stayed on it, and then opened in this version.
    Future<VaultSync> upgraded(VaultSync d, Map<String, String> own) async {
      final db = d.vault.db;
      for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
        final name = 'sync_preferences_$event';
        final sql =
            (await db.get('SELECT sql FROM sqlite_schema WHERE name=?', [
                  name,
                ]))['sql']
                as String;
        await db.execute('DROP TRIGGER $name');
        await db.execute(
          sql
              .replaceAll("GLOB 'room.option.*'", "IN ('$palette')")
              .replaceAll("GLOB 'voice.*'", "IN ('$palette')"),
        );
      }
      for (final MapEntry(:key, :value) in own.entries) {
        await db.execute('INSERT INTO preferences VALUES(?,?)', [key, value]);
      }
      final sync = VaultSync(d.vault);
      addTearDown(sync.close);
      return sync;
    }

    Future<(VaultSync, VaultSync)> pairOf(List<String> figures) async {
      final a = await device('a');
      for (final id in figures) {
        await figure(a, id);
      }
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      return (a, b);
    }

    Future<Object?> setting(VaultSync d, String key) async =>
        (await d.vault.db.getOptional(
          'SELECT value FROM preferences WHERE key=?',
          [key],
        ))?['value'];

    test('pairing for the first time shares the older settings too', () async {
      final a = await device('a');
      await figure(a, 'nell');
      await figure(a, 'osric');
      await a.vault.db.execute(
        "INSERT INTO room_state(figure,opened,directing) VALUES('osric',1,1)",
      );
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      expect((await b.vault.figure('osric')).directing, isTrue);
      await b.vault.toggleDirecting('nell');
      await b.sync();
      await a.sync();
      expect((await a.vault.figure('osric')).directing, isTrue);
      expect((await a.vault.figure('nell')).directing, isTrue);
    });
    test('a change before the first exchange still asks', () async {
      final (a, b) = await pairOf(['nell', 'osric', 'wren']);
      const pins = 'room.option.pinnedFigures';
      final first = await upgraded(a, {pins: '["osric"]'});
      final second = await upgraded(b, {pins: '["nell"]'});
      await first.sync();
      VaultSync.wire = (_, _, _, _) async =>
          throw const SocketException('Offline.');
      await expectLater(second.sync(), throwsA(anything));
      await second.vault.db.execute(
        'UPDATE preferences SET value=? WHERE key=?',
        ['["nell","wren"]', pins],
      );
      VaultSync.wire = _live ? null : project.answer;
      await second.sync();
      await first.sync();
      expect(await setting(first, pins), '["osric"]');
      expect(await unsettledSettings(second.vault).first, [pins]);
      await settleSettings(second.vault, mine: true);
      await second.sync();
      await first.sync();
      expect(await setting(first, pins), '["nell","wren"]');
    });
    test(
      'a setting changed while it is being sent is sent again',
      skip: _live ? 'needs a request held in flight' : null,
      () async {
        final (a, b) = await pairOf(['nell']);
        const background = 'room.option.background';
        final first = await upgraded(a, {background: 'solid'});
        var changed = false;
        project.during = (request) async {
          if (changed || !request.startsWith('PUT ')) return;
          changed = true;
          await first.vault.db.execute(
            'UPDATE preferences SET value=? WHERE key=?',
            ['midnight', background],
          );
        };
        await first.sync();
        project.during = null;
        expect(changed, isTrue);
        await first.sync();
        await b.sync();
        expect(await setting(b, background), 'midnight');
      },
    );
    test('choosing a setting again answers the question about it', () async {
      final vault = (await device('a')).vault;
      await vault.db.writeTransaction(
        (tx) => Figure(id: 'nell', name: 'Nell', soul: 'Soul.').insert(tx),
      );
      for (final key in ['room.option.directing', 'voice.nell']) {
        await vault.db.execute('INSERT INTO preferences VALUES(?,?)', [
          'sync.mine.$key',
          key.startsWith('voice') ? '@system' : '[]',
        ]);
      }
      await vault.toggleDirecting('nell');
      expect(await unsettledSettings(vault).first, ['voice.nell']);
      await VoiceSample(24000, Uint8List(4800)).save(vault, 'nell');
      expect(await unsettledSettings(vault).first, isEmpty);
    });
    test('a deleted Figure leaves the waiting settings too', () async {
      final vault = (await device('a')).vault;
      await vault.db.writeTransaction((tx) async {
        for (final id in ['nell', 'osric']) {
          await Figure(id: id, name: id, soul: 'Soul.').insert(tx);
        }
      });
      await vault.db.execute(
        "INSERT INTO preferences VALUES('sync.mine.voice.nell','@system'),"
        "('sync.mine.room.option.directing','[\"nell\"]'),"
        "('sync.mine.room.option.pinnedFigures','[\"nell\",\"osric\"]')",
      );
      await vault.db.execute("DELETE FROM figures WHERE id='nell'");
      await vault.db.writeTransaction(Vault.forgetDeleted);
      expect(
        await vault.db.getAll(
          "SELECT key FROM preferences WHERE key||value LIKE '%nell%'",
        ),
        isEmpty,
      );
      // Only what still differs is asked.
      expect(await unsettledSettings(vault).first, [
        'room.option.pinnedFigures',
      ]);
    });
    for (final sampleFirst in [true, false]) {
      test('a saved voice sample against another voice asks, with the sample '
          '${sampleFirst ? 'first' : 'second'}', () async {
        final (a, b) = await pairOf(['nell']);
        await VoiceSample(24000, Uint8List(4800)).save(a.vault, 'nell');
        await a.sync();
        await b.sync();
        final sampled = await upgraded(a, {});
        final spoken = await upgraded(b, {'voice.nell': '@system'});
        for (final d
            in sampleFirst ? [sampled, spoken, sampled] : [spoken, sampled]) {
          await d.sync();
        }
        expect(await unsettledSettings(sampled.vault).first, ['voice.nell']);
        await settleSettings(sampled.vault, mine: true);
        await sampled.sync();
        await spoken.sync();
        for (final d in [sampled, spoken]) {
          final voice = await FigureVoice.load(d.vault, 'nell');
          expect(voice.system, isNull);
          expect(voice.sample, isNotNull);
        }
      });
    }
    test('how the portrait stands stays on each device', () async {
      final (a, b) = await pairOf(['nell']);
      final own = Platform.operatingSystem;
      const shared = [
        'room.option.portraitShare',
        'room.option.portraitPlacement',
        'room.option.fitPortrait',
      ];
      Future<void> save(VaultSync d, String key, String value) =>
          d.vault.db.execute('INSERT OR REPLACE INTO preferences VALUES(?,?)', [
            key,
            value,
          ]);
      // RC 2.1.4 on both: b had its own size, then a's three choices came.
      await save(b, 'room.portrait.$own', '0.22');
      for (final (n, value) in ['0.5', 'Side', 'on'].indexed) {
        await save(a, shared[n], value);
        await save(b, shared[n], value);
      }
      await b.vault.db.execute(
        "UPDATE sync_rows SET dirty=0,writer='other' WHERE id IN (?,?,?)",
        shared,
      );
      await b.vault.db.writeTransaction(Vault.keepPortraitLayout);
      expect(await setting(b, 'room.portrait.$own'), '0.22');
      expect(await setting(b, 'room.portraitPlacement.$own'), 'Side');
      expect(await setting(b, 'room.fitPortrait.$own'), 'on');
      // a still runs RC 2.1.4, and goes on sending its three.
      await save(a, shared.first, '0.4');
      await a.sync();
      await b.sync();
      expect(await setting(b, 'room.portrait.$own'), '0.22');
      for (final key in shared) {
        expect(await setting(b, key), isNull, reason: key);
      }
      // Nothing from b takes a's away before a is upgraded.
      await save(b, 'room.option.palette', 'fuji');
      await b.sync();
      await a.sync();
      expect(await setting(a, shared.first), '0.4');
      await a.vault.db.writeTransaction(Vault.keepPortraitLayout);
      expect(await setting(a, 'room.portrait.$own'), '0.4');
      expect(await unsettledSettings(b.vault).first, isEmpty);
    });

    test('a portrait size that waited for the choice is this device’s', () async {
      final (a, _) = await pairOf(['nell']);
      final own = Platform.operatingSystem;
      await a.vault.db.execute(
        "INSERT INTO preferences VALUES('room.option.portraitShare','0.5'),('sync.mine.room.option.portraitShare','0.3')",
      );
      await a.vault.db.writeTransaction(Vault.keepPortraitLayout);
      expect(await setting(a, 'room.portrait.$own'), '0.3');
      expect(await unsettledSettings(a.vault).first, isEmpty);
    });

    test('every setting reaches the other device', () async {
      final a = await device('a');
      await figure(a, 'nell');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      const settings = {
        'room.option.palette': 'fuji',
        'room.option.background': 'solid',
        'room.option.pinnedFigures': '["nell"]',
        'room.option.refinement': 'full',
        'room.option.prepareWandering': 'on',
        'room.option.checkUpdates': 'on',
        'voice.nell': '@system',
        'recommend.Soul.lab': 'one',
      };
      for (final MapEntry(:key, :value) in settings.entries) {
        await a.vault.db.execute('INSERT INTO preferences VALUES(?,?)', [
          key,
          value,
        ]);
      }
      await a.vault.toggleDirecting('nell');
      await a.sync();
      await b.sync();
      final there = {
        for (final row in await b.vault.db.getAll('SELECT * FROM preferences'))
          row['key']: row['value'],
      };
      for (final MapEntry(:key, :value) in settings.entries) {
        expect(there[key], value, reason: key);
      }
      expect((await b.vault.figure('nell')).directing, isTrue);
      await b.vault.toggleDirecting('nell');
      await b.sync();
      await a.sync();
      expect((await a.vault.figure('nell')).directing, isFalse);
      // Nothing was in the way, so nothing is asked.
      expect(await unsettledSettings(b.vault).first, isEmpty);
    });

    for (final mine in [true, false]) {
      test('an upgrade with two different settings asks, and '
          '${mine ? 'this device' : 'the other device'} can win', () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await b.sync();
        Future<VaultSync> upgrade(
          VaultSync d,
          String background,
          String pins,
        ) => upgraded(d, {
          'room.option.background': background,
          'room.option.pinnedFigures': pins,
        });

        final first = await upgrade(a, 'solid', '["nell"]');
        final second = await upgrade(b, 'midnight', '[]');
        // Only the second had chosen a voice. That is no conflict.
        await b.vault.db.execute(
          "INSERT INTO preferences VALUES('voice.nell','@system')",
        );
        await first.sync();
        await second.sync();
        expect(await unsettledSettings(first.vault).first, isEmpty);
        expect(await unsettledSettings(second.vault).first, [
          'room.option.background',
          'room.option.pinnedFigures',
        ]);
        await settleSettings(second.vault, mine: mine);
        expect(await unsettledSettings(second.vault).first, isEmpty);
        await second.sync();
        await first.sync();
        for (final d in [first, second]) {
          final now = {
            for (final row in await d.vault.db.getAll(
              'SELECT * FROM preferences',
            ))
              row['key']: row['value'],
          };
          expect(now['room.option.background'], mine ? 'midnight' : 'solid');
          expect(now['room.option.pinnedFigures'], mine ? '[]' : '["nell"]');
          expect(now['voice.nell'], '@system');
        }
      });
    }

    test('a device-local preference from a peer is refused here', () async {
      final a = await device('a');
      await figure(a, 'nell');
      await a.pair();
      final b = await device('b');
      await join(a, b);
      await b.sync();
      // The birth date belongs to each device. a's sending trigger leaves
      // it out; a peer with a broader allowlist, or a modified one, could
      // still publish it, so the receiver checks the name as well.
      await b.vault.db.execute(
        "INSERT INTO preferences VALUES('profile.birthdate','1990-01-01')",
      );
      await a.vault.db.execute(
        "INSERT INTO preferences VALUES('profile.birthdate','1988-01-02')",
      );
      expect(
        await scalar(
          a,
          "SELECT count(*) FROM sync_rows WHERE id='profile.birthdate'",
        ),
        0,
      );
      await a.vault.db.execute(
        "INSERT INTO sync_rows VALUES('preferences','profile.birthdate','profile.birthdate',1,(SELECT device FROM sync_meta),0,1)",
      );
      // The publisher also reads the ledger it just wrote.
      final localOnly = throwsA(
        isA<SyncFailure>().having(
          (e) => e.detail,
          'detail',
          startsWith('Device-local preference'),
        ),
      );
      await expectLater(a.sync(), localOnly);
      await expectLater(b.sync(), localOnly);
      expect(
        (await b.vault.db.get(
          "SELECT value FROM preferences WHERE key='profile.birthdate'",
        ))['value'],
        '1990-01-01',
      );
    });

    // These answer in the project's place, hold a request or drop one.
    final offline = _live ? 'needs the in-memory project' : null;

    /// Refuses the database as its rules do, except where [open] says.
    void refuse({bool Function(Uri url)? open}) {
      VaultSync.wire = (method, url, body, match) async =>
          url.origin != _database || (open?.call(url) ?? false)
          ? await project.answer(method, url, body, match)
          : (
              status: 401,
              body: '{"error":"Permission denied"}',
              etag: null,
              date: DateTime.now(),
            );
    }

    /// Commits the next PUT to [path] and loses its answer.
    void loseAnswer(String path) {
      VaultSync.wire = (method, url, body, match) async {
        final response = await project.answer(method, url, body, match);
        if (method == 'PUT' && url.path.endsWith(path)) {
          VaultSync.wire = project.answer;
          throw const SocketException('Lost the response after commit.');
        }
        return response;
      };
    }

    Matcher says(String text) => throwsA(
      isA<StateError>().having((e) => e.message, 'message', contains(text)),
    );
    Matcher reports(String text) => throwsA(
      isA<SyncFailure>().having((e) => e.detail, 'detail', contains(text)),
    );

    Future<void> photos(VaultSync d, int count) async {
      for (var i = 0; i < count; i++) {
        await d.vault.db.execute(
          "INSERT INTO assets VALUES(?,'nell','photo',?,?)",
          ['p$i', 'Photo $i', Uint8List(300 * 1024)..fillRange(0, 99, i + 1)],
        );
      }
    }

    Future<List<Uint8List>> album(VaultSync d) async => [
      for (final row in await d.vault.db.getAll(
        'SELECT body FROM assets ORDER BY id',
      ))
        row['body'] as Uint8List,
    ];

    test('a cut-off recovery code is not quoted back', () async {
      final a = await device('a');
      await a.pair();
      final code = (await a.recoveryToShow())!;
      final b = await device('b');
      await expectLater(
        b.recoverProtected(code.substring(0, code.length - 3)),
        throwsA(
          isA<FormatException>()
              .having((e) => e.source, 'source', isNull)
              .having((e) => e.message, 'message', contains('incomplete')),
        ),
      );
    });

    test(
      'a profile with an unfinished recovery says so',
      skip: offline,
      () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        final code = (await a.recoveryToShow())!;
        final b = await device('b');
        project.during = (request) async {
          if (request.startsWith('PUT ') && request.endsWith('/control')) {
            throw const SocketException('The connection dropped.');
          }
        };
        await expectLater(
          b.recoverProtected(code),
          throwsA(isA<SocketException>()),
        );
        project.during = null;
        await expectLater(b.pair(), says('unfinished recovery'));
      },
    );

    test(
      'a used or nearly expired invitation is replaced',
      skip: offline,
      () async {
        final a = await device('a');
        await a.pair();
        final b = await device('b');
        final first = await a.inviteForDisplay();
        expect(await a.inviteForDisplay(), first);
        await b.requestAdmission(first);
        final second = await a.inviteForDisplay();
        expect(second, isNot(first));
        expect(project.keys('invites'), hasLength(1));
        final open = (project.vault['invites'] as Map).values.single as Map;
        open['expires'] = DateTime.now().millisecondsSinceEpoch + 60000;
        expect(await a.inviteForDisplay(), isNot(second));
        expect(project.keys('invites'), hasLength(1));
      },
    );

    test('disconnecting withdraws an open invitation', skip: offline, () async {
      final a = await device('a');
      await a.pair();
      await a.inviteForDisplay();
      expect(project.keys('invites'), hasLength(1));
      await a.leave();
      expect(project.keys('invites'), isEmpty);
    });

    test(
      'a replaced recovery code and one of another project are told '
      'apart',
      skip: offline,
      () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        final old = (await a.recoveryToShow())!;
        await a.replaceRecovery();
        final next = (await a.recoveryToShow())!;
        expect(next, isNot(old));
        final b = await device('b');
        await expectLater(
          b.recoverProtected(old),
          says('no longer opens a vault in this project'),
        );
        expect(await b.pairingCode(), isNull);
        final c = await device('c');
        await c.recoverProtected(next);
        expect(await figures(c), ['nell']);
        project.accounts.clear();
        await expectLater(
          b.recoverProtected(old),
          says('does not know this recovery code'),
        );
      },
    );

    test(
      'a recovery code the vault accepted is kept when its answer is '
      'lost',
      skip: offline,
      () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        await a.acknowledgeRecovery();
        loseAnswer('/control.json');
        await expectLater(a.replaceRecovery(), throwsA(isA<SocketException>()));
        project.during = (request) async {
          if (request.startsWith('PUT ') && request.endsWith('/control')) {
            throw const SocketException('The connection dropped.');
          }
        };
        await expectLater(a.replaceRecovery(), throwsA(isA<SocketException>()));
        project.during = null;
        final code = (await a.recoveryToShow())!;
        final b = await device('b');
        await b.recoverProtected(code);
        expect(await figures(b), ['nell']);
      },
    );

    test(
      'rules that refuse everything end neither exit, and a removal ends a '
      'disconnect only',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        final c = await device('c');
        await join(a, c);
        await b.sync();
        refuse();
        expect(await b.leave(), isFalse);
        expect(await b.pairingCode(), isNotNull);
        await expectLater(c.retire(), throwsA(isA<SyncFailure>()));
        expect(await c.retiring(), isTrue);
        VaultSync.wire = project.answer;
        await a.sync();
        await a.removeMember(c.deviceId!);
        await a.removeMember(b.deviceId!);
        await expectLater(c.sync(), reports('Retire it on another'));
        expect(await c.retiring(), isTrue);
        // The in-memory project has no rules, so it is told to refuse the head.
        refuse(open: (url) => url.path.contains('/grants/'));
        expect(await b.leave(), isTrue);
        expect(await b.pairingCode(), isNull);
        VaultSync.wire = project.answer;
        await a.retire();
        await c.sync();
        expect(await c.pairingCode(), isNull);
        expect(await c.retiring(), isFalse);
      },
    );

    test(
      'a retired vault and a removed device are named',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        await say(a, 'nell', 'one');
        await a.sync();
        await b.sync();
        refuse();
        await expectLater(b.sync(), reports('no longer accepts this device'));
        VaultSync.wire = project.answer;
        await a.retire();
        expect(await a.pairingCode(), isNull);
        expect(await bodies(a), ['one']);
        // The project keeps nothing of the vault, nor the login of the device
        // that retired it. The other device and the recovery code have theirs.
        expect(project.tree, isEmpty);
        expect(project.accounts, hasLength(2));
        await expectLater(b.sync(), reports('retired on another device'));
        expect(await bodies(b), ['one']);
        expect(await b.leave(), isTrue);
        expect(project.accounts, hasLength(1));
        // A mark that Keep before K1.0 left is deleted by whoever meets it.
        await a.pair();
        await a.sync();
        project.tree['islands3'] = {
          for (final address in (project.tree['islands3'] as Map).keys)
            address: {'retired': true, 'finalHead': 'x', 'finalRev': 1},
        };
        await expectLater(a.sync(), reports('retired on another device'));
        expect(project.tree, isEmpty);
      },
    );

    test(
      'a history taken back or rewritten by the server is refused',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        await a.sync();
        await b.sync();
        final before = jsonEncode(project.tree);
        void goBack() => project.tree
          ..clear()
          ..addAll((jsonDecode(before) as Map).cast<String, dynamic>());
        await say(a, 'nell', 'one');
        await a.sync();
        goBack();
        await expectLater(a.sync(), reports('older history'));
        expect(await bodies(a), ['one']);
        // b never saw what a published, so it builds on the older history.
        await say(b, 'nell', 'two');
        await b.sync();
        await expectLater(a.sync(), reports('forks'));
        expect(await bodies(a), ['one']);
      },
    );

    test(
      'a sync Android withdraws keeps its edits for the next one',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        await say(a, 'nell', 'one');
        project.during = (request) async {
          if (!request.startsWith('PUT ')) return;
          project.during = null;
          a.interruptSync();
        };
        await expectLater(a.sync(), throwsA(isA<SyncFailure>()));
        expect(project.during, isNull);
        expect(a.status.value!.state, SyncState.pending);
        await b.sync();
        expect(await bodies(b), isEmpty);
        await a.sync();
        expect(a.status.value!.state, SyncState.synced);
        await b.sync();
        expect(await bodies(b), ['one']);
      },
    );

    test(
      'a device does not download what it just sent',
      skip: offline,
      () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        project.requests.clear();
        await say(a, 'nell', 'one');
        await prefer(a, 'fuji');
        await photos(a, 1);
        await a.sync();
        expect(project.count('PUT', '/frames/'), 1);
        expect(project.count('GET', '/frames/'), 0);
        expect(project.count('GET', '/objects/'), 0);
        expect(project.echoed, isEmpty);
        expect(
          await scalar(a, 'SELECT count(*) FROM sync_rows WHERE dirty=1'),
          0,
        );
      },
    );

    test(
      'a record whose acknowledgement was lost stays deleted when another '
      'device deletes it',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        await b.vault.db.execute(
          "INSERT INTO memories(id,figure,kind,body,pinned) VALUES('m','nell','Figure interpretation','Left the key.',0)",
        );
        loseAnswer('/control/head.json');
        await expectLater(b.sync(), throwsA(isA<SyncFailure>()));
        await a.sync();
        expect(await scalar(a, 'SELECT count(*) FROM memories'), 1);
        await a.vault.db.execute('DELETE FROM memories');
        await a.sync();
        await b.sync();
        await a.sync();
        for (final d in [a, b]) {
          expect(await scalar(d, 'SELECT count(*) FROM memories'), 0);
        }
        await holdsOnlyWhatExists(a);
        await holdsOnlyWhatExists(b);
      },
    );

    for (final failing in [3, 8]) {
      test(
        'an upload that stops at object $failing continues from there',
        skip: offline,
        () async {
          final (a, b) = await pairOf(['nell']);
          await photos(a, 3);
          for (var i = 0; i < 6; i++) {
            await say(a, 'nell', 'line $i');
          }
          final before = project.keys('objects');
          var uploads = 0;
          project.during = (request) async {
            if (request.startsWith('PUT ') &&
                request.contains('/objects/') &&
                ++uploads == failing) {
              throw const SocketException('The connection dropped.');
            }
          };
          await expectLater(a.sync(), throwsA(isA<SyncFailure>()));
          project.during = null;
          final arrived = project.keys('objects').difference(before);
          expect(arrived, hasLength(greaterThanOrEqualTo(failing - 1)));
          await a.sync();
          expect(project.keys('objects'), containsAll(arrived));
          expect(project.keys('objects'), hasLength(await live(a)));
          expect(
            await scalar(
              a,
              'SELECT count(*) FROM ledger_objects WHERE name IS NULL OR record IS NOT NULL',
            ),
            0,
          );
          await b.sync();
          expect(await bodies(b), await bodies(a));
          expect(await album(b), await album(a));
        },
      );
    }

    test(
      'a join that stops continues with the photos it has',
      skip: offline,
      () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        await photos(a, 3);
        await a.sync();
        final b = await device('b');
        final invite = await a.inviteForDisplay();
        await b.requestAdmission(invite);
        await a.approvePending((await a.pendingAdmission())!);
        final total = project.keys('objects').length;
        var downloads = 0;
        project.during = (request) async {
          if (request.startsWith('GET ') &&
              request.contains('/objects/') &&
              ++downloads == total) {
            throw const SocketException('The connection dropped.');
          }
        };
        await expectLater(b.pair(invite), throwsA(isA<SocketException>()));
        final shelved = await scalar(b, 'SELECT count(*) FROM ledger_incoming');
        expect(shelved, greaterThan(0));
        expect(await album(b), isEmpty);
        project.during = null;
        project.requests.clear();
        await b.pair(invite);
        // The two more are the places where providers for a device wait.
        expect(project.count('GET', '/objects/'), total - shelved + 2);
        expect(await album(b), await album(a));
        expect(await scalar(b, 'SELECT count(*) FROM ledger_incoming'), 0);
      },
    );

    test(
      'an edit made during a replacement does not replace the vault '
      'again',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        project.requests.clear();
        var edited = false;
        project.during = (request) async {
          if (!edited &&
              request.startsWith('PUT ') &&
              request.endsWith('/control/head')) {
            edited = true;
            await prefer(a, 'midnight');
          }
        };
        await a.cleanup();
        project.during = null;
        expect(edited, isTrue);
        expect(project.count('PUT', '/control/head'), 1);
        await a.sync();
        await b.sync();
        expect(await preferred(b), 'midnight');
      },
    );

    test('a device takes its own unfinished reflection again', () async {
      final (a, b) = await pairOf(['nell']);
      final first = await a.writingLease('nell');
      expect(first, isNotNull);
      final second = await a.writingLease('nell');
      expect(second, isNotNull);
      expect(second, isNot(first));
      expect(await b.writingLease('nell'), isNull);
      expect(await a.writingLease('nell', release: first), isNull);
      // Only its owner can give a lease back.
      expect(await b.writingLease('nell', release: second), isNull);
      expect(await b.writingLease('nell'), isNull);
      expect(await a.writingLease('nell', release: second), second);
      // The end of the work deletes the note. Nothing is marked as released.
      expect(await a.stored('leases'), isEmpty);
      final third = await b.writingLease('nell');
      expect(third, isNotNull);
      expect(await b.writingLease('nell', release: third), third);
      expect(await a.stored('leases'), isEmpty);
      // A device that syncs with no other has nobody to ask.
      final alone = await device('c');
      await figure(alone, 'nell');
      expect(await alone.writingLease('nell'), 'local');
    });

    test(
      'what a device that stopped left in the project does not outlive its '
      'time',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        // The writer stops without finishing. Its time is not over yet.
        expect(await a.writingLease('nell'), isNotNull);
        // What no member signed, and an invitation past its time.
        final now = DateTime.now().millisecondsSinceEpoch;
        project.vault['leases']['stray'] = {'by': 'nobody', 'rev': 1};
        project.vault['invites'] = {
          'old': {'expires': now - 1000},
          'open': {'expires': now + 600000},
        };
        final restarted = VaultSync(b.vault);
        addTearDown(restarted.close);
        await restarted.sync();
        expect(project.keys('leases'), hasLength(1));
        expect(project.keys('leases'), isNot(contains('stray')));
        expect(project.keys('invites'), {'open'});
      },
    );

    test(
      'rules that refuse to delete a note are reported and do not stop '
      'sync',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        final lease = await a.writingLease('nell');
        project.during = (request) async {
          if (request.startsWith('DELETE ') && request.contains('/leases/')) {
            throw SyncRefused('DELETE', 401, 'Permission denied');
          }
        };
        expect(a.oldRules.value, isFalse);
        expect(await a.writingLease('nell', release: lease), lease);
        expect(a.oldRules.value, isTrue);
        await prefer(a, 'midnight');
        await a.sync();
        await b.sync();
        expect(await preferred(b), 'midnight');
        project.during = null;
        final restarted = VaultSync(a.vault);
        addTearDown(restarted.close);
        final next = await restarted.writingLease('nell');
        expect(await restarted.writingLease('nell', release: next), next);
        expect(restarted.oldRules.value, isFalse);
        expect(project.vault, isNot(contains('leases')));
      },
    );

    test(
      'host limits, pins and manual blocks reach the other device and '
      'leave it again',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        const blocked = (account: 'lab', model: 'maker/one', host: 'first');
        final own = (account: 'lab', model: 'maker/one', host: 'second');
        await pinHost(a.vault.db, 'lab', 'maker/one', 'third/int8');
        await blockHost(a.vault.db, blocked);
        await configureLimits(a.vault.db, (
          strikes: 3,
          wait: 7,
          pace: 41,
          hours: 168,
          throughput: 900,
        ));
        // An automatic block describes one device's own connection.
        await b.vault.db.execute(
          'INSERT INTO host_blocks VALUES(?,?,?,?,1,NULL,?)',
          [own.account, own.model, own.host, 'measured', 'cooldown'],
        );
        await a.sync();
        await b.sync();
        var there = await HostRules.read(b.vault.db);
        expect(there.pins, {('lab', 'maker/one'): 'third/int8'});
        expect(there.blocks.keys, unorderedEquals([blocked, own]));
        expect(there.blocks[blocked]!.automatic, isFalse);
        expect((await limits(b.vault.db)).pace, 41);
        expect((await limits(b.vault.db)).hours, 168);
        await a.sync();
        expect((await HostRules.read(a.vault.db)).blocks.keys, [blocked]);

        await unblockHost(b.vault.db, blocked);
        await pinHost(b.vault.db, 'lab', 'maker/one', null);
        await b.sync();
        await a.sync();
        expect((await HostRules.read(a.vault.db)).pins, isEmpty);
        expect((await HostRules.read(a.vault.db)).blocks, isEmpty);

        // Made again after the deletion, and then the provider is removed.
        await pinHost(a.vault.db, 'lab', 'maker/one', 'first');
        await a.sync();
        await b.sync();
        expect((await HostRules.read(b.vault.db)).pins, hasLength(1));
        await forgetAccount(b.vault.db, 'lab');
        await b.sync();
        await a.sync();
        for (final d in [a, b]) {
          there = await HostRules.read(d.vault.db);
          expect(there.pins, isEmpty);
          expect(there.blocks, isEmpty);
          expect(
            await d.vault.db.getAll(
              "SELECT key FROM preferences WHERE key GLOB 'host.*'",
            ),
            hasLength(1),
            reason: 'the speed limits stay',
          );
        }
      },
    );

    test(
      'host choices of an older Keep become shared settings, and '
      'different limits wait for the owner',
      skip: offline,
      () async {
        final (a, b) = await pairOf(['nell']);
        // The tables as RC 2.1.6 left them.
        for (final (d, pace) in [(a, 41), (b, 52)]) {
          await d.vault.db.executeMultiple('''
            CREATE TABLE host_limits(id INTEGER PRIMARY KEY, strikes INTEGER,
              wait_s INTEGER, pace INTEGER, hours INTEGER, throughput INTEGER);
            INSERT INTO host_limits VALUES(1,5,10,$pace,24,1500);
            CREATE TABLE host_choices(account TEXT, model TEXT, pin TEXT,
              PRIMARY KEY(account,model));''');
          await d.vault.db.execute(
            "INSERT INTO host_choices VALUES('lab','one-$pace','first')",
          );
          await d.vault.db.execute(
            "INSERT INTO host_blocks VALUES('','','host-$pace','Blocked manually',0,NULL,'ban')",
          );
          for (final event in ['INSERT', 'UPDATE']) {
            final name = 'sync_preferences_$event';
            final trigger =
                (await d.vault.db.get(
                      'SELECT sql FROM sqlite_schema WHERE name=?',
                      [name],
                    ))['sql']
                    as String;
            final older = trigger.replaceAll(" OR NEW.key GLOB 'host.*'", '');
            expect(older, isNot(trigger));
            await d.vault.db.execute('DROP TRIGGER $name');
            await d.vault.db.execute(older);
          }
          await d.vault.db.writeTransaction(hostChoices);
        }
        final first = VaultSync(a.vault), second = VaultSync(b.vault);
        addTearDown(first.close);
        addTearDown(second.close);
        await first.sync();
        await second.sync();
        await first.sync();
        for (final d in [a, b]) {
          final rules = await HostRules.read(d.vault.db);
          expect(
            rules.pins.keys,
            unorderedEquals([('lab', 'one-41'), ('lab', 'one-52')]),
          );
          expect(
            rules.blocks.keys.map((k) => k.host),
            unorderedEquals(['host-41', 'host-52']),
          );
        }
        expect((await limits(b.vault.db)).pace, 41);
        expect(
          await b.vault.db.getAll(
            "SELECT key FROM preferences WHERE key GLOB '${Vault.waiting}*'",
          ),
          [
            {'key': '${Vault.waiting}host.limits'},
          ],
        );
        await settleSettings(b.vault, mine: true);
        await second.sync();
        await first.sync();
        expect((await limits(a.vault.db)).pace, 52);
      },
    );

    test(
      'a lost connection or a server failure waits, and the last success '
      'keeps its time',
      skip: offline,
      () async {
        final a = await device('a');
        await a.pair();
        await a.sync();
        final at = a.status.value!.syncedAt;
        expect(at, isNotNull);
        project.during = (_) async => throw const HttpException(
          'Connection closed before full header was received',
        );
        await expectLater(a.sync(), throwsA(isA<SyncFailure>()));
        expect(a.status.value!.state, SyncState.pending);
        expect(a.status.value!.syncedAt, at);
        project.during = null;
        VaultSync.wire = (_, _, _, _) async =>
            (status: 503, body: '', etag: null, date: DateTime.now());
        await expectLater(a.sync(), throwsA(isA<SyncFailure>()));
        expect(a.status.value!.state, SyncState.pending);
        expect(a.status.value!.lastFailure!.detail, startsWith('Sync GET'));
        VaultSync.wire = project.answer;
        await a.cleanup();
        expect(a.status.value!.state, SyncState.synced);
      },
    );

    test('a project that does not answer is named', skip: offline, () async {
      final a = await device('a');
      VaultSync.wire = (method, url, body, match) async =>
          url.origin == _database
          ? throw TimeoutException('No answer.')
          : await project.answer(method, url, body, match);
      await expectLater(a.checkProject(), says(Uri.parse(_database).host));
    });

    test(
      'a slow answer is read whole and a silent server is given up',
      skip: offline,
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        var silent = false;
        server.listen((request) async {
          await request.drain<void>();
          if (silent) return;
          final response = request.response
            ..statusCode = 403
            ..bufferOutput = false;
          for (final part in '{"error":{"message":"Slow but whole"}}'.split(
            ' ',
          )) {
            response.write('$part ');
            await response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 400));
          }
          await response.close();
        });
        final a = await device('a');
        final overrides = HttpOverrides.current, silence = VaultSync.silence;
        addTearDown(() {
          HttpOverrides.global = overrides;
          VaultSync.silence = silence;
        });
        HttpOverrides.global = ServedHere(
          'identitytoolkit.googleapis.com',
          server.port,
        );
        VaultSync.wire = null;
        // Longer than any pause above, shorter than the whole answer.
        VaultSync.silence = const Duration(seconds: 1);
        await expectLater(a.checkProject(), says('Slow but whole'));
        silent = true;
        await expectLater(a.checkProject(), says('TimeoutException'));
      },
    );

    test(
      'automatic sync slows down while it cannot succeed',
      skip: offline,
      () async {
        final a = await device('a');
        await a.pair();
        var attempts = 0;
        VaultSync.wire = (method, url, body, match) async {
          if (url.origin != _database) {
            return project.answer(method, url, body, match);
          }
          if (url.path.endsWith('/control/head.json')) attempts++;
          return (status: 503, body: '', etag: null, date: DateTime.now());
        };
        // Ten minutes of its timers in 1.2 seconds.
        const pace = 0.002;
        runZoned(
          () => a.automatic
            ..start((_) {})
            ..foreground(true),
          zoneSpecification: ZoneSpecification(
            createTimer: (_, parent, zone, duration, f) =>
                parent.createTimer(zone, duration * pace, f),
            createPeriodicTimer: (_, parent, zone, period, f) =>
                parent.createPeriodicTimer(zone, period * pace, f),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        a.automatic.foreground(false);
        expect(attempts, inExclusiveRange(2, 15));
      },
    );
  });

  group('field merge', skip: native ? null : 'Missing $deviceKeyLibrary', () {
    // Two devices edit one Figure and the profile while apart. The writer of
    // an equal revision decides a field both changed, so fixed device IDs
    // cover both arrivals: the arriving revision outranking the receiver's
    // pending one, and the other way round.
    Future<void> editApart({required String higher}) async {
      Future<void> name(VaultSync d, String id) => d.vault.db.execute(
        'UPDATE sync_meta SET device=?',
        [(id == higher ? 'f' : '0') * 32],
      );
      final a = await device('a');
      await name(a, 'a');
      await figure(a, 'f1');
      await a.vault.db.execute(
        "INSERT INTO profile(id,name,pronouns,about) VALUES('every','Sam','','')",
      );
      await a.pair();
      final b = await device('b');
      await name(b, 'b');
      await join(a, b);
      await a.sync();
      await b.sync();
      await a.vault.db.execute(
        "UPDATE figures SET scene='Harbor at dusk',name='Nell' WHERE id='f1'",
      );
      await b.vault.db.execute(
        "UPDATE figures SET appearance='Silver hair',name='Ada' WHERE id='f1'",
      );
      await a.vault.db.execute("UPDATE profile SET name='Sam Reyes'");
      await b.vault.db.execute("UPDATE profile SET about='Works nights.'");
      await a.sync();
      await b.sync();
      await a.sync();
      await b.sync();
      for (final d in [a, b]) {
        expect(
          await d.vault.db.get(
            "SELECT scene,appearance,name FROM figures WHERE id='f1'",
          ),
          {
            'scene': 'Harbor at dusk',
            'appearance': 'Silver hair',
            // Both renamed it: the higher (revision, device) keeps its name.
            'name': higher == 'a' ? 'Nell' : 'Ada',
          },
        );
        expect(await d.vault.db.get('SELECT name,about FROM profile'), {
          'name': 'Sam Reyes',
          'about': 'Works nights.',
        });
        expect(
          await scalar(d, 'SELECT count(*) FROM sync_rows WHERE dirty=1'),
          0,
        );
      }
      // A deleted Figure leaves no copy of its fields behind.
      await b.vault.db.execute("DELETE FROM figures WHERE id='f1'");
      await b.sync();
      await a.sync();
      for (final d in [a, b]) {
        expect(await figures(d), isEmpty);
        expect(
          await scalar(d, "SELECT count(*) FROM sync_bases WHERE id='f1'"),
          0,
        );
      }
    }

    test(
      'offline edits to different fields both survive when the arriving revision outranks',
      () => editApart(higher: 'a'),
    );

    test(
      'offline edits to different fields both survive when the pending revision outranks',
      () => editApart(higher: 'b'),
    );

    test(
      'a What If from another device brings the original’s voice and keeps it',
      () async {
        final a = await device('a');
        await figure(a, 'nell');
        await a.pair();
        final b = await device('b');
        await join(a, b);
        await b.sync();
        await b.vault.db.execute(
          "INSERT INTO preferences VALUES('voice.nell','@system:Zira')",
        );
        await b.sync();
        await a.sync();
        final room = await a.vault.createWhatIf(
          await a.vault.figure('nell'),
          'A storm',
        );
        await a.sync();
        await b.sync();
        Future<String?> voice(String id) async =>
            (await b.vault.db.getOptional(
                  'SELECT value FROM preferences WHERE key=?',
                  ['voice.$id'],
                ))?['value']
                as String?;
        expect(await voice(room), '@system:Zira');
        // A later change to the original does not reach the room, nor does a
        // later edit of the room bring the original's choice back.
        await b.vault.db.execute(
          "UPDATE preferences SET value='@system:David' WHERE key='voice.nell'",
        );
        await a.vault.db.execute(
          "UPDATE figures SET scene='After the storm' WHERE id=?",
          [room],
        );
        await a.sync();
        await b.sync();
        expect(await voice(room), '@system:Zira');
      },
    );
  });
}
