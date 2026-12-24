import 'keep_menu.dart';
import 'navigation.dart' show KeepDestinations, keepNavigation;
import 'dart:io';
import 'package:flutter/services.dart'
    show BasicMessageChannel, PlatformException, StringCodec;
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'figure_reply.dart' show FigureReply;
import 'search.dart';
import 'search_words.dart';
import 'updates.dart';
import 'cloned_voice.dart' show downloaded, removeModel;
import 'dictation.dart';
import 'voice.dart';

Widget _settingsSwitch(
  String label,
  bool value,
  ValueChanged<bool>? change, {
  String? detail,
}) {
  if (!Platform.isWindows) {
    return switchRow(label, value, change, detail: detail);
  }
  // The whole desktop row owns one click, including clicks on the thumb.
  return MergeSemantics(
    child: Semantics(
      toggled: value,
      enabled: change != null,
      child: ListTile(
        enabled: change != null,
        title: Text(label),
        subtitle: detail == null ? null : Text(detail),
        onTap: change == null ? null : () => change(!value),
        trailing: ExcludeFocus(
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: Switch(
                value: value,
                onChanged: change,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// How bright the spots of light behind the page are. The page follows the
/// thumb, and the choice is saved once it is let go.
/// A slider that shows its choice while the thumb moves and saves it on
/// release.
class _PercentSlider extends StatefulWidget {
  final String label, id;
  final double saved, min, max;
  final int divisions;
  final ValueChanged<double> preview;
  final Future<bool> Function(String percent) save;
  const _PercentSlider(
    this.label,
    this.id,
    this.saved, {
    this.min = 0,
    required this.max,
    required this.divisions,
    required this.preview,
    required this.save,
  });
  @override
  State<_PercentSlider> createState() => _PercentSliderState();
}

String _percent(double v) => '${(v * 100).round()}';

class _PercentSliderState extends State<_PercentSlider> {
  double? moving;

  // The thumb stays where it was let go until the saved value arrives.
  @override
  void didUpdateWidget(_PercentSlider old) {
    super.didUpdateWidget(old);
    if (old.saved != widget.saved) moving = null;
  }

  Future<void> choose(double v) async {
    if (await widget.save(_percent(v)) || !mounted) return;
    setState(() => moving = null);
    widget.preview(widget.saved);
  }

  @override
  Widget build(BuildContext context) {
    final value = moving ?? widget.saved;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 372),
      child: Row(
        children: [
          Text(widget.label),
          Expanded(
            child: identifiedControl(
              'keep.settings.${widget.id}',
              Slider(
                value: value,
                min: widget.min,
                max: widget.max,
                divisions: widget.divisions,
                label: '${_percent(value)}%',
                semanticFormatterCallback: (v) =>
                    '${widget.label} ${_percent(v)}%',
                onChanged: (v) {
                  setState(() => moving = v);
                  widget.preview(v);
                },
                onChangeEnd: choose,
              ),
            ),
          ),
          SizedBox(
            width: MediaQuery.textScalerOf(context).scale(44),
            child: Text(
              '${_percent(value)}%',
              style: rowValue,
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }
}

/// The text size with a line of chat below it. Only the sample follows the
/// thumb. The page itself would move the slider away under the pointer, so
/// the rest of Keep changes on release.
class _TextSize extends StatefulWidget {
  final double saved;
  final Future<bool> Function(String percent) save;
  const _TextSize(this.saved, this.save);
  @override
  State<_TextSize> createState() => _TextSizeState();
}

class _TextSizeState extends State<_TextSize> {
  double? moving;

  @override
  void didUpdateWidget(_TextSize old) {
    super.didUpdateWidget(old);
    if (old.saved != widget.saved) moving = null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: _PercentSlider(
              'Text size',
              'textSize',
              widget.saved,
              min: smallestText,
              max: largestText,
              divisions: 14,
              preview: (v) => setState(() => moving = v),
              save: widget.save,
            ),
          ),
          TextSized(
            (moving ?? widget.saved) / widget.saved,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 8,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: curve,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 9,
                      ),
                      child: Text(
                        'Ready to go?',
                        style: userWriting.copyWith(
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                  ),
                ),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: FigureReply(saved: '*I pick up my coat.* Ready.'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class PreferencesPage extends StatelessWidget {
  final Map<String, String> values;
  final Future<void> Function(String key, String value) save;
  final ValueNotifier<double> portrait;
  final KeepDestinations screens;
  final String initial;

  /// Shows a choice while it is still being made, before it is saved.
  final void Function(String key, String value)? preview;
  const PreferencesPage(
    this.values,
    this.save,
    this.portrait,
    this.screens, {
    this.initial = 'Profile',
    this.preview,
    super.key,
  });

  /// Whether it was saved.
  Future<bool> change(BuildContext context, String key, String value) async {
    try {
      await save(key, value);
      return true;
    } catch (e) {
      if (context.mounted) notify(context, e);
      return false;
    }
  }

  Future<void> editReplyLanguage(BuildContext context) async {
    const key = 'replyLanguage';
    final saved = await editText<String>(
      context,
      'Reply language',
      values[key] ?? '',
      (v) => v.trim(),
      label: 'Language name',
      identifier: 'keep.settings.replyLanguage',
      hint: 'Automatic',
      minLines: 1,
      maxLines: 1,
      barrierDismissible: false,
      extra: {'Use Automatic': ''},
    );
    if (saved != null && context.mounted) await change(context, key, saved);
  }

  Widget timeRow(BuildContext context, String title, String key, int fallback) {
    final minutes = int.tryParse(values[key] ?? '') ?? fallback;
    final time = TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60);
    return actionRow(title, () async {
      final chosen = await showTimePicker(
        context: context,
        builder: pickerText,
        initialTime: time,
      );
      if (chosen != null && context.mounted) {
        await change(context, key, '${chosen.hour * 60 + chosen.minute}');
      }
    }, trailing: Text(time.format(context), style: rowValue));
  }

  Widget backgroundChoice(BuildContext context, PageBackground option) {
    final selected =
        (PageBackground.values.asNameMap()[values['background']] ??
            PageBackground.midnight) ==
        option;
    final label = option == PageBackground.midnight ? 'Midnight' : 'Solid';
    final accent = Theme.of(context).colorScheme.primary;
    return identifiedControl(
      'keep.settings.background.${option.name}',
      Semantics(
        selected: selected,
        button: true,
        child: Material(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: curve,
            side: BorderSide(
              width: selected ? 2 : 1,
              color: selected ? accent : edge,
            ),
          ),
          child: KeepBackdrop(
            preview: option,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => change(context, 'background', option.name),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 44, 14, 12),
                  child: Row(
                    children: [
                      Expanded(child: Text(label)),
                      if (selected) Icon(Icons.check, color: accent, size: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget paletteChoice(BuildContext context, KeepPalette palette) {
    final selected = Theme.of(context).colorScheme.primary == palette.accent;
    return ChoiceChip(
      label: Text(palette.label),
      selected: selected,
      selectedColor: ink,
      side: selected ? BorderSide(color: palette.accent, width: 2) : null,
      // Use the swatch slot for the check so switching never reflows the row.
      showCheckmark: false,
      avatar: selected
          ? Icon(Icons.check, color: palette.accent, size: 20)
          : CircleAvatar(
              backgroundColor: palette.bubble,
              child: Icon(Icons.circle, color: palette.accent, size: 8),
            ),
      onSelected: (value) {
        if (value) change(context, 'palette', palette.name);
      },
    );
  }

  Widget link(String id, String label) {
    final explanation = switch (id) {
      'models.actor' =>
        'The Actor writes the Figure’s replies. A Figure can override this default. Its provider receives the conversation context and may charge for each request.',
      'models.director' =>
        'The Director reviews completed exchanges for diary entries and memories. Automatic reflection can send separate requests to this provider and incur charges.',
      'models.soul' =>
        'Soul Engine uses this model to compile a Figure and to draft its first message. Its provider receives the Figure’s notes, your profile and any birthday you share, and may charge for each request.',
      'providers' =>
        'Provider API keys are kept on this device. Changing a provider can change who receives your requests and how they are billed.',
      'sync' =>
        'Paired devices share vault changes, including deletions. Sync is not a backup. Save an encrypted backup before replacing a synced vault.',
      'vault' =>
        'An encrypted backup opens in a separate vault. Keep its password. Switching vaults changes which conversations you see.',
      _ => null,
    };
    return settingsLink(id, label, screens[id]!, explanation);
  }

  @override
  Widget build(BuildContext context) {
    Widget toggle(String label, String key, {String? detail}) =>
        identifiedControl(
          'keep.settings.$key',
          _settingsSwitch(
            label,
            values[key] == 'on',
            (v) => change(context, key, v ? 'on' : 'off'),
            detail: detail,
          ),
        );
    return _SettingsWorkspace(
      initial: initial,
      groups: {
        for (final group in settingsLinks.entries)
          group.key: [
            for (final row in group.value.entries) link(row.key, row.value),
          ],

        'Appearance': [
          formSection(
            [
              const Text('Background'),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 372),
                child: Row(
                  spacing: controlGap,
                  children: [
                    for (final option in PageBackground.values)
                      Expanded(child: backgroundChoice(context, option)),
                  ],
                ),
              ),
              if (appearanceOf(values).background == .midnight)
                _PercentSlider(
                  'Glow',
                  'glow',
                  appearanceOf(values).glow,
                  max: brightestGlow,
                  divisions: 20,
                  preview: (v) => preview?.call('glow', _percent(v)),
                  save: (v) => change(context, 'glow', v),
                ),
            ],
            spacing: wrapGap,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          formSection(
            [
              const Text('Color scheme'),
              Wrap(
                spacing: 8,
                runSpacing: chipRunGap(context),
                children: [
                  for (final p in KeepPalette.values) paletteChoice(context, p),
                ],
              ),
            ],
            spacing: 8,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          ),
          _TextSize(
            appearanceOf(values).text,
            (v) => change(context, 'textSize', v),
          ),
          if (!portraitHandset(context))
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                children: [
                  const Text('Portrait placement'),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final (name, icon) in const [
                        ('Auto', Icons.auto_awesome_mosaic_outlined),
                        ('Top', Icons.horizontal_split_outlined),
                        ('Side', Icons.vertical_split_outlined),
                      ])
                        ChoiceChip(
                          avatar: Icon(icon, size: 18),
                          showCheckmark: false,
                          label: Text(name),
                          selected:
                              (values['portraitPlacement'] ?? 'Auto') == name,
                          onSelected: (selected) {
                            if (selected) {
                              change(context, 'portraitPlacement', name);
                            }
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          toggle(
            'Fit entire top portrait',
            'fitPortrait',
            detail: 'Show the whole selected image in the banner.',
          ),

          ValueListenableBuilder<double>(
            valueListenable: portrait,
            builder: (_, v, _) => actionRow(
              'Portrait size',
              screens['portrait.size']!,
              trailing: Text(
                portraitHandset(context)
                    ? portraitSizeLabel(v)
                    : v == 0
                    ? 'Hidden'
                    : '${(v * 100).round()}%',
                style: rowValue,
              ),
            ),
          ),
        ],
        'Conversation': [
          actionRow(
            'Reply language',
            () => editReplyLanguage(context),
            detail: switch (values['replyLanguage']) {
              final String language when language.isNotEmpty => language,
              _ => 'Automatic',
            },
            trailing: const Icon(Icons.edit_outlined),
          ),
        ],
        'Automation': [
          toggle(
            'Prepare wandering thoughts',
            'prepareWandering',
            detail:
                'After an hour apart, the Actor can write a thought from your recent conversation. A bubble appears when it’s ready. Each thought is a separate request to the Actor’s provider and may incur charges.',
          ),

          timeRow(context, 'Quiet from', 'quietStart', 22 * 60),
          timeRow(context, 'Quiet until', 'quietEnd', 8 * 60),
        ],

        'Voice': [
          actionRow(
            'Local speed',
            null,
            trailing: inlineChoice(
              localSpeed(values['speechRate']),
              speechRates,
              speedLabel,
              (rate) => change(context, 'speechRate', rate.toString()),
            ),
          ),
          toggle('Read new replies aloud', 'readReplies'),
        ],
        if (Platform.isWindows)
          'Dictation': [
            _RefinementPicker(
              Refinement.from(values['refinement']),
              (mode) => change(context, 'refinement', mode.name),
            ),
            actionRow(
              'Microphone',
              () => chooseInput(context),
              trailing: const Icon(Icons.chevron_right),
            ),
            const _DictationModel(),
          ],

        'System': [
          if (Platform.isWindows) const _WindowsStartup(),
          const UpdateCheck(),
          toggle(
            'Check when Keep opens',
            'checkUpdates',
            detail: 'Check GitHub for a newer version at startup.',
          ),
        ],
      },
    );
  }
}

// The navigation wire accepts lowercase ASCII screen addresses.
String settingAddress(String label) =>
    'settings.${label.toLowerCase().replaceAll(' & ', '-')}';

// The search surface and the command palette use the same setting names.
const settingsLinks = {
  'Profile': {'profile': 'Your profile', 'birthday': 'Date of birth'},
  'Models & providers': {
    'models.actor': 'Default Actor model',
    'models.director': 'Default Director model',
    'models.soul': 'Default Soul model',
    'providers': 'Providers',
  },
  'Vault & sync': {'vault': 'Local vault', 'sync': 'Device sync'},
  'Diagnostics': {
    'enthusiast-stats': 'Enthusiast stats',
    'last-request': 'Last Request',
  },
  'Help': {'help': 'Field guide', 'keyboard-shortcuts': 'Keyboard shortcuts'},
};
final settingIndex = <String, List<String>>{
  'Profile': settingsLinks['Profile']!.values.toList(),
  'Appearance': [
    'Background',
    'Color scheme',
    'Glow',
    'Text size',
    'Portrait placement',
    'Fit entire top portrait',
    'Portrait size',
  ],
  'Conversation': ['Reply language'],
  'Automation': [
    'Wandering thoughts',
    'Quiet hours',
    'Quiet from',
    'Quiet until',
  ],
  'Models & providers': settingsLinks['Models & providers']!.values.toList(),
  'Voice': ['Local speed', 'Read new replies aloud'],
  if (Platform.isWindows) 'Dictation': ['Refinement', 'Microphone', 'Parakeet'],
  'Vault & sync': settingsLinks['Vault & sync']!.values.toList(),
  'Diagnostics': settingsLinks['Diagnostics']!.values.toList(),
  'System': [
    if (Platform.isWindows) 'Run Keep at startup',
    'Check for a new version',
    'Check when Keep opens',
  ],
  'Help': settingsLinks['Help']!.values.toList(),
};

/// Every section and every control in it, except [hidden].
List<Findable<(String, String?)>> settingEntries([String? hidden]) => [
  for (final section in settingIndex.entries) ...[
    Findable((section.key, null), name: section.key),
    for (final name in section.value)
      if (name != hidden)
        Findable(
          (section.key, name),
          name: name,
          also: wordsFor(name),
          path: section.key,
          mine: aboutTheOwner.contains(name),
        ),
  ],
];

// Keep a single workspace alive across size changes.
class SettingsFrame extends StatelessWidget {
  final Widget child;
  const SettingsFrame({required this.child, super.key});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final full = box.maxWidth < 720 || box.maxHeight < 480;
      final inset = full ? 0.0 : (box.maxWidth * .02).clamp(16.0, 24.0);
      // The dialog fills a phone to its edges. A window inside the screen
      // stays clear of the system bars.
      return Padding(
        padding:
            EdgeInsets.all(inset) +
            (full ? EdgeInsets.zero : MediaQuery.paddingOf(context)),
        child: Center(
          child: ConstrainedBox(
            constraints: full
                ? const BoxConstraints()
                : const BoxConstraints(maxWidth: 1080, maxHeight: 800),
            child: Material(
              color: ink,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: full ? BorderRadius.zero : Corners.card,
              ),
              child: child,
            ),
          ),
        ),
      );
    },
  );
}

class _SettingsWorkspace extends StatefulWidget {
  final String initial;
  final Map<String, List<Widget>> groups;
  const _SettingsWorkspace({required this.initial, required this.groups});
  @override
  State<_SettingsWorkspace> createState() => _SettingsWorkspaceState();
}

class _SettingsWorkspaceState extends State<_SettingsWorkspace> {
  late String current = widget.initial;
  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = search.text.trim();
    // An upright phone has no such control in Appearance.
    final hidden = portraitHandset(context) ? 'Portrait placement' : null;
    final (:found, :corrected) = searchFor(settingEntries(hidden), query);
    // A section stands where its best control does and names those that match.
    final matches = <String, List<String>>{};
    for (final (item: (section, control), :named, score: _, sentence: _)
        in found) {
      final names = matches[section] ??= [];
      if (named && control != null) names.add(control);
    }
    void choose(String id) {
      FocusScope.of(context).unfocus();
      setState(() {
        current = id;
        search.clear();
      });
    }

    keepNavigation.sections(
      context,
      current: () => settingAddress(current),
      choices: {
        for (final id in widget.groups.keys)
          settingAddress(id): () => choose(id),
      },
    );
    return LayoutBuilder(
      builder: (context, box) {
        final compact = !SectionWorkspace.wide(context, box.maxWidth);
        return ReadingPage(
          maxWidth: 1140,
          appBar: const PageBar(title: Text('Settings')),
          body: SectionWorkspace(
            prefix: 'keep.settings.section',
            labels: {for (final id in settingIndex.keys) id: id},
            current: current,
            select: choose,
            header: Padding(
              padding: compact
                  ? const EdgeInsets.fromLTRB(16, 4, 16, 8)
                  : const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) {
                  if (matches.isNotEmpty) choose(matches.keys.first);
                },
                decoration: searchDecoration(
                  'Search settings',
                  clear: query.isEmpty
                      ? null
                      : actionIcon(
                          'Clear search',
                          Icons.close,
                          () => setState(search.clear),
                        ),
                ),
              ),
            ),

            child: ListView(
              key: PageStorageKey((current, query)),
              padding: compact
                  ? const EdgeInsets.symmetric(
                      horizontal: Space.l,
                      vertical: Space.s,
                    )
                  : pageInset,
              children: [
                if (corrected != null) correctedNote(corrected),
                if (matches.isEmpty) const Text('No matching settings'),
                for (final id in query.isEmpty ? [current] : matches.keys)
                  settingsGroup(compact && query.isEmpty ? '' : id, [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          spacing: 4,
                          children: [
                            if (query.isNotEmpty && matches[id]!.isNotEmpty)
                              Text(
                                matches[id]!.take(3).join(' · '),
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                ),
                              ),
                            Text(
                              switch (id) {
                                'Appearance' =>
                                  'This vault · Text size and portrait layout on this device',
                                'Automation' => 'This vault',
                                'Models & providers' =>
                                  'Defaults for all Figures · Providers on this device',
                                'System' =>
                                  'This device · Update check across this vault',
                                'Dictation' =>
                                  'Speech model on this device · Refinement across this vault',
                                'Diagnostics' => 'This device and session',
                                'Conversation' ||
                                'Voice' => 'All Figures in this vault',
                                'Profile' =>
                                  'Shared profile · Local date of birth',
                                'Help' => 'Keep',
                                _ => 'This vault',
                              },
                              style: Theme.of(
                                context,
                              ).textTheme.bodySmall?.copyWith(color: muted),
                            ),
                          ],
                        ),
                      ),
                    ),
                    ...widget.groups[id]!,
                  ]),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RefinementPicker extends StatelessWidget {
  final Refinement current;
  final ValueChanged<Refinement> choose;
  const _RefinementPicker(this.current, this.choose);

  @override
  Widget build(BuildContext context) => KeepMenu(
    tooltip: 'Dictation refinement',
    icon: const SizedBox.shrink(),
    sections: [
      [
        for (final mode in Refinement.values)
          KeepMenuAction(
            mode.label,
            Icons.tune,
            () => choose(mode),
            detail: mode.detail,
            current: mode == current,
          ),
      ],
    ],
    anchor: (toggle, focus) => ListTile(
      focusNode: focus,
      title: const Text('Refinement'),
      subtitle: Text(current.label),
      trailing: const Icon(Icons.expand_more),
      onTap: toggle,
    ),
  );
}

class _DictationModel extends StatefulWidget {
  const _DictationModel();
  @override
  State<_DictationModel> createState() => _DictationModelState();
}

class _DictationModelState extends State<_DictationModel>
    with PageOperation<_DictationModel> {
  bool installed = false;
  @override
  void initState() {
    super.initState();
    run('Checking…', refresh);
  }

  Future<void> refresh() async {
    installed = await (await dictationDirectory()).exists();
  }

  @override
  Widget build(BuildContext context) => actionRow(
    'Parakeet',
    task(installed ? 'Removing…' : 'Setting up…', () async {
      if (installed) {
        if (!await confirm(
          context,
          'Remove Parakeet from this device?',
          action: 'Remove',
        )) {
          return;
        }
        await removeModel(await dictationDirectory());
      } else {
        await setupDictation(
          context,
          progress: (received, total) {
            final line = received == total
                ? 'Setting up…'
                : 'Downloading · ${downloaded(received, total)}';
            if (mounted && busy && line != working) {
              setState(() => working = line);
            }
          },
        );
      }
      await refresh();
    }),
    detail:
        problem?.toString() ??
        working ??
        (installed ? 'Installed · English' : 'English · 663 MB'),
    trailing: Icon(
      installed ? Icons.delete_outline : Icons.download_outlined,
      semanticLabel: installed ? 'Remove' : 'Install',
    ),
  );
}

class _WindowsStartup extends StatefulWidget {
  const _WindowsStartup();
  @override
  State<_WindowsStartup> createState() => _WindowsStartupState();
}

class _WindowsStartupState extends State<_WindowsStartup> {
  static const channel = BasicMessageChannel<String>(
    'keep/startup',
    StringCodec(),
  );
  String? state;
  int revision = 0;
  late final AppLifecycleListener lifecycle;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onResume: () => request('read'));
    request('read');
  }

  // Optimistic visual state responds to the click; the OS acknowledgement
  // remains authoritative. Resume can trigger another read while a toggle
  // is outstanding, so allow only the latest response to update the widget.
  // Don't persist a second 'startup enabled' value in the vault: shortcuts
  // can be changed independently of Keep.
  Future<void> request(String action) async {
    final current = ++revision;
    if (action == 'on' || action == 'off') setState(() => state = action);
    String? result;
    try {
      result = await channel.send(action);
    } on PlatformException catch (error) {
      result = error.message;
    }
    if (mounted && current == revision) {
      setState(
        () => state = result ?? 'Could not read Windows startup settings.',
      );
    }
  }

  @override
  void dispose() {
    lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final available = state == 'on' || state == 'off';
    final row = identifiedControl(
      'keep.settings.startup',
      _settingsSwitch(
        'Run Keep at startup',
        state == 'on',
        available ? (on) => request(on ? 'on' : 'off') : null,
      ),
    );
    if (state == null || available) return row;
    final managed = state == 'blocked' || state == 'unknown';
    return Column(
      children: [
        row,
        actionRow(
          managed ? 'Open Windows Startup Apps' : 'Check again',
          () => request(managed ? 'manage' : 'read'),
          detail: switch (state) {
            'blocked' => 'Disabled in Windows Startup Apps.',
            'unknown' => 'Check the current state in Windows Startup Apps.',
            _ => state!,
          },
        ),
      ],
    );
  }
}

// Keep the two actions outside each other's merged semantics boundary.
Widget settingsLink(
  String id,
  String label,
  VoidCallback open,
  String? explanation,
) {
  // The row keeps the same left edge with and without an explanation. The
  // button for it lies over the room left in front of the arrow.
  final link = identifiedControl(
    'keep.settings.$id',
    actionRow(
      label,
      open,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (explanation != null) const SizedBox(width: 44),
          const Icon(Icons.chevron_right),
        ],
      ),
    ),
  );
  if (explanation == null) return link;
  return Stack(
    alignment: AlignmentDirectional.centerEnd,
    children: [
      link,
      Padding(
        padding: const EdgeInsetsDirectional.only(end: 46),
        child: identifiedControl(
          'keep.settings.$id.help',
          contextHelp(label, explanation),
        ),
      ),
    ],
  );
}
