import 'dart:math';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'after_dark.dart';
import 'vault.dart';
import 'package:unorm_dart/unorm_dart.dart' as unicode;

typedef ContextSlice = ({String? recalled, List<Message> recent});

/// Each note covers original, immutable messages on one branch. A later note
/// never takes an earlier note as its input.
// A recollection is a derived context optimization, never rewritten history.
// Match contiguous spans against the selected path and retain a live last turn.
// A sibling branch or omission can invalidate a note even though both endpoints
// still exist. Using the most recent summary irrespective of ancestry would leak
// alternate events into the Actor, and summarizing summaries compounds attribution
// errors. Original messages must remain available for History, sync and reflection.
// [limit] is the Actor's fitted input limit; it defaults to the route's own.
Future<ContextSlice> activeContext(
  Vault vault,
  Figure figure,
  List<Message> original,
  List<Message> history, {
  int? limit,
}) async {
  final omitted = history.length != original.length;
  final notes = await vault.db.getAll(
    'SELECT first,last,body,basis FROM recollections WHERE figure=?',
    [figure.id],
  );
  if (notes.isEmpty) return (recalled: null, recent: history);
  final maxTokens = recallAllowance(
    limit ?? figure.route.capacity - figure.route.budget,
  );
  final positions = {for (var i = 0; i < history.length; i++) history[i].id: i};
  final byFirst = <String, ({int end, String body})>{};
  for (final n in notes) {
    final first = n['first'] as String;
    final end = positions[n['last']];
    final start = positions[first];
    if (start == null || end == null || end < start) continue;
    // A note written under a larger allowance cannot replace its messages
    // now. Its span stays in the transcript, where a needed recollection
    // can write it again at the current size.
    if (textTokens(n['body'] as String) > maxTokens) continue;
    if (omitted &&
        n['basis'] != recollectionBasis(history.sublist(start, end + 1))) {
      continue;
    }
    if (end < history.length - 1 && end > (byFirst[first]?.end ?? -1)) {
      byFirst[first] = (end: end, body: n['body'] as String);
    }
  }
  var i = 0;
  final completed = <String>[];
  while (i < history.length) {
    final note = byFirst[history[i].id];
    if (note == null || note.end < i) break;
    completed.add(note.body);
    i = note.end + 1;
  }
  final recent = history.sublist(i);
  // Keep the latest episode and rank older episodes against the current exchange.
  final episodes = [
    for (final (n, body) in completed.indexed)
      Memory(
        // selectMemories settles a tie by comparing IDs as text. The more
        // recent episode comes first.
        '${completed.length - n}'.padLeft(6, '0'),
        'Recollection',
        body,
        n == completed.length - 1,
      ),
  ];
  final chosen = withinBudget(
    selectMemories(episodes, recent),
    maxTokens,
    (m) => textTokens(m.body),
  ).toSet();
  return (
    recalled: chosen.isEmpty
        ? null
        : episodes.where(chosen.contains).map((m) => m.body).join('\n\n'),
    recent: recent,
  );
}

/// The recalled space in an Actor request with [limit] input tokens. A new
/// note is written to the same size, so the note a turn waited for fits.
int recallAllowance(int limit) => min(2000, max(0, limit ~/ 6));

/// Keeps items in rank order while their running cost fits [allowance]. A
/// later, smaller item can still fit after a larger one is skipped.
List<T> withinBudget<T>(
  Iterable<T> ranked,
  int allowance,
  int Function(T) cost,
) {
  var used = 0;
  return ranked.where((item) {
    final size = cost(item);
    if (used + size > allowance) return false;
    used += size;
    return true;
  }).toList();
}

Future<List<Message>> includedHistory(
  Vault vault,
  String figure,
  List<Message> history,
) async {
  final excluded = (await vault.db.getAll(
    'SELECT id FROM omissions WHERE figure=?',
    [figure],
  )).map((r) => r['id']).toSet();
  if (excluded.isEmpty) return history;
  return history
      .where(
        (m) =>
            !excluded.contains(m.id) &&
            !(m.role == 'assistant' && excluded.contains(m.parent)),
      )
      .toList();
}

final _recallWords = RegExp(r'[\p{L}\p{N}]{3,}', unicode: true);
// Scripts written without spaces between words. The long vowel mark ー belongs
// to no script of its own and would split a Katakana word.
final _unspaced = RegExp(
  r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}ー]{2,}',
  unicode: true,
);
final _marks = RegExp(r'\p{M}', unicode: true);

final _nonAscii = RegExp(r'[^\x00-\x7f]');
String searchText(String s) {
  final lower = s.toLowerCase();
  return _nonAscii.hasMatch(lower)
      ? unicode.nfd(lower).replaceAll(_marks, '')
      : lower;
}

// The selected user message must participate on the very reply it triggers.
// Send, edit and retake supply their own selected path so a sibling branch
// cannot fire the trigger.
String retrievalText(List<Message> messages) => messages
    .skip(max(0, messages.length - 3))
    .map((m) => m.publicText)
    .join('\n');

