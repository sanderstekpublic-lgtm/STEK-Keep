import 'package:yaml/yaml.dart';
import 'reply_rules.dart';
import 'vault.dart';

// The text of one editable Figure export, `Keep Figure.yaml` in the ZIP.
//
// Format 1 (2026-12-05). YAML so a person can read and edit it: every text
// field is either a double-quoted single line or a literal block (`|`) that
// keeps its paragraphs, and `#` comments name each field as the Figure editor
// does. Keep writes every value with an explicit style, so YAML never guesses
// a type. The reader accepts only the keys and types below and names the line
// of anything else. Exports from before format 1 carried a Tavern-style JSON
// card (`Keep Figure.json`); [readLegacyFigureCard] still opens them.
//
//   format: 1
//   name, sex, soul and each authored text field: text
//   replyRules: text in the editor's form, one "match / choice, choice" a line
//   photos: list of {file, kind, name, portrait}; file names an entry in the ZIP
//   route, director, soulModel: {model, endpoint, pin, effort, budget, capacity, temperature}
const figureCardName = 'Keep Figure.yaml';
const legacyFigureCardName = 'Keep Figure.json';
const figureCardFormat = 1;

typedef CardPhoto = ({String file, String kind, String name, bool portrait});

class FigureCard {
  // name, soul and the authored text columns, in the vault's stored form.
  final Map<String, String> text;
  final List<CardPhoto> photos;
  // 'route', 'director' and 'soulModel': ModelSettings fields.
  final Map<String, Map<String, Object?>> models;
  // An extra authored identity some older JSON writers carried.
  final String? portrayal;
  const FigureCard(this.text, this.photos, this.models, {this.portrayal});
}

// Sections group fields for a person reading the file. They are close to the
// Figure editor's sections but not the same: the editor keeps Response
// directive (narration), Key knowledge and the After Dark fields in Identity,
// and its field order differs. The reader finds each field by its key, so
// order is presentation only. Leave it as it is anyway: a new order changes
// every card Keep writes and makes it differ from cards older Keeps wrote.
const _sections = [
  (
    'Identity',
    [
      'name',
      'sex',
      'soul',
      'appearance',
      'heightRelation',
      'attractionRelation',
      'narrationStyle',
      'instincts',
      'relationship',
      'partner',
      'interaction',
    ],
  ),
  ('Voice', ['style', 'voiceExample', 'thoughtVoice', 'replyRules']),
  ('Soul Engine', ['revisionDirection']),
  ('Scene & world', ['scene', 'narration', 'knowledge', 'lore']),
  ('After Dark', afterDarkColumns),
];
const _extraLabels = {
  'sex': 'Sex for the prompt: "male", "female" or ""',
  'replyRules':
      'Reply rules: one per line, match / replacement, another replacement. '
      'Leave the slash last to remove the text. Keep an @presets line first if present.',
};
const _modelLabels = {
  'route': 'Actor (replies) for this Figure',
  'director': 'Director (reflection) for this Figure',
  'soulModel': 'Soul model (compiles this Figure for the Actor)',
};
const _photoKeys = {'file', 'kind', 'name', 'portrait'};
final _textKeys = {for (final (_, keys) in _sections) ...keys};

