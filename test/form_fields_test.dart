// What a form can get wrong without any error: text off the middle of its box,
// a failed download that reads as an empty catalog, a refusal nobody sees, and
// a control that does not say what it sets.
@TestOn('windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// Transitive through file_selector. Mocking the platform interface is the
// only way to answer a file picker without a window.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/conversation.dart' show Conversation, Inference;
import 'package:keep/editors.dart';
import 'package:keep/figure_file.dart' show EditableFigure;
import 'package:keep/figure_import.dart';
import 'package:keep/model_picker.dart' show ModelPicker;
import 'package:keep/navigation.dart';
import 'package:keep/providers.dart';
import 'package:keep/soul_engine.dart' show soulBasis;
import 'package:keep/sync.dart' show VaultSync;
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fakes.dart';
import 'support/room.dart';

/// A file picker that answers with [choice]. Null is a cancelled one.
class _Picker extends FileSelectorPlatform with MockPlatformInterfaceMixin {
  XFile? choice;
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => choice;
}

/// A key store that answers a read only once [held] is complete.
class _HeldStore extends MemoryStore {
  Completer<void>? held;
  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    await held?.future;
    return super.read(key: key, options: options);
  }
}

_Picker _usePicker() {
  final old = FileSelectorPlatform.instance;
  addTearDown(() => FileSelectorPlatform.instance = old);
  return FileSelectorPlatform.instance = _Picker();
}

Finder _field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

SoulCompile _written(String text, {String basis = 'earlier'}) => SoulCompile(
  mode: 'plain',
  text: text,
  model: 'test',
  basis: basis,
  size: 'standard',
  at: 1000,
);

/// Wren alone, with a Soul model chosen for every Figure.
Future<Vault> _wrensVault() async {
  final vault = await Vault.open();
  await vault.db.writeTransaction(
    (tx) => Figure(
      id: 'wren',
      name: 'Wren',
      soul: 'Wren keeps the lighthouse.',
    ).insert(tx),
  );
  await vault.saveModel(
    everyFigureId,
    const ModelSettings(endpoint: 'provider:lab', model: 'test'),
    role: ModelRole.soul,
  );
  return vault;
}

Future<void> _compiled(Vault vault, SoulCompile compile) async =>
    vault.saveFigure(
      'wren',
      const {},
      opened: await vault.figure('wren'),
      compilations: {'plain': (before: null, after: compile)},
    );

extension on WidgetTester {
  void screen(double width, double height) {
    view.devicePixelRatio = 1;
    view.physicalSize = Size(width, height);
    addTearDown(view.reset);
  }

  Future<void> show(Widget page) => pumpWidget(
    MaterialApp(theme: keepTheme(KeepPalette.keep), home: page),
  );

  /// Taps [target] and lets a dialog open. A compile that runs never settles.
  Future<void> choose(Finder target) async {
    await ensureVisible(target);
    await pump();
    await tap(target);
    await pump();
    await pump(const Duration(milliseconds: 400));
  }

  Future<void> see(String text) =>
      until(() => find.textContaining(text).evaluate().isNotEmpty, text);

  Future<void> edit(
    Vault vault,
    Figure figure, {
    bool creating = false,
    String section = 'soul-engine',
    Future<SoulCompile> Function(Figure figure)? compile,
    VoidCallback? stop,
  }) async {
    await show(
      FigureEditor(
        vault,
        figure,
        creating: creating,
        section: section,
        screens: const {},
        compile: (figure, _, _, {manuscript}) => compile!(figure),
        stop: stop,
        onCompiled: () async {},
        opening: (_, _) async => 'The lamp is lit.',
      ),
    );
    await rest();
  }

