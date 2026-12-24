import 'dart:io';
import 'dart:ui' show AppExitResponse;
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:keep/first_start.dart' show passFirstStart;
import 'package:keep/main.dart' show KeepApp;
import 'package:keep/preferences.dart' show PreferencesPage;
import 'dart:async';
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodChannel;
import 'package:keep/voice.dart';
import 'package:keep/diary.dart';
import 'package:keep/recollection.dart';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/appearance.dart';
import 'package:keep/attachments.dart' show TurnFile;
import 'package:keep/studio.dart';
import 'package:keep/figure_rail.dart' show FigureFace;
import 'package:keep/navigation.dart';
import 'package:keep/model_picker.dart'
    show
        ModelPicker,
        ModelIndex,
        modelTerms,
        variantGroup,
        modelFamily,
        modelCreator;
import 'package:keep/host_health.dart';
import 'package:keep/host_controls.dart';
import 'package:keep/opening.dart';
import 'package:keep/editors.dart'
    show FigureEditor, editUserProfile, MemoriesPage, ModelEditor;
import 'package:keep/dictation.dart' show DictationButton;
import 'package:keep/vault.dart';
import 'package:keep/backup.dart';
import 'package:keep/providers.dart';
import 'package:keep/sync.dart' show VaultSync;
import 'package:keep/request_stats.dart';
import 'package:keep/conversation.dart'
    show Conversation, HostBenchmark, DailyReflection, Inference, PendingReply;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:sqlite_async/sqlite_async.dart' show SqliteWriteContext;
import 'package:keep/figure_file.dart';
import 'package:keep/provider_failure.dart';
import 'package:keep/figure_import.dart';
import 'package:keep/figure_card.dart';
import 'package:archive/archive.dart';
import 'package:keep/cloned_voice.dart';

import 'support/fakes.dart';

// A paired vault's tracking table and triggers, as enrollment creates them.
Future<void> track(SqliteWriteContext tx) async {
  await tx.execute(
    'CREATE TABLE sync_rows(kind TEXT,id TEXT,figure TEXT NOT NULL,v INTEGER NOT NULL,writer TEXT NOT NULL,gone INTEGER NOT NULL,dirty INTEGER NOT NULL, PRIMARY KEY(kind,id))',
  );
  await tx.execute(
    'CREATE TABLE ledger_objects(ref TEXT PRIMARY KEY, name TEXT UNIQUE)',
  );
  await VaultSync.trackContent(tx);
}

// An older schema lacked these Figure columns, and a paired vault's edit
// trigger listed the others in the same order without them. Returns that
// trigger as it was, or null in a vault that is not paired.
Future<String?> dropFigureColumns(
  SqliteWriteContext tx,
  Iterable<String> columns,
) async {
  final edits = await tx.getOptional(
    "SELECT sql FROM sqlite_master WHERE name='sync_figures_UPDATE'",
  );
  if (edits != null) await tx.execute('DROP TRIGGER sync_figures_UPDATE');
  for (final column in columns) {
    await tx.execute('ALTER TABLE figures DROP COLUMN $column');
  }
  if (edits == null) return null;
  final sql = edits['sql'] as String, listed = '${columns.join(',')},';
  expect(sql, contains(listed));
  await tx.execute(sql.replaceFirst(listed, ''));
  return sql;
}

Future<void> toSchema27(SqliteWriteContext tx) async {
  await dropFigureColumns(tx, relationChoices.keys);
  await tx.execute('PRAGMA user_version=27');
}

Future<void> toSchema26(SqliteWriteContext tx) async {
  await toSchema27(tx);
  await dropFigureColumns(tx, ['revisionDirection']);
  await tx.execute('PRAGMA user_version=26');
}

Future<void> toSchema25(SqliteWriteContext tx) async {
  await toSchema26(tx);
  await dropFigureColumns(tx, ['narrationStyle']);
  await tx.execute('PRAGMA user_version=25');
}

Future<void> toSchema24(SqliteWriteContext tx) async {
  await toSchema25(tx);
  await tx.execute('DROP TRIGGER IF EXISTS sync_memories_UPDATE');
  await tx.execute('ALTER TABLE memories DROP COLUMN eventDate');
  await tx.execute('ALTER TABLE memories DROP COLUMN learnedAt');
  await tx.execute('PRAGMA user_version=24');
}

Future<void> toSchema23(SqliteWriteContext tx) async {
  await toSchema24(tx);
  final edits = await dropFigureColumns(tx, afterDarkColumns);
  if (edits != null) {
    expect(
      edits,
      contains('voiceExample,${afterDarkColumns.join(',')},afterDark,'),
    );
    for (final event in ['INSERT', 'UPDATE', 'DELETE']) {
      await tx.execute('DROP TRIGGER sync_souls_$event');
    }
  }
  await tx.execute('DROP TABLE souls');
  for (final later in [
    'delete_what_ifs',
    'delete_saved_thought',
    'begin_era',
  ]) {
    await tx.execute('DROP TRIGGER $later');
  }
  await tx.execute('DROP TRIGGER remove_figure_preferences');
  await tx.execute(
    '''CREATE TRIGGER remove_figure_preferences AFTER DELETE ON figures
  BEGIN DELETE FROM preferences WHERE key='voice.'||OLD.id OR instr(key,'model.'||OLD.id||'.')=1
  OR instr(key,'model.director.'||OLD.id||'.')=1; END''',
  );
  await tx.execute('PRAGMA user_version=23');
}

// A filesystem can fail after writing the first blocks. Drive that point
// deterministically while using real files for the destination and its sibling.
class _InterruptedExport extends Fake implements File {
  @override
  Future<File> copy(String path) async {
    await File(path).writeAsString('partial');
    throw const FileSystemException('Interrupted copy');
  }
}

