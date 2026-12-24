import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/conversation.dart' show Inference, streamingText;
import 'package:keep/figure_reply.dart';
import 'package:keep/reply_rules.dart' show ReplyFilter, ReplyRules;

// A streaming preview reads only the new text and a short unsettled tail on
// each publish (lib/conversation.dart, _StreamPreview; lib/figure_reply.dart,
// ReplyReader). These tests hold it to the whole-text reading at every
// packet boundary and hold the work per publish to the size of the packet.

const _frame = Duration(milliseconds: 16);

Inference _record(String operation, [ReplyFilter? filter]) =>
    Inference(operation, 'f', 'p', 'endpoint', '', [], null, filter);

// Packet boundaries: every code unit, which splits each surrogate pair, and
// two seeded random cuts of one to six code units.
List<List<int>> _cuts(String text) => [
  [for (var i = 1; i <= text.length; i++) i],
  for (final seed in [1, 2])
    () {
      final random = Random(seed);
      final cuts = <int>[];
      for (var at = 0; at < text.length;) {
        at = min(text.length, at + 1 + random.nextInt(6));
        cuts.add(at);
      }
      return cuts;
    }(),
];

// Fictional replies with every hazard the preview holds back: a leading
// reasoning block, private appendices and labels, tags split across packets,
// headings across blank lines, em dashes next to backticks and emphasis,
// reply-rule phrases, speech and emoji.
const _replies = [
  '<think>\nPRIVATE plan: answer about the lamp.\n</think>\n'
      '*I set the lantern down — carefully.*\n\n'
      '"Here\'s the thing. The tide turns at six," I say. "Sit."\n\n'
      'That is **not** it — or is it?\n\n'
      '## Thought\nPRIVATE note.',
  'Hello there.\nkeep: PRIVATE label',
  'A `code — literal` and a dash — here —\n\n##\n\nthought\nPRIVATE',
  'I look at the <b>sign</b> and the <thinking> PRIVATE',
  '   Leading spaces, then <|im_start|>PRIVATE',
  '"Let me be perfectly clear. You stay," I say. Rain 🌧️ falls — softly 😊.',
  '*I lean on the rail\n\nLet go of it.\nLet go: PRIVATE',
];

void main() {
  testWidgets('the preview matches the whole-text reading at every packet', (
    tester,
  ) async {
    for (final reply in _replies) {
      for (final cuts in _cuts(reply)) {
        final plain = _record('Recollection');
        final formatted = _record('Conversation');
        final filtered = _record(
          'Conversation',
          ReplyFilter(ReplyRules(''), null),
        );
        // The earlier pipeline: the stateless reading of the whole text so
        // far, then ReplyFilter.consume with all of it.
        final reference = ReplyFilter(ReplyRules(''), null);
        var at = 0, ms = 0;
        for (final cut in cuts) {
          final packet = reply.substring(at, cut);
          final prefix = reply.substring(0, cut);
          at = cut;
          ms += 16;
          final whole = _record('Conversation');
          for (final record in [plain, formatted, filtered]) {
            record.appendToken(packet, ms);
          }
          whole.appendToken(prefix, ms);
          await tester.pump(_frame);
          final reason = '${reply.substring(0, 12)}… at $cut';
          var hold = streamingText(prefix);
          if (hold.isNotEmpty &&
              (hold.codeUnitAt(hold.length - 1) & 0xfc00) == 0xd800) {
            // A trailing high surrogate waits for its pair.
            hold = hold.substring(0, hold.length - 1).trimRight();
          }
          expect(plain.preview ?? '', hold, reason: reason);
          expect(formatted.preview, whole.preview, reason: reason);
          expect(
            filtered.preview ?? '',
            reference.consume(whole.preview ?? ''),
            reason: reason,
          );
          whole.dispose();
        }
        for (final record in [plain, formatted, filtered]) {
          record.dispose();
        }
      }
    }
  });

  test('the reader matches readReply at every packet', () {
    const replies = [
      '*I set the lantern on the crate.*\n\n'
          '"You came back early," I say. "Sit down."\n\n'
          '*I lean on the rail and watch the boats come in\n\n'
          '“Here’s the thing.” *I tap the timetable.* “So we go now — or not.”\n\n'
          '*"Bread," I say. "Warm bread."* I laugh and hand you the cup. 😊\n\n'
          'That is **not** what I promised, but it is **close**.\n\n'
          'I look up. "Come here." *I wait.* "Now."',
      // A bare closing mark pairs with a mark two paragraphs up.
      '*I lean on the rail\n\nThe boats come in.\n\nI wait.* "Now." *I go.*',
      // Bold left open across paragraphs.
      'It is **not\n\nwhat I said.\n\nNow.** *I nod.*',
      // A quotation that runs over several wrapped paragraphs.
      '*"The dough rests here," I whisper. "Lid on.*\n\n'
          '*The apples come in from the yard.*\n\n'
          '*Heat the oven."*\n\n*I wipe my hands.*',
    ];
    for (final reply in replies) {
      for (final cuts in _cuts(reply)) {
        final reader = ReplyReader();
        for (final cut in cuts) {
          final prefix = reply.substring(0, cut);
          reader.read(prefix.substring);
          expect(
            [...reader.frozen, ...reader.live],
            readReply(prefix, partial: true),
            reason: '${reply.substring(0, 12)}… at $cut',
          );
          var end = 0;
          for (final (i, paragraph) in reader.frozen.indexed) {
            end += paragraph.fold(0, (n, run) => n + run.text.length);
            expect(reader.frozenEnds[i], end);
          }
        }
      }
    }
  });

  // An early dropped closing mark, as in `*I lean on the rail`, stays open to
  // the end of the reply and must not make every publish read all of it.
  String longReply(int length) {
    const parts = [
      '*I set the kettle on the stove.*',
      '"You came back early," I say. "Sit down."',
      '“The ferry leaves at six.” *I tap the timetable.* “Coming?”',
      'That is **not** what I promised, but the harbour is quiet tonight.',
      'Rain moves in from the headland — the gulls have gone to roost.',
    ];
    final out = StringBuffer('*I lean on the rail and watch the boats\n\n');
    for (var i = 0; out.length < length; i++) {
      out
        ..write(parts[i % parts.length])
        ..write('\n\n');
    }
    return out.toString().substring(0, length);
  }

  testWidgets('each publish reads about the new text, not the whole reply', (
    tester,
  ) async {
    const chunk = 20;
    final reply = longReply(16000);
    final record = _record('Conversation');
    for (var at = 0; at < reply.length; at += chunk) {
      record.appendToken(
        reply.substring(at, min(reply.length, at + chunk)),
        at,
      );
      await tester.pump(_frame);
      expect(
        record.previewScanned,
        lessThanOrEqualTo(4 * chunk + 64),
        reason: 'at $at of ${reply.length}',
      );
    }
    record.dispose();
  });

  test('the reader reads only the last line again', () {
    final reply = longReply(16000);
    final reader = ReplyReader();
    for (var cut = 20; cut <= reply.length; cut += 20) {
      final prefix = reply.substring(0, cut);
      reader.read(prefix.substring);
      expect(reader.restarted, isFalse, reason: 'at $cut');
      expect(
        prefix.substring(reader.checkpoint).contains('\n'),
        isFalse,
        reason: 'at $cut',
      );
    }
  });
}
