import 'package:material_ui/material_ui.dart';
import 'keep_menu.dart';
import 'keyboard_shortcuts.dart';
import 'navigation.dart';
import 'vault.dart' show narratorAsides;
import 'what_if.dart' show whatIfAccent;

/// One of the open Figure's rooms: Main or a What If.
typedef RoomChoice = ({
  String id,
  String label,
  bool scenario,
  bool current,
  VoidCallback open,
});

class ComposerMenu extends StatelessWidget {
  const ComposerMenu({
    required this.draft,
    required this.directing,
    required this.toggleMode,
    required this.attachDocument,
    required this.acceptsImages,
    required this.attachPicture,
    required this.addAside,
    required this.screens,
    this.rooms = const [],
    this.afterDark = false,
    this.toggleAfterDark,
    super.key,
  });

  final TextEditingController draft;
  final bool directing, acceptsImages, afterDark;
  final VoidCallback? toggleMode, attachDocument, attachPicture, addAside;
  final VoidCallback? toggleAfterDark;
  final KeepDestinations screens;
  // Empty until the Figure has a What If. Then Main and every What If.
  final List<RoomChoice> rooms;

  @override
  Widget build(BuildContext context) {
    final create = KeepMenuAction(
      'Create What If',
      rooms.isEmpty ? Icons.call_split : Icons.add,
      screens['what-if.create'],
      id: 'keep.room.create-what-if',
    );
    final inScenario = rooms.any((room) => room.current && room.scenario);
    return KeepMenu(
      id: 'keep.room.composer-menu',
      round: true,
      tooltip: 'Composer menu',
      icon: ValueListenableBuilder<TextEditingValue>(
        valueListenable: draft,
        builder: (_, value, _) => Badge(
          isLabelVisible: narratorAsides(
            value.text,
          ).any((cue) => cue.isNotEmpty),
          backgroundColor: Theme.of(context).colorScheme.primary,
          child: const Icon(Icons.add),
        ),
      ),
      sections: [
        [
          KeepMenuAction(
            'Attach a document',
            Icons.attach_file,
            attachDocument,
          ),
          if (acceptsImages)
            KeepMenuAction(
              'Attach a picture',
              Icons.image_outlined,
              attachPicture,
              id: 'keep.room.attach-image',
            ),
        ],
        [
          KeepMenuAction(
            'Director mode',
            Icons.movie_outlined,
            toggleMode,
            id: 'keep.room.director-mode',
            toggled: directing,
            shortcut: KeepShortcut.director.keys.join('+'),
          ),
          if (!directing)
            KeepMenuAction('Add narrator aside', Icons.edit_note, addAside),
          KeepMenuAction(
            'After Dark',
            Icons.nightlight_outlined,
            toggleAfterDark,
            id: 'keep.room.after-dark',
            toggled: afterDark,
          ),
        ],
        [
          if (rooms.isEmpty)
            create
          else
            KeepSubmenu(
              'What If',
              Icons.call_split,
              [
                [
                  for (final room in rooms)
                    KeepMenuAction(
                      room.label,
                      room.scenario ? Icons.call_split : Icons.person_outline,
                      room.open,
                      id: 'keep.room.what-if.room.${room.id}',
                      tint: room.scenario ? whatIfAccent : null,
                      current: room.current,
                    ),
                ],
                [
                  create,
                  if (inScenario) ...[
                    KeepMenuAction(
                      'Rename What If',
                      Icons.edit_outlined,
                      screens['what-if.rename'],
                      id: 'keep.room.rename-what-if',
                    ),
                    KeepMenuAction(
                      'Delete What If',
                      Icons.delete_outline,
                      screens['figure.delete'],
                      id: 'keep.room.delete-what-if',
                    ),
                  ],
                ],
              ],
              id: 'keep.room.what-if',
              tint: inScenario ? whatIfAccent : null,
            ),
        ],
      ],
    );
  }
}

// Everything that belongs to the chat as a whole, not to the next message.
class RoomActions extends StatelessWidget {
  final KeepDestinations screens;

  /// Beside a sidebar the menu leaves out what the sidebar already shows.
  final bool sidebar, readReplies;
  final VoidCallback? toggleReadReplies;
  // Both send recent conversation to the Director.
  final VoidCallback? suggestMemory, reflect;
  const RoomActions(
    this.screens, {
    this.sidebar = false,
    this.readReplies = false,
    this.toggleReadReplies,
    this.suggestMemory,
    this.reflect,
    super.key,
  });
  @override
  Widget build(BuildContext context) {
    KeepMenuAction link(String id, String label, IconData icon) =>
        KeepMenuAction(label, icon, screens[id], id: 'keep.room.action.$id');
    return KeepMenu(
      id: 'keep.room.actions',
      round: true,
      tooltip: 'Conversation actions',
      icon: const Icon(Icons.more_horiz),
      sections: [
        [
          link('date', 'Go to a date', Icons.calendar_today_outlined),
          link('favorites', 'Favorites', Icons.star_border_rounded),
          if (!sidebar) link('history', 'Conversation history', Icons.history),
        ],
        [
          if (!sidebar)
            link('figure.identity', 'Figure editor', Icons.edit_outlined),
          link(
            'figure.scene',
            'Scene & narration',
            Icons.theater_comedy_outlined,
          ),
          link('album', 'Album', Icons.photo_library_outlined),
          if (!sidebar) ...[
            link('memory', 'Memory', Icons.bookmarks_outlined),
            link('diary', 'Diary', Icons.menu_book_outlined),
          ],
          link('figure.actor', 'Actor model', Icons.layers_outlined),
        ],
        [
          KeepMenuAction(
            'Read replies aloud',
            Icons.volume_up_outlined,
            toggleReadReplies,
            id: 'keep.room.read-replies',
            toggled: readReplies,
          ),
          KeepMenuAction(
            'Suggest a memory',
            Icons.auto_awesome_outlined,
            suggestMemory,
            id: 'keep.room.suggest-memory',
          ),
          KeepMenuAction(
            'Reflect now',
            Icons.history_edu_outlined,
            reflect,
            id: 'keep.room.reflect',
          ),
        ],
        [
          if (!sidebar)
            link('last-request', 'Last Request', Icons.receipt_long_outlined),
          link('settings.appearance', 'Appearance', Icons.palette_outlined),
        ],
      ],
    );
  }
}
