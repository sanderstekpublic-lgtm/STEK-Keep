import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/media.dart';

void main() {
  test('four full portraits fill the large desktop row', () {
    final row = portraitRows(
      List.filled(4, 2 / 3),
      const Size(1600, 1000),
    ).single;
    // Leave room for gutters without tying the test to their exact width.
    expect(row.widths, hasLength(4));
    expect(row.widths.reduce((a, b) => a + b), greaterThanOrEqualTo(1600 * .9));
    for (final width in row.widths) {
      expect(width / row.height, closeTo(2 / 3, .001));
    }
    final single = portraitRows([2 / 3], const Size(1600, 1000)).single;
    expect(single.height, closeTo(row.height, 1));
  });

  test('mixed artwork preserves order and fits each viewport', () {
    final photos = List.generate(40, (i) => [0.1, 0.65, 1.0, 1.5, 6.0][i % 5]);
    for (final width in [272.0, 480.0, 700.0, 1040.0, 1600.0]) {
      var count = 0;
      for (final row in portraitRows(photos, Size(width, 720))) {
        expect(row.first, count);
        expect(row.height, inInclusiveRange(1, 600));
        expect(
          row.widths.reduce((a, b) => a + b) + 16 * (row.widths.length - 1),
          lessThanOrEqualTo(width + .001),
        );
        count += row.widths.length;
      }
      expect(count, 40);
    }
  });
}
