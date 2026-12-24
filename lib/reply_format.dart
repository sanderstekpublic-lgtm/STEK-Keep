import 'dart:math';

final _stars = RegExp(r'(?<!\\)\*+');
final _lower = RegExp(r'\p{Ll}', unicode: true);
final _quote = RegExp('["“”]'), _space = RegExp(r'\s+');
final _sentenceEnd = RegExp(r'[.!?…]\s*$');
final _letter = RegExp(r'[\p{L}\p{N}]', unicode: true);
final _afterLetter = RegExp(r'(?<=[\p{L}\p{N}])', unicode: true);
final _speechOpens = RegExp(r'(?<![\\\p{L}\p{N}])["“](?=\S)', unicode: true);
// Speech can end right before narration: `"Sure."*I nod.*`.
final _speechCloses = RegExp(r'(?<=\S)["”](?=[\s*,.!?;:]|$)');
// The end of a spoken phrase, which an inch mark never follows.
final _spokenEnd = RegExp(r'(?<=[.!?…,—–-])["”]');

/// One stretch of a reply paragraph. A beat is narration.
typedef ReplyRun = ({String text, bool beat, bool bold});

class _Mark {
  _Mark(
    this.start,
    this.end,
    this.line,
    this.lineEnd, {
    required this.opens,
    required this.closes,
    required this.joined,
  });
  // The run of asterisks, and where its line starts.
  final int start, end, line, lineEnd;
  // Text follows directly and no word runs into the mark: `*I nod`.
  final bool opens;
  // Text comes directly before: `nod.*`.
  final bool closes;
  // A word follows directly: `*nods*Sure`.
  final bool joined;
  bool used = false;
  int get length => end - start;
}

/// Reads the paragraphs of a reply as the room shows them. One asterisk on
/// each side marks narration, two mark bold and three mark both.
///
/// Models drop marks and misplace spaces. A pair is the nearest opening and
/// closing mark of the same length, so emphasis can sit inside narration. A
/// mark left without its partner still reads the way its line was meant:
/// - `*I nod.` is narration to the end of the line.
/// - `I nod.*` is narration from the start of the line.
/// - `*I nod. *` and `* I nod.*` pair with the mark that has the stray space.
/// - `*nods*Sure` closes, because its opening mark is on the same line.
/// A mark that touches no text on the side it would need, or sits inside a
/// word with nothing to close, stays in the prose: `2 * 3`, `f*ck`, `* * *`.
///
/// A few words stressed inside narration are bold, however they are marked:
/// - `*I am **not** going.*` as it should be, and `*I am *not* going.*`.
/// - `*I am **not* going.*` and `*I am *not** going.*`, one star short.
/// - `*I am **not***` and `***Not** today.*`, where two marks touch.
/// A star dropped into a word, as in `*The lan*tern is out.*`, is removed and
/// the narration runs on.
///
/// Quotation marks are removed and what they hold is speech, inside narration
/// marks as well as outside them. So is a mark whose partner is missing, when
/// it stands where speech starts or ends.
///
/// While a reply is [partial] its last characters have nothing after them
/// yet. A run of asterisks or an opening quotation mark there is held back
/// until the next text shows what it is.
List<List<ReplyRun>> readReply(String source, {bool partial = false}) =>
    _read(source, partial, _fresh)!.paragraphs;

// A quotation mark that could open speech, at the end of a partial reply.
final _heldQuote = RegExp(r'(?<![\\\p{L}\p{N}])["“]$', unicode: true);

// What reading needs to know at the start of a line about the text before
// it: whether speech, or a quotation inside narration, is open, and how many
// single narration marks earlier lines left open (see ReplyReader).
typedef _Entry = ({int carried, bool inSpeech, bool quoted});
const _Entry _fresh = (carried: 0, inSpeech: false, quoted: false);

typedef _Piece = ({int start, int end, bool beat, bool bold});

