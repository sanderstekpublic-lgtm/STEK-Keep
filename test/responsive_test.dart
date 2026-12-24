import 'dart:ui' show SemanticsAction, PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/appearance.dart';
import 'package:keep/composer_menu.dart';
import 'package:keep/model_label.dart';
import 'package:keep/preferences.dart';

void main() {
  test('catalog variants require complete tokens and unambiguous suffixes', () {
    // NanoGPT, OpenRouter, Arli shortlist and custom IDs.
    for (final (id, identity, variant) in [
      ('TEE/kimi-k3.1-pro', 'Kimi K3.1', 'Pro'),
      ('deepseek/deepseek-v4.1-flash', 'DeepSeek V4.1', 'Flash'),
      ('DeepSeek-V4.1-Flash-1017', 'DeepSeek V4.1', 'Flash'),
      ('Xiaomi/MiMo_v2.6_fLaSh', 'MiMo V2.6', 'Flash'),
      ('GLM-5.3', 'GLM 5.3', null),
      ('Qwen 4 Max', 'Qwen 4', 'Max'),
      for (final v in ['Ultra', 'Lite', 'Mini', 'Turbo', 'Preview'])
        ('Custom 3 $v', 'Custom 3', v),
    ]) {
      final result = ModelLabel.parse(id);
      expect(result.identity, identity, reason: id);
      expect(result.variant, variant, reason: id);
    }
    expect(
      ModelLabel.parse('Kimi-K3-Pro-uncensored').display,
      'Kimi K3 Pro uncensored',
    );
    expect(
      ModelLabel.parse('DeepSeek-V4.1-Flash-1017').display,
      'DeepSeek V4.1 Flash 1017',
    );
    for (final name in [
      'provider',
      'Professional',
      'Minimax',
      'flashlight',
      'pro_ject',
      'Alpha-Pro-Mini',
      'Kimi-K3-Pro-unrecognized',
      'Kimi-K3-Pro-Q4_K_M',
      'deepseek-v4-flash-0423:thinking',
      'Custom preview',
      'MiMo 2 Flash Preview',
      'FineTune-2-Pro-2026-10-01',
      'glimmer',
      'x' * 512,
    ]) {
      final label = ModelLabel.parse(name);
      expect(label.variant, isNull, reason: name);
      expect(label.display, name, reason: name);
    }
  });

  testWidgets('help stays separate from the setting and closes with Escape', (
    t,
  ) async {
    var opens = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: settingsLink(
            'models.director',
            'Director',
            () => opens++,
            'Reviews exchanges.',
          ),
        ),
      ),
    );
    final button = find.byTooltip('About Director');
    for (final suffix in ['', '.help']) {
      final node = t.getSemantics(
        find.bySemanticsIdentifier('keep.settings.models.director$suffix'),
      );
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      expect(node.isMergedIntoParent, isFalse);
    }
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    final point = t.getCenter(button);
    await mouse.addPointer(location: point);
    await mouse.moveTo(point);
    await t.pump();
    await mouse.down(point);
    await mouse.up();
    await t.pumpAndSettle();
    expect(find.text('Reviews exchanges.'), findsOneWidget);
    expect(opens, 0);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.tap(find.text('Director'));
    expect(opens, 1);
  });

  testWidgets(
    'conversation actions are reachable at large scale and dismiss without a selection',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 320);
      addTearDown(t.view.reset);
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      var choice = '';
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topRight,
              child: RoomActions({
                for (final id in [
                  'memory',
                  'diary',
                  'album',
                  'history',
                  'figure.identity',
                  'settings.appearance',
                  'last-request',
                ])
                  id: () async {
                    choice = id;
                  },
              }),
            ),
          ),
        ),
      );
      for (final dismiss in [true, false]) {
        await t.tap(find.byTooltip('Conversation actions'));
        await t.pumpAndSettle();
        if (dismiss) {
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
        } else {
          await t.ensureVisible(find.text('Conversation history'));
          await t.pumpAndSettle();
          await t.tap(find.text('Conversation history'));
        }
        await t.pumpAndSettle();
        expect(choice, dismiss ? '' : 'history');
        expect(find.text('Memory'), findsNothing);
      }
    },
  );

  testWidgets('Settings preserves search through resize and returns to draft', (
    t,
  ) async {
    final share = ValueNotifier(.34);
    addTearDown(share.dispose);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: [
                const TextField(),
                TextButton(
                  onPressed: () => dialog<void>(
                    context,
                    (_) => SettingsFrame(
                      child: PreferencesPage({}, (_, _) async {}, share, {
                        'portrait.size': () async {},
                        for (final group in settingsLinks.values)
                          for (final id in group.keys) id: () async {},
                      }),
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.enterText(find.byType(TextField), 'Unsent');
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'Appearance');
    for (final w in [719, 720, 721, 791, 792, 793, 1080, 1920, 3440, 360]) {
      t.view.physicalSize = Size(w.toDouble(), 900);
      await t.pumpAndSettle();
      final size = t.getSize(find.byType(PreferencesPage));
      expect(size.width, lessThanOrEqualTo(1080));
      expect(size.height, w < 720 ? 900 : 800);
      expect(
        t.widget<TextField>(find.byType(TextField).last).controller!.text,
        'Appearance',
      );
      expect(t.takeException(), isNull);
    }
    for (final h in [479, 480, 481]) {
      t.view.physicalSize = Size(1000, h.toDouble());
      await t.pumpAndSettle();
      expect(
        t.getSize(find.byType(PreferencesPage)).height,
        h < 480 ? h : h - 40,
      );
      expect(t.takeException(), isNull);
    }
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('Unsent'), findsOneWidget);
    expect(find.byType(SettingsFrame), findsNothing);
  });
}
