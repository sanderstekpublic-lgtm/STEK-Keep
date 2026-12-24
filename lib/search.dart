import 'dart:math';
import 'recollection.dart' show searchText;

// Search Keep, Help and Settings each hold their own list and ask the same
// question of it: which of these does the owner mean? One answer lives here.
// It reads short lists that are already in memory on every key press, so there
// is no index to keep in step with rooms that come and go, and nothing about a
// search is stored or sent.
//
// Words match from their start. A match inside a word is what made "mic" find
// "dynamic". The conversation's own search and the choice of memories for a
// reply do not use any of this.

final _words = RegExp(r'[\p{L}\p{N}]+', unicode: true);
// Written without spaces, so a name can only be found from inside.
final _unspaced = RegExp(
  r'[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]',
  unicode: true,
);
final _apostrophes = RegExp('[’\']');

List<String> _tokens(String text) => [
  for (final m in _words.allMatches(
    searchText(text).replaceAll(_apostrophes, ''),
  ))
    m[0]!,
];

/// One thing a search can find.
class Findable<T> {
  final T item;

  /// Whether this is about the owner and not about a Figure. "my name" is not
  /// the Figure's name.
  final bool mine;

  /// The sentences of [body], for the one that answers.
  final List<String> sentences;
  final List<String> _name, _path;
  final List<List<String>> _also, _body;
  final String _phrase;
  final Set<String> _others;

  /// [also] holds the everyday words and phrases for this one thing, with `|`
  /// between them (search_words.dart). [path] says where it is.
  Findable(
    T item, {
    required String name,
    String also = '',
    String path = '',
    String body = '',
    bool mine = false,
  }) : this._(
         item,
         _tokens(name),
         [
           for (final phrase in also.split('|'))
             if (_tokens(phrase) case final words when words.isNotEmpty) words,
         ],
         _tokens(path),
         body.isEmpty ? const [] : body.split(_sentenceEnd),
         mine,
         {for (final phrase in also.split('|')) searchText(phrase.trim())},
       );
  Findable._(
    this.item,
    this._name,
    this._also,
    this._path,
    this.sentences,
    this.mine,
    this._others,
  ) : _phrase = _name.join(' '),
      _body = [for (final s in sentences) _tokens(s)];

  static final _sentenceEnd = RegExp(r'(?<=[.?!])\s+|\n+');
}

/// Something found. [named] means its name or an everyday word for it holds
/// every word that was typed, and not only its text or its place. [sentence]
/// is the one of [Findable.sentences] that holds most of them.
typedef Found<T> = ({T item, double score, bool named, String? sentence});

/// What a search found, best first. [corrected] is the text that was searched
/// for instead, when what was typed found nothing. It is always shown, so
/// nobody opens a result for a word they did not write.
typedef Finds<T> = ({List<Found<T>> found, String? corrected});

// How well one typed word fits one word of a list. The rest of a word may
// still be on its way, so a beginning counts for less than the whole.
const _whole = 1.0, _inflected = .9, _start = .7;

double _fit(String typed, String word) {
  if (typed == word) return _whole;
  if (_sameStem(typed, word) || _sameStem(word, typed)) return _inflected;
  if (word.startsWith(typed)) return _start;
  return _unspaced.hasMatch(typed) && word.contains(typed) ? _start : 0;
}

// profile and profiles, memory and memories, edit and editing, delete and
// deleting. The other word has to exist, so no ending is cut off blindly.
bool _sameStem(String longer, String word) {
  if (word.length < 3 || longer.length <= word.length) return false;
  final last = word.length - 1;
  if (longer.startsWith(word)) {
    return const {
      's',
      'es',
      'ed',
      'ing',
    }.contains(longer.substring(word.length));
  }
  return longer.startsWith(word.substring(0, last)) &&
      (word.endsWith('y') && longer.substring(last) == 'ies' ||
          word.endsWith('e') && longer.substring(last) == 'ing');
}

double _best(String typed, List<String> words) {
  var best = 0.0;
  for (final word in words) {
    best = max(best, _fit(typed, word));
  }
  return best;
}

// Words that say who, not what. They never rule a result out, and they are
// never thrown away either: with them, what is about the owner comes first.
const _own = {'my', 'mine', 'me', 'myself'};

