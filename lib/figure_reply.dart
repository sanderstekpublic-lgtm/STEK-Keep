import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'conversation.dart';
import 'reply_format.dart';
import 'reply_swarm.dart';

export 'reply_format.dart'
    show readReply, ReplyReader, ReplyRun, spokenReply, tidyReply;

const _narration = TextStyle(
  fontStyle: FontStyle.italic,
  color: Color(0xffd1c6b8),
);
const _bold = TextStyle(fontWeight: FontWeight.bold);
const _boldNarration = TextStyle(
  fontStyle: FontStyle.italic,
  fontWeight: FontWeight.bold,
  color: Color(0xffd1c6b8),
);

class FigureReply extends StatefulWidget {
  final String? saved;
  final Inference? stream;

  /// Wraps finished text in whatever lets the reader select it.
  final Widget Function(Widget text)? selection;
  const FigureReply({this.saved, this.stream, this.selection, super.key});
  @override
  State<FigureReply> createState() => _FigureReplyState();
}

// Reading presentation is not the canonical prose transformation. The stream
// and saved message share this widget so a reply does not suddenly change
// typography when committed. Do not persist the rendered markup, omit its
// provisional-state handling, or use animation callbacks to write messages;
// those are independent from transport completion and vault persistence.
class _FigureReplyState extends State<FigureReply> {
  late final animated = widget.saved == null;
  // previous holds the finished or saved text. While streaming, it stays null.
  // Track the stream, preview version and length without copying the preview.
  String? previous;
  Inference? stream;
  int version = 0, previewLength = 0;
  bool wasPartial = true;
  // Typing follows the stream's own rate. Text that has arrived but is not yet
  // shown is typed at the speed the provider has lately been sending it, so
  // the last character lands about when the next text does. A fast stream
  // shows nearly at once, a slow one types letter by letter instead of
  // popping whole words, and a bursty one spreads each burst across the
  // pause that follows. Nothing waits for a buffer to fill: the first
  // readable text starts on the frame after it arrives, and no text is held
  // back longer than a second.
  final sinceArrival = Stopwatch();
  // Characters received and milliseconds elapsed over roughly the last two
  // seconds of arrivals. Both fade at the same pace, so their ratio is the
  // recent rate, pauses included.
  double arrivedCharacters = 0, arrivedMs = 0;
  Duration span = Duration.zero;
  var reader = ReplyReader();
  // The shown text of reader.live as last indexed, and the last grapheme
  // indexed, which a later packet can still extend.
  String liveShown = '', lastGlyph = '';
  int lastEnd = -1, lastIndex = 0;
  bool empty = true;
  Widget revealed = const ReplySwarm();
  var offsets = <int>[0];
  // Rows of frozen paragraphs that are fully revealed never change, so each
  // is built once and kept: an identical widget is not rebuilt, and its
  // paragraph is not laid out or painted again. Every [_block] of them share
  // a RepaintBoundary, so a long reply repaints only its last few rows.
  static const _block = 16;
  final rows = <Widget>[], blocks = <Widget>[];
  // Wrapping the rows in a SelectionArea once a saved reply is fully shown
  // moves them under it instead of building and laying them all out again.
  final rowsKey = GlobalKey();

  // The first arrival, or a reply delivered whole, has no rate yet. Type it at
  // four milliseconds a character.
  void pace(int shown, int before) {
    final total = offsets.length - 1;
    if (sinceArrival.isRunning) {
      final gap = sinceArrival.elapsedMilliseconds;
      final kept = exp(-gap / 2000);
      arrivedCharacters = arrivedCharacters * kept + max(0, total - before);
      arrivedMs = arrivedMs * kept + gap;
    }
    sinceArrival
      ..reset()
      ..start();
    final each = arrivedCharacters > 0 ? arrivedMs / arrivedCharacters : 4.0;
    span = Duration(
      milliseconds: ((total - shown) * each).round().clamp(0, 1000),
    );
  }

  // A later packet can start with a combining mark or finish an emoji, so
  // both callers drop the last grapheme and index it again with the new text.
  void index(String text) {
    for (final glyph in text.characters) {
      offsets.add(offsets.last + glyph.length);
      lastGlyph = glyph;
    }
  }

  // A finished or saved reply: one full reading, which is the authority on
  // how the reply reads, whatever the stream showed.
  void readWhole(String source) {
    final indexed = animated ? shownText(reader.frozen) + liveShown : '';
    reader = ReplyReader()..readAll(source);
    rows.clear();
    blocks.clear();
    empty = source.isEmpty;
    liveShown = '';
    if (!animated) return;
    final shown = shownText(reader.frozen);
    if (shown == indexed) return;
    if (offsets.length > 1 && shown.startsWith(indexed)) {
      offsets.removeLast();
    } else {
      offsets = [0];
    }
    index(shown.substring(offsets.last));
  }

  // A streaming preview: only the text after the reader's checkpoint is read
  // again, and only the shown text after the frozen rows is compared.
  void readPreview(Inference? stream) {
    previewLength = stream?.previewLength ?? 0;
    empty = previewLength == 0;
    final frozen = reader.frozen.length;
    var restart =
        !identical(stream, this.stream) ||
        !wasPartial ||
        previewLength < reader.checkpoint;
    if (restart) reader = ReplyReader();
    reader.read(stream?.previewFrom ?? (_) => '');
    restart |= reader.restarted;
    if (restart) {
      rows.clear();
      blocks.clear();
    }
    if (!animated) return;
    final live = shownText(reader.live);
    final fresh = shownText(reader.frozen.skip(frozen)) + live;
    final indexed = liveShown;
    liveShown = live;
    if (!restart && fresh == indexed) return;
    if (!restart && offsets.length > 1 && fresh.startsWith(indexed)) {
      offsets.removeLast();
      index(lastGlyph + fresh.substring(indexed.length));
    } else {
      offsets = [0];
      index(shownText(reader.frozen) + live);
    }
  }

