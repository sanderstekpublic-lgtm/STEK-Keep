import 'dart:convert';
import 'dart:math';
import 'recollection.dart' show utf8Length;

const _maxRuleWidth = 55;
const replyByteLimit = 16 * 1024 * 1024;

// Presets use literal phrases so the stream can release normal prose as
// soon as it diverges from a possible match. Edited copies are ordinary rules.
enum ReplyGroup {
  dialogue('Throat-clearing'),
  gravitas('Manufactured gravitas'),
  body('Body language');

  const ReplyGroup(this.title);
  final String title;
}

enum ReplyPreset {
  once(ReplyGroup.dialogue, "I'll only say this once", [
    "I'll say this only once",
    "I will say this only once",
    "I will only say this once",
    "I'm going to say this once",
    "I am going to say this once",
    "I'm only going to say this once",
    "I am only going to say this once",
  ]),
  clear(ReplyGroup.dialogue, "Let me be perfectly clear", [
    "Let me make one thing clear",
    "Let me make one thing perfectly clear",
    "Let me be very clear",
    "Let me be absolutely clear",
    "Let me be crystal clear",
    "Let me make this perfectly clear",
  ]),
  hear(ReplyGroup.dialogue, "Hear me when I say this"),
  mistake(ReplyGroup.dialogue, "Make no mistake"),
  listen(ReplyGroup.dialogue, 'Now listen', [
    'Now listen wife',
    'Now listen husband',
    'Now listen, wife',
    'Now listen, husband',
  ]),
  careful(ReplyGroup.dialogue, 'Listen carefully'),
  tell(ReplyGroup.dialogue, 'Let me tell you something'),
  thing(ReplyGroup.dialogue, "Here's the thing", ["And here's the thing"]),
  plan(
    ReplyGroup.dialogue,
    "I'm going to tell you exactly what's going to happen",
  ),
  want(ReplyGroup.dialogue, 'You want to know something?'),
  know(ReplyGroup.dialogue, 'You know what?'),
  understand(ReplyGroup.dialogue, "Here's what you need to understand"),
  sink(ReplyGroup.dialogue, "Let that sink in"),
  silence(ReplyGroup.gravitas, "I let the silence do the talking"),
  sit(ReplyGroup.gravitas, "I let that sit for a moment"),
  question(ReplyGroup.gravitas, "Not a question. A statement"),
  demand(ReplyGroup.gravitas, "Not a request. A demand"),
  unspoken(ReplyGroup.gravitas, "Something unspoken passes between us"),
  heartbeat(ReplyGroup.gravitas, "Just for a heartbeat"),
  moment(ReplyGroup.gravitas, "For the briefest of moments"),
  octave(ReplyGroup.body, "My voice drops an octave"),
  eyes(ReplyGroup.body, "My eyes darken"),
  breath(ReplyGroup.body, "I release a breath I didn't know I was holding"),
  mouth(ReplyGroup.body, "The corner of my mouth twitches"),
  smile(ReplyGroup.body, "A ghost of a smile"),
  amusement(ReplyGroup.body, "A flicker of amusement"),
  smirk(ReplyGroup.body, "A knowing smirk"),
  shift(ReplyGroup.body, "Something shifts inside me"),
  tenderness(ReplyGroup.body, "Something dangerously close to tenderness"),
  head(ReplyGroup.body, "I tilt my head, studying you");

  const ReplyPreset(this.group, this.phrase, [this.variants = const []]);
  final ReplyGroup group;
  final String phrase;
  final List<String> variants;
  String get label => phrase.replaceAll("'", '’');
  // Listening instructions and questions can be genuine requests.
  // Leave those ambiguous forms available for individual Figures.
  static const defaults = {once, clear, hear, tell, thing, plan};

  Iterable<({String match, String replacement})> get edits sync* {
    for (final phrase in [this.phrase, ...variants]) {
      for (final variant in {phrase, phrase.replaceAll("'", '’')}) {
        for (final start in group == ReplyGroup.dialogue ? ['"', '“'] : ['*']) {
          final stop = variant.endsWith('?') ? '' : '.';
          yield (match: '$start$variant$stop ', replacement: start);
          if (this == thing || this == plan) {
            yield (match: '$start$variant: ', replacement: start);
          }
        }
      }
    }
  }

  String get editorText => edits
      .map((edit) {
        final pattern = RegExp.escape(edit.match).replaceAll(' ', '[ ]');
        return '${_quoteField(pattern, '/')} / ${_quoteField(edit.replacement, ',')}';
      })
      .join('\n');
}

