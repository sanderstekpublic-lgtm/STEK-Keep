// Portrait reads, decodes and holds (lib/media.dart VaultPhotos): each photo
// is read once before its first paint, the divider rescales one decode, a
// deletion evicts only its own decodes, and warmed or returning rooms draw
// their portrait in their first frame. The photos are drawn at runtime and the
// vault lives in a temp folder deleted after each test.
import 'dart:typed_data';
import 'dart:ui' as ui;

// Transitive through file_selector. Mocking the platform interface is the
// only way to answer a file picker without a window.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show KeepPalette, keepTheme;
import 'package:keep/figure_rail.dart' show FigureFace;
import 'package:keep/media.dart'
    show
        AlbumPage,
        AssetImageView,
        FigureGallery,
        RoomPortrait,
        VaultPhoto,
        VaultPhotos,
        cropPhoto;
import 'package:keep/navigation.dart' show keepNavigation;
import 'package:keep/portrait_crop.dart' show editPortraitCrop;
import 'package:keep/studio.dart' show KeepStudio;
import 'package:keep/vault.dart' show Figure, Vault;
import 'package:material_ui/material_ui.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/room.dart' show useThrowawayVault;

const _step = Duration(milliseconds: 10);
const _slow = Timeout(Duration(minutes: 2));

ImageCache get _cache => PaintingBinding.instance.imageCache;

/// A file picker that answers with a file no decoder opens.
class _DamagedPhoto extends FileSelectorPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile.fromData(
    Uint8List.fromList(const [1, 2, 3]),
    path: 'x.jpg',
    length: 3,
  );
}

// Real time passes for SQLite and the codecs, and the fake clock moves with it.
Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready,
  String what,
) async {
  final clock = Stopwatch()..start();
  while (!ready()) {
    if (clock.elapsed > const Duration(seconds: 20)) {
      fail('Timed out waiting for $what');
    }
    await tester.runAsync(() => Future<void>.delayed(_step));
    await tester.pump(_step);
  }
}

// Until no image has been pending for 300 ms.
Future<void> _settle(WidgetTester tester) async {
  final clock = Stopwatch()..start();
  var quiet = 0;
  while (quiet < 30) {
    if (clock.elapsed > const Duration(seconds: 20)) fail('Timed out settling');
    await tester.runAsync(() => Future<void>.delayed(_step));
    await tester.pump(_step);
    quiet = _cache.pendingImageCount == 0 ? quiet + 1 : 0;
  }
}

Future<Vault> _open(WidgetTester tester, Size size, [double dpr = 1]) async {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = size * dpr;
  addTearDown(tester.view.reset);
  return (await tester.runAsync(Vault.open))!;
}

Future<void> _leave(WidgetTester tester, Vault vault) async {
  await tester.pumpWidget(const SizedBox());
  VaultPhotos.of(vault).clear();
  var closed = false;
  final closing = vault.close().whenComplete(() => closed = true);
  await _pumpUntil(tester, () => closed, 'vault close');
  await closing;
}

Future<Uint8List> _png(
  WidgetTester tester,
  int width,
  int height,
  Color color,
) async => (await tester.runAsync(() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data!.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}))!;

String _line(String name) => '$name counts the ferries.';

// A Figure with one line of conversation and the portrait 'photo-<id>'.
Future<void> _figure(
  WidgetTester tester,
  Vault vault,
  String id,
  String name,
  Uint8List photo,
) async {
  await tester.runAsync(() async {
    await vault.db.writeTransaction(
      (tx) => Figure(id: id, name: name, soul: 'You are $name.').insert(tx),
    );
    await vault.db.execute(
      "INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,?,NULL,'assistant',?,1)",
      ['$id-1', id, _line(name)],
    );
    await vault.db.execute("INSERT INTO assets VALUES(?,?,'photo',?,?)", [
      'photo-$id',
      id,
      '$id.png',
      photo,
    ]);
    await vault.db.execute('UPDATE figures SET portrait=?, head=? WHERE id=?', [
      'photo-$id',
      '$id-1',
      id,
    ]);
  });
}