typedef _Reading = ({
  List<List<ReplyRun>> paragraphs,
  // The last line start before which later text cannot change the reading,
  // the paragraphs before it and the reader's state there.
  int resume,
  int frozen,
  _Entry entry,
});

// Reads [source] as the text after a line start whose state is [entry].
// Returns null when a mark here pairs with a mark an earlier line left open,
// which changes how those earlier lines read.
// [pieces] receives the text between the formatting marks, for [tidyReply].
_Reading? _read(
  String source,
  bool partial,
  _Entry entry, [
  List<_Piece>? pieces,
]) {
  // An opening quotation mark with nothing after it yet would show as a
  // literal and vanish on the next publish, when it opens speech.
  while (partial &&
      source.isNotEmpty &&
      _heldQuote.matchAsPrefix(source, source.length - 1) != null) {
    source = source.substring(0, source.length - 1);
  }
  bool blank(int at) =>
      at < 0 || at >= source.length || source[at].trim().isEmpty;
  var line = 0, end = source.indexOf('\n');
  final beats = <int, int>{}, bolds = <int, int>{}, skips = <int, int>{};
  void span(int from, int to, int stars) {
    if (stars != 2) {
      beats[from] = (beats[from] ?? 0) + 1;
      beats[to] = (beats[to] ?? 0) - 1;
    }
    if (stars != 1) {
      bolds[from] = (bolds[from] ?? 0) + 1;
      bolds[to] = (bolds[to] ?? 0) - 1;
    }
  }

  void hide(_Mark mark) {
    mark.used = true;
    skips[mark.start] = mark.end;
  }

  // The next single mark on the line only closes: narration is still open.
  bool narrationGoesOn(_Mark mark) {
    for (final next in _stars.allMatches(source, mark.end)) {
      if (next.start >= mark.lineEnd) return false;
      if (next.end - next.start != 1) continue;
      return !blank(next.start - 1) &&
          (blank(next.end) ||
              _afterLetter.matchAsPrefix(source, next.start) != null &&
                  _letter.matchAsPrefix(source, next.end) == null);
    }
    return false;
  }

  final marks = <_Mark>[], open = <_Mark>[], unopened = <_Mark>[];
  // Index the open stack by length. Repeated unmatched bold closers
  // otherwise search every earlier single star on each preview.
  final positions = [for (var i = 0; i < 3; i++) <int>[]];
  // Single marks earlier lines left open stay at the bottom of the stack.
  // Their lines were read already; only whether a mark here closes one
  // matters, so they sit here as placeholders on no line.
  for (var i = 0; i < entry.carried; i++) {
    positions[0].add(open.length);
    open.add(_Mark(-2, -1, -1, -1, opens: true, closes: false, joined: false));
  }
  // Line starts that can be checkpoints, with the height of the stack there.
  // No bold mark may be open there: bold left open shows as bold only while
  // no mark follows it. And no single mark open there may close later on,
  // or the lines between would read again as narration. Each closing mark
  // pops the stack, so heights along this list never decrease and the
  // checkpoints it invalidates are at its end.
  final checkpoints = <(int, int)>[];
  bool boldOpen() => positions[1].isNotEmpty || positions[2].isNotEmpty;
  void push(_Mark mark) {
    positions[mark.length - 1].add(open.length);
    open.add(mark);
  }

  void closeTo(int at) {
    while (open.length > at) {
      positions[open.removeLast().length - 1].removeLast();
    }
    while ((checkpoints.lastOrNull?.$2 ?? 0) > at) {
      checkpoints.removeLast();
    }
  }

  // A few words between [from] and [mark], stressed inside narration that the
  // same line opened below [at]. A sentence after a finished sentence is not
  // stress: its narration lost a closing mark.
  bool stressed(_Mark from, _Mark mark, int at) {
    final outer = positions[0].lastWhere((i) => i < at, orElse: () => -1);
    if (outer < 0 || open[outer].line != mark.line) return false;
    final words = source.substring(from.end, mark.start);
    if (words.length > 60 || words.contains(_quote)) return false;
    if (_space.allMatches(words.trim()).length > 4) return false;
    return !(_sentenceEnd.hasMatch(words) &&
        _sentenceEnd.hasMatch(source.substring(open[outer].end, from.start)));
  }

  for (final found in _stars.allMatches(source)) {
    // A longer run is a rule across the page.
    if (found.end - found.start > 3) continue;
    // Advance once through the lines, including long replies with many marks.
    while (end >= 0 && found.start > end) {
      line = end + 1;
      end = source.indexOf('\n', line);
      if (!boldOpen()) checkpoints.add((line, open.length));
    }
    // A run at the end of a partial reply may still grow: `*` can become the
    // first half of `**`. Paired now, it would close an earlier single mark,
    // even one many paragraphs back, and the bold opening would show as
    // literal asterisks until the next publish.
    if (partial && found.end == source.length) {
      skips[found.start] = found.end;
      continue;
    }
    final mark = _Mark(
      found.start,
      found.end,
      line,
      end < 0 ? source.length : end,
      opens:
          !blank(found.end) &&
          _afterLetter.matchAsPrefix(source, found.start) == null,
      closes: !blank(found.start - 1),
      joined: _letter.matchAsPrefix(source, found.end) != null,
    );
    final top = open.lastOrNull;
    final sameLine = top != null && top.line == mark.line;
    // A star inside a word of narration that goes on after it.
    if (mark.length == 1 &&
        mark.joined &&
        !mark.opens &&
        sameLine &&
        top.length == 1 &&
        _lower.matchAsPrefix(source, mark.end) != null &&
        narrationGoesOn(mark)) {
      skips[mark.start] = mark.end;
      continue;
    }
    marks.add(mark);
    if (mark.closes && sameLine && mark.length != top.length) {
      final at = open.length - 1;
      final below = at > 0 ? open[at - 1] : null;
      if (mark.length == 3 &&
          below != null &&
          below.line == mark.line &&
          below.length + top.length == 3) {
        // `*I am **not***`: one run closes both.
        hide(top);
        hide(below);
        hide(mark);
        span(top.end, mark.start, top.length);
        span(below.end, mark.start, below.length);
        closeTo(at - 1);
        continue;
      }
      if (top.length == 3 && !mark.opens) {
        // `***Not** today.*`: the rest of the run is still open.
        hide(top);
        hide(mark);
        span(top.end, mark.start, mark.length);
        closeTo(at);
        push(
          _Mark(
            top.end - 3 + mark.length,
            top.end,
            top.line,
            top.lineEnd,
            opens: true,
            closes: false,
            joined: top.joined,
          ),
        );
        continue;
      }
      if (!mark.opens &&
          !mark.joined &&
          mark.length + top.length == 3 &&
          stressed(top, mark, at) &&
          (mark.length == 2 || narrationGoesOn(mark))) {
        // One star short on either side.
        hide(top);
        hide(mark);
        span(top.end, mark.start, 2);
        closeTo(at);
        continue;
      }
    }
    if (mark.closes) {
      // A mark that could also start narration, as in `"Sure."*I nod.*`,
      // closes only what its own line opened. Otherwise one dropped mark
      // would pair with the next paragraph's opening and swap narration and
      // speech from there on.
      final at = positions[mark.length - 1].lastOrNull;
      if (at != null &&
          (open[at].line == mark.line || !(mark.opens || mark.joined))) {
        if (open[at].line < 0) return null;
        hide(open[at]);
        hide(mark);
        // Narration inside narration is stress, marked with one star.
        final bold = mark.length == 1 && stressed(open[at], mark, at);
        span(open[at].end, mark.start, bold ? 2 : mark.length);
        closeTo(at);
        continue;
      }
    }
    if (mark.opens) {
      push(mark);
    } else if (mark.closes && !mark.joined) {
      unopened.add(mark);
    }
  }

  // A single mark with a space on both sides, which no pair claimed.
  bool loose(_Mark mark) =>
      !mark.used && mark.length == 1 && !mark.opens && !mark.closes;
  // The lines after the last mark share the stack as it ends.
  final last = source.lastIndexOf('\n') + 1;
  if (last > line && !boldOpen()) checkpoints.add((last, open.length));
  final (resume, carried) = checkpoints.lastOrNull ?? (0, entry.carried);

  // Both lists are in source order, so one index walks each. A loose mark can
  // close only one opening, and each missing opening starts after the last
  // claimed mark.
  var next = 0;
  for (final mark in open) {
    if (mark.line < 0) continue;
    if (mark.length == 1) {
      while (next < marks.length &&
          (marks[next].start < mark.end || !loose(marks[next]))) {
        next++;
      }
      final close = next < marks.length && marks[next].line == mark.line
          ? marks[next++]
          : null;
      hide(mark);
      if (close != null) hide(close);
      span(mark.end, close?.start ?? mark.lineEnd, 1);
    } else if (partial && mark == marks.last) {
      hide(mark);
      span(mark.end, mark.lineEnd, mark.length);
    }
  }
  next = 0;
  for (final mark in unopened) {
    if (mark.length != 1) continue;
    var from = mark.line;
    _Mark? opener;
    while (marks[next] != mark) {
      final m = marks[next++];
      if (m.start < mark.line) continue;
      if (m.used) {
        // A bold word does not end the narration around it.
        if (m.length == 2) continue;
        from = m.end;
        opener = null;
      } else if (loose(m)) {
        opener = m;
      }
    }
    hide(mark);
    if (opener != null) hide(opener);
    span(opener?.end ?? from, mark.start, 1);
  }

  final paragraphs = <List<ReplyRun>>[[]];
  // Inside quotation marks: in speech, and in narration that quotes speech.
  var inSpeech = entry.inSpeech, quoted = entry.quoted;
  var frozen = 0, state = entry;
  void put(String text, bool beat, bool bold) {
    if (text.isNotEmpty) {
      paragraphs.last.add((text: text, beat: beat, bold: bold));
    }
  }

  // [offset] is where [text] starts in the source.
  void add(String text, int offset, bool beat, bool bold) {
    for (var (index, line) in text.split('\n').indexed) {
      if (index > 0) {
        paragraphs.add([]);
        if (offset == resume) {
          frozen = paragraphs.length - 1;
          state = (carried: carried, inSpeech: inSpeech, quoted: quoted);
        }
      }
      final start = offset;
      offset += line.length + 1;
      // The marks beside a quotation mark are cut out of [text], so look at
      // the source around it.
      bool at(RegExp place, Match mark) =>
          place.matchAsPrefix(source, start + mark.start) != null;
      if (beat) {
        // A model may put a whole paragraph inside the marks, speech and all:
        // `*"Bread," I say. "Warm."*`. The quoted words are still speech. A
        // quotation left open runs on through the narration that follows it,
        // paragraph after paragraph, until its closing mark or plain speech.
        var from = 0;
        for (final mark in _quote.allMatches(line)) {
          final closes = quoted && at(_speechCloses, mark);
          if (!closes && !at(_speechOpens, mark)) continue;
          put(line.substring(from, mark.start), !quoted, bold);
          from = mark.end;
          quoted = !closes;
        }
        put(line.substring(from), !quoted, bold);
        continue;
      }
      if (line.trim().isNotEmpty) quoted = false;
      // An opening mark starts speech, also where the speech before it was
      // never closed, and a closing mark ends it. Any other mark stays in the
      // prose.
      put(
        line.replaceAllMapped(_quote, (mark) {
          if (inSpeech && at(_speechCloses, mark)) {
            inSpeech = false;
          } else if (at(_speechOpens, mark)) {
            inSpeech = true;
          } else if (!at(_speechCloses, mark) || !at(_spokenEnd, mark)) {
            return mark[0]!;
          }
          return '';
        }),
        false,
        bold,
      );
    }
  }

  var at = 0, beat = 0, bold = 0;
  void piece(int end) {
    if (end <= at) return;
    pieces?.add((start: at, end: end, beat: beat > 0, bold: bold > 0));
    add(source.substring(at, end), at, beat > 0, bold > 0);
  }

  final cuts = {...beats.keys, ...bolds.keys, ...skips.keys}.toList()..sort();
  for (final cut in cuts) {
    piece(cut);
    beat += beats[cut] ?? 0;
    bold += bolds[cut] ?? 0;
    at = max(at, skips[cut] ?? cut);
  }
  piece(source.length);
  bool empty(List<ReplyRun> p) => p.every((s) => s.text.trim().isEmpty);
  // Every line start follows a newline that some piece above split on, so
  // the paragraph at [resume] was found.
  final kept = paragraphs.take(frozen).where((p) => !empty(p)).length;
  paragraphs.removeWhere(empty);
  return (paragraphs: paragraphs, resume: resume, frozen: kept, entry: state);
}

