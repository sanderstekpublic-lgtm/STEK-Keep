// The room and the screens opened from it most, at twice the text size with
// motion turned off, on a phone and in a window. A row that no longer fits
// throws while it lays out. Screens not in the list below are not covered.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show KeepPalette, keepTheme;
import 'package:keep/keep_menu.dart';
import 'package:keep/message_card.dart';
import 'package:keep/navigation.dart';
import 'package:keep/room_tools.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

/// Android 14 enlarges small text far more than large text.
class _Curved extends TextScaler {
  const _Curved();
  @override
  double scale(double fontSize) =>
      fontSize < 38 ? fontSize + 12 : math.max(fontSize, 50);
  @override
  double get textScaleFactor => 2;
}

Widget _curved(Widget home) => MaterialApp(
  theme: keepTheme(KeepPalette.keep),
  builder: (c, child) => MediaQuery(
    data: MediaQuery.of(c).copyWith(textScaler: const _Curved()),
    child: child!,
  ),
  home: Scaffold(body: Center(child: home)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  setUpAll(loadFonts);

  testWidgets('a search result holds both its lines on Android 14', (t) async {
    await t.pumpWidget(
      _curved(
        const CommandPalette([
          KeepCommand('Album', 'Current Figure', Icons.photo_outlined, null),
          KeepCommand('Diary', 'Current Figure', Icons.menu_book, null),
        ]),
      ),
    );
    await t.pumpAndSettle();
    final row = find.widgetWithText(ListTile, 'Album');
    final area = t.getRect(row);
    expect(t.getRect(find.text('Album')).top, greaterThanOrEqualTo(area.top));
    expect(
      t
          .getRect(
            find.descendant(of: row, matching: find.textContaining('Current')),
          )
          .bottom,
      lessThanOrEqualTo(area.bottom),
    );
  });

  testWidgets('a menu grows with its labels on Android 14', (t) async {
    const label = 'Leave out of future replies';
    await t.pumpWidget(
      _curved(
        KeepMenu(
          tooltip: 'Actions',
          icon: const Icon(Icons.more_horiz),
          sections: [
            [KeepMenuAction(label, Icons.visibility_off_outlined, () {})],
          ],
        ),
      ),
    );
    await t.tap(find.byTooltip('Actions'));
    await t.pumpAndSettle();
    final text = t.renderObject<RenderParagraph>(
      find.descendant(of: find.text(label), matching: find.byType(RichText)),
    );
    expect(text.didExceedMaxLines, isFalse);
  });

  for (final (platform, size) in [
    (TargetPlatform.android, const Size(384, 832)),
    (TargetPlatform.windows, const Size(1440, 900)),
    (TargetPlatform.windows, const Size(720, 600)),
  ]) {
    testWidgets('$platform at $size holds large text without motion', (
      t,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = size;
        t.platformDispatcher
          ..textScaleFactorTestValue = 2
          ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
            disableAnimations: true,
          );
        addTearDown(t.view.reset);
        addTearDown(t.platformDispatcher.clearAllTestValues);
        await t.runAsync(seedVault);
        await t.openApp();
        final problems = <String>[];
        Future<void> look(String what) async {
          await t.rest();
          if (t.takeException() case final Object e) {
            problems.add('$what: ${'$e'.split('\n').first}');
          }
        }

        await look('room');
        final card = find.byType(MessageCard).hitTestable().first;
        if (platform == TargetPlatform.android) {
          await t.longPress(card);
          await look('message menu');
          keepNavigation.navigator!.pop();
        } else {
          await t.tap(card, buttons: kSecondaryMouseButton);
          await look('message menu');
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
        }
        await look('menu closed');
        for (final id in [
          'favorites',
          'date',
          'figures',
          'settings.appearance',
          'memory',
          'diary',
          'album',
          'voice',
          'profile',
        ]) {
          final reply = await t.settle(keepNavigation.handle('open $id'), id);
          if (!reply.startsWith('OK')) problems.add('$id: $reply');
          await look(id);
          if (keepNavigation.navigator!.canPop()) {
            keepNavigation.navigator!.pop();
          }
          await look('$id closed');
        }
        for (final id in ['osric', 'wren']) {
          t.studio.selectFigure(
            (t.studio.figures as List).firstWhere((f) => f.id == id),
          );
          await t.until(() => t.studio.current.id == id, id);
          await look(id);
        }
        t.view.viewInsets = const FakeViewPadding(bottom: 300);
        await look('keyboard');
        await t.closeApp();
        expect(problems, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
