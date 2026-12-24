import 'dart:convert';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kPrimaryMouseButton, kSecondaryMouseButton;
import 'package:flutter/semantics.dart'
    show CustomSemanticsAction, SemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/figure_rail.dart';
import 'package:keep/keyboard_shortcuts.dart';
import 'package:keep/studio.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart' show useThrowawayVault;

void main() {
  test('elapsed time reads as a person would say it', () {
    final now = DateTime(2026, 12, 21, 12);
    String since(Duration gap) => sinceConversation(now.subtract(gap), now);
    expect(sinceConversation(null, now), 'No conversation yet');
    expect(since(const Duration(seconds: 20)), 'Last conversation just now');
    expect(since(const Duration(minutes: 1)), 'Last conversation 1 minute ago');
    expect(
      since(const Duration(minutes: 12)),
      'Last conversation 12 minutes ago',
    );
    expect(since(const Duration(hours: 5)), 'Last conversation 5 hours ago');
    expect(since(const Duration(days: 3)), 'Last conversation 3 days ago');
    expect(since(const Duration(days: 70)), 'Last conversation 2 months ago');
  });

  Figure figure(String id, String name, {String? parent, String? room}) =>
      Figure.fromRow({
        'id': id,
        'name': name,
        'parentFigure': parent,
        'scenarioTitle': room,
        'opened': room == null ? 0 : 1,
      });

  for (final expanded in [false, true]) {
    testWidgets('pins keep their order, expanded $expanded', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(400, 600);
      addTearDown(tester.view.reset);
      final groups = RoomGroup.from([
        figure('ada', 'Ada'),
        figure('train', 'Ada', parent: 'ada', room: 'The last train'),
        figure('frank', 'Frank'),
        figure('jessamine', 'Jessamine'),
        figure('nell', 'Nell'),
      ]);
      var pins = <String>['nell', 'gone'];
      final opened = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: expanded ? 240 : 52,
                child: StatefulBuilder(
                  builder: (context, update) => FigureRail(
                    face: (figure, size) => SizedBox.square(dimension: size),
                    groups: groups,
                    pins: pins,
                    current: 'train',
                    expanded: expanded,
                    onOpen: (group) => opened.add(group.root.id),
                    onPins: (next) => update(() => pins = next),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Finder chip(String name) => find.bySemanticsLabel(RegExp('^$name,'));
      List<String> order() => ([
        for (final name in ['Ada', 'Frank', 'Jessamine', 'Nell'])
          (name, tester.getTopLeft(chip(name)).dy),
      ]..sort((a, b) => a.$2.compareTo(b.$2))).map((e) => e.$1).toList();

      // A pin whose Figure is gone is ignored. The rest follow by name.
      expect(order(), ['Nell', 'Ada', 'Frank', 'Jessamine']);
      // The card says where the portrait returns you.
      expect(
        find.bySemanticsLabel(
          'Ada, The last train · What If, No conversation yet',
        ),
        findsWidgets,
      );

      Future<void> choose(String name, String action) async {
        await tester.tapAt(
          tester.getCenter(chip(name)),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }

      await choose('Jessamine', 'Pin');
      expect(pins, ['nell', 'jessamine']);
      await choose('Jessamine', 'Move up');
      expect(order(), ['Jessamine', 'Nell', 'Ada', 'Frank']);
      // Opening a room never moves a portrait.
      await tester.tap(chip('Frank'));
      await tester.pumpAndSettle();
      expect(opened, ['frank']);
      expect(order(), ['Jessamine', 'Nell', 'Ada', 'Frank']);
      // A pointer drags a pinned portrait to a new place.
      await tester.timedDrag(
        chip('Jessamine'),
        const Offset(0, 70),
        const Duration(milliseconds: 400),
        buttons: kPrimaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(pins, ['nell', 'jessamine']);
      await choose('Nell', 'Unpin');
      expect(order(), ['Jessamine', 'Ada', 'Frank', 'Nell']);
    });

    testWidgets('the keyboard opens a portrait’s menu, expanded $expanded', (
      tester,
    ) async {
      final groups = RoomGroup.from([
        figure('ada', 'Ada'),
        figure('jessamine', 'Jessamine'),
        figure('nell', 'Nell'),
      ]);
      var pins = <String>['nell'];
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: expanded ? 240 : 52,
                child: StatefulBuilder(
                  builder: (context, update) => FigureRail(
                    face: (figure, size) => SizedBox.square(dimension: size),
                    groups: groups,
                    pins: pins,
                    current: null,
                    expanded: expanded,
                    onOpen: (_) {},
                    onPins: (next) => update(() => pins = next),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Finder chip(String name) => find.bySemanticsLabel(RegExp('^$name,'));
      Future<void> focus(String name) async {
        final ink = find.descendant(
          of: chip(name),
          matching: find.byType(InkWell),
        );
        Focus.of(
          tester.element(
            find.descendant(of: ink, matching: find.byType(DecoratedBox)).first,
          ),
        ).requestFocus();
        await tester.pump();
      }

      await focus('Jessamine');
      await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pin'));
      await tester.pumpAndSettle();
      expect(pins, ['nell', 'jessamine']);
      await focus('Jessamine');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f10);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Move up'));
      await tester.pumpAndSettle();
      expect(pins, ['jessamine', 'nell']);
    });
  }

  // One Figure, Nell, on a rail [width] wide.
  Future<void> pumpNell(
    WidgetTester tester, {
    required double width,
    VoidCallback? onOpen,
    ValueChanged<List<String>>? onPins,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.windows),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: FigureRail(
              face: (figure, size) => SizedBox.square(dimension: size),
              groups: RoomGroup.from([figure('nell', 'Nell')]),
              pins: const [],
              current: null,
              expanded: true,
              onOpen: (_) => onOpen?.call(),
              onPins: onPins ?? (_) {},
            ),
          ),
        ),
      ),
    ),
  );
  // Built when used: the finder needs semantics, which only a running test has.
  Finder nell() => find.bySemanticsLabel(RegExp('^Nell,'));

  testWidgets('a screen reader pins from the portrait itself', (tester) async {
    List<String>? pins;
    await pumpNell(tester, width: 240, onPins: (next) => pins = next);
    final node = tester.getSemantics(nell());
    const pin = CustomSemanticsAction(label: 'Pin');
    expect(
      node.getSemanticsData().customSemanticsActionIds,
      contains(CustomSemanticsAction.getIdentifier(pin)),
    );
    node.owner!.performAction(
      node.id,
      SemanticsAction.customAction,
      CustomSemanticsAction.getIdentifier(pin),
    );
    expect(pins, ['nell']);
  });

  testWidgets('a long press after a right click opens at the portrait', (
    tester,
  ) async {
    await pumpNell(tester, width: 240);
    void hold() {
      final node = tester.getSemantics(nell());
      node.owner!.performAction(node.id, SemanticsAction.longPress);
    }

    Future<Offset> opened() async {
      await tester.pumpAndSettle();
      final at = tester.getTopLeft(find.text('Pin'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Pin'), findsNothing);
      return at;
    }

    hold();
    final centre = await opened();
    await tester.tapAt(
      tester.getTopLeft(nell()) + const Offset(6, 6),
      buttons: kSecondaryMouseButton,
    );
    expect(await opened(), isNot(centre));
    hold();
    expect(await opened(), centre);
  });

  testWidgets('a narrow window shows the whole hover card', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 600);
    addTearDown(tester.view.reset);
    var opened = 0;
    await pumpNell(tester, width: 290, onOpen: () => opened++);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(390, 590));
    await mouse.moveTo(tester.getCenter(nell()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final card = find.textContaining('No conversation yet');
    expect(card, findsOneWidget);
    final shown = tester.getRect(card);
    expect(shown.left, greaterThanOrEqualTo(0));
    expect(shown.right, lessThanOrEqualTo(400));
    // The card lies over the row here, and a click still opens the room.
    expect(shown.overlaps(tester.getRect(nell())), isTrue);
    await mouse.down(tester.getCenter(nell()));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  group('in the room', () {
    useThrowawayVault();

    // Let SQLite's worker answer without advancing the fake clock.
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

    Future<Vault> room(
      WidgetTester tester,
      TargetPlatform platform,
      Size size,
      Future<void> Function(Vault vault) seed,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final vault = (await tester.runAsync(Vault.open))!;
      await tester.runAsync(() async {
        await vault.db.writeTransaction(
          (tx) => Figure(
            id: 'nell',
            name: 'Nell',
            soul: 'You are Nell.',
          ).insert(tx),
        );
        await seed(vault);
        await vault.rememberRoom('nell');
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep).copyWith(platform: platform),
          home: KeepStudio(vault, (_, _) async {}, (_) {}),
        ),
      );
      await pumpUntil(
        tester,
        () => find.byType(TextField).evaluate().isNotEmpty,
        'room',
      );
      return vault;
    }

    Future<void> leave(WidgetTester tester, Vault vault) async {
      await tester.pumpWidget(const SizedBox());
      await drain(tester, vault.close(), 'close');
    }

    testWidgets('a moved pin stays where it was put', (tester) async {
      const key = 'room.option.pinnedFigures';
      final vault = await room(
        tester,
        TargetPlatform.windows,
        const Size(1280, 800),
        (vault) async {
          await vault.db.writeTransaction(
            (tx) => Figure(
              id: 'jessamine',
              name: 'Jessamine',
              soul: 'You are Jessamine.',
            ).insert(tx),
          );
          await vault.db.execute('INSERT INTO preferences VALUES(?,?)', [
            key,
            jsonEncode(['nell', 'jessamine']),
          ]);
        },
      );
      try {
        // The Windows row fades in, and the fake clock never finishes the
        // fade, so the rail has no semantics nodes yet. Find the portraits
        // by their Semantics widgets instead.
        Finder chip(String name) => find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              (w.properties.label?.startsWith('$name,') ?? false),
        );
        await pumpUntil(
          tester,
          () => chip('Jessamine').evaluate().isNotEmpty,
          'rail',
        );
        List<String> order() => ([
          for (final name in ['Jessamine', 'Nell'])
            (name, tester.getTopLeft(chip(name)).dy),
        ]..sort((a, b) => a.$2.compareTo(b.$2))).map((e) => e.$1).toList();
        expect(order(), ['Nell', 'Jessamine']);
        await tester.pumpAndSettle();
        await tester.tapAt(
          tester.getCenter(chip('Jessamine')),
          buttons: kSecondaryMouseButton,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Move up'));
        // No database round trip yet: the new order shows at once.
        await tester.pumpAndSettle();
        expect(order(), ['Jessamine', 'Nell']);
        Future<String?> saved() async =>
            (await vault.db.getOptional(
                  'SELECT value FROM preferences WHERE key=?',
                  [key],
                ))?['value']
                as String?;
        // The saved order arrives through the preferences watch and agrees.
        for (
          var i = 0;
          await drain(tester, saved(), 'read') != '["jessamine","nell"]';
          i++
        ) {
          if (i > 100) fail('The new order was not saved');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await tester.pump();
        expect(order(), ['Jessamine', 'Nell']);
      } finally {
        await leave(tester, vault);
      }
    });

    testWidgets('a phone drawer shows no keyboard shortcuts', (tester) async {
      final vault = await room(
        tester,
        TargetPlatform.android,
        const Size(360, 760),
        (_) async {},
      );
      try {
        expect(find.byTooltip('Navigation (Ctrl+B)'), findsNothing);
        await tester.tap(find.byTooltip('Navigation'));
        await tester.pumpAndSettle();
        expect(find.text('Search Keep'), findsOneWidget);
        expect(find.text('Settings'), findsOneWidget);
        for (final keys in [
          'Ctrl+K',
          KeepShortcut.figures.keys.join('+'),
          KeepShortcut.settings.keys.join('+'),
        ]) {
          expect(find.text(keys), findsNothing, reason: keys);
        }
      } finally {
        await leave(tester, vault);
      }
    });

    testWidgets('a narrow Windows drawer keeps them', (tester) async {
      final vault = await room(
        tester,
        TargetPlatform.windows,
        const Size(700, 800),
        (_) async {},
      );
      try {
        await tester.tap(find.byType(EditableText).first);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('Search Keep'), findsOneWidget);
        expect(find.text('Ctrl+K'), findsOneWidget);
        expect(find.text(KeepShortcut.settings.keys.join('+')), findsOneWidget);
      } finally {
        await leave(tester, vault);
      }
    });
  });
}
