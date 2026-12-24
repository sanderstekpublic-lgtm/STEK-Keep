import 'dart:async' show Completer, StreamSubscription, unawaited;
import 'dart:convert' show jsonEncode;
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show SynchronousFuture, kDebugMode, mapEquals;
import 'package:sqlite_async/sqlite_async.dart' show SqliteReadContext;
import 'picked_file.dart';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'figure_file.dart' show figureEntryLimit;
import 'room_header.dart' show PhoneControls, RoomHeader;
import 'portrait_crop.dart';
import 'vault.dart';

Future<FigurePhoto?> pickFigurePhoto() => readSelection(
  _readPhoto,
  acceptedTypeGroups: [
    const XTypeGroup(
      label: 'Photos',
      extensions: ['png', 'jpg', 'jpeg', 'webp'],
      mimeTypes: ['image/png', 'image/jpeg', 'image/webp'],
    ),
  ],
);

Future<FigurePhoto> _readPhoto(XFile image) async {
  // The album keeps the original for export and zoom. Bound it so every
  // Figure stays exportable as an editable card and syncable as one object.
  if (await image.length() > figureEntryLimit) {
    throw const FormatException(
      'Choose a photo under 32 MB. Larger images cannot travel with a Figure.',
    );
  }
  final bytes = await image.readAsBytes();
  if (bytes.length > figureEntryLimit) {
    throw const FormatException('The photo grew past 32 MB.');
  }
  try {
    final codec = await ui.instantiateImageCodec(
      bytes,
      targetWidth: 128,
      targetHeight: 128,
      allowUpscaling: false,
    );
    try {
      (await codec.getNextFrame()).image.dispose();
    } finally {
      codec.dispose();
    }
  } on Exception {
    // The engine's own text names neither the file nor a next step.
    throw const FormatException(
      'Keep could not open this photo. Choose another PNG, JPEG or WebP file.',
    );
  }
  return (name: image.name, bytes: bytes);
}

class AlbumPage extends StatefulWidget {
  final Vault vault;
  final Figure figure;
  const AlbumPage(this.vault, this.figure, {super.key});
  @override
  State<AlbumPage> createState() => _AlbumPageState();
}

class _AlbumPageState extends State<AlbumPage> with PageOperation<AlbumPage> {
  late final photos = widget.vault.db.watch(
    'SELECT a.id,a.name,a.id=f.portrait AS selected FROM assets a JOIN figures f ON f.id=a.figure WHERE a.figure=? AND a.kind=? ORDER BY a.rowid',
    parameters: [widget.figure.id, 'photo'],
  );
  Future<void> add() => run('Adding photo', () async {
    final photo = await pickFigurePhoto();
    if (photo != null && mounted) {
      await widget.vault.db.writeTransaction(
        (tx) => Vault.insertPhoto(tx, widget.figure.id, photo),
      );
    }
  });

  Future<void> delete(String id) => run('Deleting photo', () async {
    final copies = widget.figure.roomLabel == null
        ? ', its crops and its copies in this Figure’s What If rooms'
        : ' and its crops';
    if (!await confirm(
      context,
      'Delete this photo?',
      detail:
          'This permanently deletes the photo$copies, here and on every paired device. It cannot be undone.',
    )) {
      return;
    }
    await widget.vault.deleteAsset(widget.figure.id, id);
    await VaultPhotos.of(widget.vault).forgetDeleted(widget.vault.db);
  });

