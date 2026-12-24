import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoDatePicker, CupertinoDatePickerMode;
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'keep_menu.dart';
import 'help.dart' show figureWritingTitle, openFigureWritingGuide;
import 'media.dart' show AssetImageView, pickFigurePhoto, cropPhoto;
import 'portrait_crop.dart' show editPortraitCrop, portraitVariant;
import 'prompt_field.dart';
import 'reply_rules.dart';
import 'conversation.dart';
import 'sync.dart';
import 'recollection.dart';
import 'opening.dart';
import 'soul_engine.dart' show soulBasis, soulOutdated, soulOutputBudget;
import 'keyboard_shortcuts.dart';
import 'vault.dart';
import 'providers.dart';
import 'model_picker.dart';
import 'host_controls.dart';
import 'host_health.dart';
import 'navigation.dart';
export 'model_picker.dart' show openProviders;

// Counted forward from the birth date. Counted back from a 29 February, the
// limit would roll over to 1 March and admit someone a day early.
bool isAdult(DateTime? birth, {DateTime? now}) =>
    birth != null &&
    !DateTime(
      birth.year + 18,
      birth.month,
      birth.day,
    ).isAfter(now ?? DateTime.now());

Future<void> saveBirthday(Vault vault, DateTime birth) => vault.db.execute(
  "INSERT OR REPLACE INTO preferences VALUES('profile.birthdate',?)",
  [birth.toIso8601String().split('T').first],
);

Future<bool> declareBirthday(
  BuildContext context,
  Vault vault, {
  bool edit = false,
}) async {
  final birth = await vault.declaredBirthday();
  if (!edit && isAdult(birth)) return true;
  if (!context.mounted) return false;
  final picked = await pickBirthday(context, birth);
  if (picked == null) return false;
  await saveBirthday(vault, picked);
  if (!isAdult(picked)) {
    throw StateError(
      'Keep conversations are available to adults aged 18 and over.',
    );
  }
  return true;
}

Future<DateTime?> pickBirthday(BuildContext context, DateTime? birth) async {
  final now = DateTime.now();
  final initial = birth != null && !birth.isAfter(now) && birth.year >= 1900
      ? birth
      : now;
  var selection = initial;
  return Platform.isAndroid || Platform.isIOS
      ? await showModalBottomSheet<DateTime>(
          context: context,
          useSafeArea: true,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (c) => SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Your date of birth',
                  style: Theme.of(c).textTheme.titleLarge,
                ),
                Text(
                  'Keep is for adults aged 18 and over.',
                  style: Theme.of(c).textTheme.bodyMedium,
                ),
                SizedBox(
                  height: (MediaQuery.sizeOf(c).height * .32).clamp(
                    120.0,
                    220.0,
                  ),
                  child: CupertinoDatePicker(
                    mode: CupertinoDatePickerMode.date,
                    initialDateTime: initial,
                    minimumDate: DateTime(1900),
                    maximumDate: now,
                    minimumYear: 1900,
                    maximumYear: now.year,
                    onDateTimeChanged: (date) => selection = date,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: saveActions(
                      c,
                      () => Navigator.pop(c, selection),
                      label: 'Set date',
                    ),
                  ),
                ),
              ],
            ),
          ),
        )
      : await showDatePicker(
          context: context,
          builder: datePickerFields,
          helpText: 'Date of birth · 18+',
          initialEntryMode: DatePickerEntryMode.input,
          firstDate: DateTime(1900),
          lastDate: now,
          initialDate: birth == null ? null : initial,
        );
}

Future<String?> editPrompt(
  BuildContext context,
  String title,
  String original, {
  String? label,
  String action = 'Save',
  int minLines = 3,
  bool nonEmpty = false,
  String? note,
  Future<bool> Function(String)? commit,
}) => editText(
  context,
  title,
  original,
  (draft) {
    final value = draft.trim();
    if (nonEmpty && value.isEmpty) {
      throw const FormatException('Enter the text first.');
    }
    return value;
  },
  // A failed commit keeps the dialog and the typed text.
  commit: commit,
  label: label,
  action: action,
  minLines: minLines,
  maxLines: 8,
  prompt: true,
  enterSends: true,
  note: note,
);

enum _DetailStyle { prose, prompt, exact, raw }

extension on BuildContext {
  Widget detail(String label, String text, [_DetailStyle style = .prose]) {
    final title = Text(
      label,
      style: technical.copyWith(color: Theme.of(this).colorScheme.primary),
    );
    final exact = style == .exact || style == .raw;
    final copy = exact
        ? IconButton(
            tooltip: 'Copy ${label.toLowerCase()}',
            icon: const Icon(Icons.copy_outlined, size: 17),
            onPressed: () => copyValueToClipboard(this, label, text),
          )
        : null;
    final body = Builder(
      builder: (_) => style == .prompt
          ? SelectableText.rich(promptSpan(text))
          : SelectableText(
              text,
              style: exact ? technical.copyWith(color: paper) : null,
            ),
    );
    final tile = style == .raw
        ? ExpansionTile(
            title: title,
            leading: copy,
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            childrenPadding: const EdgeInsets.all(12),
            children: [body],
          )
        : ListTile(title: title, trailing: copy, subtitle: body);
    return Card(child: tile);
  }
}

Future<void> showText(BuildContext context, String title, String text) =>
    dialog<void>(
      context,
      (c) => AlertDialog(
        content: SingleChildScrollView(child: c.detail(title, text)),
        actions: [dialogButton(c, 'Close')],
      ),
    );

Iterable<Widget> _sourceLinks(
  BuildContext context,
  Vault vault,
  String figure,
  Memory memory,
) sync* {
  final sources = (jsonDecode(memory.sources) as List).cast<String>();
  for (final (i, id) in sources.indexed) {
    yield actionButton('Open source ${i + 1}', () async {
      final (title, body) = await vault.db.readTransaction((tx) async {
        final row = await tx.getOptional(
          'SELECT role,body FROM messages WHERE figure=? AND id=?',
          [figure, id],
        );
        if (row == null) return ('Source', 'Source has been deleted.');
        final speaker = await vault.figure(figure, snapshot: tx);
        return (
          row['role'] == 'user' ? speaker.userDisplayName : speaker.name,
          row['body'] as String,
        );
      });
      if (context.mounted) await showText(context, title, body);
    });
  }
}

Widget _nameAndSex(
  BuildContext context, {
  required String scope,
  required Widget name,
  required String sex,
  required ValueChanged<String>? onChanged,
}) => Row(
  spacing: 4,
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    Expanded(child: name),
    for (final (value, label, symbol, color) in [
      ('male', 'Male', Icons.male, Colors.blue),
      ('female', 'Female', Icons.female, Colors.pink),
    ])
      LabelledField.beside(
        context,
        identifiedControl(
          'keep.$scope.sex.$value',
          IconButton.filledTonal(
            tooltip: label,
            isSelected: sex == value,
            icon: Icon(
              symbol,
              color: Theme.of(context).brightness == Brightness.dark
                  ? color.shade300
                  : color.shade800,
            ),
            onPressed: onChanged == null
                ? null
                : () => onChanged(sex == value ? '' : value),
          ),
        ),
      ),
  ],
);

// Treat accented letters and combining marks as part of a word. Apostrophes
// are boundaries so both straight and curly contractions are caught.
final _profilePronoun = RegExp(
  r'(?<![\p{L}\p{M}\p{N}_])'
  r'(?:i|me|my|mine|myself|we|us|our|ours|ourselves|'
  r'he|him|his|himself|she|her|hers|herself|it|its|itself|'
  r'they|them|their|theirs|themself|themselves)'
  r'(?![\p{L}\p{M}\p{N}_])',
  caseSensitive: false,
  unicode: true,
);

Future<bool> editUserProfile(BuildContext context, Vault vault) async {
  final profile = await vault.sharedProfile();
  if (!context.mounted) return false;
  final opened = {
    for (final key in ['name', 'userSex', 'about'])
      key: profile?[key] as String? ?? '',
  };
  final values = Map.of(opened);
  // In capitals these two are the country and the trade.
  String? invalidWord() => _profilePronoun
      .allMatches(values['about']!)
      .map((m) => m[0]!)
      .where((word) => word != 'US' && word != 'IT')
      .firstOrNull;
  return await editDraft<bool>(
        context,
        'Your profile',
        name: 'profile',
        width: 540,
        valid: () => invalidWord() == null,
        changed: () => opened.keys.any((key) => values[key] != opened[key]),
        accept: () => true,
        fields: (c, update, _) {
          final word = invalidWord();
          return [
            const Text(
              'Shared with every Figure in this vault and included in conversation requests.',
            ),
            _nameAndSex(
              c,
              scope: 'profile',
              name: draftField(
                'keep.profile.name',
                'Your name',
                values['name']!,
                (v) => values['name'] = v,
              ),
              sex: values['userSex']!,
              onChanged: (value) => update(() => values['userSex'] = value),
            ),
            identifiedControl(
              'keep.profile.about',
              PromptInput(
                initialValue: values['about']!,
                minLines: 3,
                maxLines: 8,
                decoration: InputDecoration(
                  labelText: 'About you',
                  helperText: 'What Figures should know about you',
                  hintMaxLines: 3,
                  hintText:
                      'Write in second person. For example, “You wear glasses.”',
                  errorText: word == null
                      ? null
                      : 'Use only second-person pronouns. Check “$word”.',
                  errorMaxLines: 3,
                ),
                onChanged: (v) => update(() => values['about'] = v),
              ),
            ),
          ];
        },
        commit: (_) => vault.db.writeTransaction((tx) async {
          final current = await vault.sharedProfile(snapshot: tx);
          final changes = <String, String>{};
          for (final key in opened.keys) {
            final value = values[key]!.trim();
            if (value == opened[key]!.trim() || value == current?[key]) {
              continue;
            }
            if ((current?[key] ?? '') != opened[key] ||
                (current == null && profile != null)) {
              throw StateError('Your profile changed. Reopen it to edit.');
            }
            changes[key == 'userSex' ? 'pronouns' : key] = value;
          }
          if (current == null) {
            await tx.execute(
              "INSERT INTO profile(id,name,pronouns,about) VALUES('every',?,?,?)",
              [for (final value in values.values) value.trim()],
            );
          } else if (changes.isNotEmpty) {
            await tx.execute(
              "UPDATE profile SET ${changes.keys.map((key) => '$key=?').join(',')} WHERE id='every'",
              changes.values.toList(),
            );
          }
          return true;
        }),
      ) ??
      false;
}