  Widget row(List<ReplyRun> paragraph, int index, [int? remaining]) {
    final spans = <InlineSpan>[];
    for (final span in paragraph) {
      final count = remaining?.clamp(0, span.text.length) ?? span.text.length;
      if (count <= 0) break;
      spans.add(
        TextSpan(
          text: count == span.text.length
              ? span.text
              : span.text.substring(0, count),
          style: switch (span) {
            (beat: true, bold: true, text: _) => _boldNarration,
            (beat: true, bold: false, text: _) => _narration,
            (beat: false, bold: true, text: _) => _bold,
            _ => null,
          },
        ),
      );
      if (remaining != null) remaining -= count;
    }
    final rail = paragraph.every((s) => s.beat || s.text.trim().isEmpty);
    return Container(
      margin: EdgeInsets.only(top: index == 0 ? 0 : Space.l),
      padding: rail ? const EdgeInsets.only(left: Space.m) : null,
      decoration: rail
          ? const BoxDecoration(
              border: Border(
                left: BorderSide(color: Color(0xff887b66), width: 2),
              ),
            )
          : null,
      child: Text.rich(
        TextSpan(children: spans),
        style: reading,
        textWidthBasis: TextWidthBasis.longestLine,
      ),
    );
  }

  Widget render(int remaining) {
    if (remaining == 0) return const ReplySwarm();
    final frozen = reader.frozen, ends = reader.frozenEnds;
    while (rows.length < frozen.length && ends[rows.length] <= remaining) {
      rows.add(row(frozen[rows.length], rows.length));
    }
    while (rows.length >= (blocks.length + 1) * _block) {
      final first = blocks.length * _block;
      blocks.add(
        RepaintBoundary(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: rows.sublist(first, first + _block),
          ),
        ),
      );
    }
    final children = [...blocks, ...rows.skip(blocks.length * _block)];
    var index = rows.length;
    remaining -= index == 0 ? 0 : ends[index - 1];
    for (final p in frozen.skip(index).followedBy(reader.live)) {
      if (remaining <= 0) break;
      children.add(row(p, index++, remaining));
      remaining -= shownLength(p);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  // A saved reply with all of its text showing. Focus stays in the composer
  // after Send, so a screen reader reads a reply that came in here only when
  // it is a live region. One opened from the vault is not news.
  Widget finished(Widget text) {
    final rows = animated ? Semantics(liveRegion: true, child: text) : text;
    return widget.selection?.call(rows) ?? rows;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([widget.stream]),
    builder: (context, _) => reveal(context),
  );

  Widget reveal(BuildContext context) {
    final stream = widget.stream;
    final partial = widget.saved == null && stream?.visible == null;
    // Token arrivals can revise the provisional ending. Reparse on text or
    // finality changes, then reveal cached runs at grapheme boundaries.
    // Intermediate animation ticks should never rewrite the stored reply.
    final source = partial ? null : widget.saved ?? stream?.visible ?? '';
    if (partial
        ? !wasPartial ||
              !identical(stream, this.stream) ||
              (stream?.previewVersion ?? 0) != version
        : wasPartial || source != previous) {
      final shown = lastEnd < 0 ? 0 : lastIndex;
      final before = offsets.length - 1;
      // Only the typing pace reads this. A finished reply as long as the last
      // preview is taken to be that preview, without copying it out.
      final arrived = source == null
          ? (stream?.previewLength ?? 0) > 0
          : source.isNotEmpty &&
                (wasPartial
                    ? source.length != previewLength
                    : source != previous);
      if (source == null) {
        readPreview(stream);
      } else {
        readWhole(source);
      }
      previous = source;
      this.stream = stream;
      version = stream?.previewVersion ?? 0;
      wasPartial = partial;
      if (animated && arrived) pace(shown, before);
      lastEnd = -1;
    }
    if (!animated || MediaQuery.disableAnimationsOf(context)) {
      if (empty) return const ReplySwarm();
      final total = (reader.frozenEnds.lastOrNull ?? 0) + liveShown.length;
      if (lastEnd != total) {
        lastEnd = total;
        lastIndex = 0;
        // Never 0, which would show the placeholder for a reply of spaces.
        revealed = render(max(total, 1));
      }
      return widget.saved != null
          ? finished(revealed)
          : widget.selection?.call(revealed) ?? revealed;
    }
    return RepaintBoundary(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: (offsets.length - 1).toDouble()),
        duration: span,
        builder: (_, value, _) {
          // Any progress shows the next character, so the first one appears
          // on the first animated frame.
          final index = value.ceil().clamp(0, offsets.length - 1);
          final end = offsets[index];
          if (end != lastEnd) {
            lastEnd = end;
            lastIndex = index;
            revealed = render(end);
          }
          final rows = KeyedSubtree(key: rowsKey, child: revealed);
          return widget.saved != null && end == offsets.last
              ? finished(rows)
              : rows;
        },
      ),
    );
  }
}
