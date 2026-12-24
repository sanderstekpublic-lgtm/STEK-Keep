import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'transcript.dart' show dayLabel, messageTime;
import 'vault.dart';

/// Everything the owner marked in one Figure's conversations, newest first.
/// Opening one returns it, so the room can go to it.
class FavoritesPage extends StatefulWidget {
  final Vault vault;
  final Figure figure;
  const FavoritesPage(this.vault, this.figure, {super.key});

  @override
  State<FavoritesPage> createState() => _FavoritesPageState();
}

class _FavoritesPageState extends State<FavoritesPage> {
  late final list = widget.vault
      .favorites(widget.figure.id)
      .asyncMap((_) => widget.vault.favoriteMessages(widget.figure.id));

  @override
  Widget build(BuildContext context) => ReadingPage(
    appBar: PageBar(title: Text('${widget.figure.name}’s favorites')),
    body: watchData(list, (messages) {
      if (messages.isEmpty) {
        return emptyState(
          'No favorites yet.',
          detail:
              'Open a message’s actions and choose Add to favorites. It will be kept here.',
        );
      }
      final now = DateTime.now();
      return ListView.builder(
        padding: const EdgeInsets.all(Space.l),
        itemCount: messages.length,
        itemBuilder: (context, i) {
          final m = messages[i], at = messageTime(messages[i]);
          return Padding(
            padding: const EdgeInsets.only(bottom: Space.s),
            child: Material(
              color: panel,
              shape: const RoundedRectangleBorder(borderRadius: Corners.card),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                title: Text(
                  '${m.speaker(widget.figure)} · ${dayLabel(at, now)}, '
                  '${TimeOfDay.fromDateTime(at).format(context)}',
                  style: const TextStyle(fontSize: 13, color: muted),
                ),
                subtitle: Text(
                  m.body.isEmpty ? m.files.join(' · ') : m.preview,
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: m.role == 'user' ? userWriting : reading,
                ),
                trailing: actionIcon(
                  'Remove from favorites',
                  Icons.star_rounded,
                  () => widget.vault
                      .setFavorite(widget.figure.id, m.id, false)
                      .catchError((Object e) {
                        if (context.mounted) notify(context, e);
                      }),
                ),
                onTap: () => Navigator.pop(context, m),
              ),
            ),
          );
        },
      );
    }),
  );
}
