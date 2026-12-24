import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show KeepPalette, keepTheme;
import 'package:keep/conversation.dart' show Conversation, DailyReflection;
import 'package:keep/diary.dart';
import 'package:keep/opening.dart';
import 'package:keep/provider_failure.dart';
import 'package:keep/providers.dart';
import 'package:keep/recollection.dart';
import 'package:keep/soul_engine.dart' show compileSoul;
import 'package:keep/sync.dart' show VaultSync;
import 'package:keep/vault.dart';
import 'package:keep/wandering.dart';
import 'package:keep/weather.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fakes.dart';
import 'support/lab.dart';
import 'support/room.dart';

// Recollection sizing, recovery and attribution over a vault in a temporary
// folder and a loopback provider.

bool _recollection(Map body) =>
    jsonEncode(body['messages']).contains('Recall what happened');

bool _conversation(Map body) => body['stream'] == true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();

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

  // Appends alternating turns from [parent] and returns the last id.
  Future<String> branch(
    Vault vault,
    String? parent,
    List<String> bodies, {
    bool userFirst = true,
  }) async {
    var head = (await vault.figure('room')).head;
    for (final (i, body) in bodies.indexed) {
      final role = i.isEven == userFirst ? 'user' : 'assistant';
      head = parent = await vault.append('room', parent, head, role, body);
    }
    return parent!;
  }

  test(
    'RP-1: a note over the current allowance leaves its messages in the request',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      // 16384 - 8192 leaves an allowance of 1365 recalled tokens. The second
      // note is about 1500, legal when it was written under a smaller budget.
      await vault.saveModel(
        'room',
        const ModelSettings(
          endpoint: 'provider:lab',
          model: 'test',
          budget: 8192,
        ),
      );
      final head = await branch(vault, null, [
        for (var i = 0; i < 6; i++) 'Turn $i',
      ]);
      final history = await vault.history('room', head);
      final ids = [for (final m in history) m.id];
      for (final (first, last, body) in [(0, 1, 'Early'), (2, 3, 'x' * 4500)]) {
        await vault.db.execute(
          'INSERT INTO recollections(figure,first,last,body,basis) VALUES(?,?,?,?,?)',
          [
            'room',
            ids[first],
            ids[last],
            body,
            recollectionBasis(history.sublist(first, last + 1)),
          ],
        );
      }
      final f = await vault.figure('room');
      final slice = await activeContext(vault, f, history, history);
      expect(slice.recent.first.id, ids[2]);
      expect(slice.recalled, 'Early');
      clearRecallCache();
    },
  );

  test(
    'RP-2: after a context refusal the retry condenses instead of resending',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      // The host counts more tokens than Keep's estimate: about 2.4 bytes a
      // token against 3, so 16384 - 1024 holds roughly 36000 bytes.
      final lab = await serveLab((body, res) async {
        if (_recollection(body)) {
          return answer(res, body, 'Nell and you walked the shore.');
        }
        if (jsonEncode(body['messages']).length > 36000) {
          res.statusCode = 400;
          res.headers.contentType = ContentType.json;
          res.write(
            jsonEncode({
              'error': {
                'message':
                    "This model's maximum context length is 16384 tokens. However, you requested 18200 tokens.",
                'code': 'context_length_exceeded',
              },
            }),
          );
          await res.close();
          return;
        }
        return answer(res, body, 'Here I am.');
      });
      await vault.saveModel(
        'room',
        const ModelSettings(
          endpoint: 'provider:lab',
          model: 'test',
          budget: 1024,
        ),
      );
      // About 13000 estimated tokens: inside 15360, over the host's count.
      await branch(vault, null, [
        for (var i = 0; i < 5; i++) longText('T$i', 'shore', 1300),
      ]);
      final session = Conversation(vault);
      addTearDown(session.finish);
      await expectLater(
        session.send(await vault.figure('room')),
        throwsA(
          isA<ProviderFailure>().having(
            (e) => e.issues,
            'issues',
            contains(Issue.context),
          ),
        ),
      );
      await session.send(await vault.figure('room'));
      expect(
        [
          for (final r in lab.requests)
            _recollection(r)
                ? 'Recollection'
                : _conversation(r)
                ? 'Conversation'
                : 'Other',
        ],
        ['Conversation', 'Recollection', 'Conversation'],
      );
      expect(await vault.db.getAll('SELECT id FROM messages'), hasLength(6));
    },
  );

  test(
    'RP-3: a needed recollection writes its own note when upkeep runs on another branch',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final held = Completer<void>(), release = Completer<void>();
      var notes = 0;
      final lab = await serveLab((body, res) async {
        if (_recollection(body)) {
          if (++notes == 1) {
            held.complete();
            await release.future;
          }
          return answer(res, body, 'They talked by the water.');
        }
        return answer(res, body, 'I am here.');
      });
      await vault.saveModel(
        'room',
        const ModelSettings(
          endpoint: 'provider:lab',
          model: 'test',
          budget: 1024,
        ),
      );
      // Branch A ends on an unanswered turn of about 13000 tokens, enough
      // for upkeep after its reply. Branch B starts at its own root and is
      // over the 15360 input limit with one more turn.
      final a = await branch(vault, null, [
        for (var i = 0; i < 5; i++) longText('A$i', 'shore', 1300),
      ]);
      final b = await branch(vault, null, [
        for (var i = 0; i < 6; i++) longText('B$i', 'grove', 1300),
      ]);
      await vault.db.execute('UPDATE figures SET head=? WHERE id=?', [
        a,
        'room',
      ]);
      final session = Conversation(vault);
      addTearDown(session.finish);
      await session.send(await vault.figure('room'));
      await held.future;
      await vault.db.execute('UPDATE figures SET head=? WHERE id=?', [
        b,
        'room',
      ]);
      final onB = session.send(await vault.figure('room'), text: 'Still here?');
      // Let the turn on B reach the running upkeep before A's note lands.
      while (!session.replyAwaitsRecall('room')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      release.complete();
      await onB;
      final recalled = lab.requests.where(_recollection).toList();
      expect(recalled, hasLength(2));
      expect(jsonEncode(recalled.last), contains('grove'));
      expect(jsonEncode(recalled.last), isNot(contains('shore')));
      final saved = await vault.history(
        'room',
        (await vault.figure('room')).head,
      );
      expect(saved.last.body, 'I am here.');
      expect(saved.first.body, startsWith('B0 '));
    },
  );

  test(
    'RP-4: Reflect now commits when the same branch grows during the request',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final held = Completer<void>(), release = Completer<void>();
      await serveLab((body, res) async {
        held.complete();
        await release.future;
        return answer(res, body, '{"diary":"We spoke by the shore."}');
      });
      await vault.saveModel(
        'room',
        const ModelSettings(endpoint: 'provider:lab', model: 'test'),
        role: ModelRole.director,
      );
      final asked = await vault.append('room', null, null, 'user', 'Hello');
      final answered = await vault.append(
        'room',
        asked,
        asked,
        'assistant',
        'Hi.',
      );
      final sync = VaultSync(vault);
      addTearDown(sync.close);
      final session = Conversation(vault);
      addTearDown(session.finish);
      final result = session.reflect('room', sync);
      await held.future;
      // A message sent from the room meanwhile extends the same branch.
      final later = await vault.append(
        'room',
        answered,
        answered,
        'user',
        'Later',
      );
      expect(
        await vault.saveReply('room', later, later, 'Still here.', id: 'r1'),
        isTrue,
      );
      release.complete();
      expect(await result, 'Reflected on 1 exchange. Up to date.');
      expect(await vault.db.getAll('SELECT * FROM diaries'), hasLength(1));
      expect(await vault.db.getAll('SELECT * FROM coverage'), hasLength(1));
    },
  );

  // A Figure whose partner has neither a profile name nor a nickname,
  // with an account context smaller than the route's capacity. The turn
  // needs a recollection; returns that request's body.
  Future<Map> neededRecollection() async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final lab = await serveLab((body, res) async {
      if (_recollection(body)) {
        return answer(res, body, 'Nell and you met at the shore.');
      }
      return answer(res, body, 'Here I am.');
    }, context: 2800);
    // 2800 - 1450 leaves 1350 input tokens.
    await vault.saveModel(
      'room',
      const ModelSettings(
        endpoint: 'provider:lab',
        model: 'test',
        budget: 1450,
      ),
    );
    await branch(vault, null, [
      for (var i = 0; i < 6; i++) longText('T$i', 'shore', 74),
    ]);
    final session = Conversation(vault);
    addTearDown(session.finish);
    await session.send(await vault.figure('room'), text: 'Now?');
    expect(lab.requests.last['stream'], isTrue);
    return lab.requests.where(_recollection).single;
  }

  test(
    'RP-5: an unnamed partner is not labelled You under You are the Figure',
    () async {
      final f = Figure(id: 'f', name: 'Nell', soul: 'A baker');
      expect(f.partner, 'You');
      const turn = Message('u', null, 'user', 'Hi');
      expect(attributedText(f, [turn]), 'Your partner: Hi');
      final prompt = jsonEncode((await neededRecollection())['messages']);
      expect(prompt, contains('Recall what happened with your partner '));
      expect(prompt, contains('Your partner: T0 '));
      expect(prompt, isNot(contains('You: ')));
    },
  );

  test(
    'RP-6: the recollection is sized to the account’s declared context',
    () async {
      final prompt = jsonEncode((await neededRecollection())['messages']);
      // A 1350-token input limit allows a 225-token note.
      expect(prompt, contains('in up to 75 words'));
    },
  );

  test(
    'RP-7: a reply language change during the queue wait is rechecked',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final lab = await serveLab((body, res) => answer(res, body, 'Bonjour.'));
      await vault.saveModel(
        'room',
        const ModelSettings(endpoint: 'provider:lab', model: 'test'),
      );
      final session = Conversation(vault);
      addTearDown(session.finish);
      final free = await lab.account.admit(() => Priority.reply);
      final queued = Completer<void>();
      void ready() {
        if (!queued.isCompleted && session.evidence.isNotEmpty) {
          queued.complete();
        }
      }

      session.addListener(ready);
      final sent = session.send(await vault.figure('room'), text: 'Hello');
      try {
        await Future.any([queued.future, sent]);
        await vault.db.execute(
          "INSERT OR REPLACE INTO preferences VALUES('room.option.replyLanguage','French')",
        );
      } finally {
        session.removeListener(ready);
        free();
      }
      await expectLater(sent, throwsStateError);
      expect(lab.requests, isEmpty);
      await session.send(await vault.figure('room'));
      expect(
        jsonEncode(lab.requests.single['messages']),
        contains('I speak and narrate in French.'),
      );
    },
  );

  test(
    'RP-8: episodes that match equally well are recalled latest first',
    () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      final head = await branch(vault, null, [
        for (var i = 0; i < 24; i++) 'Turn $i',
        'Which shore was it?',
      ]);
      final history = await vault.history('room', head);
      // About 600 tokens each, so the 2000 allowed hold three of the twelve.
      for (var n = 0; n < 12; n++) {
        final span = history.sublist(n * 2, n * 2 + 2);
        await vault.db.execute(
          'INSERT INTO recollections(figure,first,last,body,basis) VALUES(?,?,?,?,?)',
          [
            'room',
            span.first.id,
            span.last.id,
            'Note$n shore ${'pebble ' * 250}',
            recollectionBasis(span),
          ],
        );
      }
      final slice = await activeContext(
        vault,
        await vault.figure('room'),
        history,
        history,
        limit: 14336,
      );
      expect(
        RegExp(r'Note(\d+)').allMatches(slice.recalled!).map((m) => m[1]),
        ['9', '10', '11'],
      );
      clearRecallCache();
    },
  );

  test('RP-9: a diary entry carries its local day', () async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final asked = await vault.append('room', null, null, 'user', 'The kiln?');
    // One of the two falls on another day in UTC wherever there is an offset.
    for (final (id, at) in [
      ('early', DateTime(2026, 12, 21, 0, 30)),
      ('late', DateTime(2026, 12, 21, 23, 30)),
    ]) {
      await vault.db.execute(
        "INSERT INTO diaries(id,figure,body,created,sources) VALUES(?,'room','The kiln was hot.',?,?)",
        [
          id,
          at.millisecondsSinceEpoch,
          jsonEncode([asked]),
        ],
      );
    }
    final f = await vault.figure('room');
    final found = await actorMaterial(
      vault,
      f,
      await vault.history('room', f.head),
    );
    expect(found.map((m) => m.kind), [
      'Prior diary impression (2026-12-21)',
      'Prior diary impression (2026-12-21)',
    ]);
    clearRecallCache();
  });

  // Nell with one answered message and a Director whose answers [respond]
  // writes.
  Future<
    ({Vault vault, Conversation session, VaultSync sync, List<Map> requests})
  >
  reflecting(Future<void> Function(Map body, HttpResponse res) respond) async {
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    final lab = await serveLab(respond);
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
      role: ModelRole.director,
    );
    await branch(vault, null, ['Hello', 'Hi.']);
    final sync = VaultSync(vault);
    addTearDown(sync.close);
    final session = Conversation(vault);
    addTearDown(session.finish);
    return (vault: vault, session: session, sync: sync, requests: lab.requests);
  }

  Future<void> writeWhenAway(
    Vault vault,
    Conversation session, {
    required bool diary,
    required bool learn,
  }) async {
    await vault.db.execute("INSERT INTO writing VALUES('room',?,?,?)", [
      await session.writingDevice,
      diary ? 1 : 0,
      learn ? 1 : 0,
    ]);
    // Equal ends make every hour a quiet one.
    await vault.db.execute(
      "INSERT INTO preferences VALUES('room.option.quietStart','0'),('room.option.quietEnd','0')",
    );
  }

  test(
    'RP-10: Reflect now writes a diary entry with only memories automatic',
    () async {
      final lab = await reflecting(
        (body, res) =>
            answer(res, body, '{"diary":"We said hello.","learn":[]}'),
      );
      await writeWhenAway(lab.vault, lab.session, diary: false, learn: true);
      await lab.session.reflect('room', lab.sync);
      expect(await lab.vault.db.getAll('SELECT * FROM diaries'), hasLength(1));
      final covered = await lab.vault.db.getAll('SELECT output FROM coverage');
      expect({for (final r in covered) r['output']}, {'diary', 'learn'});
    },
  );

  test('RP-11: a cancelled reflection says so', () async {
    final started = Completer<void>();
    final lab = await reflecting((body, res) async {
      res.headers.contentType = ContentType('text', 'event-stream');
      res.write(': open\n\n');
      await res.flush();
      started.complete();
    });
    final result = lab.session.reflect('room', lab.sync);
    final reported = expectLater(
      result,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Reflection cancelled. Nothing was saved.',
        ),
      ),
    );
    await started.future;
    lab.session.cancelReflection('room');
    await reported;
    expect(await lab.vault.db.getAll('SELECT * FROM coverage'), isEmpty);
  });

  test('RP-12: each unusable answer in a row doubles the wait', () async {
    final lab = await reflecting((body, res) => answer(res, body, 'no JSON'));
    await writeWhenAway(lab.vault, lab.session, diary: true, learn: false);
    // Ten idle minutes have to pass first.
    final start = DateTime.now().add(const Duration(hours: 1));
    final sent = <int>[];
    for (var hour = 0; hour < 4; hour++) {
      await lab.session
          .runAwayWriting(lab.sync, now: start.add(Duration(hours: hour)))
          .catchError((Object _) {});
      sent.add(lab.requests.length);
    }
    expect(sent, [1, 2, 2, 3]);
  });

  test(
    'RP-13: a Figure that owes nothing is not read again on every wake',
    () async {
      final lab = await reflecting((body, res) => answer(res, body, '{}'));
      await writeWhenAway(lab.vault, lab.session, diary: true, learn: false);
      final head = (await lab.vault.figure('room')).head;
      await lab.vault.db.execute(
        "INSERT INTO coverage(id,figure,exchange,output,day) VALUES(?,'room',?,'diary','2025-01-01')",
        ['$head-diary', head],
      );
      var reads = 0;
      Vault.debugBranchRead = (_, {required full}) => reads++;
      addTearDown(() => Vault.debugBranchRead = null);
      final start = DateTime.now().add(const Duration(hours: 1));
      Future<void> wake(Duration later) =>
          lab.session.runAwayWriting(lab.sync, now: start.add(later));
      await wake(Duration.zero);
      await wake(const Duration(seconds: 45));
      expect(reads, 1);
      await wake(const Duration(hours: 1));
      expect(reads, 2);
      expect(lab.requests, isEmpty);
    },
  );

  test('RP-14: a compiled Figure is saved without a Markdown fence', () async {
    const sheet =
        '# Who I am\nI bake.\n# How I see you\nYou visit.\n# My voice\nDry.';
    final vault = await studio();
    await insertFigure(vault, 'room', 'Nell');
    await serveLab(
      (body, res) => answer(res, body, '```markdown\n$sheet\n```'),
    );
    const route = ModelSettings(endpoint: 'provider:lab', model: 'test');
    await vault.saveModel('room', route);
    final session = Conversation(vault);
    addTearDown(session.finish);
    final made = await compileSoul(
      session,
      await vault.figure('room'),
      route,
      'standard',
    );
    expect(made.text, sheet);
  });

  group('weather', () {
    void serveHere(String host, int port) {
      final old = HttpOverrides.current;
      HttpOverrides.global = ServedHere(host, port);
      addTearDown(() => HttpOverrides.global = old);
    }

    Matcher says(String start) => throwsA(
      isA<FormatException>()
          .having((e) => e.source, 'source', isNull)
          .having((e) => e.message, 'message', startsWith(start)),
    );

    test('a failed search says what happened in words', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        req.response.statusCode = 500;
        unawaited(req.response.close());
      });
      serveHere('geocoding-api.open-meteo.com', server.port);
      await expectLater(
        Weather.search('Harbor town'),
        says('The forecast service returned HTTP 500.'),
      );
      await server.close(force: true);
      await expectLater(
        Weather.search('Harbor town'),
        says('Could not reach the forecast service.'),
      );
    });

    test('a reading is used again for an hour', () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      await vault.db.execute(
        "INSERT INTO weather VALUES('room','Harbor town',5.0,6.0,'C',1)",
      );
      var asked = 0, age = const Duration(minutes: 70);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) {
        asked++;
        final observed = DateTime.now().subtract(age);
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            'current': {
              'temperature_2m': 12.5,
              'time': observed.millisecondsSinceEpoch ~/ 1000,
              'weather_code': 0,
            },
          }),
        );
        unawaited(req.response.close());
      });
      serveHere('api.open-meteo.com', server.port);
      expect(await Weather.conditions(vault, 'room'), isNotNull);
      age = const Duration(minutes: 10);
      expect(await Weather.conditions(vault, 'room'), isNotNull);
      expect(asked, 2);
      expect(await Weather.conditions(vault, 'room'), isNotNull);
      expect(asked, 2);
    });

    testWidgets('changing the units with weather off asks for nothing', (
      t,
    ) async {
      final vault = (await t.runAsync(Vault.open))!;
      try {
        final f = (await t.runAsync(() async {
          await insertFigure(vault, 'room', 'Nell');
          await vault.db.execute(
            "INSERT INTO weather VALUES('room','Harbor town',7.0,8.0,'C',0)",
          );
          return vault.figure('room');
        }))!;
        await t.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: WeatherPage(vault, f),
          ),
        );
        await t.until(() => find.text('°C').evaluate().isNotEmpty, 'the units');
        await t.tap(find.text('°C').last);
        await t.pumpAndSettle();
        await t.tap(find.text('°F').last);
        await t.rest();
        final saved = await t.settle(
          vault.db.get('SELECT unit FROM weather'),
          'the unit',
        );
        expect(saved['unit'], 'F');
        expect(find.textContaining('recent reading'), findsNothing);
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.settle(vault.close(), 'the vault to close');
      }
    });
  });

  testWidgets('diary coverage shows a date and no message ID', (t) async {
    final vault = (await t.runAsync(Vault.open))!;
    final session = Conversation(vault);
    final sync = VaultSync(vault);
    try {
      final (f, last) = (await t.runAsync(() async {
        await insertFigure(vault, 'room', 'Nell');
        final head = await branch(vault, null, ['Hello', 'Hi.']);
        await vault.db.execute(
          "INSERT INTO coverage(id,figure,exchange,output,day) VALUES(?,'room',?,'diary','2025-01-01')",
          ['$head-diary', head],
        );
        return (
          await vault.figure('room'),
          (await vault.history('room', head)).last,
        );
      }))!;
      await t.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: DiaryPage(session, f, sync),
        ),
      );
      final rows = find.textContaining('Last covered exchange');
      await t.until(() => rows.evaluate().length == 2, 'the coverage');
      final date = MaterialLocalizations.of(
        t.element(rows.first),
      ).formatShortDate(DateTime.fromMicrosecondsSinceEpoch(last.created));
      expect(
        find.text('Last covered exchange · $date\n0 outstanding'),
        findsOneWidget,
      );
      expect(
        find.text('Last covered exchange · none\n1 outstanding'),
        findsOneWidget,
      );
      expect(find.textContaining(last.id), findsNothing);
    } finally {
      await t.pumpWidget(const SizedBox());
      session.dispose();
      sync.close();
      await t.settle(vault.close(), 'the vault to close');
    }
  });

  testWidgets('a first message can be left while Soul writes, not while it '
      'is saved', (t) async {
    final draft = Completer<String>(), saved = Completer<void>();
    await t.pumpWidget(
      MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: Builder(
          builder: (c) => TextButton(
            onPressed: () => chooseOpening(
              c,
              () => 'Nell',
              () => draft.future,
              (_) => saved.future,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    final back = find.widgetWithText(TextButton, 'Back');
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    await t.tap(find.text('Draft with Soul Engine'));
    await t.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await t.tap(back);
    await t.pumpAndSettle();
    expect(back, findsNothing);
    draft.complete('Too late.');
    await t.pump();

    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    await t.tap(find.text('Write it myself'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Good morning.');
    await t.pump();
    await t.tap(find.text('Start conversation'));
    await t.pump();
    expect(t.widget<TextButton>(back).onPressed, isNull);
    saved.complete();
    await t.pumpAndSettle();
    expect(back, findsNothing);
  });

  group('wandering thought', () {
    // Nell answered 65 minutes ago, so the first thought is due.
    Future<(Figure, Message)> due(Vault vault) async {
      await insertFigure(vault, 'room', 'Nell');
      await vault.db.execute(
        "INSERT INTO preferences VALUES('room.option.prepareWandering','on')",
      );
      final head = await talk(
        vault,
        'room',
        2,
        start: DateTime.now().subtract(const Duration(hours: 8, minutes: 5)),
      );
      return (
        await vault.figure('room'),
        (await vault.history('room', head)).last,
      );
    }

    Widget page(Widget child) => MaterialApp(
      theme: keepTheme(KeepPalette.keep),
      home: Scaffold(body: child),
    );

    testWidgets('a failed one is not asked for again on the next visit', (
      t,
    ) async {
      final provider = await FakeProvider.start(t);
      final vault = (await t.runAsync(Vault.open))!;
      final session = Conversation(vault);
      try {
        final (f, last) = (await t.runAsync(() async {
          await useProvider(vault, provider.endpoint);
          return due(vault);
        }))!;
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        Widget bubble() => page(WanderingBubble(session, f, last, 0, 0));
        await t.pumpWidget(bubble());
        await provider.fail(t);
        await t.until(
          () => find.byType(SnackBar).evaluate().isNotEmpty,
          'the failure',
        );
        await t.pumpWidget(page(const SizedBox()));
        await t.rest();
        await t.pumpWidget(bubble());
        await t.rest();
        await t.rest();
        expect(provider.requests, hasLength(1));
      } finally {
        await t.pumpWidget(const SizedBox());
        session.dispose();
        await t.settle(vault.close(), 'the vault to close');
      }
    });

    testWidgets('saving one says so', (t) async {
      final vault = (await t.runAsync(Vault.open))!;
      final session = Conversation(vault);
      try {
        final (f, last) = (await t.runAsync(() async {
          final room = await due(vault);
          await vault.db.execute(
            "INSERT INTO wandering(figure,head,slot,body) VALUES('room',?,1,'The bread smelled of rain.')",
            [room.$2.id],
          );
          return room;
        }))!;
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.pumpWidget(page(WanderingBubble(session, f, last, 0, 0)));
        final pip = find.byTooltip('Nell has a wandering thought');
        await t.until(() => pip.evaluate().isNotEmpty, 'the thought');
        await t.tap(pip);
        await t.pumpAndSettle();
        await t.tap(find.byTooltip('Save to memory'));
        await t.until(
          () => find.text('Saved to memory.').evaluate().isNotEmpty,
          'the notice',
        );
        final kept = await t.settle(vault.memories('room'), 'the memory');
        expect(kept.single.body, 'The bread smelled of rain.');
      } finally {
        await t.pumpWidget(const SizedBox());
        session.dispose();
        await t.settle(vault.close(), 'the vault to close');
      }
    });
  });
}