// Preview and the Actor use the same parser. Iterating every rule on save
// also validates every expression, including rules the sample does not match.
// Compiled entries cache by lore text: the pruning loops re-assemble the same
// request several times per send, and the editor preview runs per keystroke.
typedef _LoreEntry = ({RegExp? pattern, List<String> words, String passage});
final _loreCache = <String, List<_LoreEntry>>{};

List<_LoreEntry> _parseLore(String text) {
  final cached = _loreCache[text];
  if (cached != null) return cached;
  final entries = <_LoreEntry>[];
  for (final line in text.split('\n')) {
    final regex = line.startsWith('regex:');
    // Regex alternation also uses a vertical bar. Reserve the final spaced
    // separator for the passage while retaining the original keyword syntax.
    final split = regex ? line.lastIndexOf(' | ') : line.indexOf('|');
    if (split < 1) {
      if (regex) {
        throw const FormatException(
          'Use regex:pattern | passage for a lore trigger.',
        );
      }
      continue;
    }
    final trigger = line.substring(regex ? 6 : 0, split).trim();
    if (regex && trigger.isEmpty) {
      throw const FormatException('Enter a pattern after regex:.');
    }
    entries.add((
      pattern: regex
          ? RegExp(trigger, caseSensitive: false, unicode: true)
          : null,
      words: regex
          ? const []
          : trigger
                .split(',')
                .map((word) => searchText(word.trim()))
                .where((word) => word.isNotEmpty)
                .toList(),
      passage: line.substring(split + (regex ? 3 : 1)).trim(),
    ));
  }
  if (_loreCache.length > 32) _loreCache.clear();
  return _loreCache[text] = entries;
}

Iterable<String> matchingLore(String text, String sample) sync* {
  final normalized = searchText(sample);
  for (final entry in _parseLore(text)) {
    final matches = entry.pattern != null
        ? entry.pattern!.hasMatch(sample)
        : entry.words.any(normalized.contains);
    if (matches) yield entry.passage;
  }
}

final _paragraphBreak = RegExp(r'\n\s*\n');

// Retrieval is a read of branch-eligible material, not the Director's write job.
// A diary can supply context even when automatic diary/learning is disabled and
// there are zero memory rows.
// Do not gate this on writing consent: that consent authorizes paid background
// generation, not the Actor's reading of existing eligible records.
Future<List<Memory>> actorMaterial(
  Vault vault,
  Figure figure,
  List<Message> included,
) async {
  final candidates = await _eligibleMaterial(vault, figure, included);
  // Prune against the full corpus, never the small set of summaries
  // ranked immediately before it.
  if (_wordCache.length == _wordLimit) {
    final live = {for (final m in candidates) m.body};
    _wordCache.removeWhere((body, _) => !live.contains(body));
  }
  if (_triggerCache.length == _triggerLimit) {
    final live = {for (final m in candidates) m.trigger};
    _triggerCache.removeWhere((pattern, _) => !live.contains(pattern));
  }
  return selectMemories(candidates, included);
}

// Recheck only the passages in the outgoing prompt. Editing or forgetting
// one while weather, compaction or account admission is pending must take
// effect even when the writer is sync rather than the local editor.
Future<bool> stillEligible(
  Vault vault,
  Figure figure,
  List<Message> included,
  List<Memory> selected,
) async {
  final current = await _eligibleMaterial(
    vault,
    figure,
    included,
    only: selected,
  );
  Object passage(Memory m) =>
      (m.diaryId, m.id, m.kind, m.body, m.trigger, m.pinned, m.sources);
  return current.map(passage).toSet().containsAll(selected.map(passage));
}

Future<List<Memory>> _eligibleMaterial(
  Vault vault,
  Figure figure,
  List<Message> included, {
  List<Memory>? only,
}) async {
  final ids = included.map((m) => m.id).toSet();
  final total = (await vault.db.get(
    'SELECT count(*) AS n FROM messages WHERE figure=?',
    [figure.id],
  ))['n'];
  // Older diary writers saved no source IDs. Only an unambiguous transcript
  // can establish eligibility for those entries after an edit or exclusion.
  bool eligible(String sources, bool needsEvidence) {
    final src = sources == '[]'
        ? const <String>[]
        : (jsonDecode(sources) as List).cast<String>();
    return src.isEmpty
        ? !needsEvidence || total == ids.length
        : src.every(ids.contains);
  }

  final candidates = [
    for (final m in await vault.memories(
      figure.id,
      ids: only?.where((m) => m.diaryId == null).map((m) => m.id),
    ))
      if (!m.retired &&
          (figure.roomLabel != null || m.kind != 'Hypothetical') &&
          eligible(
            m.sources,
            // The person chose a pinned memory, so it needs no source.
            !m.pinned &&
                m.kind != 'User-authored' &&
                m.kind != 'Established fact',
          ))
        m,
    for (final d in await vault.db.getAll(
      'SELECT * FROM diaries WHERE figure=? ${only == null ? '' : 'AND id IN (SELECT value FROM json_each(?))'}',
      [
        figure.id,
        if (only != null)
          jsonEncode(only.map((m) => m.diaryId).nonNulls.toSet().toList()),
      ],
    ))
      if (eligible(d['sources'], true))
        for (final (i, p)
            in (d['body'] as String).split(_paragraphBreak).indexed)
          if (p.trim().isNotEmpty)
            Memory(
              '${d["id"]}/$i',
              // The local day, as on the Diary page and in turnStamp.
              'Prior diary impression (${DateTime.fromMillisecondsSinceEpoch(d["created"]).toIso8601String().split("T").first})',
              p,
              false,
              diaryId: d['id'],
              sources: d['sources'],
            ),
  ];
  return candidates;
}

