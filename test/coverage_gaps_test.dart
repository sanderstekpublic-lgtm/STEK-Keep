import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/backup.dart' show exportVault, importVault;
import 'package:keep/conversation.dart'
    show Conversation, HostBenchmark, Inference;
import 'package:keep/figure_rail.dart';
import 'package:keep/host_health.dart' show HostRules;
import 'package:keep/provider_failure.dart';
import 'package:keep/providers.dart';
import 'package:keep/recollection.dart';
import 'package:keep/reply_rules.dart' show replyRulesFromEditor;
import 'package:keep/reply_swarm.dart';
import 'package:keep/soul_engine.dart' show compileSoul;
import 'package:keep/vault.dart';

import 'support/fakes.dart';
import 'support/room.dart' show useThrowawayVault;

// Behavior that every other test left unexercised: each case here fails when
// the statement or guard it names is disabled.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final (:root, store: _) = useThrowawayVault();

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

  // A loopback chat-completions account that answers every request with a
  // short streamed reply. The bodies it received are returned in order.
  // [hold], when given, runs after a body arrives and before the answer.
  Future<(ProviderAccount, List<String>)> labAccount({
    String reply = 'Hello.',
    Future<void> Function()? hold,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final bodies = <String>[];
    server.listen((req) async {
      bodies.add(await utf8.decoder.bind(req).join());
      await hold?.call();
      final res = req.response;
      res.headers.contentType = ContentType('text', 'event-stream');
      res.write(
        'data: ${jsonEncode({
          'choices': [
            {
              'delta': {'content': reply},
            },
          ],
        })}\n\n',
      );
      res.write('data: {"choices":[{"finish_reason":"stop"}]}\n\n');
      await res.close();
    });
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
      'fictional-lab-credential',
      null,
      1,
    );
    await ProviderAccount.store('lab', account);
    return (account, bodies);
  }

  String promptText(String body) => [
    for (final m in jsonDecode(body)['messages'] as List) m['content'],
  ].join('\n');

  test(
    'erase clears unpinned memories and detaches pinned ones on this device',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final m = await vault.append('room', null, null, 'user', 'Hi');
      for (final (id, kind, pinned) in [
        ('u', 'Observed event', 0),
        ('p', 'Promise', 1),
      ]) {
        await vault.db.execute(
          "INSERT INTO memories(id,figure,kind,body,pinned,sources,learnedAt) VALUES(?,'room',?,'From the chat',?,?,5)",
          [
            id,
            kind,
            pinned,
            jsonEncode([m]),
          ],
        );
      }
      await vault.eraseHistory('room');
      final kept = await vault.memories('room');
      expect(kept.map((m) => m.id), ['p']);
      expect(kept.single.sources, '[]');
      expect(kept.single.learnedAt, isNull);
    },
  );

  test('each erase starts a new router session', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final first = await vault.routerSession('room');
    expect(await vault.routerSession('room'), first);
    await vault.eraseHistory('room');
    final second = await vault.routerSession('room');
    expect(second, isNot(first));
    // The era row exists now, so this erase and a peer's are both updates.
    await vault.eraseHistory('room');
    final third = await vault.routerSession('room');
    expect(third, isNot(second));
    await vault.db.execute(
      "UPDATE eras SET generation='from-a-peer' WHERE id='room'",
    );
    expect(await vault.routerSession('room'), isNot(third));
  });

  test('retired and hypothetical memories stay out of the main room', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    Future<void> save(String figure, String body, {bool retired = false}) =>
        vault.saveMemory(
          figure,
          kind: 'User-authored',
          body: body,
          trigger: '',
          horizon: 'Weekly',
          eventDate: null,
          chapter: '',
          retired: retired,
        );
    Future<void> imagine(
      String figure,
      String id,
      String body,
    ) => vault.db.execute(
      "INSERT INTO memories(id,figure,kind,body,pinned) VALUES(?,?,'Hypothetical',?,1)",
      [id, figure, body],
    );
    Future<List<String>> material(String id) async {
      final f = await vault.figure(id);
      final history = await vault.history(id, f.head);
      final included = await includedHistory(vault, id, history);
      return [for (final m in await actorMaterial(vault, f, included)) m.body];
    }

    await vault.append('room', null, null, 'user', 'How is the kiln?');
    await save('room', 'KEPT kiln');
    await save('room', 'RETIRED kiln', retired: true);
    await imagine('room', 'hypo', 'HYPO kiln');
    final main = await material('room');
    expect(main, contains('KEPT kiln'));
    expect(main, isNot(contains('RETIRED kiln')));
    expect(main, isNot(contains('HYPO kiln')));

    final scene = await vault.createWhatIf(
      await vault.figure('room'),
      'The kiln cracks overnight.',
    );
    final opened = await vault.figure(scene);
    await vault.append(
      scene,
      opened.head,
      opened.head,
      'user',
      'How is the kiln?',
      generation: opened.historyGeneration,
    );
    await imagine(scene, 'scene-hypo', 'HYPO scene kiln');
    expect(await material(scene), contains('HYPO scene kiln'));
  });

  test('a tight context drops the lowest-ranked memories first', () async {
    final vault = await studio();
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    final (_, bodies) = await labAccount();
    final session = Conversation(vault);
    addTearDown(session.finish);
    // 100,000 input tokens after the output reserve, so a quarter of that,
    // 25,000, is the memory allowance. The pin costs a few dozen tokens and
    // each note about 1,700: the pin and fourteen notes fit, the fifteenth
    // does not.
    const route = ModelSettings(
      endpoint: 'provider:lab',
      model: 'test',
      capacity: 120000,
      budget: 20000,
    );
    const question = 'What changed about the kiln booking?';
    for (final (room, name) in [('short', 'Nell'), ('long', 'Edda')]) {
      await insertFigure(vault, room, name);
      await vault.saveModel(room, route);
      await vault.db.execute(
        "INSERT INTO memories(id,figure,kind,body,pinned) VALUES(?,?,'User-authored','PINNED Rook91 is the archive index.',1)",
        ['$room-pin', room],
      );
      for (var i = 1; i <= 15; i++) {
        final n = 'n${'$i'.padLeft(2, '0')}';
        await vault.db.execute(
          "INSERT INTO memories(id,figure,kind,body,pinned) VALUES(?,?,'Established fact',?,0)",
          ['$room-$n', room, 'Kiln booking note $n. ${'pebble ' * 716}'],
        );
      }
    }
    // The allowance, not the context, limits the short room.
    await session.send(await vault.figure('short'), text: question);
    final short = promptText(bodies.single);
    expect(short, contains('Rook91'));
    expect(short, contains('note n14.'));
    expect(short, isNot(contains('note n15.')));

    // About 80,000 tokens of transcript leave room for only some of the
    // fifteen notes. Fitting must give up the last of them, not the pin.
    final first = await vault.append('long', null, null, 'user', 'Hello');
    await vault.append('long', first, first, 'assistant', 'meadow ' * 34286);
    await session.send(await vault.figure('long'), text: question);
    expect(bodies, hasLength(2));
    final long = promptText(bodies.last);
    expect(long, contains('meadow meadow'));
    expect(long, contains('Rook91'));
    expect(long, contains('note n01.'));
    expect(long, isNot(contains('note n14.')));
  });

  test('a queued reply names the sharing change that stopped it', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    await vault.db.execute(
      "UPDATE figures SET realTime='on',shareBirthday='on' WHERE id='room'",
    );
    await vault.db.execute(
      "INSERT INTO preferences VALUES('profile.birthdate','1990-04-05')",
    );
    await vault.db.execute(
      "INSERT INTO weather VALUES('room','Harbor town',1.0,2.0,'C',1)",
    );
    await vault.db.execute(
      "INSERT INTO memories(id,figure,kind,body,pinned) VALUES('a','room','User-authored','Secret juniper',1)",
    );
    final forecasts = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => forecasts.close(force: true));
    forecasts.listen((req) async {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'current': {
            'temperature_2m': 12.5,
            'time': now - 60,
            'weather_code': 0,
          },
        }),
      );
      await req.response.close();
    });
    final old = HttpOverrides.current;
    HttpOverrides.global = ServedHere('api.open-meteo.com', forecasts.port);
    addTearDown(() => HttpOverrides.global = old);
    final (account, bodies) = await labAccount();
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    Future<void> send([String? text]) async =>
        session.send(await vault.figure('room'), text: text);

    await send('Hello Nell');
    // Each disclosure the guards protect went out with an ordinary turn.
    final sent = promptText(bodies.single);
    expect(sent, contains('Secret juniper'));
    expect(sent, contains('12.5°C, clear'));
    expect(sent, contains('birthday is April 5.'));

    // Hold the account's only slot, change one thing while the reply waits
    // behind it, then let it through. The guard for that change must refuse.
    Future<void> rejectQueued(
      String? text,
      String sql,
      String reason, {
      Future<void> Function()? change,
      String? quoted,
    }) async {
      final sentBefore = bodies.length;
      final free = await account.admit(() => Priority.reply);
      final queued = Completer<void>();
      final previous = session.evidence.lastOrNull;
      void ready() {
        if (!queued.isCompleted && session.evidence.lastOrNull != previous) {
          queued.complete();
        }
      }

      session.addListener(ready);
      final attempt = send(text);
      try {
        await Future.any([queued.future, attempt]);
        if (quoted != null) {
          expect(session.evidence.last.request, contains(quoted));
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
      await expectLater(
        attempt,
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains(reason),
          ),
        ),
      );
      expect(bodies, hasLength(sentBefore), reason: reason);
    }

    await rejectQueued(
      'Follow up',
      "UPDATE figures SET realTime='' WHERE id='room'",
      'Date and time sharing changed',
    );
    await vault.db.execute("UPDATE figures SET realTime='on' WHERE id='room'");
    await rejectQueued(
      null,
      "UPDATE figures SET shareBirthday='' WHERE id='room'",
      'Birthday sharing changed',
    );
    await vault.db.execute(
      "UPDATE figures SET shareBirthday='on' WHERE id='room'",
    );
    await rejectQueued(
      null,
      "UPDATE preferences SET value='1991-06-07' WHERE key='profile.birthdate'",
      'Birthday sharing changed',
    );
    await rejectQueued(
      null,
      "UPDATE weather SET enabled=0 WHERE id='room'",
      'Weather sharing or conditions changed',
    );
    await vault.db.execute("UPDATE weather SET enabled=1 WHERE id='room'");
    await rejectQueued(
      null,
      "DELETE FROM memories WHERE id='a'",
      'A memory or diary entry changed',
    );
    await rejectQueued(
      null,
      "INSERT INTO omissions SELECT id,figure FROM messages WHERE body='Hello Nell'",
      'A message was left out',
    );

    // The refusals above left 'Follow up' unanswered. Answering it gives the
    // diary entry below an included source.
    await send();
    expect(bodies, hasLength(2));
    await vault.db.execute(
      "INSERT INTO diaries(id,figure,body,created,sources) SELECT 'd','room','Secret juniper',123,json_array(id) FROM messages WHERE body='Follow up'",
    );
    await rejectQueued(
      'Juniper',
      "UPDATE diaries SET body='Edited' WHERE id='d'",
      'A memory or diary entry changed',
      quoted: 'Secret juniper',
    );
    await rejectQueued(
      null,
      '',
      'Provider settings changed',
      change: () => ProviderAccount.store('lab', null, previous: account),
    );
    await ProviderAccount.store('lab', account);
    await rejectQueued(
      null,
      "INSERT OR REPLACE INTO profile VALUES('every','You love music.','Pat','')",
      'Figure, profile or model changed',
    );
    await rejectQueued(
      null,
      "UPDATE routes SET model='new' WHERE id='room'",
      'Figure, profile or model changed',
    );
  });

  test('changing the reply rules starts a new shuffle bag', () async {
    final vault = await studio();
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    await labAccount(reply: '"So cold."');
    await insertFigure(vault, 'room', 'Nell');
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    Future<String> reply(String rules, String text) async {
      await vault.db.execute(
        "UPDATE figures SET replyRules=? WHERE id='room'",
        [replyRulesFromEditor(rules)],
      );
      await session.send(await vault.figure('room'), text: text);
      final f = await vault.figure('room');
      return (await vault.history(f.id, f.head)).last.body;
    }

    // Two choices: the first reply draws one and leaves the other in the bag.
    expect(
      await reply('cold / icy, freezing', 'How is it outside?'),
      isIn(['"So icy."', '"So freezing."']),
    );
    // A bag kept across the change would hand out the choice left over from
    // the old rules, a phrase the owner has just removed.
    expect(
      await reply('cold / frosty, chilly', 'And now?'),
      isIn(['"So frosty."', '"So chilly."']),
    );
  });

  Future<Conversation> roomWith(Vault vault, String reply) async {
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    await labAccount(reply: reply);
    await insertFigure(vault, 'room', 'Nell');
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    return session;
  }

  test('a reply Keep refuses keeps its reason and spares the host', () async {
    final vault = await studio();
    final session = await roomWith(vault, 'Literally');
    await vault.db.execute("UPDATE figures SET replyRules=? WHERE id='room'", [
      replyRulesFromEditor('literally /'),
    ]);
    final sent = session.send(await vault.figure('room'), text: 'Really?');
    await expectLater(
      sent,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('Reply rules removed all visible prose'),
        ),
      ),
    );
    final record = session.evidence.last;
    expect(record.response, isNotNull);
    expect((await HostRules.read(vault.db)).blocks, isEmpty);
  });

  test('a pinned memory without sources survives a second branch', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    for (final pinned in [1, 0]) {
      await vault.db.execute(
        "INSERT INTO memories(id,figure,kind,body,pinned) VALUES(?,'room','Promise',?,?)",
        ['p$pinned', 'Kiln promise $pinned', pinned],
      );
    }
    final asked = await vault.append('room', null, null, 'user', 'The kiln?');
    final hot = await vault.append(
      'room',
      asked,
      asked,
      'assistant',
      'It is hot.',
    );
    await vault.append('room', asked, hot, 'assistant', 'It is cold.');
    final f = await vault.figure('room');
    final history = await vault.history('room', f.head);
    final included = await includedHistory(vault, 'room', history);
    expect(
      [for (final m in await actorMaterial(vault, f, included)) m.id],
      ['p1'],
    );
  });

  test('a compile inside the limit is kept without a token count', () async {
    final vault = await studio();
    final sheet = [
      '# Who I am',
      'I keep the lighthouse and its ledger. ' * 48,
      '# How I see you',
      'You bring the bread and stay for supper. ' * 48,
      '# My voice',
      'I speak slowly and leave things unsaid. ' * 40,
    ].join('\n');
    final session = await roomWith(vault, '$sheet\n');
    final f = await vault.figure('room');
    final made = await compileSoul(
      session,
      f,
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
      'standard',
    );
    expect(made.text, sheet.trim());
  });

  testWidgets('the rail says Main when the main room was visited last', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 600);
    addTearDown(tester.view.reset);
    final groups = RoomGroup.from([
      Figure.fromRow({'id': 'ada', 'name': 'Ada', 'opened': 2}),
      Figure.fromRow({
        'id': 'train',
        'name': 'Ada',
        'parentFigure': 'ada',
        'scenarioTitle': 'The last train',
        'opened': 1,
      }),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 240,
              child: FigureRail(
                face: (figure, size) => SizedBox.square(dimension: size),
                groups: groups,
                pins: const [],
                current: 'ada',
                expanded: true,
                onOpen: (_) {},
                onPins: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.bySemanticsLabel('Ada, Main, No conversation yet'),
      findsWidgets,
    );
  });

  test('a backup is never restored over a vault that holds data', () async {
    final source = await studio();
    await insertFigure(source, 'room', 'Nell');
    const pass = 'Light through the willow tree';
    final file = File('${root().path}/room.keepvault');
    await exportVault(source, file, pass, pass);
    final target = await Vault.open(profile: 'restore-123456789abc');
    addTearDown(target.close);
    await insertFigure(target, 'mine', 'Ada');
    await expectLater(
      importVault(target, file, pass),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Restoration requires a new destination vault.',
        ),
      ),
    );
    expect([for (final f in await target.figures()) f.id], ['mine']);
  });

  // Nell's room on a loopback account whose answers [respond] writes.
  // [config] replaces fields of the provider description.
  Future<(Conversation, ProviderAccount)> answeredBy(
    Vault vault,
    Future<void> Function(Map body, HttpResponse res) respond, {
    Map<String, Object?> config = const {},
    String path = '/v1/chat/completions',
  }) async {
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      await respond(body, req.response);
    });
    final account = ProviderAccount(
      ProviderConfig({
        'version': 1,
        'id': 'lab',
        'name': 'Lab',
        'endpoint': 'http://127.0.0.1:${server.port}$path',
        'researched': '2026-12-07',
        'sources': ['https://example.com/docs'],
        'protocol': 'chat-completions',
        'auth': 'none',
        'stream': 'sse',
        'parameters': ['max_tokens'],
        ...config,
      }),
      '',
      null,
      1,
    );
    await ProviderAccount.store('lab', account);
    await insertFigure(vault, 'room', 'Nell');
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    return (session, account);
  }

  Future<void> stream(HttpResponse res, List<Object> events) async {
    res.headers.contentType = ContentType('text', 'event-stream');
    for (final event in events) {
      res.write('data: ${jsonEncode(event)}\n\n');
    }
    await res.close();
  }

  test('a Gemini refusal is a policy answer and spares the host', () async {
    final vault = await studio();
    var reason = '';
    final (session, _) = await answeredBy(
      vault,
      (_, res) => stream(res, [
        {
          'candidates': [
            {'finishReason': reason},
          ],
        },
      ]),
      path: '/v1beta/models',
      config: {
        'protocol': 'gemini-content',
        'parameters': ['maxOutputTokens'],
      },
    );
    String? text = 'Hello Nell';
    for (reason in ['SAFETY', 'PROHIBITED_CONTENT', 'BLOCKLIST', 'SPII']) {
      await expectLater(
        session.send(await vault.figure('room'), text: text),
        throwsA(
          isA<ProviderFailure>().having((e) => e.issues, reason, [
            Issue.policy,
          ]),
        ),
      );
      expect((await HostRules.read(vault.db)).blocks, isEmpty);
      text = null; // The message is saved. The next send retries it.
    }
  });

  test('a reply over the size limit is not called a lost connection', () async {
    final vault = await studio();
    final (session, _) = await answeredBy(vault, (_, res) async {
      res.headers.contentType = ContentType('text', 'event-stream');
      final filler = ': ${'x' * (1 << 20)}\n';
      for (var i = 0; i < 17; i++) {
        res.write(filler);
      }
      // Keep hangs up before the end.
      await res.close().catchError((Object _) => null);
    });
    await expectLater(
      session.send(await vault.figure('room'), text: 'Hello Nell'),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', contains('MiB')),
      ),
    );
    expect((await HostRules.read(vault.db)).blocks, isEmpty);
  });

  test('cached input is added only where the provider leaves it out', () {
    Inference used(Map<String, dynamic> usage) =>
        Inference('Conversation', 'f', 'p', 'endpoint', '', [], null)
          ..usage = usage;
    expect(
      used({
        'prompt_tokens': 1000,
        'cache_read_input_tokens': 400,
      }).reportedInput,
      1000,
    );
    expect(
      used({
        'input_tokens': 600,
        'cache_read_input_tokens': 400,
      }).reportedInput,
      1000,
    );
  });

  test('a recollection may use the Actor’s whole output budget', () async {
    final vault = await studio();
    final budgets = <Object?>[];
    final (session, _) = await answeredBy(vault, (body, res) {
      final recalls = jsonEncode(
        body['messages'],
      ).contains('Recall what happened');
      if (recalls) budgets.add(body['max_tokens']);
      // A model that reasons for longer than a small budget allows.
      final cut = recalls && (body['max_tokens'] as int) < 4000;
      return stream(res, [
        {
          'choices': [
            {
              'delta': {'content': recalls ? 'We walked the shore.' : 'Yes.'},
              'finish_reason': cut ? 'length' : 'stop',
            },
          ],
        },
      ]);
    });
    // About 15600 tokens, over the 12084 the default context leaves.
    String? head;
    for (var i = 0; i < 6; i++) {
      head = await vault.append(
        'room',
        head,
        head,
        i.isEven ? 'user' : 'assistant',
        'T$i ${'shore ' * 1300}',
      );
    }
    await session.send(await vault.figure('room'), text: 'Now?');
    expect(budgets, [4300]);
    final f = await vault.figure('room');
    expect((await vault.history(f.id, f.head)).last.body, 'Yes.');
  });

  test('work other than a reply is streamed too', () async {
    final vault = await studio();
    Object? streamed;
    final (session, _) = await answeredBy(vault, (body, res) {
      streamed = body['stream'];
      return stream(res, [
        {
          'choices': [
            {
              'delta': {'content': 'Hello there.'},
            },
          ],
        },
        {
          'choices': [
            {'delta': <String, Object?>{}, 'finish_reason': 'stop'},
          ],
        },
      ]);
    });
    final made = await session.infer(
      await vault.figure('room'),
      'Dictation refinement',
      [
        {'role': 'user', 'content': 'hello there'},
      ],
    );
    expect(streamed, isTrue);
    expect(made.visible, 'Hello there.');
  });

  test('a slow forecast is left for the next turn', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    // Another place than in the test above: readings are kept per place.
    await vault.db.execute(
      "INSERT INTO weather VALUES('room','Harbor town',3.0,4.0,'C',1)",
    );
    final asked = Completer<void>();
    final forecasts = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => forecasts.close(force: true));
    var readings = 0;
    forecasts.listen((req) async {
      readings++;
      // It answers only once the model has been asked.
      await asked.future;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'current': {
            'temperature_2m': 12.5,
            'time': DateTime.now().millisecondsSinceEpoch ~/ 1000 - 60,
            'weather_code': 0,
          },
        }),
      );
      await req.response.close();
    });
    final old = HttpOverrides.current;
    HttpOverrides.global = ServedHere('api.open-meteo.com', forecasts.port);
    addTearDown(() => HttpOverrides.global = old);
    final (_, bodies) = await labAccount(
      hold: () async {
        if (!asked.isCompleted) asked.complete();
      },
    );
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    await session.send(await vault.figure('room'), text: 'Hello');
    expect(promptText(bodies.single), isNot(contains('12.5°C')));
    await session.send(await vault.figure('room'), text: 'And now?');
    expect(promptText(bodies.last), contains('12.5°C, clear'));
    expect(readings, 1);
  });

  test('a benchmark that loses its connection says so', () async {
    final vault = await studio();
    final (_, account) = await answeredBy(vault, (_, res) async {
      (await res.detachSocket(writeHeaders: false)).destroy();
    });
    await expectLater(
      HostBenchmark(vault, account, 'test').run('127.0.0.1'),
      throwsA(
        isA<ProviderFailure>()
            .having((e) => e.issues, 'issues', [Issue.connection])
            .having((e) => e.reason, 'reason', contains('billed')),
      ),
    );
  });

  testWidgets('the wait for a reply is announced', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ReplySwarm()));
    expect(
      tester.getSemantics(find.bySemanticsLabel('Waiting for a reply').first),
      isSemantics(label: 'Waiting for a reply', isLiveRegion: true),
    );
  });

  test('a second send while a reply is in flight is refused', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    final arrived = Completer<void>(), release = Completer<void>();
    final (_, bodies) = await labAccount(
      hold: () {
        if (!arrived.isCompleted) arrived.complete();
        return release.future;
      },
    );
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    final session = Conversation(vault);
    addTearDown(session.finish);
    final first = session.send(await vault.figure('room'), text: 'Hello');
    await arrived.future;
    final refused = expectLater(
      session.send(await vault.figure('room'), text: 'Again'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'A reply is already in progress.',
        ),
      ),
    );
    release.complete();
    await Future.wait([first, refused]);
    expect(bodies, hasLength(1));
    expect(
      (await vault.db.get(
        "SELECT count(*) AS n FROM messages WHERE figure='room' AND body='Again'",
      ))['n'],
      0,
    );
  });
}
