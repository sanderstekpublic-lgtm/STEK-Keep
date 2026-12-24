import 'dart:async';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/appearance.dart';
import 'package:keep/editors.dart' show editPrompt;
import 'package:keep/lab.dart' show labRoom;
import 'package:keep/navigation.dart';
import 'package:keep/room_tools.dart' show CommandPalette;
import 'package:keep/studio.dart';
import 'package:keep/sync.dart' show unsettledSettings;
import 'package:keep/transcript.dart' show dayLabel, messageTime;
import 'package:keep/vault.dart';

import 'support/room.dart' show useThrowawayVault;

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
    String description, {
    Duration? step,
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

  Future<void> pumpStudio(WidgetTester tester, Vault vault) =>
      tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          navigatorObservers: [keepNavigation],
          home: KeepStudio(vault, (_, _) async {}, (_) {}),
        ),
      );

  Future<void> close(WidgetTester tester, Vault vault) async {
    await tester.pumpWidget(const SizedBox());
    await drain(tester, vault.close(), 'vault close');
  }

  testWidgets('choosing the open room again cancels a switch still running', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      await tester.runAsync(() async {
        await insertFigure(vault, 'a', 'Nell');
        await insertFigure(vault, 'b', 'Ruby');
        await vault.rememberRoom('b');
        await vault.rememberRoom('a');
      });
      await pumpStudio(tester, vault);
      final composer = find.byType(TextField);
      await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
      final dynamic studio = tester.state(find.byType(KeepStudio));
      expect(studio.current.id, 'a');
      Figure pick(String id) =>
          (studio.figures as List<Figure>).firstWhere((f) => f.id == id);
      // Room a is still on screen while the switch to b saves its draft.
      studio.selectFigure(pick('b'));
      studio.selectFigure(pick('a'));
      await drain(tester, studio.refresh() as Future<void>, 'room switch');
      expect(studio.current.id, 'a');
      final last = await tester.runAsync(
        () => vault.db.get(
          'SELECT figure FROM room_state ORDER BY opened DESC LIMIT 1',
        ),
      );
      expect(last!['figure'], 'a');
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets('Edit reply survives a reply that lands while editing', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      late String u1, r1, u2;
      await tester.runAsync(() async {
        await insertFigure(vault, 'f1', 'Nell');
        final r0 = await vault.append('f1', null, null, 'assistant', 'Opening');
        u1 = await vault.append('f1', r0, r0, 'user', 'Hello');
        r1 = await vault.append('f1', u1, u1, 'assistant', 'Original reply');
        u2 = await vault.append('f1', r1, r1, 'user', 'And then?');
        await vault.rememberRoom('f1');
      });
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
      // The reply to u2 arrives and moves the head while the owner types.
      await tester.runAsync(
        () => vault.saveReply('f1', u2, u2, 'Late reply', id: 'r2'),
      );
      await drain(tester, studio.refresh() as Future<void>, 'refresh');
      await tester.enterText(
        find.descendant(of: editor, matching: find.byType(EditableText)),
        'Corrected',
      );
      await tester.tap(
        find.descendant(of: editor, matching: find.text('Save')),
      );
      await drain(tester, action, 'edit reply');
      await tester.pump();
      final saved = await tester.runAsync(
        () => vault.db.get(
          "SELECT count(*) n FROM messages WHERE figure='f1' AND role='assistant' AND body='Corrected' AND parent=?",
          [u1],
        ),
      );
      expect(saved!['n'], 1);
      expect(
        find.textContaining('The active conversation changed'),
        findsNothing,
      );
      expect(editor, findsNothing);
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets('a changed one-field editor asks before Esc, the scrim or Back', (
    tester,
  ) async {
    String? result;
    var closed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: Scaffold(
          body: Builder(
            builder: (c) => Center(
              child: TextButton(
                onPressed: () async {
                  result = await editPrompt(c, 'Edit reply', 'Original');
                  closed++;
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    Future<void> open() async {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    }

    final ask = find.text('Discard your changes?');
    Finder inQuestion(String label) => find.descendant(
      of: find.widgetWithText(AlertDialog, 'Discard your changes?'),
      matching: find.text(label),
    );

    // Nothing typed: Esc still closes at once.
    await open();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(ask, findsNothing);
    expect(closed, 1);
    expect(result, isNull);

    await open();
    await tester.enterText(find.byType(EditableText), 'Rewritten');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(ask, findsOneWidget);
    await tester.tap(inQuestion('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Rewritten'), findsOneWidget);
    expect(closed, 1);

    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(ask, findsOneWidget);
    // Esc on the question keeps the editor and its text.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(ask, findsNothing);
    expect(find.text('Rewritten'), findsOneWidget);
    expect(closed, 1);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(ask, findsOneWidget);
    await tester.tap(inQuestion('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(closed, 2);
    expect(result, isNull);
  });

  testWidgets('warm-up does not keep a room erased during its read', (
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
      // A peer's erase lands and its refresh runs before warming caches b.
      await tester.runAsync(() => vault.eraseHistory('b'));
      await drain(tester, studio.refresh() as Future<void>, 'erase refresh');
      release.complete();
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      await drain(tester, studio.refresh('b') as Future<void>, 'open b');
      await tester.pump();
      expect(studio.current.id, 'b');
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

  testWidgets('Search Keep opens once while a room read is running', (
    tester,
  ) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      await tester.runAsync(() async {
        await insertFigure(vault, 'a', 'Nell');
        await vault.rememberRoom('a');
      });
      await pumpStudio(tester, vault);
      final composer = find.byType(TextField);
      await pumpUntil(tester, () => composer.evaluate().isNotEmpty, 'room');
      final dynamic studio = tester.state(find.byType(KeepStudio));
      final read = studio.refresh() as Future<void>;
      // Ctrl+K pressed twice before the read finishes.
      unawaited(studio.tools() as Future<void>);
      unawaited(studio.tools() as Future<void>);
      await drain(tester, read, 'room read');
      await pumpUntil(
        tester,
        () => find.byType(CommandPalette).evaluate().isNotEmpty,
        'palette',
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(CommandPalette), findsOneWidget);
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets('an error in an empty vault can be dismissed', (tester) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      await pumpStudio(tester, vault);
      await pumpUntil(
        tester,
        () => find.text('Create a Figure').evaluate().isNotEmpty,
        'empty vault',
      );
      final dynamic studio = tester.state(find.byType(KeepStudio));
      await drain(
        tester,
        studio.guarded(() async {
              throw StateError('The import failed.');
            })
            as Future<void>,
        'failed action',
      );
      await tester.pump();
      expect(find.textContaining('The import failed.'), findsOneWidget);
      await tester.tap(find.byTooltip('Dismiss error'));
      await tester.pump();
      expect(find.textContaining('The import failed.'), findsNothing);
      expect(find.text('Create a Figure'), findsOneWidget);
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets('a message menu closes on a click in the chat and on Esc', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final vault = (await tester.runAsync(Vault.open))!;
    final written = DateTime.now();
    try {
      await tester.runAsync(() async {
        await insertFigure(vault, 'a', 'Nell');
        await vault.append('a', null, null, 'assistant', 'The lamp is lit.');
        await vault.rememberRoom('a');
      });
      await pumpStudio(tester, vault);
      final text = find.textContaining('The lamp is lit.', findRichText: true);
      await pumpUntil(tester, () => text.evaluate().isNotEmpty, 'room');
      await tester.pumpAndSettle();
      final row = find.text('Read aloud');
      Future<void> open() async {
        await tester.tap(text.first, buttons: kSecondaryMouseButton);
        await tester.pumpAndSettle();
        expect(row, findsOneWidget);
      }

      // The menu dates the message by the day it was written, which is no
      // longer today when midnight passes before the menu opens.
      await open();
      final dated = dayLabel(written, written.add(const Duration(days: 1)));
      expect(find.textContaining(RegExp('(Today|$dated), ')), findsOneWidget);
      // Inside the chat, clear of the menu.
      final chat = tester.getRect(find.byType(CustomScrollView).last);
      await tester.tapAt(chat.topLeft + const Offset(40, 40));
      await tester.pumpAndSettle();
      expect(row, findsNothing);

      await open();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(row, findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
      await close(tester, vault);
    }
  });

  testWidgets('the owner chooses which device’s settings stay', (tester) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      await tester.runAsync(() async {
        await insertFigure(vault, 'a', 'Nell');
        await vault.rememberRoom('a');
        await vault.db.execute(
          "INSERT INTO preferences VALUES('room.option.background','solid'),"
          "('sync.mine.room.option.background','midnight')",
        );
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpStudio(tester, vault);
      final title = find.text('Which settings should stay?');
      await pumpUntil(tester, () => title.evaluate().isNotEmpty, 'choice');
      await tester.pumpAndSettle();
      expect(find.textContaining('Background'), findsOneWidget);
      // There is no way past it but a choice.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(title, findsOneWidget);
      await tester.tap(find.byType(FilledButton).last);
      await tester.pumpAndSettle();
      expect(title, findsNothing);
      var left = ['unread'];
      final watch = unsettledSettings(vault).listen((keys) => left = keys);
      await pumpUntil(
        tester,
        () => left.isEmpty,
        'the choice to be saved',
        // The watch gathers changes for 30 ms.
        step: const Duration(milliseconds: 10),
      );
      unawaited(watch.cancel());
      final background = (await tester.runAsync(
        () => vault.db.get(
          "SELECT value FROM preferences WHERE key='room.option.background'",
        ),
      ))!['value'];
      expect(background, 'midnight');
    } finally {
      await close(tester, vault);
    }
  });

  testWidgets('message days are the days the vault recorded', (tester) async {
    final vault = (await tester.runAsync(Vault.open))!;
    try {
      late Message m;
      await tester.runAsync(() async {
        await insertFigure(vault, 'a', 'Nell');
        final id = await vault.append('a', null, null, 'assistant', 'Hello');
        m = (await vault.history('a', id)).single;
      });
      expect(
        DateTime.now().difference(messageTime(m)).inMinutes.abs(),
        lessThan(2),
      );
    } finally {
      await drain(tester, vault.close(), 'vault close');
    }
  });
}
