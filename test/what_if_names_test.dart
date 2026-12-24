import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/navigation.dart';
import 'package:keep/studio.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite_async/sqlite_async.dart';

import 'support/room.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();

  Future<Vault> studio() async {
    final vault = await Vault.open();
    addTearDown(vault.close);
    return vault;
  }

  Future<String> insertFigure(Vault vault, String id, String name) async {
    await vault.db.writeTransaction(
      (tx) => Figure(id: id, name: name, soul: 'You are $name.').insert(tx),
    );
    return id;
  }

  // Before K1.0, deleting the original left its What If as a root of its own.
  // Such rooms are still in upgraded vaults.
  Future<void> detach(SqliteWriteContext tx) async {
    await tx.execute('UPDATE figures SET parentFigure=NULL');
    await tx.execute("DELETE FROM figures WHERE id='p'");
  }

  Future<(Vault, String)> detached() async {
    final v = await studio();
    await insertFigure(v, 'p', 'Ada');
    final first = await v.createWhatIf(await v.figure('p'), 'A late train.');
    await v.db.writeTransaction(detach);
    final room = await v.figure(first);
    expect(room.parentFigure, isNull);
    expect(room.label, 'What If');
    return (v, first);
  }

  group('a detached What If and its own rooms', () {
    test('a new room never takes the detached room’s name', () async {
      final (v, first) = await detached();
      final second = await v.createWhatIf(
        await v.figure(first),
        'The next station.',
      );
      expect((await v.figure(second)).parentFigure, first);
      expect((await v.figure(second)).label, 'What If 2');
      await expectLater(
        v.createWhatIf(
          await v.figure(first),
          'Another evening.',
          title: 'what if',
        ),
        throwsA(isA<FormatException>()),
      );
      // The next open keeps the room the owner was using as it was.
      await v.db.writeTransaction(reconcileRoomNames);
      expect((await v.figure(first)).label, 'What If');
      expect((await v.figure(second)).label, 'What If 2');
    });

    test('a rename never takes the detached room’s name', () async {
      final (v, first) = await detached();
      final second = await v.createWhatIf(
        await v.figure(first),
        'The next station.',
        title: 'Platform four',
      );
      await expectLater(
        v.renameWhatIf(await v.figure(second), 'What If'),
        throwsA(isA<FormatException>()),
      );
      expect((await v.figure(second)).label, 'Platform four');
      // The detached room may keep its own name when renamed.
      await v.renameWhatIf(await v.figure(first), 'What If');
      expect((await v.figure(first)).label, 'What If');
    });

    testWidgets('the New What If suggestion matches the name it will get', (
      tester,
    ) async {
      final vault = (await tester.runAsync(Vault.open))!;
      Future<void> pumpUntil(bool Function() ready, String description) async {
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

      try {
        await tester.runAsync(() async {
          await insertFigure(vault, 'p', 'Ada');
          final first = await vault.createWhatIf(
            await vault.figure('p'),
            'A late train.',
          );
          await vault.db.writeTransaction(detach);
          await vault.rememberRoom(first);
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: keepTheme(
              KeepPalette.keep,
            ).copyWith(platform: TargetPlatform.windows),
            navigatorObservers: [keepNavigation],
            home: KeepStudio(vault, (_, _) async {}, (_) {}),
          ),
        );
        await pumpUntil(
          () => find.byType(TextField).evaluate().isNotEmpty,
          'room',
        );
        var opened = false;
        keepNavigation
            .handle('open what-if.create')
            .whenComplete(() => opened = true);
        await pumpUntil(() => opened, 'New What If');
        await tester.pumpAndSettle();
        expect(find.text('New What If'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.hintText == 'What If 2',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.settle(vault.close(), 'the vault to close');
      }
    });
  });

  group('names older versions gave rooms', () {
    test('a typed “What if · <Figure name>” is refused', () async {
      final v = await studio();
      await insertFigure(v, 'ada', 'Ada');
      await expectLater(
        v.createWhatIf(
          await v.figure('ada'),
          'A late train.',
          title: 'What if · Ada',
        ),
        throwsA(isA<FormatException>()),
      );
      final room = await v.createWhatIf(
        await v.figure('ada'),
        'A late train.',
        title: 'The last train',
      );
      for (final typed in ['What if · Ada', ' what if · ada ']) {
        await expectLater(
          v.renameWhatIf(await v.figure(room), typed),
          throwsA(isA<FormatException>()),
        );
      }
      await expectLater(
        v.saveFigure(
          room,
          const {},
          opened: await v.figure(room),
          roomName: 'What if · Ada',
        ),
        throwsA(isA<FormatException>()),
      );
      await v.db.writeTransaction(reconcileRoomNames);
      expect((await v.figure(room)).label, 'The last train');
    });

    test('a Figure rename cannot turn a room name into an old one', () async {
      final v = await studio();
      await insertFigure(v, 'ada', 'Ada');
      final room = await v.createWhatIf(
        await v.figure('ada'),
        'A late train.',
        title: 'What if · Bob',
      );
      // The What If's own Figure name.
      await expectLater(
        v.saveFigure(room, const {'name': 'Bob'}, opened: await v.figure(room)),
        throwsA(isA<FormatException>()),
      );
      // The original's name, which the room's title is also read against.
      await expectLater(
        v.saveFigure('ada', const {
          'name': 'Bob',
        }, opened: await v.figure('ada')),
        throwsA(isA<FormatException>()),
      );
      // The room name and the Figure name together.
      await expectLater(
        v.saveFigure(
          room,
          const {'name': 'Cleo'},
          opened: await v.figure(room),
          roomName: 'What if · Cleo',
        ),
        throwsA(isA<FormatException>()),
      );
      expect((await v.figure(room)).name, 'Ada');
      expect((await v.figure('ada')).name, 'Ada');
      await v.db.writeTransaction(reconcileRoomNames);
      expect((await v.figure(room)).label, 'What if · Bob');
      // Any other Figure name is saved as before.
      await v.saveFigure(room, const {
        'name': 'Cleo',
      }, opened: await v.figure(room));
      expect((await v.figure(room)).name, 'Cleo');
    });
  });
}