// Human-editable does not mean lossy. YAML scalar inference, indentation and
// chomping can change an authored prompt without a parse error. Preserve exact
// text (including whitespace and trailing newlines) and keep the editor-style
// reply-rule conversion symmetric with readFigureCard. An apparently cosmetic
// serializer change can otherwise change portrayal after export/reimport.
String writeFigureCard(FigureCard card) {
  final out = StringBuffer()
    ..writeln(
      '# Keep Figure card. Keep reads this file when you import the ZIP it came in.',
    )
    ..writeln(
      '# Multi-line text sits under "|", indented two spaces: keep that indentation.',
    )
    ..writeln('# Single-line text stays inside double quotes.')
    ..writeln('format: $figureCardFormat');
  // A block kept with "|+" owns the blank lines after it, so no separator
  // follows one.
  var separate = true;
  void gap() {
    if (separate) out.writeln();
  }

  for (final (section, all) in _sections) {
    // Omit empty newer fields so earlier readers can still open the card.
    final keys = [
      for (final key in all)
        if (!relationChoices.containsKey(key) &&
                key != 'narrationStyle' &&
                key != 'revisionDirection' &&
                !afterDarkColumns.contains(key) ||
            (card.text[key] ?? '').isNotEmpty)
          key,
    ];
    if (keys.isEmpty) continue;
    gap();
    out.writeln('# ${'=' * 3} $section ${'=' * 3}');
    for (final key in keys) {
      out.writeln('# ${_extraLabels[key] ?? figureFieldLabels[key]!.$1}');
      final value = key == 'replyRules'
          ? replyRulesEditorText(card.text[key] ?? '')
          : card.text[key] ?? '';
      separate = _writeText(out, key, value);
    }
  }
  gap();
  out.writeln('# Album: files in this ZIP. At most one photo is the portrait.');
  if (card.photos.isEmpty) {
    out.writeln('photos: []');
  } else {
    out.writeln('photos:');
    for (final p in card.photos) {
      out
        ..writeln('  - file: ${_quoted(p.file)}')
        ..writeln('    kind: ${_quoted(p.kind)}')
        ..writeln('    name: ${_quoted(p.name)}')
        ..writeln('    portrait: ${p.portrait}');
    }
  }
  for (final role in _modelLabels.keys) {
    final model = card.models[role];
    if (model == null) continue;
    out
      ..writeln()
      ..writeln('# ${_modelLabels[role]}. Credentials stay on each device.')
      ..writeln('$role:');
    for (final MapEntry(:key, :value) in model.entries) {
      out.writeln(
        '  $key: ${value is String ? _quoted(value) : value ?? 'null'}',
      );
    }
  }
  return out.toString();
}

// Writes `key: value` and returns whether a blank line may follow.
bool _writeText(StringBuffer out, String key, String value) {
  if (!value.contains('\n') || !_blockSafe(value)) {
    out.writeln('$key: ${_quoted(value)}');
    return true;
  }
  // Scan only the suffix. A long internal blank stretch otherwise causes
  // an end-anchored repetition to retry from every newline.
  var end = value.length;
  while (end > 0 && value.codeUnitAt(end - 1) == 10) {
    end--;
  }
  final trailing = value.length - end;
  final chomp = switch (trailing) {
    0 => '-',
    1 => '',
    _ => '+',
  };
  // YAML takes the indentation from the first line with content unless told.
  final lines = value.substring(0, end).split('\n');
  final indent = lines.first.trim().isEmpty || lines.first.startsWith(' ')
      ? '2'
      : '';
  out.writeln('$key: |$indent$chomp');
  for (final line in lines) {
    out.writeln(line.isEmpty ? '' : '  $line');
  }
  for (var i = 1; i < trailing; i++) {
    out.writeln();
  }
  return trailing < 2;
}

// A literal block holds any printable text except carriage returns, which a
// YAML reader turns into line feeds.
bool _blockSafe(String s) =>
    s.trim().isNotEmpty && !s.runes.any((c) => c != 0x0a && _escaped(c));

bool _escaped(int c) =>
    c < 0x20 && c != 0x09 ||
    c >= 0x7f && c <= 0x9f ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0xfeff;

String _quoted(String s) {
  final out = StringBuffer('"');
  for (final c in s.runes) {
    out.write(switch (c) {
      0x22 => r'\"',
      0x5c => r'\\',
      0x0a => r'\n',
      0x0d => r'\r',
      0x09 => r'\t',
      _ when _escaped(c) => '\\u${c.toRadixString(16).padLeft(4, '0')}',
      _ => String.fromCharCode(c),
    });
  }
  return (out..write('"')).toString();
}

