import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'what_if.dart' show whatIfAccent;
import 'navigation.dart';
import 'preferences.dart' show settingAddress, settingIndex, settingsLinks;
import 'search.dart';
import 'search_words.dart';
import 'vault.dart'
    show ModelRole, figureFieldLabels, legacyFigureFields, relationChoices;

class KeepCommand {
  final String label, scope;

  /// Everyday words for this one command, with `|` between them. Null takes
  /// them from search_words.dart. A room has a name somebody chose, which says
  /// nothing about what Keep calls its own controls.
  final String? aliases;
  final IconData icon;
  final VoidCallback? run;
  final String? id;
  final bool current, scenario;
  const KeepCommand(
    this.label,
    this.scope,
    this.icon,
    this.run, {
    this.aliases,
    this.id,
    this.current = false,
    this.scenario = false,
  });

  /// Whether this takes something away. Search never runs one of these for a
  /// word it had to guess.
  bool get removes => _removes.hasMatch(label);
  static final _removes = RegExp(
    r'^(Delete|Erase|Remove|Retire|Replace|Disconnect|Clear|Leave out|Unsay)',
  );

  Findable<KeepCommand> get entry => Findable(
    this,
    name: label,
    also: aliases ?? wordsFor(label, id?.replaceFirst('keep.tools.', '')),
    path: scope,
    mine: aliases == null && aboutTheOwner.contains(label),
  );
}