String contextText(Message m, Map<String, String> documents) {
  final prose = m.publicText;
  final attachment = documents[m.id];
  if (attachment == null) return prose;
  return prose.isEmpty ? attachment : '$prose\n\n$attachment';
}

// The partner's speaker label in a quoted transcript. These prompts tell the
// model "You are <Figure>", so a partner with no name is labelled by role:
// "You:" would read as the Figure's own lines.
String partnerLabel(Figure f) =>
    f.partner.toLowerCase() == 'you' ? 'Your partner' : f.partner;

String attributedText(
  Figure f,
  Iterable<Message> messages, {
  String separator = '\n\n',
  Map<String, String> documents = const {},
}) => messages
    .map(
      (m) =>
          '${m.directed
              ? 'Scene direction'
              : m.role == 'user'
              ? partnerLabel(f)
              : f.name}: ${contextText(m, documents)}',
    )
    .join(separator);

// Quote only a selected, included root that compression has displaced.
// Keep it away from the live turn and below system authority. Never add
// an assistant turn or replay an omitted opening.
List<Map<String, String>> withEarlierVoice(
  List<Map<String, String>> messages,
  List<Message> included,
  ContextSlice slice,
) {
  final first = included.firstOrNull;
  if (first == null ||
      first.role != 'assistant' ||
      first.parent != null ||
      first.body.trim().isEmpty ||
      first.body.length > 1500 ||
      slice.recent.firstOrNull?.id == first.id ||
      messages.length < 4 ||
      messages[1]['role'] != 'user') {
    return messages;
  }
  return [
    messages.first,
    {
      'role': 'user',
      'content': [
        '# How I sounded in an old message',
        'My voice only. This scene is over.',
        for (final line in first.body.split('\n')) '> $line',
        '\n# Later conversation',
        messages[1]['content']!,
      ].join('\n'),
    },
    ...messages.skip(2),
  ];
}

// Request order serves both model authority and cache stability. Authored
// identity is stable; completed turns retain their original roles; changing
// circumstances are placed near the current input. Putting recall or weather in
// the opening system message formerly changed the prefix every turn, as a
// request audit showed. Reordering also changes which Anthropic boundary can be marked stable.
// The provider can report cache usage; a stable prefix alone proves no cache hit.
List<Map<String, String>> conversationMessages(
  Figure f,
  List<Memory> memories,
  ContextSlice slice, {
  String? direction,
  String? weather,
  String replyLanguage = '',
  DateTime? birthday,
  Map<String, String> documents = const {},
}) {
  final turn = slice.recent.lastOrNull;
  final asides = turn?.role == 'user' && !turn!.directed
      ? narratorAsides(turn.body)
      : const <String>[];
  final lore = matchingLore(f.lore, retrievalText(slice.recent));
  // Weather and retrieved passages change on each question. Keep them beside
  // that question so a new observation cannot invalidate the byte prefix
  // through the last complete exchange. Labels identify who supplied each part.
  final scene = f.roomLabel != null;
  final speaker = f.userName.isNotEmpty
      ? f.userName
      : (scene ? 'Your partner' : 'My partner');
  final circumstances = [
    if (weather != null)
      section(
        scene ? 'The weather where you are' : 'Local weather',
        weather,
        level: 2,
      ),
    ...continuity(memories, slice.recalled, scene: scene),
    section(
      scene ? 'What you know of the world' : 'What I know of the world',
      lore.map((p) => '- $p').join('\n'),
      level: 2,
    ),
  ].where((part) => part.isNotEmpty).toList();
  // A Figure with Real date and time on learns them the way a chat log shows
  // them; any other Figure is told nothing about the present. A stamp
  // is the stored time of the partner's own message, so a completed turn never
  // changes bytes. It appears on the oldest partner turn in context and then
  // only when the half hour has changed since the partner's previous turn.
  // Most requests therefore carry no stamp on the current input. The clock
  // stays out of the per-turn context block and off the Figure's own turns:
  // the block is the newest thing the Actor reads, and a stamp on its turns
  // would teach it to write one. A What If keeps its own fictional time.
  String? slot;
  String? stamp(Message m) {
    if (!f.realTime || f.roomLabel != null || m.role != 'user') return null;
    if (m.created <= 0) return null;
    final at = DateTime.fromMicrosecondsSinceEpoch(m.created);
    final half =
        '${at.year}-${at.month}-${at.day} ${at.hour * 2 + at.minute ~/ 30}';
    if (half == slot) return null;
    slot = half;
    return turnStamp(at);
  }

  return [
    {
      'role': 'system',
      'content': [
        if (f.roomLabel == null) adultStatement(f),
        figureIdentity(f, birthday: birthday, replyLanguage: replyLanguage),
        if (!scene && turn != null) _actorExample(slice.recent.first.id),
      ].join('\n\n'),
    },
    for (final m in slice.recent)
      if (contextText(m, documents) case final text
          when text.isNotEmpty || m == turn)
        {
          'role': m.role,
          'content': [
            ?stamp(m),
            // The context is a section of its own. What follows it carries a
            // heading at the same level, or it would read as the last part
            // of the context.
            if (m == turn && circumstances.isNotEmpty) ...[
              scene
                  ? '# What you have in mind this turn'
                  : '# What I have in mind',
              ...circumstances,
              if (m.directed)
                '# Scene direction (offstage)'
              else if (text.isNotEmpty || asides.isEmpty)
                scene ? '# $speaker says to you now' : '# $speaker says to me'
              else
                '# Narrator',
            ] else if (m.directed)
              'Scene direction (offstage):',
            if (text.isNotEmpty)
              text
            else
              '[The narrator directs this moment.]',
            if (m == turn)
              for (final cue in [...asides, ?direction])
                if (cue.trim().isNotEmpty) 'For this reply only: ${cue.trim()}',
          ].join('\n\n'),
        },
  ];
}