  Future<void> leave(Vault vault) async {
    await pumpWidget(const SizedBox());
    await settle(vault.close(), 'the vault to close');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  setUpAll(loadFonts);

  testWidgets('the profile takes the US and IT, not us and it', (t) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(Vault.open))!;
    await t.show(const Scaffold());
    final done = editUserProfile(t.element(find.byType(Scaffold)), vault);
    await t.see('Shared with every Figure');
    await t.pumpAndSettle();
    final about = _field('About you');
    bool saves() =>
        t
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'))
            .onPressed !=
        null;
    await t.enterText(about, 'You work in IT and live in the US.');
    await t.pumpAndSettle();
    expect(t.widget<TextField>(about).decoration!.errorText, isNull);
    expect(saves(), isTrue);
    for (final word in ['it', 'us', 'It', 'Us']) {
      await t.enterText(about, 'You like $word.');
      await t.pumpAndSettle();
      expect(find.textContaining('Check “$word”'), findsOneWidget);
      expect(saves(), isFalse);
    }
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(await t.settle(done, 'the profile'), isFalse);
    await t.leave(vault);
  });

  group('memories', () {
    late Conversation session;
    late VaultSync sync;
    Future<Vault> library(WidgetTester t) async {
      t.screen(1000, 800);
      final (vault, wren) = (await t.runAsync(() async {
        final vault = await _wrensVault();
        await vault.db.execute(
          'INSERT INTO memories(id,figure,body,kind,pinned,chapter,sources) VALUES(?,?,?,?,0,?,?)',
          [
            'bell', 'wren', 'The tide bell rings twice.', //
            Memory.kinds.first, 'Harbour', '["first-id","second-id"]',
          ],
        );
        return (vault, await vault.figure('wren'));
      }))!;
      session = Conversation(vault);
      sync = VaultSync(vault);
      await t.show(MemoriesPage(vault, wren, session, sync));
      await t.see('The tide bell');
      await t.pumpAndSettle();
      return vault;
    }

    Future<void> leave(WidgetTester t, Vault vault) async {
      await t.pumpWidget(const SizedBox());
      session.dispose();
      sync.close();
      await t.settle(vault.close(), 'the vault to close');
    }

    testWidgets('every choice and source has a name', (t) async {
      final vault = await library(t);
      expect(find.bySemanticsLabel(RegExp('^Horizon')), findsWidgets);
      expect(find.bySemanticsLabel(RegExp('^Sort')), findsWidgets);
      await t.choose(find.text('The tide bell rings twice.'));
      expect(
        find.byWidgetPredicate(
          (w) => w is InputDecorator && w.decoration.labelText == 'Kind',
        ),
        findsOneWidget,
      );
      expect(find.text('Open source 1'), findsOneWidget);
      expect(find.text('Open source 2'), findsOneWidget);
      expect(find.textContaining('first-id'), findsNothing);
      await leave(t, vault);
    });

    testWidgets('a refused Save says what is missing', (t) async {
      final vault = await library(t);
      await t.choose(find.byTooltip('Add memory'));
      await t.choose(find.text('Save'));
      expect(find.text('Enter the memory.'), findsOneWidget);
      await t.enterText(_field('Memory'), 'The lamp needs oil.');
      await t.enterText(_field('Retrieval regex (optional)'), '(');
      await t.choose(find.text('Save'));
      expect(find.textContaining('Check the retrieval regex.'), findsOneWidget);
      expect(find.text('Add memory'), findsOneWidget);
      await t.choose(find.text('Cancel'));
      await leave(t, vault);
    });

    testWidgets('a pin and a chapter that cannot be saved say so', (t) async {
      final vault = await library(t);
      await t.settle(
        vault.db.execute(
          "CREATE TRIGGER refuse BEFORE UPDATE ON memories BEGIN SELECT RAISE(ABORT,'The disk is full.'); END",
        ),
        'the trigger',
      );
      await t.choose(find.text('Close Harbour'));
      await t.choose(find.text('Close chapter'));
      await t.see('The disk is full.');
      ScaffoldMessenger.of(
        t.element(find.byType(MemoriesPage)),
      ).clearSnackBars();
      await t.pumpAndSettle();
      expect(find.textContaining('The disk is full.'), findsNothing);
      await t.choose(find.byTooltip('Pin memory'));
      await t.see('The disk is full.');
      expect(t.takeException(), isNull);
      await leave(t, vault);
    });
  });

  testWidgets('a photo that is too large says so', (t) async {
    t.screen(1000, 800);
    _usePicker().choice = XFile.fromData(
      Uint8List(0),
      path: 'p.png',
      length: 32 * 1024 * 1024 + 1,
    );
    final vault = (await t.runAsync(_wrensVault))!;
    final wren = await t.settle(vault.figure('wren'), 'Wren');
    await t.edit(vault, wren, section: 'portrait');
    await t.choose(find.text('Add portrait'));
    await t.see('Choose a photo under 32 MB');
    await t.leave(vault);
  });

  testWidgets('legacy preferences show only the writing on the card', (
    t,
  ) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(_wrensVault))!;
    final wren = await t.settle(vault.figure('wren'), 'Wren');
    final card = Figure.fromRow({
      ...wren.fields,
      for (final key in afterDarkColumns) key: 'My own words.',
    });
    try {
      await t.edit(vault, card, section: 'identity');
      for (final key in afterDarkColumns) {
        final field = t.widget<TextField>(find.byKey(ValueKey('edit-$key')));
        expect(field.controller!.text, 'My own words.');
        expect(field.decoration!.hintText, isNull, reason: key);
      }
    } finally {
      await t.leave(vault);
    }
  });

  testWidgets('a refused Save shows its reason from the end of the page', (
    t,
  ) async {
    t.screen(390, 780);
    final vault = (await t.runAsync(_wrensVault))!;
    final wren = await t.settle(vault.figure('wren'), 'Wren');
    await t.edit(vault, wren, section: 'identity');
    await t.enterText(_field('Figure name'), '');
    await t.ensureVisible(find.text('Share my birthday'));
    await t.pumpAndSettle();
    await t.choose(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.text('Enter a Figure name.').hitTestable(), findsOneWidget);
    await t.leave(vault);
  });

  testWidgets('a Figure changed elsewhere is not sent to be compiled', (
    t,
  ) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(_wrensVault))!;
    final wren = await t.settle(vault.figure('wren'), 'Wren');
    var calls = 0;
    await t.edit(
      vault,
      wren,
      compile: (_) async {
        calls++;
        return _written('New text.');
      },
    );
    await t.settle(
      vault.db.execute(
        "UPDATE figures SET soul='Wren sold the lighthouse.' WHERE id='wren'",
      ),
      'the other device',
    );
    await t.choose(find.text('Save & compile'));
    await t.see('This Figure changed after you opened it');
    expect(calls, 0);
    await t.leave(vault);
  });

  testWidgets('a cleared text can be compiled again', (t) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(() async {
      final vault = await _wrensVault();
      await _compiled(vault, _written('Old text.'));
      return vault;
    }))!;
    final wren = await t.settle(vault.figure('wren'), 'Wren');
    var calls = 0;
    await t.edit(
      vault,
      wren,
      compile: (_) async {
        calls++;
        return _written('New text.');
      },
    );
    await t.enterText(_field('Compiled Figure'), '');
    await t.choose(find.text('Save & recompile'));
    await t.choose(find.text('Compile again'));
    await t.until(() => calls == 1, 'the compile');
    await t.rest();
    final saved = await t.settle(vault.compilation('wren', 'plain'), 'text');
    expect(saved!.text, 'New text.');
    await t.leave(vault);
  });

  testWidgets('Soul Engine says when the notes are newer than the text', (
    t,
  ) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(() async {
      final vault = await _wrensVault();
      final basis = soulBasis(await vault.figure('wren'));
      await _compiled(vault, _written('Old text.', basis: basis));
      return vault;
    }))!;
    final notice = find.textContaining('Your notes changed since');
    await t.edit(vault, await t.settle(vault.figure('wren'), 'Wren'));
    expect(find.textContaining('Compiled '), findsWidgets);
    expect(notice, findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.settle(
      vault.db.execute(
        "UPDATE figures SET soul='Wren sold the lighthouse.' WHERE id='wren'",
      ),
      'the edit',
    );
    await t.edit(vault, await t.settle(vault.figure('wren'), 'Wren'));
    expect(notice, findsOneWidget);
    await t.leave(vault);
  });

  testWidgets('a compile can be stopped', (t) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(_wrensVault))!;
    final wren = await t.settle(vault.figure('wren'), 'Wren');
    final answer = Completer<SoulCompile>();
    await t.edit(
      vault,
      wren,
      compile: (_) => answer.future,
      stop: () => answer.completeError(StateError('Stopped.')),
    );
    await t.choose(find.text('Save & compile'));
    await t.see('Compiling the Figure');
    expect(find.text('Cancel'), findsNothing);
    await t.choose(find.text('Stop'));
    await t.see('Stopped.');
    expect(find.text('Cancel'), findsOneWidget);
    expect(
      await t.settle(vault.compilation('wren', 'plain'), 'the text'),
      isNull,
    );
    await t.leave(vault);
  });

  testWidgets('a new Figure is compiled for the profile as it is now', (
    t,
  ) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(() async {
      final vault = await _wrensVault();
      await vault.db.execute(
        "INSERT INTO profile(id,name,about) VALUES('every','Osric','')",
      );
      return vault;
    }))!;
    final names = <String>[];
    await t.edit(
      vault,
      Figure(id: 'nell', name: '', soul: '', userName: 'Osric'),
      creating: true,
      section: 'identity',
      compile: (figure) async {
        names.add(figure.userName);
        throw StateError('The sheet is too long.');
      },
    );
    await t.enterText(_field('Figure name'), 'Nell');
    await t.settle(
      vault.db.execute("UPDATE profile SET name='Wren'"),
      'the new profile name',
    );
    await t.choose(find.text('Save'));
    await t.see('The sheet is too long.');
    expect(names, ['Wren']);

    // The opening is a request of its own, so it can still be drafted.
    await t.choose(find.text('Continue without compiling'));
    await t.see('Draft with Soul Engine');
    expect(
      t
          .widget<ListTile>(
            find.widgetWithText(ListTile, 'Draft with Soul Engine'),
          )
          .onTap,
      isNotNull,
    );
    expect(names, hasLength(1));
    await t.leave(vault);
  });

  testWidgets('the model editor waits for the providers before it judges', (
    t,
  ) async {
    t.screen(1000, 800);
    final store = _HeldStore();
    FlutterSecureStoragePlatform.instance = store;
    final vault = (await t.runAsync(() async {
      final vault = await _wrensVault();
      await useProvider(vault, 'http://127.0.0.1:9/v1/chat/completions');
      return vault;
    }))!;
    final answer = store.held = Completer<void>();
    await t.show(
      Scaffold(
        body: ModelEditor(
          vault,
          'wren',
          'Wren · Actor model',
          const ModelSettings(
            endpoint: 'provider:harbour',
            model: 'lantern',
            pin: 'vision-no-thinking',
          ),
        ),
      ),
    );
    expect(find.textContaining('No provider yet'), findsNothing);
    expect(find.text('Reassign lantern'), findsNothing);
    answer.complete();
    await t.see('Reassign lantern');
    expect(
      find.text(
        'Its provider, harbour, is not set up on this device. Choose another below or add it.',
      ),
      findsOneWidget,
    );
    await t.leave(vault);
  });

  testWidgets('a suggested model comes with the settings it had', (t) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(() async {
      final vault = await _wrensVault();
      await useProvider(vault, 'http://127.0.0.1:9/v1/chat/completions');
      // The second choice puts the settings of the first one aside.
      for (final settings in const [
        ModelSettings(
          endpoint: 'provider:lab',
          model: 'lantern',
          capacity: 65536,
          pin: 'vision',
        ),
        ModelSettings(endpoint: 'provider:lab', model: 'test'),
      ]) {
        await vault.saveModel('wren', settings);
      }
      await vault.db.execute(
        "INSERT INTO preferences VALUES('recommend.Actor.lab','lantern')",
      );
      return vault;
    }))!;
    await t.show(
      Scaffold(
        body: ModelEditor(
          vault,
          'wren',
          'Wren · Actor model',
          const ModelSettings(),
        ),
      ),
    );
    final provider = find.byType(DropdownButtonFormField<String>);
    await t.until(() => provider.evaluate().isNotEmpty, 'the providers');
    await t.choose(provider);
    await t.tap(find.text('Lab').last);
    await t.until(
      () => find.widgetWithText(TextField, 'lantern').evaluate().isNotEmpty,
      'the suggestion',
    );
    await t.pumpAndSettle();
    expect(t.widget<TextField>(_field('Context')).controller!.text, '65,536');
    expect(
      t
          .widget<SwitchListTile>(
            find.widgetWithText(SwitchListTile, 'Model accepts images'),
          )
          .value,
      isTrue,
    );

    // A missing number is not a budget that is too large.
    await t.enterText(_field('Context'), '');
    await t.choose(find.text('Save'));
    expect(
      find.text('Enter a whole number for Output budget and for Context.'),
      findsOneWidget,
    );
    await t.leave(vault);
  });

  testWidgets('Last Request follows a request that waited for its host', (
    t,
  ) async {
    t.screen(1000, 800);
    final vault = (await t.runAsync(Vault.open))!;
    final session = Conversation(vault);
    String body(List<String> hosts) => jsonEncode({
      'model': 'test',
      'provider': {'only': hosts},
      'messages': [
        {'role': 'user', 'content': 'Is the lamp lit?'},
      ],
    });
    final record = Inference(
      'Conversation',
      'wren',
      'lab',
      'https://example.com',
      body(['first', 'second']),
      [],
      null,
    );
    session.evidence.add(record);
    await t.show(Inspector(session));
    await t.pumpAndSettle();
    expect(find.text('Prepared request'), findsOneWidget);
    record
      ..request = body(['second'])
      ..requestBytes = 40
      ..notifyListeners();
    await t.pumpAndSettle();
    expect(find.text('Exact request'), findsOneWidget);
    await t.tap(find.text('Trace'));
    await t.pumpAndSettle();
    expect(find.textContaining('{"only":["second"]}'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    session.dispose();
    await t.settle(vault.close(), 'the vault to close');
  });

  testWidgets('an import names its models and can take another file', (
    t,
  ) async {
    t.screen(1000, 800);
    final picker = _usePicker();
    final vault = (await t.runAsync(Vault.open))!;
    final session = Conversation(vault);
    await t.show(ImportFigurePage(vault, session));
    final dynamic page = t.state(find.byType(ImportFigurePage));
    page.setState(() {
      page.figure = EditableFigure(
        Figure(id: 'nell', name: 'Nell', soul: 'Nell bakes.').fields,
        [],
        {
          ModelRole.actor.card: const ModelSettings(
            endpoint: 'provider:lab',
            model: 'lantern',
          ),
        },
      );
    });
    await t.pump();
    expect(find.text('Actor model from this card: lantern'), findsOneWidget);
    expect(find.textContaining('Director model from'), findsNothing);

    // A cancelled picker keeps the Figure. A file that cannot be read does not
    // leave the earlier one under its name.
    await t.choose(find.text('Choose another file'));
    await t.rest();
    expect(find.text('Import and open'), findsOneWidget);
    picker.choice = XFile('${Directory.systemTemp.path}/keep-no-such.zip');
    await t.choose(find.text('Choose another file'));
    await t.see('Choose a Keep Figure ZIP.');
    expect(find.text('Import and open'), findsNothing);
    expect(find.textContaining('keep-no-such.zip'), findsWidgets);
    await t.pumpWidget(const SizedBox());
    session.dispose();
    await t.settle(vault.close(), 'the vault to close');
  });

  testWidgets('a typed date sits in the middle of its box', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(384, 832);
    addTearDown(t.view.reset);
    await t.runAsync(seedVault);
    await t.openApp();
    await t.settle(keepNavigation.handle('open birthday'), 'birthday');
    await t.rest();
    final field = find.byType(InputDecorator).last;
    final border =
        t.widget<InputDecorator>(field).decoration.enabledBorder!
            as LabelledField;
    final outer = t.getRect(field);
    final box = Rect.fromLTRB(
      outer.left,
      outer.top + border.above,
      outer.right,
      outer.bottom - border.below,
    );
    final text = t.getRect(find.byType(EditableText).last);
    expect(text.center.dy, moreOrLessEquals(box.center.dy, epsilon: 1));
    await t.closeApp();
  });

  testWidgets('a catalog that cannot be read is not an empty one', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(384, 832);
    addTearDown(t.view.reset);
    final vault = (await t.runAsync(Vault.open))!;
    final config = ProviderConfig.parse(
      File('docs/nanogpt.keep-provider.json').readAsStringSync(),
    );
    // The test's own HTTP client refuses every request.
    await t.pumpWidget(
      MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: ModelPicker(
          ProviderAccount(config, 'invented', null, 1),
          vault,
          ModelRole.actor,
        ),
      ),
    );
    await t.until(
      () => find.textContaining('retrieve the model').evaluate().isNotEmpty,
      'the failure',
    );
    expect(find.text('Try again'), findsOneWidget);
    expect(find.textContaining('No matching models'), findsNothing);
    expect(find.textContaining('0 models'), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.settle(vault.close(), 'close');
  });
}