// An optional first rule records the exact selection, including all off.
// Parentheses were invalid in custom patterns, so no old rule is reinterpreted.
class ReplySelection {
  final Set<ReplyPreset> enabled;
  final String custom;
  ReplySelection(this.enabled, this.custom);

  static final _header = RegExp(r'^@presets\(([a-z,]*)\)(?:\n\n|$)');
  factory ReplySelection.read(String stored) {
    final header = _header.firstMatch(stored);
    if (header == null) {
      return ReplySelection({...ReplyPreset.defaults}, stored);
    }
    final names = header[1]!.split(',')..remove('');
    final selected = ReplyPreset.values
        .where((p) => names.contains(p.name))
        .toSet();
    if (names.length != selected.length) {
      throw const FormatException('Unknown or repeated reply preset.');
    }
    return ReplySelection(selected, stored.substring(header.end));
  }

  String get stored {
    if (enabled.length == ReplyPreset.defaults.length &&
        enabled.containsAll(ReplyPreset.defaults)) {
      return custom;
    }
    final names = ReplyPreset.values.where(enabled.contains).map((p) => p.name);
    return [
      '@presets(${names.join(',')})',
      if (custom.isNotEmpty) custom,
    ].join('\n\n');
  }
}

typedef ReplyShuffle = List<({List<String> remaining, String? last})>;

typedef _RuleText = ({int line, String pattern, List<String> choices});

Iterable<_RuleText> _storedRules(String text) sync* {
  final lines = const LineSplitter().convert(text);
  for (var at = 0; at < lines.length;) {
    final pattern = lines[at++];
    if (pattern.trim().isEmpty) continue;
    final line = at;
    final choices = <String>[];
    while (at < lines.length && lines[at].trim().isNotEmpty) {
      choices.add(lines[at++]);
    }
    yield (line: line, pattern: pattern, choices: choices);
  }
}

final _editorLine = RegExp(
  r'^\s*("(?:[^"]|"")*"|[^\s"/][^/]*?)\s*/(.*)$',
  dotAll: true,
);
final _editorChoice = RegExp(r'\s*("(?:[^"]|"")*"|[^\s",][^,]*?)\s*(,|$)');

String _quoteField(String value, String separator) =>
    value.contains(separator) || value.startsWith('"') || value.trim() != value
    ? '"${value.replaceAll('"', '""')}"'
    : value;

String _readField(String value) => value.startsWith('"')
    ? value.substring(1, value.length - 1).replaceAll('""', '"')
    : value.trim();

String replyRulesEditorText(String stored) => _storedRules(stored)
    .map((rule) {
      final pattern = _quoteField(rule.pattern, '/');
      final choices = rule.choices
          .map((value) => _quoteField(value, ','))
          .join(', ');
      return choices.isEmpty ? '$pattern /' : '$pattern / $choices';
    })
    .join('\n');

String replyRulesFromEditor(String text, {bool allowSelection = true}) {
  final rules = <_RuleText>[];
  for (final (index, line) in const LineSplitter().convert(text).indexed) {
    if (line.trim().isEmpty) continue;
    final lineNumber = index + 1;
    Never invalid(String reason) =>
        throw FormatException('Reply rules, line $lineNumber. $reason');
    final rule = _editorLine.firstMatch(line);
    if (rule == null) invalid('Use match / replacement, another replacement.');
    final pattern = _readField(rule[1]!);
    if (pattern.trim().isEmpty) {
      invalid('Enter text to match before the slash.');
    }
    final replacements = rule[2]!.trim();
    final choices = <String>[];
    if (replacements.isNotEmpty) {
      for (var at = 0; ;) {
        final choice = _editorChoice.matchAsPrefix(replacements, at);
        if (choice == null) invalid('Enter one replacement between commas.');
        final value = _readField(choice[1]!);
        if (value.trim().isEmpty) {
          invalid('Enter a replacement or leave the slash last.');
        }
        choices.add(value);
        if (choice[2]!.isEmpty) break;
        at = choice.end;
      }
    }
    rules.add((line: lineNumber, pattern: pattern, choices: choices));
  }
  if (allowSelection &&
      rules.isNotEmpty &&
      rules.first.choices.isEmpty &&
      ReplySelection._header.hasMatch(rules.first.pattern)) {
    ReplySelection.read(rules.first.pattern);
    ReplyRules._compile(rules.skip(1));
  } else {
    ReplyRules._compile(rules);
  }
  // Slashes and commas are editor syntax. Saved rule blocks also travel in
  // sync, backups and Figure cards. Translating here lets older readers keep
  // using the same representation, including rules edited in this version.
  return [
    for (final rule in rules) [rule.pattern, ...rule.choices].join('\n'),
  ].join('\n\n');
}

