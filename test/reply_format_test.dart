// What Keep saves of a reply whose marks went wrong, and that a reply in good
// order is never touched.
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/reply_format.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();

  testWidgets('the next turn sends the corrected reply', (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(t.view.reset);
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(1440, 900);
    try {
      final provider = await FakeProvider.start(t);
      await t.runAsync(seedVault);
      await t.openApp();
      final vault = t.studio.widget.vault as Vault;
      await t.settle(useProvider(vault, provider.endpoint), 'the provider');
      await t.settle(t.studio.refresh() as Future<void>, 'the room');
      for (final (n, text) in ['Are you there?', 'And now?'].indexed) {
        await t.enterText(find.byType(TextField).first, text);
        await t.pump();
        await t.tap(find.byTooltip('Send').hitTestable());
        await t.until(() => provider.requests.length > n, 'request $n');
        await provider.reply(t, 'Nell: *I am *not* going.\n"Sure."*I nod.*');
        await t.until(
          () => (t.studio.messages as List<Message>).last.role == 'assistant',
          'the reply',
        );
        await t.rest();
      }
      const tidy = '*I am **not** going.*\n"Sure." *I nod.*';
      expect(t.studio.messages.last.body, tidy);
      expect(provider.requests.last, contains(jsonEncode(tidy).split('"')[1]));
      expect(provider.requests.last, isNot(contains('Nell: *I am')));
      await t.closeApp();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  void writes(String source, String expected, {String speaker = 'Nell'}) {
    expect(tidyReply(source, speaker: speaker), expected, reason: source);
    // A second reading finds nothing left to do.
    expect(tidyReply(expected, speaker: speaker), expected, reason: expected);
  }

  test('asterisks a model dropped, moved or doubled', () {
    writes('*I nod and look away.', '*I nod and look away.*');
    writes('I nod.*\nFine.', '*I nod.*\nFine.');
    writes('*I nod. *\nFine.', '*I nod.* \nFine.');
    writes('*I am *not* going.*', '*I am **not** going.*');
    writes('*I am **not* going.*', '*I am **not** going.*');
    writes('*I am *not** going.*', '*I am **not** going.*');
    writes('*The lan*tern is out.*', '*The lantern is out.*');
    writes('*She wraps\n\nit twice.*', '*She wraps*\n\n*it twice.*');
    writes('**Note the time.', 'Note the time.');
    writes('*I say **no and wait.*', '*I say no and wait.*');
  });

  test('narration and speech that touch get their space', () {
    writes('*I nod.*Fine.', '*I nod.* Fine.');
    writes('"Sure."*I nod.*', '"Sure." *I nod.*');
    writes('*nods*Sure.', '*nods* Sure.');
    writes('That is *un*likely.', 'That is *un*likely.');
    writes('The *Tin Cup*’s bell.', 'The *Tin Cup*’s bell.');
  });

  test('a quotation mark gets its missing partner', () {
    writes('"Come here. *I wait.* "Now."', '"Come here." *I wait.* "Now."');
    writes('*I nod.* Sure, go on."', '*I nod.* "Sure, go on."');
    writes('“Come here.\n\n“And sit.”', '“Come here.”\n\n“And sit.”');
    writes('The plank is 6" wide.', 'The plank is 6" wide.');
    writes('"I was *so* tired."', '"I was *so* tired."');
    writes('*"Bread," I say. "Warm."*', '*"Bread," I say. "Warm."*');
  });

  test('other ways to write the same marks', () {
    writes('_I nod._ Fine.', '*I nod.* Fine.');
    writes('__No.__ I said it.', '**No.** I said it.');
    writes('<i>I nod.</i> <b>No.</b>', '*I nod.* **No.**');
    writes('＊I nod.＊ Fine.', '*I nod.* Fine.');
    writes('Save it as my_old_file.txt.', 'Save it as my_old_file.txt.');
    writes('`_name_` stays.', '`_name_` stays.');
  });

  test('the speaker’s name in front of a reply', () {
    writes('Nell: *I nod.* Fine.', '*I nod.* Fine.');
    writes('**Nell:** Fine.', 'Fine.');
    writes('Nell.', 'Nell.');
    writes('Osric: that is a name.', 'Osric: that is a name.');
    writes('Nell: ', 'Nell: ', speaker: '');
  });

  test('marks that are prose stay', () {
    for (final prose in [
      '2 * 3 is 6, and 4*5 is 20.',
      'f*ck this s*it',
      '* north shutter\n* south shutter\n* * *\n*****',
      r'\*not narration\*',
      '***Now.***',
      '*I am **not***',
      'It’s fine. 🌊\n\n- one\n- two',
    ]) {
      writes(prose, prose);
    }
  });

  // Invented prose in every order, then with one mark damaged.
  test('good replies never change, and damaged ones settle at once', () {
    final random = Random(7);
    const words = [
      'the', 'lantern', 'rope', 'fog', 'bell', 'slowly', 'and', 'wait', //
      'harbour', 'you', 'quiet', 'it’s',
    ];
    String phrase() => [
      for (var i = 0; i < 3 + random.nextInt(7); i++)
        words[random.nextInt(words.length)],
    ].join(' ');
    String part() => switch (random.nextInt(5)) {
      0 => '*${phrase()}.*',
      1 => '"${phrase()}."',
      2 => '${phrase()}.',
      3 => '*"${phrase()}," ${phrase()}.*',
      _ => '*${phrase()} **${phrase().split(' ').first}** ${phrase()}.*',
    };
    var written = 0;
    for (var n = 0; n < 4000; n++) {
      final good = [
        for (var p = 0; p < 1 + random.nextInt(4); p++)
          [for (var i = 0; i < 1 + random.nextInt(3); i++) part()].join(' '),
      ].join('\n\n');
      expect(tidyReply(good), good);
      final marks = RegExp('["*]').allMatches(good).toList();
      if (marks.isEmpty) continue;
      final at = marks[random.nextInt(marks.length)].start;
      final damaged = switch (random.nextInt(4)) {
        0 => good.replaceRange(at, at + 1, ''),
        1 => good.replaceRange(at, at, good[at]),
        2 => good.replaceRange(at, at, ' '),
        _ => good.replaceRange(at + 1, at + 1, ' '),
      };
      final tidy = tidyReply(damaged);
      if (tidy != damaged) written++;
      expect(tidyReply(tidy), tidy, reason: damaged);
      // Only marks and spaces: every word is still there, in order.
      String said(String s) => s.replaceAll(RegExp(r'["*\s]'), '');
      expect(said(tidy), said(damaged));
    }
    expect(written, greaterThan(1500));
  });
}