Future<void> _startIn(
  WidgetTester tester,
  Vault vault,
  String room, [
  Map<String, String> preferences = const {},
]) async {
  await tester.runAsync(() async {
    for (final MapEntry(:key, :value) in preferences.entries) {
      await vault.db.execute('INSERT OR REPLACE INTO preferences VALUES(?,?)', [
        key,
        value,
      ]);
    }
    await vault.rememberRoom(room);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: keepTheme(
        KeepPalette.keep,
      ).copyWith(platform: TargetPlatform.windows),
      navigatorObservers: [keepNavigation],
      home: KeepStudio(vault, (_, _) async {}, (_) {}),
    ),
  );
}

Finder _roomImage() => find.descendant(
  of: find.byType(RoomPortrait),
  matching: find.byElementPredicate(
    (e) =>
        e.widget is RawImage &&
        e.findAncestorWidgetOfExactType<FigureFace>() == null,
  ),
);

ui.Image? _imageOf(WidgetTester tester, Finder finder) =>
    finder.evaluate().isEmpty
    ? null
    : tester.widget<RawImage>(finder.first).image;

String? _roomShown(WidgetTester tester) {
  final room = find.byType(RoomPortrait);
  return room.evaluate().isEmpty
      ? null
      : tester.widget<RoomPortrait>(room).figure.id;
}

