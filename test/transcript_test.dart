// The chat view on its own: where it goes, and what stays in view.
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/conversation.dart' show Inference;
import 'package:keep/figure_reply.dart' show FigureReply;
import 'package:keep/keep_menu.dart';
import 'package:keep/message_card.dart';
import 'package:keep/transcript.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final nell = Figure(id: 'nell', name: 'Nell', soul: 'You are Nell.');
  final chat = [
    for (var i = 0; i < 60; i++)
      Message(
        'm$i',
        i == 0 ? null : 'm${i - 1}',
        i.isEven ? 'user' : 'assistant',
        'Line $i.\n\nThe ferry was late again.',
        const [],
        DateTime(2025, 3, 3, i ~/ 3).microsecondsSinceEpoch,
      ),
  ];
  late TranscriptController controller;
  final view = GlobalKey<TranscriptState>();

  Future<void> show(
    WidgetTester t, {
    List<Message>? messages,
    Inference? pending,
    String? pendingId,
    String? openingId,
    bool touch = false,
    MessageActions Function(Message m, String? selected)? actions,
  }) => t.pumpWidget(
    MaterialApp(
      theme: keepTheme(KeepPalette.keep),
      home: Scaffold(
        body: Transcript(
          key: view,
          figure: nell,
          messages: messages ?? chat,
          controller: controller,
          favorites: const {},
          actions: actions ?? (_, _) => (sections: const [], quick: const []),
          pickDay: (_) {},
          touch: touch,
          pending: pending,
          pendingId: pendingId,
          openingId: openingId,
        ),
      ),
    ),
  );

  setUp(() => controller = TranscriptController());
  tearDown(() => controller.dispose());

  Finder line(int i) =>
      find.textContaining('Line $i.', findRichText: true).hitTestable();

  // The menu as the room builds it, noting for whom.
  (String, String?)? opened;
  MessageActions noting(Message m, String? selected) => (
    sections: [
      [KeepMenuAction('Copy', Icons.copy, () => opened = (m.id, selected))],
    ],
    quick: const [],
  );

  Future<void> copy(WidgetTester t) async {
    opened = null;
    await t.pumpAndSettle();
    await t.tap(find.text('Copy').hitTestable());
    await t.pumpAndSettle();
  }

  Future<void> select(WidgetTester t, int i) async {
    final box = t.getRect(line(i));
    final mouse = await t.startGesture(
      box.topLeft + const Offset(2, 10),
      kind: PointerDeviceKind.mouse,
    );
    await t.pump();
    await mouse.moveTo(box.topLeft + const Offset(40, 10));
    await t.pump();
    await mouse.up();
    await t.pumpAndSettle();
  }

  /// The card the arrow keys are on lies whole inside the view.
  void inView(WidgetTester t) {
    final card = find.byWidgetPredicate((w) => w is MessageCard && w.current);
    expect(card, findsOneWidget);
    final view = t.getRect(find.byType(CustomScrollView));
    final at = t.getRect(card);
    expect(at.top, greaterThanOrEqualTo(view.top - 1));
    expect(at.bottom, lessThanOrEqualTo(view.bottom + 1));
  }

  testWidgets('going to a message works while a reply is arriving', (t) async {
    // The waiting reply animates for as long as it waits.
    await show(t, pendingId: 'r1');
    await t.pump();
    expect(line(20), findsNothing);
    view.currentState!.land('m20');
    await t.pump();
    await t.pump();
    expect(line(20), findsOneWidget);
    final top = t.getTopLeft(line(20)).dy;

    // The reply lands. What the reader went to stays where it is.
    await show(
      t,
      messages: [
        ...chat,
        const Message('r1', 'm59', 'assistant', 'The boat is in.', [], 1),
      ],
    );
    await t.pumpAndSettle();
    expect(t.getTopLeft(line(20)).dy, moreOrLessEquals(top, epsilon: 1));

    // And the latest button still leads to the reply.
    view.currentState!.latest();
    await t.pumpAndSettle();
    expect(
      find.textContaining('The boat is in.', findRichText: true).hitTestable(),
      findsOneWidget,
    );
  });

  // A provider that does not stream delivers the whole reply, and it is saved
  // milliseconds later.
  testWidgets('a reply keeps typing when it is saved, and is then announced', (
    t,
  ) async {
    const frame = Duration(milliseconds: 16);
    final text = List.filled(40, 'The ferry was late again.').join(' ');
    final record = Inference(
      'Conversation',
      'nell',
      'p',
      'endpoint',
      '',
      [],
      null,
    );
    controller.following = true;
    await show(t, pending: record, pendingId: 'r1', openingId: 'r1');
    await t.pump();
    record.completeContent(text, 1);
    await t.pump(frame);
    await t.pump(frame);
    await t.pump(frame);
    final arriving = find.byWidgetPredicate(
      (w) => w is FigureReply && w.stream == record,
    );
    final landed = find.byWidgetPredicate(
      (w) => w is FigureReply && w.saved == text,
    );
    String painted(Finder reply) => t
        .widgetList<RichText>(
          find.descendant(of: reply, matching: find.byType(RichText)),
        )
        .map((w) => w.text.toPlainText())
        .join();
    final announced = find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.liveRegion == true,
    );
    final typing = t.state(arriving);
    expect(painted(arriving), isNotEmpty);
    expect(painted(arriving).length, lessThan(text.length));

    await show(
      t,
      messages: [
        ...chat,
        Message('r1', 'm59', 'assistant', text, const [], chat.last.created),
      ],
      openingId: 'r1',
    );
    await t.pump(frame);
    expect(t.state(landed), same(typing));
    expect(painted(landed).length, lessThan(text.length));
    expect(announced, findsNothing);
    await t.pumpAndSettle();
    expect(painted(landed), text);
    // Only the reply that just came in, not the ones the room opened with.
    expect(announced, findsOneWidget);
    expect(find.ancestor(of: announced, matching: landed), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    record.dispose();
  });

  testWidgets('moving up stops clear of the fade at the top', (t) async {
    await show(t);
    await t.pumpAndSettle();
    view.currentState!.focus.requestFocus();
    await t.pump();
    final top = t.getRect(find.byType(CustomScrollView)).top;
    for (var n = 0; n < 20; n++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      final card = find.byWidgetPredicate((w) => w is MessageCard && w.current);
      expect(
        t.getRect(card).top,
        greaterThanOrEqualTo(top + view.currentState!.fadeAbove - 1),
        reason: '$n',
      );
    }
    expect(controller.position.pixels, greaterThan(0));
  });

  testWidgets('Shift+End leaves the reader where they are', (t) async {
    await show(t);
    await t.pumpAndSettle();
    controller.jumpTo(2000);
    await t.pumpAndSettle();
    final seen = [
      for (var i = 0; i < chat.length; i++)
        if (line(i).evaluate().isNotEmpty) i,
    ];
    await select(t, seen[seen.length ~/ 2]);
    final at = controller.position.pixels;
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    expect(controller.position.pixels, at);
  });

  testWidgets('the menu of a message without a time names its speaker', (
    t,
  ) async {
    const message = Message('old', null, 'assistant', 'The boat is in.');
    await show(t, messages: const [message], actions: noting);
    await t.pumpAndSettle();
    view.currentState!.openMenu(message, const Offset(300, 200));
    await t.pumpAndSettle();
    expect(find.text('Nell'), findsOneWidget);
    expect(find.textContaining(RegExp('1969|1970')), findsNothing);
  });

  testWidgets('the arrow keys bring their message into view after scrolling', (
    t,
  ) async {
    await show(t);
    await t.pumpAndSettle();
    view.currentState!.focus.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    expect(view.currentState!.cursor, 'm59');
    controller.jumpTo(6000);
    await t.pumpAndSettle();
    expect(line(59), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await t.pumpAndSettle();
    final at = int.parse(view.currentState!.cursor!.substring(1));
    expect(line(at), findsOneWidget);
  });

  testWidgets('after End, the arrow keys still scroll', (t) async {
    await show(t);
    await t.pumpAndSettle();
    view.currentState!.focus.requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.pumpAndSettle();
    final end = controller.position.pixels;
    for (var n = 0; n < 15; n++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(line(59 - n), findsOneWidget, reason: '$n');
    }
    expect(controller.position.pixels, greaterThan(end));
    // End still leads all the way back.
    await t.sendKeyEvent(LogicalKeyboardKey.end);
    await t.pumpAndSettle();
    expect(line(59), findsOneWidget);
  });

  testWidgets('moving down keeps the whole message in view', (t) async {
    await show(t);
    await t.pumpAndSettle();
    view.currentState!.focus.requestFocus();
    await t.pump();
    for (var n = 0; n < 20; n++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
    }
    for (var n = 0; n < 12; n++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pumpAndSettle();
      inView(t);
    }
  });

  testWidgets('the Menu key opens the menu of the message in use', (t) async {
    await show(t, actions: noting);
    await t.pumpAndSettle();
    await select(t, 57);
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await copy(t);
    expect(opened?.$1, 'm57');
    expect(opened?.$2, isNotEmpty);
  });

  testWidgets('Copy forgets a selection that left the screen', (t) async {
    await show(t, actions: noting);
    await t.pumpAndSettle();
    await select(t, 57);
    controller.jumpTo(6000);
    await t.pumpAndSettle();
    controller.jumpTo(0);
    await t.pumpAndSettle();
    view.currentState!.openMenu(chat[57], const Offset(300, 200));
    await copy(t);
    expect(opened, ('m57', null));
  });
}