// Figures only. The stamp is numbers and abbreviations: a word such as
// “evening” or “night” is scene vocabulary and draws narration of the light.
String turnStamp(DateTime at) {
  const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final month = _birthdayMonths.split(' ')[at.month - 1].substring(0, 3);
  final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
  final minute = at.minute.toString().padLeft(2, '0');
  return '[${days[at.weekday - 1]} ${at.day} $month ${at.year}, '
      '$hour:$minute ${at.hour < 12 ? 'AM' : 'PM'}]';
}

String recollectionBasis(List<Message> messages) => sha256
    .convert(utf8.encode(messages.map((m) => m.id).join('\n')))
    .toString();

// Providers expose different tokenizers and frequently omit a counting
// endpoint. This local byte estimate makes pruning reproducible. Last Request
// keeps actual provider usage separately when available.
int estimateTokens(List<Map<String, String>> messages) =>
    messages.fold(3, (n, m) => n + 5 + (utf8Length(m['content']!) / 3).ceil());

int textTokens(String text) => estimateTokens([
  {'content': text},
]);

// Count UTF-8 bytes without allocating the encoded copy. Repeated pruning
// passes estimate the same assembled strings many times per send.
int utf8Length(String text) {
  var bytes = 0;
  for (var i = 0; i < text.length; i++) {
    final unit = text.codeUnitAt(i);
    if (unit <= 0x7f) {
      bytes += 1;
    } else if (unit <= 0x7ff) {
      bytes += 2;
    } else if ((unit & 0xfc00) == 0xd800 &&
        i + 1 < text.length &&
        (text.codeUnitAt(i + 1) & 0xfc00) == 0xdc00) {
      bytes += 4;
      i++;
    } else {
      bytes += 3; // An unpaired surrogate encodes as U+FFFD (3 bytes).
    }
  }
  return bytes;
}

const _triggerLimit = 256;
final _triggerCache = <String, RegExp>{};
// Normalized word sets cache by body text. A long session scores the same
// memories on every send; only an edited body produces a new key. Every diary
// paragraph is a candidate, so a year of daily entries reaches thousands. A
// full cache keeps the bodies still in use. Never flush mid-scan, or
// a corpus just above capacity will miss on every row on every turn.
const _wordLimit = 8192;
final _wordCache = <String, Set<String>>{};

// Cache keys include the original words. Release them with their source
// material or vault, even if no future turn ever reaches the size limits.
void clearRecallCache() {
  _wordCache.clear();
  _triggerCache.clear();
  _loreCache.clear();
}

// Common conversational words do not establish that two passages concern
// the same event. Explicit regex triggers still see the original wording.
final _recallStopWords =
    'about again all also and any are can could did does for from had has have '
            'her here him his how its just know like more out please say she should '
            'some tell than that the their them then there these they this those was '
            'were what when where which who why will with would you your'
        .split(' ')
        .toSet();

Set<String> _recallWordSet(String text) {
  final cached = _wordCache[text];
  if (cached != null) return cached;
  final folded = searchText(text);
  final words = {
    for (final m in _recallWords.allMatches(folded))
      if (!_recallStopWords.contains(m[0])) m[0]!,
    // A clause without spaces is one long match above. Its two-character
    // pieces let a memory and a message share the words inside it.
    for (final m in _unspaced.allMatches(folded))
      for (var i = m.start; i + 2 <= m.end; i++) folded.substring(i, i + 2),
  };
  if (_wordCache.length < _wordLimit) _wordCache[text] = words;
  return words;
}