int shownLength(List<ReplyRun> paragraph) =>
    paragraph.fold(0, (n, run) => n + run.text.length);

String shownText(Iterable<List<ReplyRun>> paragraphs) =>
    paragraphs.expand((p) => p).map((run) => run.text).join();

/// Reads a reply that is still arriving without reading all of it again.
///
/// Later text cannot change how the paragraphs before [checkpoint] read, so
/// they are [frozen] and each [read] reads only from there. The checkpoint
/// is a line start with no bold mark open before it. A single narration
/// mark an earlier line left open, like a dropped closing mark in
/// `*I lean on the rail`, does not stop it: that line reads as narration to
/// its end, as the whole reply reads it, unless a later bare closing mark
/// (`I nod.*`) pairs with it across lines. When one does, those lines read
/// differently and [read] starts over from the beginning once.
class ReplyReader {
  final frozen = <List<ReplyRun>>[];
  // The shown length through each frozen paragraph, its runs joined as
  // FigureReply reveals them.
  final frozenEnds = <int>[];
  var live = <List<ReplyRun>>[];
  int checkpoint = 0;
  // The last read started over from the beginning.
  bool restarted = false;
  _Entry _entry = _fresh;

  /// Reads the reply as `source(from)` gives it from offset `from` on. It
  /// must only have grown since the last read.
  void read(String Function(int from) source, {bool partial = true}) {
    var reading = _read(source(checkpoint), partial, _entry);
    restarted = reading == null;
    if (reading == null) {
      frozen.clear();
      frozenEnds.clear();
      checkpoint = 0;
      // With nothing carried no mark can pair across the start.
      reading = _read(source(0), partial, _fresh)!;
    }
    var end = frozenEnds.lastOrNull ?? 0;
    for (final paragraph in reading.paragraphs.take(reading.frozen)) {
      frozen.add(paragraph);
      frozenEnds.add(end += shownLength(paragraph));
    }
    live = reading.paragraphs.sublist(reading.frozen);
    checkpoint += reading.resume;
    _entry = reading.entry;
  }

