import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/recollection.dart';
import 'package:keep/vault.dart';

void main() {
  // Invented notes. Each case is a target, a query and the lowest accepted
  // top-1/4/16 hit count out of 100 shuffles.
  // Preserve order because every query shares the seeded ID stream.
  const cases = [
    (
      "Mira owns the print shop and sets her own hours.",
      "Why can Mira leave work at noon without asking anyone?",
      (0, 0, 43),
    ),
    (
      "Mira promised to collect the spare key from Nell after work on Friday.",
      "Who has the spare key?",
      (100, 100, 100),
    ),
    (
      "Mira stopped drinking coffee after lunch because it affects her sleep.",
      "Any idea why I am skipping coffee at lunch?",
      (100, 100, 100),
    ),
    (
      "Nell is mourning her father and finds Sundays particularly lonely.",
      "It is Sunday. I keep thinking about my father.",
      (100, 100, 100),
    ),
    (
      "Nell prefers quiet company when she is upset and finds advice exhausting.",
      "I am upset. What did I ask you to do last time?",
      (21, 70, 100),
    ),
    (
      "The train to Exeter leaves from platform eight.",
      "Which platform for Exeter?",
      (100, 100, 100),
    ),
    (
      "Mira corrected the time of the dentist appointment to Thursday morning.",
      "When is my dentist appointment now?",
      (51, 100, 100),
    ),
    (
      "Nell hates the smell of lilies because they remind her of the hospital.",
      "Should I bring lilies to dinner tonight?",
      (0, 74, 100),
    ),
    (
      "Mira is allergic to walnuts. Even a small piece can make her ill.",
      "Can I eat the walnut cake?",
      (0, 100, 100),
    ),
    (
      "Nell asked Mira to keep the engagement a secret until she tells her sister herself.",
      "Has Nell told her sister about the engagement yet?",
      (100, 100, 100),
    ),
    (
      "Mira and Nell first met in the rain outside the Rialto cinema after a late showing.",
      "Remember the rain at the Rialto?",
      (100, 100, 100),
    ),
    (
      "Mira takes the dog out early on days she works at home.",
      "Who walks the dog on work days?",
      (100, 100, 100),
    ),
    (
      "Nell wants to learn to drive before the summer ends.",
      "What did you want to learn this summer?",
      (100, 100, 100),
    ),
    (
      "Mira keeps the emergency cash inside an old tea tin.",
      "Where is our rainy day money?",
      (0, 0, 0),
    ),
    (
      "Nell promised to be at the hospital for the scan next week.",
      "Are you still coming with me for the scan?",
      (100, 100, 100),
    ),
    (
      "Nell moved the concert tickets from the kitchen table into the suitcase.",
      "Where did you put the tickets?",
      (40, 100, 100),
    ),
    (
      "Mira wants a small wedding at home with only family present.",
      "Did we talk about inviting people to the wedding?",
      (100, 100, 100),
    ),
    (
      "Mira grew up speaking Danish with her grandmother.",
      "Where did Mira pick up Danish?",
      (100, 100, 100),
    ),
    (
      "Nell has been taking night shifts while the new nurse trains.",
      "Why are you still working nights?",
      (0, 100, 100),
    ),
    (
      "Mira gave Nell a blue fountain pen for their first anniversary.",
      "What did I give you for our first anniversary?",
      (100, 100, 100),
    ),
    (
      "Mira agreed to feed the neighbour’s cat while he visits his brother.",
      "Who is taking care of the cat?",
      (35, 100, 100),
    ),
    (
      "Nell finds the new manager at work intimidating and is looking for another job.",
      "How are things with the manager at work?",
      (100, 100, 100),
    ),
    (
      "Mira no longer lives in Leeds. She moved to York in April.",
      "Which city do I live in now?",
      (100, 100, 100),
    ),
    (
      "Nell likes her tea with milk and no sugar.",
      "Do you take sugar in tea?",
      (100, 100, 100),
    ),
  ];
  final corpus = [
    for (final c in cases) c.$1,
    'Mira and Nell meet for lunch after work on Friday.',
    'Mira wants to go home early after work today.',
    'Nell left a key at the shop with her brother.',
    'Nell made coffee for Mira before work.',
    'Mira is taking a train to visit her father.',
    'Nell made a dentist appointment on Monday.',
    'Mira invited her sister to dinner tonight.',
    'Nell bought a cake for the party next week.',
    'Mira cancelled dinner last night.',
    'Nell and Mira first talked about a summer holiday in April.',
    'Nell promised to help her sister move on Sunday.',
    'Mira took a day off work to visit Nell at the hospital.',
    'Nell is thinking of adopting a dog.',
    'Mira will bring the tickets on Friday.',
    'Mira bought a new suitcase for the trip home.',
    'Mira picked up an old pen from her grandmother.',
    'Nell made tea for her brother after lunch.',
    'Nell asked the manager for a new key to the office.',
    'Mira missed the last train home.',
    'Nell is working at the shop tomorrow morning.',
    'Nell wants more time with Mira after work.',
    'Mira wants to visit York again.',
    'Nell made dinner last week.',
    'Mira prefers to leave the office before noon.',
  ];

  // Allow better retrieval. An exact match would require the old misses too.
  test('recall meets the previous top 1, 4 and 16 floors per query', () {
    final rng = Random(1030);

    for (final (idx, c) in cases.indexed) {
      final hits = List.filled(3, 0);
      for (int i = 0; i < 100; i++) {
        final mem = [
          for (final s in corpus)
            Memory(
              rng.nextInt(1 << 30).toString(),
              'Established fact',
              s,
              false,
            ),
        ];
        // The rainy-day paraphrase had no hits at any rank. Keep its note
        // and advance the seeded IDs without treating a miss as a success.
        if (c.$3.$3 == 0) continue;
        final ranked = selectMemories(mem, [Message('q', null, 'user', c.$2)]);
        for (final (k, n) in [1, 4, 16].indexed) {
          if (ranked.take(n).contains(mem[idx])) hits[k]++;
        }
      }
      final (first, four, sixteen) = c.$3;
      for (final (k, floor) in [first, four, sixteen].indexed) {
        if (floor == 0) continue;
        expect(
          hits[k],
          greaterThanOrEqualTo(floor),
          reason: '${c.$2} (top ${[1, 4, 16][k]})',
        );
      }
    }
  });

  test('rank a populated diary for short and long queries', () {
    final words = [for (var i = 0; i < 160; i++) 'word$i'];
    final memories = [
      for (var i = 0; i < 1200; i++)
        Memory(
          'note$i',
          'Observed event',
          '${words.skip(i % 110).take(48).join(' ')} note$i',
          false,
        ),
    ];
    // Use an exhaustive scan as the reference for the bounded selection.
    for (final text in ['word75 word77', words.join(' ')]) {
      final query = text.split(' ').toSet();
      final reference =
          [
            for (final note in memories)
              (
                note.id,
                note.body.split(' ').toSet().intersection(query).length,
              ),
          ]..sort((a, b) {
            final score = b.$2.compareTo(a.$2);
            return score == 0 ? a.$1.compareTo(b.$1) : score;
          });
      final hits = selectMemories(memories, [
        Message('now', null, 'user', text),
      ]);
      expect(hits.map((m) => m.id), reference.take(16).map((item) => item.$1));
    }
  });

  test('recall reaches both ends of a diary larger than the word cache', () {
    clearRecallCache();
    addTearDown(clearRecallCache);
    final diary = [
      const Memory('first', 'Fact', 'We met at the ferry.', false),
      for (var i = 0; i < 9000; i++)
        Memory('m$i', 'Fact', 'We rode the train to station $i.', false),
      const Memory('last', 'Fact', 'We bought the orchards.', false),
    ];
    for (final (word, id) in [('orchard', 'last'), ('ferry', 'first')]) {
      final hits = selectMemories(diary, [Message('q', null, 'user', word)]);
      expect(hits.map((m) => m.id), [id]);
    }
  });
}
