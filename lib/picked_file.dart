import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';

// Android's file_selector copies each selection to cache/<URI UUID>/<name>.
// Desktop pickers return the owner's actual file.
final _selectionFolder = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-3[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

Future<T?> readSelection<T>(
  Future<T> Function(XFile file) read, {
  List<XTypeGroup> acceptedTypeGroups = const [],
}) async {
  final file = await openFile(acceptedTypeGroups: acceptedTypeGroups);
  if (file == null) return null;
  try {
    return await read(file);
  } finally {
    if (Platform.isAndroid) {
      final copy = File(file.path);
      final folder = copy.parent;
      final cache = await getTemporaryDirectory();
      if (folder.parent.path == cache.path &&
          _selectionFolder.hasMatch(
            folder.uri.pathSegments.where((s) => s.isNotEmpty).last,
          )) {
        if (await copy.exists()) await copy.delete();
        if (await folder.exists() && await folder.list().isEmpty) {
          await folder.delete();
        }
      }
    }
  }
}

// A process kill skips the cleanup above, and Android keeps the copy until it
// clears its cache. Run at start, before anything is selected. As above, a
// cache folder is recognised by its name alone (_selectionFolder).
Future<void> removeSelectionCopies() async {
  if (!Platform.isAndroid) return;
  final cache = await getTemporaryDirectory();
  for (final entry in await cache.list(followLinks: false).toList()) {
    if (entry is Directory &&
        _selectionFolder.hasMatch(
          entry.uri.pathSegments.where((s) => s.isNotEmpty).last,
        )) {
      await entry.delete(recursive: true);
    }
  }
}
