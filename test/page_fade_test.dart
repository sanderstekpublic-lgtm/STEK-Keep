import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('text fades into the page it scrolls out of', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(384, 832);
    addTearDown(t.view.reset);
    final program = (await t.runAsync(
      () => ui.FragmentProgram.fromAsset('shaders/midnight.frag'),
    ))!;
    const screen = ValueKey('screen');
    // Inside the glow, where a plain dark strip would show as a notch.
    const top = 170, height = 200, leaving = 40, arriving = 28;
    const bottom = top + height;
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    Future<int Function(int, int)> paint(
      PageBackground background, {
      required bool text,
      double at = 300,
      Color? surface,
    }) async {
      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(),
            child: RepaintBoundary(
              key: screen,
              child: KeepSurfaces(
                program,
                background,
                glow: KeepPalette.fuji.glow,
                child: KeepBackdrop(
                  child: Stack(
                    children: [
                      Positioned(
                        top: top.toDouble(),
                        left: 0,
                        right: 0,
                        height: height.toDouble(),
                        child: ColoredBox(
                          color: surface ?? const Color(0x00000000),
                          child: FadingEdges(
                            surface: surface,
                            child: ListView(
                              controller: scroll,
                              children: [
                                SizedBox(
                                  height: 1000,
                                  child: ColoredBox(
                                    color: Color(text ? 0xffffffff : 0),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      scroll.jumpTo(at);
      await t.pump();
      final box = t.renderObject<RenderRepaintBoundary>(find.byKey(screen));
      return (await t.runAsync(() async {
        final image = await box.toImage();
        final data = (await image.toByteData())!;
        final name = Platform.environment['KEEP_FADE_PICTURE'];
        if (name != null && text) {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          File(
            '$name-${background.name}.png',
          ).writeAsBytesSync(png!.buffer.asUint8List());
        }
        image.dispose();
        return (int x, int y) => data.getUint8(4 * (384 * y + x));
      }))!;
    }

    // From the edge inward, [rows] go from the page to clear text.
    void dissolves(List<int> rows, int page, String where) {
      expect(rows.first, closeTo(page, 12), reason: where);
      expect(rows.last, 255, reason: where);
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i], greaterThanOrEqualTo(rows[i - 1] - 2), reason: where);
      }
    }

    for (final (background, surface) in [
      for (final b in PageBackground.values) (b, null),
      (PageBackground.midnight, panel),
    ]) {
      final bare = await paint(background, text: false, surface: surface);
      final over = await paint(background, text: true, surface: surface);
      for (final x in [2, 60, 190, 380]) {
        final where = '$background $surface at $x';
        // Without text the strips cannot be told from the page around them.
        if (surface == null) {
          for (final y in [
            top, top + 8, top + leaving - 1, top + leaving, //
            bottom - arriving - 1, bottom - arriving, bottom - 8, bottom,
          ]) {
            expect(
              (bare(x, y) - bare(x, y - 1)).abs(),
              lessThanOrEqualTo(3),
              reason: '$where, seam at $y',
            );
          }
        }
        final leaves = [
          for (var y = top; y <= top + leaving; y++) over(x, y), //
        ];
        final arrives = [
          for (var y = bottom - 1; y >= bottom - arriving - 1; y--) over(x, y),
        ];
        dissolves(leaves, bare(x, top), '$where, top');
        dissolves(arrives, bare(x, bottom - 1), '$where, bottom');
        // What leaves thins out over a longer way than what arrives.
        expect(
          leaves.indexWhere((v) => v > 230),
          greaterThan(arrives.indexWhere((v) => v > 230)),
          reason: where,
        );
      }
      // Nothing at rest is dimmed: the first line at the start, the last at
      // the end.
      final start = await paint(background, text: true, at: 0);
      expect(start(190, top), 255);
      expect(start(190, bottom - 1), lessThan(60));
      final end = await paint(background, text: true, at: 800);
      expect(end(190, bottom - 1), 255);
      expect(end(190, top), lessThan(60));
    }
  });
}
