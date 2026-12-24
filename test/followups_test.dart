import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/appearance.dart';
import 'package:keep/backup.dart' show VaultPage;
import 'package:keep/conversation.dart' show Conversation, DailyReflection;
import 'package:keep/editors.dart' show editUserProfile;
import 'package:keep/lab.dart' show labRoom;
import 'package:keep/navigation.dart';
import 'package:keep/provider_failure.dart';
import 'package:keep/recollection.dart' show recollectionBasis;
import 'package:keep/studio.dart';
import 'package:keep/sync.dart' show VaultSync;
import 'package:keep/vault.dart';

import 'support/lab.dart';
import 'support/room.dart' show useThrowawayVault;

// Wave 1 follow-ups: typed text that must survive a changing room, drafts
// that must not close silently, and recall and Director sizing under a
// smaller declared context or a host that counts more.

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  tearDown(() => debugBeforeWarmKeep = null);

  Future<String> insertFigure(Vault vault, String id, String name) async {
    await vault.db.writeTransaction(
      (tx) => Figure(id: id, name: name, soul: 'You are $name.').insert(tx),
    );
    return id;
  }

  // Let SQLite's worker answer and deliver its callbacks to the widget
  // without advancing the fake clock past the composer's draft debounce.
  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() ready,
    String description,
  ) async {
    final elapsed = Stopwatch()..start();
    while (!ready()) {
      if (elapsed.elapsed > const Duration(seconds: 5)) {
        fail('Timed out waiting for $description');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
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

  Future<void> pumpStudio(
    WidgetTester tester,
    Vault vault, {
    Future<void> Function(Vault, Future<void>)? switchVault,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: keepTheme(KeepPalette.keep),
      navigatorObservers: [keepNavigation],
      home: KeepStudio(vault, switchVault ?? (_, _) async {}, (_) {}),
    ),
  );

  Future<void> close(WidgetTester tester, Vault vault) async {
    await tester.pumpWidget(const SizedBox());
    await drain(tester, vault.close(), 'vault close');
  }

  // Opening, then the owner's Hello, the reply to edit and the owner's next
  // message, which a late reply answers.
  Future<({String u1, String r1, String u2})> editableRoom(
    WidgetTester tester,
    Vault vault,
  ) async {
    late String u1, r1, u2;
    await tester.runAsync(() async {
      await insertFigure(vault, 'f1', 'Nell');
      final r0 = await vault.append('f1', null, null, 'assistant', 'Opening');
      u1 = await vault.append('f1', r0, r0, 'user', 'Hello');
      r1 = await vault.append('f1', u1, u1, 'assistant', 'Original reply');
      u2 = await vault.append('f1', r1, r1, 'user', 'And then?');
      await vault.rememberRoom('f1');
    });
    return (u1: u1, r1: r1, u2: u2);
  }

  Future<int> corrections(WidgetTester tester, Vault vault, String u1) async {
    final row = await tester.runAsync(
      () => vault.db.get(
        "SELECT count(*) n FROM messages WHERE figure='f1' AND role='assistant' AND body='Corrected' AND parent=?",
        [u1],
      ),
    );
    return row!['n'] as int;
  }

  // Runs first: keepNavigation is shared by every test in this file, and an
  // editor left open by another test would stand under the vault page too.
  testWidgets(
    'switching vaults keeps an editor that is open under the vault page',
    (tester) async {
      final vault = (await tester.runAsync(Vault.open))!;
      var switched = 0;
      final handedOver = <Vault>[];
      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'a', 'Nell');
          await vault.rememberRoom('a');
        });
        await pumpStudio(
          tester,
          vault,
          switchVault: (next, _) async {
            switched++;
            handedOver.add(next);
          },
        );
        final composer = find.byType(TextField);
        await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
        final dynamic studio = tester.state(find.byType(KeepStudio));
        final navigator = Navigator.of(tester.element(composer.first));
        Future<void> settle() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
        }

        // A named route outside the browsing set stands for a Figure editor
        // that Search Keep opened the vault page over.
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              settings: const RouteSettings(name: 'figure.identity'),
              builder: (_) => const Scaffold(body: Text('Unsaved Figure')),
            ),
          ),
        );
        await settle();
        Future<Object?> chooseOtherVault() async {
          unawaited(studio.openVault() as Future<void>);
          await pumpUntil(
            tester,
            () => find.byType(VaultPage).evaluate().isNotEmpty,
            'vault page',
          );
          await settle();
          final next = (await tester.runAsync(
            () => Vault.open(profile: 'other'),
          ))!;
          // A refused switch closes [next] itself. An accepted one hands it to
          // switchVault above, and the test closes it.
          final page = tester.widget<VaultPage>(find.byType(VaultPage));
          return drain(
            tester,
            page
                .select(next)
                .then<Object?>((_) => null, onError: (Object e) => e),
            'switch',
          );
        }

        final refused = await chooseOtherVault();
        expect(
          refused,
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Save or close the open editor'),
          ),
        );
        expect(switched, 0);
        navigator.pop();
        await settle();
        expect(find.text('Unsaved Figure'), findsOneWidget);

        // With the editor closed the same switch goes ahead.
        navigator.pop();
        await settle();
        expect(await chooseOtherVault(), isNull);
        expect(switched, 1);
      } finally {
        await close(tester, vault);
        for (final other in handedOver) {
          await drain(tester, other.close(), 'the vault to close');
        }
      }
    },
  );

  testWidgets('Edit reply waits for a room read that is still running', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      final (:u1, :r1, :u2) = await editableRoom(tester, vault);
      await pumpStudio(tester, vault);
      final composer = find.byType(TextField);
      await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
      final dynamic studio = tester.state(find.byType(KeepStudio));
      final Figure f = studio.current;
      final m = (studio.messages as List<Message>).firstWhere(
        (x) => x.id == r1,
      );
      final action = studio.replyAction('Edit reply', f, m) as Future<void>;
      final editor = find.byType(AlertDialog);
      await pumpUntil(tester, () => editor.evaluate().isNotEmpty, 'editor');
      // The reply to u2 commits and its refresh starts, but has not yet
      // published the new head when the owner presses Save.
      await tester.runAsync(
        () => vault.saveReply('f1', u2, u2, 'Late reply', id: 'r2'),
      );
      final read = studio.refresh() as Future<void>;
      await tester.enterText(
        find.descendant(of: editor, matching: find.byType(EditableText)),
        'Corrected',
      );
      await tester.tap(
        find.descendant(of: editor, matching: find.text('Save')),
      );
      await drain(tester, action, 'edit reply');
      await drain(tester, read, 'refresh');
      await tester.pump();
      expect(await corrections(tester, vault, u1), 1);
      expect(
        find.textContaining('The active conversation changed'),
        findsNothing,
      );
      expect(find.textContaining('The chat moved on'), findsNothing);
      expect(editor, findsNothing);
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets(
    'Edit reply says when the chat moved on and saves on a second press',
    (tester) async {
      final vault = (await tester.runAsync(Vault.open))!;
      try {
        final (:u1, :r1, :u2) = await editableRoom(tester, vault);
        await pumpStudio(tester, vault);
        final composer = find.byType(TextField);
        await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
        final dynamic studio = tester.state(find.byType(KeepStudio));
        final Figure f = studio.current;
        final m = (studio.messages as List<Message>).firstWhere(
          (x) => x.id == r1,
        );
        final action = studio.replyAction('Edit reply', f, m) as Future<void>;
        final editor = find.byType(AlertDialog);
        await pumpUntil(tester, () => editor.evaluate().isNotEmpty, 'editor');
        // The reply commits and no refresh has begun yet.
        await tester.runAsync(
          () => vault.saveReply('f1', u2, u2, 'Late reply', id: 'r2'),
        );
        await tester.enterText(
          find.descendant(of: editor, matching: find.byType(EditableText)),
          'Corrected',
        );
        final save = find.descendant(of: editor, matching: find.text('Save'));
        await tester.tap(save);
        final moved = find.textContaining('The chat moved on');
        await pumpUntil(tester, () => moved.evaluate().isNotEmpty, 'the cause');
        expect(find.textContaining('Select the intended branch'), findsNothing);
        expect(find.text('Corrected'), findsOneWidget);
        expect(await corrections(tester, vault, u1), 0);

        await tester.tap(save);
        await drain(tester, action, 'edit reply');
        await tester.pump();
        expect(await corrections(tester, vault, u1), 1);
        expect(editor, findsNothing);
      } finally {
        await close(tester, vault);
      }
    },
  );

  testWidgets('Revise keeps the typed text when the chat is erased meanwhile', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      final (:u1, r1: _, u2: _) = await editableRoom(tester, vault);
      await pumpStudio(tester, vault);
      final composer = find.byType(TextField);
      await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
      final dynamic studio = tester.state(find.byType(KeepStudio));
      final Figure f = studio.current;
      final m = (studio.messages as List<Message>).firstWhere(
        (x) => x.id == u1,
      );
      final action = studio.replyAction('Revise', f, m) as Future<void>;
      final editor = find.byType(AlertDialog);
      await pumpUntil(tester, () => editor.evaluate().isNotEmpty, 'editor');
      // A peer erases the conversation while the owner types.
      await tester.runAsync(() => vault.eraseHistory('f1'));
      await drain(tester, studio.refresh() as Future<void>, 'erase refresh');
      await tester.enterText(
        find.descendant(of: editor, matching: find.byType(EditableText)),
        'Hello again',
      );
      await tester.tap(
        find.descendant(of: editor, matching: find.text('Send revision')),
      );
      final cause = find.textContaining('no longer in the open chat');
      await pumpUntil(tester, () => cause.evaluate().isNotEmpty, 'the cause');
      expect(editor, findsOneWidget);
      expect(find.text('Hello again'), findsOneWidget);
      // Cancel is the owner's choice and closes without asking.
      await tester.tap(
        find.descendant(of: editor, matching: find.text('Cancel')),
      );
      await drain(tester, action, 'revise');
      await tester.pump();
      expect(editor, findsNothing);
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets('a changed profile asks before Back closes it', (tester) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      bool? saved;
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(
            body: Builder(
              builder: (c) => Center(
                child: TextButton(
                  onPressed: () async =>
                      saved = await editUserProfile(c, vault),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      final editor = find.byType(AlertDialog);
      Future<void> open() async {
        await tester.tap(find.text('Open'));
        await pumpUntil(tester, () => editor.evaluate().isNotEmpty, 'profile');
      }

      final ask = find.text('Discard your changes?');
      Finder inQuestion(String label) => find.descendant(
        of: find.widgetWithText(AlertDialog, 'Discard your changes?'),
        matching: find.text(label),
      );

      // Nothing changed: Back closes at once.
      await open();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(ask, findsNothing);
      expect(editor, findsNothing);
      expect(saved, isFalse);

      await open();
      await tester.enterText(
        find.descendant(of: editor, matching: find.byType(EditableText)).first,
        'Pat',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(ask, findsOneWidget);
      await tester.tap(inQuestion('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Pat'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(inQuestion('Discard'));
      await tester.pumpAndSettle();
      expect(editor, findsNothing);
      expect(saved, isFalse);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await drain(tester, vault.close(), 'vault close');
    }
  });

  testWidgets('warm-up does not keep a room deleted during its read', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    final reached = Completer<void>();
    final release = Completer<void>();
    debugBeforeWarmKeep = (id) {
      if (id != 'b' || reached.isCompleted) return Future.value();
      reached.complete();
      return release.future;
    };
    try {
      await tester.runAsync(() async {
        await insertFigure(vault, 'a', 'Nell');
        await insertFigure(vault, 'b', 'Ruby');
        final opening = await vault.append(
          'b',
          null,
          null,
          'assistant',
          'Hello from Ruby',
        );
        await vault.append('b', opening, opening, 'user', 'A private line');
        await vault.rememberRoom('b');
        await vault.rememberRoom('a');
      });
      await pumpStudio(tester, vault);
      await pumpUntil(tester, () => reached.isCompleted, 'warm read of b');
      final dynamic studio = tester.state(find.byType(KeepStudio));
      // A peer deletes b, and its refresh runs before warming caches b.
      await tester.runAsync(
        () => vault.db.execute("DELETE FROM figures WHERE id='b'"),
      );
      await drain(tester, studio.refresh() as Future<void>, 'delete refresh');
      release.complete();
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      // A new Figure under the same id. A copy kept from the read above
      // would open it warm, from memory of the deleted conversation.
      await tester.runAsync(() => insertFigure(vault, 'b', 'Ruby'));
      await drain(tester, studio.refresh('b') as Future<void>, 'open b');
      await tester.pump();
      expect(studio.current.id, 'b');
      expect(studio.messages, isEmpty);
      final lab = (await tester.runAsync(() => labRoom!('diagnostics')))!;
      final opened = lab
          .split('\n')
          .where((line) => line.startsWith('roomOpened='))
          .toList();
      expect(opened, hasLength(1));
      expect(opened.single, startsWith('roomOpened=cold'));
    } finally {
      if (!release.isCompleted) release.complete();
      await close(tester, vault);
    }
  });

  group('sizing', () {
    Future<Vault> studio() async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      return vault;
    }

    // Appends alternating turns, the owner first, and returns the last id.
    Future<String> branch(Vault vault, List<String> bodies) async {
      String? parent;
      for (final (i, body) in bodies.indexed) {
        parent = await vault.append(
          'room',
          parent,
          parent,
          i.isEven ? 'user' : 'assistant',
          body,
        );
      }
      return parent!;
    }

    test('a refused reflection is retried with fewer exchanges', () async {
      final vault = await studio();
      await insertFigure(vault, 'room', 'Nell');
      var refused = false;
      final lab = await serveLab((body, res) async {
        if (!refused) {
          refused = true;
          res.statusCode = 400;
          res.headers.contentType = ContentType.json;
          res.write(
            jsonEncode({
              'error': {
                'message':
                    "This model's maximum context length is 16384 tokens. However, you requested 19000 tokens.",
                'code': 'context_length_exceeded',
              },
            }),
          );
          await res.close();
          return;
        }
        return answer(res, body, '{"diary":"We spoke by the shore."}');
      });
      // 16384 - 1024 leaves the Director 15360 input tokens. Sixteen
      // exchanges of about 1200 estimated tokens each do not all fit.
      await vault.saveModel(
        'room',
        const ModelSettings(
          endpoint: 'provider:lab',
          model: 'test',
          budget: 1024,
        ),
        role: ModelRole.director,
      );
      await branch(vault, [
        for (var i = 0; i < 16; i++) ...[longText('T$i', 'shore', 600), 'Fine.'],
      ]);
      final sync = VaultSync(vault);
      addTearDown(sync.close);
      final session = Conversation(vault);
      addTearDown(session.finish);
      await expectLater(
        session.reflect('room', sync),
        throwsA(
          isA<ProviderFailure>().having(
            (e) => e.issues,
            'issues',
            contains(Issue.context),
          ),
        ),
      );
      await session.reflect('room', sync);
      int quoted(Map body) {
        final text = jsonEncode(body['messages']);
        return [
          for (var i = 0; i < 16; i++)
            if (text.contains('T$i shore')) i,
        ].length;
      }

      expect(lab.requests, hasLength(2));
      final first = quoted(lab.requests.first),
          retry = quoted(lab.requests.last);
      expect(first, greaterThan(1));
      expect(retry, inExclusiveRange(0, first));
    });

    test(
      'a wandering thought sees what the Actor sees under a declared context',
      () async {
        final vault = await studio();
        await insertFigure(vault, 'room', 'Nell');
        final lab = await serveLab(
          (body, res) => answer(res, body, 'The bread smelled of rain.'),
          context: 2800,
        );
        // 2800 - 1450 leaves the Actor 1350 input tokens and a 225-token
        // recall allowance. The route's own capacity would allow 2000.
        await vault.saveModel(
          'room',
          const ModelSettings(
            endpoint: 'provider:lab',
            model: 'test',
            budget: 1450,
          ),
        );
        await vault.db.execute(
          "INSERT INTO preferences VALUES('room.option.prepareWandering','on')",
        );
        final head = await branch(vault, [
          for (var i = 0; i < 10; i++) 'M$i line',
        ]);
        final history = await vault.history('room', head);
        // About 600 tokens, covering M0 to M7: within the route's allowance,
        // over the account's. The Actor would quote M4 to M9 instead.
        await vault.db.execute(
          'INSERT INTO recollections(figure,first,last,body,basis) VALUES(?,?,?,?,?)',
          [
            'room',
            history[0].id,
            history[7].id,
            'Earlier ${'shore ' * 300}',
            recollectionBasis(history.sublist(0, 8)),
          ],
        );
        final session = Conversation(vault);
        addTearDown(session.finish);
        await session.prepareWanderingThought(
          await vault.figure('room'),
          head,
          1,
          3,
          () => true,
        );
        final prompt = jsonEncode(lab.requests.single['messages']);
        expect(prompt, contains('M4 line'));
        expect(prompt, contains('M9 line'));
      },
    );
  });
}