  /// Reads a finished reply. All of it is frozen.
  void readAll(String source) {
    frozen
      ..clear()
      ..addAll(readReply(source));
    frozenEnds.clear();
    var end = 0;
    for (final paragraph in frozen) {
      frozenEnds.add(end += shownLength(paragraph));
    }
    live = [];
    checkpoint = source.length;
    restarted = true;
  }
}

/// Speak the paragraphs as rendered. Literal stars and inch marks survive
/// because the same reader distinguishes them from formatting.
String spokenReply(String source) => readReply(
  source,
).map((paragraph) => paragraph.map((run) => run.text).join()).join('\n');

final _underscored = RegExp(
  r'(?<![\p{L}\p{N}_*\\/])(__?)(?=[^\s_])([^_\n]*[^\s_])\1(?![\p{L}\p{N}_])',
  unicode: true,
);
final _tagged = RegExp(
  r'<(i|em|b|strong)>\s*([^<\n]*[^<\s])\s*</\1>',
  caseSensitive: false,
);
final _finished = RegExp(r'[.!?…,—–]$');
final _capital = RegExp(r'\p{Lu}', unicode: true);
final _strayBold = RegExp(r'(?<!\\)\*{2,3}');

/// Writes a finished reply the way its format asks: `*narration*`,
/// `**stress**`, "speech", one space between them. The model reads this next
/// turn instead of its own slip, which it would repeat.
///
/// The room already shows what a slip meant (see [readReply]), and only that
/// reading is written down: when the result would read differently, the text
/// stays as it came. What the room cannot read is translated first:
/// `_narration_`, `<i>` and `<b>`, full-width asterisks, and the [speaker]'s
/// own name as a label in front of the reply. A bold mark without a partner is
/// dropped.
String tidyReply(String source, {String speaker = ''}) {
  var text = source;
  if (speaker.isNotEmpty) {
    text = text.replaceFirst(
      RegExp(
        '^\\s*(?:\\*\\*)?${RegExp.escape(speaker)}(?:\\*\\*:|:\\*\\*|:)\\s*(?=\\S)',
      ),
      '',
    );
  }
  text = text
      .replaceAll('＊', '*')
      .replaceAllMapped(
        _tagged,
        (m) =>
            m[1]!.length == 1 && m[1]!.toLowerCase() == 'i' ||
                m[1]!.toLowerCase() == 'em'
            ? '*${m[2]}*'
            : '**${m[2]}**',
      );
  // An address or code keeps its underscores.
  if (!text.contains('://') && !text.contains('`')) {
    text = text.replaceAllMapped(_underscored, (m) {
      final mark = '*' * m[1]!.length;
      return '$mark${m[2]}$mark';
    });
  }
  final written = _write(text);
  return _look(written) == _look(text) ? written : text;
}

