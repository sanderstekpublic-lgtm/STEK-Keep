import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/help.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'Find Figure guidance by example and read it on a narrow screen',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 740);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(theme: keepTheme(KeepPalette.keep), home: const HelpPage()),
      );
      await tester.enterText(find.byType(TextField), 'borrowed dish');
      await tester.pumpAndSettle();
      await tester.tap(find.text(figureWritingTitle));
      await tester.pumpAndSettle();
      expect(find.text('Give a habit a past'), findsOneWidget);
      for (final phrase in ['borrowed dish', 'Last Request']) {
        final paragraph = find.byWidgetPredicate(
          (w) => w is SelectableText && (w.data?.contains(phrase) ?? false),
        );
        await tester.scrollUntilVisible(
          paragraph,
          350,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(paragraph, findsOneWidget);
      }
    },
  );
}