// Static destinations resolve through the same callbacks as the visible UI.
// Leaf actions with their own confirmation or picker open their owning surface.
List<KeepCommand> commandIndex(
  KeepDestinations screens,
  Map<String, String> sections, {
  required bool creating,
  required bool uprightPhone,
}) {
  final figure = creating ? 'New Figure' : 'Current Figure';
  final commands = <KeepCommand>[];
  void add(String id, String label, String scope, IconData icon) {
    commands.add(
      KeepCommand(label, scope, icon, screens[id], id: 'keep.tools.$id'),
    );
  }

  void group(String id, String scope, IconData icon, List<String> labels) {
    for (final label in labels) {
      commands.add(KeepCommand(label, scope, icon, screens[id]));
    }
  }

  add('figure.identity', 'Figure editor', figure, Icons.edit_outlined);
  add('figure.soul-engine', 'Soul Engine', figure, Icons.auto_awesome_outlined);
  add('settings', 'Settings', 'Application', Icons.settings_outlined);
  for (final role in ModelRole.values) {
    add('figure.${role.name}', '${role.label} model', figure, Icons.tune);
  }
  add('figure.create', 'Create Figure', 'Vault', Icons.person_add_alt);
  add('figure.import', 'Import Figure', 'Vault', Icons.file_open_outlined);
  add('figures', 'Figures', 'Vault', Icons.people_outline);
  add(
    'figure.export',
    'Export editable Figure',
    figure,
    Icons.file_download_outlined,
  );
  for (final e in sections.entries) {
    if (e.key != 'identity' && e.key != 'soul-engine') {
      add('figure.${e.key}', e.value, figure, Icons.edit_outlined);
    }
  }
  for (final e in figureFieldLabels.entries) {
    if ((e.key == 'revisionDirection' ||
            relationChoices.containsKey(e.key) ||
            legacyFigureFields.contains(e.key)) &&
        !screens.containsKey('field.${e.key}')) {
      continue;
    }
    add('field.${e.key}', e.value.$1, figure, Icons.edit_outlined);
  }
  add('album', 'Album', figure, Icons.photo_outlined);
  add('voice', 'Speech voice', figure, Icons.volume_up_outlined);
  add('weather', 'Weather', figure, Icons.cloud_outlined);
  add('memory', 'Memory', figure, Icons.bookmarks_outlined);
  add('diary', 'Diary', figure, Icons.menu_book_outlined);
  add('history', 'Conversation history', 'Conversation', Icons.history);
  add('date', 'Go to a date', 'Conversation', Icons.calendar_today_outlined);
  add('favorites', 'Favorites', 'Conversation', Icons.star_border_rounded);
  add('what-if.create', 'Create What If', 'Conversation', Icons.call_split);
  group('figure.scene', figure, Icons.public, [
    'Real date and time',
    'Test lore',
  ]);
  group('figure.identity', figure, Icons.cake_outlined, [
    'After Dark',
    'Share my birthday',
    'Figure sex',
  ]);
  group('figure.portrait', figure, Icons.photo_outlined, [
    'Change portrait',
    'Crop portrait',
  ]);
  group('figure.soul-engine', figure, Icons.auto_awesome_outlined, [
    'Compile Figure',
    'Actor size',
    'Edit compiled Figure',
    'Remove compiled Figure',
  ]);
  group('diary', figure, Icons.menu_book_outlined, [
    'Reflect now',
    'Edit entry',
    'Away-time diary',
    'Proactive memories',
  ]);
  group('memory', figure, Icons.bookmarks_outlined, [
    'Suggest a memory',
    'Add memory',
    'Edit memory',
    'Delete memory',
    'Pin memory',
    'Close chapter',
  ]);
  group('voice', figure, Icons.volume_up_outlined, [
    'System voice',
    'Google Cloud',
    'xAI speech',
    'Pocket TTS',
    'Choose a WAV sample',
    'Remove sample',
    'Preview voice',
  ]);
  group('album', figure, Icons.photo_outlined, [
    'Add photo',
    'Delete photo',
    'Set portrait',
  ]);
  group('last-request', 'Session', Icons.receipt_long_outlined, [
    'Request history',
    'Clear session evidence',
  ]);
  for (final section in settingIndex.entries) {
    final scope = 'Settings · ${section.key}';
    final links = settingsLinks[section.key];
    if (links != null) {
      for (final entry in links.entries) {
        add(entry.key, entry.value, scope, Icons.settings_outlined);
      }
    } else {
      for (final label in section.value) {
        // An upright phone has no such setting.
        if (label == 'Portrait placement' && uprightPhone) continue;
        if (label == 'Portrait size') {
          add('portrait.size', label, scope, Icons.photo_size_select_large);
          continue;
        }
        commands.add(
          KeepCommand(
            label,
            scope,
            Icons.settings_outlined,
            screens[settingAddress(section.key)],
          ),
        );
      }
    }
  }
  group('sync', 'Vault · Device sync', Icons.sync, [
    'Sync now',
    'Create synced vault',
    'Join another device’s vault',
    'Show pairing QR',
    'Request access',
    'Send providers',
    'Remove device',
    'Replace recovery code',
    'Recover with offline code',
    'Replace synced vault',
    'Disconnect this device',
    'Retire hosted vault',
  ]);
  group('vault', 'Vault', Icons.lock_outline, [
    'Save encrypted backup',
    'Open backup in a separate vault',
    'Switch vault',
    'Delete restored vault',
  ]);
  group('providers', 'This device', Icons.dns_outlined, [
    'Import Provider Configuration',
    'Export Provider Template',
    'Add custom endpoint',
    'Edit configuration JSON',
    'API key',
    'Account context limit',
    'Concurrent requests',
    'Permissive hosts',
  ]);
  return commands;
}

Future<VoidCallback?> showCommandPalette(
  BuildContext context,
  List<KeepCommand> commands, {
  ({Listenable changes, List<KeepCommand> Function() build})? live,
}) => dialog<VoidCallback>(
  context,
  (c) => Dialog(
    // The fade over the last row keeps to the rounded corners.
    clipBehavior: Clip.antiAlias,
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
    child: SizedBox(
      width: 620,
      height: 520,
      child: live == null
          ? CommandPalette(commands)
          : ListenableBuilder(
              listenable: live.changes,
              builder: (_, _) => CommandPalette(live.build()),
            ),
    ),
  ),
  name: 'tools',
);