Found<T>? _score<T>(
  Findable<T> f,
  String typed,
  List<String> words,
  Set<String> optional,
) {
  final own = words.any(_own.contains);
  final phrase = words.join(' ');
  final asked = [
    for (final w in words)
      if (!_own.contains(w) && !optional.contains(w)) w,
  ];
  // "me" alone still has to find something.
  final needed = asked.isEmpty ? words : asked;
  // Words of one everyday phrase belong together. Taken from two phrases of
  // the same control they mean something nobody said about it: "delete chat"
  // and "start this figure over" are not "delete figure".
  var sum = 0.0;
  var named = false;
  for (final also in [const <String>[], ...f._also]) {
    var total = 0.0;
    var all = true;
    for (final w in needed) {
      var best = max(_best(w, f._name) * 12, _best(w, also) * 10);
      if (best == 0) {
        all = false;
        best = max(
          _best(w, f._path) * 5,
          [for (final s in f._body) _best(w, s) * 2].fold(0.0, max),
        );
      }
      if (best == 0) {
        total = 0;
        break;
      }
      total += best;
    }
    if (total > 0 && (all && !named || all == named && total > sum)) {
      (sum, named) = (total, all);
    }
  }
  if (sum == 0) return null;
  var score = sum / needed.length * 10;
  final name = f._phrase;
  if (name == phrase || name == needed.join(' ')) {
    score += name == phrase ? 1000 : 700;
  } else if (f._others.contains(typed) ||
      f._also.any((p) => p.join(' ') == phrase)) {
    score += 900;
  } else if (f._also.any((p) => p.join(' ') == needed.join(' '))) {
    score += 600;
  } else if (name.startsWith(phrase)) {
    score += 60;
  } else if (f._also.any((p) => p.join(' ').startsWith(phrase))) {
    score += 5;
  }
  if (named) {
    score += 200;
    // Of two names with the word in them, the shorter one is about it.
    if (f._name.isNotEmpty) {
      score +=
          20 *
          needed.where((w) => _best(w, f._name) > 0).length /
          max(f._name.length, needed.length);
    }
  }
  if (own && f.mine) score += 150;
  int? at;
  var most = 0.0;
  for (final (i, s) in f._body.indexed) {
    final fit = needed.fold(0.0, (n, w) => n + _best(w, s));
    if (fit > most) (most, at) = (fit, i);
  }
  // Words that stand together say more than the same words pages apart.
  if (most >= needed.length * _start) score += 8;
  return (
    item: f.item,
    score: score,
    named: named,
    sentence: at == null ? null : f.sentences[at],
  );
}

List<Found<T>> _rank<T>(
  List<Findable<T>> all,
  String typed,
  List<String> words, [
  Set<String> optional = const {},
]) {
  final found = [
    for (final (i, f) in all.indexed)
      if (_score(f, typed, words, optional) case final hit?) (i, hit),
  ];
  // The list's own order decides a tie. List.sort does not keep it.
  found.sort((a, b) {
    final order = b.$2.score.compareTo(a.$2.score);
    return order != 0 ? order : a.$1.compareTo(b.$1);
  });
  return [for (final (_, hit) in found) hit];
}

// What people type in front of the thing itself. "delete", "undo", "off",
// "what" and "if" are not here: they are the thing itself. "turn off sync" is
// tried as it stands first, and only then as "sync".
final _lead = RegExp(
  r'^(?:(?:how|where) (?:do|can) i |i want to |please )?'
  r'(?:(?:open|change|show|see|find|use|make|set|go to|turn on|turn off) )?(?=.)',
);
const _small = {
  ...{'a', 'an', 'the', 'to', 'of', 'for', 'in', 'with', 'is', 'are', 'it'},
  ...{'i', 'he', 'she', 'him', 'her', 'his', 'them', 'their', 'this', 'that'},
};

/// What [query] means in [all], best first. Without a query everything is
/// there in its own order.
Finds<T> searchFor<T>(List<Findable<T>> all, String query) {
  final typed = searchText(query.trim());
  final words = _tokens(query);
  if (words.isEmpty) {
    // Punctuation alone, such as the end of a shortcut, names nothing.
    return (
      found: typed.isEmpty
          ? [
              for (final f in all)
                (item: f.item, score: 0, named: true, sentence: null),
            ]
          : const [],
      corrected: null,
    );
  }
  final exact = _rank(all, typed, words);
  if (exact.isNotEmpty && exact.first.named) {
    return (found: exact, corrected: null);
  }
  // Nothing carries all of it by name. Try it without the words around it, and
  // keep what the text itself gave: a sentence can still be the answer.
  final phrase = words.join(' ');
  final bare = _tokens(phrase.replaceFirst(_lead, ''));
  final loose = _rank(all, bare.join(' '), bare, _small);
  if (loose.isNotEmpty) {
    final seen = {for (final hit in loose) hit.item};
    return (
      found: loose.first.named || exact.isEmpty
          ? [
              ...loose,
              for (final hit in exact)
                if (!seen.contains(hit.item)) hit,
            ]
          : exact,
      corrected: null,
    );
  }
  if (exact.isNotEmpty) return (found: exact, corrected: null);
  return _corrected(all, bare);
}

/// One slip of the finger, in names and everyday words only. Shorter words
/// are one letter away from too many others.
Finds<T> _corrected<T>(List<Findable<T>> all, List<String> words) {
  final known = {
    for (final f in all) ...[...f._name, for (final p in f._also) ...p],
  };
  for (final (i, word) in words.indexed) {
    if (word.length < 5) continue;
    Finds<T>? best;
    for (final near in known) {
      if (!_oneSlip(word, near)) continue;
      final fixed = [...words]..[i] = near;
      final found = _rank(all, fixed.join(' '), fixed, _small);
      if (found.isNotEmpty &&
          found.first.score > (best?.found.first.score ?? 0)) {
        best = (found: found, corrected: fixed.join(' '));
      }
    }
    if (best != null) return best;
  }
  return (found: const [], corrected: null);
}

/// One letter missing, extra, wrong or changed places with its neighbour.
bool _oneSlip(String a, String b) {
  if ((a.length - b.length).abs() > 1 || a == b) return false;
  var i = 0;
  while (i < a.length && i < b.length && a[i] == b[i]) {
    i++;
  }
  final x = a.substring(i), y = b.substring(i);
  if (x.length > y.length) return x.substring(1) == y;
  if (y.length > x.length) return y.substring(1) == x;
  return x.substring(1) == y.substring(1) ||
      x.length > 1 &&
          x[0] == y[1] &&
          x[1] == y[0] &&
          x.substring(2) == y.substring(2);
}
