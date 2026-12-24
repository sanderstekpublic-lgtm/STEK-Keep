// What an owner does in a room, over the whole app, a throwaway vault and a
// provider on this machine.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse, PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/conversation.dart' show Inference;
import 'package:keep/dictation.dart' show DictationButton;
import 'package:keep/help.dart' show openFigureWritingGuide;
import 'package:keep/host_health.dart';
import 'package:keep/navigation.dart';
import 'package:keep/provider_failure.dart' show ProviderFailure;
import 'package:keep/providers.dart' show ProviderAccount;
import 'package:keep/room_tools.dart' show CommandPalette;
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();

  void room(
    String what,
    Future<void> Function(WidgetTester t, Vault vault, FakeProvider provider)
    act, {
    Size size = const Size(1440, 900),
  }) => testWidgets(what, (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.reset);
      final provider = await FakeProvider.start(t);
      await t.runAsync(seedVault);
      await t.openApp();
      final vault = t.studio.widget.vault as Vault;
      await t.settle(useProvider(vault, provider.endpoint), 'the provider');
      await t.settle(t.studio.refresh() as Future<void>, 'the room');
      try {
        await act(t, vault, provider);
      } finally {
        await t.closeApp();
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  final composer = find.byType(TextField);
  String typed(WidgetTester t) => t.studio.draft.text as String;
  List<Message> chat(WidgetTester t) => t.studio.messages as List<Message>;
  Finder button(String tip) => find.byTooltip(tip).hitTestable();
  Future<void> shows(WidgetTester t, String tip) =>
      t.until(() => button(tip).evaluate().isNotEmpty, tip);

  Future<void> say(WidgetTester t, String text) async {
    await t.enterText(composer.first, text);
    await t.pump();
    await t.tap(button('Send'));
    await shows(t, 'Stop reply');
    await t.until(
      () => typed(t).isEmpty && chat(t).lastOrNull?.body == text,
      'the saved message',
    );
  }

  Future<void> goTo(WidgetTester t, String id) async {
    t.studio.selectFigure(
      (t.studio.figures as List).firstWhere((f) => f.id == id),
    );
    await t.until(() => t.studio.current.id == id, id);
    await t.rest();
  }

  room('a favorite on another branch opens at that message', (
    t,
    vault,
    _,
  ) async {
    await t.settle(
      talk(vault, 'nell', 30, tag: 'x', parent: 'm9'),
      'the other branch',
    );
    await t.settle(vault.setFavorite('nell', 'm18', true), 'the favorite');
    await t.settle(t.studio.refresh() as Future<void>, 'the other branch');
    await t.rest();
    expect(chat(t).any((m) => m.id == 'm18'), isFalse);
    await t.tap(button('Conversation actions'));
    await t.rest();
    await t.tap(find.text('Favorites').hitTestable());
    await t.rest();
    final row = find.byType(ListTile).at(1);
    await t.tap(row);
    await t.until(() => chat(t).any((m) => m.id == 'm18'), 'the branch');
    await t.rest();
    expect(find.byKey(const ValueKey('m18')), findsWidgets);
    final view = t.getRect(find.byType(CustomScrollView).last);
    final card = t.getRect(find.byKey(const ValueKey('m18')).first);
    expect(card.top, inInclusiveRange(view.top - 1, view.top + 120));
  });

  // Before the tests that end on an open editor: keepNavigation outlives a
  // test and would still count that editor.
  room('Favorites and a help article hold no draft', (t, vault, _) async {
    Future<String> ask(String request) async {
      final answer = await t.settle(keepNavigation.handle(request), request);
      await t.rest();
      return answer;
    }

    expect(await ask('open favorites'), 'OK favorites');
    expect((await ask('list')).split('\n'), contains('room'));
    expect(await ask('open room'), 'OK room');

    openFigureWritingGuide(keepNavigation.navigator!.context);
    await t.rest();
    expect(await ask('where'), 'OK help.article');
    expect(await ask('open room'), 'OK room');
  });

  room('a favorite picture sent without words shows its file name', (
    t,
    vault,
    _,
  ) async {
    await t.settle(
      vault.db.writeTransaction((tx) async {
        await tx.execute(
          'INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,?,?,?,?,?)',
          [
            'picture',
            'nell',
            'm23',
            'user',
            '',
            DateTime(2025, 4).microsecondsSinceEpoch,
          ],
        );
        await tx.execute('INSERT INTO attachments VALUES(?,?,?,?,?,?)', [
          'file',
          'nell',
          'picture',
          'harbor.png',
          'image/png',
          [1, 2, 3],
        ]);
      }),
      'the picture',
    );
    await t.settle(vault.setFavorite('nell', 'picture', true), 'the favorite');
    await t.settle(keepNavigation.handle('open favorites'), 'the favorites');
    await t.rest();
    expect(find.text('harbor.png'), findsOneWidget);
    await t.settle(keepNavigation.handle('back'), 'the room');
    await t.rest();
  });

  room('Ctrl+K in the composer opens Search Keep once', (t, vault, _) async {
    await t.tap(composer.first);
    await t.pump();
    await t.sendKeyDownEvent(LogicalKeyboardKey.control);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.control);
    await t.rest();
    expect(find.byType(CommandPalette), findsOneWidget);
    await t.settle(keepNavigation.handle('back'), 'the room');
    await t.rest();
    expect(find.byType(CommandPalette), findsNothing);
  });

  room('the model editor of a What If names that room', (t, vault, _) async {
    final id = await t.settle(
      vault.createWhatIf(
        t.studio.current as Figure,
        'Down at the harbor.',
        title: 'Harbor',
      ),
      'the What If',
    );
    await t.settle(t.studio.refresh(id) as Future<void>, 'its room');
    await t.rest();
    await t.settle(keepNavigation.handle('open figure.actor'), 'the editor');
    await t.rest();
    expect(find.text('Nell · What If — Harbor · Actor model'), findsOneWidget);
    await t.settle(keepNavigation.handle('back'), 'the room');
    await t.rest();
  });

  room('a room action that fails under the Figure editor is seen there', (
    t,
    vault,
    _,
  ) async {
    await t.settle(keepNavigation.handle('open figure.room'), 'the editor');
    await t.rest();
    await t.settle(
      t.studio.guarded(() async {
            throw StateError('The folder cannot be written.');
          })
          as Future<void>,
      'the failure',
    );
    await t.rest();
    expect(
      find.widgetWithText(SnackBar, 'The folder cannot be written.'),
      findsWidgets,
    );
    await t.settle(keepNavigation.handle('back'), 'the room');
    await t.rest();
  });

  room('typing goes on when a notice appears above the composer', (
    t,
    vault,
    _,
  ) async {
    await t.tap(composer.first);
    await t.pump();
    await t.settle(
      t.studio.guarded(() async {
            throw StateError('The folder cannot be written.');
          })
          as Future<void>,
      'the failure',
    );
    await t.rest();
    expect(find.text('The folder cannot be written.'), findsOneWidget);
    expect(t.studio.draftFocus.hasPrimaryFocus, isTrue);
    expect(t.testTextInput.hasAnyClients, isTrue);
  });

  room('added and withdrawn text leave the caret behind it', (
    t,
    vault,
    _,
  ) async {
    TextSelection caret() => t.studio.draft.selection as TextSelection;
    t.studio.addToDraft('nell', 'hello');
    expect(caret(), const TextSelection.collapsed(offset: 5));
    await goTo(t, 'osric');
    await t.tap(button('Unsay'));
    await t.until(() => typed(t).isNotEmpty, 'the withdrawn text');
    expect(caret(), TextSelection.collapsed(offset: typed(t).length));
    await t.rest();
  });

  room('an emptied reply is refused in its editor', (t, vault, _) async {
    final editing =
        t.studio.replyAction('Edit reply', t.studio.current, chat(t).last)
            as Future<void>;
    await t.rest();
    await t.enterText(composer.last, '');
    await t.pump();
    await t.tap(find.widgetWithText(FilledButton, 'Save'));
    await t.rest();
    expect(find.text('A reply cannot be empty.'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.settle(editing, 'the editor to close');
    await t.rest();
  });

  room('leaving an exchange out says that it is final', (t, vault, _) async {
    final asking =
        t.studio.replyAction(
              'Leave out of future replies',
              t.studio.current,
              chat(t).last,
            )
            as Future<void>;
    await t.rest();
    expect(find.textContaining('This cannot be undone.'), findsOneWidget);
    await t.tap(find.text('Cancel'));
    await t.settle(asking, 'the question to close');
    await t.rest();
    final left = await t.settle(
      vault.db.getAll('SELECT id FROM omissions'),
      'the omissions',
    );
    expect(left, isEmpty);
  });

  room('a draft typed while its history is erased stays gone', (
    t,
    vault,
    _,
  ) async {
    // The erase waits for the writer while the owner goes on typing.
    final gate = Completer<void>();
    final held = vault.db.writeTransaction((_) => gate.future);
    final erasing = t.studio.eraseHistory(t.studio.current) as Future<void>;
    await t.rest();
    await t.tap(find.widgetWithText(FilledButton, 'Erase history'));
    await t.rest();
    await t.enterText(composer.first, 'Still here?');
    await t.pump(const Duration(milliseconds: 300));
    gate.complete();
    await t.settle(held, 'the writer');
    await t.settle(erasing, 'the erase');
    expect(typed(t), isEmpty);
    // The late save and its removal stand in the writer's queue. A reader
    // would not wait for them.
    final drafts = await t.settle(
      vault.db.writeTransaction(
        (tx) => tx.getAll("SELECT body FROM drafts WHERE figure='nell'"),
      ),
      'the drafts',
    );
    expect(drafts, isEmpty);
  });

  room('erasing a history stops its reply and drops its draft', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await t.until(() => provider.requests.isNotEmpty, 'the request');
    await t.enterText(composer.first, 'Still here?');
    await t.pump(const Duration(milliseconds: 300));
    final erasing = t.studio.eraseHistory(t.studio.current) as Future<void>;
    final erase = find.widgetWithText(FilledButton, 'Erase history');
    await t.until(() => erase.evaluate().isNotEmpty, 'the question');
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(erase);
    await t.settle(erasing, 'the erase');
    await t.until(
      () => (t.studio.session.pendingReplies as Map).isEmpty,
      'the reply to stop',
    );
    await t.rest();
    expect(typed(t), isEmpty);
    expect(chat(t), isEmpty);
    expect(
      (t.studio.session.evidence as List<Inference>).where(
        (e) => e.figure == 'wren',
      ),
      isEmpty,
    );
    // An answer that arrives after all has no conversation to join.
    await provider.reply(t, 'Here.');
    await t.rest();
    for (final table in ['drafts', 'messages']) {
      final left = await t.settle(
        vault.db.getAll("SELECT body FROM $table WHERE figure='wren'"),
        table,
      );
      expect(left, isEmpty, reason: table);
    }
  });

  room('deleting a Figure takes its What If rooms, also one added meanwhile', (
    t,
    vault,
    _,
  ) async {
    Future<void> scene(String title) => t.settle(
      vault.createWhatIf(
        t.studio.current as Figure,
        'Down at the harbor.',
        title: title,
      ),
      title,
    );
    Future<Set<String>> kept() async => {
      for (final row in await t.settle(
        vault.db.getAll('SELECT id FROM figures'),
        'the Figures',
      ))
        row['id'] as String,
    };
    Future<void> delete() =>
        t.studio.guarded(
              () => t.studio.deleteFigure(t.studio.current) as Future<void>,
            )
            as Future<void>;
    final confirm = find.widgetWithText(FilledButton, 'Delete Figure');

    await scene('Harbor');
    await t.settle(t.studio.refresh() as Future<void>, 'the first room');
    await t.rest();
    final deleting = delete();
    await t.rest();
    expect(find.textContaining('and its What If room,'), findsOneWidget);
    // Another device adds a room while the question is on screen.
    await scene('Lighthouse');
    await t.tap(confirm);
    await t.settle(deleting, 'the deletion');
    await t.rest();
    expect(await kept(), {'osric', 'wren'});
  });

  room('Undo lifts the pause for the whole account too', (
    t,
    vault,
    provider,
  ) async {
    await t.settle(
      configureLimits(vault.db, (
        strikes: 2,
        wait: 12,
        pace: 20,
        hours: 24,
        throughput: 1500,
      )),
      'the limits',
    );
    final config = (await t.settle(
      ProviderAccount.all(),
      'the provider',
    )).firstWhere((a) => a.config.id == 'lab').config;
    final host = config.endpoint.host;
    final down = ProviderFailure.interpret({
      'error': {'code': 'provider_unavailable'},
    }, status: 503);
    late HostDispatch dispatch;
    late HostResult result;
    for (final model in ['one', 'two', 'test']) {
      dispatch = HostDispatch(
        HostRoute(config, model, [host], const HostRules({}, {}), null),
        [host],
      );
      result = await t.settle(
        measureHost(
          vault.db,
          dispatch,
          reported: null,
          failure: down,
          completed: false,
          cancelled: false,
          waitMs: null,
          pace: null,
          status: 503,
        ),
        model,
      );
    }
    expect(result.banned, isTrue);
    expect(result.block?.key.model, isEmpty);
    t.studio.error =
        Inference(
            'Conversation',
            'nell',
            'lab',
            provider.endpoint,
            '{}',
            const [],
            null,
          )
          ..dispatch = dispatch
          ..hostResult = result;
    t.studio.redraw();
    await t.rest();
    final undo = find.text('Undo');
    await t.ensureVisible(undo);
    await t.pumpAndSettle();
    await t.tap(undo);
    await t.until(() => t.studio.error == null, 'the undo');
    final rules = await t.settle(HostRules.read(vault.db), 'the rules');
    expect(rules.blocked(result.key!), isNull);
  });

  room('closing the window asks before it drops an edited Figure', (
    t,
    vault,
    _,
  ) async {
    await t.settle(keepNavigation.handle('open figure.identity'), 'the editor');
    await t.rest();
    Future<AppExitResponse> close([String? choice]) async {
      final closing = t.binding.handleRequestAppExit();
      if (choice != null) {
        await t.until(() => find.text(choice).evaluate().isNotEmpty, choice);
        await t.rest();
        await t.tap(find.text(choice).last);
      }
      final answer = await t.settle(closing, 'the answer');
      await t.rest();
      return answer;
    }

    expect(await close(), AppExitResponse.exit);
    final name = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == 'Nell',
    );
    await t.enterText(name.first, 'Nella');
    await t.pump();
    expect(await close('Cancel'), AppExitResponse.cancel);
    expect(find.text('Nella'), findsWidgets);
    expect(await close('Discard'), AppExitResponse.exit);
  });

  room('a Soul model typed by hand keeps room for the Figure', (
    t,
    vault,
    _,
  ) async {
    await t.settle(keepNavigation.handle('open models.soul'), 'the editor');
    await t.rest();
    final provider = find.byType(DropdownButtonFormField<String>).first;
    final menu = t.widget<DropdownButtonFormField<String>>(provider);
    menu.onChanged!('provider:lab');
    await t.rest();
    int number(String label) => int.parse(
      t
          .widget<TextField>(
            find.byWidgetPredicate(
              (w) => w is TextField && w.decoration?.labelText == label,
            ),
          )
          .controller!
          .text
          .replaceAll(',', ''),
    );
    expect(
      number('Context') - number('Output budget'),
      greaterThanOrEqualTo(8192),
    );
  });

  room('Retry leaves the next message in the composer', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await t.enterText(composer.first, 'I brought the lantern');
    await t.pump(const Duration(milliseconds: 300));
    await provider.fail(t);
    await shows(t, 'Retry reply');
    await t.rest();
    await t.tap(button('Retry reply'));
    await t.until(() => provider.requests.length > 1, 'the retry');
    await provider.reply(t, 'Here.');
    await shows(t, 'Send');
    await t.rest();
    expect(provider.requests.last, isNot(contains('I brought the lantern')));
    expect(chat(t).last.body, 'Here.');
    expect(typed(t), 'I brought the lantern');
    // It then goes out as the message it is.
    await t.tap(button('Send'));
    await t.until(() => provider.requests.length > 2, 'the next message');
    await provider.reply(t, 'So you did.');
    await shows(t, 'Send');
    expect(chat(t).map((m) => m.body), contains('I brought the lantern'));
    expect(typed(t), isEmpty);
  });

  room('Retry leaves a message dictated meanwhile in the composer', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await t.settle(
      t
          .widget<DictationButton>(find.byType(DictationButton))
          .finish(() async => 'I brought the lantern'),
      'the dictation',
    );
    expect(typed(t), 'I brought the lantern');
    await provider.fail(t);
    await shows(t, 'Retry reply');
    await t.rest();
    await t.tap(button('Retry reply'));
    await t.until(() => provider.requests.length > 1, 'the retry');
    await provider.reply(t, 'Here.');
    await shows(t, 'Send');
    await t.rest();
    expect(provider.requests.last, isNot(contains('I brought the lantern')));
    expect(typed(t), 'I brought the lantern');
  });

  room('a reply that fails while another room is open names its room', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await goTo(t, 'nell');
    await provider.fail(t);
    final notice = find.descendant(
      of: find.byType(SnackBar),
      matching: find.textContaining('No reply from Wren.'),
    );
    await t.until(() => notice.evaluate().isNotEmpty, 'the notice');
    expect(t.studio.error, isNull);
    await t.rest();
  });

  room('a failure goes with the history it was about', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await provider.fail(t);
    await t.until(() => t.studio.error != null, 'the failure');
    await t.rest();
    await t.settle(vault.eraseHistory('wren'), 'the erase');
    await t.settle(t.studio.refresh() as Future<void>, 'the room');
    expect(chat(t), isEmpty);
    expect(t.studio.error, isNull);
  });

  room('a direction typed after a failure still goes with Retry', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await provider.fail(t);
    await shows(t, 'Retry reply');
    await t.rest();
    await t.enterText(composer.first, 'Whisper it');
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(button('Retry reply'));
    await t.until(() => provider.requests.length > 1, 'the retry');
    expect(provider.requests.last, contains('Whisper it'));
    await provider.reply(t, 'Here.');
    await shows(t, 'Send');
    await t.rest();
    expect(typed(t), isEmpty);
  });

  room('a double tap on Send or Stop does one thing', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await t.enterText(composer.first, 'Are you there?');
    await t.pump();
    var at = t.getCenter(button('Send'));
    await t.tapAt(at);
    await shows(t, 'Stop reply');
    await t.tapAt(at);
    await t.pump();
    expect(t.studio.session.pendingReplies['wren'].cancelled, isFalse);
    await t.until(() => provider.requests.isNotEmpty, 'the request');
    // The first message moves the composer down.
    await t.pump(const Duration(seconds: 1));
    at = t.getCenter(button('Stop reply'));
    await t.tapAt(at);
    await shows(t, 'Retry reply');
    await t.tapAt(at);
    await t.pump();
    expect(t.studio.session.pendingReplies, isEmpty);
    // A later tap is meant.
    await t.pump(const Duration(seconds: 1));
    await t.tapAt(at);
    await shows(t, 'Stop reply');
    await t.until(() => provider.requests.length == 2, 'the new request');
    await provider.reply(t, 'Here.');
    await shows(t, 'Send');
  });

  room('Unsay on one branch leaves the reply on another alone', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    Future<String> add(String? parent, String role, String body) =>
        t.settle(vault.append('wren', parent, parent, role, body), body);
    final first = await add(null, 'user', 'First wording');
    await t.settle(
      vault.db.execute("UPDATE figures SET head=NULL WHERE id='wren'"),
      'a new wording',
    );
    final second = await add(null, 'user', 'Second wording');
    await add(second, 'assistant', 'Yes?');
    await t.settle(t.studio.refresh() as Future<void>, 'the chat');
    await say(t, 'Are you there?');
    final asked = chat(t).last;
    await t.until(() => provider.requests.isNotEmpty, 'the request');
    await t.settle(
      t.studio.branch(t.studio.current, first) as Future<void>,
      'the first wording',
    );
    await t.pump(const Duration(seconds: 1));
    await t.tap(button('Unsay'));
    await t.rest();
    await t.until(() => typed(t) == 'First wording', 'the withdrawn text');
    await provider.reply(t, 'Here.');
    await t.until(
      () => (t.studio.session.pendingReplies as Map).isEmpty,
      'the reply',
    );
    final replies = await t.settle(
      vault.db.getAll('SELECT body FROM messages WHERE parent=?', [asked.id]),
      'the answer',
    );
    expect(replies.map((r) => r['body']), ['Here.']);
  });

  room('Regenerate keeps its direction after a failure', (
    t,
    vault,
    provider,
  ) async {
    await t.pump(const Duration(seconds: 1));
    Future<void> regenerate() async {
      await t.tap(button('Regenerate').last);
      await t.rest();
    }

    await regenerate();
    await t.enterText(composer.last, 'Say it more gently');
    await t.tap(find.widgetWithText(FilledButton, 'Regenerate'));
    await t.until(() => provider.requests.isNotEmpty, 'the request');
    await provider.fail(t);
    await t.until(
      () => (t.studio.session.pendingReplies as Map).isEmpty,
      'the failure',
    );
    await t.rest();
    await regenerate();
    expect(find.text('Say it more gently'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Regenerate'));
    await t.until(() => provider.requests.length > 1, 'the second try');
    await provider.reply(t, 'Gently, then.');
    await t.until(() => chat(t).last.body == 'Gently, then.', 'the reply');
    await t.rest();
    // Used once, it is gone.
    await regenerate();
    expect(find.text('Say it more gently'), findsNothing);
    await t.tap(find.text('Cancel'));
    await t.rest();
  });

  room('a reply that lands while its room opens is there', (
    t,
    vault,
    provider,
  ) async {
    await goTo(t, 'wren');
    await say(t, 'Are you there?');
    await goTo(t, 'nell');
    await t.until(() => provider.requests.isNotEmpty, 'the request');
    // The reply waits to be saved while the room reads its chat.
    final gate = Completer<void>();
    final held = vault.db.writeTransaction((_) => gate.future);
    await provider.reply(t, 'Here.');
    for (var n = 0; n < 40; n++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    t.studio.selectFigure(
      (t.studio.figures as List).firstWhere((f) => f.id == 'wren'),
    );
    for (var n = 0; n < 40; n++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await t.pump(const Duration(milliseconds: 16));
    }
    gate.complete();
    await t.settle(held, 'the writer');
    await t.until(
      () =>
          t.studio.current.id == 'wren' &&
          (t.studio.session.pendingReplies as Map).isEmpty,
      'the room',
    );
    await t.rest();
    expect(chat(t).last.body, 'Here.');
  });

  room('typing goes on after the portrait changes', (t, vault, _) async {
    await t.tap(composer.first);
    await t.pump();
    expect(t.testTextInput.hasAnyClients, isTrue);
    final png = (await t.runAsync(
      () => invented(const Color(0xff336633), const Color(0xff112211)),
    ))!;
    await t.settle(
      vault.db.writeTransaction((tx) async {
        await tx.execute(
          "INSERT INTO assets(id,figure,kind,name,body) VALUES('second','nell','photo','p.png',?)",
          [png],
        );
        await tx.execute(
          "UPDATE figures SET portrait='second' WHERE id='nell'",
        );
      }),
      'the new portrait',
    );
    await t.settle(t.studio.refresh() as Future<void>, 'the room');
    await t.rest();
    expect(t.studio.draftFocus.hasPrimaryFocus, isTrue);
    expect(t.testTextInput.hasAnyClients, isTrue);
    t.testTextInput.enterText('still typing');
    await t.pump();
    expect(typed(t), 'still typing');
  });

  room('typing goes on in the next room, without this one\'s undo', (
    t,
    vault,
    _,
  ) async {
    await t.tap(composer.first);
    await t.pump();
    t.testTextInput.enterText('for Nell only');
    await t.pump(const Duration(seconds: 1));
    await goTo(t, 'wren');
    await t.rest();
    expect(t.testTextInput.hasAnyClients, isTrue);
    t.testTextInput.enterText('for Wren');
    await t.pump(const Duration(seconds: 1));
    expect(typed(t), 'for Wren');
    for (var n = 0; n < 4; n++) {
      await t.sendKeyDownEvent(LogicalKeyboardKey.control);
      await t.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await t.sendKeyUpEvent(LogicalKeyboardKey.control);
      await t.pump(const Duration(seconds: 1));
      expect(typed(t), isNot(contains('Nell')));
    }
  });

  final divider = find.byWidgetPredicate(
    (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn,
  );
  double edge(WidgetTester t) => t.getCenter(divider).dx;

  room('the divider follows the pointer from the largest picture', (
    t,
    vault,
    _,
  ) async {
    t.studio.portraitShare.value = .5;
    await t.rest();
    final start = edge(t);
    final mouse = await t.startGesture(
      t.getCenter(divider),
      kind: PointerDeviceKind.mouse,
    );
    for (var n = 0; n < 10; n++) {
      await mouse.moveBy(const Offset(-10, 0));
      await t.pump();
    }
    expect(edge(t), moreOrLessEquals(start - 100, epsilon: 12));
    await mouse.up();
    await t.rest();
  }, size: const Size(1280, 720));

  room('resizing the portrait saves this device’s size alone', (
    t,
    vault,
    _,
  ) async {
    t.studio.portraitShare.value = .25;
    await t.rest();
    final start = edge(t);
    // What another device on RC 2.1.4 would have sent.
    await t.settle(
      vault.chooseSetting('room.option.portraitShare', '0.5'),
      'the other size',
    );
    await t.rest();
    expect(edge(t), start);
    final mouse = await t.startGesture(
      t.getCenter(divider),
      kind: PointerDeviceKind.mouse,
    );
    for (var n = 0; n < 7; n++) {
      await mouse.moveBy(const Offset(10, 0));
      await t.pump();
    }
    expect(edge(t), moreOrLessEquals(start + 70, epsilon: 12));
    final share = t.studio.portraitShare.value as double;
    await mouse.up();
    await t.rest();
    final saved = {
      for (final row in await t.settle(
        vault.db.getAll('SELECT key,value FROM preferences'),
        'the size',
      ))
        row['key']: row['value'],
    };
    expect(
      double.parse(saved['room.portrait.${Platform.operatingSystem}']),
      moreOrLessEquals(share),
    );
    expect(saved['room.option.portraitShare'], '0.5');
  });

  room('a failed automatic reflection says what failed and for whom', (
    t,
    vault,
    provider,
  ) async {
    final device = await t.settle(
      t.studio.session.writingDevice as Future<String>,
      'this device',
    );
    await t.settle(
      vault.db.execute("INSERT INTO writing VALUES('nell',?,1,0)", [device]),
      'the setting',
    );
    await goTo(t, 'wren');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await provider.fail(t);
    await t.until(() => t.studio.error != null, 'the failure');
    expect(
      t.studio.error,
      startsWith('Automatic daily reflection failed for Nell. '),
    );
    await t.rest();
  });
}