// A key store that can refuse the two writes a new vault depends on.
class _RefusingStore extends MemoryStore {
  bool rejectSelection = false, rejectWriter = false;
  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    if (rejectWriter && key == 'keep.reconstruction.writing-device') {
      throw StateError('Writer unavailable');
    }
    if (rejectSelection && key == Vault.activeProfileKey) {
      throw StateError('Credential store unavailable');
    }
    await super.write(key: key, value: value, options: options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('keep-test-');
    await Directory('${root.path}/support').create(recursive: true);
    await Directory('${root.path}/temp').create(recursive: true);
    PathProviderPlatform.instance = TempPaths(root.path);
    FlutterSecureStoragePlatform.instance = _RefusingStore();
  });
  tearDown(() async {
    await root.delete(recursive: true);
  });

  Future<Vault> studio() async {
    final vault = await Vault.open();
    addTearDown(vault.close);
    return vault;
  }

  Future<String> insertFigure(Vault vault, String id, String name) async {
    await vault.db.writeTransaction(
      (tx) => Figure(id: id, name: name, soul: 'You are $name.').insert(tx),
    );
    return id;
  }

  test(
    'failed profile activation keeps the old room usable and permits retry',
    () async {
      final current = await studio();
      await current.activate();
      const profile = 'restore-123456789abc';
      final next = await Vault.open(profile: profile);
      await next.markRestored();
      final store = FlutterSecureStoragePlatform.instance as _RefusingStore;
      store.rejectSelection = true;
      await expectLater(next.activate(), throwsStateError);
      expect(store.values[Vault.activeProfileKey], current.profile);
      await insertFigure(current, 'still-open', 'Nell');
      store.rejectSelection = false;
      final retry = await Vault.open(profile: profile, savedRestore: true);
      addTearDown(retry.close);
      await retry.activate();
      expect(store.values[Vault.activeProfileKey], profile);
    },
  );

  test(
    'writer identity recovers from a temporary credential failure',
    () async {
      final store = FlutterSecureStoragePlatform.instance as _RefusingStore;
      final session = Conversation(await studio());
      addTearDown(session.finish);
      store.rejectWriter = true;
      await expectLater(session.writingDevice, throwsStateError);
      store.rejectWriter = false;
      final values = await Future.wait([
        session.writingDevice,
        session.writingDevice,
      ]);
      expect(values.first, isNotEmpty);
      expect(values.last, values.first);
      expect(store.values['keep.reconstruction.writing-device'], values.first);
    },
  );

  test(
    'automatic reflection cannot inherit a previous branch’s idle time',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final idle = await vault.append(
        'room',
        null,
        null,
        'assistant',
        'Earlier',
      );
      await vault.append('room', null, idle, 'user', 'Just now');
      final session = Conversation(vault);
      final sync = VaultSync(vault);
      addTearDown(sync.close);
      addTearDown(session.finish);
      expect(
        await session.reflect('room', sync, scheduledHead: idle),
        'Conversation changed.',
      );
      expect(session.evidence, isEmpty);
      expect(await vault.db.getAll('SELECT * FROM coverage'), isEmpty);
      await expectLater(session.reflect('room', sync), throwsStateError);
    },
  );

  test(
    'held-out archive facts respect ancestry, deletion, pins and fit',
    () async {
      final v = await studio();
      await insertFigure(v, 'dock', 'Edda');
      final root = await v.append(
        'dock',
        null,
        null,
        'user',
        'Please check the blueprints.',
      );
      final other = await v.append(
        'dock',
        root,
        root,
        'assistant',
        'Omitted compass 519',
      );
      final selected = await v.append(
        'dock',
        root,
        other,
        'assistant',
        'Check with the archivist.',
      );
      final last = await v.append(
        'dock',
        selected,
        selected,
        'user',
        'Tell me what Orla changed about the kiln booking.',
        directed: true,
      );
      Future<void> note(
        String id,
        String text,
        String source, {
        bool pinned = false,
      }) async {
        await v.db.execute(
          "INSERT INTO memories(id,figure,kind,body,pinned,sources) VALUES(?,'dock','Observed event',?,?,?)",
          [
            id,
            text,
            pinned ? 1 : 0,
            jsonEncode([source]),
          ],
        );
      }

      await note('past', 'Orla initially reserved kiln 17 on Tuesday.', root);
      await note(
        'current',
        'Orla changed the kiln booking to kiln 28 on Thursday.',
        selected,
      );
      await note('similar', 'Ola checked kiln 46 on Monday.', root);
      await note(
        'forbidden',
        'Orla kiln booking compass 519',
        other,
        pinned: true,
      );
      await note('pin', 'Archive index is Rook91.', root, pinned: true);
      await note('deleted', 'Orla kiln booking Lantern713', root);
      await v.db.execute("DELETE FROM memories WHERE id='deleted'");
      final f = await v.figure('dock');
      final history = await includedHistory(
        v,
        'dock',
        await v.history('dock', last),
      );
      final ranked = await actorMaterial(v, f, history);
      final ids = ranked.map((m) => m.id).toList();
      expect(ids, containsAll(['past', 'current', 'pin']));
      expect(ids.first, 'pin');
      expect(ids.indexOf('current'), lessThan(ids.indexOf('past')));
      expect(ids, isNot(contains('forbidden')));
      expect(ids, isNot(contains('deleted')));
      expect(ranked.every((m) => m.eventDate == null), isTrue);
      final fitted = withinBudget(ranked, 1000, (m) => textTokens(m.body));
      final prompt = conversationMessages(
        f,
        fitted,
        await activeContext(v, f, history, history),
      );
      final wire = jsonEncode(prompt);
      expect(wire, contains('kiln 28'));
      expect(wire, contains('Rook91'));
      for (final token in ['519', 'Lantern713', 'unknown-passphrase']) {
        expect(wire, isNot(contains(token)));
      }
      expect(await stillEligible(v, f, history, fitted), isTrue);
      await v.db.execute("DELETE FROM memories WHERE id='pin'");
      expect(await stillEligible(v, f, history, fitted), isFalse);
    },
  );

  group('host reliability', () {
    const model = 'moonshotai/kimi-k2.6';
    ProviderAccount account([String id = 'nanogpt']) => ProviderAccount(
      ProviderConfig.parse(
        File('docs/$id.keep-provider.json').readAsStringSync(),
      ),
      '',
      null,
      1,
    );
    test(
      'retry rechecks queued host and sends the same directed turn once',
      () async {
        final vault = await studio();
        await insertFigure(vault, 'room', 'Nell');
        final old = HttpOverrides.current;
        HttpOverrides.global = null;
        addTearDown(() => HttpOverrides.global = old);
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final a = ProviderAccount(
          ProviderConfig({
            'version': 3,
            'name': 'Lab',
            'id': 'lab',
            'researched': '2026-12-07',
            'sources': ['https://example.com/docs'],
            'protocol': 'chat-completions',
            'endpoint': 'http://127.0.0.1:${server.port}/v1/chat/completions',
            'stream': 'sse',
            'auth': 'none',
            'parameters': ['max_tokens'],
            'router': {
              'fields': ['allow_fallbacks', 'zdr'],
              'hosts': {
                'test': ['first', 'other'],
              },
            },
          }),
          '',
          null,
          1,
        );
        await ProviderAccount.store('lab', a);
        await vault.saveModel(
          'room',
          const ModelSettings(endpoint: 'provider:lab', model: 'test'),
        );
        await pinHost(vault.db, 'lab', 'test', 'first');
        final session = Conversation(vault);
        addTearDown(session.finish);
        final requests = <Map>[];
        final started = Completer<void>();
        server.listen((req) async {
          requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
          final res = req.response;
          if (requests.length == 1) {
            res.statusCode = 503;
          } else if (requests.length == 2) {
            res.headers.contentType = ContentType('text', 'event-stream');
            res.write(
              'data: {"choices":[{"delta":{"content":"Bowline."},"finish_reason":"stop"}]}\n\n',
            );
          } else {
            started.complete();
            return;
          }
          await res.close();
        });
        await expectLater(
          session.send(
            await vault.figure('room'),
            text: 'A knot?',
            direction: 'Say it softly',
            files: [
              TurnFile('note.txt', 'text/plain', utf8.encode('Blue rope')),
            ],
          ),
          throwsA(isA<ProviderFailure>()),
        );
        final failed = session.evidence.last;
        expect(failed.hostResult!.next, 'other');
        expect(failed.hostResult!.points, 0);
        expect(failed.replyDirection, 'Say it softly');
        final release = await a.admit(() => Priority.reply);
        final ready = Completer<void>();
        void pending() {
          if (!ready.isCompleted && session.evidence.last != failed) {
            ready.complete();
          }
        }

        session.addListener(pending);
        final f = await vault.figure('room');
        Future<void> retry() =>
            session.send(f, retry: failed, direction: failed.replyDirection);
        final queued = retry();
        await Future.any([ready.future, queued]);
        session.removeListener(pending);
        const k = (account: 'lab', model: 'test', host: 'other');
        await blockHost(vault.db, k);
        release();
        await expectLater(queued, throwsA(isA<RouteUnavailable>()));
        expect(requests.length, 1);
        await unblockHost(vault.db, k);
        await retry();
        expect(requests.length, 2);
        expect(requests.last['provider']['only'], ['other']);
        expect(requests.last['provider']['allow_fallbacks'], false);
        expect(requests.last['messages'].toString(), contains('Blue rope'));
        expect(requests.last['messages'].toString(), contains('Say it softly'));
        expect((await vault.db.getAll('SELECT * FROM messages')).length, 2);
        expect((await dispatchHosts(vault.db, a, 'test')).requested, 'first');
        final job = HostBenchmark(vault, a, 'test');
        final work = job.run('first');
        await Future.any([started.future, work]);
        job.cancel();
        await expectLater(work, throwsA(anything));
        expect(await vault.db.getAll('SELECT * FROM host_benchmarks'), isEmpty);
        expect(
          await vault.db.getAll('SELECT * FROM host_samples'),
          hasLength(2),
        );
        expect(requests.last.toString(), isNot(contains('Blue rope')));
        final free = await a.admit(() => Priority.reply);
        free();
      },
    );
    test(
      'old custom limits, manual bans and points survive a diagnostic upgrade',
      () async {
        final db = (await studio()).db;
        await db.executeMultiple('''
      DROP TABLE host_blocks; DROP TABLE host_samples;
      $hostSchema
      CREATE TABLE host_limits(id INTEGER PRIMARY KEY, strikes INTEGER,
        wait_s INTEGER, pace INTEGER, hours INTEGER);
      INSERT INTO host_limits VALUES(1,4,7,52,168);
      CREATE TABLE host_choices(account TEXT, model TEXT, pin TEXT);
      INSERT INTO host_blocks VALUES('lab','test','a','manual',0,NULL);
      INSERT INTO host_samples(account,model,host,outcome,score,ended) VALUES('lab','test','b','Completed',1,unixepoch()*1000);
     ''');
        await openRequestStats(db);
        expect(await limits(db), (
          wait: 7,
          pace: 52,
          hours: 168,
          strikes: 4,
          throughput: 1500,
        ));
        expect(
          (await HostRules.read(db)).blocks.values.single.automatic,
          isFalse,
        );
        expect(
          await strikeCount(db, (account: 'lab', model: 'test', host: 'b')),
          1,
        );
      },
    );
    test(
      'Kitani 503 penalizes only the exclusive route and preserves a pin',
      () async {
        final db = (await studio()).db;
        final a = account();
        const name = 'Gemma-4-31B-Gembrain-uncensored-heretic';
        await pinHost(db, a.config.id, name, 'kitani');
        final d = await dispatchHosts(db, a, name);
        Future<HostResult> failed(Object? body) => measureHost(
          db,
          d,
          reported: null,
          failure: ProviderFailure.interpret(body, status: 503),
          status: 503,
          completed: false,
          cancelled: false,
          waitMs: null,
          pace: null,
        );
        expect(
          (await failed({
            'error': {'message': 'provider_unavailable'},
          })).points,
          0,
        );
        final result = await failed({
          'error': {
            'type': 'service_unavailable',
            'code': 'provider_unavailable',
          },
        });
        expect(result.points, 2);
        expect(result.block!.kind, 'cooldown');
        expect(
          (await db.get(
            'SELECT confirmed FROM host_samples ORDER BY id DESC LIMIT 1',
          ))['confirmed'],
          isNull,
        );
        final other = await dispatchHosts(db, a, name, once: result.next!);
        expect(other.requested, isNot('kitani'));
        await blockHost(db, other.route.key(other.requested!));
        await expectLater(
          dispatchHosts(db, a, name, once: result.next),
          throwsA(isA<RouteUnavailable>()),
        );
        await db.execute(
          "UPDATE host_blocks SET expires=0 WHERE kind='cooldown'",
        );
        expect((await dispatchHosts(db, a, name)).requested, 'kitani');
        expect(await strikeCount(db, result.key!), 2);
        await db.execute('UPDATE host_samples SET ended=0');
        expect(await strikeCount(db, result.key!), 0);
      },
    );
    test(
      'effective speed needs volume, slow current reply and highest penalty only',
      () async {
        final db = (await studio()).db;
        final d = await dispatchHosts(db, account(), model);
        Future<HostResult> record(
          int tokens,
          int duration, {
          int wait = 1000,
          double pace = 80,
        }) => measureHost(
          db,
          d,
          reported: null,
          failure: null,
          completed: true,
          cancelled: false,
          waitMs: wait,
          pace: pace,
          tokens: tokens,
          duration: duration,
        );
        expect((await record(49, 6000, pace: 2)).points, 0);
        for (final count in [150, 150, 150]) {
          expect((await record(count, 9000)).points, 0);
        }
        expect((await record(50, 4000)).points, 1);
        expect((await record(100, 3000)).points, 0);
        final severe = await record(100, 80000, wait: 60001, pace: 5);
        expect(severe.points, 3);
        expect(severe.strikes, 4);
        expect(
          severe.block!.expires! - DateTime.now().millisecondsSinceEpoch,
          closeTo(21600000, 5000),
        );
      },
    );
    test(
      'probation consumes a cluster of failures across three distinct models',
      () async {
        final db = (await studio()).db;
        final a = account();
        final first = await dispatchHosts(db, a, model);
        final tag = first.requested!;
        final names = a.config.reviewedOffers!.keys
            .where((m) => a.config.routedHosts(m)!.contains(tag))
            .take(4)
            .toList();
        for (final name in names.take(3)) {
          final d = await dispatchHosts(db, a, name, once: tag);
          final result = await measureHost(
            db,
            d,
            reported: null,
            failure: ProviderFailure.interpret(null, known: Issue.timeout),
            completed: false,
            cancelled: false,
            waitMs: null,
            pace: null,
            duration: 180000,
          );
          expect(result.points, 3);
        }
        final scope = (
          account: a.config.id,
          model: '',
          host: first.route.company(tag),
        );
        expect((await HostRules.read(db)).blocks[scope]!.kind, 'probation');
        await db.execute(
          "UPDATE host_blocks SET expires=0 WHERE kind='probation'",
        );
        expect(
          (await dispatchHosts(db, a, names[3], once: tag)).requested,
          tag,
        );
      },
    );
    test('group by architecture or namespace without rewriting IDs', () {
      for (final (id, family, creator) in [
        ('Gemma-4-31B-Animus-V14.1', 'Gemma', 'google'),
        ('gemma-4-12b-it', 'Gemma', 'google'),
        ('google/gemma4-31b-splituntied', 'Gemma', 'google'),
        ('EVA-UNIT-01/EVA-Qwen2.5-32B-v0.2', 'Qwen', 'EVA-UNIT-01'),
        ('TEE/qwen4-35b-a3b-uncensored', 'Qwen', 'TEE'),
        ('thedrummer/artemis-31b-v1.2', 'Gemma', 'thedrummer'),
        ('Other/Star-8B', 'Star', 'Other'),
      ]) {
        final m = CatalogModel(id)
          ..owner = 'google'
          ..description = id.contains('artemis')
              ? "TheDrummer's Gemma 4 31B finetune for creative writing."
              : 'Compares well with Gemma and Llama.';
        expect(modelFamily(m), family);
        expect(modelCreator(m), creator);
        expect(m.id, id);
      }
    });
    test('search, precision and provider identities', () {
      final index = ModelIndex('$model Kimi K2.6 NanoGPT DeepInfra');
      for (final q in [
        'KIMI 26',
        'k2.6 kimi',
        'kimi-k2_6',
        'deepinfra nano kimi',
      ]) {
        expect(index.matches(modelTerms(q)), isTrue);
      }
      expect(index.matches(modelTerms('kimi 3')), isFalse);
      expect(variantGroup('$model:thinking'), variantGroup(model));
      expect(
        variantGroup('xiaomi/mimo-v2.6-flash-uncensored'),
        variantGroup('xiaomi/mimo-v2.6-pro'),
      );
      expect(variantGroup('moonshotai/kimi-k2.5'), isNot(variantGroup(model)));
      final a = account('openrouter');
      final route = const HostRules({}, {}).route(a, model);
      final selection = HostDispatch(route, route.tags);
      expect(selection.resolve('DeepInfra'), 'deepinfra');
      expect(selection.resolve('crusoe/bf16'), 'crusoe');
      expect(selection.resolve('bogus'), isNull);
      final failure = ProviderFailure.interpret({
        'error': {
          'metadata': {'provider_name': 'DeepInfra', 'raw': 'secret'},
        },
      }, status: 503);
      expect(selection.resolve(failure.reportedHost), 'deepinfra');
      expect(failure.toString(), isNot(contains('secret')));
      expect(percentile('[1,3,4,9]', .5), 3.5);
      expect(percentile('[1,3,4,9]', .95), closeTo(8.25, .001));
    });

    test(
      'rolling strikes, timed probation and permanent pin survive reopening',
      () async {
        final vault = await Vault.open();
        final db = vault.db;
        final a = account();
        final d = await dispatchHosts(db, a, model);
        final k = d.route.key(d.requested!);
        expect(await limits(db), (
          strikes: 5,
          wait: 10,
          pace: 35,
          hours: 24,
          throughput: 1500,
        ));
        Future<HostResult> sample({
          int? wait = 1000,
          double? pace = 50,
          bool cancel = false,
          Issue? issue,
          String? reported,
        }) => measureHost(
          db,
          d,
          reported: reported,
          failure: issue == null
              ? null
              : ProviderFailure.interpret(null, known: issue),
          completed: issue == null,
          cancelled: cancel,
          waitMs: wait,
          pace: pace,
          status: issue == Issue.unavailable ? 503 : 200,
          usd: .01,
        );
        expect((await sample(wait: 12001, pace: 2)).strikes, 1);
        for (final i in [
          Issue.auth,
          Issue.policy,
          Issue.quota,
          Issue.connection,
          Issue.rate,
          Issue.context,
        ]) {
          expect((await sample(issue: i)).strikes, 1);
        }
        expect((await sample(cancel: true, wait: 60000)).strikes, 1);
        expect((await sample(issue: Issue.unavailable)).strikes, 1);
        expect((await sample(reported: 'bogus', wait: 60000)).key, isNull);
        for (var i = 0; i < 20; i++) {
          await sample(wait: 10000, pace: 35);
        }
        expect(await strikeCount(db, k), 0);
        for (final issue in [Issue.empty, Issue.interrupted]) {
          expect(
            (await sample(issue: issue, reported: k.host)).banned,
            isFalse,
          );
        }
        final fifth = await sample(pace: 19);
        expect(fifth.banned, isTrue);
        expect(fifth.strikes, 5);
        final rows = await db.getAll(hostSummary);
        expect(rows.singleWhere((r) => r['host'] == k.host)['strikes'], 5);
        final summary = rows.singleWhere((r) => r['host'] == k.host);
        expect(
          summary['cost'],
          closeTo(
            .01 * (summary['attempts'] as int) / (summary['replies'] as int),
            .000001,
          ),
        );
        expect(observed(summary), contains('P95'));
        expect(
          (await dispatchHosts(db, a, model)).requested,
          isNot(d.requested),
        );
        await pinHost(db, k.account, model, d.requested);
        await expectLater(
          dispatchHosts(db, a, model),
          throwsA(isA<RouteUnavailable>()),
        );
        await db.execute('UPDATE host_blocks SET expires=0');
        expect((await dispatchHosts(db, a, model)).requested, d.requested);
        expect(await strikeCount(db, k), 0);
        await configureLimits(db, (
          strikes: 1,
          wait: 3,
          pace: 80,
          hours: 0,
          throughput: 3600,
        ));
        expect((await sample(pace: 79)).banned, isTrue);
        expect(
          (await db.get('SELECT expires FROM host_blocks'))['expires'],
          isNull,
        );
        // Opening a vault forgets the hosts of a provider that is not saved.
        await ProviderAccount.store(a.config.id, a);
        await vault.close();
        final reopened = (await studio()).db;
        await expectLater(
          dispatchHosts(reopened, account(), model),
          throwsA(isA<RouteUnavailable>()),
        );
        await unblockHost(reopened, k);
        expect(
          (await dispatchHosts(reopened, a, model)).requested,
          d.requested,
        );
        expect(await strikeCount(reopened, k), 0);
      },
    );

    test(
      'automatic prefers performers, samples alternatives and respects all block scopes',
      () async {
        final db = (await studio()).db;
        final a = account('openrouter');
        final first = await dispatchHosts(db, a, model);
        Future<void> note(HostDispatch d, int wait, double speed) =>
            measureHost(
              db,
              d,
              reported: null,
              failure: null,
              completed: true,
              cancelled: false,
              waitMs: wait,
              pace: speed,
            );
        await note(first, 10000, 22);
        final second = await dispatchHosts(db, a, model);
        expect(second.requested, isNot(first.requested));
        await note(second, 2000, 75);
        for (var i = 3; i <= 9; i++) {
          final choice = await dispatchHosts(db, a, model);
          expect(choice.requested, second.requested);
          await note(choice, 2000, 75);
        }
        expect((await dispatchHosts(db, a, model)).requested, second.requested);
        final k = first.route.key(first.requested!);
        await blockHost(db, (account: '', model: '', host: k.host));
        expect(
          (await HostRules.read(db)).route(account(), model).eligible,
          isNot(contains(k.host)),
        );
        await blockHost(db, (
          account: k.account,
          model: '',
          host: second.route.company(second.requested!),
        ));
        await expectLater(
          dispatchHosts(db, a, model),
          throwsA(isA<RouteUnavailable>()),
        );
        await pinHost(db, k.account, model, 'unknown');
        await expectLater(
          dispatchHosts(db, a, model),
          throwsA(isA<RouteUnavailable>()),
        );
      },
    );
  });

  test('queued disclosure, interrupted streams and retry keep one turn', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    await vault.db.execute("UPDATE figures SET realTime='on'");
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    const secret = 'fictional-lab-credential';
    final account = ProviderAccount(
      ProviderConfig({
        'version': 1,
        'id': 'lab',
        'name': 'Lab',
        'endpoint': 'http://127.0.0.1:${server.port}/v1/chat/completions',
        'researched': '2026-12-07',
        'sources': ['https://example.com/docs'],
        'protocol': 'chat-completions',
        'auth': 'bearer',
        'stream': 'sse',
        'parameters': ['max_tokens', 'temperature'],
      }),
      secret,
      null,
      1,
    );
    await ProviderAccount.store('lab', account);
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    final bodies = <String>[];
    final streaming = Completer<void>();
    final resume = Completer<void>();
    server.listen((req) async {
      bodies.add(await utf8.decoder.bind(req).join());
      final res = req.response;
      res.bufferOutput = false;
      res.headers.contentType = ContentType('text', 'event-stream');
      if (bodies.length == 1) {
        res.statusCode = 429;
      } else if (bodies.length == 2) {
        res.write('data: {bad}\n\n');
      } else if (bodies.length <= 4) {
        const echo =
            '{"provider":"$secret","model":"$secret","usage":{"echo":"$secret"},"choices":[{"finish_reason":"$secret"}]}';
        if (bodies.length == 3) {
          res.write('data: $echo\n\n');
        } else {
          res.headers.contentType = ContentType.json;
          res.write(echo);
        }
      } else {
        res.write('data: {"choices":[{"delta":{"content":"Hello."}}]}\n\n');
        if (bodies.length == 6) {
          await res.flush();
          streaming.complete();
          await resume.future;
        }
        if (bodies.length >= 7) {
          res.write('data: {"choices":[{"finish_reason":"stop"}]}\n\n');
        }
      }
      await res.close();
    });
    Future<void> send([String? text]) async =>
        session.send(await vault.figure('room'), text: text);
    Future<void> rejectQueued(
      String? text,
      String sql, {
      Future<void> Function()? change,
    }) async {
      final free = await account.admit(() => Priority.reply);
      final queued = Completer<void>();
      final previous = session.evidence.lastOrNull;
      void ready() {
        if (!queued.isCompleted && session.evidence.lastOrNull != previous) {
          queued.complete();
        }
      }

      session.addListener(ready);
      final sent = send(text);
      try {
        await Future.any([queued.future, sent]);
        if (sql.contains('memories') || sql.contains('diaries')) {
          expect(session.evidence.last.request, contains('Secret juniper'));
        }
        if (change != null) {
          await change();
        } else {
          await vault.db.execute(sql);
        }
      } finally {
        session.removeListener(ready);
        free();
      }
      await expectLater(sent, throwsStateError);
    }

    await rejectQueued('Hello Nell', "UPDATE figures SET realTime=''");
    final blocked = (
      account: 'lab',
      model: 'test',
      host: account.config.endpoint.host,
    );
    final release = await account.admit(() => Priority.reply);
    final pendingHost = Completer<void>();
    final before = session.evidence.lastOrNull;
    void waiting() {
      if (session.evidence.lastOrNull != before && !pendingHost.isCompleted) {
        pendingHost.complete();
      }
    }

    session.addListener(waiting);
    final attempt = send();
    await Future.any([pendingHost.future, attempt]);
    session.removeListener(waiting);
    await blockHost(vault.db, blocked);
    release();
    await expectLater(attempt, throwsA(isA<RouteUnavailable>()));
    await unblockHost(vault.db, blocked);
    expect(bodies, isEmpty);
    for (final failure in [
      for (final issue in [
        Issue.rate,
        Issue.malformed,
        Issue.interrupted,
        Issue.interrupted,
        Issue.interrupted,
      ])
        isA<ProviderFailure>()
            .having((e) => e.issues.single, 'issue', issue)
            .having((e) => e.toString(), 'message', isNot(contains(secret))),
    ]) {
      await expectLater(send(), throwsA(failure));
      expect(await vault.db.getAll('SELECT * FROM messages'), hasLength(1));
      final r = session.evidence.last;
      if (r.hostResult?.block != null) {
        expect(r.hostResult!.points, 2);
        await expectLater(send(), throwsA(isA<RouteUnavailable>()));
        await unblockHost(vault.db, blocked);
      }
      final row = await vault.db.get(
        'SELECT detail FROM request_stats WHERE detail IS NOT NULL',
      );
      expect(
        [
          r.model,
          r.provider,
          r.finish,
          r.response,
          r.error,
          r.usage,
          row['detail'],
        ].join(),
        isNot(contains(secret)),
      );
    }
    final pending = send();
    await Future.any([streaming.future, pending]);
    final partial = session.evidence.last;
    final readable = Completer<void>();
    void preview() {
      if (partial.preview != null && !readable.isCompleted) readable.complete();
    }

    partial.addListener(preview);
    preview();
    try {
      await readable.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => fail(
          'headers ${partial.status}, chunks ${partial.textChunks}, error ${partial.error}',
        ),
      );
      expect(partial.preview, 'Hello.');
    } finally {
      partial.removeListener(preview);
      session.cancelTurn('room');
      resume.complete();
      await pending.timeout(const Duration(seconds: 3));
    }
    expect(partial.preview, isNull);
    await send();
    final f = await vault.figure('room');
    expect((await vault.history(f.id, f.head)).map((m) => m.body), [
      'Hello Nell',
      'Hello.',
    ]);
    expect(bodies, hasLength(7));
    expect(bodies.every((b) => b.contains('Hello Nell')), isTrue);
    await rejectQueued(
      'Follow up',
      "INSERT INTO omissions SELECT id,figure FROM messages WHERE body='Hello Nell'",
    );
    expect(bodies, hasLength(7));
    await send();
    expect(bodies.last, contains('Follow up'));
    expect(bodies.last, isNot(contains('Hello Nell')));
    await vault.db.execute(
      "INSERT INTO memories(id,figure,kind,body,pinned) VALUES('a','room','User-authored','Secret juniper',1)",
    );
    await rejectQueued('Juniper', "DELETE FROM memories WHERE id='a'");
    expect(bodies, hasLength(8));
    await vault.db.execute(
      "INSERT INTO diaries(id,figure,body,created,sources) SELECT 'd','room','Secret juniper',123,json_array(id) FROM messages WHERE body='Juniper'",
    );
    await rejectQueued(null, "UPDATE diaries SET body='Edited' WHERE id='d'");
    expect(bodies, hasLength(8));
    await send();
    expect(bodies, hasLength(9));
    expect(bodies.last, isNot(contains('Secret juniper')));
    await rejectQueued(
      'Private note',
      '',
      change: () => ProviderAccount.store('lab', null, previous: account),
    );
    await expectLater(
      ProviderAccount.store('lab', account, previous: account),
      throwsStateError,
    );
    expect(await ProviderAccount.all(), isEmpty);
    await ProviderAccount.store('lab', account);
    await rejectQueued(
      null,
      "INSERT OR REPLACE INTO profile VALUES('every','You love music.','Pat','')",
    );
    await rejectQueued(null, "UPDATE routes SET model='new' WHERE id='room'");
    expect(bodies, hasLength(9));
    await send();
    expect(bodies, hasLength(10));
    expect(bodies.last, contains('You love music.'));
    expect(jsonDecode(bodies.last)['model'], 'new');
  });

  test(
    'restore rejects an unreadable compiled Figure before activation',
    () async {
      final source = await studio();
      await insertFigure(source, 'room', 'Nell');
      await source.db.execute(
        "INSERT INTO assets VALUES('a','room','Soul compile','afterDark',X'7B7D')",
      );
      const pass = 'Light through the willow tree';
      final file = File('${root.path}/sheet.keepvault');
      await exportVault(source, file, pass, pass);
      final target = await Vault.open(profile: 'restore-123456789abc');
      addTearDown(target.close);
      await expectLater(importVault(target, file, pass), throwsFormatException);
      expect(await target.figures(), isEmpty);
    },
  );

  test('unreadable backup leaves the destination ready for retry', () async {
    final source = await studio();
    await insertFigure(source, 'room', 'Nell');
    const password = 'Light through the willow tree';
    final file = File('${root.path}/valid.keepvault');
    await exportVault(source, file, password, password);
    final damaged = await file.copy('${root.path}/damaged.keepvault');
    await damaged.writeAsBytes(List.filled(4096, 42));
    final target = await Vault.open(profile: 'restore-123456789abc');
    addTearDown(target.close);
    for (final (input, key) in [(damaged, password), (file, 'wrong')]) {
      await expectLater(
        importVault(target, input, key),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('file'),
          ),
        ),
      );
      expect(await target.figures(), isEmpty);
    }
    await importVault(target, file, password);
    expect((await target.figure('room')).name, 'Nell');
  });

  test(
    'damaged memory sources roll back and a corrected archive retries',
    () async {
      final source = await studio();
      await insertFigure(source, 'room', 'Nell');
      await source.db.execute(
        "INSERT INTO memories(id,figure,kind,body,pinned) VALUES('m','room','Promise','Visit',1)",
      );
      const pass = 'Light through the willow tree';
      final file = File('${root.path}/sources.keepvault');
      await exportVault(source, file, pass, pass);
      final target = await Vault.open(profile: 'restore-123456789abc');
      addTearDown(target.close);
      for (final value in ['broken', '{}', '[42]', '[]']) {
        final archive = sqlite.sqlite3.open(file.path);
        try {
          archive.execute("PRAGMA key='$pass'");
          archive.execute('UPDATE memories SET sources=?', [value]);
        } finally {
          archive.close();
        }
        if (value != '[]') {
          await expectLater(
            importVault(target, file, pass),
            throwsFormatException,
          );
          expect(await target.figures(), isEmpty);
        } else {
          await importVault(target, file, pass);
          expect((await target.memories('room')).single.body, 'Visit');
        }
      }
    },
  );

  test(
    'long diary and summaries respect branch selection after an omission',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final first = await vault.append('room', null, null, 'user', 'Early');
      final reply = await vault.append(
        'room',
        first,
        first,
        'assistant',
        'Yes',
      );
      final query = await vault.append(
        'room',
        reply,
        reply,
        'user',
        'orchard orchard',
      );
      final history = await vault.history('room', query);
      await vault.db.execute(
        "INSERT INTO recollections(figure,first,last,body,basis) VALUES('room',?,?,'Early summary',?)",
        [first, reply, recollectionBasis(history.take(2).toList())],
      );
      await vault.db.execute(
        """
    WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<9000)
    INSERT INTO diaries(id,figure,body,created,sources)
    SELECT cast(i AS TEXT),'room',printf('We took the train to station %d on a cold sunny day. ',i) ||
      CASE WHEN i=9000 THEN 'orchards' ELSE 'beach' END, i, json_array(?) FROM n
    """,
        [first],
      );
      final f = await vault.figure('room');
      // Repeat passes only measure. Set FIDELITY to collect the timings.
      final passes = Platform.environment.containsKey('FIDELITY') ? 8 : 1;
      final times = <int>[];
      for (var i = 0; i < passes; i++) {
        final watch = Stopwatch()..start();
        final slice = await activeContext(vault, f, history, history);
        final hits = await actorMaterial(vault, f, history);
        times.add(watch.elapsedMilliseconds);
        expect(slice.recalled, 'Early summary');
        expect(hits.single.id, '9000/0');
      }
      // ignore: avoid_print
      print('9000 diary rows and one summary, ms: $times');
      await vault.db.execute("INSERT INTO omissions VALUES(?,'room')", [first]);
      final included = await includedHistory(vault, 'room', history);
      expect(included.single.id, query);
      expect(
        (await activeContext(vault, f, history, included)).recalled,
        isNull,
      );
      expect(await actorMaterial(vault, f, included), isEmpty);
      clearRecallCache();
    },
  );

  test(
    'concurrent sends elect one parent and preserve alternate branches',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      Future<bool> append(int i) async {
        try {
          await vault.append('room', null, null, 'user', 'Turn $i');
          return true;
        } on StateError catch (e) {
          if (!e.message.contains('active conversation changed')) rethrow;
          return false;
        }
      }

      final saved = await Future.wait(List.generate(32, append));
      expect(saved.where((ok) => ok), hasLength(1));
      final head = (await vault.figure('room')).head!;
      final moved = await Future.wait([
        for (var i = 0; i < 64; i++)
          vault.saveReply('room', head, head, 'Reply $i', id: 'r$i'),
      ]);
      expect(moved.where((ok) => ok), hasLength(1));
      for (var i = 0; i < 64; i++) {
        final path = await vault.history('room', 'r$i');
        expect(path.map((m) => m.id), [head, 'r$i']);
      }
      await vault.eraseHistory('room');
      expect(await vault.db.getAll('SELECT id FROM messages'), isEmpty);
      await expectLater(
        vault.saveReply('room', head, null, 'Late', id: 'late'),
        throwsStateError,
      );
    },
  );

  test(
    'Stop invalidates every queued voice and permits a new request',
    () async {
      final vault = await studio();
      final voice = Voice();
      addTearDown(voice.dispose);
      const preview = FigureVoice(
        cloud: CloudVoice(SpeechService.xai, 'eve', 'en', 1, 0),
      );
      Future<void> speak() =>
          voice.readAloud(vault, 'room', 'Hello', preview: preview);
      for (var i = 0; i < 20; i++) {
        final queued = List.generate(10, (_) => speak());
        expect(voice.active.value, isTrue);
        await voice.stop();
        await Future.wait(queued);
        expect(voice.active.value, isFalse);
      }
      // The empty test store must now report its missing key. A stuck queue
      // would never reach this check. No backend can produce audio.
      await expectLater(speak(), throwsStateError);
      expect(voice.active.value, isFalse);
    },
  );

  test('Save As preserves a previous backup across a partial copy', () async {
    final chosen = File('${root.path}/Keep.keepvault');
    await chosen.writeAsString('previous complete backup');
    await expectLater(
      publishDesktopExport(_InterruptedExport(), chosen),
      throwsA(isA<FileSystemException>()),
    );
    expect(await chosen.readAsString(), 'previous complete backup');
    final staged = await File(
      '${root.path}/verified',
    ).writeAsString('replacement');
    await publishDesktopExport(staged, chosen);
    expect(await chosen.readAsString(), 'replacement');
    expect(await staged.readAsString(), 'replacement');
    expect(
      await root.list().where((e) => e.path.contains('.keep-')).isEmpty,
      isTrue,
    );
  });

  test(
    'invalid ancestry returns an error and restore rolls back the snapshot',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final first = await vault.append('room', null, null, 'user', 'First');
      final next = await vault.append(
        'room',
        first,
        first,
        'assistant',
        'Second',
      );
      await vault.db.execute('UPDATE messages SET parent=? WHERE id=?', [
        next,
        first,
      ]);
      await expectLater(vault.history('room', next), throwsFormatException);
      // A perfectly readable active branch can hide damage elsewhere in the
      // same archive. The restore check must cover both components.
      final healthy = await vault.append(
        'room',
        null,
        next,
        'user',
        'New branch',
      );
      expect((await vault.history('room', healthy)).single.body, 'New branch');
      const pass = 'Night air across the yard';
      final source = File('${root.path}/bad.keepvault');
      await exportVault(vault, source, pass, pass);
      final target = await Vault.open(profile: 'restore-123456789abc');
      addTearDown(target.close);
      await expectLater(
        importVault(target, source, pass),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('circular message ancestry'),
          ),
        ),
      );
      expect(await target.figures(), isEmpty);
      expect(await source.exists(), isTrue);
    },
  );

  test('restore rejects missing and binary record identities', () async {
    final source = await studio();
    await insertFigure(source, 'room', 'Nell');
    const pass = 'Light through the willow tree';
    final file = File('${root.path}/identity.keepvault');
    await exportVault(source, file, pass, pass);
    final target = await Vault.open(profile: 'restore-123456789abc');
    addTearDown(target.close);
    for (final invalid in [
      null,
      Uint8List.fromList([42]),
    ]) {
      final archive = sqlite.sqlite3.open(file.path);
      try {
        archive.execute("PRAGMA key='$pass'");
        archive.execute('UPDATE figures SET id=?', [invalid]);
      } finally {
        archive.close();
      }
      await expectLater(
        importVault(target, file, pass),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            'The backup contains an invalid ID in figures.',
          ),
        ),
      );
      expect(await target.figures(), isEmpty);
    }
  });

  test(
    'revising or editing an earlier message keeps the turns that followed',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      Future<List<Map<String, Object?>>> stored() => vault.db.getAll(
        "SELECT id,parent,role,body,created,directed FROM messages WHERE figure='room' ORDER BY id",
      );
      Future<List<Message>> everything() async => [
        for (final r in await vault.db.getAll(
          "SELECT * FROM messages WHERE figure='room'",
        ))
          Message.fromRow(r),
      ];
      Future<String?> head() async =>
          (await vault.db.get(
                "SELECT head FROM figures WHERE id='room'",
              ))['head']
              as String?;

      // Four exchanges on one path.
      final path = <String>[];
      for (final body in ['T1', 'R1', 'T2', 'R2', 'T3', 'R3', 'T4', 'R4']) {
        path.add(
          await vault.append(
            'room',
            path.lastOrNull,
            path.lastOrNull,
            body.startsWith('T') ? 'user' : 'assistant',
            body,
          ),
        );
      }
      final original = [for (final r in await stored()) Map.of(r)];
      expect(otherBranchEnds(await everything(), await head()), isEmpty);

      // Revise the second user turn: the room appends a sibling under the
      // first reply, then the new reply under that.
      final revised = await vault.append(
        'room',
        path[1],
        path.last,
        'user',
        'T2 revised',
      );
      final answer = await vault.append(
        'room',
        revised,
        revised,
        'assistant',
        'R2 again',
      );
      expect((await vault.history('room', answer)).map((m) => m.body), [
        'T1',
        'R1',
        'T2 revised',
        'R2 again',
      ]);
      expect(otherBranchEnds(await everything(), answer), {path.last: 6});

      // Edit the second reply of the original path: a sibling reply under
      // the same user turn.
      final edited = await vault.append(
        'room',
        path[2],
        answer,
        'assistant',
        'R2 edited',
      );
      expect((await vault.history('room', edited)).map((m) => m.body), [
        'T1',
        'R1',
        'T2',
        'R2 edited',
      ]);
      expect(otherBranchEnds(await everything(), edited), {
        path.last: 5,
        answer: 2,
      });

      // Nothing written before the edits changed, and the original path
      // still reads whole from its last reply.
      final now = {for (final r in await stored()) r['id']: Map.of(r)};
      for (final row in original) {
        expect(now[row['id']], row);
      }
      expect((await vault.history('room', path.last)).map((m) => m.id), path);
      // Opened again, the original path is the chat and the two edits are
      // the other branches.
      expect(otherBranchEnds(await everything(), path.last), {
        answer: 2,
        edited: 1,
      });
      // A cursor in the middle of a path leaves that path's later turns as
      // a branch end too.
      expect(otherBranchEnds(await everything(), path[3])[path.last], 4);
    },
  );

  test('branch distances share ancestors and exclude disconnected cycles', () {
    Message turn(String id, String? parent) => Message(id, parent, 'user', id);
    final messages = [
      turn('leaf', 'shared'),
      turn('other', 'shared'),
      turn('shared', 'root'),
      turn('root', null),
      turn('open', 'root'),
      turn('broken', 'x'),
      turn('x', 'y'),
      turn('y', 'x'),
      turn('also broken', 'y'),
    ];
    expect(otherBranchEnds(messages, 'open'), {'leaf': 2, 'other': 2});
    expect(otherBranchEnds(messages.reversed, 'shared'), {
      'open': 1,
      'leaf': 1,
      'other': 1,
    });
  });

  test('only completed directions leave public prose', () {
    const text = '  Hello (( quiet ))((go\nnow))there ((unfinished ((  ';
    expect(narratorAsides(text), ['quiet', 'go\nnow']);
    expect(
      const Message('x', null, 'user', text).publicText,
      'Hello there ((unfinished ((',
    );
    expect(const Message('x', null, 'assistant', text).publicText, text);
  });

  test(
    'erase and editable export agree about legacy conversation material',
    () async {
      final v = await studio();
      await insertFigure(v, 'room', 'Nell');
      for (final name in [
        'turn-outcome',
        'whatif.private.2',
        'scene.bodies.7',
        'canonical.1',
        'identity',
      ]) {
        await v.db.execute(
          "INSERT INTO assets VALUES(?,'room','legacy record',?,X'61')",
          [name, name],
        );
      }
      final zip = File('${root.path}/legacy.zip');
      await zip.writeAsBytes(await encodeFigure(v, await v.figure('room')));
      expect(
        (await EditableFigure.read(zip.path)).assets.single.name,
        'identity',
      );
      await v.eraseHistory('room');
      expect(
        (await v.db.getAll('SELECT name FROM assets')).single['name'],
        'identity',
      );
    },
  );

  test('an editable Figure carries a transcript only when asked', () async {
    final vault = await studio();
    await insertFigure(vault, 'f1', 'Nell');
    await insertFigure(vault, 'f2', 'Other');
    await vault.append('f2', null, null, 'user', 'OTHERROOM words');
    String? head;
    Future<String> say(
      String role,
      String body, {
      bool directed = false,
    }) async => head = await vault.append(
      'f1',
      head,
      head,
      role,
      body,
      directed: directed,
    );
    final asked = await say('user', 'Where is the brass key?');
    final answered = await say('assistant', 'In the left drawer.');
    // An earlier version of the first reply, on a branch that is not open.
    await vault.append('f1', asked, answered, 'assistant', 'HIDDEN sibling.');
    await vault.db.execute("UPDATE figures SET head=? WHERE id='f1'", [
      answered,
    ]);
    final left = await say('user', 'OMITTED question');
    await say('assistant', 'OMITTED answer');
    await vault.db.execute("INSERT INTO omissions VALUES(?,'f1')", [left]);
    await say('user', 'Open it. ((ASIDE keep it short))');
    await say('assistant', '*She opens it.*\nDone.');
    await say('user', 'The lamp gutters.', directed: true);
    await say('assistant', 'Dark now.');
    await say('user', '((ASIDE only))');
    await say('assistant', 'Fine.');
    await vault.db.execute("INSERT INTO drafts VALUES('f1','DRAFT words')");

    Future<Map<String, String>> export({required bool transcript}) async => {
      for (final f in ZipDecoder().decodeBytes(
        await encodeFigure(
          vault,
          await vault.figure('f1'),
          transcript: transcript,
        ),
      ))
        f.name: utf8.decode(f.content),
    };

    // Unasked, the archive is the card alone and imports as before.
    expect((await export(transcript: false)).keys, ['Keep Figure.yaml']);

    final files = await export(transcript: true);
    expect(files.keys.toSet(), {'Keep Figure.yaml', figureTranscriptName});
    expect(
      files['Keep Figure.yaml'],
      (await export(transcript: false)).values.single,
    );
    final text = files[figureTranscriptName]!;
    expect(
      text.substring(text.indexOf('You:')),
      'You:\nWhere is the brass key?\n\n'
      'Nell:\nIn the left drawer.\n\n'
      '[An exchange left out of future replies is not included.]\n\n'
      'You:\nOpen it.\n\n'
      'Nell:\n*She opens it.*\nDone.\n\n'
      'Director:\nThe lamp gutters.\n\n'
      'Nell:\nDark now.\n\n'
      'Nell:\nFine.\n',
    );
    expect(text, startsWith('Conversation with Nell\nWritten by Keep on '));
    expect(text, contains(': 7 messages. '));
    for (final absent in ['HIDDEN', 'OMITTED', 'ASIDE', 'DRAFT', 'OTHERROOM']) {
      expect(text, isNot(contains(absent)));
    }
    // An attachment is mentioned, not named.
    expect(
      writeTranscript(
        await vault.figure('f1'),
        const [
          Message('m', null, 'user', '', ['SECRETNAME.png']),
        ],
        const {},
        DateTime(2026, 12, 9),
      ),
      allOf(
        contains('Written by Keep on 2026-12-09.'),
        endsWith('You:\n[Attached file not included.]\n'),
        isNot(contains('SECRETNAME')),
      ),
    );

    // Import accepts the file and takes nothing from it.
    final zip = File('${root.path}/nell.zip');
    await zip.writeAsBytes(
      await encodeFigure(vault, await vault.figure('f1'), transcript: true),
    );
    final card = await EditableFigure.read(zip.path);
    expect(card.assets, isEmpty);
    final id = await vault.db.writeTransaction(
      (tx) => card.insert(tx, 'Nell 2'),
    );
    expect((await vault.figure(id)).head, isNull);
    expect(
      await vault.db.getAll('SELECT 1 FROM messages WHERE figure=?', [id]),
      isEmpty,
    );
    expect(
      await vault.db.getAll('SELECT 1 FROM assets WHERE figure=?', [id]),
      isEmpty,
    );

    // A card that lists the transcript as an album file is refused, so the
    // text cannot come in as a source document.
    final listed = Archive()
      ..addFile(
        ArchiveFile.bytes(
          'Keep Figure.yaml',
          utf8.encode(
            writeFigureCard(
              const FigureCard(
                {'name': 'Nell', 'soul': 'You are Nell.'},
                [
                  (
                    file: figureTranscriptName,
                    kind: 'Figure source',
                    name: 'chat',
                    portrait: false,
                  ),
                ],
                {},
              ),
            ),
          ),
        ),
      )
      ..addFile(ArchiveFile.bytes(figureTranscriptName, utf8.encode(text)));
    await zip.writeAsBytes(ZipEncoder().encodeBytes(listed));
    await expectLater(EditableFigure.read(zip.path), throwsFormatException);
    // Any other unlisted file is still refused.
    final stray = ZipDecoder().decodeBytes(
      await encodeFigure(vault, await vault.figure('f1'), transcript: true),
    )..addFile(ArchiveFile.bytes('notes.txt', utf8.encode('x')));
    await zip.writeAsBytes(ZipEncoder().encodeBytes(stray));
    await expectLater(EditableFigure.read(zip.path), throwsFormatException);
  });

  test('a stale revision cannot restore an erased opening message', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final head = await vault.append('room', null, null, 'user', 'Before');
    final original = (await vault.history('room', head)).single;
    final selected = await vault.figure('room');
    await vault.eraseHistory('room');
    final session = Conversation(vault);
    addTearDown(session.dispose);
    await expectLater(
      session.send(selected, text: 'Before again', revise: original),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'reason',
          contains('conversation changed'),
        ),
      ),
    );
    expect(await vault.db.getAll('SELECT id FROM messages'), isEmpty);
  });

  test(
    'edited Figure archives reject unusable lore and temperatures',
    () async {
      final zip = File('${root.path}/edited.zip');
      for (final badLore in [true, false]) {
        final yaml = writeFigureCard(
          FigureCard(
            {
              'name': 'Nell',
              'soul': 'You are Nell.',
              if (badLore) 'lore': 'regex:[ | gate',
            },
            const [],
            {
              'route': const ModelSettings(
                endpoint: 'provider:lab',
                model: 'lab',
                temperature: 0.5,
              ).fields,
            },
          ),
        );
        final archive = Archive()
          ..addFile(
            ArchiveFile.bytes(
              figureCardName,
              utf8.encode(
                badLore
                    ? yaml
                    : yaml.replaceFirst(
                        'temperature: 0.5',
                        'temperature: .nan',
                      ),
              ),
            ),
          );
        await zip.writeAsBytes(ZipEncoder().encodeBytes(archive));
        await expectLater(EditableFigure.read(zip.path), throwsFormatException);
      }
    },
  );

  test('history keeps parent order across a long imported branch', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    // Archive row order and message timestamps need not reflect ancestry.
    await vault.db.execute('''
      WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<4000)
      INSERT INTO messages(id,figure,parent,role,body,created)
      SELECT cast(i AS TEXT),'room',nullif(i-1,0),'user',printf('%0512d',i),4001-i FROM n ORDER BY i DESC
    ''');
    // Repeat passes only measure. Set FIDELITY to collect the timings.
    final passes = Platform.environment.containsKey('FIDELITY') ? 6 : 1;
    final samples = <int>[];
    for (var i = 0; i < passes; i++) {
      final timer = Stopwatch()..start();
      final branch = await vault.history('room', '4000');
      samples.add(timer.elapsedMicroseconds);
      expect(branch.map((m) => m.id), [for (var i = 1; i <= 4000; i++) '$i']);
    }
    // ignore: avoid_print
    print('4000-message history (microseconds, first pass cold): $samples');
  });

  test('oversized album is rejected with the source entry name', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    await vault.db.execute(
      "INSERT INTO assets VALUES('photo','room','photo','large.png',zeroblob(?))",
      [figureEntryLimit + 1],
    );
    final figure = await vault.figure('room');
    // Repeat passes only measure. Set FIDELITY to collect the timings.
    final passes = Platform.environment.containsKey('FIDELITY') ? 5 : 1;
    final samples = <int>[];
    for (var i = 0; i < passes; i++) {
      final timer = Stopwatch()..start();
      await expectLater(
        encodeFigure(vault, figure),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'entry',
            allOf(
              contains('large.png'),
              contains('Never share a vault backup'),
            ),
          ),
        ),
      );
      samples.add(timer.elapsedMicroseconds);
    }
    // ignore: avoid_print
    print(
      'oversized album rejection (microseconds, first pass cold): $samples',
    );
  });

  test('the last allowed ZIP entry survives an editable round trip', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final figure = await vault.figure('room');
    await vault.db.execute('''
      WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<4095)
      INSERT INTO assets SELECT cast(i AS TEXT),'room','Figure source','note '||i,X'61' FROM n
    ''');
    final zip = File('${root.path}/full.zip');
    await zip.writeAsBytes(await encodeFigure(vault, figure));
    final restored = await EditableFigure.read(zip.path);
    expect(restored.assets, hasLength(4095));
    expect(restored.assets.last.name, 'note 4095');
    // The transcript is one more entry than the reader accepts.
    await expectLater(
      encodeFigure(vault, figure, transcript: true),
      throwsStateError,
    );
    await vault.db.execute(
      "INSERT INTO assets VALUES('extra','room','Figure source','extra',X'61')",
    );
    await expectLater(encodeFigure(vault, figure), throwsStateError);
  });

  test(
    'provider throughput counts all elapsed seconds, including a long stall',
    () async {
      final db = (await studio()).db;
      Future<Map<String, dynamic>> snapshot(String provider) async =>
          Map.of(await db.get(requestStatsQuery, [provider]));
      expect((await snapshot('a'))['lifetimeRate'], isNull);
      for (var i = 0; i < 29; i++) {
        await saveRequestStats(db, 'a', 'Completed', 10, 1000000, false, {});
      }
      await saveRequestStats(db, 'a', 'Completed', 10, 31000000, true, {});
      await saveRequestStats(db, 'a', 'Failed', null, 1000000, false, {});
      final full = await snapshot('a');
      expect(full['blockRate'], 300);
      expect(full['elapsed'], 60000000);
      expect(full['blockEstimates'], 1);
      final rates = jsonDecode(full['rates']) as List;
      expect(rates, hasLength(30));
      expect(rates.first, 600);
      expect(rates.last, closeTo(600 / 31, .0001));
      await saveRequestStats(db, 'a', 'Completed', 60, 1000000, false, {
        'n': 31,
      });
      await saveRequestStats(db, 'b', 'Completed', 800, 60000000, false, {});
      await saveRequestStats(db, 'b', 'Cancelled', null, 1000000, false, {
        'n': 2,
      });
      final next = await snapshot('a'), other = await snapshot('b');
      expect(next['blockRate'], 3600);
      expect(next['lifetimeRate'], closeTo(360 * 60 / 61, .0001));
      expect(next['blockEstimates'], 0);
      expect(next['failed'], 1);
      expect(other['lifetimeRate'], 800);
      expect(other['cancelled'], 1);
      expect(jsonDecode(next['detail']), {'n': 31});
      expect(jsonDecode(other['detail']), {'n': 2});
      expect(
        (await db.getAll(requestStatsProviders)).map((r) => r['provider']),
        ['a', 'b'],
      );
    },
  );

  test(
    'rate-only history resets once without changing the Figure or chat',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Nell');
      final head = await vault.append(
        'f1',
        null,
        null,
        'assistant',
        'Still here.',
      );
      final db = vault.db;
      for (final withProvider in [false, true]) {
        await db.execute('DROP TABLE request_stats');
        await db.execute(
          'CREATE TABLE request_stats(id INTEGER PRIMARY KEY,rate REAL${withProvider ? ',provider TEXT' : ''})',
        );
        await db.execute('INSERT INTO request_stats(rate) VALUES(833.4)');
        await openRequestStats(db);
        expect(await db.getAll(requestStatsProviders), isEmpty);
      }
      await saveRequestStats(db, 'a', 'Completed', 6, 3000000, false, {});
      await openRequestStats(db);
      expect((await db.get(requestStatsQuery, ['a']))['lifetimeRate'], 120);
      expect((await vault.figure('f1')).head, head);
      expect((await vault.history('f1', head)).single.body, 'Still here.');
    },
  );

  test('forgetting history drops only the affected room’s receipts', () async {
    final session = Conversation(await studio());
    for (final id in ['f1', 'f2', 'f1']) {
      session.evidence.add(
        Inference(
          'Conversation',
          id,
          'a',
          'https://example.invalid',
          id,
          [],
          null,
        ),
      );
    }
    var changed = false;
    session.addListener(() => changed = true);
    session.forgetHistory({'f1'});
    expect(changed, isTrue);
    expect(session.evidence.single.figure, 'f2');
    session.forgetEvidence();
    expect(session.evidence, isEmpty);
    await session.finish();
  });

  test(
    'throughput excludes hidden output and labels ambiguous counts',
    () async {
      final vault = await studio();
      final record =
          Inference(
              'Conversation',
              'f',
              'a',
              'https://example.invalid',
              '',
              [],
              null,
            )
            ..turnUs = 60000000
            ..beforeWatchMs = 0;
      record.usage = {
        'completion_tokens': 900,
        'completion_tokens_details': {'reasoning_tokens': 840},
      };
      record.completeContent('The ferry is here.', 1000);
      await record.recordStats(vault, 'Completed');
      expect((await vault.db.get(requestStatsQuery, ['a']))['blockRate'], 60);
      record.completeContent('<think>hidden</think>The ferry is here.', 1000);
      await record.recordStats(vault, 'Completed');
      record.usage = {'output_tokens': 900};
      record.completeContent('The ferry is here.', 1000);
      await record.recordStats(vault, 'Completed');
      final stats = await vault.db.get(requestStatsQuery, ['a']);
      expect(jsonDecode(stats['rates']), [60, 6, 6]);
      expect(stats['blockEstimates'], 2);
    },
  );

  test('schema 20 keeps seen thought slots and saved interpretations', () async {
    final previous = await Vault.open();
    await insertFigure(previous, 'f1', 'Nell');
    final head = await previous.append('f1', null, null, 'assistant', 'Hello.');
    await previous.db.execute(
      "INSERT INTO memories(id,figure,kind,body,pinned,sources) VALUES('saved','f1','Figure interpretation','Remembered.',1,?)",
      [
        jsonEncode([head]),
      ],
    );
    await previous.db.writeTransaction(toSchema23);
    await previous.db.execute('ALTER TABLE wandering DROP COLUMN body');
    await previous.db.execute('ALTER TABLE messages DROP COLUMN directed');
    await previous.db.execute('ALTER TABLE figures DROP COLUMN realTime');
    await previous.db.execute('DROP TABLE room_state');
    await previous.db.execute('INSERT INTO wandering VALUES(?,?,?)', [
      'f1',
      head,
      3,
    ]);
    await previous.db.execute(
      "INSERT INTO preferences VALUES('room.option.wandering','on')",
    );
    await previous.db.execute('PRAGMA user_version=20');
    await previous.close();
    final upgraded = await studio();
    expect(await upgraded.db.get('SELECT head,slot,body FROM wandering'), {
      'head': head,
      'slot': 3,
      'body': null,
    });
    expect((await upgraded.memories('f1')).single.body, 'Remembered.');
    expect((await upgraded.history('f1', head)).single.directed, isFalse);
    expect(
      await upgraded.db.getOptional(
        "SELECT 1 FROM preferences WHERE key='room.option.prepareWandering'",
      ),
      isNull,
    );
  });

  test(
    'schema 22 gains the real time switch and still publishes its edits',
    () async {
      final previous = await Vault.open();
      await insertFigure(previous, 'f1', 'Nell');
      await previous.db.writeTransaction((tx) async {
        await track(tx);
        // Return the paired vault to what schema 22 held.
        await toSchema23(tx);
        final current =
            (await tx.get(
                  "SELECT sql FROM sqlite_master WHERE name='sync_figures_UPDATE'",
                ))['sql']
                as String;
        expect(current, contains('shareBirthday,realTime,'));
        await tx.execute('DROP TRIGGER sync_figures_UPDATE');
        await tx.execute('ALTER TABLE figures DROP COLUMN realTime');
        await tx.execute(
          // Equivalent SQL from a writer with different whitespace.
          current
              .replaceFirst('shareBirthday,realTime,', 'shareBirthday ,')
              .replaceFirst('voiceExample,', 'voiceExample ,'),
        );
        await tx.execute('UPDATE sync_rows SET dirty=0');
        await tx.execute('PRAGMA user_version=22');
      });
      await previous.close();
      final upgraded = await studio();
      expect((await upgraded.figure('f1')).realTime, isFalse);
      expect(
        await upgraded.db.get(
          "SELECT v,dirty FROM sync_rows WHERE kind='figures' AND id='f1'",
        ),
        {'v': 1, 'dirty': 0},
      );
      await upgraded.db.execute(
        "UPDATE figures SET realTime='on' WHERE id='f1'",
      );
      expect((await upgraded.figure('f1')).realTime, isTrue);
      expect(
        await upgraded.db.get(
          "SELECT v,dirty FROM sync_rows WHERE kind='figures' AND id='f1'",
        ),
        {'v': 2, 'dirty': 1},
      );
      expect(await upgraded.db.getAll('PRAGMA foreign_key_check'), isEmpty);
      expect(
        (await upgraded.db.get('PRAGMA user_version')).values.first,
        vaultVersion,
      );
    },
  );

  test(
    'schema 23 gains each Figure’s After Dark fields and the Soul model',
    () async {
      final previous = await Vault.open();
      await insertFigure(previous, 'f1', 'Nell');
      await previous.db.writeTransaction((tx) async {
        await track(tx);
        await tx.execute(
          "INSERT INTO preferences VALUES('room.option.afterDarkPrompt','Earlier vault-wide direction.')",
        );
        await tx.execute("DELETE FROM sync_rows WHERE kind='souls'");
        await tx.execute('UPDATE sync_rows SET dirty=0');
        await toSchema23(tx);
      });
      await previous.close();
      final upgraded = await studio();
      expect((await upgraded.figure('f1')).darkBody, '');
      // An After Dark field publishes its edit from a paired vault.
      await upgraded.db.execute(
        "UPDATE figures SET darkBody='Body note.' WHERE id='f1'",
      );
      expect(
        await upgraded.db.get(
          "SELECT v,dirty FROM sync_rows WHERE kind='figures' AND id='f1'",
        ),
        {'v': 2, 'dirty': 1},
      );
      // So does a Soul model selection, the same way a Director's does.
      const soul = ModelSettings(endpoint: 'provider:arliai', model: 'Soul');
      await upgraded.saveModel('f1', soul, role: ModelRole.soul);
      expect((await upgraded.modelFor(ModelRole.soul, 'f1')).model, 'Soul');
      expect((await upgraded.modelFor(ModelRole.soul, 'other')).model, '');
      expect(
        await upgraded.db.get(
          "SELECT figure,gone,dirty FROM sync_rows WHERE kind='souls' AND id='f1'",
        ),
        {'figure': 'f1', 'gone': 0, 'dirty': 1},
      );
      // The vault-wide After Dark prompt is gone with its setting.
      expect(
        await upgraded.db.getOptional(
          "SELECT 1 FROM preferences WHERE key='room.option.afterDarkPrompt'",
        ),
        isNull,
      );
      // A compiled Figure is kept per After Dark mode and leaves with the Figure.
      const compile = SoulCompile(
        mode: 'plain',
        text: 'You are Nell.',
        model: 'Soul',
        basis: 'b',
        size: 'standard',
        at: 1,
      );
      Future<void> save(SoulCompile? next) async {
        final f = await upgraded.figure('f1');
        await upgraded.saveFigure(
          'f1',
          {},
          opened: f,
          compilations: {'plain': (before: f.compiled, after: next)},
        );
      }

      await save(compile);
      await save(compile);
      expect((await upgraded.figure('f1')).compiled?.text, 'You are Nell.');
      expect((await upgraded.figure('f1')).compiled?.edited, isNull);
      // The owner's own wording replaces the model's and keeps what it was
      // compiled from.
      final stale = await upgraded.figure('f1');
      await save(compile.rewritten('You are Nell!', 7));
      await expectLater(
        upgraded.saveFigure(
          'f1',
          {},
          opened: stale,
          compilations: {'plain': (before: stale.compiled, after: null)},
        ),
        throwsStateError,
      );
      final rewritten = (await upgraded.figure('f1')).compiled!;
      expect(
        [rewritten.text, rewritten.model, rewritten.basis, rewritten.edited],
        ['You are Nell!', 'Soul', 'b', 7],
      );
      await save(compile);
      await upgraded.db.execute(
        "UPDATE figures SET afterDark='on' WHERE id='f1'",
      );
      expect((await upgraded.figure('f1')).compiled, isNull);
      await upgraded.db.execute(
        "UPDATE figures SET afterDark='' WHERE id='f1'",
      );
      expect(
        (await upgraded.db.get(
          "SELECT count(*) AS n FROM assets WHERE kind='Soul compile'",
        ))['n'],
        1,
      );
      await save(null);
      expect((await upgraded.figure('f1')).compiled, isNull);
      await save(compile);
      await upgraded.db.execute("DELETE FROM figures WHERE id='f1'");
      expect(
        await upgraded.db.getAll(
          "SELECT 1 FROM assets UNION ALL SELECT 1 FROM souls",
        ),
        isEmpty,
      );
      expect(await upgraded.db.getAll('PRAGMA foreign_key_check'), isEmpty);
      expect(
        (await upgraded.db.get('PRAGMA user_version')).values.first,
        vaultVersion,
      );
    },
  );

  test(
    'latest conversation supplies the first room until this device visits a chat',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'ada', 'Ada');
      await insertFigure(vault, 'nell', 'Nell');
      expect(await vault.lastRoom(vault.db), isNull);
      await vault.append('nell', null, null, 'user', 'The lighthouse is lit.');
      expect(await vault.lastRoom(vault.db), 'nell');
      await vault.rememberRoom('ada');
      expect(await vault.lastRoom(vault.db), 'ada');
      await vault.rememberRoom('removed-room');
      expect(await vault.lastRoom(vault.db), 'ada');
    },
  );

  test('schema 27 gains relation fields and tracks their edits', () async {
    final previous = await Vault.open();
    await insertFigure(previous, 'f1', 'Iris');
    await previous.db.writeTransaction((tx) async {
      await track(tx);
      await tx.execute(
        "UPDATE figures SET revisionDirection='Warm.' WHERE id='f1'",
      );
      await tx.execute('UPDATE sync_rows SET dirty=0');
      await toSchema27(tx);
    });
    await previous.close();
    final upgraded = await Vault.open();
    final f = await upgraded.figure('f1');
    expect(f.revisionDirection, 'Warm.');
    expect(f.fields['heightRelation'], isEmpty);
    expect(f.fields['attractionRelation'], isEmpty);
    await upgraded.saveFigure('f1', {'heightRelation': 'taller'}, opened: f);
    expect((await upgraded.figure('f1')).fields['heightRelation'], 'taller');
    expect(
      (await upgraded.db.get(
        "SELECT dirty FROM sync_rows WHERE kind='figures' AND id='f1'",
      ))['dirty'],
      1,
    );
    await upgraded.close();
    // An upgraded vault opens again without repeating the relation step.
    final reopened = await studio();
    expect((await reopened.figure('f1')).fields['heightRelation'], 'taller');
  });

  test(
    'schema 28 keeps what a paired vault last agreed for each Figure and the profile',
    () async {
      final previous = await Vault.open();
      await insertFigure(previous, 'f1', 'Iris');
      await insertFigure(previous, 'f2', 'Nell');
      await previous.db.writeTransaction((tx) async {
        await tx.execute(
          "INSERT INTO profile(id,name,pronouns,about) VALUES('every','Sam','','Works nights.')",
        );
        await track(tx);
        // f1 and the profile were sent and acknowledged; f2 waits to be sent.
        await tx.execute("UPDATE sync_rows SET dirty=0 WHERE id!='f2'");
        await tx.execute('PRAGMA user_version=28');
      });
      await previous.close();
      final upgraded = await Vault.open();
      Future<Map?> base(String kind, String id) async {
        final row = await upgraded.db.getOptional(
          'SELECT fields FROM sync_bases WHERE kind=? AND id=?',
          [kind, id],
        );
        return row == null ? null : jsonDecode(row['fields']) as Map;
      }

      expect((await base('figures', 'f1'))?['name'], 'Iris');
      expect((await base('figures', 'f1'))?['soul'], 'You are Iris.');
      expect(await base('profile', 'every'), {
        'id': 'every',
        'about': 'Works nights.',
        'name': 'Sam',
        'pronouns': '',
      });
      // A pending edit has no agreed fields to start from.
      expect(await base('figures', 'f2'), isNull);
      expect(
        (await upgraded.db.get('PRAGMA user_version')).values.first,
        vaultVersion,
      );
      // Deleting the Figure deletes its agreed copy with it.
      await upgraded.db.execute("DELETE FROM figures WHERE id='f1'");
      expect(await base('figures', 'f1'), isNull);
      await upgraded.close();
      final reopened = await studio();
      expect(
        (await reopened.db.get('SELECT count(*) AS n FROM sync_bases'))['n'],
        1,
      );
    },
  );

  test(
    'schema 29 gains favorites, which sync and leave with their message',
    () async {
      final previous = await Vault.open();
      await insertFigure(previous, 'f1', 'Iris');
      await previous.db.writeTransaction((tx) async {
        for (final (id, parent) in [
          ('a', null),
          ('b', 'a'),
          ('c', 'b'),
          ('d', 'a'),
        ]) {
          await tx.execute(
            "INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,'f1',?,'user','Hello',?)",
            [id, parent, id.codeUnitAt(0)],
          );
        }
        await tx.execute("UPDATE figures SET head='d' WHERE id='f1'");
        // Paired before the upgrade, which has to create the table before it
        // puts the sync triggers on it.
        await track(tx);
        await tx.executeMultiple(
          'DROP TABLE favorites; DROP TABLE portrait_light; DROP TABLE room_light;',
        );
        await tx.execute('PRAGMA user_version=29');
      });
      await previous.close();
      final vault = await studio();
      Future<List<String>> marked() async => [
        for (final m in await vault.favoriteMessages('f1')) m.id,
      ];
      await vault.setFavorite('f1', 'b', true);
      await vault.setFavorite('f1', 'b', true);
      await vault.setFavorite('f1', 'd', true);
      expect(await marked(), ['d', 'b']);
      // An older branch opens to its own end.
      expect(await vault.branchEnd('f1', 'b'), 'c');
      // With two continuations, the newest one.
      expect(await vault.branchEnd('f1', 'a'), 'd');
      Future<int> waiting() async =>
          (await vault.db.get(
                "SELECT count(*) AS n FROM sync_rows WHERE kind='favorites' AND dirty=1",
              ))['n']
              as int;
      expect(await waiting(), 2);
      await vault.setFavorite('f1', 'd', false);
      expect(await marked(), ['b']);
      await vault.eraseHistory('f1');
      expect(await marked(), isEmpty);
      expect(
        (await vault.db.get('SELECT count(*) AS n FROM favorites'))['n'],
        0,
      );
    },
  );

  test('schema 26 preserves narration and tracks revision direction', () async {
    final previous = await Vault.open();
    await insertFigure(previous, 'f1', 'Iris');
    await previous.db.writeTransaction((tx) async {
      await track(tx);
      await tx.execute(
        "UPDATE figures SET narrationStyle='Close.' WHERE id='f1'",
      );
      await tx.execute('UPDATE sync_rows SET dirty=0');
      await toSchema26(tx);
    });
    await previous.close();
    final upgraded = await studio();
    final f = await upgraded.figure('f1');
    expect(f.narrationStyle, 'Close.');
    expect(f.revisionDirection, isEmpty);
    await upgraded.saveFigure('f1', {
      'revisionDirection': 'Candid.',
    }, opened: f);
    expect((await upgraded.figure('f1')).revisionDirection, 'Candid.');
    expect(
      (await upgraded.db.get(
        "SELECT dirty FROM sync_rows WHERE kind='figures' AND id='f1'",
      ))['dirty'],
      1,
    );
  });

  test('schema 25 keeps directions and tracks narration style edits', () async {
    final previous = await Vault.open();
    await insertFigure(previous, 'f1', 'Iris');
    await previous.db.writeTransaction((tx) async {
      await track(tx);
      await tx.execute("UPDATE figures SET narration='Brief.' WHERE id='f1'");
      await tx.execute('UPDATE sync_rows SET dirty=0');
      await toSchema25(tx);
    });
    await previous.close();
    final upgraded = await studio();
    final f = await upgraded.figure('f1');
    expect(f.narration, 'Brief.');
    expect(f.narrationStyle, isEmpty);
    await upgraded.saveFigure('f1', {'narrationStyle': 'Physical.'}, opened: f);
    expect((await upgraded.figure('f1')).narrationStyle, 'Physical.');
    expect(
      (await upgraded.db.get(
        "SELECT dirty FROM sync_rows WHERE kind='figures' AND id='f1'",
      ))['dirty'],
      1,
    );
  });

  group('What If rooms', () {
    test('legacy rooms get stable names without losing their history', () async {
      final before = await Vault.open();
      await insertFigure(before, 'ada', 'Ada');
      final parent = await before.figure('ada');
      final first = await before.createWhatIf(parent, 'At the desk');
      final second = await before.createWhatIf(parent, 'At the station');
      final head = await before.append(first, null, null, 'user', 'Hello');
      await before.db.execute(
        "UPDATE figures SET scenarioTitle='What if · Ada' WHERE parentFigure='ada'",
      );
      await before.rememberRoom(first);
      await before.close();
      final vault = await studio();
      final group = RoomGroup.from(await vault.figures()).single;
      expect(group.resume.id, first);
      expect(group.rooms.map((r) => r.label), ['Ada', 'What If', 'What If 2']);
      expect((await vault.figure(first)).head, head);
      final third = await vault.createWhatIf(parent, 'On the train');
      expect((await vault.figure(third)).label, 'What If 3');
      await vault.db.execute('DELETE FROM figures WHERE id=?', [
        group.rooms[2].id,
      ]);
      await vault.db.writeTransaction(reconcileRoomNames);
      expect((await vault.figure(third)).label, 'What If 3');
      expect(group.rooms.map((r) => r.id), contains(second));
      final next = await vault.createWhatIf(parent, 'Outside');
      expect((await vault.figure(next)).label, 'What If 4');
    });

    test('rename stays out of identity, snapshots and other rooms', () async {
      final v = await studio();
      await insertFigure(v, 'root', 'Ada');
      final main = await v.figure('root');
      final id = await v.createWhatIf(main, 'Secret premise', title: 'Train');
      final first = await v.figure(id);
      await v.saveFigure(id, {'soul': 'Station master'}, opened: first);
      final sibling = await v.createWhatIf(first, 'At home', title: 'Home');
      expect((await v.figure(sibling)).parentFigure, 'root');
      expect((await v.figure(sibling)).soul, 'Station master');
      expect((await v.figure('root')).soul, main.soul);
      await expectLater(
        v.renameWhatIf(first, '  HOME '),
        throwsFormatException,
      );
      await expectLater(v.renameWhatIf(first, 'Main'), throwsFormatException);
      await expectLater(v.renameWhatIf(first, 'x' * 65), throwsFormatException);
      await v.renameWhatIf(first, '  夜行列車  ');
      await expectLater(v.renameWhatIf(first, 'Stale'), throwsStateError);
      final named = await v.figure(id);
      expect(named.roomCaption, 'Ada · What If — 夜行列車');
      expect(named.scene, 'Secret premise');
      expect(named.name, 'Ada');
      expect(named.fields, isNot(contains('scenarioTitle')));
      await v.renameWhatIf(named, '');
      expect((await v.figure(id)).roomCaption, 'Ada · What If');
      await v.db.execute(
        "UPDATE figures SET scenarioTitle='What If' WHERE id=?",
        [sibling],
      );
      await v.db.writeTransaction(reconcileRoomNames);
      expect(
        RoomGroup.from(await v.figures()).single.rooms.map((r) => r.label),
        ['Ada', 'What If', 'What If 2'],
      );
      final file = File('${root.path}/rooms.keep');
      const pass = 'Three train tickets for #25';
      await exportVault(v, file, pass, pass);
      final restored = await Vault.open(profile: 'restore-123456789abc');
      addTearDown(restored.close);
      await importVault(restored, file, pass);
      expect((await restored.figure(id)).label, (await v.figure(id)).label);
      expect((await restored.figure(sibling)).parentFigure, 'root');
    });
  });

  group('What If detachment', () {
    test('voice selection belongs to the new room after creation', () async {
      final v = await studio();
      await insertFigure(v, 'original', 'Nell');
      await v.db.execute(
        "INSERT INTO preferences VALUES('voice.original','@system')",
      );
      final id = await v.createWhatIf(
        await v.figure('original'),
        'A different evening.',
      );
      await v.db.execute("DELETE FROM preferences WHERE key='voice.original'");
      Future<String?> choice() async => (await v.db.getOptional(
        'SELECT value FROM preferences WHERE key=?',
        ['voice.$id'],
      ))?['value'];
      expect(await choice(), '@system');
      await v.db.execute('DELETE FROM figures WHERE id=?', [id]);
      expect(await choice(), isNull);
    });
    test(
      'last room and directing mode survive reopening and selection changes',
      () async {
        final v = await Vault.open();
        await insertFigure(v, 'first', 'Ada');
        final parent = await v.figure('first');
        final child = await v.createWhatIf(parent, 'Nell is alone.');
        await v.toggleDirecting(parent.id);
        expect((await v.figure(parent.id)).directing, isTrue);
        await v.toggleDirecting(parent.id);
        await v.rememberRoom(child);
        await v.toggleDirecting(child);
        await v.rememberRoom(parent.id);
        await v.rememberRoom(child);
        await v.close();
        final reopened = await studio();
        expect(await reopened.lastRoom(reopened.db), child);
        expect((await reopened.figure(child)).directing, isTrue);
        expect((await reopened.figure(parent.id)).directing, isFalse);
        await reopened.rememberRoom(parent.id);
        await reopened.toggleDirecting(parent.id);
        expect((await reopened.figure(parent.id)).directing, isTrue);
        await reopened.toggleDirecting(parent.id);
        expect((await reopened.figure(parent.id)).directing, isFalse);
        expect((await reopened.figure(child)).directing, isTrue);
        await reopened.db.execute('DELETE FROM figures WHERE id=?', [child]);
        expect(await reopened.lastRoom(reopened.db), parent.id);
      },
    );
    test(
      'a bare parent row delete takes the child room and its messages',
      () async {
        final vault = await studio();
        await insertFigure(vault, 'parent', 'Iris');
        final parent = await vault.figure('parent');
        final childId = await vault.createWhatIf(
          parent,
          'The pane never broke.',
        );
        await vault.append(childId, null, null, 'user', 'Hello?');
        // A pull deletes the row without the UI's own steps.
        await vault.db.execute('DELETE FROM figures WHERE id=?', ['parent']);
        expect(await vault.db.getAll('SELECT id FROM figures'), isEmpty);
        expect(await vault.db.getAll('SELECT id FROM messages'), isEmpty);
        expect(await vault.db.getAll('PRAGMA foreign_key_check'), isEmpty);
      },
    );
  });

  group('stale editor ownership', () {
    test('crop edits merge across variants and reject a stale reset', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Iris');
      await vault.db.execute(
        "INSERT INTO assets VALUES('pic','f1','photo','a',x'01')",
      );
      const desktop = PortraitVariant.desktop,
          mobile = PortraitVariant.mobilePortrait;
      const left = Rect.fromLTRB(0, 0, 0.6, 1),
          right = Rect.fromLTRB(0.4, 0, 1, 1);
      await vault.savePortraitCrops('pic', {desktop: left}, original: {});
      await vault.savePortraitCrops('pic', {mobile: right}, original: {});
      await expectLater(
        vault.savePortraitCrops(
          'pic',
          {mobile: left, desktop: fullPortrait},
          original: {mobile: right, desktop: right},
        ),
        throwsStateError,
      );
      expect(await vault.portraitCrops('pic'), {desktop: left, mobile: right});
    });
    test('a second editor keeps a newer unrelated field', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Iris');
      final original = await vault.figure('f1');
      final opened = original.fields;
      // Another surface updates scene after this editor opened.
      await vault.db.execute(
        "UPDATE figures SET scene='A newer scene.' WHERE id='f1'",
      );
      await expectLater(
        vault.saveFigure('f1', {
          'scene': 'Local scene.',
          'style': 'Rejected',
        }, opened: original),
        throwsStateError,
      );
      expect((await vault.figure('f1')).style, isEmpty);
      // The stale editor saves its own style edit with the opening snapshot.
      await vault.saveFigure('f1', {
        for (final e in opened.entries) e.key: e.value.toString(),
        'style': 'Dry humor.',
      }, opened: original);
      final row = await vault.db.get(
        "SELECT scene,style FROM figures WHERE id='f1'",
      );
      expect(row['scene'], 'A newer scene.');
      expect(row['style'], 'Dry humor.');
    });
    test('a changed soul still blocks the save', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Iris');
      final original = await vault.figure('f1');
      final opened = original.fields;
      await vault.db.execute(
        "UPDATE figures SET soul='Changed identity.' WHERE id='f1'",
      );
      final fields = {
        for (final e in opened.entries) e.key: e.value.toString(),
      };
      // A stale editor that rewrites the identity is blocked.
      await expectLater(
        vault.saveFigure('f1', {
          ...fields,
          'soul': 'My edit.',
        }, opened: original),
        throwsStateError,
      );
      // One that leaves the identity alone saves and keeps the newer text.
      await vault.saveFigure('f1', {
        ...fields,
        'style': 'Dry humor.',
      }, opened: original);
      final row = await vault.db.get('SELECT soul,style FROM figures');
      expect(row['soul'], 'Changed identity.');
      expect(row['style'], 'Dry humor.');
    });
  });

  group('backup round trips', () {
    test(
      'media comparison detects same-length corruption and rolls back',
      () async {
        final source = await studio();
        await insertFigure(source, 'room', 'Nell');
        await source.append(
          'room',
          null,
          null,
          'user',
          'Read this.',
          files: [TurnFile('note.txt', 'text/plain', utf8.encode('ABC'))],
        );
        await source.db.execute(
          "INSERT INTO assets VALUES('p','room','photo','p.png',X'010203')",
        );
        final file = File('${root.path}/media.keepvault');
        const pass = 'Amber light on the water';
        await exportVault(source, file, pass, pass);
        final target = await Vault.open(profile: 'restore-123456789abc');
        addTearDown(target.close);
        for (final table in ['assets', 'attachments']) {
          await target.db.execute(
            """CREATE TRIGGER change_bytes AFTER INSERT ON $table BEGIN
          UPDATE $table SET body=X'030201' WHERE id=NEW.id; END""",
          );
          await expectLater(
            importVault(target, file, pass),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'comparison',
                contains('$table records failed comparison'),
              ),
            ),
          );
          expect(await target.figures(), isEmpty);
          await target.db.execute('DROP TRIGGER change_bytes');
        }
        await importVault(target, file, pass);
        expect((await target.db.get('SELECT body FROM assets'))['body'], [
          1,
          2,
          3,
        ]);
        expect(
          (await target.db.get('SELECT body FROM attachments'))['body'],
          utf8.encode('ABC'),
        );
      },
    );
    test('new export enforces the password standard at the boundary', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Iris');
      final file = File('${root.path}/temp/weak.keepvault');
      await expectLater(
        exportVault(vault, file, 'password', 'password'),
        throwsFormatException,
      );
      expect(await file.exists(), isFalse);
    });
    test(
      'the backup key is the entered text, untrimmed and unnormalized',
      () async {
        final vault = await studio();
        await insertFigure(vault, 'f1', 'Iris');
        const entered = ' Zu\u0308rich harbor nights ';
        final file = File('${root.path}/temp/exact.keepvault');
        await exportVault(vault, file, entered, entered);
        final target = await Vault.open(profile: 'restore-123456789abc');
        addTearDown(target.close);
        for (final other in [entered.trim(), ' Z\u00fcrich harbor nights ']) {
          await expectLater(
            importVault(target, file, other),
            throwsFormatException,
            reason: other,
          );
        }
        await importVault(target, file, entered);
        expect((await target.figure('f1')).name, 'Iris');
      },
    );
    test(
      'editable cards and encrypted backups agree on portable providers',
      () async {
        final source = await studio();
        const portable = ModelSettings(
          endpoint: 'provider:reviewed-3',
          model: 'Public model',
        );
        final restored = await Vault.open(profile: 'restore-123456789abc');
        addTearDown(restored.close);
        for (final entry in [
          ('local', 'https://example.invalid/private'),
          ('prefix', 'provider:reviewed/secret'),
          ('case', 'PROVIDER:reviewed-3'),
          ('empty', ''),
        ]) {
          final (id, endpoint) = entry;
          await insertFigure(source, id, 'Archive $id');
          final custom = ModelSettings(
            endpoint: endpoint,
            pin: 'device-only',
            model: 'Private model',
          );
          await source.saveModel(id, custom);
          await source.saveModel(id, portable);
          await source.saveModel(id, custom);
          await source.saveModel(id, portable, role: ModelRole.director);
          // The real writer produces the bytes the Figure importer will review.
          final cardFile = File('${root.path}/$id.zip');
          await cardFile.writeAsBytes(
            await encodeFigure(source, await source.figure(id)),
          );
          final card = await EditableFigure.read(cardFile.path);
          expect(card.models['director']?.endpoint, portable.endpoint);
          expect(card.models.containsKey('route'), isFalse);
          final selection = card.assets.singleWhere(
            (a) => a.name == 'Imported model selection',
          );
          final model = jsonDecode(utf8.decode(selection.bytes));
          expect(
            [model['model'], model['endpoint'], model['pin']],
            ['Private model', '', ''],
          );
          // Leave one dormant local setting alongside the portable one.
          await source.saveModel(id, portable);
          await source.saveModel(id, custom, role: ModelRole.director);
        }
        final file = File('${root.path}/routes.keepvault');
        const pass = 'silver clocks at noon';
        await exportVault(source, file, pass, pass);
        final archive = sqlite.sqlite3.open(
          file.path,
          mode: sqlite.OpenMode.readOnly,
        );
        try {
          archive.execute("PRAGMA key='$pass'");
          final exported = archive.select(
            'SELECT model,endpoint,pin FROM directors',
          );
          expect(exported, hasLength(4));
          expect(exported, everyElement(privateModel));
          final cached = archive.select(
            "SELECT value FROM preferences WHERE key LIKE 'model.%'",
          );
          expect(cached, hasLength(4));
          expect(
            cached.every(
              (r) => jsonDecode(r['value'])['endpoint'] == portable.endpoint,
            ),
            isTrue,
          );
        } finally {
          archive.close();
        }
        await importVault(restored, file, pass);
        for (final row in await restored.db.getAll(
          'SELECT model,endpoint,pin FROM directors',
        )) {
          expect(row, privateModel);
        }
        final actors = await restored.db.getAll('SELECT endpoint FROM routes');
        expect(actors.map((r) => r['endpoint']), hasLength(4));
        expect(actors.every((r) => r['endpoint'] == portable.endpoint), isTrue);
        final cached = await restored.db.getAll(
          "SELECT key,value FROM preferences WHERE key LIKE 'model.%'",
        );
        expect(cached, hasLength(4));
        expect(
          cached.every(
            (r) => jsonDecode(r['value'])['endpoint'] == portable.endpoint,
          ),
          isTrue,
        );
      },
    );

    test('editable export writes a YAML card and named album files', () async {
      final source = await studio();
      await insertFigure(source, 'f1', 'Iris');
      final columns = Figure(id: '', name: '', soul: '').fields.keys.where(
        (k) =>
            !const {'id', 'name', 'sex', 'replyRules'}.contains(k) &&
            !relationChoices.containsKey(k),
      );
      for (final c in columns) {
        await source.db.execute('UPDATE figures SET $c=? WHERE id=?', [
          '$c first.\n\n  $c "second".\n',
          'f1',
        ]);
      }
      // Sex and the relations accept only their listed values.
      await source.db.execute(
        'UPDATE figures SET replyRules=?, sex=?, heightRelation=?, attractionRelation=? WHERE id=?',
        ['Kettle\npot\nurn', 'female', 'shorter', 'hotter', 'f1'],
      );
      final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
      await source.db.execute(
        "INSERT INTO assets VALUES('p1','f1','photo','portrait-1.png',?)",
        [png],
      );
      await source.db.execute(
        "INSERT INTO assets VALUES('s1','f1','Figure source','notes',?)",
        [utf8.encode('A note.')],
      );
      await source.db.execute("UPDATE figures SET portrait='p1' WHERE id='f1'");
      final zip = File('${root.path}/iris.zip');
      await zip.writeAsBytes(
        await encodeFigure(source, await source.figure('f1')),
      );
      final names = ZipDecoder()
          .decodeBytes(await zip.readAsBytes())
          .files
          .map((f) => f.name)
          .toSet();
      expect(names, {'Keep Figure.yaml', 'photos/0.png', 'photos/1.txt'});

      final card = await EditableFigure.read(zip.path);
      final restored = await Vault.open(profile: 'restore-123456789abc');
      addTearDown(restored.close);
      final id = await restored.db.writeTransaction(
        (tx) => card.insert(tx, 'Iris'),
      );
      final before = (await source.figure('f1')).fields..remove('id');
      final after = (await restored.figure(id)).fields..remove('id');
      expect(after, before);
      final assets = await restored.db.getAll(
        'SELECT kind,name,body FROM assets WHERE figure=? ORDER BY name',
        [id],
      );
      expect(assets.map((a) => [a['kind'], a['name'], a['body']]), [
        ['Figure source', 'notes', utf8.encode('A note.')],
        ['photo', 'portrait-1.png', png],
      ]);
      final portrait = await restored.db.get(
        'SELECT a.name FROM figures f JOIN assets a ON a.id=f.portrait WHERE f.id=?',
        [id],
      );
      expect(portrait['name'], 'portrait-1.png');
    });

    test('an export from the JSON card writer still imports', () async {
      // The pre-YAML writer's layout: a Tavern-style card and numbered files.
      final png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 9]);
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('photos/0', png))
        ..addFile(
          ArchiveFile.bytes(
            'Keep Figure.json',
            utf8.encode(
              const JsonEncoder.withIndent('  ').convert({
                'spec': 'chara_card_v2',
                'spec_version': '2.0',
                'data': {
                  'name': 'Tamsin',
                  'description': 'You are Tamsin.\n\nYou paint.',
                  'extensions': {
                    'keep': {
                      'sex': 'female',
                      'knowledge': '- Tamsin knows.',
                      'replyRules': 'Rain\nwarm drizzle',
                      'partner': 'Sam',
                      'photos': [
                        {
                          'path': 'photos/0',
                          'kind': 'photo',
                          'name': 'tamsin.png',
                          'portrait': true,
                        },
                      ],
                      'route': {
                        'model': 'Gemma',
                        'endpoint': 'provider:arliai',
                        'pin': 'vision',
                        'effort': 'default',
                        'budget': 4200,
                        'capacity': 262144,
                        'temperature': 1.1,
                      },
                    },
                  },
                },
              }),
            ),
          ),
        );
      final zip = File('${root.path}/tamsin.zip');
      await zip.writeAsBytes(ZipEncoder().encodeBytes(archive));
      final card = await EditableFigure.read(zip.path);
      expect(card.name, 'Tamsin');
      expect(card.soul, 'You are Tamsin.\n\nYou paint.');
      expect(card.fields['knowledge'], '- Tamsin knows.');
      expect(card.fields['replyRules'], 'Rain\nwarm drizzle');
      expect(card.fields['partner'], 'Sam');
      expect(card.models['route']?.temperature, 1.1);
      expect(card.assets.single.bytes, png);
      expect(card.assets.single.portrait, isTrue);
    });

    test('export and restore round trip with a strong passphrase', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Iris');
      final head = await vault.append(
        'f1',
        null,
        null,
        'user',
        'Round trip message.',
        directed: true,
      );
      await vault.db.execute(
        "INSERT INTO drafts VALUES('f1','Unsent wording')",
      );
      await vault.db.execute(
        "INSERT INTO preferences VALUES('room.option.prepareWandering','on')",
      );
      await vault.db.execute(
        "INSERT INTO preferences VALUES('room.option.checkUpdates','on'),('room.option.readReplies','on'),('room.option.refinement','full')",
      );
      await vault.db.execute('INSERT INTO wandering VALUES(?,?,?,?)', [
        'f1',
        head,
        1,
        'Only on this device.',
      ]);
      await vault.db.execute(
        "UPDATE figures SET realTime='on',narrationStyle='Close detail.',revisionDirection='Warm.' WHERE id='f1'",
      );
      await vault.db.execute(
        "INSERT INTO memories(id,figure,kind,body,pinned,learnedAt,eventDate) VALUES('m','f1','Observed event','Moved',0,123456,'2024-03-09')",
      );
      final file = File('${root.path}/temp/strong.keepvault');
      await exportVault(
        vault,
        file,
        'greenhouse glass pane',
        'greenhouse glass pane',
      );
      expect(await file.exists(), isTrue);
      final destination = await Vault.open(profile: 'restore-123456789abc');
      await importVault(destination, file, 'greenhouse glass pane');
      await destination.markRestored();
      await secure.write(
        key: Vault.activeProfileKey,
        value: destination.profile,
      );
      await destination.close();
      final reopened = await Vault.active();
      addTearDown(reopened.close);
      expect((await reopened.figure('f1')).head, head);
      expect((await reopened.figure('f1')).realTime, isTrue);
      expect((await reopened.history('f1', head)).single.directed, isTrue);
      expect((await reopened.db.get('SELECT slot,body FROM wandering')), {
        'slot': 1,
        'body': null,
      });
      expect(
        await reopened.db.getOptional(
          "SELECT 1 FROM preferences WHERE key IN ('room.option.prepareWandering','room.option.checkUpdates','room.option.readReplies','room.option.refinement')",
        ),
        isNull,
      );
      expect(
        (await reopened.history('f1', head)).single.body,
        'Round trip message.',
      );
      expect(
        (await reopened.db.get('SELECT body FROM drafts'))['body'],
        'Unsent wording',
      );
      expect(
        (await reopened.db.get('PRAGMA user_version')).values.first,
        vaultVersion,
      );
      final restoredMemory = (await reopened.memories('f1')).single;
      expect((await reopened.figure('f1')).narrationStyle, 'Close detail.');
      expect((await reopened.figure('f1')).revisionDirection, 'Warm.');
      expect(restoredMemory.learnedAt, 123456);
      expect(restoredMemory.eventDate, '2024-03-09');
      // An archive 21 has no real time column, no After Dark fields and no
      // Soul model table. Its Figures restore with the switch off, the fields
      // empty and no Soul model chosen.
      final archive = sqlite.sqlite3.open(file.path);
      try {
        archive.execute("PRAGMA key='greenhouse glass pane'");
        for (final column in [
          'realTime',
          'narrationStyle',
          'revisionDirection',
          ...afterDarkColumns,
        ]) {
          archive.execute('ALTER TABLE figures DROP COLUMN $column');
        }
        archive.execute('DROP TABLE souls');
        archive.execute('ALTER TABLE memories DROP COLUMN eventDate');
        archive.execute('ALTER TABLE memories DROP COLUMN learnedAt');
        archive.execute('PRAGMA user_version=21');
      } finally {
        archive.close();
      }
      final older = await Vault.open(profile: 'restore-223456789abc');
      addTearDown(older.close);
      await importVault(older, file, 'greenhouse glass pane');
      expect((await older.memories('f1')).single.learnedAt, isNull);
      expect((await older.memories('f1')).single.eventDate, isNull);
      expect((await older.figure('f1')).name, 'Iris');
      expect((await older.figure('f1')).realTime, isFalse);
      expect((await older.figure('f1')).narrationStyle, isEmpty);
      expect((await older.figure('f1')).revisionDirection, isEmpty);
      expect((await older.figure('f1')).darkBody, '');
      expect(await older.db.getAll('SELECT 1 FROM souls'), isEmpty);
      // Archive 19 had no application id and kept a Figure's settled identity
      // and its two portrayals apart from the Soul. The identity becomes the
      // Soul, and the texts it replaces stay as Figure documents.
      final oldest = sqlite.sqlite3.open(file.path);
      try {
        oldest.execute("PRAGMA key='greenhouse glass pane'");
        for (final column in relationChoices.keys) {
          oldest.execute('ALTER TABLE figures DROP COLUMN $column');
        }
        for (final change in [
          'ALTER TABLE messages DROP COLUMN directed',
          'DROP TABLE favorites',
          "ALTER TABLE figures ADD COLUMN portrayal TEXT DEFAULT 'Tall.'",
          "ALTER TABLE figures ADD COLUMN activePortrayal TEXT DEFAULT ''",
          "CREATE TABLE identities AS SELECT id,'Settled soul.' AS body FROM figures",
          'PRAGMA application_id=0',
          'PRAGMA user_version=19',
        ]) {
          oldest.execute(change);
        }
      } finally {
        oldest.close();
      }
      final first = await Vault.open(profile: 'restore-323456789abc');
      addTearDown(first.close);
      await importVault(first, file, 'greenhouse glass pane');
      expect((await first.figure('f1')).soul, 'Settled soul.');
      final said = (await first.history('f1', head)).single;
      expect(said.body, 'Round trip message.');
      expect(said.directed, isFalse);
      expect(
        [
          for (final row in await first.db.getAll(
            "SELECT name,CAST(body AS TEXT) AS body FROM assets WHERE figure='f1' AND kind='Figure source' ORDER BY name",
          ))
            (row['name'], row['body']),
        ],
        [('Earlier Soul', 'You are Iris.'), ('portrayal', 'Tall.')],
      );
    });
  });

  Map<String, dynamic> providerRow(String id, String key, {Object? endpoint}) =>
      {
        'config': {
          'version': 1,
          'id': id,
          'name': 'Provider $id',
          'endpoint': endpoint ?? 'https://api.example.com/v1/chat/completions',
          'researched': '2026-12-09',
          'sources': ['https://example.com/docs'],
          'protocol': 'chat-completions',
          'auth': 'bearer',
          'stream': 'sse',
          'parameters': ['max_tokens'],
        },
        'key': key,
        'context': 32000,
        'parallel': null,
        'permissive': true,
      };

  group('providers sent from another device', () {
    test('this device adds the ones it lacks and keeps its own', () async {
      final own = ProviderAccount.sent({
        'north': providerRow('north', 'own-key'),
      });
      await ProviderAccount.adopt(own);
      // What the sending device seals is exactly what it has saved.
      final carried = await ProviderAccount.transferable();
      expect(carried['north']['key'], 'own-key');
      expect(carried['north']['permissive'], isTrue);

      final result = await ProviderAccount.adopt(
        ProviderAccount.sent(
          jsonDecode(
                jsonEncode({
                  'north': providerRow('north', 'sent-key'),
                  'south': providerRow('south', 'south-key'),
                }),
              )
              as Map<String, dynamic>,
        ),
      );
      expect(result.added, ['Provider south']);
      expect(result.kept, ['Provider north']);
      final saved = {
        for (final a in await ProviderAccount.all()) a.config.id: a,
      };
      expect(saved['north']!.key, 'own-key');
      expect(saved['south']!.key, 'south-key');
      expect(saved['south']!.context, 32000);
      expect(saved['south']!.permissive, isTrue);
    });

    test('a row that is not a provider connection is refused whole', () {
      for (final bad in <Map<String, dynamic>>[
        {'south': providerRow('north', 'k')},
        {'south': providerRow('south', 'k', endpoint: 'http://example.com/v1')},
        {'south': providerRow('south', 'k\nInjected: header')},
        {
          'south': {...providerRow('south', 'k'), 'context': 'many'},
        },
        {
          'south': {...providerRow('south', 'k'), 'key': 7},
        },
        {'south': 'provider'},
        {
          'south': {
            ...providerRow('south', 'k'),
            'config': {
              ...providerRow('south', 'k')['config'] as Map,
              'headers': {},
            },
          },
        },
      ]) {
        expect(
          () => ProviderAccount.sent(bad),
          throwsFormatException,
          reason: '$bad',
        );
      }
    });
  });

  if (Platform.isWindows) {
    test(
      'Stop completes only active system speech and drops queued text',
      () async {
        final vault = await studio();
        await insertFigure(vault, 'f1', 'Nell');
        await vault.db.execute(
          "INSERT INTO preferences VALUES('room.option.speechRate','1.25')",
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        const channel = MethodChannel('flutter_tts');
        final started = Completer<void>(), ended = Completer<int>();
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          switch (call.method) {
            case 'getVoices':
              return [
                {'name': 'Local', 'locale': 'en-US'},
              ];
            case 'setSpeechRate':
              expect(call.arguments, .75);
            case 'speak':
              started.complete();
              return ended.future;
            case 'stop':
              ended.complete(1);
          }
          return 1;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final voice = Voice();
        final first = voice.readAloud(vault, 'f1', 'First');
        final second = voice.readAloud(vault, 'f1', 'Second');
        await started.future;
        expect(voice.active.value, isTrue);
        await voice.stop();
        await Future.wait([first, second]);
        expect(voice.active.value, isFalse);
        await voice.dispose();
        expect(calls.where((c) => c == 'stop' || c == 'speak'), [
          'speak',
          'stop',
        ]);
      },
    );
  }

  group('voice sample replacement', () {
    test(
      'two saves leave exactly one sample and clear the shadowing pref',
      () async {
        final vault = await studio();
        await insertFigure(vault, 'f1', 'Iris');
        await vault.db.execute(
          "INSERT INTO preferences VALUES('voice.f1','@system')",
        );
        final pcm = VoiceSample(16000, Uint8List(64000));
        await pcm.save(vault, 'f1');
        await VoiceSample(24000, Uint8List(96000)).save(vault, 'f1');
        final rows = await vault.db.getAll(
          "SELECT id,name FROM assets WHERE figure='f1' AND kind='voice sample'",
        );
        expect(rows.length, 1);
        expect(rows.single['id'], 'voice-f1');
        expect(rows.single['name'], '24000 Hz PCM');
        expect(
          await vault.db.getOptional(
            "SELECT value FROM preferences WHERE key='voice.f1'",
          ),
          isNull,
        );
        final saved = (await FigureVoice.load(vault, 'f1')).sample;
        expect(saved!.rate, 24000);
        expect(saved.pcm.length, 96000);
      },
    );
  });

  test('two compiled rows of one mode read as the same one', () async {
    final vault = await studio();
    await insertFigure(vault, 'f1', 'Nell');
    // Inserted against id order, as a paired device's row arrives after the
    // local one. Both devices must show and send the same text.
    for (final (id, text) in [('b', 'From b.'), ('a', 'From a.')]) {
      await vault.db.execute(
        "INSERT INTO assets VALUES(?,'f1','Soul compile','plain',?)",
        [
          id,
          utf8.encode(
            jsonEncode({
              'text': text,
              'model': 'Soul',
              'basis': 'b',
              'size': 'standard',
              'at': 1,
            }),
          ),
        ],
      );
    }
    expect((await vault.figure('f1')).compiled?.text, 'From a.');
  });

  for (final profile in ['studio', 'restore-123456789abc']) {
    test('a truncated $profile cannot become a new empty vault', () async {
      final next = await Vault.open(profile: profile);
      await insertFigure(next, 'f1', 'Nell');
      if (profile != 'studio') await next.markRestored();
      await next.activate();
      await next.close();
      final file = File('${root.path}/support/vaults/$profile/vault.sqlite');
      final intact = await file.readAsBytes();
      await file.writeAsBytes([]);
      await expectLater(
        Vault.active().then((v) => v.close()),
        throwsStateError,
      );
      expect(await file.length(), 0);
      await file.writeAsBytes(intact);
      final recovered = await Vault.active();
      addTearDown(recovered.close);
      expect((await recovered.figure('f1')).name, 'Nell');
    });
  }
  test('a saved restore whose folder is gone says so', () async {
    await expectLater(
      Vault.open(profile: 'restore-123456789abc', savedRestore: true),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('no longer available'),
        ),
      ),
    );
  });

  test('a null head before erase does not own the next empty room', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final before = await vault.figure('room');
    await vault.eraseHistory('room');
    await expectLater(
      vault.append(
        'room',
        null,
        before.head,
        'user',
        'Late',
        generation: before.historyGeneration,
      ),
      throwsStateError,
    );
    expect(await vault.db.getAll('SELECT id FROM messages'), isEmpty);
  });

  group('unsay', () {
    test('a failed draft write rolls back the withdrawal', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Nell');
      final head = await vault.append('f1', null, null, 'user', 'Keep me');
      await vault.db.execute(
        'CREATE TRIGGER fail_save BEFORE INSERT ON drafts '
        "BEGIN SELECT RAISE(ABORT,'draft unavailable'); END",
      );
      await expectLater(
        vault.unsay('f1', head, draft: 'Next'),
        throwsA(predicate((e) => e.toString().contains('draft unavailable'))),
      );
      expect((await vault.figure('f1')).head, head);
      expect((await vault.history('f1', head)).single.body, 'Keep me');
    });
    test('returns text and files and moves the head to the parent', () async {
      final vault = await studio();
      await insertFigure(vault, 'f1', 'Iris');
      final first = await vault.append('f1', null, null, 'user', 'First.');
      final second = await vault.append(
        'f1',
        first,
        first,
        'user',
        'Withdraw me.',
        files: [TurnFile('note.txt', 'text/plain', utf8.encode('Attached.'))],
      );
      final withdrawn = await vault.unsay('f1', second, draft: 'Next');
      expect(
        (await vault.db.get(
          "SELECT body FROM drafts WHERE figure='f1'",
        ))['body'],
        'Withdraw me. Next',
      );
      expect(withdrawn!.text, 'Withdraw me.');
      expect(withdrawn.files.map((f) => [f.name, f.mime, f.bytes]), [
        ['note.txt', 'text/plain', utf8.encode('Attached.')],
      ]);
      expect(await vault.db.getAll('SELECT 1 FROM attachments'), isEmpty);
      expect(
        (await vault.db.get("SELECT head FROM figures WHERE id='f1'"))['head'],
        first,
      );
      expect(
        await vault.db.getOptional('SELECT id FROM messages WHERE id=?', [
          second,
        ]),
        isNull,
      );
    });
  });
  Future<void> seedMemory(Vault vault) async {
    await insertFigure(vault, 'dates', 'Nell');
    await vault.saveMemory(
      'dates',
      kind: 'Observed event',
      body: 'Moved house',
      trigger: '',
      horizon: 'Weekly',
      chapter: '',
      retired: false,
      eventDate: null,
    );
  }

  test('schema 24 keeps memories without guessing dates', () async {
    final previous = await Vault.open();
    await seedMemory(previous);
    await previous.db.writeTransaction(toSchema24);
    await previous.close();
    final current = await Vault.open();
    addTearDown(current.close);
    final memory = (await current.memories('dates')).single;
    expect(memory.body, 'Moved house');
    expect(memory.eventDate, isNull);
    expect(memory.learnedAt, isNull);
  });

  group('room workflows', () {
    // Let SQLite's worker answer and deliver its callbacks to the widget
    // without advancing the fake clock past the composer's draft debounce.
    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() ready,
      String description, {
      Duration step = Duration.zero,
    }) async {
      final elapsed = Stopwatch()..start();
      while (!ready()) {
        if (elapsed.elapsed > const Duration(seconds: 5)) {
          fail('Timed out waiting for $description');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(step);
      }
    }

    Future<T> drain<T>(
      WidgetTester tester,
      Future<T> operation,
      String description,
    ) async {
      var done = false;
      final result = operation.whenComplete(() => done = true);
      await pumpUntil(tester, () => done, description);
      return result;
    }

    testWidgets('What If switching keeps the draft and one gallery card', (
      t,
    ) async {
      final v = (await t.runAsync(Vault.open))!;
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(412, 915);
      addTearDown(t.view.reset);
      Future<void> wait(Finder target) async {
        await pumpUntil(
          t,
          () => target.evaluate().isNotEmpty,
          target.toString(),
          step: const Duration(milliseconds: 30),
        );
        await t.pumpAndSettle();
      }

      Future<void> tap(Finder target) async {
        await wait(target);
        await t.tap(target);
        await t.pump();
      }

      Future<void> omni(String label) async {
        await tap(find.byTooltip('Search Keep'));
        final choice = find.descendant(
          of: find.byType(ListTile),
          matching: find.text(label),
        );
        await wait(choice);
        await t.tap(choice.first);
        await t.pump();
      }

      final input = find.byType(TextField);
      final send = find.byTooltip('Send');
      try {
        await t.runAsync(() => insertFigure(v, 'main', 'Ada'));
        await t.pumpWidget(
          MaterialApp(
            navigatorObservers: [keepNavigation],
            theme: keepTheme(
              KeepPalette.keep,
            ).copyWith(platform: TargetPlatform.android),
            home: KeepStudio(v, (_, _) async {}, (_) {}),
          ),
        );
        await wait(send);
        final position = t.getRect(input);
        await t.enterText(input, 'Main draft');
        await tap(find.byTooltip('Composer menu'));
        await tap(find.text('Create What If'));
        await wait(find.byType(AlertDialog));
        await t.enterText(
          find.descendant(of: find.byType(AlertDialog), matching: input).last,
          'Midnight',
        );
        await tap(find.text('Create'));
        // Search must not receive the room ID meant for the creation dialog.
        expect(keepNavigation.saving, isTrue);
        expect(await keepNavigation.handle('open tools'), startsWith('ERROR'));
        await wait(find.byIcon(Icons.call_split));
        expect(t.getRect(input), position);
        expect(t.widget<TextField>(input).controller!.text, isEmpty);
        await t.enterText(input, 'Other draft');
        await omni('Main');
        await wait(find.text('Main draft'));
        await omni('What If');
        await wait(find.text('Other draft'));
        // The + menu lists the same rooms one level in.
        for (final (room, kept) in [
          ('Main', 'Main draft'),
          ('What If', 'Other draft'),
        ]) {
          await tap(find.byTooltip('Composer menu'));
          // On a phone the rooms replace the menu under a Back row that
          // carries the submenu's name, so the room is the last match.
          for (final label in ['What If', room]) {
            final row = find.widgetWithText(MenuItemButton, label);
            await wait(row);
            await t.tap(row.last);
            await t.pump();
          }
          await wait(find.text(kept));
        }
        // The composer switches After Dark for this room, and the room's menu
        // reading aloud for the vault. Neither touches the draft.
        for (final (menu, label) in [
          ('Composer menu', 'After Dark'),
          ('Conversation actions', 'Read replies aloud'),
        ]) {
          await tap(find.byTooltip(menu));
          await tap(find.widgetWithText(MenuItemButton, label));
        }
        Future<bool> switched() async {
          final rooms = await v.figures();
          final option = await v.db.getOptional(
            "SELECT value FROM preferences WHERE key='room.option.readReplies'",
          );
          return rooms.singleWhere((r) => r.roomLabel != null).afterDark &&
              !rooms.singleWhere((r) => r.roomLabel == null).afterDark &&
              option?['value'] == 'on';
        }

        for (
          var i = 0;
          i < 50 && !await drain(t, switched(), 'switches');
          i++
        ) {
          await t.pump(const Duration(milliseconds: 30));
        }
        expect(await drain(t, switched(), 'switches'), isTrue);
        await wait(find.text('Other draft'));
        await omni('Rename What If');
        await wait(find.byType(AlertDialog));
        await t.enterText(
          find.descendant(of: find.byType(AlertDialog), matching: input),
          'The last train',
        );
        await tap(find.text('Save'));
        await wait(
          find.descendant(
            of: find.byType(TextButton),
            matching: find.text('The last train'),
          ),
        );
        await drain(t, keepNavigation.handle('open figures'), 'gallery');
        await t.pumpAndSettle();
        expect(find.byTooltip('Edit Ada'), findsOneWidget);
        expect(find.textContaining('train'), findsNothing);
        await tap(find.text('Ada').first);
        await wait(find.text('Other draft'));
        // A rename received while Omni is open updates the visible title.
        await tap(find.byTooltip('Search Keep'));
        await wait(find.widgetWithText(ListTile, 'The last train'));
        final room = (await drain(
          t,
          v.figures(),
          'rooms',
        )).singleWhere((r) => r.roomLabel != null);
        await drain(t, v.renameWhatIf(room, 'Arrival'), 'peer edit');
        final dynamic state = t.state(find.byType(KeepStudio));
        await drain(t, state.refresh() as Future<void>, 'peer refresh');
        await wait(find.widgetWithText(ListTile, 'Arrival'));
        await tap(find.widgetWithText(ListTile, 'Delete What If'));
        await tap(find.widgetWithText(FilledButton, 'Delete What If'));
        await wait(find.text('Main draft'));
        expect((await drain(t, v.figures(), 'survivors')).single.id, 'main');
      } finally {
        await t.pumpWidget(const SizedBox());
        await drain(t, v.close(), 'close');
      }
    });

    testWidgets('a known branch is extended and not read again', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'f1', 'Nell');
          final parents = <String, String?>{};
          Future<void> say(String id, String? parent) {
            parents[id] = parent;
            return vault.db.execute(
              "INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,'f1',?,'user',?,0)",
              [id, parent, 'Line $id'],
            );
          }

          // Walked here: a second read would start from the branch the first
          // one left held.
          Future<void> same(String head, List<Message> known) async {
            final expected = <String>[];
            for (String? id = head; id != null; id = parents[id]) {
              expected.insert(0, '$id<${parents[id]}');
            }
            expect(
              [
                for (final m in await vault.history('f1', head, known: known))
                  '${m.id}<${m.parent}',
              ],
              expected,
              reason: 'head $head',
            );
          }

          for (var i = 1; i <= 100; i++) {
            await say('m$i', i == 1 ? null : 'm${i - 1}');
          }
          final known = await vault.history('f1', 'm100');
          expect(known, hasLength(100));
          // Unchanged, a reply, a regeneration, a withdrawal, then an old
          // turn revised far above the end and a second root.
          await same('m100', known);
          await say('m101', 'm100');
          await say('m102', 'm101');
          final longer = await vault.history('f1', 'm102', known: known);
          expect(longer, hasLength(102));
          expect(identical(longer.first, known.first), isTrue);
          expect(identical(longer[99], known[99]), isTrue);
          await same('m102', known);
          await say('again', 'm99');
          await same('again', known);
          await same('m97', known);
          await say('revised', 'm5');
          await say('after', 'revised');
          await same('after', known);
          await say('root', null);
          await same('root', known);
        });
      } finally {
        await drain(tester, vault.close(), 'the vault to close');
      }
    });

    testWidgets('a room opened before returns without a loading frame', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      const names = ['Jessamine', 'Ada', 'Frank'];
      String line(String name) => '$name counts the ferries.';
      const erased = 'Only before the erase.';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);
      try {
        await tester.runAsync(() async {
          for (final name in names) {
            final id = name.toLowerCase();
            await insertFigure(vault, id, name);
            await vault.db.execute(
              "INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,?,NULL,'assistant',?,1)",
              ['$id-1', id, line(name)],
            );
            await vault.db.execute('UPDATE figures SET head=? WHERE id=?', [
              '$id-1',
              id,
            ]);
          }
          await vault.db.execute(
            "INSERT INTO messages(id,figure,parent,role,body,created) VALUES('jessamine-2','jessamine','jessamine-1','user',?,2)",
            [erased],
          );
          await vault.db.execute(
            "UPDATE figures SET head='jessamine-2' WHERE id='jessamine'",
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            navigatorObservers: [keepNavigation],
            theme: keepTheme(
              KeepPalette.keep,
            ).copyWith(platform: TargetPlatform.windows),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        // Each Figure says something different, so the room on screen is
        // known by its words and a stale one cannot pass for the new one.
        Finder portrait(String name) => find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.identifier ==
                  'keep.rail.figure.${name.toLowerCase()}',
        );
        Future<void> open(String name, {required bool seen}) async {
          await pumpUntil(
            tester,
            () => portrait(name).evaluate().isNotEmpty,
            '$name on the rail',
          );
          await tester.tap(portrait(name));
          for (
            var frame = 0;
            frame < 600 && find.text(line(name)).evaluate().isEmpty;
            frame++
          ) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump();
            if (seen) {
              expect(
                find.byType(CircularProgressIndicator),
                findsNothing,
                reason: '$name was opened before',
              );
            }
          }
          expect(find.text(line(name)), findsOneWidget);
          for (final other in names.where((other) => other != name)) {
            expect(find.text(line(other)), findsNothing);
          }
        }

        await open('Jessamine', seen: false);
        expect(find.text(erased), findsOneWidget);
        await open('Ada', seen: false);
        await open('Frank', seen: false);
        await open('Jessamine', seen: true);
        expect(find.text(erased), findsOneWidget);
        await open('Ada', seen: true);
        // What another device or a reply added is there on return.
        await tester.runAsync(() async {
          await vault.db.execute(
            "INSERT INTO messages(id,figure,parent,role,body,created) VALUES('frank-2','frank','frank-1','user','Frank missed the last one.',2)",
          );
          await vault.db.execute(
            "UPDATE figures SET head='frank-2' WHERE id='frank'",
          );
        });
        await open('Frank', seen: true);
        await pumpUntil(
          tester,
          () => find.text('Frank missed the last one.').evaluate().isNotEmpty,
          'the new line',
        );
        // An erased conversation is never shown from memory. Its opening
        // survives the erase and is read again.
        await tester.runAsync(() => vault.eraseHistory('jessamine'));
        await tester.tap(portrait('Jessamine'));
        for (
          var frame = 0;
          frame < 600 && find.text(line('Jessamine')).evaluate().isEmpty;
          frame++
        ) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
          expect(find.text(erased), findsNothing);
        }
        expect(find.text(line('Jessamine')), findsOneWidget);
        expect(find.text(erased), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });

    Future<void> rejectOpeningOnce(
      WidgetTester tester,
      Vault vault,
      String text,
    ) async {
      await tester.runAsync(
        () => vault.db.execute(
          "CREATE TRIGGER refused BEFORE INSERT ON messages BEGIN SELECT RAISE(ABORT,'opening refused'); END",
        ),
      );
      await tester.ensureVisible(find.text('Start conversation'));
      await tester.tap(find.text('Start conversation'));
      await pumpUntil(
        tester,
        () => find.textContaining('opening refused').evaluate().isNotEmpty,
        'write failure',
        step: const Duration(milliseconds: 50),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(text), findsOneWidget);
      await tester.runAsync(() => vault.db.execute('DROP TRIGGER refused'));
    }

    // Read the composed frame. A theme value or a layout rectangle cannot
    // tell us what a shader, clip or image fit actually put on screen.
    Future<Color Function(Offset)> pixels(WidgetTester tester) async {
      await tester.pumpAndSettle();
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('screen')),
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final width = image.width;
          final data = (await image.toByteData())!;
          return (Offset point) {
            final i = 4 * (width * point.dy.floor() + point.dx.floor());
            return Color.fromARGB(
              data.getUint8(i + 3),
              data.getUint8(i),
              data.getUint8(i + 1),
              data.getUint8(i + 2),
            );
          };
        } finally {
          image.dispose();
        }
      }))!;
    }

    testWidgets(
      'Appearance paints the chosen accent and background after restart',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1440, 900);
        addTearDown(tester.view.reset);
        final program = (await tester.runAsync(() async {
          final seed = await Vault.open();
          try {
            await insertFigure(seed, 'room', 'Nell');
          } finally {
            await seed.close();
          }
          await passFirstStart();
          return ui.FragmentProgram.fromAsset('shaders/midnight.frag');
        }))!;
        final send = find.byTooltip('Send');
        Future<void> launch() async {
          await tester.pumpWidget(
            RepaintBoundary(
              key: const ValueKey('screen'),
              child: KeepApp(program),
            ),
          );
          await pumpUntil(tester, () => send.evaluate().isNotEmpty, 'room');
          // Send takes its colour once there is something to send.
          await tester.enterText(find.byType(TextField).first, 'Hello');
        }

        Future<void> close() async {
          final vault = tester
              .widget<KeepStudio>(find.byType(KeepStudio))
              .vault;
          await tester.pumpWidget(const SizedBox());
          await drain(tester, vault.close(), 'close');
        }

        Future<void> checkRoom(
          KeepPalette palette, {
          bool solid = false,
        }) async {
          final sample = await pixels(tester);
          void near(Offset point, Color expected, String what) {
            final pixel = sample(point);
            for (final (got, want) in [
              (pixel.r, expected.r),
              (pixel.g, expected.g),
              (pixel.b, expected.b),
            ]) {
              expect(got, closeTo(want, 2.5 / 255), reason: '$what: $pixel');
            }
          }

          // The glow is the scheme's, at the edge. Where text goes is plain.
          near(
            const Offset(1400, 576),
            solid ? ink : Color.lerp(ink, palette.glow, .57)!,
            'Edge glow',
          );
          near(const Offset(1000, 120), ink, 'Behind the text');
          // Inside the filled circle, outside the arrow.
          expect(
            sample(tester.getCenter(send) + const Offset(15, 0)),
            palette.accent,
            reason: 'Visible Send button',
          );
        }

        await launch();
        try {
          await checkRoom(KeepPalette.keep);
          for (final palette in [
            KeepPalette.fuji,
            KeepPalette.robot,
            KeepPalette.voldemort,
            KeepPalette.electricSheep,
          ]) {
            await drain(
              tester,
              keepNavigation.handle('open settings.appearance'),
              'Appearance',
            );
            await tester.pumpAndSettle();
            Future<void> choose(String label, String key, String value) async {
              final option = find.text(label);
              await tester.ensureVisible(option);
              await tester.pumpAndSettle();
              await tester.tap(option);
              await pumpUntil(
                tester,
                () =>
                    tester
                        .widget<PreferencesPage>(find.byType(PreferencesPage))
                        .values[key] ==
                    value,
                'saved $label',
                step: const Duration(milliseconds: 16),
              );
            }

            await choose(palette.label, 'palette', palette.name);
            final solid = palette == KeepPalette.electricSheep;
            if (solid) await choose('Solid', 'background', 'solid');
            await drain(tester, keepNavigation.handle('back'), 'room');
            await checkRoom(palette, solid: solid);
          }
        } finally {
          await close();
        }
        await launch();
        try {
          await checkRoom(KeepPalette.electricSheep, solid: true);
        } finally {
          await close();
        }
      },
    );

    testWidgets('Figures keeps all four corners of a tall photo after resize', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final vault = (await tester.runAsync(Vault.open))!;
      // The minimum width for a caption makes this card wider than its art.
      final corners = {
        Offset(.2, .04): Color(0xffff0000),
        Offset(.8, .04): Color(0xff00ff00),
        Offset(.2, .96): Color(0xff0000ff),
        Offset(.8, .96): Color(0xffffff00),
      };
      try {
        await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          for (final marker in corners.entries) {
            canvas.drawCircle(
              marker.key.scale(100, 500),
              15,
              Paint()..color = marker.value,
            );
          }
          final picture = recorder.endRecording();
          final image = await picture.toImage(100, 500);
          picture.dispose();
          final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
          image.dispose();
          await vault.saveFigure(
            'room',
            {
              'name': 'Nell',
              'soul': 'A photographer.',
              'partner': 'You',
              'relationship': '',
              'style': '',
            },
            portrait: (name: 'corners.png', bytes: png.buffer.asUint8List()),
          );
        });
        await tester.pumpWidget(
          RepaintBoundary(
            key: const ValueKey('screen'),
            child: MaterialApp(
              theme: keepTheme(KeepPalette.keep),
              navigatorObservers: [keepNavigation],
              home: KeepStudio(vault, (_, _) async {}, (_) {}),
            ),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(TextField).evaluate().isNotEmpty,
          'room',
        );
        await drain(tester, keepNavigation.handle('open figures'), 'gallery');
        await tester.pumpAndSettle();
        final photo = find.byType(RawImage);
        for (final size in [const Size(1440, 900), const Size(700, 600)]) {
          tester.view.physicalSize = size;
          await tester.pump();
          await pumpUntil(
            tester,
            () =>
                tester.widgetList<RawImage>(photo).any((w) => w.image != null),
            'gallery photo',
          );
          final sample = await pixels(tester);
          final frame = tester.getRect(photo);
          for (final marker in corners.entries) {
            final point =
                frame.topLeft + marker.key.scale(frame.width, frame.height);
            expect(
              sample(point),
              marker.value,
              reason: 'Photo corner ${marker.key} at $size',
            );
          }
          expect(frame.size.aspectRatio, closeTo(.2, .001));
        }
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets('a stale diary editor leaves a newer entry intact', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      final session = Conversation(vault);
      final sync = VaultSync(vault);
      try {
        final f = (await tester.runAsync(() async {
          await insertFigure(vault, 'room', 'Nell');
          await vault.db.execute(
            "INSERT INTO diaries(id,figure,body,created) VALUES('entry','room','Before',1700000000000)",
          );
          return vault.figure('room');
        }))!;
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: DiaryPage(session, f, sync),
          ),
        );
        Future<void> tap(String label) async {
          final target = find.text(label);
          await pumpUntil(tester, () => target.evaluate().isNotEmpty, label);
          await tester.ensureVisible(target.last);
          await tester.tap(target.last);
          await tester.pumpAndSettle();
        }

        await tap('Edit entry');
        await tester.enterText(find.byType(TextField), 'My edit');
        await drain(
          tester,
          vault.db.execute("UPDATE diaries SET body='Peer edit'"),
          'peer edit',
        );
        await tap('Save');
        await pumpUntil(
          tester,
          () => find.textContaining('This entry changed').evaluate().isNotEmpty,
          'conflict',
        );
        expect(find.text('My edit'), findsOneWidget);
        await tap('Cancel');
        await tap('Edit entry');
        await tester.enterText(find.byType(TextField), 'Recovered');
        await tap('Delete entry');
        await tap('Cancel');
        expect(find.text('Recovered'), findsOneWidget);
        await drain(
          tester,
          vault.db.execute(
            "CREATE TRIGGER hold BEFORE UPDATE ON diaries BEGIN SELECT RAISE(ABORT, 'storage failure'); END",
          ),
          'block writes',
        );
        await tap('Save');
        await pumpUntil(
          tester,
          () => find.textContaining('storage failure').evaluate().isNotEmpty,
          'write failure',
        );
        expect(find.text('Recovered'), findsOneWidget);
        expect(
          (await drain(
            tester,
            vault.db.get('SELECT body FROM diaries'),
            'read entry',
          ))['body'],
          'Peer edit',
        );
        await drain(
          tester,
          vault.db.execute('DROP TRIGGER hold'),
          'resume writes',
        );
        await tap('Save');
        await pumpUntil(
          tester,
          () => find.byType(TextField).evaluate().isEmpty,
          'close after retry',
          step: const Duration(milliseconds: 40),
        );
        expect(
          (await drain(
            tester,
            vault.db.get('SELECT body FROM diaries'),
            'retry',
          ))['body'],
          'Recovered',
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        session.dispose();
        sync.close();
        await drain(tester, vault.close(), 'vault close');
      }
    });

    testWidgets(
      'Memory says it has no date until dated and again when cleared',
      (tester) async {
        final vault = (await tester.runAsync(Vault.open))!;
        final session = Conversation(vault);
        final sync = VaultSync(vault);
        try {
          final f = (await tester.runAsync(() async {
            await seedMemory(vault);
            return vault.figure('dates');
          }))!;
          final theme = keepTheme(KeepPalette.keep);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: MemoriesPage(vault, f, session, sync),
            ),
          );
          Future<void> waitFor(String label) => pumpUntil(
            tester,
            () => find.textContaining(label).evaluate().isNotEmpty,
            label,
            step: const Duration(milliseconds: 40),
          );
          await waitFor('No date');
          Future<void> tap(Finder target) async {
            await tester.ensureVisible(target);
            await tester.tap(target);
            await tester.pumpAndSettle();
          }

          await tap(find.text('Moved house'));
          await tap(find.text('Weekly').last);
          await tap(find.text('Season').last);
          await tap(find.text('Season').last);
          await tap(find.text('Weekly').last);
          await tap(find.text('Event date · not set'));
          final today = DateTime.now();
          await tap(find.text(today.day.toString()).last);
          await tap(find.text('OK'));
          await tap(find.text('Save'));
          // On the card, not on the button of the editor that is closing.
          await waitFor('Weekly · ${today.toIso8601String().split('T').first}');
          expect(
            (await drain(
              tester,
              vault.memories('dates'),
              'horizon',
            )).single.horizon,
            'Weekly',
          );
          await tester.pumpAndSettle();
          await tap(find.text('Moved house'));
          await tap(find.byTooltip('Clear event date'));
          await tap(find.text('Save'));
          await waitFor('No date');
          await tester.pumpAndSettle();
          await tap(find.text('Moved house'));
          await tester.enterText(
            find.widgetWithText(TextFormField, 'Moved house'),
            'My move',
          );
          await drain(
            tester,
            vault.db.execute("UPDATE memories SET body='Moved abroad'"),
            'concurrent edit',
          );
          await tap(find.text('Save'));
          await waitFor(
            'This memory changed or was deleted. Reopen it to edit.',
          );
          expect(find.text('My move'), findsOneWidget);
          await tap(find.text('Cancel'));
          await waitFor('Moved abroad');
          await tap(find.byTooltip('Delete memory'));
          await drain(
            tester,
            vault.db.execute("UPDATE memories SET body='Returned home'"),
            'edit during deletion',
          );
          await tap(find.text('Delete'));
          await waitFor('No memories yet.');
        } finally {
          await tester.pumpWidget(const SizedBox());
          session.dispose();
          sync.close();
          await drain(tester, vault.close(), 'vault close');
        }
      },
    );

    testWidgets(
      'Profile blocks whole first and third person words until corrected',
      (tester) async {
        final vault = (await tester.runAsync(Vault.open))!;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: keepTheme(KeepPalette.keep),
              home: const Scaffold(),
            ),
          );
          final context = tester.element(find.byType(Scaffold));
          Future<bool> open() => editUserProfile(context, vault);
          final about = find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == 'About you',
          );
          Future<void> ready() async {
            await pumpUntil(
              tester,
              () => about.evaluate().isNotEmpty,
              'profile',
            );
            await tester.pumpAndSettle();
          }

          Future<void> shortcut() async {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.keyS);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
            await tester.pumpAndSettle();
          }

          final save = open();
          await ready();
          final saveButton = find.widgetWithText(FilledButton, 'Save');
          expect(
            tester.widget<TextField>(about).decoration!.hintText,
            contains('second person'),
          );
          for (final word in [
            'I',
            'my',
            'HE',
            'hers',
            'them',
            'theirs',
            'it',
            'ourselves',
          ]) {
            await tester.enterText(about, '($word), she’s here.');
            await tester.pumpAndSettle();
            expect(find.textContaining('Check “$word”'), findsOneWidget);
            expect(tester.widget<FilledButton>(saveButton).onPressed, isNull);
          }
          await tester.enterText(about, 'You’re here. She’s here.');
          await tester.pumpAndSettle();
          expect(find.textContaining('Check “She”'), findsOneWidget);
          await shortcut();
          expect(about, findsOneWidget);
          const valid =
              'You enjoy theater, theme parks and shelter dogs. Your coat is yours.';
          await tester.enterText(about, valid);
          await tester.pumpAndSettle();
          expect(tester.widget<TextField>(about).decoration!.errorText, isNull);
          expect(tester.widget<FilledButton>(saveButton).onPressed, isNotNull);
          await shortcut();
          expect(await drain(tester, save, 'save corrected profile'), isTrue);
          await tester.pumpAndSettle();
          expect((await tester.runAsync(vault.sharedProfile))!['about'], valid);
          final cancel = open();
          await ready();
          await tester.enterText(about, 'You love theatre.');
          await tester.runAsync(
            () =>
                vault.db.execute("UPDATE profile SET about='You love music.'"),
          );
          await shortcut();
          await pumpUntil(
            tester,
            () => find.textContaining('profile changed').evaluate().isNotEmpty,
            'profile conflict',
          );
          expect(
            tester.widget<TextField>(about).controller!.text,
            'You love theatre.',
          );
          await tester.enterText(about, "They're here.");
          await tester.pumpAndSettle();
          expect(find.textContaining('Check “They”'), findsOneWidget);
          await tester.tap(find.text('Cancel'));
          await tester.pumpAndSettle();
          expect(await drain(tester, cancel, 'cancel profile'), isFalse);
          expect(
            (await tester.runAsync(vault.sharedProfile))!['about'],
            'You love music.',
          );
        } finally {
          await drain(tester, vault.close(), 'the vault to close');
        }
      },
    );

    testWidgets(
      'Profile selects and clears sex without guessing from legacy pronouns',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 780);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final vault = (await tester.runAsync(Vault.open))!;
        try {
          await tester.runAsync(() async {
            await insertFigure(vault, 'trial', 'Nell');
            await vault.db.execute(
              "INSERT OR REPLACE INTO profile(id,name,about,pronouns) VALUES('every','Sam','Glazier','he/him')",
            );
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: keepTheme(KeepPalette.keep),
              home: const Scaffold(),
            ),
          );
          final context = tester.element(find.byType(Scaffold));
          Future<void> choose(String? label, String expected) async {
            final save = editUserProfile(context, vault);
            await pumpUntil(
              tester,
              () => find.byTooltip('Male').evaluate().isNotEmpty,
              'profile',
            );
            await tester.pumpAndSettle();
            if (label != null) await tester.tap(find.byTooltip(label));
            await tester.pump();
            await tester.tap(find.text('Save'));
            await tester.pumpAndSettle();
            expect(await drain(tester, save, 'save profile'), isTrue);
            await tester.pumpAndSettle();
            final f = (await tester.runAsync(() => vault.figure('trial')))!;
            expect(f.userName, 'Sam');
            expect(f.about, 'Glazier');
            expect(f.userSex, expected);
          }

          await choose(null, '');
          await choose('Female', 'female');
          await choose('Male', 'male');
          await choose('Male', '');
        } finally {
          await drain(tester, vault.close(), 'the vault to close');
        }
      },
    );

    testWidgets(
      'Mobile opening requires a choice and keeps both drafts editable',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 780);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        String? result;
        var calls = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: Builder(
              builder: (c) => TextButton(
                onPressed: () async {
                  await chooseOpening(
                    c,
                    () => 'Maren',
                    () async {
                      calls++;
                      return 'Generated';
                    },
                    (text) async {
                      result = text;
                    },
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        );
        Future<void> tap(String label) async {
          await tester.ensureVisible(find.text(label));
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        await tap('Open');
        final start = find.widgetWithText(FilledButton, 'Start conversation');
        expect(tester.widget<FilledButton>(start).onPressed, isNull);
        await tap('Write it myself');
        expect(calls, 0);
        await tester.enterText(find.byType(TextField), 'My draft');
        await tester.pumpAndSettle();
        await tap('Draft with Soul Engine');
        expect(find.text('Generated'), findsOneWidget);
        await tester.enterText(find.byType(TextField), 'a' * 751);
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(start).onPressed, isNull);
        await tester.enterText(find.byType(TextField), 'Edited draft');
        await tester.pumpAndSettle();
        await tap('Write it myself');
        expect(find.text('My draft'), findsOneWidget);
        await tap('Review Soul draft');
        await tap('Start conversation');
        expect(calls, 1);
        expect(result, 'Edited draft');
      },
    );

    testWidgets(
      'Figure saves stage overrides and start one compile with the chosen size',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1100, 780);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final vault = (await tester.runAsync(Vault.open))!;
        final calls = <String>[];
        Future<void> show(Finder finder) async {
          await pumpUntil(
            tester,
            () => finder.evaluate().isNotEmpty,
            finder.runtimeType.toString(),
          );
          await tester.pump(const Duration(milliseconds: 400));
        }

        Future<void> tap(String label) async {
          final finder = find.text(label);
          await show(finder);
          await tester.tap(finder.first);
          await tester.pump();
        }

        try {
          const route = ModelSettings(
            endpoint: 'provider:local-test',
            model: 'Default',
          );
          await tester.runAsync(
            () => vault.saveModel(everyFigureId, route, role: ModelRole.soul),
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: keepTheme(
                KeepPalette.keep,
              ).copyWith(platform: TargetPlatform.windows),
              home: KeepStudio(
                vault,
                (_, _) async {},
                (_) {},
                compile: (session, f, route, size, {manuscript}) async {
                  calls.add(size);
                  if (manuscript != null) {
                    expect(manuscript, 'Edited by hand again');
                    expect(f.revisionDirection, 'Dry and direct.');
                    expect(f.soul, 'Maren restores glass.');
                  }
                  return SoulCompile(
                    mode: f.compileMode,
                    text: manuscript == null
                        ? 'Compiled ${f.name}'
                        : 'Revised Maren',
                    model: route.model,
                    basis: 'test',
                    size: size,
                    at: 1,
                  );
                },
              ),
            ),
          );
          await tap('Create a Figure');
          final name = find.byKey(const ValueKey('edit-name'));
          await show(name);
          await tester.enterText(name, 'Maren');
          final story = find.byKey(const ValueKey('edit-soul'));
          final personality = find.byKey(const ValueKey('edit-instincts'));
          final prose = find.byKey(const ValueKey('edit-narrationStyle'));
          for (final field in [story, personality, prose]) {
            final input = tester.widget<TextField>(field);
            expect(input.controller!.text, isEmpty);
            expect(input.decoration!.hintText, isNotEmpty);
          }
          await tester.enterText(prose, 'Follow the changing light.');
          await tester.enterText(story, 'Maren restores glass.');
          await tester.ensureVisible(find.text('Writing a compelling Figure'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Writing a compelling Figure'));
          await tester.pumpAndSettle();
          expect(find.text('Give a habit a past'), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
          expect(
            tester.widget<TextField>(story).controller!.text,
            'Maren restores glass.',
          );
          expect(
            tester.widget<TextField>(personality).controller!.text,
            isEmpty,
          );
          expect(calls, isEmpty);
          await tester.enterText(story, 'a' * 2499);
          await tester.enterText(personality, 'bc');
          await tester.pump();
          await tap('Save');
          expect(find.textContaining('exceeds 2500'), findsOneWidget);
          expect(calls, isEmpty);
          await tester.enterText(story, 'Maren restores glass.');
          await tester.pump();
          await tap('Soul Engine');
          await tap('Light');
          await tap('Save');
          await show(find.text('Write it myself'));
          expect(
            (await drain(tester, vault.figures(), 'check pending')).isEmpty,
            isTrue,
          );
          await tap('Write it myself');
          final opening = find.byKey(const ValueKey('opening-manual'));
          await show(opening);
          const greeting = '*I look up.* "Hello."';
          await tester.enterText(opening, greeting);
          await tester.pump();
          await rejectOpeningOnce(tester, vault, greeting);
          await tap('Start conversation');
          await show(find.byTooltip('Figure editor'));
          await tester.tap(find.byTooltip('Navigation (Ctrl+B)'));
          await tester.pump();
          await show(find.text('Figure editor'));
          await tap('Figure editor');
          await show(name);
          await tap('Soul Engine');
          await show(find.text('Compiled Maren'));
          await show(find.text('Inherited · Default'));
          expect(calls, ['light']);
          final id = (await drain(
            tester,
            vault.figures(),
            'read Figure',
          )).single.id;
          await tester.enterText(
            find.widgetWithText(TextField, 'Compiled Maren'),
            'Edited manually',
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Save & recompile'));
          await tester.pumpAndSettle();
          await tap('Save & recompile');
          await show(find.text('Replace your edits?'));
          await tester.tap(find.text('Cancel').last);
          await tester.pumpAndSettle();
          await tap('Reply rules');
          await tap('Throat-clearing');
          await tester.pumpAndSettle();
          await tap('I’ll only say this once');
          await tap('Save');
          await pumpUntil(
            tester,
            () => find.byType(FigureEditor).evaluate().isEmpty,
            'saved room',
            step: const Duration(milliseconds: 40),
          );
          await show(find.text('Figure editor'));
          final saved = await drain(tester, vault.figure(id), 'manual edit');
          expect(saved.narrationStyle, 'Follow the changing light.');
          expect(saved.replyRules, '@presets(clear,hear,tell,thing,plan)');
          expect(saved.compiled!.text, 'Edited manually');
          expect(saved.compiled!.at, 1);
          final history = await drain(
            tester,
            vault.history(id, saved.head),
            'opening',
          );
          expect(history.single.role, 'assistant');
          expect(history.single.body, greeting);
          expect(history.single.parent, isNull);
          expect(calls, ['light']);
          await tap('Figure editor');
          await show(name);
          await tap('Soul Engine');
          await show(find.text('Edited manually'));
          await show(find.text('Inherited · Default'));
          await tester.enterText(
            find.widgetWithText(TextField, 'Edited manually'),
            'Edited by hand again',
          );
          await tester.enterText(
            find.byKey(const ValueKey('edit-revisionDirection')),
            'Dry and direct.',
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Save & revise'));
          await tester.pumpAndSettle();
          await tap('Save & revise');
          await show(find.text('Revised Maren'));
          final revised = await drain(tester, vault.figure(id), 'revision');
          expect(revised.compiled!.text, 'Revised Maren');
          expect(revised.revisionDirection, 'Dry and direct.');
          expect(revised.soul, saved.soul);
          expect(calls, ['light', 'light']);
          await tap('Save');
          await pumpUntil(
            tester,
            () => find.byType(FigureEditor).evaluate().isEmpty,
            'saved revision',
            step: const Duration(milliseconds: 40),
          );
          await show(find.text('Figure editor'));
          await drain(
            tester,
            vault.saveFigure(
              id,
              {},
              opened: revised,
              models: {
                ModelRole.soul: const ModelSettings(
                  endpoint: 'provider:local-test',
                  model: 'Override',
                ),
              },
            ),
            'override',
          );
          await tap('Figure editor');
          await show(name);
          await tap('Soul Engine');
          await show(find.text('Figure override · Override'));
          await tap('Soul model');
          await tap('Use default');
          await tester.pumpAndSettle();
          await show(find.text('Inherited · Default'));
          expect(
            (await drain(
              tester,
              vault.modelFor(ModelRole.soul, id),
              'uncommitted',
            )).model,
            'Override',
          );
          await tap('Save');
          await pumpUntil(
            tester,
            () => find.byType(FigureEditor).evaluate().isEmpty,
            'room',
            step: const Duration(milliseconds: 40),
          );
          await show(find.byType(DictationButton));
          expect(
            await drain(
              tester,
              vault.followsDefault(ModelRole.soul, id),
              'default',
            ),
            isTrue,
          );
          expect(calls, ['light', 'light']);
          await tester.enterText(find.byType(TextField), 'Draft retained');
          final mic = tester.widget<DictationButton>(
            find.byType(DictationButton),
          );
          await drain(
            tester,
            mic.finish(
              () async => throw StateError('No speech was recognized.'),
            ),
            'dictation failure',
          );
          await tester.pump();
          expect(
            find.textContaining('No speech was recognized.'),
            findsOneWidget,
          );
          await tester.tap(find.byTooltip('Dismiss error'));
          await tester.pump();
          expect(
            find.textContaining('No speech was recognized.'),
            findsNothing,
          );
          expect(find.text('Draft retained'), findsOneWidget);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await drain(tester, vault.close(), 'close');
        }
      },
    );

    testWidgets('memory filters remain visible after the last match disappears', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 760);
      addTearDown(tester.view.reset);
      final vault = (await tester.runAsync(Vault.open))!;
      final session = Conversation(vault);
      final sync = VaultSync(vault);
      try {
        final f = (await tester.runAsync(() async {
          await seedMemory(vault);
          return vault.figure('dates');
        }))!;
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep).copyWith(
              platform: TargetPlatform.android,
              visualDensity: VisualDensity.standard,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(1.6)),
              child: child!,
            ),
            home: MemoriesPage(vault, f, session, sync),
          ),
        );
        Future<void> waitFor(String text) => pumpUntil(
          tester,
          () => find.text(text).evaluate().isNotEmpty,
          text,
          step: const Duration(milliseconds: 30),
        );
        await waitFor('Moved house');
        await tester.tap(find.text('Moved house'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'Móved');
        await tester.pumpAndSettle();
        expect(find.text('Moved house'), findsOneWidget);
        await drain(
          tester,
          vault.db.execute("DELETE FROM memories"),
          'remove last',
        );
        await pumpUntil(
          tester,
          () => find.text('Moved house').evaluate().isEmpty,
          'library changes',
        );
        await drain(
          tester,
          vault.db.execute(
            "INSERT INTO memories(id,figure,body,kind,pinned) VALUES('b','dates','New','Promise',1)",
          ),
          'restore',
        );
        await waitFor('No matching memories.');
        expect(find.text('Móved'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '');
        await waitFor('New');
      } finally {
        await tester.pumpWidget(const SizedBox());
        session.dispose();
        sync.close();
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets(
      'screen addresses open the named settings and Figure sections',
      (tester) async {
        final vault = (await tester.runAsync(Vault.open))!;
        try {
          await tester.runAsync(() => insertFigure(vault, 'room', 'Nell'));
          await tester.pumpWidget(
            MaterialApp(
              theme: keepTheme(KeepPalette.keep),
              navigatorObservers: [keepNavigation],
              home: KeepStudio(vault, (_, _) async {}, (_) {}),
            ),
          );
          await pumpUntil(
            tester,
            () => find.byType(TextField).evaluate().isNotEmpty,
            'room',
          );
          Future<void> go(String request, String expected) async {
            final answer = await drain(
              tester,
              keepNavigation.handle(request),
              request,
            );
            await tester.pumpAndSettle();
            expect(answer, 'OK $expected');
          }

          Future<void> addresses() async {
            final list = (await keepNavigation.handle(
              'list',
            )).split('\n').skip(1);
            expect(list, everyElement(matches(RegExp(r'^[a-z0-9.-]{1,64}$'))));
          }

          await addresses();
          await go('open settings.appearance', 'settings.appearance');
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Side'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Side'));
          await pumpUntil(
            tester,
            () => tester
                .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Side'))
                .selected,
            'side placement',
          );
          await go('back', 'room');
          await tester.pumpAndSettle();
          await go('open settings.appearance', 'settings.appearance');
          expect(find.text('Color scheme'), findsWidgets);
          expect(
            tester
                .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Side'))
                .selected,
            isTrue,
          );
          await go('open settings.vault-sync', 'settings.vault-sync');
          expect(find.text('Local vault'), findsWidgets);
          await go('back', 'room');
          await go('open soul-engine', 'figure.soul-engine');
          await addresses();
          await go('open figure.identity', 'figure.identity');
        } finally {
          await tester.pumpWidget(const SizedBox());
          await drain(tester, vault.close(), 'close');
        }
      },
    );

    testWidgets('resizing during a reply preserves draft, room and Settings', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final stream = Inference(
        'Conversation',
        'room',
        'p',
        'endpoint',
        '',
        [],
        null,
      );
      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'room', 'Nell' * 30);
          await vault.db.execute(
            "INSERT INTO messages(id,figure,parent,role,body,created) VALUES('m','room',NULL,'user','Ready?',1)",
          );
          await vault.db.execute("UPDATE figures SET head='m' WHERE id='room'");
          await vault.rememberRoom('room');
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(
              KeepPalette.keep,
            ).copyWith(platform: TargetPlatform.android),
            navigatorObservers: [keepNavigation],
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byType(TextField).evaluate().isNotEmpty,
          'room',
        );
        final dynamic studio = tester.state(find.byType(KeepStudio));
        final pending = PendingReply('m', null)..inference = stream;
        studio.session.pendingReplies['room'] = pending;
        studio.attached['room'] = <TurnFile>[
          for (var i = 0; i < 3; i++)
            TurnFile(
              '${'manifest' * 20}$i.txt',
              'text/plain',
              utf8.encode('Seat'),
            ),
        ];
        final draft = 'Hold this line.\n' * 10;
        await tester.enterText(find.byType(TextField), draft);
        for (final (w, h, inset) in [
          (360, 780, 0),
          (780, 360, 235),
          (915, 412, 0),
          (412, 915, 0),
        ]) {
          tester.view.physicalSize = Size(w.toDouble(), h.toDouble());
          tester.view.viewInsets = FakeViewPadding(bottom: inset.toDouble());
          stream.appendToken('Another sentence. ' * 12, w);
          await tester.pump(const Duration(milliseconds: 60));
          await tester.pump(const Duration(milliseconds: 60));
          expect(studio.draft.text, draft);
          expect(find.byTooltip('Stop reply'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
        await drain(
          tester,
          keepNavigation.handle('open settings.appearance'),
          'settings',
        );
        tester.view.physicalSize = const Size(1280, 720);
        stream.appendToken('Still here.', 1300);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('Color scheme'), findsWidgets);
        await drain(tester, keepNavigation.handle('back'), 'room');
        await tester.pump(const Duration(milliseconds: 400));
        expect(studio.session.pendingReplies.remove('room'), same(pending));
        expect(studio.draft.text, draft);
        expect(stream.preview, contains('Still here.'));
      } finally {
        await tester.pumpWidget(const SizedBox());
        stream.dispose();
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets('last input before room detaches survives rejected switch', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'a', 'Nell');
          await insertFigure(vault, 'b', 'Ruby');
          await insertFigure(vault, 'c', 'Opal');
          await vault.rememberRoom('a');
          await vault.db.execute(
            "CREATE TRIGGER late BEFORE INSERT ON drafts BEGIN SELECT RAISE(ABORT,'late draft'); END",
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        final field = find.byType(TextField);
        await pumpUntil(tester, () => field.evaluate().isNotEmpty, 'loaded');
        await tester.showKeyboard(field);
        final dynamic studio = tester.state(find.byType(KeepStudio));
        final change = studio.refresh('b') as Future<void>;
        // Let the initial flush settle without painting away the focused field.
        await Future<void>.value();
        await Future<void>.value();
        tester.testTextInput.enterText('last edit');
        await drain(tester, change, 'switch');
        await drain(tester, vault.db.get('SELECT 1'), 'writer');
        expect(studio.current.id, 'a');
        expect(find.text('last edit'), findsOneWidget);
        expect(find.textContaining('late draft'), findsOneWidget);
        await tester.runAsync(() => vault.db.execute('DROP TRIGGER late'));
        final second = studio.refresh('b') as Future<void>;
        studio.refresh('c');
        await drain(
          tester,
          studio.refresh() as Future<void>,
          'selection and refresh',
        );
        await second;
        expect(studio.current.id, 'c');
        expect(find.text('last edit'), findsNothing);
        await drain(tester, studio.refresh('a') as Future<void>, 'return');
        expect(find.text('last edit'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets('desktop close waits for the draft and a failed save can retry', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'f1', 'Nell');
          await insertFigure(vault, 'f2', 'Ruby');
          await vault.rememberRoom('f1');
          await vault.db.execute(
            "CREATE TRIGGER refuse_save BEFORE INSERT ON drafts BEGIN SELECT RAISE(ABORT,'cannot save draft'); END",
          );
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        final composer = find.byType(TextField);
        await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
        await tester.enterText(composer, 'Paper boats');
        Future<AppExitResponse> close() => drain(
          tester,
          tester.binding.handleRequestAppExit(),
          'desktop exit request',
        );
        Future<AppExitResponse> closeAnd(String choice) async {
          final closing = tester.binding.handleRequestAppExit();
          final button = find.text(choice);
          await pumpUntil(tester, () => button.evaluate().isNotEmpty, choice);
          await tester.pump(const Duration(milliseconds: 300));
          await tester.tap(button);
          final answer = await drain(tester, closing, 'answered exit request');
          // The dialog leaves the page.
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 300));
          return answer;
        }

        expect(await closeAnd('Close Keep'), AppExitResponse.exit);
        expect(await closeAnd('Cancel'), AppExitResponse.cancel);
        expect(find.textContaining('cannot save draft'), findsOneWidget);
        final dynamic studio = tester.state(find.byType(KeepStudio));
        await drain(
          tester,
          studio.refresh('f2') as Future<void>,
          'rejected switch',
        );
        expect(studio.current.id, 'f1');
        expect(find.text('Paper boats'), findsOneWidget);
        await tester.runAsync(
          () => vault.db.execute('DROP TRIGGER refuse_save'),
        );
        expect(await close(), AppExitResponse.exit);
        final row = await tester.runAsync(
          () => vault.db.get("SELECT body FROM drafts WHERE figure='f1'"),
        );
        expect(row!['body'], 'Paper boats');
        final change = studio.refresh('f2') as Future<void>;
        // A concurrent sync or reply refresh has no selection of its own.
        await drain(
          tester,
          studio.refresh() as Future<void>,
          'overlapping refresh',
        );
        await change;
        expect(studio.current.id, 'f2');
        expect(find.text('Paper boats'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'vault close');
      }
    });

    testWidgets('model settings leave room for their labels', (t) async {
      final vault = (await t.runAsync(Vault.open))!;
      final config = ProviderConfig.parse(
        File('docs/nanogpt.keep-provider.json').readAsStringSync(),
      );
      await t.runAsync(
        () => ProviderAccount.store(
          config.id,
          ProviderAccount(config, '', null, 1),
        ),
      );
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      try {
        for (final size in [const Size(1000, 800), const Size(360, 740)]) {
          t.view.physicalSize = size;
          await t.pumpWidget(
            MaterialApp(
              theme: keepTheme(KeepPalette.keep),
              home: Scaffold(
                body: ModelEditor(
                  vault,
                  'figure',
                  'Nell · Actor model',
                  ModelSettings(
                    endpoint: config.ref,
                    model: 'xiaomi/mimo-v2.6-flash',
                  ),
                ),
              ),
            ),
          );
          final heading = find.text('Generation');
          await pumpUntil(
            t,
            () => heading.evaluate().isNotEmpty,
            'model editor',
          );
          await t.ensureVisible(find.text('Context'));
          await t.pumpAndSettle();
          Rect field(String name) => t.getRect(
            find.byWidgetPredicate(
              (w) => w is TextField && w.decoration?.labelText == name,
            ),
          );
          final fields = [
            for (final name in ['Temperature', 'Output budget', 'Context'])
              field(name),
          ];
          for (final box in fields) {
            expect(box.top, greaterThan(t.getRect(heading).bottom));
          }
          // Two that share a column keep a gap. Two that share a row line up.
          for (final (i, one) in fields.indexed) {
            for (final other in fields.skip(i + 1)) {
              if (one.top == other.top) {
                expect(one.overlaps(other), isFalse);
              } else {
                expect(other.top - one.bottom, greaterThanOrEqualTo(8));
              }
            }
          }
          await t.pumpWidget(const SizedBox());
        }
      } finally {
        await t.pumpWidget(const SizedBox());
        await drain(t, vault.close(), 'close');
      }
    });

    testWidgets('host reliability actions on a failed room request', (t) async {
      final old = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = old);
      final vault = (await t.runAsync(Vault.open))!;
      final server = (await t.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      server.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = 503;
        await req.response.close();
      });
      try {
        await t.runAsync(() async {
          await insertFigure(vault, 'room', 'Nell');
          await vault.db.execute(
            "INSERT INTO preferences VALUES('profile.birthdate','1990-01-01')",
          );
          final a = ProviderAccount(
            ProviderConfig({
              'version': 1,
              'name': 'Lab',
              'id': 'lab',
              'researched': '2026-12-07',
              'sources': ['https://example.com/docs'],
              'protocol': 'chat-completions',
              'endpoint': 'http://127.0.0.1:${server.port}/v1/chat/completions',
              'stream': 'sse',
              'auth': 'none',
              'parameters': ['max_tokens'],
            }),
            '',
            null,
            1,
          );
          await ProviderAccount.store('lab', a);
          await vault.saveModel(
            'room',
            const ModelSettings(endpoint: 'provider:lab', model: 'test'),
          );
          await configureLimits(vault.db, (
            strikes: 1,
            wait: 12,
            pace: 20,
            hours: 24,
            throughput: 1500,
          ));
        });
        await t.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        await pumpUntil(
          t,
          () => find.byType(TextField).evaluate().isNotEmpty,
          'composer',
        );
        await t.enterText(
          find.byType(TextField).first,
          'Nell, what time is it?',
        );
        await t.pump();
        await t.tap(find.byTooltip('Send'));
        final undo = find.text('Undo');
        await pumpUntil(
          t,
          () => undo.evaluate().isNotEmpty,
          'automatic block',
          step: const Duration(milliseconds: 32),
        );
        expect(find.textContaining('Automatically blocked'), findsOneWidget);
        expect(find.textContaining('127.0.0.1'), findsOneWidget);
        await t.ensureVisible(undo);
        await t.pumpAndSettle();
        await t.tap(undo);
        await pumpUntil(t, () => undo.evaluate().isEmpty, 'undo');
        expect(
          (await drain(t, HostRules.read(vault.db), 'unblocked')).blocks,
          isEmpty,
        );
        await drain(
          t,
          configureLimits(vault.db, (
            strikes: 5,
            wait: 12,
            pace: 20,
            hours: 24,
            throughput: 1500,
          )),
          'change limit',
        );
        await t.tap(find.byTooltip('Retry reply'));
        final block = find.text('Block permanently');
        await pumpUntil(
          t,
          () => block.evaluate().isNotEmpty,
          'manual block',
          step: const Duration(milliseconds: 32),
        );
        await t.ensureVisible(block);
        await t.pumpAndSettle();
        await t.tap(block);
        await t.pumpAndSettle();
        await t.tap(find.text('Only test on lab'));
        await pumpUntil(
          t,
          () => block.evaluate().isEmpty,
          'blocked',
          step: const Duration(milliseconds: 32),
        );
        expect(
          (await drain(
            t,
            HostRules.read(vault.db),
            'blocked',
          )).blocks.values.single.automatic,
          isFalse,
        );
      } finally {
        await t.pumpWidget(const SizedBox());
        await drain(t, server.close(force: true), 'server close');
        await drain(t, vault.close(), 'close');
      }
    });

    testWidgets('host reliability presets and manual block controls', (
      t,
    ) async {
      final vault = (await t.runAsync(Vault.open))!;
      final a = ProviderAccount.sent({
        'lab': providerRow('lab', 'test'),
      }).single;
      try {
        await t.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Column(
                  children: [
                    TextButton(
                      onPressed: () => manageHealth(ctx, vault),
                      child: const Text('Limits'),
                    ),
                    TextButton(
                      onPressed: () => manageRoute(ctx, vault, a, 'test'),
                      child: const Text('Host'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        Future<void> tap(String text) async {
          final f = find.text(text);
          await pumpUntil(
            t,
            () => f.evaluate().isNotEmpty,
            text,
            step: const Duration(milliseconds: 40),
          );
          await t.pumpAndSettle();
          await t.ensureVisible(f.last);
          await t.tap(f.last);
          await t.pump();
          await t.pump(const Duration(milliseconds: 400));
        }

        await tap('Limits');
        await tap('Balanced');
        await tap('Insufferable bastard');
        await tap('Save limits');
        await pumpUntil(
          t,
          () => find.text('Save limits').evaluate().isEmpty,
          'limits saved',
          step: const Duration(milliseconds: 40),
        );
        expect((await drain(t, limits(vault.db), 'read limits')).pace, 100);
        await tap('Host');
        await tap('Block host');
        await tap('Everywhere in this vault');
        await tap('Unblock');
        await pumpUntil(
          t,
          () => find.text('Block host').evaluate().isNotEmpty,
          'unblock',
        );
        expect(
          (await drain(t, HostRules.read(vault.db), 'blocks')).blocks,
          isEmpty,
        );
      } finally {
        await t.pumpWidget(const SizedBox());
        await drain(t, vault.close(), 'close');
      }
    });

    testWidgets('shortlist keeps a newer edit and the unsaved draft', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      const key = 'recommend.Actor.lab';
      final account = ProviderAccount.sent({
        'lab': providerRow('lab', 'test'),
      }).single;
      try {
        await tester.runAsync(
          () => vault.db.execute(
            "INSERT INTO preferences VALUES(?, 'Original')",
            [key],
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: Scaffold(body: ModelPicker(account, vault, ModelRole.actor)),
          ),
        );
        final edit = find.byWidgetPredicate(
          (w) =>
              w is IconButton &&
              w.tooltip == 'Edit Fabulous Five' &&
              w.onPressed != null,
        );
        await pumpUntil(tester, () => edit.evaluate().isNotEmpty, 'list');
        await tester.pumpAndSettle();
        await tester.tap(edit);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Mine');
        await drain(
          tester,
          vault.db.execute("UPDATE preferences SET value='Peer' WHERE key=?", [
            key,
          ]),
          'peer',
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        final row = await drain(
          tester,
          vault.db.writeTransaction(
            (tx) => tx.get('SELECT value FROM preferences WHERE key=?', [key]),
          ),
          'read',
        );
        expect(row['value'], 'Peer');
        expect(find.text('Mine'), findsOneWidget);
        expect(find.textContaining('list changed'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.tap(edit);
        await tester.pumpAndSettle();
        expect(find.text('Peer'), findsOneWidget);
        // The question which device's list stays waits meanwhile.
        await drain(
          tester,
          vault.db.execute('INSERT INTO preferences VALUES(?,?)', [
            '${Vault.waiting}$key',
            'Other',
          ]),
          'question',
        );
        await tester.enterText(find.byType(TextField).last, 'One\nOne\nTwo');
        await tester.tap(find.text('Save'));
        await pumpUntil(
          tester,
          () => find.text('Save').evaluate().isEmpty,
          'saved',
          step: const Duration(milliseconds: 40),
        );
        final saved = await drain(
          tester,
          vault.db.get('SELECT value FROM preferences WHERE key=?', [key]),
          'list after retry',
        );
        expect(saved['value'], 'One\nTwo');
        final waits = await drain(
          tester,
          vault.db.getAll('SELECT key FROM preferences WHERE key=?', [
            '${Vault.waiting}$key',
          ]),
          'question after saving',
        );
        expect(waits, isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });
    testWidgets('hiding flushes the current draft and resume owns one timer', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      final binding = tester.binding;
      final initial = binding.lifecycleState;
      try {
        await tester.runAsync(() => insertFigure(vault, 'f1', 'Nell'));
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        final composer = find.byType(TextField);
        await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
        final dynamic room = tester.state(find.byType(KeepStudio));
        for (var i = 0; i < 3; i++) {
          final timer = room.writingTimer as Timer;
          final text = 'Tide chart 🌊\nPier $i';
          await tester.enterText(composer, text);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
          expect(timer.isActive, isFalse);
          await drain(tester, vault.db.writeLock((_) async {}), 'queued write');
          final row = await drain(
            tester,
            vault.db.get("SELECT body FROM drafts WHERE figure='f1'"),
            'draft before debounce',
          );
          expect(row['body'], text);
          binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
          final next = room.writingTimer as Timer;
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          expect(room.writingTimer, same(next));
          expect(next.isActive, isTrue);
        }
      } finally {
        await tester.pumpWidget(const SizedBox());
        if (initial != null) binding.handleAppLifecycleStateChanged(initial);
        await drain(tester, vault.close(), 'close');
      }
    });

    Future<void> insertRoomPortrait(Vault vault) async {
      await insertFigure(vault, 'f1', 'Nell');
      await vault.db.execute(
        "INSERT INTO assets VALUES('p1','f1','photo','portrait.png',?)",
        [await File('assets/keep-mark.png').readAsBytes()],
      );
      await vault.db.execute("UPDATE figures SET portrait='p1' WHERE id='f1'");
    }

    // The portrait itself, not the small face in the header or the rail.
    final roomImage = find.byElementPredicate(
      (e) =>
          e.widget is RawImage &&
          e.findAncestorWidgetOfExactType<FigureFace>() == null,
    );

    testWidgets('Phone presets scale the same frame and preserve wide crops', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.viewPadding = tester.view.padding = const FakeViewPadding(
        top: 112,
      );
      addTearDown(tester.view.reset);
      try {
        await tester.runAsync(() => insertRoomPortrait(vault));
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(
              KeepPalette.keep,
            ).copyWith(platform: TargetPlatform.android),
            navigatorObservers: [keepNavigation],
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        final image = roomImage;
        await pumpUntil(tester, () => image.evaluate().isNotEmpty, 'portrait');
        final frame = find
            .ancestor(of: image, matching: find.byType(ClipRRect))
            .first;
        Future<void> choose(String label) async {
          final result = await drain(
            tester,
            keepNavigation.handle('open portrait.size'),
            'portrait size',
          );
          expect(result, 'OK portrait.size');
          await tester.pumpAndSettle();
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
        }

        Future<void> measure(double aspect) async {
          for (final (label, width) in [
            ('Compact', 154.88),
            ('Balanced', 239.36),
            ('Large', 352.0),
          ]) {
            await choose(label);
            final bounds = tester.getRect(frame);
            expect(bounds.width, closeTo(width, .01), reason: label);
            expect(bounds.height, closeTo(width / aspect, .01), reason: label);
            expect(bounds.top * 3, closeTo(88, .01));
          }
        }

        const markAspect = 212 / 204;
        await measure(markAspect);
        await drain(
          tester,
          vault.savePortraitCrops('p1', {
            for (final variant in PortraitVariant.values)
              variant: const Rect.fromLTWH(0, 0, 1, .5),
          }, original: {}),
          'save wide crop',
        );
        await pumpUntil(
          tester,
          () => tester.getSize(frame).aspectRatio > 1.9,
          'wide crop',
          step: const Duration(milliseconds: 40),
        );
        await measure(markAspect * 2);
        await choose('Hidden');
        expect(image, findsNothing);
        await choose('Compact');
        expect(tester.getSize(frame).width, closeTo(154.88, .01));
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets(
      'The phone portrait starts under the camera, with its controls beside it',
      (tester) async {
        final vault = (await tester.runAsync(Vault.open))!;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        try {
          await tester.runAsync(() => insertRoomPortrait(vault));
          tester.view.physicalSize = const Size(360, 780);
          await tester.pumpWidget(
            MaterialApp(
              theme: keepTheme(
                KeepPalette.keep,
              ).copyWith(platform: TargetPlatform.android),
              home: KeepStudio(vault, (_, _) async {}, (_) {}),
            ),
          );
          final portrait = roomImage;
          await pumpUntil(
            tester,
            () => portrait.evaluate().isNotEmpty,
            'portrait',
          );
          for (final (size, top, imageTop) in [
            (const Size(360, 780), 37.5, 29.5),
            (const Size(360, 780), 24.0, 22.0),
            (const Size(360, 780), 0.0, 0.0),
            (const Size(780, 360), 24.0, 24.0),
            (const Size(800, 1100), 48.0, 48.0),
            (const Size(360, 780), 48.0, 40.0),
          ]) {
            tester.view.physicalSize = size;
            tester.view.viewPadding = tester.view.padding = FakeViewPadding(
              top: top,
            );
            await tester.pumpAndSettle();
            expect(tester.getTopLeft(portrait).dy, imageTop, reason: '$size');
          }
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await tester.pumpAndSettle();
          expect(portrait, findsNothing);
          expect(
            tester.getTopLeft(find.byIcon(Icons.menu)).dy,
            greaterThanOrEqualTo(48),
          );
          tester.view.resetViewInsets();
          await tester.pumpAndSettle();
          expect(tester.getTopLeft(portrait).dy, 40);
        } finally {
          await tester.pumpWidget(const SizedBox());
          await drain(tester, vault.close(), 'close');
        }
      },
    );

    testWidgets('collapsed Windows rail centers icons and separates tools', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      try {
        await tester.runAsync(() => insertRoomPortrait(vault));
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(
              KeepPalette.keep,
            ).copyWith(platform: TargetPlatform.windows),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        await pumpUntil(
          tester,
          () => find.byTooltip('Figure editor').evaluate().isNotEmpty,
          'collapsed rail',
        );
        expect(find.text('Figure editor'), findsNothing);
        // The rail shows the same Figure's face, decoded once at rail size.
        final face = find
            .descendant(
              of: find.byType(FigureFace),
              matching: find.byType(RawImage),
            )
            .first;
        await pumpUntil(tester, () => face.evaluate().isNotEmpty, 'rail face');
        expect(tester.getSize(face).shortestSide, lessThanOrEqualTo(32));
        final portrait = find.byElementPredicate(
          (e) =>
              e.widget is RawImage &&
              e.findAncestorWidgetOfExactType<FigureFace>() == null,
        );
        expect(portrait, findsOneWidget);
        expect(tester.widget<RawImage>(portrait).image, isNotNull);
        final initial = tester.getRect(portrait);
        await tester.pumpAndSettle();
        expect(tester.getRect(portrait), initial);
        final toggle = find.byTooltip('Navigation (Ctrl+B)');
        await tester.tap(toggle);
        await tester.pump();
        expect(find.text('Figure editor'), findsOneWidget);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        Future<void> toggleByKey() async {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
        }

        await tester.tap(find.byType(EditableText).first);
        await toggleByKey();
        expect(find.text('Figure editor'), findsOneWidget);
        await toggleByKey();
        expect(find.text('Figure editor'), findsNothing);
        final menu = tester.getCenter(find.byIcon(Icons.menu));
        final figures = tester.getCenter(find.byIcon(Icons.people_outline));
        final editor = tester.getCenter(find.byTooltip('Figure editor'));
        expect(menu.dx, figures.dx);
        expect(menu.dx, editor.dx);
        final line = tester
            .widgetList<Divider>(find.byType(Divider))
            .singleWhere((d) {
              final center = tester.getCenter(find.byWidget(d));
              return center.dx == menu.dx &&
                  center.dy > figures.dy &&
                  center.dy < editor.dy;
            });
        expect(line.thickness, greaterThanOrEqualTo(2));
        final surface = keepTheme(
          KeepPalette.keep,
        ).colorScheme.surfaceContainerLow;
        expect(
          (line.color!.computeLuminance() + .05) /
              (surface.computeLuminance() + .05),
          greaterThanOrEqualTo(3),
        );
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(640, 600);
        await tester.pumpAndSettle();
        expect(
          tester.state<ScaffoldState>(find.byType(Scaffold)).hasDrawer,
          isTrue,
        );
        await toggleByKey();
        expect(find.byType(Drawer), findsOneWidget);
        await toggleByKey();
        expect(find.byType(Drawer), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets('an imported opening survives a refused write', (tester) async {
      final vault = (await tester.runAsync(Vault.open))!;
      final session = Conversation(vault);
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: ImportFigurePage(vault, session),
          ),
        );
        final dynamic page = tester.state(find.byType(ImportFigurePage));
        page.figure = EditableFigure(
          Figure(id: 'source', name: 'Nell', soul: 'Baker').fields,
          [],
          {},
        );
        final saving = page.save() as Future<void>;
        await pumpUntil(
          tester,
          () => find.text('Write it myself').evaluate().isNotEmpty,
          'review',
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('Write it myself'));
        await tester.pump(const Duration(milliseconds: 400));
        const text = 'A warm loaf.';
        await tester.enterText(
          find.byKey(const ValueKey('opening-manual')),
          text,
        );
        await tester.pump();
        await rejectOpeningOnce(tester, vault, text);
        expect(await drain(tester, vault.figures(), 'rolled back'), isEmpty);
        await tester.runAsync(() => insertFigure(vault, 'peer', 'Nell'));
        await tester.tap(find.text('Start conversation'));
        await pumpUntil(
          tester,
          () => find.textContaining('That name is taken').evaluate().isNotEmpty,
          'copy conflict',
        );
        expect(find.text(text), findsOneWidget);
        await tester.tap(find.text('Start conversation'));
        await drain(tester, saving, 'commit once');
        final f = (await drain(
          tester,
          vault.figures(),
          'imported',
        )).singleWhere((f) => f.name == 'Nell (copy)');
        expect(
          (await drain(
            tester,
            vault.history(f.id, f.head),
            'root',
          )).single.body,
          text,
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        session.dispose();
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets('An empty legacy room can start with a Figure reply', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      const greeting = 'Did you bring the map?';
      final start = find.text('Write first message as Figure');
      Future<void> tap(Finder target) async {
        await tester.ensureVisible(target);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }

      try {
        await tester.runAsync(() => insertFigure(vault, 'old', 'Nell'));
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        await pumpUntil(
          tester,
          () => start.evaluate().isNotEmpty,
          'empty room',
        );
        await tester.enterText(find.byType(TextField), 'My own draft');
        await tap(start);
        final manual = find.text('Write it myself');
        await pumpUntil(tester, () => manual.evaluate().isNotEmpty, 'choice');
        await tester.pumpAndSettle();
        await tap(manual);
        await tester.enterText(
          find.byKey(const ValueKey('opening-manual')),
          greeting,
        );
        await tester.pumpAndSettle();
        await rejectOpeningOnce(tester, vault, greeting);
        await tester.tap(find.text('Start conversation'));
        await pumpUntil(
          tester,
          () => start.evaluate().isEmpty,
          'opening saved',
          step: const Duration(milliseconds: 40),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'My own draft',
        );
        await tester.runAsync(() async {
          await vault.eraseHistory('old');
          final f = await vault.figure('old');
          final first = (await vault.history(f.id, f.head)).single;
          expect(first.role, 'assistant');
          expect(first.body, greeting);
          expect(first.parent, isNull);
        });
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain(tester, vault.close(), 'close');
      }
    });

    testWidgets('a failed withdrawal preserves a pending draft on reopen', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      const message = 'Withdraw me.';
      const edit = 'Fresh wording for the next turn.';
      const selectDraft = "SELECT body FROM drafts WHERE figure='f1'";
      final unsay = find.byTooltip('Unsay');
      final composer = find.byType(TextField);
      Widget room() => MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: KeepStudio(vault, (_, _) async {}, (_) {}),
      );

      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'f1', 'Nell');
          await vault.append('f1', null, null, 'user', message);
          await vault.db.execute(
            'CREATE TRIGGER refuse_unsay BEFORE DELETE ON messages '
            "BEGIN SELECT RAISE(ABORT, 'injected withdrawal failure'); END",
          );
        });
        await tester.pumpWidget(room());
        await pumpUntil(
          tester,
          () => unsay.evaluate().isNotEmpty,
          'the initial room',
        );
        await tester.enterText(composer, edit);
        expect(
          await tester.runAsync(() => vault.db.getOptional(selectDraft)),
          isNull,
          reason: 'The draft must still be pending when Unsay is pressed.',
        );
        await tester.tap(unsay);
        await pumpUntil(
          tester,
          () => find
              .textContaining('injected withdrawal failure')
              .evaluate()
              .isNotEmpty,
          'the withdrawal error',
        );
        expect(tester.widget<TextField>(composer).controller!.text, edit);

        await tester.pumpWidget(const SizedBox());
        // Read through the writer so this check follows the outgoing room's
        // queued save, even when a concurrent reader could still see old data.
        final stored = await drain(
          tester,
          vault.db.writeTransaction((tx) => tx.getOptional(selectDraft)),
          'the outgoing draft write',
        );
        expect(stored?['body'], edit);
        await tester.pumpWidget(room());
        await pumpUntil(
          tester,
          () => unsay.evaluate().isNotEmpty,
          'the reopened room',
        );
        expect(find.textContaining(message), findsWidgets);
        expect(tester.widget<TextField>(composer).controller!.text, edit);
      } finally {
        await tester.pumpWidget(const SizedBox());
        // Closing the database drains the room's query subscriptions. Keep
        // pumping until they finish, before the widget test's clock stops.
        await drain(tester, vault.close(), 'the vault to close');
      }
    });
  });
}