const figureSections = {
  'identity': 'Identity',
  'voice': 'Reply rules',
  'scene': 'Scene & world',
  'soul-engine': 'Soul Engine',
  'models': 'Models',
  'portrait': 'Portrait & album',
  'speech': 'Speech & audio',
  'room': 'Conversation',
  'prompt': 'Prompt',
};

String figureFieldSection(String key) => switch (key) {
  'revisionDirection' => 'soul-engine',
  'style' || 'voiceExample' || 'thoughtVoice' => 'voice',
  'scene' || 'lore' => 'scene',
  _ => 'identity',
};

// Draft identity, portrait and crop editing stays in this route until Save.
// The vault receives only the changes made against the opening snapshot;
// writing each keystroke to SQLite would turn Cancel into a misleading action
// and can publish half-edited identity or orphaned photos through sync.
// Prompt preview uses the real identity compiler rather than a second template.
class FigureEditor extends StatefulWidget {
  final Figure figure;
  final Vault vault;
  final bool creating;
  final KeepDestinations screens;
  final Future<void> Function() onCompiled;
  final Future<SoulCompile> Function(
    Figure,
    ModelSettings,
    String, {
    String? manuscript,
  })
  compile;

  /// Stops the compile that is running. Without it a compile runs to its end.
  final VoidCallback? stop;
  final Future<String> Function(Figure, ModelSettings) opening;
  final String section;
  final String? focusField;
  final String replyLanguage;
  final DateTime? birthday;
  const FigureEditor(
    this.vault,
    this.figure, {
    super.key,
    required this.creating,
    required this.screens,
    required this.compile,
    this.stop,
    required this.onCompiled,
    required this.opening,
    this.replyLanguage = '',
    this.birthday,
    this.section = 'identity',
    this.focusField,
  });
  @override
  State<FigureEditor> createState() => _FigureEditorState();
}

const _figureHints = {
  'name': 'Name',
  'soul':
      'What shaped their idea of an ordinary day? How do you know each other?',
  'appearance':
      'Describe the features you picture clearly. Leave the rest open.',
  'instincts':
      'What do they want, enjoy, dislike or refuse to compromise on? Let their voice come through.',
  'relationship':
      'How do you know each other? What do you share or promise each other?',
  'partner': 'Nickname',
  'interaction':
      'Describe a habit. You offer a chair before you ask what went wrong.',
  'style':
      'Describe how they speak. Short sentences. Dry humor. When you worry, you get very precise.',
  'voiceExample':
      'Write their exact words. I said the hinge would hold. I made no promises about the door.',
  'thoughtVoice':
      'Try a private first-person line. I should have held the door. Of course I thought of that now.',
  'scene':
      'Use names and the present tense. Iris and Sam are closing the greenhouse. One pane is still missing.',
  'narrationStyle':
      'Describe the action between spoken lines. How closely should we follow movement, expression and sensation? When should the pace change?',
  'revisionDirection':
      'How should the whole manuscript sound? For example, blunt, affectionate and generous with profanity.',
  'narration':
      'How should replies read? Try one preference, like “Keep actions brief.”',
  'knowledge':
      'What do they already know? Include names, dates and who knows what.',
  'lore':
      'Keywords | fact or regex:pattern | fact, one per line.\ngreenhouse, glasshouse | The north door sticks in winter.',
};

const _limits = {
  'name': 80,
  'soul': 2500, // Story and Personality together.
  'appearance': 750,
  'narrationStyle': 1000,
  'revisionDirection': 1000,
  'narration': 250,
  'knowledge': 1000,
};
const _figureHelp = {
  'partner': 'Optional. Defaults to your profile name.',
  'soul': 'Names and third person help Soul Engine tell people apart.',
  'revisionDirection':
      'Saved for this Figure. Guides the voice of the entire sheet on the next compile or revision.',
  'narrationStyle':
      'Guides descriptive prose. Recompile to update a compiled Figure.',
  'narration': 'Applies on the next turn, including After Dark.',
  'knowledge': 'Update these facts without recompiling.',
};

