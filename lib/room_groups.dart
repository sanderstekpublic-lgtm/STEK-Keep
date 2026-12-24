part of 'vault.dart';

// A projection for navigation only. A room still owns its Figure snapshot,
// history, model, memory and draft. Deleting the original deletes them all.
class RoomGroup {
  final Figure root;
  final List<Figure> rooms;
  RoomGroup(this.root, List<Figure> children)
    : rooms = [root, ...children..sort(_byTitle)];

  Figure get resume => rooms.reduce((a, b) => a.opened >= b.opened ? a : b);
  static List<RoomGroup> from(List<Figure> figures) {
    final children = <String, List<Figure>>{};
    final ids = figures.map((f) => f.id).toSet();
    final roots = <Figure>[];
    for (final f in figures) {
      final parent = f.parentFigure;
      if (parent != null && ids.contains(parent)) {
        (children[parent] ??= []).add(f);
      } else {
        roots.add(f);
      }
    }
    return [for (final root in roots) RoomGroup(root, children[root.id] ?? [])];
  }

  static final _digits = RegExp(r'\d+|\D+');
  static int _byTitle(Figure a, Figure b) {
    final left = _digits.allMatches(a.label.toLowerCase()).iterator;
    final right = _digits.allMatches(b.label.toLowerCase()).iterator;
    while (left.moveNext()) {
      if (!right.moveNext()) return 1;
      final x = left.current[0]!, y = right.current[0]!;
      if (x == y) continue;
      final n = int.tryParse(x), m = int.tryParse(y);
      if (n != null && m != null && n != m) return n.compareTo(m);
      return x.compareTo(y);
    }
    return right.moveNext() ? -1 : a.id.compareTo(b.id);
  }
}

String _nameKey(String text) => nfc(text.trim().toLowerCase());
final _numbered = RegExp(r'^what if(?: ([1-9][0-9]*))?$');

String nextRoomName(Iterable<String> titles) {
  var highest = 0;
  for (final title in titles) {
    final match = _numbered.firstMatch(_nameKey(title));
    if (match != null) {
      highest = max(highest, int.tryParse(match[1] ?? '1') ?? 1);
    }
  }
  return highest == 0 ? 'What If' : 'What If ${highest + 1}';
}

// Older versions named a room "What if · <Figure name>". reconcileRoomNames
// replaces a title of that form, read against the room's own Figure name or
// its original's, so no room may be given one.
String _olderRoomKey(Object? figureName) => _nameKey('What if · $figureName');

const _olderRoomName = FormatException(
  'That is how older versions of Keep named rooms, and Keep would replace it. '
  'Choose another room name.',
);

// [parent] is the group's root, which is the room itself or its original.
// Its own title counts too: a detached What If is a root with a title.
Future<String> _roomName(
  SqliteReadContext tx,
  String parent,
  String title, {
  required String figureName,
  String? except,
}) async {
  final taken = (await tx.getAll(
    'SELECT scenarioTitle FROM figures WHERE (parentFigure=? OR id=?) AND id IS NOT ?',
    [parent, parent, except],
  )).map((row) => row['scenarioTitle'] as String? ?? '').toList();
  final name = title.trim();
  if (name.isEmpty) return nextRoomName(taken);
  if (name.characters.length > 64 || name.contains(RegExp(r'[\r\n]'))) {
    throw const FormatException(
      'Use one line of up to 64 characters for the room name.',
    );
  }
  final original = parent == except
      ? null
      : (await tx.getOptional('SELECT name FROM figures WHERE id=?', [
          parent,
        ]))?['name'];
  if (_nameKey(name) == _olderRoomKey(figureName) ||
      (original != null && _nameKey(name) == _olderRoomKey(original))) {
    throw _olderRoomName;
  }
  if (_nameKey(name) == 'main' ||
      taken.any((v) => _nameKey(v) == _nameKey(name))) {
    throw const FormatException(
      'That room name is already in use. Choose another.',
    );
  }
  return name;
}

// Process the whole sibling set in stable ID order, reserving authored names
// before allocating defaults. Never renumber surviving rooms after a deletion.
Future<void> reconcileRoomNames(SqliteWriteContext tx) async {
  final rows = await tx.getAll(
    '''SELECT f.id, f.parentFigure, f.name, f.scenarioTitle, p.name AS original
    FROM main.figures f LEFT JOIN main.figures p ON p.id=f.parentFigure
    WHERE f.scenarioTitle IS NOT NULL OR f.parentFigure IS NOT NULL ORDER BY f.id''',
  );
  final used = <String, Set<String>>{};
  final needsName = <({String id, String parent, String title})>[];
  for (final row in rows) {
    final id = row['id'] as String;
    final parent = row['parentFigure'] as String? ?? id;
    final title = (row['scenarioTitle'] as String? ?? '').trim();
    final key = _nameKey(title);
    final names = used[parent] ??= {'main'};
    final legacy =
        title.isEmpty ||
        key == _olderRoomKey(row['name']) ||
        (row['original'] != null && key == _olderRoomKey(row['original']));
    if (legacy || !names.add(key)) {
      needsName.add((id: id, parent: parent, title: legacy ? '' : title));
    }
  }
  for (final room in needsName) {
    final names = used[room.parent]!;
    var name = nextRoomName(names);
    if (room.title.isNotEmpty && !_numbered.hasMatch(_nameKey(room.title))) {
      var n = 2;
      do {
        final suffix = ' ($n)';
        name =
            room.title.characters.take(64 - suffix.length).toString() + suffix;
        n++;
      } while (names.contains(_nameKey(name)));
    }
    names.add(_nameKey(name));
    await tx.execute('UPDATE main.figures SET scenarioTitle=? WHERE id=?', [
      name,
      room.id,
    ]);
  }
}
