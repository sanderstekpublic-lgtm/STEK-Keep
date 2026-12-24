import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/navigation.dart';
import 'package:keep/studio.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

// The glow behind the page: it follows the thumb, is saved once let go, and
// is stored with the settings every paired device shares.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();

  testWidgets('the glow follows its slider and is saved for every device', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 860);
    addTearDown(t.view.reset);
    await t.runAsync(seedVault);
    await t.openApp();
    final db = t.widget<KeepStudio>(find.byType(KeepStudio)).vault.db;
    Future<String?> saved() async =>
        (await t.settle(
              db.getOptional(
                "SELECT value FROM preferences WHERE key='room.option.glow'",
              ),
              'the saved glow',
            ))?['value']
            as String?;
    Color shown() =>
        t.widget<KeepSurfaces>(find.byType(KeepSurfaces).first).glow;
    final glow = KeepPalette.keep.glow;

    await t.settle(
      keepNavigation.handle('open settings.appearance'),
      'Appearance',
    );
    await t.rest();
    // Glow, then Text size.
    expect(find.text('100%'), findsNWidgets(2));
    expect(shown(), glow);

    final slider = find.byType(Slider).first;
    final finger = await t.startGesture(t.getCenter(slider));
    await finger.moveBy(const Offset(400, 0));
    await t.pump();
    expect(shown(), litGlow(glow, brightestGlow));
    expect(await saved(), isNull);
    await finger.up();
    await t.rest();
    expect(await saved(), '200');
    expect(find.text('200%'), findsOneWidget);
    expect(shown(), litGlow(glow, brightestGlow));

    // None at all is a choice too, and a flat page has no glow to set.
    await t.drag(slider, const Offset(-600, 0));
    await t.rest();
    expect(await saved(), '0');
    expect(shown(), ink);
    await t.tap(find.text('Solid'));
    await t.rest();
    expect(find.byType(Slider), findsOneWidget);
    await t.closeApp();
  });

  testWidgets('the text grows when its slider is let go, on this device', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1280, 860);
    addTearDown(t.view.reset);
    await t.runAsync(seedVault);
    await t.openApp();
    final db = t.widget<KeepStudio>(find.byType(KeepStudio)).vault.db;
    Future<List<Object?>> saved() async => [
      for (final row in await t.settle(
        db.getAll(
          "SELECT key,value FROM preferences WHERE key GLOB '*textSize*'",
        ),
        'the saved text size',
      )) ...[row['key'], row['value']],
    ];
    double sized(String text) => MediaQuery.textScalerOf(
      t.element(find.text(text, findRichText: true)),
    ).scale(10);

    await t.settle(
      keepNavigation.handle('open settings.appearance'),
      'Appearance',
    );
    await t.rest();
    final finger = await t.startGesture(t.getCenter(find.byType(Slider).last));
    await finger.moveBy(const Offset(400, 0));
    await t.pump();
    // The sample shows it at once. The page waits, or the slider would move
    // away under the pointer.
    expect(sized('Ready to go?'), closeTo(15, .001));
    expect(sized('Text size'), 10);
    expect(await saved(), isEmpty);
    await finger.up();
    await t.rest();
    expect(sized('Text size'), closeTo(15, .001));
    expect(sized('Ready to go?'), closeTo(15, .001));
    expect(await saved(), [Vault.deviceChoices['textSize'], '150']);
    await t.closeApp();
  });
}