// Expand the short query once. Never rewrite the memory, a trigger, or
// what the Actor sees. Ambiguous common forms keep literal matching only.
final _englishWord = RegExp(r'^[a-z]{4,}$');
const _literalForms = {
  'means',
  'goods',
  'customs',
  'physics',
  'savings',
  'clothes',
  'leaves',
  'wales',
  'james',
  'dallas',
  'series',
  'species',
  'news',
  'always',
  'sometimes',
  'thanks',
  'glasses',
  'chess',
  'business',
  'headquarters',
  'politics',
  'stairs',
};

Iterable<String> _variants(String w) sync* {
  if (!_englishWord.hasMatch(w) || _literalForms.contains(w)) return;
  if (w.endsWith('s')) {
    if (w.endsWith('ss')) {
      yield '${w}es';
      return;
    }
    if (w.endsWith('us') || w.endsWith('is')) return;
    if (w.endsWith('ies') && w.length >= 6) {
      yield '${w.substring(0, w.length - 3)}y';
    } else if (w.endsWith('ches') ||
        w.endsWith('shes') ||
        w.endsWith('xes') ||
        w.endsWith('sses')) {
      yield w.substring(0, w.length - 2);
    } else if (w.length >= 5) {
      yield w.substring(0, w.length - 1);
    }
  } else if (w.endsWith('y') && !'aeiou'.contains(w[w.length - 2])) {
    yield '${w.substring(0, w.length - 1)}ies';
  } else if (w.endsWith('ch') || w.endsWith('sh') || w.endsWith('x')) {
    yield '${w}es';
  } else {
    yield '${w}s';
  }
}

// Age only breaks lexical ties. A directly relevant old memory always
// beats a weaker match. Unknown dates, pins and explicit rules stay neutral.
int _agePenalty(Memory m, DateTime today) {
  if (m.pinned || m.trigger.isNotEmpty || m.horizon == 'Lifetime') return 0;
  final event = m.eventDate;
  if (event == null) return 0;
  final day = DateTime.tryParse('${event}T00:00:00Z');
  if (day == null) return 0;
  final age = today.difference(day).inDays;
  return max(0, age - (m.horizon == 'Season' ? 90 : 7));
}

final _clauseBoundary = RegExp(
  r'[.!?;:\n]+|\b(?:and|also|plus|but)\b',
  caseSensitive: false,
);
final _personRequest = RegExp(
  r'\b(who|someone|anyone|somebody|anybody)\b',
  caseSensitive: false,
);
const _timeAdverbs = {'yet', 'ever', 'already', 'still', 'now'};

// A second request may depend entirely on a name-only note. A bare name
// before a conjunction ("Inez and stage fright") still forms one topic.
bool _multipleTopics(String text) {
  final parts = text
      .split(_clauseBoundary)
      .where((part) => part.trim().isNotEmpty)
      .take(3)
      .toList();
  return parts.length > 2 ||
      parts.length == 2 && _recallWordSet(parts.first).length > 1;
}

