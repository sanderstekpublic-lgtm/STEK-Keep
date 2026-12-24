import 'dart:async';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart' show StringCodec;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/appearance.dart';
import 'package:keep/navigation.dart';
import 'package:keep/studio.dart';
import 'package:keep/vault.dart';

import 'support/room.dart' show RoomTester, useThrowawayVault;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  final reads = <({int rows, bool full})>[];
  setUp(() {
    reads.clear();
    Vault.debugBranchRead = (rows, {required full}) =>
        reads.add((rows: rows, full: full));
  });
  tearDown(() {
    Vault.debugBranchRead = null;
    debugBeforeWarmKeep = null;
  });

  Future<void> insertFigure(Vault vault, String id, String name) =>
      vault.db.writeTransaction(
        (tx) => Figure(id: id, name: name, soul: 'You are $name.').insert(tx),
      );

  // A single branch m1..m<count> under f1, written as raw rows.
  Future<void> seed(Vault vault, int count) async {
    await insertFigure(vault, 'f1', 'Nell');
    await vault.db.executeBatch(
      "INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,'f1',?,'user',?,?)",
      [
        for (var i = 1; i <= count; i++)
          ['m$i', i == 1 ? null : 'm${i - 1}', 'Line m$i', i],
      ],
    );
  }

  Future<void> say(Vault vault, String id, String parent) => vault.db.execute(
    "INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,'f1',?,'user',?,0)",
    [id, parent, 'Line $id'],
  );

  // The branch from the root to [head], walked here from raw rows, so the
  // expectation does not share Vault.history's join logic.
  Future<List<String>> branchOf(Vault vault, String head) async {
    final parents = {
      for (final row in await vault.db.getAll(
        "SELECT id,parent FROM messages WHERE figure='f1'",
      ))
        row['id'] as String: row['parent'] as String?,
    };
    final ids = <String>[];
    for (String? cursor = head; cursor != null; cursor = parents[cursor]) {
      ids.add(cursor);
    }
    return ids.reversed.toList();
  }

  void sameAs(List<Message> branch, List<String> expected) {
    expect([for (final m in branch) m.id], expected);
    for (final m in branch) {
      expect(m.body, 'Line ${m.id}');
    }
  }

  testWidgets('a branch the room still holds spares the next read', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      await tester.runAsync(() async {
        await seed(vault, 300);
        // The studio's read of the open room, which it keeps.
        final room = await vault.history('f1', 'm300');
        expect(room, hasLength(300));
        // A reflection or a wandering thought reads the unchanged head, and a
        // send reads the owner's new turn (conversation.dart send) with no
        // branch of its own.
        reads.clear();
        sameAs(
          await vault.history('f1', 'm300'),
          await branchOf(vault, 'm300'),
        );
        await say(vault, 'u1', 'm300');
        sameAs(await vault.history('f1', 'u1'), await branchOf(vault, 'u1'));
        expect(reads, [(rows: 1, full: false), (rows: 2, full: false)]);
        expect(room, hasLength(300));
      });
    } finally {
      await tester.settle(vault.close(), 'the vault to close');
    }
  });

  testWidgets('a branch forked far back reads only near the fork', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      await tester.runAsync(() async {
        await seed(vault, 300);
        final main = await vault.history('f1', 'm300');
        // Revise turn 100, 200 turns above the end.
        await say(vault, 'revised', 'm99');
        await say(vault, 'answer', 'revised');
        reads.clear();
        final fork = await vault.history('f1', 'answer', known: main);
        sameAs(fork, await branchOf(vault, 'answer'));
        expect(reads.single.full, isFalse);
        expect(reads.single.rows, lessThanOrEqualTo(2 + 64));
        // Back to the main branch from the fork.
        reads.clear();
        sameAs(
          await vault.history('f1', 'm300', known: fork),
          await branchOf(vault, 'm300'),
        );
        expect(reads.single.full, isFalse);
      });
    } finally {
      await tester.settle(vault.close(), 'the vault to close');
    }
  });

  testWidgets('warm-up waits while the app is hidden', (tester) async {
    void lifecycle(AppLifecycleState state) => unawaited(
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'flutter/lifecycle',
        const StringCodec().encodeMessage(state.toString()),
        null,
      ),
    );
    Future<void> step() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    final vault = (await tester.runAsync(Vault.open))!;
    final warmed = <String>[];
    debugBeforeWarmKeep = (id) async => warmed.add(id);
    try {
      await tester.runAsync(() async {
        // Nell is visited last, so her room opens and the others warm.
        for (final (id, name) in [
          ('b', 'Ruby'),
          ('c', 'Ines'),
          ('a', 'Nell'),
        ]) {
          await insertFigure(vault, id, name);
          await vault.append(id, null, null, 'assistant', 'Hello from $name');
          await vault.rememberRoom(id);
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          navigatorObservers: [keepNavigation],
          home: KeepStudio(vault, (_, _) async {}, (_) {}),
        ),
      );
      // Minimized on Windows and Ubuntu, or sent to the background on
      // Android, while the first room is still being read. Warm-up starts
      // once that read is shown.
      lifecycle(AppLifecycleState.hidden);
      await tester.pump();
      expect(WidgetsBinding.instance.lifecycleState, AppLifecycleState.hidden);
      final dynamic studio = tester.state(find.byType(KeepStudio));
      for (var i = 0; studio.current?.id != 'a'; i++) {
        if (i > 500) fail('Nell never opened');
        await step();
      }
      for (var i = 0; i < 30; i++) {
        await step();
      }
      expect(warmed, isEmpty, reason: 'no room is read while hidden');
      lifecycle(AppLifecycleState.resumed);
      for (var i = 0; warmed.length < 2; i++) {
        if (i > 500) fail('warm-up did not resume: $warmed');
        await step();
      }
      expect(warmed.toSet(), {'b', 'c'});
    } finally {
      // Frames only run while visible, and the studio leaves in a frame.
      lifecycle(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      var closed = false;
      final closing = vault.close().whenComplete(() => closed = true);
      for (var i = 0; !closed; i++) {
        if (i > 500) fail('the vault did not close');
        await step();
      }
      await closing;
    }
  });

  // A warm-up that waits in a starved idle task re-polls it on every
  // event-loop turn while a Ticker runs. Under the fake clock that loop never
  // ends and the tester grows by gigabytes, so the counting strategy below
  // lets a starved task through after 1,000 polls to keep this test bounded.
  testWidgets('warm-up waits out an animation without polling', (tester) async {
    Future<void> step() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }

    var starved = 0;
    final strategy = tester.binding.schedulingStrategy;
    tester.binding.schedulingStrategy =
        ({required priority, required scheduler}) {
          if (strategy(priority: priority, scheduler: scheduler)) return true;
          return ++starved > 1000;
        };
    addTearDown(() => tester.binding.schedulingStrategy = strategy);
    // Stands in for the typing reveal, a fling or any other animation that is
    // running when the first room is shown.
    final animation = Ticker((_) {})..start();
    addTearDown(animation.dispose);

    final vault = (await tester.runAsync(Vault.open))!;
    final warmed = <String>[];
    debugBeforeWarmKeep = (id) async => warmed.add(id);
    try {
      await tester.runAsync(() async {
        for (final (id, name) in [
          ('b', 'Ruby'),
          ('c', 'Ines'),
          ('a', 'Nell'),
        ]) {
          await insertFigure(vault, id, name);
          await vault.append(id, null, null, 'assistant', 'Hello from $name');
          await vault.rememberRoom(id);
        }
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          navigatorObservers: [keepNavigation],
          home: KeepStudio(vault, (_, _) async {}, (_) {}),
        ),
      );
      final dynamic studio = tester.state(find.byType(KeepStudio));
      for (var i = 0; studio.current?.id != 'a'; i++) {
        if (i > 500) fail('Nell never opened');
        await step();
      }
      for (var i = 0; i < 30; i++) {
        await step();
      }
      expect(warmed, isEmpty, reason: 'no room is read during an animation');
      expect(starved, 0, reason: 'nothing polls while the animation runs');
      animation.stop();
      for (var i = 0; warmed.length < 2; i++) {
        if (i > 500) fail('warm-up did not start after the animation');
        await step();
      }
      expect(warmed.toSet(), {'b', 'c'});
    } finally {
      animation.stop();
      await tester.pumpWidget(const SizedBox());
      var closed = false;
      final closing = vault.close().whenComplete(() => closed = true);
      for (var i = 0; !closed; i++) {
        if (i > 500) fail('the vault did not close');
        await step();
      }
      await closing;
    }
  });
}