class _FigureEditorState extends State<FigureEditor>
    with PageOperation<FigureEditor> {
  late Figure f = widget.figure;
  late final roomName = TextEditingController(text: f.roomLabel);
  // The opening values decide which fields this editor owns at save time.
  // Editable fields pass through the same normalization as [authored], so a
  // field the owner never touched cannot replace a newer value from elsewhere.
  late final Map<String, String> openedFields;
  @override
  void initState() {
    super.initState();
    openedFields = authored;
    if (widget.focusField case final key?) revealField(key);
  }

  late final ruleSelection = ReplySelection.read(f.replyRules);
  late final initialRules = replyRulesEditorText(ruleSelection.custom);
  late final presets = {...ruleSelection.enabled};
  bool get rulesChanged =>
      fields['replyRules']!.text != initialRules ||
      presets.length != ruleSelection.enabled.length ||
      !presets.containsAll(ruleSelection.enabled);
  late final fields = {
    for (final MapEntry(:key, :value) in f.fields.entries)
      if (key != 'id' && key != 'sex')
        key: switch (key) {
          'name' => TextEditingController(text: '$value'),
          'partner' => TextEditingController(
            text: '$value'.toLowerCase() == 'you' ? '' : '$value',
          ),
          'replyRules' => TextEditingController(text: initialRules),
          _ => PromptController(text: '$value'),
        },
  };
  bool pickingPortrait = false;
  FigurePhoto? portrait;
  Map<PortraitVariant, Rect> portraitCrops = {};
  String? portraitProblem;
  late bool afterDark = f.afterDark, shareBirthday = f.shareBirthday;
  late bool realTime = f.realTime;
  late String sex = f.sex;
  late String section = widget.section;
  String loreSample = '';
  String lorePreview() {
    try {
      final matches = matchingLore(fields['lore']!.text, loreSample).toList();
      return matches.isEmpty ? 'No matching lore' : matches.join('\n');
    } on FormatException catch (e) {
      return e.message;
    }
  }

  @override
  void dispose() {
    roomName.dispose();
    _customFocus.dispose();
    for (final c in words.values) {
      c.dispose();
    }
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  String val(String key) => fields[key]!.text.trim();
  Map<String, String> get authored => {
    for (final key in fields.keys)
      if (key != 'replyRules') key: val(key),
    'partner': val('partner').isEmpty ? 'You' : val('partner'),
    'soul': fields['soul']!.text,
  };

  late var profile = (name: f.userName, sex: f.userSex, about: f.about);

  // Preview and Save consume the same draft fields.
  Figure draft([SoulCompile? sheet]) => Figure.fromRow({
    'id': f.id,
    ...authored,
    'sex': sex,
    'userName': profile.name,
    'scenarioTitle': f.roomLabel,
    'userSex': profile.sex,
    'about': profile.about,
    'afterDark': afterDark ? 'on' : '',
    'shareBirthday': shareBirthday ? 'on' : '',
    'realTime': realTime ? 'on' : '',
    if (sheet case final saved?)
      'compiled': jsonEncode({
        ...saved.fields,
        'text': identical(saved, compiled)
            ? words[mode]?.text ?? saved.text
            : saved.text,
      }),
  });
  String preview() => figureIdentity(
    draft(compiled),
    replyLanguage: widget.replyLanguage,
    birthday: widget.birthday,
  );

  final fieldKeys = <String, GlobalKey>{};
  void revealField(String key) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final field = fieldKeys[key]?.currentContext;
      if (field != null) Scrollable.ensureVisible(field, alignment: .1);
    });
  }

  Widget relation(String name) {
    final options = relationChoices[name]!;
    final value = val(name);
    return KeyedSubtree(
      key: fieldKeys.putIfAbsent(name, GlobalKey.new),
      child: identifiedControl(
        'keep.figure.$name',
        DropdownButtonFormField<String>(
          key: ValueKey('edit-$name'),
          initialValue: options.containsKey(value) ? value : '',
          decoration: InputDecoration(
            labelText: figureFieldLabels[name]!.$1,
            contentPadding: LabelledField.plain,
          ),
          isExpanded: true,
          isDense: false,
          itemHeight: null,
          icon: LabelledField.arrow,
          selectedItemBuilder: (_) => [
            for (final option in options.values) LabelledField.value(option),
          ],
          items: [
            for (final option in options.entries)
              DropdownMenuItem(value: option.key, child: Text(option.value)),
          ],
          onChanged: busy
              ? null
              : (choice) {
                  if (choice != null) {
                    setState(() => fields[name]!.text = choice);
                  }
                },
        ),
      ),
    );
  }

  Widget field(String name) {
    final (label, lines) = figureFieldLabels[name]!;
    final hint = _figureHints[name];
    // Story counts with Personality, in the line under both.
    final limit = f.roomLabel == null && name != 'soul' ? _limits[name] : null;
    return KeyedSubtree(
      key: fieldKeys.putIfAbsent(name, GlobalKey.new),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          identifiedControl(
            'keep.figure.$name',
            TextField(
              key: ValueKey('edit-$name'),
              controller: fields[name],
              readOnly: busy,
              maxLength: limit,
              maxLengthEnforcement: MaxLengthEnforcement.none,
              style: fields[name] is PromptController ? userWriting : null,
              minLines: lines,
              maxLines: lines == 1 ? 1 : lines + 4,
              textAlignVertical: LabelledField.text,
              decoration: InputDecoration(
                labelText: label,
                floatingLabelBehavior: hint == null
                    ? null
                    : FloatingLabelBehavior.always,
                alignLabelWithHint: lines > 1,
                hintText: hint,
                hintMaxLines: lines == 1 ? 1 : 5,
                maintainHintSize: false,
              ),
            ),
          ),
          if (_figureHelp[name] case final help?)
            Text(
              help,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: supportingText),
            ),
        ],
      ),
    );
  }

  // A new photo, or none, starts without crops or a reported failure.
  void usePortrait(FigurePhoto? photo) => setState(() {
    portrait = photo;
    portraitCrops = {};
    portraitProblem = null;
  });

  Future<void> choosePortrait() async {
    setState(() {
      pickingPortrait = true;
      portraitProblem = null;
    });
    try {
      final selected = await pickFigurePhoto();
      if (mounted && selected != null) usePortrait(selected);
    } on FormatException catch (e) {
      photoFailed(e.message);
    } catch (_) {
      photoFailed();
    } finally {
      if (mounted) setState(() => pickingPortrait = false);
    }
  }

  Future<void> cropDraftPortrait(FigurePhoto selected) async {
    try {
      final edited = await editPortraitCrop(
        context,
        selected.bytes,
        portraitCrops,
      );
      if (mounted &&
          edited != null &&
          identical(selected.bytes, portrait?.bytes)) {
        setState(() => portraitCrops.addAll(edited));
      }
    } catch (_) {
      photoFailed();
    }
  }

  void photoFailed([String reason = 'Could not open this photo.']) {
    if (mounted) setState(() => portraitProblem = reason);
  }

  Future<void> openAlbum() async {
    await widget.screens['album']!();
    if (!mounted) return;
    await run('Loading portrait', () async {
      final saved = await widget.vault.figure(f.id);
      if (mounted) setState(() => f = f.withPortrait(saved.portrait));
    });
  }

  Widget portraitPicker() => LayoutBuilder(
    builder: (context, box) {
      final selected = portrait;
      final current = f.portrait;
      final unavailable = busy || pickingPortrait;
      final side =
          box.maxWidth >= 590 &&
          MediaQuery.textScalerOf(context).scale(16) <= 22;
      final width = (box.maxWidth * (side ? .51 : 1)).clamp(0.0, 400.0);
      final variant = portraitVariant(context);
      final empty = selected == null && current == null;
      final preview = SizedBox(
        width: width,
        height: empty ? 180 : null,
        child: empty
            ? const DecoratedBox(
                decoration: BoxDecoration(color: panel, borderRadius: curve),
                child: Icon(
                  Icons.add_photo_alternate_outlined,
                  size: 52,
                  color: muted,
                ),
              )
            : AssetImageView(
                widget.vault,
                current ?? f.id,
                width: width,
                variant: variant,
                draft: selected?.bytes,
                draftCrop: portraitCrops[variant],
                // Fit the visible crop so short images start beside the heading.
                frame: (aspect, image) => ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: width * 1.4),
                  child: AspectRatio(
                    aspectRatio: aspect > 0 ? aspect : 1 / 1.4,
                    child: image,
                  ),
                ),
              ),
      );
      final controls = formSection(
        [
          Text(
            selected != null
                ? 'New portrait'
                : empty
                ? 'Add a portrait'
                : 'Current portrait',
            style: heading,
          ),
          if (selected != null) ...[
            Text(selected.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            const Text(
              'Save to add this photo to the album and use it as the portrait.',
              style: TextStyle(color: supportingText),
            ),
          ] else if (!empty)
            Text(
              '${variant.label} framing · Saved changes apply immediately',
              style: const TextStyle(color: supportingText),
            ),
          if (portraitProblem != null) problemText(context, portraitProblem!),
          actionButton(
            empty ? 'Add portrait' : 'Change portrait',
            unavailable ? null : choosePortrait,
            button: OutlinedButton.icon,
            icon: Icons.add_photo_alternate_outlined,
          ),
          if (!empty)
            actionButton(
              'Crop portrait',
              unavailable
                  ? null
                  : () => selected != null
                        ? cropDraftPortrait(selected)
                        : cropPhoto(context, widget.vault, current!),
              icon: Icons.crop,
            ),
          if (selected != null)
            actionButton(
              'Undo portrait selection',
              unavailable ? null : () => usePortrait(null),
              icon: Icons.undo,
            ),
          if (!widget.creating) ...[
            actionRow(
              'Open album',
              unavailable ? null : openAlbum,
              detail: 'Manage photos and the saved portrait',
              trailing: const Icon(Icons.chevron_right),
            ),
          ],
        ],
        spacing: controlGap,
        shrink: true,
      );
      return side
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: sectionGap,
              children: [
                preview,
                Expanded(child: controls),
              ],
            )
          : formSection(
              [Center(child: preview), controls],
              spacing: sectionGap,
              shrink: true,
            );
    },
  );

  // Both modes may have their own saved prose. Draft changes are committed
  // in the same transaction as the authored fields, including removals.
  String get mode => afterDark ? 'afterDark' : 'plain';
  late final originals = <String, SoulCompile?>{f.compileMode: f.compiled};
  final words = <String, PromptController>{};
  final removed = <String>{};
  final sizes = <String, String>{};
  SoulCompile? get compiled => removed.contains(mode) ? null : originals[mode];
  String get size => sizes[mode] ?? compiled?.size ?? 'standard';

  SoulCompile? prepared;
  ModelSettings? preparedRoute;

  Future<void> switchMode(bool on) => run('Loading', () async {
    final next = on ? 'afterDark' : 'plain';
    if (!widget.creating && !originals.containsKey(next)) {
      originals[next] = await widget.vault.compilation(f.id, next);
    }
    if (mounted) setState(() => afterDark = on);
  });

  final models = <ModelRole, ModelSettings?>{};
  final cached = <ModelRole, Future<({ModelSettings value, bool inherited})>>{};
  Future<({ModelSettings value, bool inherited})> selection(ModelRole role) =>
      cached.putIfAbsent(role, () async {
        final inherited = models.containsKey(role)
            ? models[role] == null
            : widget.creating || await widget.vault.followsDefault(role, f.id);
        final value =
            models[role] ??
            await widget.vault.modelFor(role, inherited ? everyFigureId : f.id);
        return (value: value, inherited: inherited);
      });

  Future<void> chooseModel(ModelRole role) async {
    final choice = await selection(role);
    if (!mounted) return;
    await dialog<bool>(
      context,
      edge: true,
      (_) => ModelEditor(
        widget.vault,
        f.id,
        '${val('name').isEmpty ? 'New Figure' : val('name')} · ${role.label} model',
        choice.value,
        role: role,
        following: choice.inherited,
        stage: (value) {
          if (mounted) {
            setState(() {
              models[role] = value;
              cached.remove(role);
            });
          }
        },
      ),
      name: 'figure.${role.name}',
    );
  }

  Widget modelRow(ModelRole role) => FutureBuilder(
    future: selection(role),
    builder: (_, snapshot) {
      if (snapshot.hasError) {
        return problemText(context, failureText(snapshot.error!));
      }
      final choice = snapshot.data;
      return identifiedControl(
        'keep.figure.model.${role.name}',
        actionRow(
          '${role.label} model',
          choice == null ? null : () => chooseModel(role),
          detail: choice == null
              ? 'Loading…'
              : '${choice.inherited ? 'Inherited' : 'Figure override'} · ${choice.value.model.isEmpty ? 'Choose model' : choice.value.model}',
          trailing: const Icon(Icons.chevron_right),
        ),
      );
    },
  );

  Widget presetGroup(ReplyGroup group) {
    final items = ReplyPreset.values.where((p) => p.group == group);
    final count = items.where(presets.contains).length;
    return ExpansionTile(
      key: PageStorageKey(group),
      tilePadding: EdgeInsets.zero,
      title: Text(group.title),
      subtitle: Text(count == 0 ? 'Off' : '$count of ${items.length} on'),
      children: [
        Text(
          group == ReplyGroup.dialogue
              ? 'Removes a quoted lead-in at the start of a line or after narration when the next sentence starts with a capital letter.'
              : 'Removes a lead-in inside asterisks at the start of a line when the next sentence starts with a capital letter.',
        ),
        for (final item in items)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: Text(item.label),
            value: presets.contains(item),
            onChanged: busy
                ? null
                : (on) => setState(() {
                    if (on == true) {
                      presets.add(item);
                    } else {
                      presets.remove(item);
                    }
                  }),
            secondary: IconButton(
              tooltip: 'Edit as custom rules',
              icon: const Icon(Icons.edit_outlined),
              onPressed: busy
                  ? null
                  : () {
                      final controller = fields['replyRules']!;
                      final lines = const LineSplitter().convert(
                        controller.text,
                      );
                      final added = item.editorText
                          .split('\n')
                          .where((line) => !lines.contains(line));
                      setState(() {
                        presets.remove(item);
                        controller.text = [...lines, ...added].join('\n');
                      });
                      _customFocus.requestFocus();
                    },
            ),
          ),
      ],
    );
  }

  final _customFocus = FocusNode();

  bool get dirty =>
      f.roomLabel != null && roomName.text != f.roomLabel ||
      portrait != null ||
      sex != f.sex ||
      afterDark != f.afterDark ||
      shareBirthday != f.shareBirthday ||
      realTime != f.realTime ||
      rulesChanged ||
      authored.entries.any((e) => openedFields[e.key] != e.value) ||
      models.isNotEmpty ||
      removed.isNotEmpty ||
      words.entries.any((e) => e.value.text != originals[e.key]?.text);

  Future<void> cancel() async {
    if (busy || pickingPortrait) return;
    if (dirty &&
        !await confirm(context, 'Discard Figure changes?', action: 'Discard')) {
      return;
    }
    if (mounted) Navigator.pop(context);
  }

  // The progress of a compile and the reason a save was refused stand above
  // the fields, while Save stays in reach however far the page is scrolled.
  final noticeKey = GlobalKey();
  void showNotice() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final notice = noticeKey.currentContext;
    if (notice != null) Scrollable.ensureVisible(notice);
  });

  bool compileFailed = false;
  Future<void> save({
    bool compile = false,
    bool revise = false,
    bool manual = false,
  }) async {
    await run(
      'Saving',
      () => _save(compile: compile, revise: revise, manual: manual),
    );
    if (mounted && problem != null) showNotice();
  }

  Future<void> _save({
    required bool compile,
    required bool revise,
    required bool manual,
  }) async {
    if (val('name').isEmpty) {
      throw const FormatException('Enter a Figure name.');
    }
    if (f.roomLabel == null) {
      for (final entry in _limits.entries) {
        final key = entry.key;
        final keys = [key, if (key == 'soul') 'instincts'];
        int length(String Function(String) getText) =>
            keys.fold(0, (n, k) => n + getText(k).characters.length);
        final count = length((k) => fields[k]!.text);
        if (count > entry.value &&
            (widget.creating || count > length((k) => openedFields[k] ?? ''))) {
          selectSection(figureFieldSection(key));
          throw FormatException(
            '${key == 'soul' ? 'Story and Personality' : figureFieldLabels[key]!.$1} exceeds ${entry.value} characters. Shorten it by ${count - entry.value}.',
          );
        }
      }
    }
    matchingLore(val('lore'), '').toList();
    final rules = rulesChanged
        ? ReplySelection(
            presets,
            replyRulesFromEditor(
              fields['replyRules']!.text,
              allowSelection: false,
            ),
          ).stored
        : null;
    final changes = <String, SoulCompile?>{
      for (final key in removed) key: null,
    };
    for (final entry in words.entries) {
      // A recompile replaces this mode's text, so it may be empty here.
      if (removed.contains(entry.key) ||
          compile && !revise && entry.key == mode) {
        continue;
      }
      final old = originals[entry.key]!;
      final text = entry.value.text.trim();
      if (text == old.text) continue;
      if (text.isEmpty) {
        throw const FormatException(
          'Use Remove compiled Figure to clear the compiled text.',
        );
      }
      changes[entry.key] = old.rewritten(
        text,
        DateTime.now().millisecondsSinceEpoch,
      );
    }
    Future<void> commit(String? opening) => widget.vault.saveFigure(
      f.id,
      {
        for (final MapEntry(:key, :value) in authored.entries)
          if (widget.creating || value != openedFields[key]) key: value,
        'replyRules': ?rules,
        if (sex != f.sex) 'sex': sex,
        if (afterDark != f.afterDark) 'afterDark': afterDark ? 'on' : '',
        if (shareBirthday != f.shareBirthday)
          'shareBirthday': shareBirthday ? 'on' : '',
        if (realTime != f.realTime) 'realTime': realTime ? 'on' : '',
      },
      opened: widget.creating ? null : f,
      roomName: f.roomLabel != null && roomName.text != f.roomLabel
          ? roomName.text
          : null,
      portrait: portrait,
      crops: portraitCrops,
      models: models,
      compilations: {
        for (final MapEntry(:key, :value) in changes.entries)
          key: (before: originals[key], after: value),
      },
      opening: opening,
    );
    if (widget.creating || compile) {
      final route = (await selection(ModelRole.soul)).value;
      // The profile can change while this page is open. Conversation.infer
      // refuses a compile or an opening written for an older one.
      final owner = await widget.vault.sharedProfile();
      if (!mounted) return;
      profile = (
        name: owner?['name'] as String? ?? '',
        sex: owner?['userSex'] as String? ?? '',
        about: owner?['about'] as String? ?? '',
      );
      if (!manual && route.model.isNotEmpty) {
        if (!widget.creating) await checkUnchanged();
        if (!mounted) return;
        final figure = draft();
        if (!widget.creating ||
            prepared?.basis != soulBasis(figure) ||
            prepared?.size != size ||
            preparedRoute != route) {
          final manuscript = revise
              ? (words[mode]?.text ?? compiled!.text).trim()
              : null;
          setState(() => working = 'Compiling');
          showNotice();
          try {
            prepared = await widget.compile(
              figure,
              route,
              size,
              manuscript: manuscript,
            );
          } catch (_) {
            compileFailed = true;
            rethrow;
          }
          compileFailed = false;
          preparedRoute = route;
        }
        changes[mode] = prepared;
      } else if (compile) {
        throw StateError('Choose a Soul model first.');
      }
      if (!mounted) return;
      if (widget.creating) {
        setState(() => working = 'Saving');
        final figure = draft(changes[mode]);
        final saved = await chooseOpening(
          context,
          () => figure.name,
          route.model.isEmpty ? null : () => widget.opening(figure, route),
          commit,
        );
        if (saved != true) return;
      }
    }
    if (!widget.creating) await commit(null);
    if (!mounted) return;
    if (compile) {
      await widget.onCompiled();
    } else {
      Navigator.pop(context, true);
    }
  }

  // Vault.saveFigure refuses a stale edit only after the compile was paid for,
  // and accepts a compile written from text that changed in the meantime.
  Future<void> checkUnchanged() async {
    final live = (await widget.vault.figures())
        .where((figure) => figure.id == f.id)
        .firstOrNull;
    if (live == null) {
      throw StateError('This Figure was deleted. Close the Figure editor.');
    }
    final saved = await widget.vault.compilation(f.id, mode);
    if (!mapEquals(live.fields, f.fields) ||
        live.afterDark != f.afterDark ||
        !mapEquals(saved?.fields, originals[mode]?.fields)) {
      throw StateError(
        'This Figure changed after you opened it. Nothing was sent. Reopen the Figure editor.',
      );
    }
  }

  void selectSection(String id) {
    FocusScope.of(context).unfocus();
    setState(() => section = id);
  }

  String sectionAddress(String id) => widget.creating
      ? (id == 'identity' ? 'figure.create' : 'figure.create.$id')
      : 'figure.$id';

  @override
  Widget build(BuildContext context) {
    final sections = {
      for (final entry in figureSections.entries)
        if ((entry.key != 'soul-engine' || f.roomLabel == null) &&
            (!widget.creating || !{'speech', 'room'}.contains(entry.key)))
          entry.key: entry.value,
    };
    keepNavigation.links(context, {
      if (!widget.creating)
        for (final id in [
          'voice',
          'weather',
          'memory',
          'diary',
          'history',
          'figure.export',
        ])
          id: ?widget.screens[id],
      if (!widget.creating) 'album': openAlbum,
      for (final id in sections.keys)
        'figure.$id': () async => selectSection(id),
      for (final role in ModelRole.values)
        'figure.${role.name}': () => chooseModel(role),
      for (final key in figureFieldLabels.keys)
        if ((f.roomLabel == null ||
                key != 'revisionDirection' &&
                    !relationChoices.containsKey(key)) &&
            (!legacyFigureFields.contains(key) || f.fields[key] != ''))
          'field.$key': () async {
            selectSection(figureFieldSection(key));
            revealField(key);
          },
    });
    keepNavigation.sections(
      context,
      current: () => sectionAddress(section),
      saving: () => busy,
      choices: {
        for (final id in sections.keys)
          sectionAddress(id): () => selectSection(id),
      },
    );
    final content = <Widget>[
      if (section == 'identity') ...[
        if (f.roomLabel != null)
          identifiedControl(
            'keep.figure.room-name',
            TextField(
              controller: roomName,
              maxLength: 64,
              textAlignVertical: LabelledField.text,
              decoration: const InputDecoration(
                labelText: 'What If room name',
                helperText: 'Changes here apply only to this What If.',
              ),
            ),
          ),
        _nameAndSex(
          context,
          scope: 'figure',
          name: field('name'),
          sex: sex,
          onChanged: busy ? null : (value) => setState(() => sex = value),
        ),
        if (widget.creating)
          FutureBuilder(
            future: selection(ModelRole.soul),
            builder: (_, s) => s.data?.value.model.isNotEmpty == true
                ? actionRow(
                    'Compile on first save',
                    () => selectSection('soul-engine'),
                    detail:
                        '${s.data!.value.model} · ${size == 'light' ? 'Light' : 'Standard'}',
                    icon: Icons.auto_awesome_outlined,
                  )
                : const SizedBox.shrink(),
          ),
        field('soul'),
        field('instincts'),
        if (f.roomLabel == null)
          ListenableBuilder(
            listenable: Listenable.merge([
              fields['soul']!,
              fields['instincts']!,
            ]),
            builder: (context, _) {
              final used =
                  fields['soul']!.text.characters.length +
                  fields['instincts']!.text.characters.length;
              final limit = _limits['soul']!;
              return Text(
                'Story and Personality · $used / $limit characters',
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.bodySmall!.copyWith(
                  color: used > limit
                      ? Theme.of(context).colorScheme.error
                      : supportingText,
                ),
              );
            },
          ),
        if (f.roomLabel == null)
          Align(
            alignment: Alignment.centerLeft,
            child: identifiedControl(
              'keep.figure.writing-guide',
              TextButton.icon(
                onPressed: busy ? null : () => openFigureWritingGuide(context),
                icon: const Icon(Icons.menu_book_outlined),
                label: const Text(figureWritingTitle),
              ),
            ),
          ),
        field('appearance'),
        if (f.roomLabel == null) ...[
          const Text('How this Figure compares with you'),
          for (final key in relationChoices.keys) relation(key),
        ],
        field('narrationStyle'),
        field('narration'),
        field('knowledge'),
        identifiedControl(
          'keep.figure.afterDark',
          switchRow(
            'After Dark',
            afterDark,
            switchMode,
            detail:
                'Let the Figure take the lead in intimate moments. Describe individual tastes in Personality.',
          ),
        ),
        for (final key in afterDarkColumns)
          if (f.fields[key] != '') field(key),

        if (f.relationship.isNotEmpty) field('relationship'),
        field('partner'),
        switchRow(
          'Share my birthday',
          shareBirthday,
          (value) => setState(() => shareBirthday = value),
          detail: 'Month and day only',
          padding: EdgeInsets.zero,
        ),
        if (f.interaction.isNotEmpty) field('interaction'),
      ],
      if (section == 'voice') ...[
        if (f.style.isNotEmpty) field('style'),
        if (f.voiceExample.isNotEmpty) field('voiceExample'),
        field('thoughtVoice'),
        const Text(
          'Remove repeated phrases from new replies before they appear in the conversation. Expand a group to choose phrases or move one into custom rules.',
        ),
        for (final group in ReplyGroup.values) presetGroup(group),
        TextField(
          controller: fields['replyRules'],
          readOnly: busy,
          focusNode: _customFocus,
          minLines: 3,
          maxLines: 10,
          autocorrect: false,
          enableSuggestions: false,
          smartDashesType: SmartDashesType.disabled,
          smartQuotesType: SmartQuotesType.disabled,
          textAlignVertical: LabelledField.text,
          decoration: const InputDecoration(
            labelText: 'Custom rules',
            hintText: 'very cold / freezing, icy\nliterally /',
            helperText:
                'One rule per line. Put the word, phrase or regex before a slash and separate replacement choices with commas. Leave the slash last to remove the text. Replies may start typing a little later.',
            helperMaxLines: 12,
          ),
        ),
      ],
      if (section == 'scene') ...[
        if (f.roomLabel == null)
          switchRow(
            'Real date and time',
            realTime,
            (value) => setState(() => realTime = value),
            detail: 'This Figure sees when your messages were sent',
            padding: EdgeInsets.zero,
          ),
        field('scene'),
        field('lore'),
        TextFormField(
          initialValue: loreSample,
          textAlignVertical: LabelledField.text,
          decoration: const InputDecoration(labelText: 'Test lore'),
          onChanged: (v) => setState(() => loreSample = v),
        ),
        ValueListenableBuilder(
          valueListenable: fields['lore']!,
          builder: (_, _, _) => Text(lorePreview()),
        ),
      ],
      if (section == 'portrait') portraitPicker(),
      if (section == 'speech') ...[
        rowCard([
          feature(
            'voice',
            'Speech voice',
            'System, cloud, voice samples and preview',
          ),
          feature(
            'audio',
            'Playback settings',
            'All Figures · Speed and automatic playback',
          ),
        ]),
      ],
      if (section == 'room') ...[
        if (widget.screens.containsKey('figure.export'))
          feature(
            'figure.export',
            'Export editable Figure',
            'Save a portable copy',
          ),
        feature('weather', 'Weather', 'Town, units and local conditions'),
        feature('memory', 'Memory', 'Review and manage memories'),
        feature('diary', 'Diary', 'Reflection and proactive memories'),
        feature(
          'history',
          'Conversation history',
          'Browse conversation branches',
        ),
      ],
      if (section == 'room' && widget.screens.containsKey('figure.erase'))
        actionRow(
          'Erase history',
          widget.screens['figure.erase'],
          icon: Icons.history,
          destructive: true,
        ),
      if (section == 'room' && widget.screens.containsKey('figure.delete'))
        actionRow(
          f.roomLabel == null ? 'Delete Figure' : 'Delete What If',
          widget.screens['figure.delete'],
          destructive: true,
          icon: Icons.delete_outline,
        ),
      if (section == 'models')
        rowCard([for (final role in ModelRole.values) modelRow(role)]),
      if (section == 'soul-engine') ...soulFields(),
      if (section == 'prompt') ...[
        Text(
          compiled != null
              ? 'The Actor reads the compiled identity and voice with your current Scene & world settings.'
              : 'Figure prompt with your current edits. Each turn adds relevant memories, lore, directions and transcript.',
          style: technical,
        ),
        SelectableText.rich(
          promptSpan(
            preview(),
            style: technical.copyWith(color: paper, fontSize: 14),
          ),
        ),
      ],
    ];
    final stoppable = working == 'Compiling' && widget.stop != null;
    return PopScope<bool>(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) cancel();
      },
      child: ExitGuard(
        // A save or compile that is still running would be lost as well.
        unsaved: () => dirty || busy,
        question: 'Discard Figure changes?',
        child: CallbackShortcuts(
          bindings: {
            KeepShortcut.save.binding: () {
              if (!busy && !pickingPortrait) save();
            },
          },
          child: KeepBackdrop(
            child: Scaffold(
              backgroundColor: Colors.transparent,
              appBar: PageBar(
                // Cancel already owns dismissal. Leave room for the name.
                back: MediaQuery.sizeOf(context).width >= 600,
                title: Text(
                  widget.creating ? 'Create a Figure' : f.roomCaption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                actions: [
                  identifiedControl(
                    stoppable ? 'keep.editor.stop' : 'keep.editor.cancel',
                    TextButton(
                      onPressed: stoppable
                          ? widget.stop
                          : busy
                          ? null
                          : cancel,
                      child: Text(stoppable ? 'Stop' : 'Cancel'),
                    ),
                  ),
                  identifiedControl(
                    'keep.editor.save',
                    FilledButton(
                      onPressed: busy || pickingPortrait ? null : save,
                      child: const Text('Save'),
                    ),
                  ),
                  const SizedBox(width: Space.s),
                ],
              ),
              body: SafeArea(
                top: false,
                child: AbsorbPointer(
                  absorbing: busy,
                  child: SectionWorkspace(
                    prefix: 'keep.figure.section',
                    labels: sections,
                    current: section,
                    select: selectSection,
                    child: SingleChildScrollView(
                      key: PageStorageKey(section),
                      padding: EdgeInsets.fromLTRB(
                        MediaQuery.sizeOf(context).width < 600 ? Space.l : 20,
                        fieldGap(context),
                        MediaQuery.sizeOf(context).width < 600 ? Space.l : 20,
                        32,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: fieldGap(context),
                        children: [
                          if (working == 'Compiling') ...[
                            LinearProgressIndicator(key: noticeKey),
                            const Text(
                              'Compiling the Figure… This may take a few minutes.',
                            ),
                          ] else if (problem != null)
                            KeyedSubtree(
                              key: noticeKey,
                              child: problemText(context, problem!),
                            ),
                          if (widget.creating && compileFailed && !busy)
                            TextButton(
                              onPressed: () => save(manual: true),
                              child: const Text('Continue without compiling'),
                            ),
                          ...content,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget feature(String id, String label, String detail) => actionRow(
    label,
    widget.screens[id],
    detail: detail,
    trailing: const Icon(Icons.chevron_right),
  );

  Future<void> requestCompile() async {
    if ((compiled?.edited != null ||
            words[mode] != null && words[mode]!.text != compiled?.text) &&
        !await confirm(
          context,
          'Replace your edits?',
          action: 'Compile again',
          detail:
              'A successful compile replaces the entire compiled text for this mode.',
        )) {
      return;
    }
    if (mounted) await save(compile: true);
  }

  List<Widget> soulFields() {
    final saved = compiled;
    final dates = MaterialLocalizations.of(context);
    String date(int ms) =>
        dates.formatCompactDate(DateTime.fromMillisecondsSinceEpoch(ms));
    return [
      rowCard([modelRow(ModelRole.soul)]),
      field('revisionDirection'),
      formSection([
        const Text('Actor size', style: heading),
        choiceBand(
          const ['standard', 'light'],
          size,
          (id) => id == 'light' ? 'Light' : 'Standard',
          (id) => setState(() => sizes[mode] = id),
          identifier: (id) => 'keep.soul.size.$id',
        ),
        const Text(
          'Standard keeps more detail. Light aims for half the length for smaller models. Used the next time you compile.',
          style: TextStyle(color: supportingText),
        ),
      ], spacing: wrapGap),
      Text(
        [
          'After Dark ${afterDark ? 'on' : 'off'}',
          if (saved == null)
            'Using authored fields'
          else ...[
            'Compiled ${date(saved.at)} by ${saved.model}',
            if (saved.edited case final edited?) 'Edited ${date(edited)}',
            if (soulOutdated(draft(saved)))
              'Your notes changed since. Recompile to use them.',
          ],
        ].join(' · '),
        style: const TextStyle(color: supportingText, fontSize: 13),
      ),
      if (widget.creating)
        const Text(
          'With a Soul model selected, Save compiles this Figure once.',
        ),
      if (!widget.creating)
        Wrap(
          spacing: wrapGap,
          runSpacing: wrapGap,
          children: [
            if (saved != null)
              FutureBuilder(
                future: selection(ModelRole.soul),
                builder: (_, s) => ValueListenableBuilder(
                  valueListenable: fields['revisionDirection']!,
                  builder: (_, direction, _) => identifiedControl(
                    'keep.soul.revise',
                    actionButton(
                      'Save & revise',
                      !busy &&
                              direction.text.trim().isNotEmpty &&
                              s.data?.value.model.isNotEmpty == true
                          ? () => save(compile: true, revise: true)
                          : null,
                      button: FilledButton.tonalIcon,
                      icon: Icons.edit_note,
                    ),
                  ),
                ),
              ),
            FutureBuilder(
              future: selection(ModelRole.soul),
              builder: (_, s) => identifiedControl(
                'keep.soul.compile',
                actionButton(
                  saved == null ? 'Save & compile' : 'Save & recompile',
                  !busy && s.data?.value.model.isNotEmpty == true
                      ? requestCompile
                      : null,
                  button: OutlinedButton.icon,
                  icon: Icons.auto_awesome_outlined,
                ),
              ),
            ),
            if (removed.contains(mode))
              actionButton(
                'Undo removal',
                () => setState(() => removed.remove(mode)),
              ),
          ],
        ),
      if (saved != null)
        const Text(
          'Revise sends the current manuscript, including your edits, and the source notes to the Soul model. Recompile starts from the notes alone. Both replace this mode’s manuscript on success.',
          style: TextStyle(color: supportingText),
        ),
      if (saved != null)
        identifiedControl(
          'keep.soul.text',
          TextField(
            readOnly: busy,
            controller: words.putIfAbsent(
              mode,
              () => PromptController(text: saved.text),
            ),
            textAlignVertical: LabelledField.text,
            decoration: const InputDecoration(
              labelText: 'Compiled Figure',
              alignLabelWithHint: true,
            ),
            style: userWriting,
            maxLines: null,
          ),
        ),
      if (saved != null)
        Align(
          alignment: Alignment.centerLeft,
          child: identifiedControl(
            'keep.soul.remove',
            TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: muted),
              onPressed: () => setState(() => removed.add(mode)),
              icon: const Icon(Icons.delete_outline, size: 16),
              label: const Text('Remove compiled Figure'),
            ),
          ),
        ),
      const Text(
        'Save keeps manual edits. Scene, key knowledge and response directive changes apply without recompiling.',
        style: TextStyle(color: supportingText),
      ),
    ];
  }
}

class ModelEditor extends StatefulWidget {
  final Vault vault;
  final String scope;
  final String title;
  final ModelSettings initial;
  final bool following;
  final ValueChanged<ModelSettings?>? stage;
  final ModelRole role;
  const ModelEditor(
    this.vault,
    this.scope,
    this.title,
    this.initial, {
    super.key,
    this.following = false,
    this.stage,
    this.role = ModelRole.actor,
  });
  @override
  State<ModelEditor> createState() => _ModelEditorState();
}

// Model settings are draft controls for a particular offering, not universal
// controls for the Figure. Switching provider/model may change supported
// reasoning, context and sampler settings. Keep the offering's own preference
// identity so returning to it restores choices without carrying incompatible
// controls from another model. The shared model and each Figure override are
// independent, including a deliberately unspecified temperature.
class _OfferingDraft {
  final String provider;
  String model, budget, capacity, temperature, effort;
  bool images, thinking;

  _OfferingDraft(ModelSettings saved, {String? ref, String? id})
    : provider = ref ?? saved.endpoint,
      model = id ?? saved.model,
      budget = '${saved.budget}',
      capacity = '${saved.capacity}',
      temperature = saved.temperature?.toString() ?? '',
      effort = saved.effort,
      images = saved.acceptsImages,
      thinking = !saved.pin.endsWith('no-thinking');

  void typeModel(String id) {
    model = id;
    effort = 'default';
    images = false;
    thinking = true;
  }

  ModelSettings settings(ProviderAccount? a) {
    if (a == null || model.trim().isEmpty) {
      throw const FormatException('Choose a configured provider and model.');
    }
    final cap = positive(capacity),
        out = positive(budget),
        temp = double.tryParse(temperature);
    if (cap == null || out == null) {
      throw const FormatException(
        'Enter a whole number for Output budget and for Context.',
      );
    }
    if (out >= cap || (a.context != null && out >= a.context!)) {
      throw const FormatException(
        'Output must fit inside both model and account context limits.',
      );
    }
    if (temperature.isNotEmpty &&
        (temp == null || !temp.isFinite || temp < 0 || temp > 2)) {
      throw const FormatException('Temperature must be between 0 and 2.');
    }
    if (!a.config.efforts.contains(effort)) {
      throw const FormatException('Select a supported reasoning level.');
    }
    return ModelSettings(
      endpoint: provider,
      model: model.trim(),
      capacity: cap,
      budget: out,
      pin: [if (images) 'vision', if (!thinking) 'no-thinking'].join('-'),
      temperature: a.config.parameters.contains('temperature') ? temp : null,
      effort: effort,
    );
  }
}

class _ModelEditorState extends State<ModelEditor>
    with PageOperation<ModelEditor> {
  // A compiled Figure with its reasoning runs far past a reply. Its source
  // still needs room in a small context.
  int _outputRoom(int capacity) => widget.role == ModelRole.soul
      ? min(soulOutputBudget, capacity ~/ 2)
      : 4300;

  late var draft = _OfferingDraft(widget.initial);
  int fieldRevision = 0;
  List<ProviderAccount> accounts = [];
  // Until the key store answers, an empty list does not mean no provider.
  bool loaded = false;
  ProviderAccount? get account =>
      accounts.where((a) => a.config.ref == draft.provider).firstOrNull;

  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload() async {
    try {
      final rows = await ProviderAccount.all();
      if (mounted) {
        setState(() {
          accounts = rows;
          loaded = true;
        });
      }
    } catch (e) {
      if (mounted) setState(() => problem = failureText(e));
    }
  }

  /// The controls this role last used with an offering, else the ones its
  /// catalog states. What the catalog states now is the limit for both.
  Future<_OfferingDraft> offering(ProviderAccount a, CatalogModel m) async {
    final row = await widget.vault.db.getOptional(
      'SELECT value FROM preferences WHERE key=?',
      [modelPreference(widget.role.scope(widget.scope), a.config.ref, m.id)],
    );
    final saved = row == null
        ? ModelSettings(
            endpoint: a.config.ref,
            model: m.id,
            capacity: m.context ?? 16384,
            budget: _outputRoom(m.context ?? 16384),
            pin: m.vision == true ? 'vision' : '',
          )
        : ModelSettings.from(jsonDecode(row['value']));
    final next = _OfferingDraft(saved, ref: a.config.ref, id: m.id);
    if (m.context case final known? when saved.capacity > known) {
      next.capacity = '$known';
    }
    return next;
  }

  void useOffering(_OfferingDraft next, ProviderAccount a, CatalogModel m) {
    final cap = int.tryParse(next.capacity) ?? m.context ?? 16384;
    final ceiling = a.context != null && a.context! < cap ? a.context! : cap;
    next.capacity = cap.toString();
    if (ceiling > 1) {
      final budget = int.tryParse(next.budget) ?? 4300;
      next.budget = budget.clamp(1, ceiling - 1).toString();
    }
    next.thinking = m.thinking ?? true;
    if (!next.thinking || !a.config.efforts.contains(next.effort)) {
      next.effort = 'default';
    }
    setState(() {
      draft = next;
      fieldRevision++;
    });
  }

  Future<void> selectProvider(String ref) async {
    final next = _OfferingDraft(
      ModelSettings(endpoint: ref, budget: _outputRoom(16384)),
    );
    setState(() {
      draft = next;
      fieldRevision++;
      problem = null;
    });
    // Suggest only what the account can send with its permissive hosts.
    final chosen = account!;
    // The owner can choose again or type a model while this one is looked up.
    bool settled() =>
        !mounted || !identical(next, draft) || next.model.isNotEmpty;
    try {
      final list = await recommendations(
        widget.vault,
        chosen.config.id,
        widget.role,
      ).first;
      if (settled()) return;
      final rules = await HostRules.read(widget.vault.db);
      if (settled()) return;
      final model = list.ids
          .where((id) => rules.route(chosen, id).eligible.isNotEmpty)
          .firstOrNull;
      if (model == null) return;
      final listed = (await chosen.models())
          .where((m) => m.id == model)
          .firstOrNull;
      if (settled()) return;
      final offer = listed ?? CatalogModel(model);
      final controls = await offering(chosen, offer);
      if (settled()) return;
      useOffering(controls, chosen, offer);
      final incomplete = ProviderAccount.statusProblems[chosen.config.id];
      if (incomplete != null) setState(() => problem = incomplete);
    } catch (e) {
      if (mounted && identical(next, draft)) {
        setState(() => problem = presentFailure(e));
      }
    }
  }

  Future<void> pick() async {
    final opened = draft;
    final picked = await dialog<ModelChoice>(
      context,
      edge: true,
      (_) => ModelPicker(
        account ?? accounts.first,
        widget.vault,
        widget.role,
        accounts: accounts,
        selected: opened.model,
      ),
      name: 'model.catalog',
    );
    if (picked == null || !mounted || !identical(opened, draft)) return;
    final (a, m) = picked;
    var next = opened;
    // Re-selecting the open model keeps unsaved controls.
    if (m.id != opened.model || a.config.ref != opened.provider) {
      next = await offering(a, m);
      // The picker and the preference read can both outlive their opening draft.
      // A later provider selection owns the controls even if this older read
      // finishes last.
      if (!mounted || !identical(opened, draft)) return;
    }
    useOffering(next, a, m);
  }

  Future<void> save() => attempt(() async {
    final selection = draft.settings(account);
    if (widget.stage != null) {
      widget.stage!(selection);
    } else {
      await widget.vault.saveModel(widget.scope, selection, role: widget.role);
    }
    return true;
  });

  @override
  Widget build(BuildContext context) {
    final a = account;
    final browse = accounts.any((p) => p.config.json.containsKey('discovery'));
    Future<void> manageProviders() async {
      await openProviders(context, widget.vault);
      if (mounted) await reload();
    }

    Future<void> browseModels() => run('Browse models', pick);
    keepNavigation.links(context, {
      'providers': manageProviders,
      if (browse && !busy) 'model.catalog': browseModels,
    });
    return editorDialog(
      context,
      title: widget.title,
      action: widget.stage == null ? 'Save' : 'Apply to draft',
      fieldsKey: ValueKey(fieldRevision),
      problem: problem,
      save: busy ? null : save,
      fields: [
        if (widget.scope != everyFigureId)
          formSection(
            [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: controlGap,
                children: [
                  Text(
                    widget.following
                        ? 'Using the default model'
                        : 'Figure override',
                    style: heading,
                  ),
                  if (!widget.following)
                    actionButton(
                      'Use default',
                      busy
                          ? null
                          : () => attempt(() async {
                              if (widget.stage != null) {
                                widget.stage!(null);
                                return true;
                              }
                              await widget.vault.useDefault(
                                widget.scope,
                                role: widget.role,
                              );
                              return true;
                            }),
                    ),
                ],
              ),
              Text(
                widget.stage == null
                    ? 'Save to use these settings for this Figure.'
                    : 'Save the Figure to apply these settings.',
                style: const TextStyle(color: muted),
              ),
            ],
            align: CrossAxisAlignment.stretch,
            spacing: 4,
          ),
        if (loaded && a == null && draft.model.isNotEmpty)
          actionRow(
            'Reassign ${draft.model}',
            null,
            icon: Icons.link_off,
            // A model from a card or backup can arrive without a provider.
            detail: draft.provider.isEmpty
                ? 'Its provider is not set up on this device. Choose another below or add it.'
                : 'Its provider, ${draft.provider.replaceFirst('provider:', '')}, is not set up on this device. Choose another below or add it.',
          ),
        // The three choices that make a model, each with its tool beside it:
        // the account, the model, and how that model writes.
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          spacing: wrapGap,
          children: [
            Expanded(
              child: !loaded
                  ? const SizedBox.shrink()
                  : accounts.isEmpty
                  ? const Text('No provider yet. Add one to choose a model.')
                  : identifiedControl(
                      'keep.model.provider',
                      optionField(
                        'Provider',
                        a?.config.ref,
                        accounts.map((p) => p.config.ref),
                        selectProvider,
                        display: (v) =>
                            accounts.firstWhere((p) => p.config.ref == v).label,
                      ),
                    ),
            ),
            roundButton(
              'Manage providers',
              const Icon(Icons.settings_outlined),
              manageProviders,
            ),
          ],
        ),
        if (a != null)
          draftField(
            'keep.model.id',
            'Model',
            draft.model,
            (id) => setState(() => draft.typeModel(id)),
            maxLines: 3,
            wrapSingleLine: true,
          ),
        if (browse || a != null && draft.model.trim().isNotEmpty)
          Wrap(
            spacing: wrapGap,
            runSpacing: wrapGap,
            children: [
              if (browse)
                identifiedControl(
                  'keep.model.browse',
                  actionButton(
                    'Browse models',
                    busy ? null : browseModels,
                    button: OutlinedButton.icon,
                    icon: Icons.search,
                  ),
                ),
              if (a != null && draft.model.trim().isNotEmpty)
                actionButton(
                  'Serving hosts',
                  () =>
                      manageRoute(context, widget.vault, a, draft.model.trim()),
                  button: OutlinedButton.icon,
                  icon: Icons.dns_outlined,
                ),
            ],
          ),
        if (a != null) ...[
          DefaultTextStyle.merge(
            style: heading,
            child: explainedLabel(
              'Generation',
              'Context is the total token space available to the model. Reserving more for the reply leaves less for input. The output budget is a ceiling, not a requested length. Larger requests and longer replies may cost more. Temperature changes sampling variability when supported. Leave it empty to use the value the model’s maker recommends, when there is one. Reasoning effort is interpreted by the provider and may use extra tokens.',
            ),
          ),
          _pairs(context, [
            if (draft.thinking && a.config.efforts.length > 1)
              optionField(
                'Reasoning',
                a.config.efforts.contains(draft.effort) ? draft.effort : null,
                a.config.efforts,
                (v) => setState(() => draft.effort = v),
                display: (v) => v == 'default' ? 'Default' : v,
              ),
            if (a.config.parameters.contains('temperature'))
              draftField(
                'keep.model.temperature',
                'Temperature',
                draft.temperature,
                (v) => draft.temperature = v,
                hint: 'Default',
              ),
            countField(
              'keep.model.budget',
              'Output budget',
              draft.budget,
              (v) => draft.budget = v,
              unit: 'tokens',
            ),
            countField(
              'keep.model.capacity',
              'Context',
              draft.capacity,
              (v) => draft.capacity = v,
              unit: 'tokens',
            ),
          ]),
          switchRow(
            'Model accepts images',
            draft.images,
            (v) => setState(() => draft.images = v),
            padding: EdgeInsets.zero,
          ),
        ],
      ],
    );
  }
}

/// Short fields two to a line, or one where large text needs the width. An
/// odd one out takes the whole line.
Widget _pairs(BuildContext context, List<Widget> fields) {
  final single = MediaQuery.textScalerOf(context).scale(16) > 20;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: fieldGap(context),
    children: single
        ? fields
        : [
            for (var i = 0; i < fields.length; i += 2)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: controlGap,
                children: [
                  Expanded(child: fields[i]),
                  if (i + 1 < fields.length) Expanded(child: fields[i + 1]),
                ],
              ),
          ],
  );
}

/// Says what a choice without a visible label sets. A screen reader would
/// hear its value alone.
Widget _named(String label, Widget choice) => MergeSemantics(
  child: Semantics(label: label, child: choice),
);

final _horizons = Memory.horizons.keys.toList(growable: false);

// This library is a live view of committed memories. A one-shot initial query
// once left a fresh Galaxy showing an empty library after successful writes;
// the subscription fixed additions and forgetting. Saving,
// pinning, retirement and forgetting have different meanings for retrieval and
// erase; do not treat a missing row as permission to recreate it from a stale editor.
class MemoriesPage extends StatefulWidget {
  final Figure figure;
  final Vault vault;
  final Conversation session;
  final VaultSync sync;
  const MemoriesPage(
    this.vault,
    this.figure,
    this.session,
    this.sync, {
    super.key,
  });
  @override
  State<MemoriesPage> createState() => _MemoriesPageState();
}

class _MemoriesPageState extends State<MemoriesPage> {
  bool suggesting = false, pinnedOnly = false;
  int filterRevision = 0;
  String search = '', sort = 'Pinned first', horizonFilter = 'All';
  // The outcome or the failure is reported the same way.
  Future<void> suggest() async {
    setState(() => suggesting = true);
    final outcome = await widget.session
        .reflect(widget.figure.id, widget.sync, memoryOnly: true)
        .then<Object>((summary) => summary, onError: (Object e) => e);
    if (!mounted) return;
    setState(() => suggesting = false);
    notify(context, outcome);
  }

  // Promise and correction reviews can start with the original speaker's
  // wording. Keep this potentially large text in the library query alone.
  // Local saves, Director writes, and sync all change this library. Observe
  // the commit itself so an open page cannot retain an earlier empty result.
  late final entries = widget.vault.db
      .watch(
        """
      SELECT m.*, CASE WHEN m.kind IN ('Promise','Correction') THEN
        (SELECT group_concat(msg.body, char(10)) FROM json_each(m.sources) src
         JOIN messages msg ON msg.id=src.value AND msg.figure=m.figure)
        END AS original FROM memories m WHERE m.figure=? ORDER BY m.pinned DESC,m.rowid DESC""",
        parameters: [widget.figure.id],
      )
      .map(
        (rows) => [
          // Fold case and accents once per commit, not on every keystroke.
          for (final row in rows)
            (
              memory: Memory.fromRow(row),
              text: searchText(
                '${row['kind']} ${row['body']} ${row['chapter']} ${row['original'] ?? ''}',
              ),
              body: searchText(row['body']),
            ),
        ],
      );
  Future<void> edit([Memory? m]) async {
    var eventDate = m?.eventDate;
    var body = m?.body ?? '',
        kind = m?.kind ?? Memory.kinds.first,
        trigger = m?.trigger ?? '',
        sample = '',
        horizon = m?.horizon ?? 'Weekly',
        chapter = m?.chapter ?? '',
        retired = m?.retired ?? false;
    // The regex sample is a scratch field, not part of the memory, so typing
    // there alone does not make Back ask before closing.
    final opened = (eventDate, body, kind, trigger, horizon, chapter, retired);
    RegExp pattern() => RegExp(trigger, caseSensitive: false, unicode: true);
    String regexPreview() {
      if (trigger.isEmpty) return '';
      try {
        return pattern().hasMatch(sample) ? 'Matches' : 'No match';
      } on FormatException catch (e) {
        return e.message;
      }
    }

    await editDraft<bool>(
      context,
      m == null ? 'Add memory' : 'Edit memory',
      changed: () =>
          (eventDate, body, kind, trigger, horizon, chapter, retired) != opened,
      fields: (context, change, _) => [
        draftField(
          'keep.memory.body',
          'Memory',
          body,
          (v) => body = v,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
        ),
        optionField('Kind', kind, Memory.kinds, (v) => change(() => kind = v)),
        optionField(
          'Horizon',
          horizon,
          _horizons,
          (v) => change(() => horizon = v),
        ),
        Row(
          children: [
            Expanded(
              child: TextButton.icon(
                icon: const Icon(Icons.calendar_today_outlined),
                label: Text('Event date · ${eventDate ?? "not set"}'),
                onPressed: () async {
                  final day = await showDatePicker(
                    context: context,
                    builder: datePickerFields,
                    helpText: 'Event date',
                    firstDate: DateTime(1),
                    lastDate: DateTime(9999, 12, 31),
                    initialDate: eventDate == null
                        ? null
                        : DateTime.tryParse(eventDate!),
                  );
                  if (day != null && context.mounted) {
                    change(
                      () => eventDate = day.toIso8601String().split('T').first,
                    );
                  }
                },
              ),
            ),
            if (eventDate != null)
              IconButton(
                tooltip: 'Clear event date',
                icon: const Icon(Icons.close),
                onPressed: () => change(() => eventDate = null),
              ),
          ],
        ),
        if (m?.learnedAt case final int learned)
          Text(
            'Learned ${DateTime.fromMicrosecondsSinceEpoch(learned).toIso8601String().split("T").first}',
          ),
        draftField(
          'keep.memory.chapters',
          'Chapters (one per line)',
          chapter,
          (v) => chapter = v,
          maxLines: 3,
        ),
        draftField(
          'keep.memory.trigger',
          'Retrieval regex (optional)',
          trigger,
          (v) => change(() => trigger = v),
        ),
        if (trigger.isNotEmpty)
          draftField(
            'keep.memory.sample',
            'Try a message',
            sample,
            (v) => change(() => sample = v),
            helper: regexPreview(),
          ),
        if (m != null)
          ..._sourceLinks(context, widget.vault, widget.figure.id, m),
        switchRow('Retired', retired, (v) => change(() => retired = v)),
      ],
      accept: () {
        if (body.trim().isEmpty) {
          throw const FormatException('Enter the memory.');
        }
        try {
          pattern();
        } on FormatException catch (e) {
          throw FormatException('Check the retrieval regex. ${e.message}');
        }
        return true;
      },
      commit: (_) async {
        final saved = await widget.vault.saveMemory(
          widget.figure.id,
          original: m,
          kind: kind,
          body: body.trim(),
          trigger: trigger,
          horizon: horizon,
          eventDate: eventDate,
          chapter: distinctLines(chapter),
          retired: retired,
        );
        if (!saved) {
          throw StateError(
            'This memory changed or was deleted. Reopen it to edit.',
          );
        }
        if (m != null) widget.session.forgetEvidence({widget.figure.id});
        return true;
      },
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: entries,
    builder: (_, snapshot) => ReadingPage(
      appBar: PageBar(
        title: Text('Memory · ${widget.figure.name}'),
        actions: [
          contextHelp(
            'Memory',
            'Keep looks for relevant memories on this branch. Pinned memories stay eligible. Recollection summarizes older exchanges for the model while leaving the transcript readable. Retiring one keeps it in the library but stops using it in replies. Deleting one is permanent. A suggestion sends recent conversation to the Director and may cost money.',
          ),
          actionIcon(
            'Suggest a memory from recent conversation',
            Icons.auto_awesome_outlined,
            suggesting ? null : suggest,
          ),
        ],
      ),
      floatingActionButton: snapshot.data?.isNotEmpty == true
          ? FloatingActionButton(
              onPressed: edit,
              tooltip: 'Add memory',
              child: const Icon(Icons.add),
            )
          : null,
      body: dataView(snapshot, (rows) {
        if (rows.isEmpty) {
          return emptyState(
            'No memories yet.',
            detail:
                'Add a fact to pin it, or ask the Director for a suggestion after a conversation.',
            action: actionButton('Add memory', edit, icon: Icons.add),
          );
        }
        final query = searchText(search.trim());
        final matches = rows
            .where(
              (e) =>
                  (!pinnedOnly || e.memory.pinned) &&
                  (horizonFilter == 'All' ||
                      e.memory.horizon == horizonFilter) &&
                  e.text.contains(query),
            )
            .toList();
        if (sort == 'Alphabetical') {
          matches.sort((a, b) => a.body.compareTo(b.body));
        }
        if (sort == 'Chapter') {
          matches.sort((a, b) => a.memory.chapter.compareTo(b.memory.chapter));
        }
        return ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 84),
          itemCount: matches.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return formSection(
                [
                  TextFormField(
                    key: ValueKey(filterRevision),
                    initialValue: search,
                    decoration: searchDecoration('Find a memory'),
                    onChanged: (v) => setState(() => search = v),
                  ),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 16,
                    runSpacing: 8,
                    children: [
                      FilterChip(
                        label: const Text('Pinned'),
                        selected: pinnedOnly,
                        onSelected: (v) => setState(() => pinnedOnly = v),
                      ),
                      _named(
                        'Horizon',
                        inlineChoice(
                          horizonFilter,
                          ['All', ..._horizons],
                          (v) => v,
                          (v) => setState(() => horizonFilter = v),
                          expand:
                              MediaQuery.textScalerOf(context).scale(16) > 20,
                        ),
                      ),
                      _named(
                        'Sort',
                        inlineChoice(
                          sort,
                          const ['Pinned first', 'Alphabetical', 'Chapter'],
                          (v) => v,
                          (v) => setState(() => sort = v),
                          expand:
                              MediaQuery.textScalerOf(context).scale(16) > 20,
                        ),
                      ),
                    ],
                  ),
                  if (matches.isEmpty) ...[
                    const Text('No matching memories.'),
                    actionButton(
                      'Clear filters',
                      () => setState(() {
                        search = '';
                        pinnedOnly = false;
                        horizonFilter = 'All';
                        filterRevision++;
                      }),
                      icon: Icons.filter_alt_off_outlined,
                    ),
                  ],
                ],
                spacing: controlGap,
                padding: const EdgeInsets.only(bottom: controlGap),
              );
            }
            final m = matches[index - 1].memory;
            final remove = actionIcon(
              'Delete memory',
              Icons.delete_outline,
              () async {
                if (await confirm(
                  context,
                  'Delete this memory?',
                  detail:
                      'This permanently deletes the memory, even if pinned, here and on every paired device. It cannot be undone.',
                )) {
                  try {
                    await widget.vault.deleteMemory(widget.figure.id, m.id);
                    widget.session.forgetEvidence({widget.figure.id});
                  } catch (e) {
                    if (context.mounted) notify(context, e);
                  }
                }
              },
              destructive: true,
            );
            final pin = IconButton(
              isSelected: m.pinned,
              tooltip: m.pinned ? 'Unpin memory' : 'Pin memory',
              icon: const Icon(Icons.push_pin_outlined),
              selectedIcon: const Icon(Icons.push_pin),
              onPressed: () async {
                try {
                  await widget.vault.setMemoryPin(
                    widget.figure.id,
                    m.id,
                    !m.pinned,
                  );
                } catch (e) {
                  if (context.mounted) notify(context, e);
                }
              },
            );
            final content = formSection([
              Text(m.body, style: reading),
              Text(
                [
                  m.kind,
                  m.horizon,
                  if (m.chapter.isNotEmpty) m.chapter,
                  if (m.retired) 'Retired',
                  m.eventDate ?? 'No date',
                ].join(' · '),
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: muted),
              ),
              if (m.horizon != 'Lifetime')
                for (final name in const LineSplitter().convert(m.chapter))
                  actionButton('Close $name', () async {
                    if (await confirm(
                      context,
                      'Move chapter “$name” to Lifetime?',
                      action: 'Close chapter',
                    )) {
                      try {
                        await widget.vault.db.execute(
                          "UPDATE memories SET horizon='Lifetime' WHERE figure=? AND instr(char(10)||chapter||char(10),char(10)||?||char(10))>0",
                          [widget.figure.id, name],
                        );
                      } catch (e) {
                        if (context.mounted) notify(context, e);
                      }
                    }
                  }),
            ], spacing: 4);
            return Card(
              child: InkWell(
                borderRadius: curve,
                onTap: () => edit(m),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                  child: LayoutBuilder(
                    builder: (_, box) {
                      final narrow = box.maxWidth < 480;
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          Expanded(child: content),
                          Wrap(
                            direction: narrow ? Axis.vertical : Axis.horizontal,
                            spacing: 4,
                            children: narrow ? [pin, remove] : [remove, pin],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            );
          },
        );
      }),
    ),
  );
}

const requestTabs = {'prompt': 'Prompt', 'reply': 'Reply', 'trace': 'Trace'};

class Inspector extends StatefulWidget {
  final Conversation session;
  final String initialTab;
  const Inspector(this.session, {this.initialTab = 'prompt', super.key});
  @override
  State<Inspector> createState() => _InspectorState();
}

class _InspectorState extends State<Inspector> {
  Inference? selected;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, _) {
      final records = widget.session.evidence;
      if (!records.contains(selected)) selected = null;
      final e = selected ?? records.lastOrNull;
      if (e == null) {
        keepNavigation.sections(
          context,
          current: () => 'last-request',
          choices: const {},
        );
      }
      return ReadingPage(
        appBar: PageBar(
          title: const Text('Last Request'),
          actions: [
            if (records.length > 1)
              KeepMenu(
                tooltip: 'Request history',
                icon: const Icon(Icons.history),
                sections: [
                  [
                    for (final r in records.reversed)
                      KeepMenuAction(
                        '${TimeOfDay.fromDateTime(r.started).format(context)} · ${r.operation}',
                        Icons.receipt_long_outlined,
                        () => setState(() => selected = r),
                        current: r == e,
                      ),
                  ],
                ],
              ),
            if (e != null)
              KeepMenu(
                tooltip: 'Evidence options',
                icon: const Icon(Icons.more_horiz),
                sections: [
                  [
                    KeepMenuAction(
                      'Clear session evidence',
                      Icons.delete_outline,
                      () {
                        selected = null;
                        widget.session.forgetEvidence();
                      },
                    ),
                  ],
                ],
              ),
          ],
        ),
        body: e == null
            ? emptyState(
                'No requests in this session.',
                detail:
                    'After a model request, return here to inspect what Keep sent and received.',
              )
            : _RequestDetails(
                e,
                widget.session.vault,
                widget.initialTab,
                key: ObjectKey(e),
              ),
      );
    },
  );
}

class _RequestDetails extends StatefulWidget {
  final Inference record;
  final Vault vault;
  final String initialTab;
  const _RequestDetails(this.record, this.vault, this.initialTab, {super.key});
  @override
  State<_RequestDetails> createState() => _RequestDetailsState();
}

class _RequestDetailsState extends State<_RequestDetails> {
  // A router request that waited in the account queue is replaced by the one
  // that names the chosen hosts (Conversation.infer). Its messages stay.
  String? _decoded;
  late Map<String, dynamic> _request;
  Map<String, dynamic> get request {
    final text = widget.record.request;
    if (!identical(text, _decoded)) {
      _request = jsonDecode(text);
      _decoded = text;
    }
    return _request;
  }

  late final messages = [
    if (request['system'] != null)
      {'role': 'system', 'content': request['system']},
    if (request['systemInstruction'] case {'parts': final parts})
      {'role': 'system', 'content': parts},
    for (final item in request['contents'] ?? [])
      {'role': item['role'], 'content': item['parts']},
    ...?(request['messages'] ?? request['input']) as List?,
  ];

  String promptContent(dynamic content) => content is List
      ? content
            .map(
              // A Gemini image part has neither a text nor a type.
              (part) =>
                  part['text'] ??
                  '[${part["type"] ?? "attachment"} · see exact request]',
            )
            .join('\n')
      : content.toString();

  @override
  Widget build(BuildContext context) {
    final e = widget.record;
    final block = context.detail;
    const inset = EdgeInsets.all(8);
    // requestBytes is set only when the body goes on the wire (conversation
    // .dart, _Flight.post). Before that, a router envelope's provider.only
    // still lists every allowed host, blocked ones included.
    String unsent(String label) =>
        e.elapsed == null ? 'Prepared $label' : 'Prepared $label · not sent';
    final prompt = ListView.builder(
      padding: inset,
      itemCount: 1 + messages.length,
      itemBuilder: (_, i) {
        if (i == 0) {
          return ListenableBuilder(
            listenable: e,
            builder: (_, _) => block(
              e.requestBytes == null ? unsent('request') : 'Exact request',
              e.request,
              .raw,
            ),
          );
        }
        final message = messages[i - 1];
        return block(
          message['role'].toString().toUpperCase(),
          promptContent(message['content']),
          .prompt,
        );
      },
    );
    return DefaultTabController(
      length: requestTabs.length,
      initialIndex: requestTabs.keys
          .toList()
          .indexOf(widget.initialTab)
          .clamp(0, requestTabs.length - 1),
      child: ListenableBuilder(
        listenable: e,
        child: prompt,
        builder: (context, prompt) {
          final controller = DefaultTabController.of(context);
          final ids = [
            'last-request',
            'last-request.reply',
            'last-request.trace',
          ];
          keepNavigation.sections(
            context,
            current: () => ids[controller.index],
            choices: {
              for (final (i, id) in ids.indexed)
                id: () => controller.animateTo(i),
            },
          );
          return formSection([
            ListTile(
              title: Text(
                e.model ?? request['model'] ?? 'Model request',
                style: heading.copyWith(fontSize: 20),
              ),
              subtitle: Text(
                [
                  e.operation,
                  if (e.status != null) 'HTTP ${e.status}',
                  if (e.dispatch?.requested case final tag?) 'Requested $tag',
                  if (e.stats['Routed backend'] case final host?)
                    'Reported $host',
                  if (e.stats['Reported host (unrecognized)'] case final host?)
                    'Reported $host (unrecognized)',
                  if (e.elapsed != null) '${e.elapsed} ms',
                  ?e.finish,
                ].join(' · '),
                style: technical,
              ),
            ),
            TabBar(
              tabs: [
                for (final tab in requestTabs.entries)
                  Semantics(
                    identifier: 'keep.request.${tab.key}',
                    child: Tab(text: tab.value),
                  ),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  prompt!,
                  ListView(
                    padding: inset,
                    children: [
                      if (e.failure case final diagnosis?)
                        problemText(context, diagnosis)
                      else if (e.error case final failure?)
                        block('Failure', failure),
                      if ((e.visible ?? (e.error == null ? e.preview : null))
                          case final reply?)
                        block('Visible reply', reply)
                      else if (e.error == null)
                        const ListTile(title: Text('Waiting for the reply…')),
                      if (e.response case final response?)
                        block('Raw response', response, .raw),
                      if (e.saved case final saved?) block('Storage', saved),
                    ],
                  ),
                  Builder(
                    builder: (_) => ListView(
                      padding: inset,
                      children: [
                        block(
                          e.requestBytes == null
                              ? unsent('dispatch')
                              : 'Dispatch',
                          [
                            e.endpoint,
                            for (final key in [
                              'provider',
                              'reasoning',
                              'reasoning_effort',
                              'temperature',
                              'top_p',
                              'max_tokens',
                              'max_completion_tokens',
                              // Responses, then Gemini's settings object.
                              'max_output_tokens',
                              'generationConfig',
                            ])
                              if (request.containsKey(key))
                                '$key  ${jsonEncode(request[key])}',
                          ].join('\n'),
                          .exact,
                        ),
                        block(
                          'Timing',
                          [
                            for (final (label, ms) in [
                              ('Preparation', e.preparationMs),
                              ('Connection', e.connectionMs),
                              ('Headers', e.headersMs),
                              ('Account queue', e.queueMs),
                              (
                                'First visible content (including queue)',
                                e.firstTextMs,
                              ),
                              ('Last byte', e.receiveMs),
                            ])
                              if (ms != null) '$label  $ms ms',
                          ].join('\n'),
                        ),
                        if (e.usage != null)
                          block(
                            'Usage and cost',
                            const JsonEncoder.withIndent('  ').convert(e.usage),
                            .exact,
                          ),
                        if (e.rankedCount case final ranked?)
                          ListTile(
                            title: Text(
                              e.requestBytes == null
                                  ? 'Prepared memories'
                                  : 'Memories in the outgoing request',
                            ),
                            subtitle: Text(
                              '${e.retrieved.length} of $ranked ranked entries fit the budget. Inclusion does not establish that the model used a fact.',
                            ),
                          ),
                        for (final m in e.retrieved) ...[
                          block(
                            m.pinned ? '${m.kind} · pinned' : m.kind,
                            m.body,
                          ),
                          ..._sourceLinks(context, widget.vault, e.figure, m),
                        ],
                        if (e.recollection case final note?)
                          block('Recollection', note),
                        if (e.changes.isNotEmpty)
                          block('Transformations', e.changes.join('\n')),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ], align: CrossAxisAlignment.stretch);
        },
      ),
    );
  }
}