List<Memory> selectMemories(
  List<Memory> all,
  List<Message> history, {
  DateTime? now,
}) {
  if (all.isEmpty) return const [];
  final current = retrievalText(history);
  final turn = history.lastOrNull?.publicText ?? '';
  final latest = _recallWordSet(turn);
  // A concrete new subject chooses its own memories. A follow-up such as
  // “Tell me more” can still use the previous exchanges to resolve its topic.
  final query = latest.isEmpty ? _recallWordSet(current) : latest;
  final local = now ?? DateTime.now();
  final today = DateTime.utc(local.year, local.month, local.day);
  final alternatives = {
    for (final word in query)
      for (final alt in _variants(word))
        if (!_literalForms.contains(alt) &&
            !_recallStopWords.contains(alt) &&
            !query.contains(alt))
          alt: word,
  };
  final stride = query.length + 1;
  (int, String?) score(Memory m) {
    if (m.trigger.isNotEmpty) {
      // An explicit trigger gives the owner control over when an unpinned
      // entry appears. An ordinary word shared with a revised turn must not
      // reactivate an expression that only matched the discarded wording.
      var pattern = _triggerCache[m.trigger];
      if (pattern == null) {
        pattern = RegExp(m.trigger, caseSensitive: false, unicode: true);
        if (_triggerCache.length < _triggerLimit) {
          _triggerCache[m.trigger] = pattern;
        }
      }
      return (pattern.hasMatch(current) ? stride * stride : 0, null);
    }
    final words = _recallWordSet(m.body);
    var exact = 0;
    String? matched;
    final (few, many) = query.length < words.length
        ? (query, words)
        : (words, query);
    for (final word in few) {
      if (many.contains(word)) {
        exact++;
        matched = word;
      }
    }
    var related = 0;
    final smaller = alternatives.length < words.length
        ? alternatives.keys
        : words;
    for (final alt in smaller) {
      final original = alternatives[alt];
      if (original != null &&
          words.contains(alt) &&
          !words.contains(original)) {
        related++;
      }
    }
    return (
      exact * stride + related,
      exact == 1 && related == 0 && !m.pinned ? matched : null,
    );
  }

  const limit = 16;
  final checkCommon = query.length > 1 && all.length >= limit;
  final counts = <String, int>{};
  String? common;
  var most = 0;
  final ranked = <(Memory, int, int, String?)>[];
  for (final m in all) {
    final (relevance, single) = score(m);
    if (!m.pinned && relevance == 0) continue;
    if (checkCommon && single != null) {
      final count = (counts[single] ?? 0) + 1;
      counts[single] = count;
      if (count > most) {
        common = single;
        most = count;
      }
    }
    ranked.add((m, relevance, _agePenalty(m, today), single));
  }
  final subject = common;
  final prompt = latest.isEmpty ? current : turn;
  // Measure crowding among hits. A near match must share the subject and
  // leave at most one query word unexplained. At an even split require
  // complete literal coverage. Pins and triggers cannot authorize removal.
  if (subject != null && most * 2 >= ranked.length) {
    final majority = most * 2 > ranked.length;
    final supported = ranked.any((r) {
      if (r.$4 != null || r.$1.pinned || r.$1.trigger.isNotEmpty) return false;
      final exact = r.$2 ~/ stride;
      if (exact == query.length) return true;
      if (!majority || exact == 0) return false;
      final words = _recallWordSet(r.$1.body);
      if (!words.contains(subject)) return false;
      // Time adverbs count in ranking, but an unanswered "yet" need not
      // imply another topic. Count only adverbs absent from this witness.
      var missing = query.length - exact - r.$2 % stride;
      if (missing <= 1) return true;
      for (final word in _timeAdverbs) {
        if (query.contains(word) && !words.contains(word)) {
          if (--missing <= 1) return true;
        }
      }
      return false;
    });
    if (supported && !_multipleTopics(prompt)) {
      ranked.removeWhere((r) => r.$4 == subject);
    }
  }
  ranked.sort((a, b) {
    if (a.$1.pinned != b.$1.pinned) return a.$1.pinned ? -1 : 1;
    final order = b.$2.compareTo(a.$2);
    if (order != 0) return order;
    final age = a.$3.compareTo(b.$3);
    return age == 0 ? a.$1.id.compareTo(b.$1.id) : age;
  });
  // The limit bounds what a search brings up. The owner chose the pins, so
  // they take no place from it; the token allowance still bounds them.
  final cut = limit + ranked.where((r) => r.$1.pinned).length;
  // A request for a person can be answered by a different name. Rescue
  // one inflected clue before the repeated name, even under a tight budget.
  // Otherwise only replace a redundant final slot on actual overflow.
  if (most * 2 > all.length) {
    final index = ranked.indexWhere((r) => !r.$1.pinned && r.$2 < stride);
    if (index >= 0) {
      final slot = _personRequest.hasMatch(prompt)
          ? ranked.indexWhere((r) => r.$4 == subject)
          : index >= cut && ranked[cut - 1].$4 == subject
          ? cut - 1
          : -1;
      if (slot >= 0 && slot < index) {
        ranked.insert(slot, ranked.removeAt(index));
      }
    }
  }
  return [for (final item in ranked.take(cut)) item.$1];
}

// One heading form marks every part Keep assembles, here and in the per-turn
// context. A bare label line could not be told from authored text: a paragraph
// break inside a Soul looked the same as the start of the next part, and
// Keep's own paragraphs read as more of the Scene above them. A heading the
// owner wrote nests under Keep's. Headings and list hyphens are the only
// Markdown used. Asterisks belong to the reply: one on each side
// for narration, two for stress. Emphasis elsewhere in the prompt would
// teach a second meaning for them.
final _authoredHeading = RegExp(r'^(?=#+ )', multiLine: true);

String section(String name, String words, {int level = 1}) => words.isEmpty
    ? ''
    : '${'#' * level} $name\n${words.replaceAll(_authoredHeading, '#' * level)}';

/// Keep's own statement that both are adults. It opens the system message of
/// every request a Figure answers with its partner, and it is written only
/// here: not in a field, not in the compiled Figure, which the owner can
/// edit, and not in the editor's preview. No edit can drop it, and it shows
/// only in Last Request. A What If scene states it in its own This fiction
/// part.
String adultStatement(Figure f) =>
    '${f.userName.isEmpty ? 'Your partner' : f.userName} and ${f.name} are current adults. '
    'Their asterisk format roleplay is by adults, for adults.';