Future<void> _tapRoom(WidgetTester tester, String name) =>
    tester.tap(find.bySemanticsLabel(RegExp('^$name,')).first);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  setUp(
    () => _cache
      ..clear()
      ..clearLiveImages(),
  );
  tearDown(() => VaultPhotos.debugBodyRead = null);

  testWidgets('dragging the portrait divider decodes the portrait once', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(2400, 1200));
    try {
      await _figure(
        tester,
        vault,
        'nell',
        'Nell',
        await _png(tester, 2400, 1600, Colors.teal),
      );
      await _startIn(tester, vault, 'nell', {
        Vault.portraitLayout['portraitPlacement']!: 'Side',
        Vault.portraitLayout['portraitShare']!: '0.2',
      });
      await _pumpUntil(
        tester,
        () => _imageOf(tester, _roomImage()) != null,
        'room portrait',
      );
      await _settle(tester);
      final entries = _cache.currentSize;
      final narrow = tester.getSize(_roomImage()).width;
      final widths = {_imageOf(tester, _roomImage())!.width};
      final handle = find.byWidgetPredicate(
        (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn,
      );
      expect(handle, findsOneWidget);
      final axis = tester.getSize(find.byType(RoomPortrait)).width;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      for (var i = 0; i < 40; i++) {
        await gesture.moveBy(Offset(axis * .4 / 40, 0));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (_imageOf(tester, _roomImage()) case final image?) {
          widths.add(image.width);
        }
      }
      await gesture.up();
      await _settle(tester);
      widths.add(_imageOf(tester, _roomImage())!.width);
      expect(
        tester.getSize(_roomImage()).width,
        greaterThan(narrow * 2),
        reason: 'the drag must widen the portrait',
      );
      // One decode serves every divider position: no step of the drag reads
      // and decodes the photo again.
      expect(
        widths,
        hasLength(lessThanOrEqualTo(2)),
        reason: 'decoded widths $widths',
      );
      expect(_cache.currentSize, lessThanOrEqualTo(entries + 1));
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('a portrait on the rail and in the room is read once', (
    tester,
  ) async {
    final reads = <String>[];
    VaultPhotos.debugBodyRead = reads.add;
    final vault = await _open(tester, const Size(1440, 900));
    try {
      await _figure(
        tester,
        vault,
        'ada',
        'Ada',
        await _png(tester, 2400, 1600, Colors.indigo),
      );
      await _startIn(tester, vault, 'ada');
      final face = find.descendant(
        of: find.byType(FigureFace),
        matching: find.byType(RawImage),
      );
      await _pumpUntil(
        tester,
        () =>
            _imageOf(tester, _roomImage()) != null &&
            _imageOf(tester, face) != null,
        'room portrait and rail face',
      );
      await _settle(tester);
      expect(reads.where((id) => id == 'photo-ada'), hasLength(1));
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('the phone list draws the rail face decode', (tester) async {
    final reads = <String>[];
    VaultPhotos.debugBodyRead = reads.add;
    final vault = await _open(tester, const Size(400, 800), 3);
    try {
      await _figure(
        tester,
        vault,
        'lin',
        'Lin',
        await _png(tester, 1800, 1200, Colors.amber),
      );
      final figure = (await tester.runAsync(() => vault.figure('lin')))!;
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(
            body: Row(
              children: [
                FigureFace(vault, figure),
                Expanded(
                  child: FigureGallery(
                    vault: vault,
                    figures: [figure],
                    onOpen: (_) {},
                    onEdit: (_) async {},
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final list = find.descendant(
        of: find.byType(FigureGallery),
        matching: find.byType(RawImage),
      );
      await _pumpUntil(
        tester,
        () => _imageOf(tester, list) != null,
        'list thumbnail',
      );
      await _settle(tester);
      expect(reads, hasLength(1));
      expect(_cache.currentSize, 1, reason: 'one decode for both');
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('deleting a photo evicts only its own decodes', (tester) async {
    final vault = await _open(tester, const Size(800, 600));
    try {
      await _figure(
        tester,
        vault,
        'a',
        'Ada',
        await _png(tester, 600, 400, Colors.red),
      );
      await _figure(
        tester,
        vault,
        'b',
        'Bea',
        await _png(tester, 601, 400, Colors.green),
      );
      final album = await _png(tester, 602, 400, Colors.blue);
      await tester.runAsync(
        () => vault.db.execute(
          "INSERT INTO assets VALUES('photo-c','a','photo','c.png',?)",
          [album],
        ),
      );
      final figures = (await tester.runAsync(vault.figures))!;
      final a = figures.firstWhere((f) => f.id == 'a');
      final b = figures.firstWhere((f) => f.id == 'b');
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(
            body: Row(
              children: [
                FigureFace(vault, a),
                FigureFace(vault, b),
                FigureFace(vault, a.withPortrait('photo-c')),
              ],
            ),
          ),
        ),
      );
      final faces = find.byType(RawImage);
      await _pumpUntil(
        tester,
        () =>
            faces.evaluate().length == 3 &&
            tester.widgetList<RawImage>(faces).every((w) => w.image != null),
        'three faces',
      );
      await _settle(tester);
      Future<Object> key(String id) => ResizeImage(
        VaultPhoto(vault, id),
        width: 256,
        height: 256,
        policy: ResizeImagePolicy.fit,
      ).obtainKey(ImageConfiguration.empty);
      await tester.runAsync(
        () => vault.db.execute("DELETE FROM assets WHERE id='photo-c'"),
      );
      await tester.runAsync(
        () => VaultPhotos.of(vault).forgetDeleted(vault.db),
      );
      expect(_cache.containsKey(await key('photo-a')), isTrue);
      expect(_cache.containsKey(await key('photo-b')), isTrue);
      expect(_cache.statusForKey(await key('photo-c')).tracked, isFalse);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('a returning room draws its portrait after the cache empties', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(1440, 900));
    try {
      await _figure(
        tester,
        vault,
        'jessamine',
        'Jessamine',
        await _png(tester, 2000, 1333, Colors.purple),
      );
      await _figure(
        tester,
        vault,
        'ada',
        'Ada',
        await _png(tester, 1998, 1332, Colors.orange),
      );
      await _startIn(tester, vault, 'jessamine');
      await _pumpUntil(
        tester,
        () => _imageOf(tester, _roomImage()) != null,
        'Jessamine’s portrait',
      );
      await _settle(tester);
      await _tapRoom(tester, 'Ada');
      await _pumpUntil(
        tester,
        () =>
            _roomShown(tester) == 'ada' &&
            _imageOf(tester, _roomImage()) != null,
        'Ada’s portrait',
      );
      await _settle(tester);
      _cache.clear();
      await _tapRoom(tester, 'Jessamine');
      await _pumpUntil(
        tester,
        () => _roomShown(tester) == 'jessamine',
        'Jessamine’s room',
      );
      for (var frame = 0; frame < 10; frame++) {
        expect(
          _imageOf(tester, _roomImage()),
          isNotNull,
          reason: 'frame ${frame + 1} of the return',
        );
        await tester.runAsync(() => Future<void>.delayed(_step));
        await tester.pump(_step);
      }
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  // Android reports memory pressure on every app switch and empties the image
  // cache with it. The open room and the three rooms before it stay held.
  testWidgets('memory pressure keeps the last rooms drawn', (tester) async {
    final vault = await _open(tester, const Size(1440, 900));
    final rooms = [
      ('jessamine', 'Jessamine', Colors.purple),
      ('ada', 'Ada', Colors.orange),
      ('frank', 'Frank', Colors.cyan),
      ('bea', 'Beatrix', Colors.green),
      ('cy', 'Cyrus', Colors.red),
    ];
    try {
      for (final (id, name, color) in rooms) {
        await _figure(
          tester,
          vault,
          id,
          name,
          await _png(tester, 1800 + id.length, 1200, color),
        );
      }
      await _startIn(tester, vault, 'jessamine');
      for (final (id, name, _) in rooms) {
        if (id != 'jessamine') await _tapRoom(tester, name);
        await _pumpUntil(
          tester,
          () =>
              _roomShown(tester) == id &&
              _imageOf(tester, _roomImage()) != null,
          '$name’s portrait',
        );
        await _settle(tester);
      }
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.system.name,
        SystemChannels.system.codec.encodeMessage(<String, Object?>{
          'type': 'memoryPressure',
        }),
        (_) {},
      );
      expect(_cache.currentSize, 0, reason: 'the pressure emptied the cache');
      await tester.pump(_step);
      // Ada is the third room before Cyrus, the open one.
      await _tapRoom(tester, 'Ada');
      await _pumpUntil(tester, () => _roomShown(tester) == 'ada', 'Ada’s room');
      for (var frame = 0; frame < 10; frame++) {
        expect(
          _imageOf(tester, _roomImage()),
          isNotNull,
          reason: 'frame ${frame + 1} of the return',
        );
        await tester.runAsync(() => Future<void>.delayed(_step));
        await tester.pump(_step);
      }
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('a warmed room draws its portrait in its first frame', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(1440, 900));
    try {
      for (final (id, name, color) in [
        ('jessamine', 'Jessamine', Colors.purple),
        ('ada', 'Ada', Colors.orange),
        ('frank', 'Frank', Colors.cyan),
      ]) {
        await _figure(
          tester,
          vault,
          id,
          name,
          await _png(tester, 1800 + id.length, 1200, color),
        );
      }
      await _startIn(tester, vault, 'jessamine');
      await _pumpUntil(
        tester,
        () => _imageOf(tester, _roomImage()) != null,
        'Jessamine’s portrait',
      );
      await _settle(tester);
      // Warm-up reads the likeliest rooms after the first one shows.
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await _settle(tester);
      await _tapRoom(tester, 'Ada');
      await _pumpUntil(tester, () => _roomShown(tester) == 'ada', 'Ada’s room');
      expect(find.text(_line('Ada')), findsOneWidget);
      expect(_imageOf(tester, _roomImage()), isNotNull);
      final first = tester.getRect(_roomImage());
      await _settle(tester);
      expect(tester.getRect(_roomImage()), first);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('a hidden portrait is neither warmed nor kept', (tester) async {
    final reads = <String>[];
    VaultPhotos.debugBodyRead = reads.add;
    final vault = await _open(tester, const Size(1440, 900));
    try {
      for (final (id, name, color) in [
        ('nell', 'Nell', Colors.purple),
        ('osric', 'Osric', Colors.orange),
        ('wren', 'Wren', Colors.cyan),
      ]) {
        await _figure(
          tester,
          vault,
          id,
          name,
          await _png(tester, 1800 + id.length, 1200, color),
        );
      }
      await _startIn(tester, vault, 'nell', {
        Vault.portraitLayout['portraitShare']!: '0.0',
      });
      final faces = find.descendant(
        of: find.byType(FigureFace),
        matching: find.byType(RawImage),
      );
      await _pumpUntil(
        tester,
        () =>
            faces.evaluate().length >= 3 &&
            tester.widgetList<RawImage>(faces).every((w) => w.image != null),
        'the rail faces',
      );
      // Time for warm-up to reach the other rooms.
      for (var i = 0; i < 50; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      await _settle(tester);
      expect(_roomImage(), findsNothing);
      // Three faces take about half of this, one room's decode twice as much.
      expect(_cache.currentSizeBytes, lessThan(1 << 20));
      final before = reads.length;
      await tester.runAsync(() => VaultPhotos.of(vault).bytes('photo-nell'));
      expect(
        reads.length,
        before + 1,
        reason: 'the encoded original is not kept for a hidden portrait',
      );
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('a draft portrait leaves nothing in the image cache', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(800, 600));
    try {
      final draft = await _png(tester, 900, 600, Colors.brown);
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: AssetImageView(vault, 'draft', width: 300, draft: draft),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => _imageOf(tester, find.byType(RawImage)) != null,
        'the draft',
      );
      expect(_cache.currentSize, 1);
      await tester.pumpWidget(const SizedBox());
      await _settle(tester);
      expect(_cache.currentSize, 0);
      expect(_cache.liveImageCount, 0);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('cropping a deleted photo says it was deleted', (tester) async {
    final vault = await _open(tester, const Size(800, 600));
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => cropPhoto(context, vault, 'gone'),
                child: const Text('Crop'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Crop'));
      await _pumpUntil(
        tester,
        () => find.text('This photo was deleted.').evaluate().isNotEmpty,
        'the reason',
      );
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('the album names a damaged file and opens a photo in full', (
    tester,
  ) async {
    final picker = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = picker);
    FileSelectorPlatform.instance = _DamagedPhoto();
    final vault = await _open(tester, const Size(1000, 800));
    try {
      await _figure(
        tester,
        vault,
        'nell',
        'Nell',
        await _png(tester, 600, 900, Colors.teal),
      );
      final nell = (await tester.runAsync(() => vault.figure('nell')))!;
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: AlbumPage(vault, nell),
        ),
      );
      await _pumpUntil(
        tester,
        () => _imageOf(tester, find.byType(RawImage)) != null,
        'the album photo',
      );
      await tester.tap(find.byTooltip('Add photo'));
      await _pumpUntil(
        tester,
        () => find
            .textContaining('Keep could not open this photo.')
            .evaluate()
            .isNotEmpty,
        'the reason',
      );
      expect(find.textContaining('Exception'), findsNothing);
      await tester.tapAt(
        tester.getCenter(find.byType(RawImage)),
        buttons: kSecondaryMouseButton,
      );
      await _pumpUntil(
        tester,
        () => find.byTooltip('Crop portrait').evaluate().isNotEmpty,
        'the full photo',
      );
      await _settle(tester);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('deleting the portrait falls back to the oldest photo left', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(1400, 900));
    try {
      final photo = await _png(tester, 600, 900, Colors.teal);
      await _figure(tester, vault, 'nell', 'Nell', photo);
      final nell = (await tester.runAsync(() async {
        for (final id in ['photo-b', 'photo-c']) {
          await vault.db.execute(
            "INSERT INTO assets VALUES(?,'nell','photo',?,?)",
            [id, '$id.png', photo],
          );
        }
        await vault.db.execute(
          "UPDATE figures SET portrait='photo-b' WHERE id='nell'",
        );
        return vault.figure('nell');
      }))!;
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: AlbumPage(vault, nell),
        ),
      );
      Finder card(String id) => find.byKey(ValueKey(id));
      await _pumpUntil(
        tester,
        () => card('photo-c').evaluate().isNotEmpty,
        'the album',
      );
      final dynamic page = tester.state(find.byType(AlbumPage));
      Future<String?> portraitAfterDeleting(String id) async {
        await _settle(tester);
        await tester.tap(
          find.descendant(
            of: card(id),
            matching: find.byTooltip('Delete photo'),
          ),
        );
        await _pumpUntil(
          tester,
          () => find.text('Delete this photo?').evaluate().isNotEmpty,
          'the question',
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await _pumpUntil(
          tester,
          () => card(id).evaluate().isEmpty && !(page.busy as bool),
          '$id to go',
        );
        expect(page.problem, isNull);
        return (await tester.runAsync(() => vault.figure('nell')))!.portrait;
      }

      expect(await portraitAfterDeleting('photo-c'), 'photo-b');
      expect(await portraitAfterDeleting('photo-b'), 'photo-nell');
      expect(await portraitAfterDeleting('photo-nell'), isNull);
      expect(find.text('No photos yet.'), findsOneWidget);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('a screen reader can open Portrait size on a phone', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(400, 800));
    final share = ValueNotifier(.34);
    addTearDown(share.dispose);
    try {
      await _figure(
        tester,
        vault,
        'nell',
        'Nell',
        await _png(tester, 600, 900, Colors.teal),
      );
      final nell = (await tester.runAsync(() => vault.figure('nell')))!;
      var chosen = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(
            KeepPalette.keep,
          ).copyWith(platform: TargetPlatform.android),
          home: Scaffold(
            body: RoomPortrait(
              vault,
              nell,
              share,
              () => chosen++,
              () {},
              const SizedBox(),
              phoneControls: (_) => const SizedBox(),
              placement: 'Auto',
              fitEntire: false,
              keyboardOpen: false,
            ),
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () => _imageOf(tester, _roomImage()) != null,
        'the portrait',
      );
      final node = tester.getSemantics(find.bySemanticsLabel('Portrait size'));
      expect(node.getSemanticsData().hasAction(ui.SemanticsAction.tap), isTrue);
      node.owner!.performAction(node.id, ui.SemanticsAction.tap);
      expect(chosen, 1);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);

  testWidgets('closing the crop page releases its preview', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 800);
    addTearDown(tester.view.reset);
    final bytes = await _png(tester, 1500, 1000, Colors.brown);
    await tester.pumpWidget(
      MaterialApp(
        theme: keepTheme(
          KeepPalette.keep,
        ).copyWith(platform: TargetPlatform.windows),
        home: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => editPortraitCrop(context, bytes, const {}),
              child: const Text('Crop'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Crop'));
    await _pumpUntil(
      tester,
      () => tester
          .widgetList<RawImage>(find.byType(RawImage))
          .any((w) => w.image != null),
      'crop preview',
    );
    await _settle(tester);
    await tester.tap(find.text('Cancel'));
    // The page's exit transition outlasts _settle's quiet window.
    await _pumpUntil(
      tester,
      () => find.text('Cancel').evaluate().isEmpty,
      'crop page closed',
    );
    await _settle(tester);
    expect(find.byType(RawImage), findsNothing);
    expect(_cache.currentSize, 0);
    expect(_cache.liveImageCount, 0);
  }, timeout: _slow);

  testWidgets('a gallery tile decodes once and reopens packed right', (
    tester,
  ) async {
    final vault = await _open(tester, const Size(1200, 800));
    try {
      await _figure(
        tester,
        vault,
        'ada',
        'Ada',
        await _png(tester, 1500, 1000, Colors.lime),
      );
      final figure = (await tester.runAsync(() => vault.figure('ada')))!;
      Widget gallery() => MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: Scaffold(
          body: FigureGallery(
            vault: vault,
            figures: [figure],
            onOpen: (_) {},
            onEdit: (_) async {},
          ),
        ),
      );
      await tester.pumpWidget(gallery());
      final tile = find.descendant(
        of: find.byType(FigureGallery),
        matching: find.byType(RawImage),
      );
      await _pumpUntil(
        tester,
        () => _imageOf(tester, tile) != null,
        'gallery photo',
      );
      await _settle(tester);
      // A cold tile decodes at its packed width only, not also at the
      // placeholder's.
      expect(_cache.currentSize, 1);
      final settled = tester.getSize(find.byType(Card)).width;
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(gallery());
      expect(tester.getSize(find.byType(Card)).width, settled);
    } finally {
      await _leave(tester, vault);
    }
  }, timeout: _slow);
}
