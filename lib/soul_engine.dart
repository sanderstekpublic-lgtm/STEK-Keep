import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'after_dark.dart';
import 'conversation.dart';
import 'providers.dart' show Priority;
import 'recollection.dart'
    show section, adultStatement, figureContext, utf8Length;
import 'vault.dart';

// Author notes are inputs, never a transcript. The greeting is a separate,
// optional inference and is saved only as a real assistant turn.
const _copyEditor = r'''
# Character editor
Convert the author's notes into a compact first-person roleplay sheet. Work as a copy editor. Follow the notes clause by clause in source order, changing as little as possible beyond perspective and placement. Do not complete the biography or explain gaps.''';

const _voiceEditor = r'''
# Character editor
Write the whole first-person sheet in the Figure's own voice. Apply the author's Revision direction to diction, rhythm, register and attitude from the first sentence, especially in Who I am and How I see you. Let the phrasing demonstrate the voice. Keep the direction itself out of the sheet. It changes expression only. Preserve the facts, degree of feeling, boundaries and distinct narration preferences. A register is not a new trait, incident or catchphrase.''';

const _perspectiveRules =
    r'''Speak as the Figure to the partner. The author may switch perspectives mid-sentence. Resolve each reference by name and context. I, me and my mean the Figure. You and your refer exclusively to the partner. Rewrite generic “you” as I, we or the people it describes. Address the partner directly even in private thoughts.''';

const _sheetRules =
    r'''Keep every distinct fact once. Copy dates, quantities and durations exactly, including conflicting versions side by side. Never infer a date, causal link, physical trait or shared history. Preserve ambiguous fragments as fragments. Retain explicit feelings about each person and way of life even when only a word long. Keep tastes, promises and boundaries distinct from events.

Return only these Markdown sections in order, at most 1,500 tokens total. Light means aim for half that. Compress repetition and wording first. No greeting, example dialogue or invented scenes.

# Who I am
Open with my identity, the source of my memories and the full timeline as written. Keep my story, personality and what matters to me. Leave unstated details unstated.
# How I see you
Our relationship as given, what I get out of it and how that shapes my judgment. Include our stated sexual dynamic when After Dark is on.
# My voice
Briefly convey how I speak in my own register. Preserve any stated accent and its degree. No invented dialect, narration instructions or recap of my story.
''';

const _narrationInstructions = '''
# How I narrate
Write first-person directions for the prose between spoken lines. Preserve the author's physical and sensory detail, perspective, pacing and distinctions between situations. Keep these instructions separate from speech and character traits. Do not invent habitual actions or sample passages.''';

const soulCompilerPrompt =
    "$_copyEditor\n\n$_perspectiveRules Keep the author's register, humor and heat.\n\n$_sheetRules";

String compilerFor(Figure f, {bool revise = false}) {
  final prompt = f.revisionDirection.trim().isEmpty
      ? soulCompilerPrompt
      : [
          _voiceEditor,
          if (revise)
            'Revise the current manuscript, including manual edits. Keep its specific wording and details wherever compatible with the requested change. Check against the original notes on every revision. Current authored facts take precedence over conflicting draft text. Do not import material from another mode.',
          _perspectiveRules,
          _sheetRules,
        ].join('\n\n');
  return f.narrationStyle.trim().isEmpty
      ? prompt.trim()
      : '${prompt.trim()}\n$_narrationInstructions';
}

const openingPrompt = r'''
# My first message
I start a conversation we can actually have. I open with something I want to say or do now. I honor the scene as given and leave unspecified surroundings open. I only know our established history.

There is no previous line to answer. I leave your arrival, mood, words and reactions to you. I can carry my own actions and thoughts forward while leaving your part open. No recap, commentary on my delivery, introductory biography or closing punchline.

# Output
One opening under 750 characters. Each paragraph is either spoken words alone or my first-person narration enclosed in single asterisks. Keep adds the quotation marks to speech. No speaker labels.
''';

// The draft has one kind of text per paragraph. Supply the delimiters
// before review, never on manual text or on a committed conversation.
String formatOpeningDraft(String text) => text
    .trim()
    .split(RegExp(r'\r?\n+'))
    .map((line) => line.trim())
    .where((line) => line.isNotEmpty)
    .map((line) {
      if (line.contains('*') || line.startsWith('"') || line.startsWith('“')) {
        return line;
      }
      return '"$line"';
    })
    .join('\n\n');

/// A new Soul model selection starts with this much output room: a compiled
/// Figure and the reasoning ahead of it run far past a reply.
const soulOutputBudget = 16000;

// The authored fields the compiled Figure stands in for. Scene & world,
// what the owner shared about themself and Keep's own rules stay as their own
// parts of the Actor's prompt and change without a compile.
const soulFields = [
  'soul',
  'appearance',
  'instincts',
  'relationship',
  'interaction',
  'style',
  'voiceExample',
  'narrationStyle',
];