// Every consuming atom is one Unicode character. Exact repeats and alternatives
// give us a maximum match width before the stream starts. Unbounded syntax
// would make that lookahead unknowable. Dart still performs the matching.
const _atom =
    r'\\(?:[dDsSwWnrtf]|[\\.^$|?*+()\[\]{}-])|\[(?:\\.|[^\]\\])+\]|[^.\\^$|?*+()\[\]{}]';
final _term = RegExp(
  '(?:$_atom)'
  r'(?:\{([1-9][0-9]*)\})?',
  unicode: true,
);
final _alternative = RegExp(
  r'(?:\\b)?('
  '(?:${_term.pattern})+'
  r')(?:\\b)?(?=\||$)',
  unicode: true,
);

int _offset(String source, int index, int steps) {
  final runes = RuneIterator.at(source, index);
  while (steps < 0 && runes.movePrevious()) {
    index = runes.rawIndex;
    steps++;
  }
  while (steps > 0 && runes.moveNext()) {
    index = runes.rawIndex + runes.currentSize;
    steps--;
  }
  return index;
}

class ReplyRules {
  final List<({RegExp pattern, List<String> choices})> _rules = [];
  // One capture per rule. The bounded grammar excludes capturing groups
  // inside the user patterns. Alternation preserves the editor's priority.
  late final _matcher = _compileMatcher();
  int _width = 0, _customCount = 0;

  RegExp _compileMatcher() {
    final alternatives = _rules.map((r) => '(${r.pattern.pattern})');
    // Check the opening boundary once for the entire preset group. Doing
    // this per alternative makes every character pay for every preset.
    final pattern = [
      ...alternatives.take(_customCount),
      if (_customCount < _rules.length)
        // A rejected preset must not swallow a custom match inside it.
        r'(?=["“*])(?:^|(?<=[\n*])|(?<=\* ))(?='
            '${alternatives.skip(_customCount).join('|')})',
    ].join('|');
    return RegExp(
      pattern.isEmpty ? r'(?!)' : pattern,
      caseSensitive: false,
      unicode: true,
    );
  }

  final _prefixes = <String, bool>{};
  int _longest = 0;

  factory ReplyRules(String text) {
    final selection = ReplySelection.read(text);
    final result = ReplyRules._compile(_storedRules(selection.custom));
    result._customCount = result._rules.length;
    // User rules have priority at the same position and keep their full budget.
    for (final preset in selection.enabled) {
      for (final edit in preset.edits) {
        final lower = edit.match.toLowerCase();
        for (var i = 1; i <= lower.length; i++) {
          result._prefixes[lower.substring(0, i)] = i == lower.length;
        }
        result._longest = max(result._longest, lower.length);
        result._rules.add((
          pattern: RegExp(
            RegExp.escape(edit.match) + r'(?=\p{L})',
            caseSensitive: false,
            unicode: true,
          ),
          choices: [edit.replacement],
        ));
      }
    }
    return result;
  }

  // Unicode case-insensitive regex also folds long s to ASCII s.
  static String _fold(String text) => text.toLowerCase().replaceAll('ſ', 's');

  int _streamLimit(String source, int end, int cursor) {
    final limit = _offset(source, end, -_width);
    // Only a suffix that could still become a preset needs to wait.
    for (var i = max(cursor, end - _longest); i < limit; i++) {
      if (_prefixes.containsKey(source[i]) &&
          _prefixes.containsKey(_fold(source.substring(i, end)))) {
        return i;
      }
    }
    return limit;
  }

