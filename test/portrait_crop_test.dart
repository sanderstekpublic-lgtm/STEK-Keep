import 'dart:typed_data';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show KeepPalette, keepTheme;
import 'package:keep/portrait_crop.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

void main() {
  const wide = Size(1600, 900), upright = Size(900, 1600);
  double shown(Size source, Rect crop) =>
      source.aspectRatio * crop.width / crop.height;

  test('upright framing starts at the top square and keeps wide art whole', () {
    final crop = mobilePortraitFrame(upright);
    expect(crop, const Rect.fromLTWH(0, 0, 1, 9 / 16));
    expect(shown(upright, crop), 1);
    expect(mobilePortraitFrame(wide), fullPortrait);
    expect(mobilePortraitFrame(const Size(800, 800)), fullPortrait);
  });

  test('a shape is the largest rectangle of that shape inside the photo', () {
    for (final source in [wide, upright, const Size(1000, 1000)]) {
      for (final shape in cropShapes(source).skip(1)) {
        final crop = shapedCrop(source, fullPortrait, shape);
        expect(shown(source, crop), closeTo(shape.aspect, 1e-9));
        expect(crop.left >= 0 && crop.top >= 0, isTrue);
        expect(crop.right <= 1 && crop.bottom <= 1, isTrue);
        expect(crop.width == 1 || crop.height == 1, isTrue);
        expect(cropShape(source, crop), shape);
      }
    }
  });

  test('a wide photo takes a tall shape from its middle', () {
    final crop = shapedCrop(wide, fullPortrait, CropShape.tall);
    expect(crop.top, 0);
    expect(crop.height, 1);
    expect(crop.center.dx, closeTo(.5, 1e-9));
    expect(crop.width, closeTo(2 / 3 / (16 / 9), 1e-9));
  });

  test('a new shape stays on what the crop showed, inside the photo', () {
    const left = Rect.fromLTRB(0, .2, .3, .5);
    final crop = shapedCrop(wide, left, CropShape.square);
    expect(crop.left, 0);
    expect(crop.height, 1);
    expect(shown(wide, crop), closeTo(1, 1e-9));
    const right = Rect.fromLTRB(.8, 0, 1, 1);
    expect(shapedCrop(wide, right, CropShape.medium).right, closeTo(1, 1e-9));
  });

  test('Original is the whole photo and names every crop of its shape', () {
    expect(
      shapedCrop(wide, const Rect.fromLTRB(0, 0, .3, 1), CropShape.original),
      fullPortrait,
    );
    expect(cropShape(wide, fullPortrait), CropShape.original);
    expect(
      cropShape(wide, const Rect.fromLTRB(.1, .2, .6, .7)),
      CropShape.original,
    );
    expect(cropShape(wide, const Rect.fromLTRB(0, 0, .9, .5)), isNull);
  });

  test('a shape equal to the photo is offered once, as Original', () {
    expect(cropShapes(const Size(800, 800)), isNot(contains(CropShape.square)));
    expect(
      cropShapes(const Size(800, 1000)),
      isNot(contains(CropShape.medium)),
    );
    expect(cropShapes(wide), CropShape.values);
  });

  test('every shape offered on a very long photo can be saved', () {
    for (final source in const [
      Size(16000, 1000),
      Size(18000, 1000),
      Size(25000, 1000),
      Size(1000, 16000),
      Size(1000, 25000),
    ]) {
      for (final shape in cropShapes(source)) {
        expect(
          shapedCrop(source, fullPortrait, shape).shortestSide,
          greaterThan(.049),
          reason: '$shape of $source',
        );
      }
      expect(mobilePortraitFrame(source).shortestSide, greaterThan(.049));
    }
    expect(
      cropShapes(const Size(16000, 1000)),
      isNot(contains(CropShape.tall)),
    );
  });

  testWidgets('the arrow keys move the crop and + zooms it', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1000, 800);
    addTearDown(t.view.reset);
    const source = Size(300, 600);
    final photo = (await t.runAsync(
      () => invented(Colors.teal, Colors.black, size: source),
    ))!;
    Map<PortraitVariant, Rect>? saved;
    await t.pumpWidget(
      MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => saved = await editPortraitCrop(
              context,
              Uint8List.fromList(photo),
              const {},
            ),
            child: const Text('Crop'),
          ),
        ),
      ),
    );
    await t.tap(find.text('Crop'));
    await t.until(() => find.text('Square').evaluate().isNotEmpty, 'the page');
    await t.pumpAndSettle();
    await t.tap(find.text('Square'));
    await t.pumpAndSettle();
    final photoInFrame = find.descendant(
      of: find.bySemanticsLabel('Portrait crop'),
      matching: find.byType(ClipRRect),
    );
    Focus.of(t.element(photoInFrame.first)).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.equal, character: '+');
    await t.pump();
    await t.tap(find.text('Save'));
    await t.until(() => saved != null, 'the crop');
    final start = shapedCrop(source, fullPortrait, CropShape.square);
    final crop = saved!.values.single;
    expect(crop.center.dy, greaterThan(start.center.dy));
    expect(crop.width, lessThan(start.width));
    expect(shown(source, crop), closeTo(1, 1e-9));
  });
}
