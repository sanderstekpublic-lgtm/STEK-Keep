import 'package:flutter_test/flutter_test.dart';
import 'package:keep/figure_card.dart';
import 'package:keep/vault.dart';

// Text a person or another writer can put in a Figure field. Each must come
// back from Keep Figure.yaml exactly as it went in.
const _awkward = [
  '',
  'One line.',
  'Two paragraphs.\n\nThe second one.',
  'Ends with one newline.\n',
  'Ends with two.\n\n',
  'Ends with three.\n\n\n',
  '  Starts indented.\nThen not.',
  '\nStarts with a blank line.',
  '   \nStarts with a line of spaces.',
  '\tStarts with a tab.\nline two',
  'Trailing spaces   \nline two  ',
  'A line of spaces\n    \nbetween.',
  'no',
  'yes',
  '1.10',
  '~',
  'null',
  '- not a list',
  '# not a comment',
  'key: not a map',
  '"quoted" and \\backslash\\',
  '---\ndocument marker\n...',
  'Windows line\r\nending',
  'Bell \u0007 and DEL \u007f',
  'Line separator',
  'Bom ﻿ inside',
  'Grüße. Čaj. Emoji 😀 and accents é.',
  ' ',
  '\n',
  '\n\n',
  '|',
  '>',
  '&anchor *alias !tag %directive @reserved `tick',
];

Map<String, String> _fieldsWith(String value) => {
  for (final key in Figure(id: '', name: '', soul: '').fields.keys)
    // Reply rules have their own editor form; sex and the relations accept
    // only their listed values.
    if (key != 'id' &&
        key != 'replyRules' &&
        key != 'sex' &&
        !relationChoices.containsKey(key))
      key: value,
};

void main() {
  test('every awkward text survives write and read in every field', () {
    for (final value in _awkward) {
      final text = _fieldsWith(value)..['name'] = 'Iris';
      final card = readFigureCard(writeFigureCard(FigureCard(text, [], {})));
      // Empty optional fields stay absent for older readers.
      expect(
        card.text,
        {...text, 'replyRules': '', 'sex': ''}..removeWhere(
          (key, text) =>
              (key == 'narrationStyle' ||
                  key == 'revisionDirection' ||
                  afterDarkColumns.contains(key)) &&
              text.isEmpty,
        ),
        reason: value,
      );
    }
  });

  test('the card names every authored Figure field and nothing else', () {
    final fields = Figure(id: '', name: '', soul: '').fields.keys.toSet()
      ..remove('id');
    final written = writeFigureCard(FigureCard({}, [], {}));
    final keys = RegExp(
      r'^([A-Za-z]+):',
      multiLine: true,
    ).allMatches(written).map((m) => m[1]!).toSet();
    expect(
      keys,
      {...fields, 'format', 'photos'}..removeAll([
        'narrationStyle',
        'revisionDirection',
        ...relationChoices.keys,
        ...afterDarkColumns,
      ]),
    );
    final related = writeFigureCard(
      FigureCard({'heightRelation': 'taller'}, [], {}),
    );
    expect(related, contains('heightRelation: "taller"'));
    expect(related, isNot(contains('attractionRelation:')));
    expect(readFigureCard(related).text['heightRelation'], 'taller');
    expect(
      () => readFigureCard(related.replaceFirst('"taller"', '"towering"')),
      throwsFormatException,
    );
    expect(written, isNot(contains('narrationStyle:')));
    expect(written, isNot(contains('After Dark')));
    final filled = writeFigureCard(
      FigureCard({'darkBody': 'Body note.'}, [], {}),
    );
    expect(filled, contains('# === After Dark ===\n'));
    expect(filled, contains('darkBody: '));
    expect(filled, isNot(contains('darkActs')));
    expect(readFigureCard(filled).text['darkBody'], 'Body note.');
  });

  test('paragraphs are written as paragraphs, not escapes', () {
    final written = writeFigureCard(
      FigureCard(
        {'name': 'Iris', 'soul': 'First paragraph.\n\nSecond paragraph.'},
        [],
        {},
      ),
    );
    expect(
      written,
      contains('soul: |-\n  First paragraph.\n\n  Second paragraph.\n'),
    );
    expect(written, contains('name: "Iris"\n'));
  });

  test('reply rules are written in the editor form and stored again', () {
    const stored = 'Kettle\npot\nurn\n\nRain\nwarm drizzle\n\nliterally';
    final written = writeFigureCard(
      FigureCard({'name': 'Iris', 'soul': '', 'replyRules': stored}, [], {}),
    );
    expect(written, contains('Kettle / pot, urn'));
    expect(readFigureCard(written).text['replyRules'], stored);
  });

  test('photos and models survive write and read', () {
    const photos = <CardPhoto>[
      (file: 'photos/0.png', kind: 'photo', name: 'a "b".png', portrait: true),
      (file: 'photos/1.txt', kind: 'Figure source', name: 'x', portrait: false),
    ];
    final models = {
      'route': const ModelSettings(
        model: 'Gemma',
        endpoint: 'provider:arliai',
        pin: 'vision',
        budget: 4200,
        capacity: 262144,
        temperature: 1.1,
      ).fields,
      'director': const ModelSettings(
        model: 'Other',
        endpoint: 'provider:x',
      ).fields,
    };
    final card = readFigureCard(
      writeFigureCard(FigureCard({'name': 'Iris', 'soul': ''}, photos, models)),
    );
    expect(card.photos, photos);
    expect(card.models, models);
  });

  group('the reader names what is wrong', () {
    String card(String extra) =>
        '${writeFigureCard(FigureCard({'name': 'Iris', 'soul': ''}, [], {}))}$extra';
    void refuses(String source, String message) => expect(
      () => readFigureCard(source),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains(message),
        ),
      ),
    );

    test('unknown, repeated and mistyped fields', () {
      refuses(card('knowlege: "typo"\n'), 'Unknown field "knowlege"');
      refuses(card('mood: "calm"\n'), 'update Keep');
      refuses(card('soul: "again"\n'), 'Duplicate mapping key');
      refuses(
        card('').replaceFirst('style: ""', 'style: 12'),
        '"style" needs text',
      );
      refuses(card('route:\n  model: "m"\n'), 'route needs');
      refuses(card('').replaceFirst('sex: ""', 'sex: "Female"'), '"sex" needs');
    });
    test('format line', () {
      refuses('name: "Iris"\nsoul: ""\n', 'needs "format"');
      refuses(card('').replaceFirst('format: 1', 'format: 2'), 'unsupported');
    });
    test('broken indentation reports its line', () {
      refuses(
        card('').replaceFirst('photos: []', 'photos:\n- file: "a"\n  kind: ['),
        'not valid YAML at line',
      );
    });
    test('reply rules errors carry the card line', () {
      refuses(
        card('').replaceFirst('replyRules: ""', 'replyRules: "no slash here"'),
        'Line ',
      );
    });
  });

  test('a hand-edited card reads like the written one', () {
    const edited = '''
format: 1
name: Iris
sex: female
soul: |
  You restore greenhouse glass.

  You kept the first pane you ever broke.
replyRules: "very cold / freezing, icy"
photos: []
''';
    final card = readFigureCard(edited.replaceAll('\n', '\r\n'));
    expect(card.text['name'], 'Iris');
    expect(
      card.text['soul'],
      'You restore greenhouse glass.\n\nYou kept the first pane you ever broke.\n',
    );
    expect(card.text['replyRules'], 'very cold\nfreezing\nicy');
  });
}