// The runs of [source] in one string, without spaces and lone bold marks.
String _look(String source) {
  final out = StringBuffer();
  for (final paragraph in readReply(source)) {
    out.write('\n');
    var style = '';
    for (final run in paragraph) {
      final words = run.text.replaceAll(_strayBold, '').replaceAll(_space, '');
      if (words.isEmpty) continue;
      final next = '\t${run.beat ? 'i' : ''}${run.bold ? 'b' : ''}\t';
      if (next != style) out.write(style = next);
      out.write(words);
    }
  }
  return out.toString();
}

String _write(String source) {
  final pieces = <_Piece>[];
  _read(source, false, _fresh, pieces);
  // Cut the pieces at each line, so every line opens and closes its own.
  final lines = <List<_Piece>>[[]];
  for (final p in pieces) {
    var from = p.start;
    while (true) {
      final cut = source.indexOf('\n', from);
      final end = cut < 0 || cut >= p.end ? p.end : cut;
      if (end > from) {
        lines.last.add((start: from, end: end, beat: p.beat, bold: p.bold));
      }
      if (end == p.end) break;
      lines.add([]);
      from = end + 1;
    }
  }
  return lines.map((line) => _writeLine(source, line)).join('\n');
}

String _writeLine(String source, List<_Piece> line) {
  final groups = <List<_Piece>>[];
  for (final piece in line) {
    if (groups.lastOrNull?.last.beat == piece.beat) {
      groups.last.add(piece);
    } else {
      groups.add([piece]);
    }
  }
  final before = <int, String>{}, after = <int, String>{};
  _pairQuotes(source, groups, before, after);

  String words(_Piece piece) {
    final out = StringBuffer();
    for (var i = piece.start; i < piece.end; i++) {
      if (_strayBold.matchAsPrefix(source, i) case final mark?
          when mark.end <= piece.end) {
        bool letter(int at) =>
            at >= 0 && at < source.length && _letter.hasMatch(source[at]);
        bool space(int at) =>
            at < 0 || at >= source.length || source[at].trim().isEmpty;
        final from = mark.start - 1, to = mark.end;
        final rule = space(from) && space(to) || letter(from) && letter(to);
        if (!rule) {
          i = mark.end - 1;
          continue;
        }
      }
      out
        ..write(before[i] ?? '')
        ..write(source[i])
        ..write(after[i] ?? '');
    }
    return out.toString();
  }

  // Marks touch the words they hold. The spaces go outside.
  String wrap(String text, String mark) {
    final held = text.trim();
    if (held.isEmpty) return text;
    final at = text.indexOf(held);
    return '${text.substring(0, at)}$mark$held$mark${text.substring(at + held.length)}';
  }

  final out = StringBuffer();
  var last = '';
  for (final group in groups) {
    final beat = group.first.beat;
    final inner = StringBuffer();
    for (var i = 0; i < group.length;) {
      final bold = group[i].bold;
      final run = StringBuffer();
      while (i < group.length && group[i].bold == bold) {
        run.write(words(group[i++]));
      }
      inner.write(bold ? wrap('$run', '**') : run);
    }
    final text = '$inner';
    if (text.isEmpty) continue;
    if (last.isNotEmpty &&
        last.trimRight() == last &&
        text.trimLeft() == text) {
      // Narration and speech that touch. Part of a word can carry the stress,
      // as in `*un*likely`, and stays whole.
      final apart = beat
          ? RegExp(r'[.!?…,"”]$').hasMatch(last)
          : _quote.matchAsPrefix(text) != null ||
                _letter.matchAsPrefix(text) != null &&
                    (_finished.hasMatch(last) ||
                        last.contains(' ') ||
                        _capital.matchAsPrefix(text) != null);
      if (apart) out.write(' ');
    }
    out.write(beat ? wrap(text, '*') : text);
    last = text;
  }
  return out.toString();
}