FigureCard readFigureCard(String source) {
  final YamlNode doc;
  try {
    doc = loadYamlNode(source);
  } on YamlException catch (e) {
    throw FormatException(
      'The Figure card is not valid YAML at line '
      '${(e.span?.start.line ?? 0) + 1}: ${e.message}',
    );
  }
  final top = _map(
    doc,
    'The Figure card',
    allowed: {'format', 'photos', ..._modelLabels.keys, ..._textKeys},
    required: {'format'},
  );
  if (top['format'] case final f
      when f is! YamlScalar || f.value != figureCardFormat) {
    throw _at(f, 'This Figure card format is unsupported. Update Keep.');
  }
  final photos = <CardPhoto>[];
  for (final item in _list(top['photos'], 'photos')) {
    final p = _map(
      item,
      'Each photo',
      allowed: _photoKeys,
      required: _photoKeys,
    );
    photos.add((
      file: _text(p, 'file'),
      kind: _text(p, 'kind'),
      name: _text(p, 'name'),
      portrait: switch (p['portrait']) {
        YamlScalar(:final bool value) => value,
        final node => throw _at(node, '"portrait" needs true or false.'),
      },
    ));
  }
  final text = <String, String>{
    for (final key in _textKeys)
      if (top.containsKey(key)) key: _text(top, key),
  };
  // The vault accepts these three and nothing else. Refuse the card here,
  // by line, not at Save with the database's own error.
  if (top['sex'] case final node?
      when !const {'', 'male', 'female'}.contains(text['sex'])) {
    throw _at(node, '"sex" needs "male", "female" or "".');
  }
  for (final entry in relationChoices.entries) {
    final key = entry.key;
    if (text.containsKey(key) && !entry.value.containsKey(text[key])) {
      throw _at(
        top[key],
        'Invalid $key. Choose one of: ${entry.value.keys.skip(1).join(", ")} or leave empty.',
      );
    }
  }
  if (text['replyRules'] case final rules?) {
    try {
      text['replyRules'] = replyRulesFromEditor(rules);
    } on FormatException catch (e) {
      throw _at(top['replyRules'], e.message);
    }
  }
  return FigureCard(text, photos, {
    for (final role in _modelLabels.keys)
      if (top[role] case final node?)
        role: _model(
          _map(
            node,
            role,
            allowed: _modelKeys,
            required: _modelKeys.difference({'temperature'}),
          ),
        ),
  });
}

final _modelKeys = const ModelSettings().fields.keys.toSet();

Map<String, Object?> _model(Map<String, YamlNode> m) => {
  for (final key in ['model', 'endpoint', 'pin', 'effort']) key: _text(m, key),
  for (final key in ['budget', 'capacity'])
    key: switch (m[key]) {
      YamlScalar(:final int value) => value,
      final node => throw _at(node, '"$key" needs a whole number.'),
    },
  'temperature': switch (m['temperature']) {
    null || YamlScalar(value: null) => null,
    YamlScalar(:final num value) => value.toDouble(),
    final node => throw _at(node, '"temperature" needs a number or null.'),
  },
};

FormatException _at(YamlNode? node, String message) => FormatException(
  node == null ? message : 'Line ${node.span.start.line + 1}: $message',
);

Map<String, YamlNode> _map(
  YamlNode? node,
  String what, {
  required Set<String> allowed,
  Set<String> required = const {},
}) {
  if (node is! YamlMap) throw _at(node, '$what needs named fields.');
  final out = <String, YamlNode>{};
  for (final MapEntry(:key, :value) in node.nodes.entries) {
    final name = (key as YamlNode).value;
    if (name is! String || !allowed.contains(name)) {
      throw _at(
        key,
        'Unknown field "$name". Check its spelling. '
        'If a newer Keep wrote this file, update Keep.',
      );
    }
    out[name] = value;
  }
  for (final key in required) {
    if (!out.containsKey(key)) throw _at(node, '$what needs "$key".');
  }
  return out;
}

List<YamlNode> _list(YamlNode? node, String what) => switch (node) {
  null || YamlScalar(value: null) => const [],
  YamlList(:final nodes) => nodes,
  _ => throw _at(node, '"$what" needs a list.'),
};

String _text(Map<String, YamlNode> m, String key) => switch (m[key]) {
  YamlScalar(:final String value) => value,
  final node => throw _at(
    node,
    '"$key" needs text. Put single-line text in double quotes.',
  ),
};

// The pre-2026-12-05 writer's Tavern-style JSON card with a Keep extension.
FigureCard readLegacyFigureCard(Object? doc) {
  if (doc is! Map ||
      doc['data']?['extensions']?['keep'] is! Map ||
      doc['spec'] != 'chara_card_v2' ||
      doc['spec_version'] != '2.0') {
    throw const FormatException('This Figure card version is unsupported.');
  }
  final data = doc['data'] as Map;
  final keep = data['extensions']['keep'] as Map;
  return FigureCard(
    {
      if (data['name'] is String) 'name': data['name'],
      if (data['description'] is String) 'soul': data['description'],
      for (final key in _textKeys)
        if (key != 'name' && key != 'soul' && keep[key] != null)
          key: keep[key] as String,
    },
    [
      for (final p in (keep['photos'] ?? []) as List)
        (
          file: p['path'] as String,
          kind: (p['kind'] ?? 'photo') as String,
          name: p['name'] as String,
          portrait: p['portrait'] == true,
        ),
    ],
    {
      for (final role in _modelLabels.keys)
        if (keep[role] != null) role: {...keep[role] as Map},
    },
    portrayal: keep['portrayal'] is String ? keep['portrayal'] : null,
  );
}
