// The card everybody sees once, new or upgraded: a place that is compared and
// forgotten, and the date of birth when the vault has none.
@TestOn('windows')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/editors.dart' show isAdult;
import 'package:keep/first_start.dart';
import 'package:keep/studio.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  setUpAll(loadFonts);

  void phone(WidgetTester t) {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(384, 832);
    addTearDown(t.view.reset);
  }

  Future<void> born(WidgetTester t, String date) async {
    await t.tap(find.text('Date of birth'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), date);
    await t.tap(find.text('OK'));
    await t.pumpAndSettle();
  }

  bool ready(WidgetTester t) =>
      t.widget<FilledButton>(find.byType(FilledButton)).onPressed != null;

  Future<void> enter(WidgetTester t) async {
    await t.tap(find.text('Continue'));
    await t.until(
      () => find.byType(KeepStudio).evaluate().isNotEmpty && t.studio.loaded,
      'the room',
    );
    await t.rest();
  }

  /// Starts again and expects the room, not the card.
  Future<void> reopen(WidgetTester t) async {
    await t.startApp();
    await t.until(
      () => find.byType(KeepStudio).evaluate().isNotEmpty && t.studio.loaded,
      'the room without the card',
    );
    await t.rest();
    await t.closeApp();
  }

  /// A vault from an earlier version, with [birthdate] when it was given.
  Future<void> earlier(WidgetTester t, String? birthdate) =>
      t.runAsync(() async {
        final vault = await Vault.open();
        await vault.db.writeTransaction((tx) async {
          await Figure(
            id: 'nell',
            name: 'Nell',
            soul: 'You are Nell.',
          ).insert(tx);
          if (birthdate != null) {
            await tx.execute(
              "INSERT INTO preferences VALUES('profile.birthdate',?)",
              [birthdate],
            );
          }
        });
        await vault.close();
      });

  testWidgets('California and New York stop, and the answer can change', (
    t,
  ) async {
    phone(t);
    await t.openFirstStart();
    await born(t, '01/01/1990');
    expect(ready(t), isFalse);
    await t.choosePlace('Country', 'United States');
    expect(ready(t), isFalse);
    for (final state in ['California', 'New York']) {
      await t.choosePlace('State', state);
      expect(find.textContaining('isn’t available'), findsOneWidget);
      expect(ready(t), isFalse);
    }
    await t.choosePlace('State', 'New Jersey');
    expect(ready(t), isTrue);
    await enter(t);

    // Only the date is left behind, and the card does not come back.
    final vault = t.widget<KeepStudio>(find.byType(KeepStudio)).vault;
    final kept = await t.settle(
      vault.db.getAll('SELECT key,value FROM preferences'),
      'preferences',
    );
    expect(
      kept.where((r) => r['key'] == 'profile.birthdate').single['value'],
      '1990-01-01',
    );
    expect('$kept', isNot(contains('Jersey')));
    expect('$kept', isNot(contains('United States')));
    await t.closeApp();
    await reopen(t);
  });

  test('29 February admits nobody a day early', () {
    final birth = DateTime(2010, 3, 1);
    expect(isAdult(birth, now: DateTime(2028, 2, 29)), isFalse);
    expect(isAdult(birth, now: DateTime(2028, 3, 1)), isTrue);
    final leap = DateTime(2008, 2, 29);
    expect(isAdult(leap, now: DateTime(2026, 2, 28)), isFalse);
    expect(isAdult(leap, now: DateTime(2026, 3, 1)), isTrue);
  });

  testWidgets('a place is found by its other names, or the list says so', (
    t,
  ) async {
    phone(t);
    await t.openFirstStart();
    Future<void> search(String text) async {
      await t.enterText(find.byType(TextField), text);
      await t.pumpAndSettle();
    }

    await t.tap(find.text('Country'));
    await t.pumpAndSettle();
    await search('zzz');
    expect(find.text('No matches'), findsOneWidget);
    for (final (typed, name) in [
      ('macau', 'Macao'),
      ("cote d'ivoire", 'Côte d’Ivoire'),
      ('cabo verde', 'Cape Verde'),
      ('east timor', 'Timor-Leste'),
      ('northern ireland', 'United Kingdom'),
    ]) {
      await search(typed);
      expect(find.widgetWithText(ListTile, name), findsOneWidget);
      expect(find.text('No matches'), findsNothing);
    }
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();

    await t.choosePlace('Country', 'United States');
    await t.tap(find.text('State'));
    await t.pumpAndSettle();
    await search('washington dc');
    expect(
      find.widgetWithText(ListTile, 'District of Columbia'),
      findsOneWidget,
    );
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    final vault = t.widget<FirstStart>(find.byType(FirstStart)).vault;
    await t.pumpWidget(const SizedBox());
    await t.settle(vault.close(), 'the vault to close');
  });

  testWidgets('a country without a list of states needs none', (t) async {
    phone(t);
    await t.openFirstStart();
    await t.choosePlace('Country', 'United States');
    await t.choosePlace('State', 'California');
    await t.choosePlace('Country', 'Norway');
    expect(find.text('State'), findsNothing);
    await born(t, '01/01/${DateTime.now().year - 10}');
    expect(find.textContaining('18 and over'), findsOneWidget);
    expect(ready(t), isFalse);
    await born(t, '01/01/1990');
    expect(ready(t), isTrue);
    await enter(t);
    await t.closeApp();
  });

  testWidgets('an upgrade asks for the place alone, once', (t) async {
    phone(t);
    await earlier(t, '1990-01-01');
    await t.openFirstStart();
    expect(find.text('Date of birth'), findsNothing);
    expect(find.textContaining('date of birth'), findsNothing);
    await t.choosePlace('Country', 'United States');
    await t.choosePlace('State', 'New York');
    expect(ready(t), isFalse);

    // Leaving on a refusal locks nobody out: the next start asks again.
    final vault = t.widget<FirstStart>(find.byType(FirstStart)).vault;
    await t.pumpWidget(const SizedBox());
    await t.settle(vault.close(), 'the vault to close');
    await t.openFirstStart();
    await t.choosePlace('Country', 'United States');
    await t.choosePlace('State', 'New Jersey');
    await enter(t);
    final room = t.widget<KeepStudio>(find.byType(KeepStudio)).vault;
    expect(
      await t.settle(room.declaredBirthday(), 'the date of birth'),
      DateTime(1990),
    );
    await t.closeApp();
    await reopen(t);
  });

  testWidgets('an upgrade without a date of birth asks for it', (t) async {
    phone(t);
    await earlier(t, null);
    await t.openFirstStart();
    await t.choosePlace('Country', 'Norway');
    expect(ready(t), isFalse);
    await born(t, '01/01/1990');
    await enter(t);
    await t.closeApp();
  });

  testWidgets('a saved date under 18 can be corrected', (t) async {
    phone(t);
    await earlier(t, '${DateTime.now().year - 10}-04-12');
    await t.openFirstStart();
    await t.choosePlace('Country', 'Norway');
    expect(find.textContaining('18 and over'), findsOneWidget);
    expect(ready(t), isFalse);
    await born(t, '01/01/1990');
    expect(ready(t), isTrue);
    await enter(t);
    await t.closeApp();
  });
}