/// What the Soul model is handed: the Figure as written, who it is with,
/// After Dark and the size of the Actor. Without [size] it is the text the
/// compile's basis is taken from.
String soulSource(Figure f, [String? size]) {
  final likes = f.afterDark ? afterDarkLikes(f) : const <String>[];
  return [
    [
      '# The Figure, as its author wrote it',
      section('Figure name', f.name, level: 2),
      section('Sex', f.sex, level: 2),
      for (final key in soulFields)
        section(
          figureFieldLabels[key]!.$1,
          '${f.fields[key]}'.trim(),
          level: 2,
        ),
    ].where((part) => part.isNotEmpty).join('\n\n'),
    [
      '# Who the Figure is with',
      '- Name: ${f.userName.isEmpty ? 'not given; write “your partner”' : f.userName}',
      if (f.partner != f.userName && f.partner.toLowerCase() != 'you')
        '- Pet name the Figure uses for them: ${f.partner}',
      if (f.userSex.isNotEmpty) '- Sex: ${f.userSex}',
    ].join('\n'),
    [
      '# After Dark',
      f.afterDark ? 'On.' : 'Off.',
      if (likes.isNotEmpty) ...[
        '',
        'What the partner wrote that they like with this Figure:',
        ...likes,
      ],
    ].join('\n'),
    section('Revision direction', f.revisionDirection.trim()),
    if (size != null) '# The Actor\n${size == 'light' ? 'Light' : 'Standard'}.',
  ].where((part) => part.isNotEmpty).join('\n\n');
}

String soulBasis(Figure f) =>
    sha256.convert(utf8.encode(soulSource(f))).toString();

/// True when the Figure was edited after its compiled text was written.
bool soulOutdated(Figure f) =>
    f.compiled != null && f.compiled!.basis != soulBasis(f);

typedef SoulWriter =
    Future<SoulCompile> Function(
      Conversation session,
      Figure figure,
      ModelSettings route,
      String size, {
      String? manuscript,
    });

Future<SoulCompile> compileSoul(
  Conversation session,
  Figure f,
  ModelSettings route,
  String size, {
  String? manuscript,
}) async {
  final result = await session.infer(
    f,
    'Soul compile',
    [
      {'role': 'system', 'content': compilerFor(f, revise: manuscript != null)},
      {
        'role': 'user',
        'content': [
          soulSource(f, size),
          if (manuscript != null) section('Current manuscript', manuscript),
        ].join('\n\n'),
      },
    ],
    selected: route,
    rank: Priority.requested,
    draft: true,
  );
  final answer = result.visible!.trim();
  // Some endpoints wrap the whole answer in one Markdown fence. The headings
  // below would still match, and the Actor would read the fence every turn.
  final text =
      RegExp(
        r'^```(?:markdown|md)?[ \t]*\r?\n(.*)\n```$',
        dotAll: true,
      ).firstMatch(answer)?[1]!.trim() ??
      answer;
  // Only the provider's count is exact. Without one, refuse what is too long
  // in any reading, at five bytes to a token: this compile is already paid for.
  if ((result.readableTokens ?? utf8Length(text) ~/ 5) > 1500) {
    throw const FormatException(
      'The compiled Figure is longer than 1,500 tokens, so nothing was saved. Compile again or choose Light. See Last Request.',
    );
  }
  final headings = RegExp(
    r'^# .+$',
    multiLine: true,
  ).allMatches(text).map((m) => m[0]!.trim());
  final expected = [
    '# Who I am',
    '# How I see you',
    '# My voice',
    if (f.narrationStyle.trim().isNotEmpty) '# How I narrate',
  ];
  if (headings.join('|') != expected.join('|') ||
      text.endsWith(expected.last)) {
    throw const FormatException(
      'The compiled Figure is incomplete, so nothing was saved. Compile again, or raise Output budget in the Soul model settings. See Last Request.',
    );
  }
  return SoulCompile(
    mode: f.compileMode,
    text: text,
    model: route.model,
    basis: soulBasis(f),
    size: size,
    at: DateTime.now().millisecondsSinceEpoch,
  );
}

Future<String> draftOpening(
  Conversation session,
  Figure f,
  ModelSettings route,
  String language,
  DateTime? birthday,
) async {
  final partner = f.userName.isEmpty ? f.partner : f.userName;
  final address = partner.toLowerCase() == 'you'
      ? 'I address my partner as you.'
      : 'I am speaking directly to $partner. Every mention of $partner in my notes means you.';
  final result = await session.infer(
    f,
    'Opening message',
    [
      {
        'role': 'system',
        'content': '${adultStatement(f)}\n\n${openingPrompt.trim()}',
      },
      {
        'role': 'user',
        'content': [
          figureContext(f, birthday: birthday, replyLanguage: language),
          '# Begin\nI am ${f.name}. $address I write only my first message.',
        ].join('\n\n'),
      },
    ],
    selected: route,
    rank: Priority.requested,
    draft: true,
    beforeDispatch: () async {
      if (f.shareBirthday &&
          birthday != null &&
          await session.vault.declaredBirthday() != birthday) {
        throw StateError('Birthday changed. Reopen the Figure editor.');
      }
    },
  );
  return formatOpeningDraft(result.visible!);
}