  ReplyRules._compile(Iterable<_RuleText> rules) {
    var alternatives = 0;
    for (final rule in rules) {
      final pattern = rule.pattern;
      Never invalid(String reason) =>
          throw FormatException('Reply rules, line ${rule.line}. $reason');
      for (var at = 0; ;) {
        final alternative = _alternative.matchAsPrefix(pattern, at);
        if (alternative == null) {
          invalid(
            'Each alternative needs literals or character classes, with optional exact repeats and edge boundaries.',
          );
        }
        var width = 0;
        for (final term in _term.allMatches(alternative[1]!)) {
          final count = term[1] == null
              ? 1
              : int.tryParse(term[1]!) ?? _maxRuleWidth + 1;
          if (count > _maxRuleWidth - width) {
            invalid(
              'An alternative can match up to $_maxRuleWidth characters.',
            );
          }
          width += count;
        }
        _width = max(_width, width);
        if (++alternatives > 64) invalid('Use at most 64 alternatives.');
        if (alternative.end == pattern.length) break;
        at = alternative.end + 1;
      }
      try {
        _rules.add((
          pattern: RegExp(pattern, caseSensitive: false, unicode: true),
          choices: rule.choices.toSet().toList(),
        ));
      } on FormatException catch (error) {
        invalid(error.message);
      }
    }
  }

  bool get isEmpty => _rules.isEmpty;
}

// A streaming replacement must produce the same prose as the final stored
// reply, independent of token/chunk boundaries. Bounded match width lets the
// filter delay only undecidable suffixes; arbitrary unbounded patterns would
// require holding the whole reply or revising already shown words. Match the
// original input once, never feed a replacement back through later rules.
// Choice state is speculative until Conversation.saveReply succeeds.
class ReplyFilter {
  final ReplyRules rules;
  final ReplyShuffle shuffle;
  final _random = Random();
  final _output = StringBuffer();
  // The source from _base on. A streaming reply arrives through [append],
  // and the matcher never looks before the cursor (less a lookbehind), so
  // text before _base moves to _head, where only the final revision check
  // in [consume] reads it. Offsets in the fields below count from the start
  // of the whole source.
  String _source = '';
  int _base = 0;
  final _head = StringBuffer();
  int _cursor = 0, _confirmedThrough = 0, _bytes = 0;
  // Prose written since the last [append] returned.
  final _added = StringBuffer();
  String? _text;
  // Built on demand: copying the whole output on every streaming publish
  // made each one cost as much as the reply was long.
  String get text => _text ??= _output.toString();
  bool changed = false;

  // Protect lines the Actor can quote, including prior dialogue and
  // recollections. Only normalize context when a preset actually matches.
  final String _input;
  final Iterable<String> _context;
  late final _earlier = _quoteText(_context.join('\n'));
  // Bound scans of a long prompt to one per distinct matching preset.
  late final _quoted = <int, bool>{};
  static String _quoteText(String text) =>
      ReplyRules._fold(text).replaceAll('’', "'");

  // Draw from a copy during a turn. A provider or save failure can happen
  // after the reveal has already used several choices.
  ReplyFilter(
    this.rules,
    ReplyShuffle? previous, {
    String input = '',
    this._context = const [],
  }) : _input = _quoteText(input),
       shuffle = previous == null
           ? [for (final _ in rules._rules) (remaining: <String>[], last: null)]
           : [
               for (final bag in previous)
                 (remaining: List.of(bag.remaining), last: bag.last),
             ];

  String _replacement(int index, List<String> choices) {
    // Draw each choice once per shuffle bag to avoid clusters of repeats.
    // The refill swap also prevents a repeat across bags. The bag belongs
    // to the session and resets when the saved rules change.
    if (choices.length <= 1) return choices.firstOrNull ?? '';
    final bag = shuffle[index];
    final remaining = bag.remaining;
    if (remaining.isEmpty) {
      remaining.addAll(choices);
      remaining.shuffle(_random);
      if (remaining.last == bag.last) {
        final other = _random.nextInt(remaining.length - 1);
        remaining.last = remaining[other];
        remaining[other] = bag.last!;
      }
    }
    final next = remaining.removeLast();
    shuffle[index] = (remaining: remaining, last: next);
    return next;
  }

  // A case-insensitive phrase matcher cannot enforce the case of the
  // surviving sentence. Never expose a lowercase continuation as its start.
  static final _capital = RegExp(r'\p{Lu}', unicode: true);

  // Keep stacked introductions intact. Otherwise applying the presets
  // twice would delete a second sentence. Delay only a possible next lead.
  // null = undecided, zero = preserve, positive = confirmed source end.
  int? _continuation(String source, int start, int end, bool complete) {
    final capital = _capital.matchAsPrefix(source, end);
    if (capital == null) return 0;
    var prefix = source[start];
    for (var i = end; i < source.length; i++) {
      prefix += ReplyRules._fold(source[i]);
      final full = rules._prefixes[prefix];
      if (full == null) return max(capital.end, i + 1);
      if (full) return 0;
    }
    return complete ? source.length : null;
  }

