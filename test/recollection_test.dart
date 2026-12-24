import 'dart:convert';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/conversation.dart'
    show decodeReflection, Inference, actorScale, streamingText;
import 'package:keep/native_formats.dart';
import 'package:keep/recollection.dart';
import 'package:keep/soul_engine.dart';
import 'package:keep/vault.dart';

void main() {
  test('stream and final text agree on indented private sections', () {
    for (final end in [
      '\n  ## Thought\nhidden',
      '\r\t## MEMORY\rhidden',
      '\n## State\nhidden',
    ]) {
      final raw = 'Hello.$end';
      for (var i = 6; i <= raw.length; i++) {
        expect(
          streamingText(raw.substring(0, i)),
          'Hello.',
          reason: 'prefix $i of $raw',
        );
      }
      final record = Inference(
        'Conversation',
        'f',
        'p',
        'endpoint',
        '',
        [],
        null,
      );
      record.completeContent(raw, 1);
      expect(record.visible, 'Hello.');
    }
    for (final split in ['\r', '\n', '\u2028', '\u2029']) {
      expect(streamingText('Hello.${split}Relation'), 'Hello.');
    }
    expect(streamingText('Hello. Keep the letter.'), 'Hello. Keep the letter.');
  });

  test(
    'calibration accounts for cache usage without learning from other routes',
    () {
      Inference sample(int tokens, {String model = 'm'}) =>
          Inference('Conversation', 'f', 'p', 'endpoint', '', [], null)
            ..baselineInput = 1000
            ..requestedModel = model
            ..turnUs = 100
            ..visible = 'ok'
            ..usage = {'prompt_tokens': tokens};
      final cached = sample(0)
        ..usage = {
          'input_tokens': 600,
          'cache_read_input_tokens': 400,
          'cache_creation_input_tokens': 100,
        };
      expect(cached.reportedInput, 1100);
      expect(
        actorScale(
          [sample(900), sample(900), sample(1500, model: 'other')],
          'p',
          'm',
          1000,
        ),
        1,
      );
      expect(
        actorScale([sample(700), sample(695), sample(1350)], 'p', 'm', 1000),
        greaterThan(1.35),
      );
      expect(
        actorScale([sample(700), sample(800), sample(900)], 'p', 'm', 1000),
        1,
      );
      expect(
        actorScale([sample(1500), sample(1500), cached], 'p', 'm', 6000),
        1,
      );
    },
  );
  test('a historical voice quote cannot replay a hidden or active opening', () {
    const root = Message('a', null, 'assistant', 'Old parcel.');
    const later = [
      Message('u', 'a', 'user', 'Hello'),
      Message('b', 'u', 'assistant', 'Hi'),
      Message('v', 'b', 'user', 'Park'),
    ];
    const included = [root, ...later];
    const slice = (recent: later, recalled: 'Earlier');
    final f = Figure(id: 'f', name: 'Nell', soul: 'A baker');
    final msg = conversationMessages(f, [], slice);
    final styled = withEarlierVoice(msg, included, slice);
    expect(styled.first, msg.first);
    expect(styled.last, msg.last);
    expect(styled[1]['content'], contains('> Old parcel.'));
    expect(withEarlierVoice(msg, later, slice), same(msg));
    expect(
      withEarlierVoice(msg, included, (recent: included, recalled: null)),
      same(msg),
    );
  });
  test('plural matches are secondary and never widen regexes', () {
    List<String> hits(String q, List<Memory> items) => selectMemories(items, [
      Message('u', null, 'user', q),
    ]).map((m) => m.id).toList();
    const items = [
      Memory('a', 'Observed event', 'walnuts', false),
      Memory('b', 'Established fact', 'walnut', false),
      Memory('c', 'Observed event', 'walnut', false, trigger: r'walnuts'),
    ];
    expect(hits('walnut', items), ['b', 'a']);
    expect(hits('walnuts', items), ['c', 'a', 'b']);
    for (final (a, b) in [
      ('night', 'nights'),
      ('dress', 'dresses'),
      ('class', 'classes'),
      ('address', 'addresses'),
      ('parties', 'party'),
      ('watches', 'watch'),
    ]) {
      expect(hits(a, [Memory('x', 'Observed event', b, false)]), ['x']);
    }
    for (final (a, b) in [
      ('custom', 'customs'),
      ('leave', 'leaves'),
      ('mean', 'means'),
      ('good', 'goods'),
      ('saving', 'savings'),
      ('glass', 'glasses'),
    ]) {
      expect(hits(a, [Memory('x', 'Observed event', b, false)]), isEmpty);
      expect(hits(b, [Memory('x', 'Observed event', a, false)]), isEmpty);
    }
  });
  test('a majority of name-only hits cannot crowd out a weaker clue', () {
    final common = [
      for (int i = 0; i < 18; i++)
        Memory('a$i', 'Fact', 'Dana visited store $i', false),
    ];
    const owner = [
      Memory('p', 'Fact', 'Dana stayed home', true),
      Memory('r', 'Fact', 'Bring flowers', false, trigger: 'Dana'),
      Memory('q', 'Fact', 'The orchids need water', false),
      Memory('s', 'Fact', 'Dana grows orchids', false),
    ];
    List<String> query(String text) => selectMemories(
      [...common, ...owner],
      [Message('m', null, 'user', text)],
    ).map((m) => m.id).toList();
    expect(query('Dana orchid'), ['p', 'r', 's', 'q']);
    // Sixteen found by the search, and the pin beside them.
    expect(query('Dana weather'), hasLength(17));
    expect(query('Dana'), hasLength(17));
    expect(query('Dana visited'), hasLength(17));
    final split = [
      ...common.take(8),
      for (int i = 0; i < 8; i++)
        Memory('b$i', 'Fact', 'Sam visited store $i', false),
    ];
    expect(
      selectMemories(split, [const Message('q', null, 'user', 'Dana Sam')]),
      hasLength(16),
    );
  });
  test('pins take no place from the memories a search finds', () {
    final notes = [
      for (var i = 0; i < 20; i++)
        Memory('p$i', 'User-authored', 'Pinned fact $i.', true),
      const Memory(
        'kiln',
        'Observed event',
        'The kiln is booked for Thursday.',
        false,
      ),
    ];
    final hits = selectMemories(notes, const [
      Message('q', null, 'user', 'When is the kiln booked?'),
    ]);
    expect(hits, hasLength(21));
    expect(hits.last.id, 'kiln');
  });
  test('scripts without spaces share words inside a clause', () {
    for (final (body, question) in [
      ('我们在海边有一间小屋', '海边的小屋怎么样'),
      ('毎朝コーヒーを飲みます', 'コーヒーはどう'),
      ('เราไปทะเลด้วยกัน', 'ทะเลเป็นยังไง'),
    ]) {
      final hits = selectMemories(
        [
          Memory('a', 'Established fact', body, false),
          const Memory('b', 'Established fact', 'The gate is green.', false),
        ],
        [Message('q', null, 'user', question)],
      );
      expect(hits.map((m) => m.id), ['a'], reason: body);
    }
  });
  test('age only breaks ties and unknown event dates stay neutral', () {
    final now = DateTime.utc(2026, 12, 13);
    final items = [
      const Memory(
        'a',
        'Observed event',
        'clinic',
        false,
        eventDate: '2026-11-01',
      ),
      const Memory(
        'b',
        'Observed event',
        'clinic',
        false,
        horizon: 'Season',
        eventDate: '2026-11-01',
      ),
      const Memory('c', 'Observed event', 'clinic', false, learnedAt: 1),
      const Memory(
        'd',
        'Observed event',
        'clinic',
        false,
        horizon: 'Lifetime',
        eventDate: '1990-01-01',
      ),
      const Memory(
        'e',
        'Observed event',
        'clinic surgery',
        false,
        horizon: 'Season',
        eventDate: '2022-01-01',
      ),
    ];
    final hits = selectMemories(items, [
      const Message('q', null, 'user', 'clinic surgery'),
    ], now: now);
    expect(hits.map((m) => m.id), ['e', 'b', 'c', 'd', 'a']);
  });
  const source = [
    Message('a', null, 'user', 'On March 9, 2024 I moved.', [], 100),
    Message('b', 'a', 'assistant', 'I will call tomorrow.', [], 200),
  ];
  test('Director cites the supporting turns independently of diary coverage', () {
    final result = decodeReflection(
      '{"diary":"We talked.","learn":['
      '{"body":"Moved","kind":"established fact","horizon":"Season","sources":[1],"eventDate":"2024-03-09"},'
      '{"body":"Call","kind":"Promise","horizon":"weekly","sources":[2],"eventDate":"2024-03-09"}]}',
      ['diary', 'learn'],
      source: source,
    );
    expect(result.diary, 'We talked.');
    final first = result.memories.first, last = result.memories.last;
    expect(first.sources, ['a']);
    expect(first.eventDate, '2024-03-09');
    expect(first.learnedAt, 100);
    expect(first.kind, 'Established fact');
    expect(last.sources, ['b']);
    expect(last.learnedAt, 200);
    expect(last.eventDate, isNull);
    expect(last.horizon, 'Weekly');
    expect(decodeReflection('{"learn":[]}', ['learn']).memories, isEmpty);
    expect(decodeReflection('{"diary":"Hello"}', ['diary']).memories, isEmpty);
  });
  test('an answer in prose is refused without quoting it', () {
    expect(
      () => decodeReflection('Dear diary, we talked.', ['diary']),
      throwsA(
        isA<FormatException>()
            .having((e) => e.source, 'source', isNull)
            .having((e) => e.message, 'message', isNot(contains('Dear'))),
      ),
    );
  });
  test('reject a batch with bad labels or missing or invalid citations', () {
    const good = {
      'body': 'New',
      'kind': 'Promise',
      'horizon': 'Weekly',
      'sources': [1],
    };
    for (final invalid in <Object>[
      'old string',
      {'kind': 'Promise'},
      {...good, 'sources': []},
      {
        ...good,
        'sources': [0],
      },
      {
        ...good,
        'sources': [3],
      },
      {
        ...good,
        'sources': ['1'],
      },
      {...good, 'kind': 'User-authored'},
      {...good, 'horizon': 'Monthly'},
      {...good, 'body': ' '},
    ]) {
      expect(
        () => decodeReflection(
          jsonEncode({
            'learn': [good, invalid],
          }),
          ['learn'],
          source: source,
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'What If directions retain their author when followed by a player turn',
    () {
      final f = Figure.fromRow({
        'name': 'Nell',
        'userName': 'Mira',
        'scenarioTitle': 'At the station',
      });
      const history = [
        Message(
          'd',
          null,
          'user',
          'Wait alone. ((The bell rings.))',
          [],
          0,
          true,
        ),
        Message('a', 'd', 'assistant', '*I check the platform.*'),
        Message('u', 'a', 'user', 'I step off the train. ((Keep it brief.))'),
      ];
      final wire = conversationMessages(f, [], (
        recent: history,
        recalled: null,
      ));
      expect(wire.first['content'], isNot(contains('You are with Mira.')));
      expect(
        wire[1]['content'],
        'Scene direction (offstage):\n\nWait alone. ((The bell rings.))',
      );
      expect(
        wire.last['content'],
        'I step off the train.\n\nFor this reply only: Keep it brief.',
      );
      expect(
        attributedText(f, history),
        startsWith('Scene direction: Wait alone.'),
      );
      final retry = conversationMessages(f, [], (
        recent: [history.first],
        recalled: 'Earlier scene',
      ), direction: 'A short beat.');
      expect(
        retry.last['content'],
        '# What you have in mind this turn\n\n'
        '## Earlier together\nEarlier scene\n\n'
        '# Scene direction (offstage)\n\n'
        'Wait alone. ((The bell rings.))\n\n'
        'For this reply only: A short beat.',
      );
      expect(retry.last['content'], isNot(contains('Mira says to you')));
      expect(
        retry.last['content'],
        endsWith('For this reply only: A short beat.'),
      );
    },
  );
  test('a partner turn is stamped when its half hour changes', () {
    int at(int day, int hour, int minute) =>
        DateTime(2026, 12, day, hour, minute).microsecondsSinceEpoch;
    Message user(String id, int created) =>
        Message(id, null, 'user', 'Hello $id', const [], created);
    Message reply(String id, int created) =>
        Message(id, null, 'assistant', '*I nod.*', const [], created);
    final history = [
      user('u1', at(8, 21, 14)),
      reply('a1', at(8, 21, 15)),
      user('u2', at(8, 21, 29)),
      reply('a2', at(8, 21, 29)),
      user('u3', at(8, 21, 31)),
      reply('a3', at(8, 21, 32)),
      user('u4', at(9, 0, 5)),
    ];
    List<String> wire(Figure f, List<Message> recent) => [
      for (final m in conversationMessages(f, [], (
        recent: recent,
        recalled: null,
      )).skip(1))
        m['content']!,
    ];
    final nell = Figure.fromRow({'name': 'Nell', 'realTime': 'on'});
    expect(wire(nell, history), [
      '[Tue 8 Dec 2026, 9:14 PM]\n\nHello u1',
      '*I nod.*',
      'Hello u2',
      '*I nod.*',
      '[Tue 8 Dec 2026, 9:31 PM]\n\nHello u3',
      '*I nod.*',
      '[Wed 9 Dec 2026, 12:05 AM]\n\nHello u4',
    ]);
    // The oldest partner turn still in context carries the time.
    expect(wire(nell, history.sublist(2, 4)).first, startsWith('[Tue 8 Dec'));
    expect(
      turnStamp(DateTime(2027, 1, 3, 12, 0)),
      '[Sun 3 Jan 2027, 12:00 PM]',
    );
    final scene = Figure.fromRow({
      'name': 'Nell',
      'scenarioTitle': 'Station',
      'realTime': 'on',
    });
    expect(wire(scene, history).join(), isNot(contains('2026')));
    // Off unless the owner turns it on for this Figure.
    final off = Figure.fromRow({'name': 'Nell'});
    expect(wire(off, history).join(), isNot(contains('2026')));
  });
  test('a Figure is shown its reply form; a What If keeps its rules', () {
    final figure = figureIdentity(Figure.fromRow({'name': 'Nell'}));
    expect(figure, contains('I put speech in double quotes'));
    expect(figure, contains('I am Nell. You are my partner.'));
    expect(
      figure,
      endsWith(
        'Narration, speech, or even my own thoughts: I will always use second person pronouns for you if I use pronouns for you at all.',
      ),
    );
    expect(figure, isNot(contains('I set my coffee down')));
    final scene = figureIdentity(
      Figure.fromRow({'name': 'Nell', 'scenarioTitle': 'At the station'}),
    );
    expect(
      scene,
      contains('# Reply format\nWrite spoken dialogue as plain text.'),
    );
    expect(scene, isNot(contains('Your replies look like this')));
    // Reflection and wandering thoughts carry neither.
    final director = figureIdentity(
      Figure.fromRow({'name': 'Nell'}),
      actor: false,
    );
    expect(director, isNot(contains('Your replies look like this')));
    expect(director, isNot(contains('Reply format')));
  });
  test(
    'sheet, user facts, three lines of After Dark and live directive stay separate',
    () {
      final f = Figure.fromRow({
        'name': 'Nell',
        'userName': 'Sam',
        'partner': 'Skipper',
        'sex': 'female',
        'userSex': 'female',
        'soul': 'I repair glass.',
        'instincts': 'Practical.',
        'afterDark': 'on',
        'darkActs': 'Preference.',
        'knowledge': 'Sam found it.',
        'narration': 'Short replies.',
        'shareBirthday': 'on',
      });
      final prompt = figureIdentity(f, birthday: DateTime(1990, 4, 5));
      for (final text in [
        '# Author notes',
        '## Story',
        '## Personality',
        'I am Nell. You are Sam.',
        'I call you Skipper.',
        'Your sex is female.',
        'Your birthday is April 5.',
        'Sam found it.',
        'Preference.',
        '# Response directive\nShort replies.',
        '# My turn',
      ]) {
        expect(prompt, contains(text));
      }
      expect(prompt, isNot(contains('1990')));
      expect(
        prompt.split('# After Dark\n').last.split('\n\n').first.split('\n'),
        hasLength(3),
      );
      expect(figureContext(f), isNot(contains(actorTurn)));
      expect(soulSource(f), isNot(contains('Short replies.')));
      expect(figureIdentity(f, actor: false), isNot(contains(actorTurn)));
      expect(openingPrompt, isNot(contains(actorTurn)));
      expect(
        figureIdentity(
          Figure.fromRow({'name': 'Nell', 'scenarioTitle': 'At the station'}),
        ),
        contains('# Prose'),
      );
    },
  );
  test('only plain speech in generated openings needs quotes', () {
    expect(
      formatOpeningDraft('  *I look up.*\nHello.\n\n"Already quoted."'),
      '*I look up.*\n\n"Hello."\n\n"Already quoted."',
    );
  });
  test('a What If with After Dark on keeps its Response directive', () {
    final scene = figureIdentity(
      Figure.fromRow({
        'name': 'Nell',
        'scenarioTitle': 'Station',
        'afterDark': 'on',
        'narration': 'Short replies.',
      }),
    );
    expect(scene, contains('# Response directive\nShort replies.'));
    expect(scene, contains('# After Dark\n'));
  });
  test('a new turn leaves the system message as it was', () {
    const history = [
      Message('u1', null, 'user', 'Morning.'),
      Message('a1', 'u1', 'assistant', '*I nod.*'),
      Message('u2', 'a1', 'user', 'Coffee?'),
      Message('a2', 'u2', 'assistant', '*I pour.*'),
      Message('u3', 'a2', 'user', 'Thanks.'),
    ];
    String? system(int turns) => conversationMessages(
      Figure.fromRow({'name': 'Nell'}),
      const [],
      (recent: history.sublist(0, turns), recalled: null),
    ).first['content'];
    expect(system(5), system(3));
  });
  test('one stable writing example per Figure turn, none in What If', () {
    String system(String id, {bool scene = false}) {
      final figure = Figure.fromRow({
        'name': 'Nell',
        if (scene) 'scenarioTitle': 'Station',
      });
      return conversationMessages(figure, [], (
        recent: [Message(id, null, 'user', 'Morning.')],
        recalled: null,
      )).first['content']!;
    }

    final first = system('a');
    final next = system('b');
    expect(first, system('a'));
    expect(first, endsWith('— Henry Miller'));
    expect(first, isNot(contains('James M. Cain')));
    expect(next, endsWith('— James M. Cain'));
    expect(next, isNot(contains('Henry Miller')));
    expect(system('a', scene: true), isNot(contains('Henry Miller')));
  });
  test('opening is conversation history exactly once', () {
    final f = Figure.fromRow({'name': 'Nell'});
    final messages = conversationMessages(f, [], (
      recent: const [
        Message('a', null, 'assistant', 'My opening'),
        Message('b', 'a', 'user', 'My answer'),
      ],
      recalled: null,
    ));
    expect(messages.map((m) => m['role']), ['system', 'assistant', 'user']);
    expect(messages.first['content'], isNot(contains('My opening')));
    expect(messages[1]['content'], 'My opening');
  });
  test(
    'revision direction is for Soul alone and affects the compile basis',
    () {
      final f = Figure(id: 'a', name: 'Nell', soul: 'Glass artist.');
      final draft = Figure.fromRow({
        ...f.fields,
        'revisionDirection': 'Short, salty sentences.',
      });
      expect(soulBasis(f), isNot(soulBasis(draft)));
      expect(
        soulSource(draft),
        contains('# Revision direction\nShort, salty sentences.'),
      );
      expect(compilerFor(draft), contains('whole first-person sheet'));
      expect(compilerFor(draft), isNot(contains('copy editor')));
      expect(compilerFor(draft, revise: true), contains('manual edits'));
      expect(figureContext(draft), figureContext(f));
      expect(compilerFor(f), soulCompilerPrompt.trim());
    },
  );

  test('narration style compiles separately from voice and live directions', () {
    const prose = 'Follow changes of balance and touch.';
    final row = <String, dynamic>{
      'name': 'Nell',
      'style': 'Dry.',
      'narration': 'Keep this turn brief.',
    };
    final original = Figure.fromRow(row);
    expect(compilerFor(original), soulCompilerPrompt.trim());
    final empty = Figure.fromRow({...row, 'narrationStyle': ''});
    expect(soulBasis(empty), soulBasis(original));
    expect(figureContext(empty), figureContext(original));
    final authored = Figure.fromRow({...row, 'narrationStyle': prose});
    expect(soulBasis(authored), isNot(soulBasis(original)));
    expect(compilerFor(authored), contains('# How I narrate'));
    expect(soulSource(authored), contains('## Narration style\n$prose'));
    expect(soulSource(authored), isNot(contains('Keep this turn brief.')));
    expect(figureContext(authored), contains('# How I narrate\n$prose'));
    final compiled = Figure.fromRow({
      ...authored.fields,
      'compiled': jsonEncode({
        'text':
            '# Who I am\nNell\n# How I see you\nMy friend\n# My voice\nDry.\n# How I narrate\nI follow each shift in weight.',
        'model': 'soul-model',
        'basis': soulBasis(authored),
        'size': 'standard',
        'at': 1,
      }),
    });
    final context = figureContext(compiled);
    expect(context, isNot(contains(prose)));
    expect('# How I narrate'.allMatches(context), hasLength(1));
    expect(context, contains('I follow each shift in weight.'));
    expect(context, contains('# Response directive\nKeep this turn brief.'));
    expect(soulOutdated(compiled), isFalse);
  });

  test('a compiled Figure stands in for the authored identity and voice', () {
    final row = {
      'name': 'Nell',
      'userName': 'Sam',
      'soul': 'You restore greenhouse glass.',
      'appearance': 'Tall.',
      'relationship': 'Married.',
      'style': 'Dry.',
      'knowledge': 'Sam saw the crack.',
      'narration': 'Use short, concrete descriptions.',
      'scene': 'The greenhouse.',
      'about': 'Sam fixes clocks.',
      'compiled': jsonEncode({
        'text': 'You are Nell.\n\n# You, telling it to Sam\nI fix glass.',
        'model': 'soul-model',
        'basis': 'earlier',
        'size': 'standard',
        'at': 1,
      }),
    };
    final prompt = figureIdentity(Figure.fromRow(row));
    expect(
      prompt,
      startsWith(
        'You are Nell.\n\n# You, telling it to Sam\nI fix glass.\n\n# You and I\n',
      ),
    );
    // On the wire Keep's adult statement comes first, whatever the compiled
    // Figure says, and a What If scene keeps its own.
    const turn = [Message('u', null, 'user', 'Morning.')];
    expect(
      conversationMessages(Figure.fromRow(row), [], (
        recent: turn,
        recalled: null,
      )).first['content'],
      startsWith(
        'Sam and Nell are current adults. Their asterisk format roleplay is by adults, for adults.\n\n'
        'You are Nell.\n\n# You, telling it to Sam\n',
      ),
    );
    expect(
      conversationMessages(Figure.fromRow({'name': 'Nell'}), [], (
        recent: turn,
        recalled: null,
      )).first['content'],
      startsWith('Your partner and Nell are current adults.'),
    );
    final scene =
        conversationMessages(
              Figure.fromRow({...row, 'scenarioTitle': 'At the station'}),
              [],
              (recent: turn, recalled: null),
            ).first['content']
            as String;
    expect(scene, startsWith('You are Nell.'));
    expect(
      scene,
      contains('This is private fiction between consenting adults.'),
    );
    expect(
      RegExp(r'^# (.+)$', multiLine: true).allMatches(prompt).map((m) => m[1]),
      [
        'You, telling it to Sam',
        'You and I',
        'What I know',
        'Current scene',
        'Response directive',
        'My turn',
        'Narrative perspective',
      ],
    );
    expect(
      prompt,
      endsWith(
        '''# Narrative perspective

I am Nell. You are Sam.

Even in my private thoughts I address you directly.

In my thoughts, speech and narration:
- I, me, my, mine refer to myself.
- You, your, yours refer to Sam.
- Third person refers to other people.

Narration, speech, or even my own thoughts: I will always use second person pronouns for you if I use pronouns for you at all.''',
      ),
    );
    expect(prompt, contains('Sam saw the crack.'));
    expect(prompt, contains('Use short, concrete descriptions.'));
    expect(prompt, isNot(contains('You restore greenhouse glass.')));
    // The authored fields are still the Director's and a What If scene's.
    for (final other in [
      figureIdentity(Figure.fromRow(row), actor: false),
      figureIdentity(
        Figure.fromRow({...row, 'scenarioTitle': 'At the station'}),
      ),
    ]) {
      expect(other, contains('You restore greenhouse glass.'));
      expect(other, isNot(contains('telling it to')));
    }
    // An edit after the compile is visible as one, and nothing recompiles.
    expect(soulOutdated(Figure.fromRow(row)), isTrue);
    expect(
      soulOutdated(
        Figure.fromRow({
          ...row,
          'compiled': jsonEncode({
            'text': 't',
            'model': 'm',
            'basis': soulBasis(Figure.fromRow(row)),
            'size': 'light',
            'at': 1,
          }),
        }),
      ),
      isFalse,
    );
  });
  test(
    'the Soul model is handed the Figure as written and what its partner likes',
    () {
      final f = Figure.fromRow({
        'name': 'Nell',
        'sex': 'female',
        'userName': 'Sam',
        'partner': 'Sammy',
        'userSex': 'male',
        'soul': '# Work\nYou restore greenhouse glass.',
        'scene': 'The greenhouse.',
        'afterDark': 'on',
        'darkActs': 'Slow dancing.',
      });
      expect(
        soulSource(f, 'light'),
        '# The Figure, as its author wrote it\n\n'
        '## Figure name\nNell\n\n'
        '## Sex\nfemale\n\n'
        '## Story\n### Work\nYou restore greenhouse glass.\n\n'
        '# Who the Figure is with\n- Name: Sam\n- Pet name the Figure uses for them: Sammy\n- Sex: male\n\n'
        '# After Dark\nOn.\n\nWhat the partner wrote that they like with this Figure:\n- Acts: Slow dancing.\n\n'
        '# The Actor\nLight.',
      );
      // The scene changes without a compile. A taste or the switch does not.
      final basis = soulBasis(f);
      Figure with_(Map<String, String> change) => Figure.fromRow({
        ...f.fields,
        'userName': 'Sam',
        'userSex': 'male',
        'afterDark': 'on',
        'darkActs': 'Slow dancing.',
        ...change,
      });
      expect(soulBasis(with_({'scene': 'The kitchen.'})), basis);
      expect(
        soulBasis(with_({'knowledge': 'Sam knows.', 'narration': 'Brief.'})),
        basis,
      );
      expect(soulBasis(with_({'style': 'Formal.'})), isNot(basis));
      expect(soulBasis(with_({'darkActs': 'Waltzing.'})), isNot(basis));
      expect(soulBasis(with_({'afterDark': ''})), isNot(basis));
      expect(
        soulSource(with_({'afterDark': ''})),
        contains('# After Dark\nOff.'),
      );
      expect(soulCompilerPrompt, contains('# How I see you'));
    },
  );
  test('the context for a turn is one section and the partner’s words another', () {
    final f = Figure.fromRow({
      'name': 'Nell',
      'userName': 'Mira',
      'lore': 'pump | The pump trips when dry.\nfender | Fenders hang aft.',
    });
    const turn = Message('u', null, 'user', 'The pump clicks by the fender.');
    final wire = conversationMessages(
      f,
      const [
        Memory('a', 'Promise', 'Service the pump.\nBefore launch.', true),
        Memory('b', 'Established fact', 'The pump is new.', true),
      ],
      (
        recent: const [turn],
        recalled: 'We hauled her out.\n\nTwo planks were soft.',
      ),
      weather: 'Light rain.',
    );
    expect(
      wire.last['content'],
      '# What I have in mind\n\n'
      '## Local weather\nLight rain.\n\n'
      '## Earlier together\nWe hauled her out.\n\nTwo planks were soft.\n\n'
      '## What stays with me\n'
      '- Promise: Service the pump.\n  Before launch.\n'
      '- Established fact: The pump is new.\n\n'
      '## What I know of the world\n- The pump trips when dry.\n- Fenders hang aft.\n\n'
      '# Mira says to me\n\n'
      'The pump clicks by the fender.',
    );
    // A turn with nothing supplied stays the partner's words alone, and so
    // does the same turn once it is history.
    expect(
      conversationMessages(Figure.fromRow({'name': 'Nell'}), const [], (
        recent: const [turn],
        recalled: null,
      )).last['content'],
      'The pump clicks by the fender.',
    );
    // An aside with no words of the partner's still ends the context.
    final aside = conversationMessages(f, const [], (
      recent: const [Message('u', null, 'user', '((Check the pump.))')],
      recalled: 'We hauled her out.',
    ));
    expect(
      aside.last['content'],
      endsWith(
        '# Narrator\n\n[The narrator directs this moment.]\n\nFor this reply only: Check the pump.',
      ),
    );
  });
  test('two turns in a row from one role are sent as one', () {
    const messages = [
      {'role': 'system', 'content': 'You are Nell.'},
      {'role': 'user', 'content': '# Exchanges\nMira: Hello.'},
      {'role': 'user', 'content': '# Task\nReflect.'},
    ];
    final chat = ProviderProtocol.chat.envelope(
      'm',
      const {},
      messages,
      null,
      ephemeral: false,
    );
    expect(chat['messages'], [
      messages.first,
      {
        'role': 'user',
        'content': '# Exchanges\nMira: Hello.\n\n# Task\nReflect.',
      },
    ]);
    // The caller's list is not changed by the merge.
    expect(messages[1]['content'], '# Exchanges\nMira: Hello.');
    // The cache mark stays on the quoted exchanges, ahead of the task.
    final cached = ProviderProtocol.anthropic.envelope(
      'm',
      const {},
      messages,
      null,
      ephemeral: true,
      sourceBoundary: 1,
    );
    expect(cached['messages'], [
      {
        'role': 'user',
        'content': [
          {
            'type': 'text',
            'text': '# Exchanges\nMira: Hello.',
            'cache_control': {'type': 'ephemeral'},
          },
          {'type': 'text', 'text': '# Task\nReflect.'},
        ],
      },
    ]);
    final gemini = ProviderProtocol.gemini.envelope(
      'm',
      const {},
      messages,
      null,
      ephemeral: false,
    );
    expect(gemini['contents'], [
      {
        'role': 'user',
        'parts': [
          {'text': '# Exchanges\nMira: Hello.'},
          {'text': '# Task\nReflect.'},
        ],
      },
    ]);
    // Alternating turns pass through as they were.
    const alternating = [
      {'role': 'user', 'content': 'a'},
      {'role': 'assistant', 'content': 'b'},
      {'role': 'user', 'content': 'c'},
    ];
    expect(
      ProviderProtocol.chat.envelope(
        'm',
        const {},
        alternating,
        null,
        ephemeral: false,
      )['messages'],
      alternating,
    );
  });
  group('utf8Length matches utf8.encode', () {
    test('ASCII, BMP, supplementary and mixed text', () {
      const samples = [
        '',
        'hello',
        'café lumière',
        '日本語のテキスト',
        '😀🎉👨‍👩‍👧‍👦 emoji',
        'a\u0301 combining accent',
        'mixed ascii ünicode 中文 😀 text',
        '\u007f\u0080\u07ff\u0800\uffff',
      ];
      for (final s in samples) {
        expect(utf8Length(s), utf8.encode(s).length, reason: s);
      }
    });
    test('unpaired surrogates count as replacement characters', () {
      for (final s in ['\ud800', '\udfff', 'a\ud800b', '\ud800\ud800']) {
        expect(utf8Length(s), utf8.encode(s).length, reason: s);
      }
    });
    test('random strings agree with the encoder', () {
      final random = Random(42);
      for (var i = 0; i < 500; i++) {
        final s = String.fromCharCodes(
          List.generate(random.nextInt(200), (_) => random.nextInt(0x10000)),
        );
        expect(utf8Length(s), utf8.encode(s).length);
      }
    });
  });

  group('estimateTokens contract', () {
    test('byte-based estimate is unchanged', () {
      final messages = [
        {'content': 'You are Iris.'},
        {'content': 'café 日本語 😀'},
        {'content': ''},
      ];
      final expected = messages.fold(
        3,
        (n, m) => n + 5 + (utf8.encode(m['content']!).length / 3).ceil(),
      );
      expect(estimateTokens(messages), expected);
    });
  });

  group('lore matching', () {
    test('keywords are accent-insensitive and cached parses match fresh', () {
      const lore =
          'greenhouse, glasshouse | The north door sticks in winter.\n'
          'cafe | The espresso machine is broken.\n'
          r'regex:\bfrost\b | Frost is expected tonight.';
      final first = matchingLore(
        lore,
        'The GLASSHOUSE smells of Café',
      ).toList();
      final second = matchingLore(
        lore,
        'The GLASSHOUSE smells of Café',
      ).toList();
      expect(first, [
        'The north door sticks in winter.',
        'The espresso machine is broken.',
      ]);
      expect(second, first);
      expect(matchingLore(lore, 'frost on the pane').toList(), [
        'Frost is expected tonight.',
      ]);
      expect(matchingLore(lore, 'nothing relevant').toList(), isEmpty);
    });
    test('invalid lore still throws on every call', () {
      const bad = 'regex: | missing pattern';
      expect(() => matchingLore(bad, 'x').toList(), throwsFormatException);
      expect(() => matchingLore(bad, 'x').toList(), throwsFormatException);
    });
    test('regex alternation keeps the final spaced separator', () {
      const lore = r'regex:cat|dog | A pet is nearby.';
      expect(matchingLore(lore, 'a dog barks').toList(), ['A pet is nearby.']);
    });
  });

  group('memory selection', () {
    List<Message> history(String text) => [Message('m1', null, 'user', text)];
    test('trigger regex decides retrieval; pinned always survives', () {
      final memories = [
        const Memory(
          'a',
          'Observed event',
          'unrelated words here',
          false,
          trigger: r'\bumbrella\b',
        ),
        const Memory('b', 'Established fact', 'pinned fact', true),
        const Memory('c', 'Observed event', 'the umbrella stayed dry', false),
      ];
      final hit = selectMemories(memories, history('bring the umbrella'));
      expect(hit.map((m) => m.id), containsAll(['a', 'b']));
      final miss = selectMemories(memories, history('completely other topic'));
      expect(miss.map((m) => m.id), ['b']);
    });
    test('word overlap ranks unpinned memories', () {
      final memories = [
        const Memory('a', 'Observed event', 'greenhouse glass pane', false),
        const Memory('b', 'Observed event', 'totally different subject', false),
      ];
      final ranked = selectMemories(memories, history('the greenhouse pane'));
      expect(ranked.map((m) => m.id), ['a']);
    });
    test(
      'a topic change drops the previous interpretation; an elliptical follow-up keeps it',
      () {
        const key = Memory(
          'key',
          'Figure interpretation',
          'All we know is where the brass key was.',
          false,
        );
        final previous = history('Neither of us saw who moved the brass key.');
        List<Memory> recall(String text) => selectMemories(
          [key],
          [...previous, Message('m2', 'm1', 'user', text)],
        );
        expect(
          recall('Rae canceled dinner. What hurt was finding out from Jonas.'),
          isEmpty,
        );
        expect(recall('Tell me more about that.'), [key]);
      },
    );
  });
}