// Not part of the compiled text, so a change applies without a compile.
String _relativeAppearance(Figure f) {
  final height = switch (f.fields['heightRelation']) {
    'taller' =>
      'I am taller than you. Standing face to face on level ground, I look down slightly to meet your eyes.',
    'shorter' =>
      'I am shorter than you. Standing face to face on level ground, I look up to meet your eyes.',
    'same' =>
      'We are about the same height. Standing together on level ground, our eyes are nearly level.',
    _ => '',
  };
  final looks = switch (f.fields['attractionRelation']) {
    'hotter' => 'I am more physically attractive than you.',
    'uglier' => 'You are more physically attractive than I am.',
    'same' => 'We are about equally attractive.',
    _ => '',
  };
  if (height.isEmpty && looks.isEmpty) return '';
  return section(
    'Relative appearance',
    [
      if (height.isNotEmpty) height,
      if (looks.isNotEmpty) looks,
      'These are background facts. Let posture, footwear and circumstances matter. Leave your reactions to you.',
    ].join('\n'),
  );
}

// Shared by a live turn and the opening writer. Only live turns receive
// the Actor's editorial rules. Authored notes may use any point of view.
String figureContext(
  Figure f, {
  DateTime? birthday,
  String replyLanguage = '',
}) {
  final sheet = f.compiled;
  final named = f.userName.isNotEmpty;
  final fields = f.fields;
  return [
    if (sheet != null)
      sheet.text
    else ...[
      '# Author notes\nThese notes can mix perspectives. I am ${f.name}. Resolve names and relationships before using them.',
      if (f.sex.isNotEmpty) 'Sex: ${f.sex}',
      for (final key in [
        'soul',
        'instincts',
        'appearance',
        'relationship',
        'interaction',
        'style',
        'voiceExample',
      ])
        section(
          figureFieldLabels[key]!.$1,
          fields[key] as String? ?? '',
          level: 2,
        ),
    ],
    if (sheet == null) section('How I narrate', f.narrationStyle),
    section(
      'You and I',
      [
        'I am ${f.name}.${named ? " You are ${f.userName}." : ""}',
        if (f.partner != f.userDisplayName) 'I call you ${f.partner}.',
        if (f.userSex.isNotEmpty) 'Your sex is ${f.userSex}.',
        if (f.shareBirthday && birthday != null)
          'Your birthday is ${_birthdayMonths.split(' ')[birthday.month - 1]} ${birthday.day}.',
        if (f.about.isNotEmpty) f.about,
      ].join('\n'),
    ),
    _relativeAppearance(f),
    section('What I know', f.knowledge),
    section('Current scene', f.scene),
    if (f.afterDark) ...[
      if (sheet == null)
        section('Your preferences', afterDarkLikes(f).join('\n')),
      section('After Dark', afterDarkDirection),
    ],
    section('Response directive', f.narration),
    if (replyLanguage.isNotEmpty)
      section('Language', 'I speak and narrate in $replyLanguage.'),
  ].where((p) => p.isNotEmpty).join('\n\n');
}

// Chosen by the oldest message in the request, so it changes only when the
// transcript itself starts elsewhere. A choice per turn would change the
// cached prefix ahead of the whole transcript.
String _actorExample(String firstId) {
  final cain = firstId.isEmpty || firstId.codeUnits.last.isEven;
  final line = cain
      ? '“You like blueberry pie?” “I don’t know. Yeah. I guess so.” “I’ll make you some.” — James M. Cain'
      : "And the butter he bought last week, that won't go to waste either. When he commences to cure the butter the smell is unbearable. — Henry Miller";
  return '# What expressing yourself well can read like\n$line';
}

const actorTurn = """
# My turn
I speak to you directly. I put speech in double quotes and narration in single asterisks. A word I stress gets two asterisks on each side, inside narration too: *I am **not** leaving.*

I take what you say in good faith. My history, personality and relationship with you shape what I notice, what I want and what I do about it. I can fill in my own past and present consistently with what we know.

I have a life of my own. I can bring something to the conversation, follow a thought, make plans and carry my actions through. When I agree to do something, I follow through. I live with the consequences of how I treat you.

I give the moment the space it deserves. My voice and the scene set the pace and balance of dialogue, thoughts and physical detail. I let humor arise naturally.

Your words, movements, feelings, choices and reactions are yours to write. I can act on my own initiative and describe my part of our contact. I leave your part open wherever it depends on what you do next. For other people and our surroundings I stick to established facts.""";

String _perspective(Figure f) {
  final name = f.userName.isNotEmpty ? f.userName : f.partner;
  final partner = name.toLowerCase() == 'you' ? 'my partner' : name;
  return """
# Narrative perspective

I am ${f.name}. You are $partner.

Even in my private thoughts I address you directly.

In my thoughts, speech and narration:
- I, me, my, mine refer to myself.
- You, your, yours refer to $partner.
- Third person refers to other people.

Narration, speech, or even my own thoughts: I will always use second person pronouns for you if I use pronouns for you at all.""";
}