class CommandPalette extends StatefulWidget {
  final List<KeepCommand> commands;
  const CommandPalette(this.commands, {super.key});
  @override
  State<CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<CommandPalette> {
  final scroll = ScrollController();
  final search = TextEditingController();
  final searchFocus = FocusNode();
  String query = '';
  int active = 0;

  /// The highlighted row. Null while [active] names a new one.
  String? held;
  @override
  void dispose() {
    search.dispose();
    searchFocus.dispose();
    scroll.dispose();
    super.dispose();
  }

  late List<Findable<KeepCommand>> entries = _entries();
  List<Findable<KeepCommand>> _entries() => [
    for (final c in widget.commands) c.entry,
  ];

  @override
  void didUpdateWidget(CommandPalette old) {
    super.didUpdateWidget(old);
    if (old.commands != widget.commands) entries = _entries();
  }

  /// The owner moved the highlight, so it stands where they want it.
  bool chosen = false;

  static String _row(KeepCommand c) => c.id ?? '${c.label}\n${c.scope}';

  @override
  Widget build(BuildContext context) {
    final (:found, :corrected) = searchFor(entries, query);
    final results = [for (final hit in found) hit.item];
    // A sync can add, rename, reorder or remove a room while search is open.
    // Enter must never silently run the next row in its place. Two rows can
    // carry the same name, so the row is looked up only when it has moved.
    final current = active < 0 ? null : results.elementAtOrNull(active);
    if (held == null) {
      if (current == null) active = 0;
    } else if (current == null || _row(current) != held) {
      active = results.indexWhere((c) => _row(c) == held);
    }
    // A guess never puts Enter on something that deletes. The arrows still
    // reach it.
    if (corrected != null && !chosen && results.first.removes) {
      held = null;
      active = -1;
    }
    if (active >= 0 && active < results.length) held = _row(results[active]);
    // The two lines of a row, each at its own scale: Android 14 enlarges a
    // number like 44 less than it enlarges small text.
    final scaler = MediaQuery.textScalerOf(context);
    final height = scaler.scale(16) * 1.4 + scaler.scale(13) * 1.5 + 34;
    void move(int delta) {
      if (results.isEmpty) return;
      setState(() {
        held = null;
        chosen = true;
        active =
            ((active < 0 && delta < 0 ? 0 : active) + delta) % results.length;
      });
      final top = active * height;
      final p = scroll.position;
      if (top < p.pixels || top + height > p.pixels + p.viewportDimension) {
        scroll.jumpTo(top.clamp(0.0, p.maxScrollExtent));
      }
    }

    void execute(int i) {
      if (i >= 0 && i < results.length && results[i].run != null) {
        Navigator.pop(context, results[i].run);
      }
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowDown): () => move(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () => move(-1),
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            // Not merged into one node: the button inside the field keeps its
            // own, or a screen reader could not reach it.
            child: Semantics(
              identifier: 'keep.tools.search',
              child: TextField(
                controller: search,
                focusNode: searchFocus,
                autofocus: true,
                textInputAction: TextInputAction.search,
                decoration: searchDecoration(
                  'Search Keep',
                  clear: actionIcon(
                    'Close search',
                    Icons.close,
                    () => Navigator.pop(context),
                  ),
                ),
                onSubmitted: (_) => execute(active),
                onChanged: (v) {
                  setState(() {
                    held = null;
                    active = 0;
                    chosen = false;
                    query = v;
                  });
                  if (scroll.hasClients) scroll.jumpTo(0);
                },
              ),
            ),
          ),
          if (corrected != null) correctedNote(corrected),
          if (results.isEmpty)
            Expanded(
              child: emptyState(
                'No matches',
                action: actionButton('Clear search', () {
                  search.clear();
                  setState(() {
                    query = '';
                    held = null;
                    active = 0;
                  });
                  searchFocus.requestFocus();
                }, icon: Icons.clear),
              ),
            )
          else
            Expanded(
              child: FadingEdges(
                surface: panel,
                child: ListView.builder(
                  controller: scroll,
                  itemExtent: height,
                  itemCount: results.length,
                  itemBuilder: (context, i) {
                    final c = results[i];
                    return identifiedControl(
                      c.id,
                      Material(
                        color: Colors.transparent,
                        child: ListTile(
                          selected: active == i,
                          enabled: c.run != null,
                          leading: Icon(
                            c.current ? Icons.check : c.icon,
                            size: 20,
                            color: c.scenario ? whatIfAccent : null,
                            semanticLabel: c.current ? 'Current room' : null,
                          ),
                          title: Text(
                            c.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            c.run == null
                                ? '${c.scope} · Unavailable here'
                                : c.scope,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, color: muted),
                          ),
                          trailing: active == i && c.run != null
                              ? const Icon(Icons.keyboard_return, size: 18)
                              : null,
                          onTap: c.run == null ? null : () => execute(i),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
        ],
      ),
    );
  }
}
