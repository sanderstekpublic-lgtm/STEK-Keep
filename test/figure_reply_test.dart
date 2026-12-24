import 'package:flutter_test/flutter_test.dart';
import 'package:keep/figure_reply.dart';
import 'package:keep/conversation.dart' show Inference;
import 'package:keep/native_formats.dart' show readChat;
import 'package:material_ui/material_ui.dart';

// Narration reads as {text}, bold as [text], both as {[text]}. Paragraphs are
// joined with " / ".
String shown(String source, {bool partial = false}) =>
    readReply(source, partial: partial)
        .map(
          (paragraph) => paragraph.map((run) {
            final text = run.bold ? '[${run.text}]' : run.text;
            return run.beat ? '{$text}' : text;
          }).join(),
        )
        .join(' / ');

void main() {
  testWidgets(
    'the first animated frame shows prose and withholds a private appendix',
    (tester) async {
      final record = Inference(
        'Conversation',
        'f',
        'p',
        'endpoint',
        '',
        [],
        null,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: FigureReply(stream: record)),
        ),
      );
      String painted() => tester
          .widgetList<RichText>(
            find.descendant(
              of: find.byType(FigureReply),
              matching: find.byType(RichText),
            ),
          )
          .map((w) => w.text.toPlainText())
          .join();
      record.appendToken('Hello.', 1);
      const frame = Duration(milliseconds: 16);
      await tester.pump(frame);
      expect(record.preview, 'Hello.');
      await tester.pump(frame);
      expect(painted(), startsWith('H'));
      record.appendToken('\n  ## Thought\nhidden', 33);
      await tester.pump(frame);
      await tester.pump(frame);
      expect(painted(), 'Hello.');
      record.completeContent('Hello.\n  ## Thought\nhidden', 65);
      await tester.pumpAndSettle();
      expect(painted(), 'Hello.');
      await tester.pumpWidget(const SizedBox());
      record.dispose();
    },
  );

  test('an empty list of tool calls is not a tool call', () {
    Map<String, Object?> body(List<Object?> calls) => {
      'choices': [
        {
          'message': {'content': 'Hi', 'tool_calls': calls},
          'finish_reason': 'stop',
        },
      ],
    };
    expect(readChat(body(const [])).text, 'Hi');
    expect(
      () => readChat(
        body([
          {'id': 'call'},
        ]),
      ),
      throwsFormatException,
    );
  });

  test('speech reads visible prose and preserves measurements and math', () {
    expect(
      spokenReply('*I cut a 6" plank.*\n“Make **two**. 2*3 is six.”'),
      'I cut a 6" plank.\nMake two. 2*3 is six.',
    );
  });

  test('each loose mark belongs to a single phrase on its own line', () {
    final source = List.filled(2000, '* A.* B. * C.* D.').join('\n');
    expect(spokenReply(source), List.filled(2000, ' A. B.  C. D.').join('\n'));
  });

  group('Well-formed replies', () {
    test('narration lines and speech lines', () {
      expect(
        shown(
          '*I set my coffee down and look at you.*\n'
          'You could have told me that earlier.\n'
          '*I fold my arms.*',
        ),
        '{I set my coffee down and look at you.} / '
        'You could have told me that earlier. / '
        '{I fold my arms.}',
      );
    });

    test('narration and speech share a line', () {
      expect(
        shown('*I nod.* Fine. *I shrug.* If you say so.'),
        '{I nod.} Fine. {I shrug.} If you say so.',
      );
    });

    test('emphasis inside speech', () {
      expect(
        shown(
          'The story *Three Tin Cups* has one good line. It says '
          '*the tea is hot, the chair is by the window.* A host '
          'can’t do more than that.',
        ),
        'The story {Three Tin Cups} has one good line. It says '
        '{the tea is hot, the chair is by the window.} A host '
        'can’t do more than that.',
      );
    });

    test('quotation marks leave speech', () {
      expect(
        shown('“All.” That’s the word. *I say it twice.*'),
        'All. That’s the word. {I say it twice.}',
      );
    });

    test('an inch mark and an apostrophe stay in narration', () {
      expect(
        shown('*I cut a 6" plank and don\'t look up.*'),
        '{I cut a 6" plank and don\'t look up.}',
      );
    });

    test('narration across paragraphs inside one pair', () {
      expect(
        shown('*I set the lantern down.\n\nThe wind turns.*\nCome up.'),
        '{I set the lantern down.} / {The wind turns.} / Come up.',
      );
    });

    test('bold, and bold with narration', () {
      expect(shown('That is **not** mine.'), 'That is [not] mine.');
      expect(shown('***Now.***'), '{[Now.]}');
    });

    test('emphasis inside narration', () {
      expect(
        shown('*I look at you, **really** look, and wait.*'),
        '{I look at you, }{[really]}{ look, and wait.}',
      );
      expect(
        shown('**Listen. *I lean in.* Now.**'),
        '[Listen. ]{[I lean in.]}[ Now.]',
      );
    });
  });

  group('Marks that are prose', () {
    test('a mark with a space on both sides', () {
      expect(shown('Two * three is six.'), 'Two * three is six.');
    });

    test('marks inside words', () {
      expect(shown('f*ck this s*it'), 'f*ck this s*it');
      expect(shown('2*3 is 6 and 4*5 is 20'), '2*3 is 6 and 4*5 is 20');
    });

    test('a list and a rule', () {
      expect(
        shown('* north shutter\n* south shutter\n* * *\n*****'),
        '* north shutter / * south shutter / * * * / *****',
      );
    });

    test('an escaped mark', () {
      expect(shown(r'\*not narration\*'), r'\*not narration\*');
    });

    test('bold left open', () {
      expect(shown('**Note the time.'), '**Note the time.');
    });
  });

  group('Marks a model dropped or misplaced', () {
    test('no closing mark: narration to the end of the line', () {
      expect(
        shown('*I set my coffee down.\nYou could have told me.'),
        '{I set my coffee down.} / You could have told me.',
      );
      expect(shown('Sure. *I nod and smile.'), 'Sure. {I nod and smile.}');
    });

    test('no closing mark, and the next paragraph is well formed', () {
      expect(
        shown('*I set my coffee down.\nFine.\n*I fold my arms.*'),
        '{I set my coffee down.} / Fine. / {I fold my arms.}',
      );
    });

    test('no closing mark, and the next narration follows a quotation', () {
      expect(
        shown('*I set my coffee down.\n"Fine."*I fold my arms.*'),
        '{I set my coffee down.} / Fine.{I fold my arms.}',
      );
    });

    test('no opening mark: narration from the start of the line', () {
      expect(
        shown('I set my coffee down.*\nYou could have told me.'),
        '{I set my coffee down.} / You could have told me.',
      );
      expect(
        shown('*I nod.* Fine. I shrug.* If you say so.'),
        '{I nod.}{ Fine. I shrug.} If you say so.',
      );
    });

    test('a space inside the marks', () {
      expect(shown('*I nod. *\nFine.'), '{I nod. } / Fine.');
      expect(shown('* I nod.*\nFine.'), '{ I nod.} / Fine.');
    });

    test('no space after the closing mark', () {
      expect(shown('*I nod.*Fine.'), '{I nod.}Fine.');
      expect(
        shown('*nods*Sure, *shrugs*if you say so.'),
        '{nods}Sure, {shrugs}if you say so.',
      );
    });

    test('an unclosed mark inside narration stays in the prose', () {
      expect(shown('*I say **no and wait.*'), '{I say **no and wait.}');
    });
  });

  group('Quotation marks a model dropped, or that touch emphasis', () {
    test('beside emphasis', () {
      expect(
        shown('"*Please*, don\'t go." I say.'),
        '{Please}, don\'t go. I say.',
      );
      expect(
        shown('"Come here, **now**" I say. "Go."'),
        'Come here, [now] I say. Go.',
      );
      expect(shown('*"**Rope**," I say.*'), '[Rope],{ I say.}');
    });

    test('without the closing or the opening one', () {
      expect(shown('"Come here.\n\n"And sit."'), 'Come here. / And sit.');
      expect(shown('*I nod.* Sure, go on."'), '{I nod.} Sure, go on.');
      expect(shown('It is 6" wide.'), 'It is 6" wide.');
    });
  });

  group('Stress inside narration is bold', () {
    test('one star, a star short, or marks that touch', () {
      const bold = '{I am }{[not]}{ going out.}';
      expect(shown('*I am **not** going out.*'), bold);
      expect(shown('*I am *not* going out.*'), bold);
      expect(shown('*I am **not* going out.*'), bold);
      expect(shown('*I am *not** going out.*'), bold);
      expect(shown('*I am **not***'), '{I am }{[not]}');
      expect(shown('***Not** today, I say.*'), '{[Not]}{ today, I say.}');
    });

    test('narration without its opening mark runs past a bold word', () {
      expect(
        shown('I am **not** going out.* Fine.'),
        '{I am }{[not]}{ going out.} Fine.',
      );
    });

    test('a star dropped into a word does not end the narration', () {
      expect(
        shown('*The lan*tern is out. I am **certain**, and cold.*'),
        '{The lan}{tern is out. I am }{[certain]}{, and cold.}',
      );
    });

    test('a sentence after a dropped closing mark is not stress', () {
      expect(shown('*I nod. *I shrug.* Fine.'), '{I nod. }{I shrug.}{ Fine.}');
    });

    test('a reply still arriving keeps what it has shown', () {
      const reply = '*I am **not** going out.*\n*The rain **stops***\nFine.';
      for (var end = 1; end <= reply.length; end++) {
        final text = shown(reply.substring(0, end), partial: true);
        expect(text.contains('*'), isFalse, reason: 'at $end: $text');
      }
      expect(shown(reply, partial: true), shown(reply));
    });
  });

  // Invented replies in shapes that models produce.
  group('Speech a model put inside the narration marks', () {
    test('quoted speech in a wrapped paragraph reads as speech', () {
      expect(
        shown(
          '*And the cuff of my left sleeve is grey with flour.*\n\n'
          '*"Bread," I say. "Warm. And you\'ve had your thumb in the loaf." '
          'I nod at the pantry door.*\n\n'
          '*I keep kneading.*\n\n'
          '*"Did you save me the crust?"*',
        ),
        '{And the cuff of my left sleeve is grey with flour.} / '
        'Bread,{ I say. }Warm. And you\'ve had your thumb in the loaf.'
        '{ I nod at the pantry door.} / '
        '{I keep kneading.} / '
        'Did you save me the crust?',
      );
    });

    test('a quotation that runs over several wrapped paragraphs', () {
      expect(
        shown(
          '*"The dough rests here," I whisper. "Lid on, away from the draft.*\n\n'
          '*The apples come in from the yard before the rain.*\n\n'
          '*Heat the oven and leave it until four."*\n\n'
          '*I wipe my hands.*',
        ),
        'The dough rests here,{ I whisper. }Lid on, away from the draft. / '
        'The apples come in from the yard before the rain. / '
        'Heat the oven and leave it until four. / '
        '{I wipe my hands.}',
      );
    });

    test('curly marks, a quoted word, and bold inside the quotation', () {
      expect(
        shown('*I mouth “thank you” and go.*'),
        '{I mouth }thank you{ and go.}',
      );
      expect(
        shown('*"I said **no**," I tell him.*'),
        'I said [no],{ I tell him.}',
      );
    });

    test('plain speech ends a quotation the narration left open', () {
      expect(
        shown('*I say "wait.*\nCome back.\n*I hold the door.*'),
        '{I say }wait. / Come back. / {I hold the door.}',
      );
    });

    test('narration inside quoted plain speech stays narration', () {
      expect(
        shown('"Fine, *I shrug.* whatever."'),
        'Fine, {I shrug.} whatever.',
      );
    });
  });

  group('A reply that is still arriving', () {
    test('every prefix of a reply shows no raw narration mark', () {
      const reply =
          '*I set my coffee down.*\nYou could have told me, *really*.\n'
          '*I fold my arms.*';
      for (var end = 1; end <= reply.length; end++) {
        final text = shown(reply.substring(0, end), partial: true);
        expect(text.contains('*'), isFalse, reason: 'at $end: $text');
      }
    });

    test('open narration shows as narration', () {
      expect(shown('Sure. *I nod and', partial: true), 'Sure. {I nod and}');
      expect(shown('Sure. *', partial: true), 'Sure. ');
    });

    test('open bold shows as bold until the reply ends', () {
      expect(shown('It is **not', partial: true), 'It is [not]');
      expect(shown('It is **not'), 'It is **not');
    });

    test('the finished reply reads like its last partial frame', () {
      const reply = '*I set my coffee down.\nYou could have told me.';
      expect(shown(reply, partial: true), shown(reply));
    });

    // The text FigureReply indexes and reveals: the runs joined.
    String plain(String source) => readReply(
      source,
      partial: true,
    ).expand((p) => p).map((run) => run.text).join();

    // Each packet only adds to what the reply shows, and no formatting mark
    // shows on the way.
    void expectGrowing(String reply) {
      for (var end = 1; end < reply.length; end++) {
        final before = plain(reply.substring(0, end));
        final after = plain(reply.substring(0, end + 1));
        expect(
          RegExp('["“”*]').hasMatch(before),
          isFalse,
          reason: 'at $end: $before',
        );
        expect(
          after.startsWith(before),
          isTrue,
          reason: 'at $end: "$before" then "$after"',
        );
      }
    }

    test('an opening quotation mark waits for the speech it opens', () {
      expect(shown('I look up. "', partial: true), 'I look up. ');
      expect(shown('I look up. “', partial: true), 'I look up. ');
      expectGrowing('I look up. "Come here." *I wait.* "Now."');
      expectGrowing('*I glance at the window.* “Is that rain?” *I say “wait.*');
    });

    test('half of a bold closing mark does not close earlier narration', () {
      expect(shown('It is **not*', partial: true), 'It is [not]');
      expectGrowing('*I lean on the rail\n\nThat is **not** what I promised.');
    });
  });

  testWidgets('a split surrogate pair waits for its second half', (
    tester,
  ) async {
    // A Figure with every reply rule off streams without a ReplyFilter.
    final record = Inference(
      'Conversation',
      'f',
      'p',
      'endpoint',
      '',
      [],
      null,
    );
    const frame = Duration(milliseconds: 16);
    record.appendToken('Hi \ud83d', 0);
    await tester.pump(frame);
    expect(record.preview, 'Hi');
    record.appendToken('\ude0a', 16);
    await tester.pump(frame);
    expect(record.preview, 'Hi \u{1f60a}');
    record.dispose();
  });

  testWidgets('a streaming reply keeps the rows it has finished revealing', (
    tester,
  ) async {
    final record = Inference(
      'Conversation',
      'f',
      'p',
      'endpoint',
      '',
      [],
      null,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: FigureReply(stream: record)),
        ),
      ),
    );
    const frame = Duration(milliseconds: 16);
    record.appendToken(
      [
        for (var i = 0; i < 40; i++) 'Paragraph $i of a long reply.',
      ].join('\n\n'),
      1,
    );
    await tester.pump(frame);
    // The reveal takes at most a second.
    await tester.pump(const Duration(seconds: 2));
    Text first() => tester.widget<Text>(
      find
          .descendant(of: find.byType(FigureReply), matching: find.byType(Text))
          .first,
    );
    final before = first();
    expect(before.textSpan!.toPlainText(), 'Paragraph 0 of a long reply.');
    record.appendToken(' It goes on.', 33);
    await tester.pump(frame);
    await tester.pump(frame);
    expect(identical(first(), before), isTrue);
    await tester.pumpWidget(const SizedBox());
    record.dispose();
  });
}
