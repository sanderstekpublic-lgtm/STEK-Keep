import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:material_ui/material_ui.dart';

double contrast(Color a, Color b) {
  final l = a.computeLuminance() + .05;
  final r = b.computeLuminance() + .05;
  return l > r ? l / r : r / l;
}

void main() {
  test('reading and control surfaces stay neutral across all palettes', () {
    for (final palette in KeepPalette.values) {
      final theme = keepTheme(palette);
      final colors = theme.colorScheme;
      final selection = theme.listTileTheme.selectedTileColor!;
      for (final surface in [
        colors.surface,
        colors.surfaceContainerLow,
        theme.inputDecorationTheme.fillColor!,
      ]) {
        final channels = [surface.r, surface.g, surface.b]..sort();
        expect(
          channels.last - channels.first,
          lessThanOrEqualTo(4 / 255),
          reason: '${palette.label} tinted control $surface',
        );
        expect(contrast(colors.onSurface, surface), greaterThanOrEqualTo(4.5));
        expect(contrast(supportingText, surface), greaterThanOrEqualTo(6));
      }
      // Only the active item is tinted.
      for (final (foreground, background) in [
        (colors.onSurface, selection),
        (colors.onPrimary, colors.primary),
        (colors.onPrimaryContainer, colors.primaryContainer),
        (colors.onSecondaryContainer, colors.secondaryContainer),
        (colors.primary, colors.surface),
        (colors.onPrimaryContainer, selection),
        (colors.primary, ink),
        (colors.onSurfaceVariant, colors.surface),
      ]) {
        expect(
          contrast(foreground, background),
          greaterThanOrEqualTo(4.5),
          reason: '${palette.label}: $foreground on $background',
        );
      }
    }
  });

  test('text stays readable at the heart of the brightest glow', () {
    for (final palette in KeepPalette.values) {
      final light = litGlow(palette.glow, brightestGlow);
      expect(contrast(paper, light), greaterThan(7), reason: palette.label);
      expect(
        contrast(supportingText, light),
        greaterThan(3.5),
        reason: palette.label,
      );
      expect(litGlow(palette.glow, 1), palette.glow);
      expect(litGlow(palette.glow, 0), ink);
    }
  });

  test('an appearance no device could have chosen falls back', () {
    expect(appearanceOf(const {}).glow, 1);
    expect(appearanceOf(const {'glow': '40'}).glow, .4);
    expect(appearanceOf(const {'glow': '900'}).glow, brightestGlow);
    expect(appearanceOf(const {'glow': 'bright'}).glow, 1);
    expect(appearanceOf(const {}).text, 1);
    expect(appearanceOf(const {'textSize': '125'}).text, 1.25);
    expect(appearanceOf(const {'textSize': '900'}).text, largestText);
    expect(appearanceOf(const {'textSize': '0'}).text, smallestText);
    expect(appearanceOf(const {'textSize': 'large'}).text, 1);
  });

  testWidgets('the text size comes on top of the system’s', (t) async {
    late TextScaler page, picker;
    await t.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(textScaler: TextScaler.linear(1.1)),
        child: TextSized(
          .8,
          child: Builder(
            builder: (context) {
              page = MediaQuery.textScalerOf(context);
              return pickerText(
                context,
                Builder(
                  builder: (context) {
                    picker = MediaQuery.textScalerOf(context);
                    return const SizedBox();
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
    expect(page.scale(20), closeTo(17.6, .001));
    // Material squeezes the field of a picker that is smaller than designed.
    expect(picker.scale(20), 20);
  });

  test('AM/PM colors support both theme blending and picker selection', () {
    final initial = keepTheme(KeepPalette.keep);
    for (final palette in KeepPalette.values) {
      final theme = keepTheme(palette);
      final label = theme.timePickerTheme.dayPeriodTextColor!;
      expect(
        ThemeData.lerp(initial, theme, .5).timePickerTheme.dayPeriodTextColor,
        Color.lerp(muted, muted, .5),
      );
      expect(WidgetStateProperty.resolveAs<Color>(label, {}), muted);
      expect(
        WidgetStateProperty.resolveAs<Color>(label, {WidgetState.selected}),
        paper,
      );
    }
  });
}