  Widget photo(Map row, _Placed report) {
    final String id = row['id'], name = row['name'];
    return portraitCard(
      context,
      widget.vault,
      id,
      name,
      key: ValueKey(id),
      report: report,
      onTap: () => run('Selecting portrait', () async {
        final updated = await widget.vault.db.execute(
          "UPDATE figures SET portrait=?1 WHERE id=?2 AND EXISTS "
          "(SELECT 1 FROM assets WHERE figure=?2 AND id=?1 AND kind='photo') RETURNING id",
          [id, widget.figure.id],
        );
        if (updated.isEmpty) throw StateError('This photo was deleted.');
      }),
      onHold: () => viewPhoto(context, widget.vault, id, name),
      selected: row['selected'] == 1,
      action: actionIcon(
        'Delete photo',
        Icons.delete_outline,
        () => delete(id),
        destructive: true,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: photos,
    builder: (_, snapshot) => ReadingPage(
      maxWidth: 1600,
      appBar: PageBar(
        title: Text('${widget.figure.name} · Album'),
        actions: [
          if (snapshot.data?.isNotEmpty == true)
            actionIcon('Add photo', Icons.add_photo_alternate, add),
        ],
      ),
      body: Column(
        children: [
          if (problem != null) problemText(context, problem!),
          Expanded(
            child: dataView(
              snapshot,
              (rows) => rows.isEmpty
                  ? emptyState(
                      'No photos yet.',
                      action: actionButton(
                        'Add photo',
                        add,
                        icon: Icons.add_photo_alternate_outlined,
                      ),
                    )
                  : _PortraitWall(
                      vault: widget.vault,
                      photos: [for (final row in rows) row['id'] as String],
                      tile: (i, report) => photo(rows[i], report),
                    ),
            ),
          ),
        ],
      ),
    ),
  );
}

class FigureGallery extends StatefulWidget {
  final Vault vault;
  final List<Figure> figures;
  final ValueChanged<Figure> onOpen;
  final Future<void> Function(Figure) onEdit;

  const FigureGallery({
    super.key,
    required this.vault,
    required this.figures,
    required this.onOpen,
    required this.onEdit,
  });

  @override
  State<FigureGallery> createState() => _FigureGalleryState();
}

class _FigureGalleryState extends State<FigureGallery> {
  late final Map<int, FocusNode> editFocus = {};

  @override
  void dispose() {
    for (final node in editFocus.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final figures = widget.figures;
      final vault = widget.vault;
      Widget edit(int i) {
        final f = figures[i];
        return IconButton(
          focusNode: editFocus.putIfAbsent(i, FocusNode.new),
          tooltip: 'Edit ${f.roomCaption}',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () async {
            await widget.onEdit(f);
            if (!mounted) return;
            final updated = widget.figures;
            final index = updated.indexWhere((item) => item.id == f.id);
            editFocus[index < 0 ? math.min(i, updated.length - 1) : index]
                ?.requestFocus();
          },
        );
      }

      final phone =
          Platform.isAndroid && MediaQuery.sizeOf(context).shortestSide < 600;
      if (phone || box.maxWidth < 520) {
        return ListView.builder(
          padding: const EdgeInsets.all(Space.l),
          itemCount: figures.length,
          itemBuilder: (_, index) {
            final f = figures[index];
            return Card(
              child: ListTile(
                leading: SizedBox.square(
                  dimension: 44,
                  child: _thumbnail(
                    context,
                    vault,
                    f.portrait,
                    f.roomCaption,
                    44,
                  ),
                ),
                title: Text(f.roomCaption),
                onTap: () => widget.onOpen(f),
                trailing: edit(index),
              ),
            );
          },
        );
      }
      return _PortraitWall(
        vault: vault,
        photos: [for (final f in figures) f.portrait],
        tile: (i, report) {
          final f = figures[i];
          return portraitCard(
            context,
            vault,
            f.portrait,
            f.roomCaption,
            key: ValueKey(f.id),
            report: report,
            onTap: () => widget.onOpen(f),
            action: edit(i),
          );
        },
      );
    },
  );
}

const _gutter = 16.0;
double _captionHeight(BuildContext context) =>
    math.max(68.0, MediaQuery.textScalerOf(context).scale(44) + 24);
typedef PortraitRow = ({int first, List<double> widths, double height});

// Pack adjacent photos at their native ratios. Compare the two row heights
// either side of the target before deciding where to break. Reserve room for
// the caption and action even under a very narrow photograph.
List<PortraitRow> portraitRows(List<double> aspects, Size area) {
  final columns = (area.width / 300).round().clamp(1, 4);
  final target = math.min(
    600.0,
    math.min(
      math.max(240.0, area.height - 112),
      (area.width - _gutter * (columns - 1)) / columns * 1.5,
    ),
  );
  final rows = <PortraitRow>[];
  for (var first = 0; first < aspects.length;) {
    var sum = 0.0;
    var height = double.infinity;
    var end = first;
    while (end < aspects.length) {
      final n = end - first;
      final next = (area.width - n * _gutter) / (sum + aspects[end]);
      if (n > 0 &&
          ((n + 1) * 152 + n * _gutter > area.width ||
              (next < target && target - next > height - target))) {
        break;
      }
      sum += aspects[end++];
      height = next;
      if (height <= target) break;
    }
    final available = area.width - (end - first - 1) * _gutter;
    height = math.min(
      height,
      math.min(600.0, end == aspects.length ? target : target * 1.20),
    );
    final minWidth = math.min(152.0, area.width);
    final widths = [
      for (var j = first; j < end; j++) math.max(minWidth, height * aspects[j]),
    ];
    final used = widths.fold<double>(0, (a, b) => a + b);
    if (used > available) {
      final floor = minWidth * widths.length;
      final scale = used == floor ? 0.0 : (available - floor) / (used - floor);
      for (var i = 0; i < widths.length; i++) {
        widths[i] = minWidth + (widths[i] - minWidth) * scale;
      }
    }
    rows.add((first: first, widths: widths, height: height));
    first = end;
  }
  return rows;
}

// A tile reports its photo's aspect and draws the photo only once the wall
// packed it at that aspect (true). Until then it keeps its place empty, so a
// cold tile never decodes at the placeholder's width as well as its own.
typedef _Placed = bool Function(double aspect);

class _PortraitWall extends StatefulWidget {
  final Vault vault;
  final List<String?> photos;
  final Widget Function(int, _Placed) tile;
  const _PortraitWall({
    required this.vault,
    required this.photos,
    required this.tile,
  });

  @override
  State<_PortraitWall> createState() => _PortraitWallState();
}

class _PortraitWallState extends State<_PortraitWall> {
  // AssetImageView already reads the encoded dimensions. Keep only the aspect
  // after a row scrolls away, without preloading a whole vault of photographs.
  final ratios = <String, double>{};
  // The aspect each photo had in the last packing.
  var placed = <String, double>{};
  bool pending = false;
  bool report(String? id, double ratio) {
    if (id == null || ratio <= 0 || !ratio.isFinite) return true;
    if (placed[id] == ratio) return true;
    ratios[id] = ratio;
    if (pending) return false;
    pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      pending = false;
      if (mounted) setState(() {});
    });
    return false;
  }

  @override
  void didUpdateWidget(_PortraitWall oldWidget) {
    super.didUpdateWidget(oldWidget);
    final remaining = widget.photos.toSet();
    ratios.removeWhere((id, _) => !remaining.contains(id));
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: LayoutBuilder(
      builder: (_, box) {
        // A photo this run has measured packs at its own aspect from the
        // first frame of a reopened wall. A wall tile shows the whole photo,
        // so that aspect is the one its tile reports.
        final known = VaultPhotos.of(widget.vault);
        final aspects = [
          for (final id in widget.photos)
            ratios[id] ??
                (id == null ? null : known.size(id)?.aspectRatio) ??
                2 / 3,
        ];
        placed = {
          for (var i = 0; i < aspects.length; i++)
            ?widget.photos[i]: aspects[i],
        };
        final rows = portraitRows(aspects, box.biggest);
        return ListView.builder(
          padding: const EdgeInsets.symmetric(vertical: 16),
          itemCount: rows.length,
          itemBuilder: (_, i) {
            final row = rows[i];
            Widget card(int j) {
              final index = row.first + j;
              final id = widget.photos[index];
              return SizedBox(
                width: row.widths[j],
                child: widget.tile(index, (aspect) => report(id, aspect)),
              );
            }

            return Padding(
              padding: const EdgeInsets.only(bottom: _gutter),
              child: SizedBox(
                height: row.height + _captionHeight(context),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  spacing: _gutter,
                  children: [
                    for (var j = 0; j < row.widths.length; j++) card(j),
                  ],
                ),
              ),
            );
          },
        );
      },
    ),
  );
}