// Finds the quotation marks of spoken stretches whose partner is missing on
// the line, and where that partner belongs: before narration, or at the end
// of the line.
void _pairQuotes(
  String source,
  List<List<_Piece>> groups,
  Map<int, String> before,
  Map<int, String> after,
) {
  int first(List<_Piece> group) {
    var at = group.first.start;
    while (at < group.last.end && source[at].trim().isEmpty) {
      at++;
    }
    return at;
  }

  int last(List<_Piece> group) {
    var at = group.last.end - 1;
    while (at >= group.first.start && source[at].trim().isEmpty) {
      at--;
    }
    return at;
  }

  (List<_Piece>, int)? open;
  void close() {
    if (open case (final group, final mark)) {
      final end = last(group);
      if (end > mark &&
          _finished.hasMatch(source[end]) &&
          !source.substring(mark + 1, end + 1).contains(_quote)) {
        after[end] = source[mark] == '“' ? '”' : '"';
      }
    }
    open = null;
  }

  for (final group in groups) {
    if (group.first.beat) continue;
    var seen = false;
    for (final piece in group) {
      for (final found in _quote.allMatches(
        source.substring(piece.start, piece.end),
      )) {
        final mark = piece.start + found.start;
        bool at(RegExp place) => place.matchAsPrefix(source, mark) != null;
        if (open != null && at(_speechCloses)) {
          open = null;
        } else if (at(_speechOpens)) {
          close();
          open = (group, mark);
        } else if (!seen && at(_speechCloses) && at(_spokenEnd)) {
          before[first(group)] = source[mark] == '”' ? '“' : '"';
        }
        seen = true;
      }
    }
  }
  close();
}