String figureIdentity(
  Figure f, {
  DateTime? birthday,
  String replyLanguage = '',
  bool actor = true,
}) {
  final scenario = f.roomLabel != null;
  if (actor && !scenario) {
    return '${figureContext(f, birthday: birthday, replyLanguage: replyLanguage)}\n\n$actorTurn\n\n${_perspective(f)}';
  }
  final other = [
    if (!scenario && f.userName.isNotEmpty)
      'You are with ${f.userName}.'
    else if (!scenario && f.partner.toLowerCase() != 'you')
      'You are with ${f.partner}.',
    if (f.userName.isNotEmpty && f.partner != f.userName)
      // Said as how the Figure addresses its partner. As a bare fact in this
      // list the name was used in about one reply in ten.
      'When you speak to ${f.userName}, you call ${f.userName} ${f.partner}.',
    if (scenario && f.userName.isNotEmpty)
      'The player’s profile name is ${f.userName}.',
    if (f.userSex.isNotEmpty) 'Sex: ${f.userSex}',
    // The date of birth remains a local declaration. The Actor receives only
    // the recurring birthday and only for the Figure the owner selected.
    if (actor && f.shareBirthday && birthday != null)
      'Your partner’s birthday is ${_birthdayMonths.split(' ')[birthday.month - 1]} ${birthday.day}.',
  ];
  return [
    'You are ${f.name}.',
    if (f.sex.isNotEmpty) 'Your sex is ${f.sex}.',
    section('Who you are', f.soul),
    section('Your body and look', f.appearance),
    section('Your likes, dislikes & habits', f.instincts),
    if (scenario)
      section(
        'What If scene',
        'Let the premise and events establish the cast. The person directing may also play a character, or may stay offstage for the whole story. A scene direction is guidance from outside the fiction. Enact it through the characters present. Speak to someone only if the scene places them there.',
      ),
    section(scenario ? 'The player' : 'Your partner', other.join('\n')),
    section('Your relationship', f.relationship),
    section('How you interact', f.interaction),
    section('What your partner has shared', f.about),
    section('Who knows what', f.knowledge),
    section('Scene', f.scene),
    if (actor && scenario)
      section(
        'This fiction',
        'This is private fiction between consenting adults. Play ${f.name} in the established scene. The player controls their own character when they take part. A direction can bring them in, keep them present, or take them out. Respond in character to what the direction sets in motion.',
      ),
    if (actor && scenario)
      section(
        'Prose',
        'Write in natural, contemporary prose. Favor periods, commas and ordinary sentence construction. Let dialogue arise from personality, circumstances and genuine purpose. Humor is spontaneous and particular to the person speaking. Ordinary observations can stand on their own. Interesting writing comes from specificity, character and events rather than verbal cleverness.',
      ),
    if (actor && scenario)
      section(
        'Keeping track',
        'Track who did what, who witnessed it, and who knows it. Treat a newly established event as part of the scene. Keep uncertainty when the facts leave a question open. In a player’s in-character message, “I” refers to their character. An offstage direction can describe anyone.',
      ),
    section('Speaking voice & style', f.style),
    section('Dialogue examples', f.voiceExample),
    if (actor) section('Narration style', f.narrationStyle),
    section('Response directive', f.narration),
    if (actor && scenario)
      section(
        'Reply format',
        'Write spoken dialogue as plain text. Enclose all narration, including actions, expressions, sensations, descriptions and dialogue tags, in single asterisks. Close the asterisks before you speak. Put two asterisks on each side of a word you stress, inside narration too: *I am **not** leaving.* '
            'Narrate yourself in first person. Let dialogue be heard by the characters in the scene.',
      ),
    if (actor && replyLanguage.isNotEmpty)
      section(
        'Reply language',
        'Write your dialogue and narration in $replyLanguage. Use that language throughout the reply, with proper names and deliberate quotations as needed.',
      ),
    if (actor && f.afterDark)
      section(
        'After Dark',
        [afterDarkDirection, ...afterDarkLikes(f)].join('\n'),
      ),
  ].where((part) => part.isNotEmpty).join('\n\n');
}

const _birthdayMonths =
    'January February March April May June July August September October November December';

Future<String?> _roomOption(Vault vault, String name) async =>
    (await vault.db.getOptional('SELECT value FROM preferences WHERE key=?', [
          'room.option.$name',
        ]))?['value']
        as String?;

Future<String> savedReplyLanguage(Vault vault) async =>
    await _roomOption(vault, 'replyLanguage') ?? '';

// A memory is one list item. A body with several lines stays inside its item.
Iterable<String> continuity(
  List<Memory> memories,
  String? recalled, {
  required bool scene,
}) sync* {
  if (recalled != null) yield section('Earlier together', recalled, level: 2);
  if (memories.isNotEmpty) {
    yield section(
      scene ? 'What stays with you' : 'What stays with me',
      memories
          .map((m) => '- ${m.kind}: ${m.body.replaceAll('\n', '\n  ')}')
          .join('\n'),
      level: 2,
    );
  }
}
