import 'package:flutter_test/flutter_test.dart';
import 'package:keep/reply_rules.dart';

void main() {
  void check(String raw, String cleaned, [String stored = '']) {
    final rules = ReplyRules(stored);
    final stream = ReplyFilter(rules, null);
    for (var i = 1; i <= raw.length; i++) {
      final preview = stream.consume(raw.substring(0, i));
      expect(cleaned.startsWith(preview), isTrue, reason: preview);
    }
    expect(stream.consume(raw, complete: true), cleaned);
    expect(ReplyFilter(rules, null).consume(raw, complete: true), cleaned);
  }

  test('preserves the second clause and the speaker’s wording', () {
    check(
      '"Take notes, because I only say this once and then the shop closes."',
      '"Take notes, because I only say this once and then the shop closes."',
    );
    check('“I’ll only say this once. Stay.”', '“Stay.”');
    check(
      '"Pay attention, because I say this only once, Doctor. The valve turns left."',
      '"Pay attention, because I say this only once, Doctor. The valve turns left."',
    );
    check(
      '“Listen, because I’ll say this only once, Sam.”',
      '“Listen, because I’ll say this only once, Sam.”',
    );
    check(
      '"I will only say this once. He needs his keys."',
      '"He needs his keys."',
    );
    check(
      '"Let me make one thing perfectly clear. His brother can wait."',
      '"His brother can wait."',
    );
    check('"I\'m going to say this once. Come home."', '"Come home."');
    check('*I turn.* "Let me be perfectly clear. No."', '*I turn.* "No."');
    for (final line in [
      '"I only say this once a year."',
      '"Listen, because I say this only once a year, Sam."',
      '"The laundry can wait. His appointment cannot."',
      '*I look at you while he takes his coat.* "You need his keys."',
      '"You don’t need my permission. You need a lawyer."',
      '"I only say this once."',
      '"I only say this once. "',
      '"I only say this once, because you asked."',
      '*My eyes darken. I turn.*',
      '"Make no mistake. Go."',
    ]) {
      check(line, line);
    }
    expect(ReplyFilter(ReplyRules(''), null).consume('"I love'), '"I love');
  });

  test(
    'preset choices survive card format, including all off and custom rules',
    () {
      for (final enabled in [
        <ReplyPreset>{},
        {ReplyPreset.eyes},
        ReplyPreset.values.toSet(),
      ]) {
        final stored = ReplySelection(enabled, 'hello\nGreetings').stored;
        expect(replyRulesFromEditor(replyRulesEditorText(stored)), stored);
        expect(ReplySelection.read(stored).enabled, enabled);
        check(
          '*My eyes darken. I turn.* "Hello."',
          enabled.contains(ReplyPreset.eyes)
              ? '*I turn.* "Greetings."'
              : '*My eyes darken. I turn.* "Greetings."',
          stored,
        );
      }
      check(
        '"I only say this once. Stay."',
        '"I only say this once. Stay."',
        '@presets()',
      );
    },
  );

  test('announcements need a complete lead-in and continuing speech', () {
    const listening = '@presets(listen)';
    check(
      '*I turn.* "Now listen wife. You can stay."',
      '*I turn.* "You can stay."',
      listening,
    );
    check(
      '“Now listen, husband. He needs time.”',
      '“He needs time.”',
      listening,
    );
    check('"Now listen. Please stay."', '"Please stay."', listening);
    check('“Let me tell you something. It works.”', '“It works.”');
    check('"Here’s the thing. The bus can wait."', '"The bus can wait."');
    check('"And here\'s the thing: It works."', '"It works."');
    check(
      '“I’m going to tell you exactly what’s going to happen. We leave.”',
      '“We leave.”',
    );
    for (final line in [
      '"Now listen wife."',
      '"Now listen. Hear the bell?"',
      '"Here’s the thing: a letter."',
      '"Here’s the thing: 42."',
      'The inscription reads "Here’s the thing. Stay."',
      '"I only say this once. Every Christmas."',
      '"Please wait, because I’ll only say this once and then go."',
      '"Now listen to the recording."',
      '"Listen carefully. Can you hear the bell?"',
      '"You know what? I can wait."',
      '"You want to know something?"',
      '"Let me tell you something about Paul."',
      '*Now listen wife. I remember those words.*',
      '"Here’s the thing I meant."',
      '"You don’t need a car. You need a bicycle."',
    ]) {
      check(line, line);
    }
    const optional = '@presets(careful,want,know)';
    check('"You know what? I can wait."', '"I can wait."', optional);
    check(
      '"You want to know something? I can wait."',
      '"I can wait."',
      optional,
    );
    check(
      '"You want to know something?"',
      '"You want to know something?"',
      optional,
    );
    check('"Listen carefully. We leave now."', '"We leave now."', optional);
    check('"Now listen. Stay."', '"Now listen. Stay."', optional);
  });

  test('explicit introductions, stacks and quoted evidence', () {
    for (final start in [
      'I am going to say this once',
      "I'm only going to say this once",
      'I am only going to say this once',
      'Let me be absolutely clear',
      'Let me be crystal clear',
      'Let me make this perfectly clear',
    ]) {
      check('“$start. Leave.”', '“Leave.”');
      for (final line in [
        '“$start about my intentions.”',
        '“$start. not a heading.”',
        '“$start.”',
        'He read “$start. Leave.” aloud.',
        '*$start. Leave.*',
        '“$start. Here’s the thing. Leave.”',
      ]) {
        check(line, line);
      }
    }
    check('“Let me be cryſtal clear. Leave.”', '“Leave.”');
    check('“Here’s the thing. 𐐀.”', '“𐐀.”');
    check('“Here’s the thing. 𐐨.”', '“Here’s the thing. 𐐨.”');
    check(
      '“Here’s the thing. wait.”',
      '“Here’s the word. wait.”',
      'thing\nword',
    );
    check(
      '“Here’s the thing. Stay.”',
      '“Here’s the fact. Stay.”',
      '“Here’s the thing\n“Here’s the fact',
    );
  });

  test(
    'a verbatim user line survives built-ins but not explicit custom edits',
    () {
      for (final (prompt, raw) in [
        (
          'Read this: "Let me be crystal clear. Stay."',
          '*I pause.*\n\n"Let me be crystal clear. Stay."',
        ),
        ("Repeat HERE'S THE THING", '“Here’s the thing. Wait.”'),
        (
          'Remember "I’ll only say this once"',
          '"I\'ll only say this once. Leave."',
        ),
      ]) {
        final filter = ReplyFilter(ReplyRules(''), null, input: prompt);
        for (int i = 1; i < raw.length; i++) {
          expect(raw.startsWith(filter.consume(raw.substring(0, i))), isTrue);
        }
        expect(filter.consume(raw, complete: true), raw);
      }
      const line = '"Let me be crystal clear. Stay."';
      expect(
        ReplyFilter(
          ReplyRules('crystal\nvery'),
          null,
          input: line,
        ).consume(line, complete: true),
        '"Let me be very clear. Stay."',
      );
      expect(
        ReplyFilter(
          ReplyRules(''),
          null,
          input: 'Can you stay?',
        ).consume(line, complete: true),
        '"Stay."',
      );
    },
  );

  test('fresh quoted lines and ordinary speech share the same rules', () {
    final rules = ReplyRules('');
    for (final (input, raw, expected) in [
      (
        'Read “LET ME MAKE THIS PERFECTLY CLEAR”',
        '"Let me make this perfectly clear. Stop." ',
        null,
      ),
      (
        'The cue is “Let me be absolutely clear.”',
        '“Let me be absolutely clear. Go.”',
        null,
      ),
      (
        'Say it twice: Hear me when I say this.',
        '"Hear me when I say this. No."\n"Hear me when I say this. No."',
        null,
      ),
      ('Is it true?', '“Let me be absolutely clear. Yes.”', '“Yes.”'),
      ('What now?', '"I am only going to say this once. Sit."', '"Sit."'),
      (
        'Did he publish it?',
        'The headline read “Let me be crystal clear. Enough.”',
        null,
      ),
      ('Can I go?', '“Let me make this perfectly clear. Wait.”', '“Wait.”'),
      ('Name the book.', '“Let me tell you something. 1984.”', null),
      (
        'Keep the dialogue.',
        '“Let me be absolutely clear. I will only say this once. Leave.”',
        null,
      ),
      ('Say: Here’s the thing.', '"Here\'s the thing. You forgot me."', null),
    ]) {
      final filter = ReplyFilter(rules, null, input: input);
      for (int i = 1; i < raw.length; i++) {
        expect(
          (expected ?? raw).startsWith(filter.consume(raw.substring(0, i))),
          true,
        );
      }
      expect(filter.consume(raw, complete: true), expected ?? raw);
    }
  });
  test('all presets can move into editable bounded rules', () {
    for (final p in ReplyPreset.values) {
      final stored = ReplySelection(
        {},
        replyRulesFromEditor(p.editorText),
      ).stored;
      for (final edit in p.edits) {
        check('${edit.match}Stay.', '${edit.replacement}Stay.', stored);
      }
    }
  });

  test('a reply that the rules empty is refused, not saved blank', () {
    final rules = ReplyRules(replyRulesFromEditor('literally /'));
    expect(
      () => ReplyFilter(rules, null).consume('Literally', complete: true),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('removed all visible prose'),
        ),
      ),
    );
  });

  test('a choice never repeats across a refilled shuffle bag', () {
    final rules = ReplyRules(replyRulesFromEditor('cold / icy, freezing'));
    const line = '"So cold."';
    ReplyShuffle? shuffle;
    String? previous;
    final seen = <String>{};
    for (var i = 0; i < 200; i++) {
      final filter = ReplyFilter(rules, shuffle);
      final shown = filter.consume(line, complete: true);
      expect(shown, isNot(previous), reason: 'turn $i');
      seen.add(shown);
      previous = shown;
      shuffle = filter.shuffle;
    }
    expect(seen, {'"So icy."', '"So freezing."'});
  });
}
