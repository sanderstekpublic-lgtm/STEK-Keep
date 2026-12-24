import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/first_start.dart' show passFirstStart;
import 'package:keep/main.dart' show KeepApp;
import 'package:keep/studio.dart' show KeepStudio;
import 'package:keep/vault.dart';

import 'support/room.dart' show useThrowawayVault;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final (root: _, :store) = useThrowawayVault();
  const restored = 'restore-aaaaaaaaaaaa';

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() ready,
    String description,
  ) async {
    final elapsed = Stopwatch()..start();
    while (!ready()) {
      if (elapsed.elapsed > const Duration(seconds: 5)) {
        fail('Timed out waiting for $description');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  // The main vault and one finished restore, each with a Figure.
  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
    for (final profile in ['studio', restored]) {
      final vault = await Vault.open(profile: profile);
      try {
        await vault.db.writeTransaction(
          (tx) => Figure(
            id: 'room',
            name: 'Nell',
            soul: 'You are Nell.',
          ).insert(tx),
        );
        if (profile != 'studio') await vault.markRestored();
      } finally {
        await vault.close();
      }
    }
  });

  // The vault list loads from disk after the error shows. Wait for the row
  // the test expects: real file work only advances inside runAsync, and a
  // listing still open at the end keeps Windows from deleting the folder.
  Future<void> launch(WidgetTester tester, String offered) async {
    await tester.runAsync(passFirstStart);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1440, 900);
    addTearDown(tester.view.reset);
    final program = (await tester.runAsync(
      () => ui.FragmentProgram.fromAsset('shaders/midnight.frag'),
    ))!;
    await tester.pumpWidget(KeepApp(program));
    await pumpUntil(
      tester,
      () => find.text(offered).evaluate().isNotEmpty,
      'the start to fail and list $offered',
    );
  }

  Future<void> enter(WidgetTester tester, String choice, String profile) async {
    await tester.tap(find.text(choice));
    await pumpUntil(
      tester,
      () => find.byType(KeepStudio).evaluate().isNotEmpty,
      'the room',
    );
    final vault = tester.widget<KeepStudio>(find.byType(KeepStudio)).vault;
    expect(vault.profile, profile);
    expect(store().values[Vault.activeProfileKey], profile);
    await tester.pumpWidget(const SizedBox());
    var closed = false;
    final closing = vault.close().whenComplete(() => closed = true);
    await pumpUntil(tester, () => closed, 'the vault to close');
    await closing;
  }

  testWidgets('a missing restored vault offers the main vault and backups', (
    tester,
  ) async {
    await seed(tester);
    store().values[Vault.activeProfileKey] = 'restore-0123456789ab';
    await launch(tester, 'Open main vault');
    expect(find.textContaining('no longer available'), findsOneWidget);
    expect(find.text('Open main vault'), findsOneWidget);
    expect(find.text('Open $restored'), findsOneWidget);
    expect(find.text('Open restore-0123456789ab'), findsNothing);
    expect(find.text('Open backup in a separate vault'), findsOneWidget);
    await enter(tester, 'Open main vault', 'studio');
  });

  testWidgets('a main vault without its key can switch to a restored one', (
    tester,
  ) async {
    await seed(tester);
    store().values.remove('keep.vaults.studio.sqlcipher');
    await launch(tester, 'Open $restored');
    expect(find.textContaining('needs its original key'), findsOneWidget);
    // The main vault is the one that failed; it is not offered again.
    expect(find.text('Open main vault'), findsNothing);
    expect(find.text('Open backup in a separate vault'), findsOneWidget);
    await enter(tester, 'Open $restored', restored);
    // Nothing was written for the main vault while it could not open.
    expect(store().values['keep.vaults.studio.sqlcipher'], isNull);
  });
}
