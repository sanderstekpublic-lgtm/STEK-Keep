import 'dart:async';

import 'package:keep/room_tools.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/composer_menu.dart';
import 'package:keep/keep_menu.dart';
import 'package:keep/model_label.dart';
import 'package:keep/provider_failure.dart';
import 'package:material_ui/material_ui.dart';

extension on WidgetTester {
  void screen(double width, double height) {
    view.devicePixelRatio = 1;
    view.physicalSize = Size(width, height);
    addTearDown(view.reset);
  }

  Future<void> show(Widget child) => pumpWidget(
    MaterialApp(
      theme: keepTheme(KeepPalette.keep),
      home: Scaffold(body: Center(child: child)),
    ),
  );

  /// Presses a button on a page that runs [open].
  Future<void> launch(void Function(BuildContext context) open) async {
    await show(
      Builder(
        builder: (c) =>
            TextButton(onPressed: () => open(c), child: const Text('Open')),
      ),
    );
    await tap(find.text('Open'));
    await pumpAndSettle();
  }
}

void main() {
  testWidgets('search finds an accented name typed without the accent', (
    t,
  ) async {
    await t.launch(
      (c) => showCommandPalette(c, const [
        KeepCommand('Café', 'Conversation', Icons.chat_bubble_outline, null),
        KeepCommand('Harbour', 'Conversation', Icons.chat_bubble_outline, null),
      ]),
    );
    await t.enterText(find.byType(TextField), 'cafe');
    await t.pump();
    expect(find.text('Café'), findsOneWidget);
    expect(find.text('Harbour'), findsNothing);
  });

  testWidgets('a room that arrives leaves the highlighted command in place', (
    t,
  ) async {
    var ran = '';
    final rooms = ValueNotifier(const <KeepCommand>[]);
    addTearDown(rooms.dispose);
    List<KeepCommand> build() => [
      ...rooms.value,
      for (final name in ['Album', 'Diary'])
        KeepCommand(name, 'Figure', Icons.tune, () => ran = name),
    ];
    await t.launch((c) async {
      final run = await showCommandPalette(
        c,
        build(),
        live: (changes: rooms, build: build),
      );
      run?.call();
    });
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pump();
    rooms.value = [
      KeepCommand(
        'Wren',
        'Figure',
        Icons.person_outline,
        () => ran = 'Wren',
        id: 'keep.tools.room.wren',
      ),
    ];
    await t.pump();
    expect(find.text('Wren'), findsOneWidget);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
    expect(ran, 'Diary');
  });

  // On Windows a press outside a text field takes the focus from it.
  testWidgets('clearing a search without results goes back to typing', (
    t,
  ) async {
    await t.launch(
      (c) => showCommandPalette(c, const [
        KeepCommand('Album', 'Figure', Icons.photo_outlined, null),
      ]),
    );
    await t.enterText(find.byType(TextField), 'lighthouse');
    await t.pump();
    await t.tap(find.text('Clear search'));
    await t.pumpAndSettle();
    expect(find.text('Album'), findsOneWidget);
    expect(
      t.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('the close button in the search box is a button of its own', (
    t,
  ) async {
    await t.launch((c) => showCommandPalette(c, const []));
    expect(
      t.getSemantics(
        find.descendant(
          of: find.byTooltip('Close search'),
          matching: find.byType(Icon),
        ),
      ),
      isSemantics(isButton: true, isTextField: false, hasTapAction: true),
    );
    expect(find.bySemanticsIdentifier('keep.tools.search'), findsOneWidget);
  });

  testWidgets('the room menu names the Figure editor as Help does', (t) async {
    await t.show(const RoomActions({}));
    await t.tap(find.byTooltip('Conversation actions'));
    await t.pumpAndSettle();
    expect(find.text('Figure editor'), findsOneWidget);
  });

  for (final width in [390.0, 1100.0]) {
    testWidgets(
      'a keyboard enters a menu with only a branch to use at $width',
      (t) async {
        t.screen(width, 780);
        await t.show(
          KeepMenu(
            tooltip: 'Composer menu',
            icon: const Icon(Icons.add),
            sections: [
              const [
                KeepMenuAction('Attach a document', Icons.attach_file, null),
              ],
              [
                KeepSubmenu('What If', Icons.call_split, [
                  [KeepMenuAction('Main', Icons.person_outline, () {})],
                ]),
              ],
            ],
          ),
        );
        await t.sendKeyEvent(LogicalKeyboardKey.tab);
        await t.pumpAndSettle();
        await t.sendKeyEvent(LogicalKeyboardKey.enter);
        await t.pumpAndSettle();
        expect(
          Focus.of(t.element(find.text('What If'))).hasPrimaryFocus,
          isTrue,
        );
      },
    );
  }

  testWidgets('a message sheet keeps its groups apart', (t) async {
    t.screen(390, 780);
    await t.launch(
      (c) => showKeepSheet(c, null, [
        [KeepMenuAction('Read aloud', Icons.volume_up_outlined, () {})],
        const [],
        [
          KeepMenuAction(
            'Leave out of future replies',
            Icons.visibility_off_outlined,
            () {},
          ),
        ],
      ]),
    );
    final line = t.getCenter(find.byType(Divider)).dy;
    expect(line, greaterThan(t.getRect(find.text('Read aloud')).bottom));
    expect(
      line,
      lessThan(t.getRect(find.text('Leave out of future replies')).top),
    );
  });

  test('a capitalised qualifier is still part of a known model name', () {
    expect(
      ModelLabel.parse('Kimi-K3-Pro-Uncensored').display,
      'Kimi K3 Pro Uncensored',
    );
  });

  test('a refusal from the phone reads as its own sentence', () {
    expect(
      failureText(
        PlatformException(code: 'location', message: 'Choose a town.'),
      ),
      'Choose a town.',
    );
    expect(
      failureText(PlatformException(code: 'location')),
      contains('location'),
    );
  });

  testWidgets('a provider failure says what to do in one sentence', (t) async {
    final failure = ProviderFailure.interpret(null, status: 401);
    await t.show(Builder(builder: (c) => problemText(c, failure)));
    expect(
      t.widget<EditableText>(find.byType(EditableText).first).controller.text,
      'Authentication failed.\nCheck the API key for this provider.',
    );
  });

  testWidgets('a choice keeps its field, also beside one of the same value', (
    t,
  ) async {
    var kind = 'Short', sort = 'Short';
    late StateSetter update;
    await t.show(
      StatefulBuilder(
        builder: (_, change) {
          update = change;
          return Column(
            children: [
              optionField('Kind', kind, const [
                'Short',
                'Long',
              ], (v) => change(() => kind = v)),
              optionField('Sort', sort, const [
                'Short',
                'Long',
              ], (v) => change(() => sort = v)),
            ],
          );
        },
      ),
    );
    expect(t.takeException(), isNull);
    final fields = find.byType(DropdownButtonFormField<String>);
    final first = t.state<FormFieldState<String>>(fields.first);
    await t.tap(fields.first);
    await t.pumpAndSettle();
    await t.tap(find.text('Long').last);
    await t.pumpAndSettle();
    expect(kind, 'Long');
    expect(first.mounted, isTrue);
    expect(first.value, 'Long');
    // A value the page changes by itself shows as well.
    update(() => sort = 'Long');
    await t.pump();
    expect(t.state<FormFieldState<String>>(fields.last).value, 'Long');
  });

  testWidgets('Delete passes the comma of a count', (t) async {
    await t.show(countField(null, 'Context', '12345', (_) {}));
    await t.tap(find.byType(TextField));
    await t.pump();
    final text = t.widget<EditableText>(find.byType(EditableText)).controller;
    expect(text.text, '12,345');
    text.selection = const TextSelection.collapsed(offset: 2);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    expect(text.text, '12,345');
    await t.sendKeyEvent(LogicalKeyboardKey.delete);
    await t.pump();
    expect(text.text, '1,245');
    expect(text.selection, const TextSelection.collapsed(offset: 3));
  });

  for (final (width, wide) in [(360.0, false), (1000.0, true)]) {
    testWidgets('a notice keeps its margins at $width', (t) async {
      t.screen(width, 780);
      await t.launch((c) => notify(c, 'Saved.'));
      final box = t.getRect(
        find
            .descendant(
              of: find.byType(SnackBar),
              matching: find.byType(Material),
            )
            .first,
      );
      expect(box.left, greaterThan(0));
      expect(box.right, lessThan(width));
      if (wide) expect(box.width, 420);
    });
  }

  test('no button has a line around it, and a tone shows the keyboard', () {
    final theme = keepTheme(KeepPalette.keep);
    for (final style in [
      theme.iconButtonTheme.style!,
      theme.filledButtonTheme.style!,
      theme.textButtonTheme.style!,
      theme.outlinedButtonTheme.style!,
    ]) {
      for (final states in [
        <WidgetState>{},
        {WidgetState.focused},
      ]) {
        expect(style.side?.resolve(states) ?? BorderSide.none, BorderSide.none);
      }
      expect(style.overlayColor!.resolve({WidgetState.focused})!.a, isPositive);
    }
    // Material gives an outlined button a line of its own unless told not to.
    expect(theme.outlinedButtonTheme.style!.side, isNotNull);
    expect(theme.chipTheme.side, BorderSide.none);
  });

  group('an editor', () {
    final refusal = find.text('The disk is full.');

    testWidgets('shows a refused Save that lies below a long form', (t) async {
      t.screen(360, 640);
      await t.launch(
        (c) => editDraft<bool>(
          c,
          'Harbour',
          fields: (_, _, _) => [
            for (var i = 0; i < 12; i++)
              draftField(null, 'Field $i', '', (_) {}),
          ],
          accept: () => true,
          commit: (_) async => throw StateError('The disk is full.'),
        ),
      );
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(refusal.hitTestable(), findsOneWidget);
      expect(
        find.ancestor(
          of: refusal,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.liveRegion == true,
          ),
        ),
        findsOneWidget,
      );
      // The same refusal comes back into view on a second try.
      Scrollable.of(
        t.element(find.byType(TextFormField).first),
      ).position.jumpTo(0);
      await t.pump();
      expect(refusal.hitTestable(), findsNothing);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(refusal.hitTestable(), findsOneWidget);
    });

    testWidgets('drops the last refusal while it saves again', (t) async {
      final second = Completer<bool>();
      var tries = 0;
      await t.launch(
        (c) => editDraft<bool>(
          c,
          'Harbour',
          fields: (_, _, _) => [draftField(null, 'Name', '', (_) {})],
          accept: () => true,
          commit: (_) async {
            if (tries++ == 0) throw StateError('The disk is full.');
            return second.future;
          },
        ),
      );
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(refusal, findsOneWidget);
      await t.tap(find.text('Save'));
      await t.pump();
      expect(refusal, findsNothing);
      second.complete(true);
      await t.pumpAndSettle();
      expect(find.text('Harbour'), findsNothing);
      expect(tries, 2);
    });

    testWidgets('saves with Ctrl+S whatever its Save is called', (t) async {
      var saves = 0;
      await t.launch(
        (c) => editDraft<bool>(
          c,
          'Harbour',
          action: 'Save provider',
          fields: (_, _, _) => [
            draftField(null, 'Name', '', (_) {}, autofocus: true),
          ],
          accept: () => true,
          commit: (_) async {
            saves++;
            return true;
          },
        ),
      );
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyS);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await t.pumpAndSettle();
      expect(saves, 1);
    });

    testWidgets('stays open when Back closes a menu in it', (t) async {
      await t.launch(
        (c) => editDraft<bool>(
          c,
          'Speech',
          changed: () => false,
          fields: (_, _, _) => [
            KeepMenu(
              tooltip: 'Voice',
              icon: const Icon(Icons.expand_more),
              sections: [
                [KeepMenuAction('Carina', Icons.mic_none, () {})],
              ],
            ),
          ],
          accept: () => true,
        ),
      );
      await t.tap(find.byTooltip('Voice'));
      await t.pumpAndSettle();
      expect(find.text('Carina'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Carina'), findsNothing);
      expect(find.text('Speech'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text('Speech'), findsNothing);
    });
  });

  testWidgets('palette arrows and the search action execute the selected '
      'scoped command', (tester) async {
    var result = '';
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                final run = await showCommandPalette(context, [
                  KeepCommand(
                    'Actor model',
                    'Figure',
                    Icons.tune,
                    () => result = 'figure',
                  ),
                  KeepCommand(
                    'Default Actor model',
                    'Vault',
                    Icons.tune,
                    () => result = 'default',
                  ),
                ]);
                run?.call();
              },
              child: const Text('Search'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'actor');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(result, 'default');
  });
  for (final width in [390.0, 1100.0]) {
    testWidgets('Composer actions at width $width', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 780);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final draft = TextEditingController(text: '*waves*');
      addTearDown(draft.dispose);
      var directing = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: StatefulBuilder(
                builder: (context, update) => ComposerMenu(
                  draft: draft,
                  directing: directing,
                  toggleMode: () => update(() => directing = !directing),
                  acceptsImages: true,
                  attachDocument: () {},
                  attachPicture: () {},
                  addAside: () {},
                  screens: const {},
                ),
              ),
            ),
          ),
        ),
      );
      final plus = find.byTooltip('Composer menu');
      final mode = find.text('Director mode');
      expect(mode, findsNothing);
      await tester.tap(plus);
      await tester.pumpAndSettle();
      expect(find.text('Attach a picture'), findsOneWidget);
      await tester.tap(mode);
      await tester.pumpAndSettle();
      expect(directing, isTrue);
      expect(mode, findsNothing);
      expect(draft.text, '*waves*');
      await tester.tap(plus);
      await tester.pumpAndSettle();
      expect(find.text('Models'), findsNothing);
      expect(find.text('Room tools'), findsNothing);
      expect(find.text('Add narrator aside'), findsNothing);
      // The scene belongs to the room, so its header leads there.
      expect(find.text('Scene & narration'), findsNothing);
    });
    testWidgets('What If rooms in the composer menu at width $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 780);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final draft = TextEditingController();
      addTearDown(draft.dispose);
      var current = 'night';
      final ran = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: StatefulBuilder(
                builder: (context, update) => ComposerMenu(
                  draft: draft,
                  directing: false,
                  toggleMode: () {},
                  acceptsImages: false,
                  attachDocument: () {},
                  attachPicture: () {},
                  addAside: () {},
                  screens: {
                    for (final id in [
                      'what-if.create',
                      'what-if.rename',
                      'figure.delete',
                    ])
                      id: () async => ran.add(id),
                  },
                  rooms: [
                    for (final (id, label) in [
                      ('main', 'Main'),
                      ('night', 'The last train'),
                      ('long', 'A room name that runs on ' * 3),
                    ])
                      (
                        id: id,
                        label: label,
                        scenario: id != 'main',
                        current: id == current,
                        open: () => update(() => current = id),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final plus = find.byTooltip('Composer menu');
      Future<void> choose(String label) async {
        await tester.tap(plus);
        await tester.pumpAndSettle();
        // Rooms and their management sit one level in, never in the top list.
        expect(find.text('Main'), findsNothing);
        expect(find.text('Create What If'), findsNothing);
        await tester.tap(find.text('What If'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(find.text('Main'), findsNothing);
      }

      if (width < 600) {
        Future<void> press(LogicalKeyboardKey key) async {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
        }

        await tester.pumpAndSettle();
        await press(LogicalKeyboardKey.tab);
        await press(LogicalKeyboardKey.enter);
        final branch = find.text('What If');
        for (
          var i = 0;
          i < 6 && !Focus.of(tester.element(branch)).hasFocus;
          i++
        ) {
          await press(LogicalKeyboardKey.arrowDown);
        }
        expect(Focus.of(tester.element(branch)).hasFocus, isTrue);
        await press(LogicalKeyboardKey.enter);
        expect(find.text('Main'), findsOneWidget);
        await press(LogicalKeyboardKey.enter); // Back to the same branch.
        expect(find.text('Main'), findsNothing);
        await press(LogicalKeyboardKey.enter);
        await press(LogicalKeyboardKey.arrowDown);
        await press(LogicalKeyboardKey.enter);
      } else {
        await choose('Main');
      }
      expect(current, 'main');
      // Main has nothing to rename or delete.
      await tester.tap(plus);
      await tester.pumpAndSettle();
      await tester.tap(find.text('What If'));
      await tester.pumpAndSettle();
      expect(find.text('Rename What If'), findsNothing);
      expect(find.text('Delete What If'), findsNothing);
      await tester.tap(find.text('The last train'));
      await tester.pumpAndSettle();
      expect(current, 'night');
      await choose('Rename What If');
      await choose('Delete What If');
      await choose('Create What If');
      expect(ran, ['what-if.rename', 'figure.delete', 'what-if.create']);
    });
    testWidgets('Room switches and Figures in the composer menu at $width', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(width, 780);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final draft = TextEditingController();
      addTearDown(draft.dispose);
      var afterDark = false, busy = false;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomLeft,
              child: StatefulBuilder(
                builder: (context, change) {
                  update = change;
                  return ComposerMenu(
                    draft: draft,
                    directing: false,
                    toggleMode: () {},
                    acceptsImages: false,
                    attachDocument: () {},
                    attachPicture: () {},
                    addAside: () {},
                    screens: const {},
                    afterDark: afterDark,
                    toggleAfterDark: busy
                        ? null
                        : () => change(() => afterDark = !afterDark),
                  );
                },
              ),
            ),
          ),
        ),
      );
      final plus = find.byTooltip('Composer menu');
      Future<void> choose(String label) async {
        await tester.tap(plus);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await choose('After Dark');
      expect(afterDark, isTrue);
      // A reply in flight keeps the setting it was assembled with.
      update(() => busy = true);
      await tester.pump();
      await choose('After Dark');
      expect(afterDark, isTrue);
    });
  }
}