Widget _thumbnail(
  BuildContext context,
  Vault vault,
  String? id,
  String name,
  double width, [
  _Placed? report,
]) => id == null
    ? Center(
        child: ExcludeSemantics(
          child: Text(
            name.characters.firstOrNull ?? '·',
            style: heading.copyWith(
              fontSize: width < 48 ? 24 : 48,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
      )
    : report == null
    // The phone list's square draws the rail face's decode: covering a square
    // needs no measured size, and one read and one decode serve both.
    ? ClipRRect(
        borderRadius: portraitCorners,
        child: Image(
          image: VaultPhotos.of(vault).face(id),
          width: width,
          height: width,
          fit: BoxFit.cover,
          alignment: portraitAlignment,
          filterQuality: FilterQuality.medium,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _unavailable,
        ),
      )
    : AssetImageView(
        vault,
        id,
        width: width,
        frame: (aspect, image) =>
            report(aspect) ? image : SizedBox(width: width),
      );

Widget portraitCard(
  BuildContext context,
  Vault vault,
  String? id,
  String name, {
  required VoidCallback onTap,
  VoidCallback? onHold,
  required Widget action,
  bool selected = false,
  required Key key,
  required bool Function(double aspect) report,
}) => Card(
  key: key,
  margin: EdgeInsets.zero,
  clipBehavior: Clip.antiAlias,
  child: InkWell(
    onTap: onTap,
    onLongPress: onHold,
    onSecondaryTap: onHold,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: LayoutBuilder(
            builder: (_, box) =>
                _thumbnail(context, vault, id, name, box.maxWidth, report),
          ),
        ),
        SizedBox(
          height: _captionHeight(context),
          child: Padding(
            padding: const EdgeInsets.only(left: 14, right: 6),
            child: Row(
              children: [
                if (selected)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: Icon(
                      Icons.check_circle,
                      semanticLabel: 'Portrait',
                      size: 18,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                Expanded(
                  child: Tooltip(
                    message: name,
                    child: Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
                action,
              ],
            ),
          ),
        ),
      ],
    ),
  ),
);

Future<void> viewPhoto(
  BuildContext context,
  Vault vault,
  String id,
  String title,
) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (c) => KeepBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: PageBar(
          title: Text(title),
          actions: [
            actionIcon(
              'Crop portrait',
              Icons.crop,
              () => cropPhoto(c, vault, id),
            ),
          ],
        ),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (_, box) => InteractiveViewer(
              child: SizedBox.expand(
                child: AssetImageView(
                  vault,
                  id,
                  width: box.maxWidth,
                  full: true,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<void> cropPhoto(BuildContext c, Vault vault, String id) async {
  try {
    final body = await VaultPhotos.of(vault).bytes(id);
    if (body == null) throw StateError('This photo was deleted.');
    final crops = await vault.portraitCrops(id);
    if (!c.mounted) return;
    final edited = await editPortraitCrop(c, body, crops);
    if (edited != null) {
      await vault.savePortraitCrops(id, edited, original: crops);
    }
  } catch (e) {
    if (c.mounted) notify(c, e);
  }
}

/// A vault photo for Flutter's image cache: read and decoded once per size,
/// then drawn in the same frame wherever it appears again. That cache is
/// bounded, the platform empties it under memory pressure, and it lives in
/// memory only. A photo never changes under its id: a new portrait is a new
/// asset.
class VaultPhoto extends ImageProvider<VaultPhoto> {
  final Vault vault;
  final String id;
  const VaultPhoto(this.vault, this.id);

  @override
  Future<VaultPhoto> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(VaultPhoto key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _read(decode), scale: 1);

  Future<ui.Codec> _read(ImageDecoderCallback decode) async {
    final photos = VaultPhotos.of(vault);
    final bytes = await photos.bytes(id);
    if (bytes == null) throw StateError('That photo is no longer here.');
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    try {
      // The header comes from the buffer this decode needs anyway, so a photo
      // first drawn on the rail lays out in its room without another read.
      // ImageDescriptor.encoded leaves the buffer to the decode below.
      final header = await ui.ImageDescriptor.encoded(buffer);
      photos._measured(
        id,
        Size(header.width.toDouble(), header.height.toDouble()),
      );
      header.dispose();
    } catch (_) {
      buffer.dispose();
      rethrow;
    }
    return decode(buffer);
  }

  @override
  bool operator ==(Object other) =>
      other is VaultPhoto && identical(other.vault, vault) && other.id == id;

  @override
  int get hashCode => Object.hash(identityHashCode(vault), id);
}

// A face is decoded once and kept by the photo cache. This is its longest
// side. The rail and the phone's list cover a square with it, so the short
// side of a tall or wide photo decides how sharp it is there.
const _faceEdge = 256;

typedef _Hold = ({
  Object key,
  ImageStream stream,
  ImageStreamListener listener,
  int bytes,
});

/// What this run has already learned about one vault's photos, so a photo
/// shown before lays out and draws without waiting. It also hands out every
/// display decode of a vault photo ([face], [display]), so the decodes of a
/// deleted photo can be named and evicted. Nothing here outlives the open
/// vault.
class VaultPhotos with WidgetsBindingObserver {
  static final _open = Expando<VaultPhotos>();
  static VaultPhotos of(Vault vault) => _open[vault] ??= VaultPhotos._(vault);
  VaultPhotos._(this._vault);
  final Vault _vault;
  // Ids this run has read, shown or is reading. A read adds its id before it
  // starts, so a delete that commits meanwhile is still found by
  // forgetDeleted, and the read's result is then dropped.
  final _seen = <String>{};
  final _sizes = <String, Size>{};
  final _crops = <String, Map<PortraitVariant, Rect>>{};
  final _reading = <String, Future<Uint8List?>>{};
  final _fresh = <String, Uint8List>{};
  // Measurers of each id that have not yet started their decode.
  final _waiting = <String, int>{};
  final _edges = <String, Map<int, ResizeImage>>{};
  final _faces = <String>{};
  final _held = <String, _Hold>{};
  // Held rooms in the order they were last on screen, newest last. Warm-up
  // holds (prime) land in _held after the open room, so _held's order alone
  // would let memory pressure keep rooms never opened over rooms just left.
  final _visits = <String>{};
  _RoomView? _room;
  final _roomWaiters = <Completer<_RoomView?>>[];
  var _observing = false;

  Size? size(String id) => _sizes[id];
  Map<PortraitVariant, Rect>? crops(String id) => _crops[id];

  /// Told the photo id on every full read of a photo body.
  /// The read runs in the sqlite_async
  /// worker, out of reach of IOOverrides and image-cache hooks. Any new path
  /// that reads a body must call it too, or the bench undercounts. Called
  /// only in debug builds (tests and benches); a release build drops the call.
  @visibleForTesting
  static void Function(String id)? debugBodyRead;

  /// A photo's encoded original. Each read copies the whole body out of
  /// SQLCipher and across from the sqlite_async worker, so callers asking
  /// while one runs share it, and a body measured for a decode not yet
  /// started is handed over without one (see [_keepFresh]).
  Future<Uint8List?> bytes(String id) {
    if (_fresh[id] case final body?) return Future.value(body);
    if (_reading[id] case final pending?) return pending;
    late final Future<Uint8List?> read;
    read = _readBody(id).whenComplete(() {
      if (identical(_reading[id], read)) _reading.remove(id);
    });
    return _reading[id] = read;
  }

  Future<Uint8List?> _readBody(String id) async {
    _seen.add(id);
    final row = await _vault.db.getOptional(
      'SELECT body FROM assets WHERE id=?',
      [id],
    );
    if (row == null) return null;
    if (kDebugMode) debugBodyRead?.call(id);
    // Deleted meanwhile (forgetDeleted dropped the id), or the vault closed:
    // a body read before that is not decoded or kept.
    if (!_seen.contains(id)) return null;
    return row['body'] as Uint8List;
  }

  // The vault keeps the original for export and zoom. Its encoded dimensions
  // choose a display-sized decode for each surface. A caller given a size
  // must call [_handedOver] once its decode has started, or once it will not
  // draw, or the body stays in memory.
  Future<Size?> measure(String id) async {
    final body = await bytes(id);
    if (body == null) return null;
    final size = await photoSize(body);
    if (!_seen.contains(id)) return null;
    _keepFresh(id, body);
    return _sizes[id] = size;
  }

  void _measured(String id, Size size) {
    if (_seen.contains(id)) _sizes[id] ??= size;
  }

  // A measured body waits for the decode that follows it, so the photo is
  // read once. That decode can start several frames after the measure: a room
  // first waits for its crops (AssetImageView's crop stream) and its reveal,
  // and a gallery tile for the wall to pack it, so a fixed count of frames is
  // too short and the room's decode would read the body again. The body goes
  // when every measurer has started its decode or left (AssetImageView's
  // handOff, prime), and also when a room does not draw its portrait
  // (RoomPortrait.layout), when the app hides, under memory pressure, on
  // deletion and on close, so an original of up to 32 MB is not kept for a
  // photo that does not draw.
  void _keepFresh(String id, Uint8List body) {
    _fresh[id] = body;
    _waiting[id] = (_waiting[id] ?? 0) + 1;
    _observe();
  }

  void _handedOver(String id) {
    final left = (_waiting[id] ?? 0) - 1;
    if (left > 0) {
      _waiting[id] = left;
      return;
    }
    _waiting.remove(id);
    _fresh.remove(id);
  }

  /// The rail face: FigureFace (lib/figure_rail.dart) and the phone list's
  /// thumbnail draw this one decode.
  ImageProvider face(String id) {
    _seen.add(id);
    _faces.add(id);
    return _faceOf(id);
  }

  ResizeImage _faceOf(String id) => ResizeImage(
    VaultPhoto(_vault, id),
    width: _faceEdge,
    height: _faceEdge,
    policy: ResizeImagePolicy.fit,
  );

  /// The decode that shows [id], encoded at [source], with [wanted] pixels
  /// along its longest edge. A decode this run still holds is reused while
  /// its edge is one to two times the one wanted, so resizing the window
  /// redraws the photo without reading and decoding it again. A decode just
  /// outgrown is replaced by one a quarter larger than wanted, so a growing
  /// window does not decode at every 128-pixel step.
  ResizeImage display(String id, Size source, int wanted) {
    final longest = source.longestSide.toInt();
    final known = _edges.putIfAbsent(id, () => {});
    final cache = PaintingBinding.instance.imageCache;
    int? reuse;
    var outgrown = false;
    for (final MapEntry(key: edge, value: image) in known.entries) {
      if (!cache.statusForKey(_keyOf(image)).tracked) continue;
      if (edge < wanted) {
        // Another surface's much smaller decode is not a window growing.
        if (edge * 1.25 >= wanted) outgrown = true;
      } else if (edge <= 2 * wanted && (reuse == null || edge < reuse)) {
        reuse = edge;
      }
    }
    final edge =
        reuse ??
        (outgrown
            ? math.min(
                longest,
                math.min(4096, (wanted * 1.25 / 128).ceil() * 128),
              )
            : wanted);
    return known[edge] ??= ResizeImage(
      VaultPhoto(_vault, id),
      width: source.aspectRatio >= 1 ? edge : null,
      height: source.aspectRatio < 1 ? edge : null,
    );
  }

  // A VaultPhoto key resolves synchronously, and so does a ResizeImage's.
  static Object _keyOf(ImageProvider image) {
    late Object key;
    image.obtainKey(ImageConfiguration.empty).then((value) => key = value);
    return key;
  }

  // Room portraits stay decoded after their room closes, oldest first, so a
  // return draws its portrait in its first frame even after the image cache
  // evicted it: ImageCache.putIfAbsent also finds an image that still has a
  // listener. A byte budget bounds them. Memory pressure trims them to four
  // (didHaveMemoryPressure); a deletion and the vault closing release them.
  static final _holdBudget = (Platform.isAndroid ? 48 : 64) << 20;

  bool _hold(String id, ResizeImage image, Size source, {required bool shown}) {
    if (shown) {
      _visits
        ..remove(id)
        ..add(id);
    }
    final key = _keyOf(image);
    final held = _held.remove(id);
    if (held != null && held.key == key) {
      _held[id] = held;
      return true;
    }
    held?.stream.removeListener(held.listener);
    final edge = image.width ?? image.height!;
    final other = source.aspectRatio >= 1
        ? edge / source.aspectRatio
        : edge * source.aspectRatio;
    final bytes = (edge * other).round() * 4;
    var total = _held.values.fold(0, (sum, h) => sum + h.bytes) + bytes;
    // Warm-up only fills free room. The room on screen always gets its hold,
    // and the oldest others give way.
    if (!shown && total > _holdBudget) return false;
    final stream = image.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) => info.dispose(),
      // Nothing worth keeping. The room's own image shows the failure.
      onError: (_, _) {
        if (identical(_held[id]?.listener, listener)) _release(id);
      },
    );
    _held[id] = (key: key, stream: stream, listener: listener, bytes: bytes);
    stream.addListener(listener);
    if (!_held.containsKey(id)) return false;
    for (final other in _held.keys.toList()) {
      if (total <= _holdBudget) break;
      if (other != id) total -= _release(other);
    }
    _observe();
    return true;
  }

  int _release(String id) {
    _visits.remove(id);
    final held = _held.remove(id);
    held?.stream.removeListener(held.listener);
    return held?.bytes ?? 0;
  }

  /// Readies a warmed room's portrait before it opens, for warm-up in
  /// lib/studio.dart (_warmRooms): its size and crops, so the room's first
  /// frame lays it out, and its decode at the room's size, held if the hold
  /// budget has room, so that frame draws it too.
  Future<void> prime(String id) async {
    final crops = await _vault.portraitCrops(id);
    final room = _room ?? await _nextRoom();
    // With Portrait size at Hidden no room draws its portrait.
    if (room == null || room.fraction == 0) return;
    final known = _sizes[id];
    final source = known ?? await measure(id);
    if (source == null) return;
    try {
      if (!_seen.contains(id)) return;
      await _primeDecode(id, source, crops, room);
    } finally {
      // _hold has resolved the decode by now, which took the measured body.
      if (known == null) _handedOver(id);
    }
  }

  Future<void> _primeDecode(
    String id,
    Size source,
    Map<PortraitVariant, Rect> crops,
    _RoomView room,
  ) async {
    final saved = (_crops[id] ??= crops)[room.variant];
    final frame = room.frame;
    final crop = _frameOf(
      source,
      saved == fullPortrait ? null : saved,
      frame.phone && !frame.fitEntire,
    );
    final region = _regionOf(source, crop);
    final placed = _roomPhoto(frame, region.aspectRatio, room.fraction);
    final fit = crop != null || frame.fitEntire ? BoxFit.contain : BoxFit.cover;
    final image = display(
      id,
      source,
      _edgeOf(
        source,
        math.max(
          _scaleOf(region, fit, placed.photo, room.dpr),
          _scaleOf(region, fit, placed.largest, room.dpr),
        ),
      ),
    );
    if (_hold(id, image, source, shown: false)) await _landed(image);
  }

  // Warm-up waits for each decode, so it decodes one room at a time.
  static Future<void> _landed(ImageProvider image) {
    final done = Completer<void>();
    final stream = image.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    void finish() {
      stream.removeListener(listener);
      if (!done.isCompleted) done.complete();
    }

    listener = ImageStreamListener((info, _) {
      info.dispose();
      finish();
    }, onError: (_, _) => finish());
    stream.addListener(listener);
    return done.future;
  }

  // Warm-up can start before the first room lays out.
  Future<_RoomView?> _nextRoom() {
    final next = Completer<_RoomView?>();
    _roomWaiters.add(next);
    return next.future;
  }

  void _roomLaidOut(_RoomView room) {
    _room = room;
    for (final waiter in _roomWaiters) {
      waiter.complete(room);
    }
    _roomWaiters.clear();
  }

  void _observe() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  // Android reports pressure on every app switch, when the platform also
  // empties the image cache (PaintingBinding.handleMemoryPressure). The open
  // room and the three rooms before it stay held, so going back to one of them
  // still draws its portrait in the first frame. Warm-up holds fill what visits
  // leave free. Desktop never reports it; the hold budget bounds the holds
  // there.
  @override
  void didHaveMemoryPressure() {
    _fresh.clear();
    final keep = _visits
        .where(_held.containsKey)
        .toList()
        .reversed
        .take(_keptOnPressure)
        .toSet();
    for (final id in _held.keys.toList().reversed) {
      if (keep.length >= _keptOnPressure) break;
      keep.add(id);
    }
    for (final id in _held.keys.toList()) {
      if (!keep.contains(id)) _release(id);
    }
  }

  static const _keptOnPressure = 4;

  // Frames stop while the app is hidden, so a measured body would wait for a
  // decode that does not come. Its decode reads it again after a return.
  // _waiting stays, so the measurers' later hand-overs still balance.
  @override
  void didChangeAppLifecycleState(ui.AppLifecycleState state) {
    if (state == ui.AppLifecycleState.hidden ||
        state == ui.AppLifecycleState.paused) {
      _fresh.clear();
    }
  }

  Stream<Map<PortraitVariant, Rect>> watchCrops(String id) =>
      _vault.watchPortraitCrops(id).map((crops) {
        _seen.add(id);
        return _crops[id] = crops;
      });

  // A photo deleted here or on a paired device leaves no decoded copy. Only
  // its own decodes go: other rooms and faces stay drawn without a new read.
  Future<void> forgetDeleted(SqliteReadContext snapshot) async {
    if (_seen.isEmpty) return;
    final asked = _seen.toList();
    final kept = {
      for (final row in await snapshot.getAll(
        'SELECT id FROM assets WHERE id IN (SELECT value FROM json_each(?))',
        [jsonEncode(asked)],
      ))
        row['id'] as String,
    };
    for (final id in asked) {
      if (!kept.contains(id)) _forget(id);
    }
  }

  void _forget(String id) {
    _seen.remove(id);
    _sizes.remove(id);
    _crops.remove(id);
    _fresh.remove(id);
    _waiting.remove(id);
    _release(id);
    final cache = PaintingBinding.instance.imageCache;
    for (final image in [
      ...?_edges.remove(id)?.values,
      if (_faces.remove(id)) _faceOf(id),
    ]) {
      // Also a decode still pending or drawn, so none lands after this.
      cache.evict(_keyOf(image));
    }
  }

  // The vault is closing: no picture of it stays in memory. A vault that
  // replaces it has drawn none yet, so Flutter's whole cache can go.
  void clear() {
    for (final id in _held.keys.toList()) {
      _release(id);
    }
    _seen.clear();
    _sizes.clear();
    _crops.clear();
    _fresh.clear();
    _waiting.clear();
    _edges.clear();
    _faces.clear();
    _room = null;
    for (final waiter in _roomWaiters) {
      waiter.complete(null);
    }
    _roomWaiters.clear();
    if (_observing) {
      _observing = false;
      WidgetsBinding.instance.removeObserver(this);
    }
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
  }
}

// What RoomPortrait's layout depends on besides the photo. It is the same for
// every room in one window, so warm-up can place a room it has not shown.
typedef _RoomFrame = ({
  Size box,
  double status,
  bool phone,
  bool android,
  bool header,
  String placement,
  bool fitEntire,
});
typedef _RoomView = ({
  _RoomFrame frame,
  double fraction,
  double dpr,
  PortraitVariant variant,
});

// The part of the photo a view shows: the saved crop, else the upright phone's
// top square of a tall photo, else all of it (null).
Rect? _frameOf(Size source, Rect? saved, bool topSquare) =>
    saved ??
    (topSquare && source.height > source.width
        ? mobilePortraitFrame(source)
        : null);

Size _regionOf(Size source, Rect? crop) {
  final c = crop ?? fullPortrait;
  return Size(source.width * c.width, source.height * c.height);
}

// Physical pixels per source pixel for [region] fitted into [target].
double _scaleOf(Size region, BoxFit fit, Size target, double dpr) {
  final fitted = applyBoxFit(fit, region, target);
  return fitted.destination.width / math.max(1.0, fitted.source.width) * dpr;
}

// The decode's longest edge, in 128-pixel steps up to 4096, so near sizes
// share one decode.
int _edgeOf(Size source, double scale) {
  final longest = source.longestSide.toInt();
  return math.min(longest, ((longest * scale / 128).ceil().clamp(1, 32)) * 128);
}

// Where RoomPortrait puts a portrait of [aspect] at divider [fraction], and
// the largest it can be in this window, at the top of the divider's range.
// AssetImageView.fitted decodes for the largest, and VaultPhotos.prime readies
// the same decode for a room not yet shown.
({bool beside, double axis, double maxShare, Size photo, Size largest})
_roomPhoto(_RoomFrame frame, double aspect, double fraction) {
  final top = frame.android ? 0.0 : 2.0;
  final width = frame.box.width;
  final height = frame.box.height - frame.status;
  final shortLandscape = width >= 500 && height < 420 && width > height;
  // Standard widescreen artwork fits a banner. Narrower crops leave the
  // full height to the conversation.
  final beside =
      !frame.phone &&
      (frame.placement == 'Side' ||
          (frame.placement == 'Auto' && (aspect < 16 / 9 || shortLandscape)));
  final imageWidth = math.max(0.0, width - 8);
  if (frame.phone && aspect > 0 && height > 0 && imageWidth > 0) {
    // Scale the whole range when Large would exceed the phone's width.
    // Capping each preset independently makes wide images all look alike.
    final fullWidthHeight = imageWidth / aspect;
    final axis = math.min(height, fullWidthHeight / largePortrait);
    final maxShare = math.min(.55, fullWidthHeight / axis);
    Size at(double share) {
      final extent = axis * math.min(share, maxShare);
      return Size(extent * aspect, extent);
    }

    return (
      beside: beside,
      axis: axis,
      maxShare: maxShare,
      photo: at(fraction),
      largest: at(maxShare),
    );
  }
  // Reserve reading room and the drag handle before fitting the source.
  final maxSide = width - math.min(400.0, width * .7) - 14;
  final maxBanner = height - 152 - (frame.header ? RoomHeader.height : 0);
  Size at(double share) {
    final slot = beside
        ? Size(
            math.max(0, math.min(width * share, maxSide) - 8),
            math.max(0, height - top),
          )
        : Size(
            imageWidth,
            math.max(0, math.min(height * share - top, maxBanner)),
          );
    return beside || frame.fitEntire
        ? applyBoxFit(BoxFit.contain, Size(aspect, 1), slot).destination
        : Size(slot.width, math.min(slot.height, slot.width / aspect));
  }

  // The divider stops where the picture does. Past that it would first have to
  // come back before the picture followed it again.
  final full = beside
      ? math.min(maxSide, math.max(0, height - top) * aspect + 8) / width
      : (math.min(maxBanner, aspect > 0 ? imageWidth / aspect : maxBanner) +
                top) /
            height;
  return (
    beside: beside,
    axis: beside ? width : height,
    maxShare: full.isFinite ? full.clamp(.2, .55) : .55,
    photo: at(fraction),
    largest: at(math.max(fraction, .55)),
  );
}

// The largest size RoomPortrait can give its picture in this window. The
// picture decodes for it, so moving the divider rescales the same pixels
// instead of reading and decoding the photo at each 128-pixel step.
class _RoomDecode extends InheritedWidget {
  final Size largest;
  const _RoomDecode(this.largest, {required super.child});

  static Size? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_RoomDecode>()?.largest;

  @override
  bool updateShouldNotify(_RoomDecode old) => old.largest != largest;
}

// Preserve the original photo independently of presentation. Crop variants
// select different normalized rectangles of those same bytes; neither layout
// changes nor a crop edit should replace the original asset. The persisted
// rectangles can travel to the other platform; the locally chosen placement
// and divider size belong to the current device's UI.
class AssetImageView extends StatefulWidget {
  final Vault vault;
  final String id;
  final double width;
  final BoxFit fit;
  final Widget Function(double aspect, Widget image)? frame;
  final bool topSquare;
  final VoidCallback? onFirstPaint;
  final bool full;
  final PortraitVariant? variant;
  final Uint8List? draft;
  final Rect? draftCrop;
  const AssetImageView(
    this.vault,
    this.id, {
    super.key,
    required this.width,
    this.fit = BoxFit.contain,
    this.full = false,
    this.variant,
    this.draft,
    this.draftCrop,
    this.frame,
    this.topSquare = false,
    this.onFirstPaint,
  });
  @override
  State<AssetImageView> createState() => _AssetImageViewState();
}

const _unavailable = Icon(
  Icons.broken_image_outlined,
  semanticLabel: 'Image unavailable',
);

class _AssetImageViewState extends State<AssetImageView> {
  VaultPhotos get photos => VaultPhotos.of(widget.vault);
  // What is known of the photo so far. A new photo starts over in place, so
  // the room laid out around it is updated and not built again.
  ({ImageProvider image, Size size})? shown;
  bool failed = false, read = false;
  Map<PortraitVariant, Rect>? crops;
  StreamSubscription<Object?>? cropWatch;
  int turn = 0;
  // The measured body this view's first decode takes. VaultPhotos keeps it
  // until this view hands it over: in the frame after [fitted] starts the
  // decode, or when the view leaves or changes photo before drawing.
  ({VaultPhotos photos, String id})? handOff;
  // A draft's cache key is the identity of its bytes (MemoryImage), so no
  // later view can reuse these. Left in the cache, each would keep a decode
  // and the whole encoded file until evicted for space.
  final drafts = <int, ResizeImage>{};

  void dropDrafts() {
    for (final image in drafts.values) {
      unawaited(image.evict());
    }
    drafts.clear();
  }

  @override
  void initState() {
    super.initState();
    // Start measuring at mount, not when the first reveal's crops arrive and
    // build the view: a read begun in the same frame as the rail face's
    // shares it (VaultPhotos.bytes).
    start();
  }

  @override
  void dispose() {
    unawaited(cropWatch?.cancel());
    if (handOff case final given?) given.photos._handedOver(given.id);
    dropDrafts();
    super.dispose();
  }

  bool get cropped => widget.draft == null && widget.variant != null;

  void start() {
    final mine = ++turn;
    dropDrafts();
    shown = null;
    failed = read = false;
    crops = photos.crops(widget.id);
    unawaited(cropWatch?.cancel());
    cropWatch = !cropped
        ? null
        : photos
              .watchCrops(widget.id)
              .listen(
                (next) {
                  // The first event mostly repeats what the last visit left.
                  if (mounted && mine == turn && !mapEquals(crops, next)) {
                    setState(() => crops = next);
                  }
                },
                // Empty, not null: build waits while the crops are unknown, and
                // a Windows room stays invisible until its portrait paints.
                onError: (Object _) {
                  if (mounted && mine == turn) {
                    setState(() => crops = const {});
                  }
                },
              );
    // A photo shown before is known before this returns.
    var starting = true;
    void known(({ImageProvider image, Size size})? photo, bool error) {
      if (!mounted || mine != turn) return;
      void set() {
        shown = photo;
        failed = error;
        read = true;
      }

      starting ? set() : setState(set);
    }

    load().then(
      (photo) => known(photo, false),
      onError: (Object _) => known(null, true),
    );
    starting = false;
  }

  Future<({ImageProvider image, Size size})?> load() {
    if (widget.draft case final bytes?) {
      return photoSize(
        bytes,
      ).then((size) => (image: MemoryImage(bytes), size: size));
    }
    final photo = VaultPhoto(widget.vault, widget.id);
    // Shown before in this run: lay out and draw in this same frame.
    if (photos.size(widget.id) case final size?) {
      return SynchronousFuture((image: photo, size: size));
    }
    // A thumbnail grid would otherwise retain full-resolution images for
    // every visible cell.
    final owner = photos, id = widget.id;
    return owner.measure(id).then((size) {
      if (size == null) return null;
      if (!mounted || widget.id != id || photos != owner) {
        // Superseded or gone: this read draws nothing.
        owner._handedOver(id);
      } else {
        if (handOff case final earlier?) {
          earlier.photos._handedOver(earlier.id);
        }
        handOff = (photos: owner, id: id);
      }
      return (image: photo, size: size);
    });
  }

  @override
  void didUpdateWidget(AssetImageView old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id ||
        old.vault != widget.vault ||
        old.draft != widget.draft ||
        (old.variant == null) != (widget.variant == null)) {
      start();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.onFirstPaint != null && (!read || cropped && crops == null)) {
      return const SizedBox.shrink();
    }
    final known = crops;
    final saved = !cropped ? widget.draftCrop : known?[widget.variant];
    final image = shown;
    if (image == null) widget.onFirstPaint?.call();
    final source = image?.size ?? Size.zero;
    // Choose the frame once. Resizing must scale it, not trim more of it.
    final crop = _frameOf(
      source,
      cropped && saved == fullPortrait ? null : saved,
      widget.topSquare,
    );
    final region = _regionOf(source, crop);
    // The last photo never stands in for the next one.
    final picture = KeyedSubtree(
      key: ValueKey((widget.vault, widget.id, widget.draft)),
      child: failed
          ? _unavailable
          : image == null
          ? SizedBox(width: widget.width)
          : LayoutBuilder(
              builder: (context, box) =>
                  fitted(context, box, image.image, source, region, crop),
            ),
    );
    final aspect = image == null ? (failed ? 1.0 : 0.0) : region.aspectRatio;
    return widget.frame?.call(aspect, picture) ?? picture;
  }

  Widget fitted(
    BuildContext context,
    BoxConstraints box,
    ImageProvider photo,
    Size source,
    Size region,
    Rect? crop,
  ) {
    final target = Size(
      box.constrainWidth(widget.width),
      box.hasBoundedHeight ? box.maxHeight : source.height,
    );
    final fit = crop == null ? widget.fit : BoxFit.contain;
    final fitted = applyBoxFit(fit, region, target);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final largest = _RoomDecode.of(context);
    final pixels = _edgeOf(
      source,
      widget.full
          ? 1.0
          : math.max(
              _scaleOf(region, fit, target, dpr),
              largest == null ? 0.0 : _scaleOf(region, fit, largest, dpr),
            ),
    );
    final ImageProvider image;
    if (photo is VaultPhoto) {
      final shown = photos.display(widget.id, source, pixels);
      // The room's portrait stays decoded for a return to this room.
      if (largest != null) photos._hold(widget.id, shown, source, shown: true);
      image = shown;
      if (handOff case final given?) {
        handOff = null;
        // The Image below resolves its decode later in this layout pass,
        // which takes the measured body (VaultPhoto._read).
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => given.photos._handedOver(given.id),
        );
      }
    } else {
      image = drafts[pixels] ??= ResizeImage(
        photo,
        width: source.aspectRatio >= 1 ? pixels : null,
        height: source.aspectRatio < 1 ? pixels : null,
      );
    }
    final picture = Image(
      image: image,
      fit: crop == null ? widget.fit : BoxFit.fill,
      alignment: widget.variant == PortraitVariant.mobilePortrait
          ? Alignment.topCenter
          : portraitAlignment,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      frameBuilder: widget.onFirstPaint == null
          ? null
          : (_, child, frame, _) {
              if (frame != null) widget.onFirstPaint?.call();
              return child;
            },
      errorBuilder: (_, _, _) {
        widget.onFirstPaint?.call();
        return _unavailable;
      },
    );
    // Round the actual image rectangle, including when it fits inside a
    // wider tile or a cropped view has side gutters.
    return Align(
      alignment: crop == null && widget.fit == BoxFit.cover
          ? portraitAlignment
          : Alignment.center,
      child: SizedBox.fromSize(
        size: fitted.destination,
        child: ClipRRect(
          borderRadius: portraitCorners,
          child: crop == null
              ? picture
              : positionPortrait(picture, fitted.destination, crop),
        ),
      ),
    );
  }
}

class RoomPortrait extends StatelessWidget {
  final VoidCallback? onFirstPaint;
  final Vault vault;
  final Figure figure;
  final ValueNotifier<double> share;
  final VoidCallback chooseSize, saveSize;
  final String placement;
  final bool fitEntire, keyboardOpen;
  final Widget conversation;
  final Widget? thought, header;

  /// An upright phone's controls, beside the portrait at 1 and a bar at 0.
  final Widget Function(double reveal)? phoneControls;
  const RoomPortrait(
    this.vault,
    this.figure,
    this.share,
    this.chooseSize,
    this.saveSize,
    this.conversation, {
    this.onFirstPaint,
    this.thought,
    this.phoneControls,
    this.header,
    required this.placement,
    required this.fitEntire,
    required this.keyboardOpen,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final id = figure.portrait;
    Widget frame(double aspect, Widget picture) => LayoutBuilder(
      builder: (_, box) => ValueListenableBuilder<double>(
        valueListenable: share,
        child: conversation,
        builder: (context, fraction, room) =>
            layout(context, box, fraction, aspect, picture, room!),
      ),
    );
    return id == null
        ? frame(0, const SizedBox.shrink())
        : AssetImageView(
            vault,
            id,
            width: double.infinity,
            fit: fitEntire ? BoxFit.contain : BoxFit.cover,
            variant: portraitVariant(context),
            topSquare: phoneControls != null && !fitEntire,
            frame: frame,
            onFirstPaint: onFirstPaint,
          );
  }

  Widget layout(
    BuildContext context,
    BoxConstraints box,
    double fraction,
    double aspect,
    Widget picture,
    Widget room,
  ) {
    final phone = phoneControls != null;
    final status = phone ? MediaQuery.paddingOf(context).top : 0.0;
    final android = Theme.of(context).platform == TargetPlatform.android;
    final top = android ? 0.0 : 2.0;
    final width = box.maxWidth;
    final height = box.maxHeight - status;
    final frame = (
      box: Size(width, box.maxHeight),
      status: status,
      phone: phone,
      android: android,
      header: header != null,
      placement: placement,
      fitEntire: fitEntire,
    );
    final (:beside, :axis, :maxShare, :photo, :largest) = _roomPhoto(
      frame,
      aspect,
      fraction,
    );
    // Warm-up readies other rooms' portraits for this same window.
    VaultPhotos.of(vault)._roomLaidOut((
      frame: frame,
      fraction: fraction,
      dpr: MediaQuery.devicePixelRatioOf(context),
      variant: portraitVariant(context),
    ));
    // Aspect 0 means no portrait, or one still loading. The keyboard releases
    // the portrait's space to the conversation while the owner writes.
    final shown =
        aspect > 0 &&
        fraction > 0 &&
        (beside ? width >= 200 && height >= 96 : height >= 210) &&
        !keyboardOpen;
    if (!shown) onFirstPaint?.call();
    // Read but not drawn. Showing it later reads the original again. The
    // measurer's hand-over still balances, as in didChangeAppLifecycleState.
    if (aspect > 0 && !shown) {
      VaultPhotos.of(vault)._fresh.remove(figure.portrait);
    }
    void drag(double delta) => share.value =
        (math.min(share.value, maxShare) + delta / axis).clamp(.2, maxShare);
    Widget portrait() => Container(
      margin: EdgeInsets.fromLTRB(4, top, 4, 0),
      alignment: beside ? Alignment.topLeft : Alignment.topCenter,
      width: beside ? photo.width : null,
      height: photo.height,
      child: SizedBox.fromSize(
        size: photo,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Semantics(
              button: true,
              label: 'View ${figure.name}’s portrait',
              child: GestureDetector(
                onTap: () =>
                    viewPhoto(context, vault, figure.portrait!, figure.name),
                behavior: HitTestBehavior.opaque,
                child: RepaintBoundary(
                  child: _RoomDecode(largest, child: picture),
                ),
              ),
            ),
            if (shown && thought != null)
              Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.only(bottom: phone ? 28 : 8),
                  child: thought,
                ),
              ),
            if (phone && shown)
              Align(
                alignment: Alignment.bottomCenter,
                child: Semantics(
                  button: true,
                  label: 'Portrait size',
                  value: '${(fraction * 100).round()} percent',
                  // For a screen reader only.
                  onTap: chooseSize,
                  child: GestureDetector(
                    // A tap here still opens the portrait below it.
                    behavior: HitTestBehavior.translucent,
                    onVerticalDragUpdate: (d) => drag(d.delta.dy),
                    onVerticalDragEnd: (_) => saveSize(),
                    onLongPress: chooseSize,
                    child: Container(
                      width: double.infinity,
                      height: 48,
                      padding: const EdgeInsets.only(bottom: 8),
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        width: 32,
                        height: 3,
                        decoration: const BoxDecoration(
                          color: Color(0x80ffffff),
                          borderRadius: Corners.pill,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return Flex(
      direction: beside ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: beside
          ? (android ? CrossAxisAlignment.start : CrossAxisAlignment.center)
          : CrossAxisAlignment.stretch,
      children: [
        if (phone)
          TweenAnimationBuilder<double>(
            // A portrait that has just been read is there at once. Only the
            // keyboard and the size setting move it.
            key: ValueKey(aspect > 0 && fraction > 0),
            tween: Tween(end: shown ? 1.0 : 0.0),
            duration: Motion.of(context, Motion.portrait),
            curve: Curves.easeOutCubic,
            builder: (context, reveal, _) {
              // The photo may use the lower margin of the status bar: 20 dp
              // stay for its icons, and a tall notch lends 8 at most.
              final overlap =
                  math.min(photo.height, ((status - 20) / 2).clamp(0.0, 8.0)) *
                  reveal;
              return Padding(
                padding: EdgeInsets.only(
                  top: status - overlap,
                  bottom: Space.s * reveal,
                ),
                child: SizedBox(
                  height: PhoneControls.heightAt(reveal, photo.height),
                  child: ClipRect(
                    child: Stack(
                      children: [
                        if (reveal > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            // It leaves upwards, under the bar.
                            top: (reveal - 1) * photo.height,
                            height: photo.height,
                            child: portrait(),
                          ),
                        Positioned.fill(
                          top: overlap,
                          child: phoneControls!(reveal),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          )
        else if (shown)
          portrait(),
        if (!phone && shown)
          MouseRegion(
            cursor: beside
                ? SystemMouseCursors.resizeColumn
                : SystemMouseCursors.resizeRow,
            child: Semantics(
              button: true,
              label: 'Portrait size',
              value: '${(fraction * 100).round()} percent',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: chooseSize,
                onPanUpdate: (d) => drag(beside ? d.delta.dx : d.delta.dy),
                onPanEnd: (_) => saveSize(),
                child: Container(
                  width: beside ? 14 : null,
                  height: beside ? photo.height + top : 16,
                  alignment: Alignment.center,
                  child: Container(
                    width: beside ? 3 : 44,
                    height: beside ? 44 : 3,
                    decoration: const BoxDecoration(
                      color: muted,
                      borderRadius: curve,
                    ),
                  ),
                ),
              ),
            ),
          ),
        Expanded(
          // When the Galaxy keyboard displaced the portrait, recreating this
          // subtree dropped composer focus mid-word. Keep its element as
          // the surrounding portrait and controls enter or leave the Flex.
          key: const ValueKey('writing'),
          child: Column(
            children: [
              if (header != null && (!keyboardOpen || height >= 160)) header!,
              if (!shown && thought != null) thought!,
              Expanded(child: room),
            ],
          ),
        ),
      ],
    );
  }
}
