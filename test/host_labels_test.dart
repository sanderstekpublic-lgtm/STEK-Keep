import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/appearance.dart';
import 'package:keep/conversation.dart' show Conversation;
import 'package:keep/host_controls.dart';
import 'package:keep/host_health.dart';
import 'package:keep/provider_failure.dart';
import 'package:keep/providers.dart';
import 'package:keep/vault.dart';

import 'support/room.dart' show RoomTester, useThrowawayVault;

// Host labels on router requests: what the service reported, what was only
// requested, what never left Keep, and the benchmark's per-host outcomes.
// Every service is a loopback server answering with fictional hosts.

ProviderAccount lab(int port, List<String> hosts) => ProviderAccount(
  ProviderConfig({
    'version': 3,
    'name': 'Lab',
    'id': 'lab',
    'researched': '2026-12-07',
    'sources': ['https://example.com/docs'],
    'protocol': 'chat-completions',
    'endpoint': 'http://127.0.0.1:$port/v1/chat/completions',
    'stream': 'sse',
    'auth': 'none',
    'parameters': ['max_tokens'],
    'router': {
      'fields': ['allow_fallbacks', 'zdr'],
      'hosts': {'test': hosts},
    },
  }),
  '',
  null,
  1,
);

void stream(HttpResponse res, String text, {String? provider}) {
  res.headers.contentType = ContentType('text', 'event-stream');
  res.write(
    'data: ${jsonEncode({
      'provider': ?provider,
      'choices': [
        {
          'delta': {'content': text},
        },
      ],
    })}\n\n',
  );
  res.write('data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\n');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  setUp(() {
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
  });

  // A room on the loopback router. [answer] writes the response to the
  // numbered request; the body is decoded into [requests] first.
  Future<(Vault, Conversation, List<Map>, ProviderAccount)> room(
    List<String> hosts,
    void Function(HttpResponse res, int n) answer, {
    String? pin,
  }) async {
    final vault = await Vault.open();
    addTearDown(vault.close);
    await vault.db.writeTransaction(
      (tx) =>
          Figure(id: 'room', name: 'Nell', soul: 'You are Nell.').insert(tx),
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final requests = <Map>[];
    server.listen((req) async {
      requests.add(jsonDecode(await utf8.decoder.bind(req).join()));
      answer(req.response, requests.length);
      await req.response.close();
    });
    final a = lab(server.port, hosts);
    await ProviderAccount.store('lab', a);
    await vault.saveModel(
      'room',
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    );
    if (pin != null) await pinHost(vault.db, 'lab', 'test', pin);
    final session = Conversation(vault);
    addTearDown(session.finish);
    return (vault, session, requests, a);
  }

  test(
    'a failure naming an unrecognized host keeps the reported name',
    () async {
      final (vault, session, _, _) = await room(['first', 'other'], (res, _) {
        res.statusCode = 503;
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'error': {
              'code': 'provider_unavailable',
              'metadata': {'provider_name': 'Elsewhere'},
            },
          }),
        );
      }, pin: 'first');
      await expectLater(
        session.send(await vault.figure('room'), text: 'A knot?'),
        throwsA(isA<ProviderFailure>()),
      );
      final failed = session.evidence.last;
      expect(failed.stats['Requested host'], 'first');
      expect(failed.stats['Reported host (unrecognized)'], 'elsewhere');
      expect(failed.stats.containsKey('Routed backend'), isFalse);
      // An unmatched name never becomes a scored or blockable identity.
      expect(failed.hostResult!.key, isNull);
    },
  );

  test(
    'a reply from an unrecognized host shows the reported name, not a confirmation',
    () async {
      final (vault, session, _, _) = await room(
        ['first', 'other'],
        (res, _) => stream(res, 'Bowline.', provider: 'Elsewhere'),
        pin: 'first',
      );
      await session.send(await vault.figure('room'), text: 'A knot?');
      final done = session.evidence.last;
      expect(done.error, isNull);
      expect(done.stats['Reported host (unrecognized)'], 'Elsewhere');
      expect(done.stats.containsKey('Routed backend'), isFalse);
    },
  );

  test('a confirmed host is not labeled unrecognized', () async {
    final (vault, session, _, _) = await room(
      ['first', 'other'],
      (res, _) => stream(res, 'Bowline.', provider: 'First'),
      pin: 'first',
    );
    await session.send(await vault.figure('room'), text: 'A knot?');
    final done = session.evidence.last;
    expect(done.stats['Routed backend'], 'first');
    expect(done.stats.containsKey('Reported host (unrecognized)'), isFalse);
  });

  test('a request stopped before dispatch is marked not sent', () async {
    final (vault, session, requests, _) = await room([
      'first',
      'other',
    ], (res, _) => stream(res, 'Bowline.'));
    for (final host in ['first', 'other']) {
      await blockHost(vault.db, (account: 'lab', model: 'test', host: host));
    }
    await expectLater(
      session.send(await vault.figure('room'), text: 'A knot?'),
      throwsA(isA<RouteUnavailable>()),
    );
    final record = session.evidence.last;
    expect(record.requestBytes, isNull);
    expect(record.changes, contains('Not sent.'));
    expect(requests, isEmpty);
  });

  test(
    'a retry host that became blocked is not called a pinned host',
    () async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      final a = lab(9, ['first', 'other']);
      await pinHost(vault.db, 'lab', 'test', 'first');
      const other = (account: 'lab', model: 'test', host: 'other');
      expect(
        (await dispatchHosts(vault.db, a, 'test', once: 'other')).requested,
        'other',
      );
      await blockHost(vault.db, other);
      Object? error;
      try {
        await dispatchHosts(vault.db, a, 'test', once: 'other');
      } catch (e) {
        error = e;
      }
      expect(error, isA<RouteUnavailable>());
      expect(error.toString(), isNot(contains('Pinned host')));
      expect(error.toString(), contains('other'));
      expect((await HostRules.read(vault.db)).pins[('lab', 'test')], 'first');
      // The owner's own pin, once blocked, still reads as the pin.
      await blockHost(vault.db, (account: 'lab', model: 'test', host: 'first'));
      Object? pinned;
      try {
        await dispatchHosts(vault.db, a, 'test');
      } catch (e) {
        pinned = e;
      }
      expect(pinned.toString(), contains('Pinned host first'));
    },
  );

  group('host rules', () {
    const HostKey first = (account: 'lab', model: 'test', host: 'first');
    const minute = 60000;
    int from(int ms) => DateTime.now().millisecondsSinceEpoch + ms;

    Future<void> sample(
      Vault vault,
      String account, {
      int score = 0,
    }) => vault.db.execute(
      '''INSERT INTO host_samples(account,model,host,outcome,wait_ms,pace,score,reason,ended)
 VALUES(?,'test','first','Completed',1000,60,?,?,?)''',
      [account, score, score == 0 ? null : 'Slow', from(0)],
    );

    test('a status counts down and says when a block is over', () {
      HostBlock block(String kind, int expires) => (
        key: first,
        reason: 'Slow',
        automatic: true,
        kind: kind,
        expires: expires,
      );
      expect(
        hostStatus(block('ban', from(7 * 1440 * minute - 5000)), null),
        'Suspended · 7d 0h left',
      );
      expect(
        hostStatus(block('cooldown', from(15 * minute - 5000)), null),
        'Cooling down · 15 min left',
      );
      expect(hostStatus(block('ban', from(-1)), null), 'Block ended');
      expect(hostStatus(block('cooldown', from(-1)), null), 'Pause ended');
    });

    test('a paused direct provider says when it opens again', () {
      final direct = ProviderAccount(
        ProviderConfig({
          'version': 1,
          'name': 'Lab',
          'id': 'lab',
          'researched': '2026-12-07',
          'sources': ['https://example.com/docs'],
          'protocol': 'chat-completions',
          'endpoint': 'http://127.0.0.1:9/v1/chat/completions',
          'stream': 'sse',
          'auth': 'none',
          'parameters': ['max_tokens'],
        }),
        '',
        null,
        1,
      );
      const HostKey key = (account: 'lab', model: 'test', host: '127.0.0.1');
      final rules = HostRules({
        key: (
          key: key,
          reason: 'Slow',
          automatic: true,
          kind: 'cooldown',
          expires: from(15 * minute - 5000),
        ),
      }, const {});
      expect(
        rules.route(direct, 'test').problem,
        '127.0.0.1 is paused. It opens again in 15 min.',
      );
    });

    test('a proven host is not passed over for its age alone', () {
      final now = from(0), then = now - 21 * 1440 * minute;
      final route = const HostRules(
        {},
        {},
      ).route(lab(9, ['first', 'other']), 'test');
      expect(
        preferredTag(
          route,
          [
            {
              'host': 'other',
              'strikes': 0,
              'attempts': 10,
              'scored': 10,
              'replies': 10,
              'latest': then,
              'measured': then,
              'waits': '[1000]',
              'rates': '[80.0]',
              'throughput': 3000.0,
              'cost': null,
            },
          ],
          (strikes: 5, wait: 10, pace: 35, hours: 24, throughput: 1500),
          const [],
          now,
        ),
        'other',
      );
    });

    test('a wait within the owner’s own limit costs no points', () async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      await configureLimits(vault.db, (
        strikes: 5,
        wait: 120,
        pace: 35,
        hours: 24,
        throughput: 1500,
      ));
      final result = await measureHost(
        vault.db,
        await dispatchHosts(vault.db, lab(9, ['first', 'other']), 'test'),
        reported: null,
        failure: null,
        completed: true,
        cancelled: false,
        waitMs: 70000,
        pace: 60,
      );
      expect(result.points, 0);
      expect(result.block, isNull);
    });

    test('a block placed during a request stays the owner’s', () async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      await configureLimits(vault.db, (
        strikes: 1,
        wait: 10,
        pace: 35,
        hours: 24,
        throughput: 1500,
      ));
      final sent = await dispatchHosts(
        vault.db,
        lab(9, ['first', 'other']),
        'test',
        once: 'first',
      );
      await blockHost(vault.db, first);
      final result = await measureHost(
        vault.db,
        sent,
        reported: null,
        failure: null,
        completed: true,
        cancelled: false,
        waitMs: 30000,
        pace: 60,
      );
      expect(result.points, greaterThan(0));
      expect(result.banned, isFalse);
      expect(result.block!.automatic, isFalse);
    });

    test('a removed provider takes its records and no others', () async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      final db = vault.db;
      for (final account in ['lab', 'other']) {
        await pinHost(db, account, 'test', 'first');
        await blockHost(db, (account: account, model: '', host: 'first'));
        await sample(vault, account);
        await db.execute(
          "INSERT INTO host_benchmarks(account,model,host,ended) VALUES(?,'test','first',1)",
          [account],
        );
        await db.execute(
          "INSERT INTO request_stats(provider,outcome,elapsed_us,estimated) VALUES(?,'Completed',1,0)",
          [account],
        );
      }
      await blockHost(db, (account: '', model: '', host: 'first'));
      await forgetAccount(db, 'lab');
      for (final (table, column) in [
        ('host_samples', 'account'),
        ('host_benchmarks', 'account'),
        ('request_stats', 'provider'),
      ]) {
        final rows = await db.getAll('SELECT $column AS owner FROM $table');
        expect(rows.map((r) => r['owner']), ['other'], reason: table);
      }
      final rules = await HostRules.read(db);
      expect(rules.pins.keys, [('other', 'test')]);
      expect(
        rules.blocks.keys.map((k) => k.account),
        unorderedEquals(['', 'other']),
      );
    });

    Future<Vault> show(
      WidgetTester t,
      Widget Function(Vault vault) page,
      Future<void> Function(Vault vault) before,
    ) async {
      t.view.physicalSize = const Size(1400, 1100);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final vault = (await t.runAsync(() async {
        final vault = await Vault.open();
        await before(vault);
        return vault;
      }))!;
      await t.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(body: page(vault)),
        ),
      );
      return vault;
    }

    testWidgets('a host card shows what a block covers and clears with it', (
      t,
    ) async {
      final vault = await show(
        t,
        (vault) => HostControls(
          vault,
          account: lab(9, ['first', 'other']),
          model: 'test',
        ),
        (vault) async {
          await sample(vault, 'lab', score: 2);
          await blockHost(vault.db, (account: '', model: '', host: 'first'));
        },
      );
      await t.until(
        () => find.text('first · Blocked').evaluate().isNotEmpty,
        'the block',
      );
      expect(find.textContaining('Everywhere · All models'), findsOneWidget);
      await t.tap(find.text('Unblock'));
      await t.until(
        () => find.text('first · Healthy').evaluate().isNotEmpty,
        'the cleared points',
      );
      await t.pumpWidget(const SizedBox());
      await t.settle(vault.close(), 'the vault to close');
    });

    testWidgets('host performance keeps its grouping out of sight', (t) async {
      final vault = await show(
        t,
        (vault) => ListView(
          children: [
            HostBreakdown(vault, 'lab'),
            for (var i = 0; i < 20; i++) const SizedBox(height: 300),
          ],
        ),
        (vault) => sample(vault, 'lab'),
      );
      final chip = find.widgetWithText(ChoiceChip, 'By host');
      await t.until(() => chip.evaluate().isNotEmpty, 'the measurements');
      await t.tap(chip);
      await t.pumpAndSettle();
      final list = find.byType(ListView);
      await t.drag(list, const Offset(0, -4000));
      await t.pumpAndSettle();
      expect(chip, findsNothing);
      await t.drag(list, const Offset(0, 4000));
      await t.pumpAndSettle();
      expect(t.widget<ChoiceChip>(chip).selected, isTrue);
      await t.pumpWidget(const SizedBox());
      await t.settle(vault.close(), 'the vault to close');
    });
  });

  group('benchmark', () {
    Future<void> pumpUntil(
      WidgetTester tester,
      bool Function() ready,
      String description,
    ) async {
      final elapsed = Stopwatch()..start();
      while (!ready()) {
        if (elapsed.elapsed > const Duration(seconds: 10)) {
          fail('Timed out waiting for $description');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
    }

    testWidgets('one failed host does not stop the remaining hosts', (t) async {
      final old = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = old);
      // The desktop dialog is 920 by 690 logical pixels; the default test
      // surface would overflow it.
      t.view.physicalSize = const Size(1400, 1100);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final vault = (await t.runAsync(Vault.open))!;
      final server = (await t.runAsync(
        () => HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      final hosts = <String>[];
      server.listen((req) async {
        final body = jsonDecode(await utf8.decoder.bind(req).join());
        final host = (body['provider']['only'] as List).single as String;
        hosts.add(host);
        final res = req.response;
        switch (host) {
          case 'a':
            res.statusCode = 503;
          case 'b':
            stream(res, 'The lamp knocked twice.', provider: 'Elsewhere');
          default:
            stream(
              res,
              List.filled(
                30,
                'The keeper climbed the stair with a lantern.',
              ).join(' '),
            );
        }
        await res.close();
      });
      final a = lab(server.port, ['a', 'b', 'c']);
      try {
        await t.runAsync(() => ProviderAccount.store('lab', a));
        await t.pumpWidget(
          MaterialApp(
            theme: keepTheme(KeepPalette.keep),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => benchmarkHosts(context, vault, a, 'test'),
                  child: const Text('Open benchmark'),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('Open benchmark'));
        final start = find.text('Start benchmark');
        await pumpUntil(t, () => start.evaluate().isNotEmpty, 'dialog');
        // A click beside the window does not close it.
        await t.tapAt(const Offset(5, 5));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(start, findsOneWidget);
        // Two hosts start selected. The third is added by hand.
        await t.tap(find.text('c'));
        await pumpUntil(
          t,
          () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
          'price lookup',
        );
        await t.tap(start);
        await t.pump();
        await pumpUntil(
          t,
          () => find.text('Close').evaluate().isNotEmpty,
          'benchmark end',
        );
        expect(hosts, ['a', 'b', 'c']);
        expect(find.textContaining('Elsewhere'), findsOneWidget);
        expect(find.textContaining('Requested · unconfirmed'), findsOneWidget);
      } finally {
        await t.pumpWidget(const SizedBox());
        await t.runAsync(() => server.close(force: true));
        await t.settle(vault.close(), 'the vault to close');
      }
    });
  });
}
