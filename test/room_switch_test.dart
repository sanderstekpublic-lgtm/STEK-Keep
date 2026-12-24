// What a room switch builds. Rooms open within one frame because everything
// both rooms show stays as it is, every room is read before it is chosen, and
// the opening frame lays out only what is in view.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/figure_rail.dart' show FigureFace, FigureRail;
import 'package:keep/media.dart' show AssetImageView;
import 'package:keep/message_card.dart';
import 'package:keep/studio.dart' show debugBeforeWarmKeep, roomBudget;
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  tearDown(() => debugBeforeWarmKeep = null);

  void app(
    String what,
    Future<void> Function(WidgetTester t) act, {
    Future<void> Function()? seed,
  }) => testWidgets(what, (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1440, 900);
      addTearDown(t.view.reset);
      await t.runAsync(seedVault);
      if (seed != null) await t.runAsync(seed);
      await t.openApp();
      await act(t);
      await t.closeApp();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  Finder chip(String name) => find.descendant(
    of: find.byType(FigureRail),
    matching: find.bySemanticsLabel(RegExp('^$name,')),
  );
  T within<T extends Widget>(WidgetTester t, String name) => t.widget<T>(
    find.descendant(of: chip(name).first, matching: find.byType(T)).first,
  );
  // Stops at the frame that shows the room.
  Future<void> open(WidgetTester t, String id) async {
    t.studio.selectFigure(
      (t.studio.figures as List).firstWhere((f) => f.id == id),
    );
    await t.until(() => t.studio.current.id == id, id);
  }

  app('a switch leaves what both rooms show untouched', (t) async {
    final room = t.element(find.byType(TextField).first);
    final around = <Element>[];
    room.visitAncestorElements((e) {
      if (e.widget is SafeArea) around.add(e);
      return true;
    });
    final other = within<InkWell>(t, 'Wren');
    final search = t.widget(find.byTooltip('Search Keep\nCtrl+K'));
    final left = within<InkWell>(t, 'Nell');
    await open(t, 'osric');
    await t.rest();
    expect(within<InkWell>(t, 'Wren'), same(other));
    expect(t.widget(find.byTooltip('Search Keep\nCtrl+K')), same(search));
    expect(within<InkWell>(t, 'Nell'), isNot(same(left)));
    // The composer's surroundings, but a text field of its own: Undo must not
    // bring back what was typed in the other room.
    final now = t.element(find.byType(TextField).first);
    expect(now, isNot(same(room)));
    final still = <Element>[];
    now.visitAncestorElements((e) {
      if (e.widget is SafeArea) still.add(e);
      return true;
    });
    expect(still, around);
  });

  app('a portrait that was kept opens its Figure and follows the palette', (
    t,
  ) async {
    BoxBorder? ring(String name) => t
        .widgetList<DecoratedBox>(
          find.ancestor(
            of: find.descendant(
              of: chip(name).first,
              matching: find.byType(FigureFace),
            ),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((box) => (box.decoration as BoxDecoration).border)
        .nonNulls
        .first;
    await open(t, 'osric');
    await t.rest();
    final before = ring('Osric');
    final vault = t.studio.widget.vault as Vault;
    await t.settle(
      vault.db.execute(
        "INSERT INTO preferences VALUES('room.option.palette','robot')",
      ),
      'the palette',
    );
    await t.until(() => ring('Osric') != before, 'the palette on the rail');
    await t.tap(chip('Wren').first);
    await t.until(() => t.studio.current.id == 'wren', 'Wren');
    await t.rest();
    await t.tap(chip('Nell').first);
    await t.until(() => t.studio.current.id == 'nell', 'Nell');
  });

  app('the opening frame builds only the messages in view', (t) async {
    await open(t, 'wren');
    await t.rest();
    await open(t, 'nell');
    final cards = find.byType(MessageCard, skipOffstage: false);
    final page = t.getRect(find.byType(CustomScrollView).last);
    final first = cards.evaluate().toSet();
    for (final card in first) {
      expect(t.getRect(find.byWidget(card.widget)).overlaps(page), isTrue);
    }
    final built = {for (final card in first) card: card.widget};
    await t.pump();
    // The rest follows, and no card in view is built twice for it.
    expect(cards.evaluate().length, greaterThan(first.length));
    for (final MapEntry(key: card, value: widget) in built.entries) {
      expect(card.widget, same(widget));
    }
  });

  // Opens a room and says whether the loading frame stood in for it.
  Future<bool> waits(WidgetTester t, String id) async {
    var waited = false;
    t.studio.selectFigure(
      (t.studio.figures as List).firstWhere((f) => f.id == id),
    );
    await t.until(() {
      waited |= find.byType(CircularProgressIndicator).evaluate().isNotEmpty;
      return t.studio.current?.id == id;
    }, id);
    return waited;
  }

  final warmed = <String>[];
  app(
    'every room is read before it is chosen',
    (t) async {
      await t.until(() => warmed.length >= 10, 'the rooms: $warmed');
      expect(warmed.toSet(), {
        'osric', 'wren', //
        for (var n = 0; n < 8; n++) 'extra$n',
      });
      for (final id in ['extra0', 'extra7', 'osric']) {
        expect(await waits(t, id), isFalse, reason: id);
      }
    },
    seed: () async {
      warmed.clear();
      debugBeforeWarmKeep = (id) async => warmed.add(id);
      final vault = await Vault.open();
      await vault.db.writeTransaction((tx) async {
        for (var n = 0; n < 8; n++) {
          await Figure(
            id: 'extra$n',
            name: 'Extra $n',
            soul: 'You are Extra $n.',
          ).insert(tx);
        }
      });
      for (var n = 0; n < 8; n++) {
        await talk(vault, 'extra$n', 2, tag: 'extra$n-');
      }
      await vault.close();
    },
  );

  // Two of the long rooms fit what this device keeps. Three are too many.
  app(
    'the likeliest rooms are the last to give way',
    (t) async {
      await t.until(() => warmed.contains('short'), 'the rooms: $warmed');
      await t.rest();
      // The third long room did not fit. The short one after it did.
      expect(await waits(t, 'short'), isFalse);
      expect(await waits(t, 'long2'), isTrue);
      expect(await waits(t, 'long0'), isFalse);
      expect(await waits(t, 'long1'), isTrue);
    },
    seed: () async {
      warmed.clear();
      debugBeforeWarmKeep = (id) async => warmed.add(id);
      final vault = await Vault.open();
      const line = 'The ferry came in before the fog. ';
      final page = line * (roomBudget * 2 ~/ 5 ~/ 6 ~/ line.length);
      // The last one read is the likeliest after Nell, whose room opens.
      for (final id in ['short', 'long2', 'long1', 'long0']) {
        await vault.db.writeTransaction((tx) async {
          await Figure(id: id, name: id, soul: 'You are $id.').insert(tx);
        });
        await talk(vault, id, 14, tag: '$id-');
        if (id != 'short') {
          await vault.db.execute(
            'UPDATE messages SET body=? WHERE figure=? AND id IN '
            '(${[for (var n = 0; n < 6; n++) "'$id-$n'"].join(',')})',
            [page, id],
          );
        }
        await vault.rememberRoom(id);
      }
      await vault.rememberRoom('nell');
      await vault.close();
    },
  );

  testWidgets('the last photo never stands in for the next', (t) async {
    await t.runAsync(seedVault);
    final vault = (await t.runAsync(Vault.open))!;
    Future<void> show(String id) => t.pumpWidget(
      MaterialApp(
        home: AssetImageView(
          vault,
          id,
          width: 300,
          variant: PortraitVariant.desktop,
          frame: (_, image) => SizedBox(key: const Key('frame'), child: image),
        ),
      ),
    );
    RawImage? drawn() => t
        .widgetList<RawImage>(find.byType(RawImage))
        .where((raw) => raw.image != null)
        .firstOrNull;
    await show('nell-photo');
    await t.until(() => drawn() != null, 'the first photo');
    final frame = t.element(find.byKey(const Key('frame')));
    final first = drawn()!.image!.clone();
    addTearDown(first.dispose);
    await show('osric-photo');
    for (var n = 0; n < 200; n++) {
      final now = drawn()?.image;
      if (now != null) {
        expect(now.isCloneOf(first), isFalse);
        break;
      }
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    expect(drawn(), isNotNull);
    // Again with a photo whose size is known and whose decode is gone: now the
    // picture could be replaced in place, and would keep the last one's.
    await show('nell-photo');
    await t.until(() => drawn() != null, 'the first photo again');
    final again = drawn()!.image!.clone();
    addTearDown(again.dispose);
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await show('osric-photo');
    expect(find.byType(RawImage), findsOneWidget);
    expect(drawn()?.image?.isCloneOf(again), isNot(true));
    await t.until(() => drawn() != null, 'the second photo again');
    // What is laid out around the photo is updated, not built again.
    expect(t.element(find.byKey(const Key('frame'))), same(frame));
    await t.pumpWidget(const SizedBox());
    await t.settle(vault.close(), 'the vault to close');
  });
}