  void _write(String part) {
    _bytes += utf8Length(part);
    if (_bytes > replyByteLimit) {
      throw const FormatException(
        'Reply rules expanded the reply beyond 16 MiB.',
      );
    }
    _output.write(part);
    _added.write(part);
    _text = null;
  }

  String consume(String source, {bool complete = false}) {
    final previous = _base == 0 ? _source : '$_head$_source';
    if (!source.startsWith(previous.substring(0, _confirmedThrough))) {
      throw const FormatException(
        'The provider revised prose already sent to the reply. See Last Request.',
      );
    }
    _head.clear();
    _base = 0;
    _source = source;
    _added.clear();
    _run(complete);
    if (complete && text.trim().isEmpty) {
      throw const FormatException(
        'Reply rules removed all visible prose. Edit the Figure’s rules and try again.',
      );
    }
    return text;
  }

  /// Takes the next text of a streaming reply and returns the prose that
  /// follows what earlier calls returned. The prose so far is what [consume]
  /// would return for the whole source, but only the text after the cursor
  /// is read again.
  ///
  /// The caller (Inference's streaming preview in lib/conversation.dart)
  /// only ever appends: the private-channel hold and prose formatting before
  /// this stage never take back text they passed on. That is why there is no
  /// revision check here. The final [consume] with `complete: true` still
  /// checks the whole confirmed source against the provider's final text.
  String append(String added) {
    _source += added;
    _added.clear();
    _run(false);
    // The matcher looks back at most two characters from where it starts:
    // `(?<=\* )` in the preset group, one for a custom \b. Starting the
    // window a little earlier keeps every lookbehind the same as on the whole
    // source, and keeps the window start away from the cursor, so the preset
    // group's `^` can only match at the true start of the reply.
    final keep = max(_base, _cursor - 4);
    if (keep > _base) {
      _head.write(_source.substring(0, keep - _base));
      _source = _source.substring(keep - _base);
      _base = keep;
    }
    return _added.toString();
  }

  // Matches the source window from the cursor on. Offsets inside are
  // relative to the window; the fields keep whole-source offsets.
  void _run(bool complete) {
    final source = _source, base = _base;
    var cursor = _cursor - base;
    var limit = source.length;
    if (!complete) {
      if (limit > 0) {
        final last = source.codeUnitAt(limit - 1);
        if (last >= 0xd800 && last <= 0xdbff) limit--;
      }
      // Every start before this cut has the full longest match and one
      // following character for a right boundary. Matching against the source
      // also keeps the original left neighbor after a removal or replacement.
      limit = rules._streamLimit(source, limit, cursor);
    }
    if (cursor < limit) {
      var lastStart = cursor;
      var matchedThrough = _confirmedThrough - base;
      for (final match in rules._matcher.allMatches(source, cursor)) {
        if (match.start >= limit) break;
        if (match.start < cursor) continue;
        var rule = 0;
        while (match[rule + 1] == null) {
          rule++;
        }
        var end = match.end;
        if (rule >= rules._customCount) {
          end = match.start + match[rule + 1]!.length;
          if (_quoted.putIfAbsent(rule, () {
            final phrase = _quoteText(
              source.substring(match.start + 1, end - 2),
            );
            return _input.contains(phrase) || _earlier.contains(phrase);
          })) {
            continue;
          }
          final through = _continuation(source, match.start, end, complete);
          if (through == null) {
            limit = match.start;
            break;
          }
          if (through == 0) continue;
          matchedThrough = max(matchedThrough, through);
        } else {
          matchedThrough = max(matchedThrough, min(source.length, end + 1));
        }
        _write(source.substring(cursor, match.start));
        final replacement = _replacement(rule, rules._rules[rule].choices);
        changed = changed || replacement != match[rule + 1];
        _write(replacement);
        lastStart = match.start;
        cursor = end;
      }
      if (cursor < limit) {
        _write(source.substring(cursor, limit));
        cursor = limit;
        lastStart = _offset(source, limit, -1);
      }
      _cursor = base + cursor;
      // The provider's final object can revise the tail. A change from
      // "cat " to "cats" invalidates a match for \bcat\b even though the
      // consumed characters stayed the same.
      _confirmedThrough =
          base +
          (complete
              ? source.length
              : max(
                  matchedThrough,
                  _offset(source, lastStart, rules._width + 1),
                ));
    }
  }
}
