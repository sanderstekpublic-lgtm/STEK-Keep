import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/figure_file.dart';
import 'package:keep/main.dart' show KeepApp;
import 'package:keep/vault.dart';

import 'support/fakes.dart';
import 'support/room.dart' show RoomTester, useThrowawayVault;

// Records when the unpublished sibling is flushed and when it is renamed over
// the destination. Every other path is an ordinary file.
class _RecordedSibling extends Fake implements File {
  final File real;
  final List<String> events;
  _RecordedSibling(this.real, this.events);
  @override
  String get path => real.path;
  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    await real.create(recursive: recursive, exclusive: exclusive);
    return this;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _RecordedHandle(await real.open(mode: mode), events);
  @override
  Future<File> rename(String newPath) async {
    events.add('rename');
    return real.rename(newPath);
  }

  @override
  Future<bool> exists() => real.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      real.delete(recursive: recursive);
}

class _RecordedHandle extends Fake implements RandomAccessFile {
  final RandomAccessFile real;
  final List<String> events;
  _RecordedHandle(this.real, this.events);
  @override
  Future<RandomAccessFile> flush() async {
    await real.flush();
    events.add('flush');
    return this;
  }

  @override
  Future<void> close() => real.close();
}

// A stored ZIP written by hand, so one central entry can declare a zip64
// uncompressed size of 0x8000000000000000, which reads as -2^63.
Uint8List _storedZip(Map<String, Uint8List> files, String hostile) {
  final out = BytesBuilder(), central = BytesBuilder();
  void u16(BytesBuilder b, int v) => b.add([v & 0xff, v >> 8 & 0xff]);
  void u32(BytesBuilder b, int v) =>
      b.add([for (var i = 0; i < 4; i++) v >> (8 * i) & 0xff]);
  var count = 0;
  void entry(String name, Uint8List data, {bool zip64 = false}) {
    final n = utf8.encode(name), crc = getCrc32(data), offset = out.length;
    u32(out, 0x04034b50);
    for (final v in [20, 0, 0, 0, 0]) {
      u16(out, v);
    }
    u32(out, crc);
    u32(out, data.length);
    u32(out, data.length);
    u16(out, n.length);
    u16(out, 0);
    out
      ..add(n)
      ..add(data);
    final extra = zip64 ? [1, 0, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0x80] : <int>[];
    u32(central, 0x02014b50);
    for (final v in [20, 20, 0, 0, 0, 0]) {
      u16(central, v);
    }
    u32(central, crc);
    u32(central, data.length);
    u32(central, zip64 ? 0xffffffff : data.length);
    for (final v in [n.length, extra.length, 0, 0, 0]) {
      u16(central, v);
    }
    u32(central, 0);
    u32(central, offset);
    central
      ..add(n)
      ..add(extra);
    count++;
  }

  entry(hostile, Uint8List(0), zip64: true);
  files.forEach(entry);
  final directory = central.takeBytes(), start = out.length;
  out.add(directory);
  u32(out, 0x06054b50);
  for (final v in [0, 0, count, count]) {
    u16(out, v);
  }
  u32(out, directory.length);
  u32(out, start);
  u16(out, 0);
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final (:root, :store) = useThrowawayVault();
  // The active profile names a restore that is gone, so a start ends on the
  // screen that reports it without opening a room.
  const missing = 'restore-0123456789ab';

  Future<void> start(WidgetTester tester) async {
    store().values[Vault.activeProfileKey] = missing;
    final program = (await tester.runAsync(
      () => ui.FragmentProgram.fromAsset('shaders/midnight.frag'),
    ))!;
    await tester.pumpWidget(KeepApp(program));
    // The main vault row appears once the vault list has loaded from disk.
    // A listing still open at the end keeps Windows from deleting the folder.
    final elapsed = Stopwatch()..start();
    while (find.text('Open main vault').evaluate().isEmpty) {
      if (elapsed.elapsed > const Duration(seconds: 5)) {
        fail('Timed out waiting for the start to finish');
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  Future<bool> present(WidgetTester tester, FileSystemEntity entity) async =>
      (await tester.runAsync(entity.exists))!;

  test('a negative zip64 size cannot cancel the expansion bound', () async {
    final vault = await Vault.open();
    addTearDown(vault.close);
    await vault.db.writeTransaction(
      (tx) =>
          Figure(id: 'room', name: 'Nell', soul: 'You are Nell.').insert(tx),
    );
    final export = ZipDecoder().decodeBytes(
      await encodeFigure(vault, await vault.figure('room')),
    );
    final zip = File('${root().path}/hostile.zip');
    await zip.writeAsBytes(
      _storedZip({
        for (final f in export.files)
          if (f.isFile) f.name: f.content,
      }, 'pad/'),
    );
    await expectLater(
      EditableFigure.read(zip.path),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('unsafe, repeated or oversized'),
        ),
      ),
    );
  });

  testWidgets('the next start removes an interrupted restore and its key', (
    tester,
  ) async {
    const interrupted = 'restore-aaaaaaaaaaaa', kept = 'restore-bbbbbbbbbbbb';
    await tester.runAsync(() async {
      // Killed before or after import: the destination never became ready.
      final partial = await Vault.open(profile: interrupted);
      await partial.close();
      final saved = await Vault.open(profile: kept);
      await saved.markRestored();
      await saved.close();
    });
    final vaults = '${root().path}/support/vaults';
    expect(store().values['keep.vaults.$interrupted.sqlcipher'], isNotNull);
    await start(tester);
    expect(await present(tester, Directory('$vaults/$interrupted')), isFalse);
    expect(store().values['keep.vaults.$interrupted.sqlcipher'], isNull);
    // A restore that finished is the owner's vault and stays.
    expect(await present(tester, File('$vaults/$kept/ready')), isTrue);
    expect(store().values['keep.vaults.$kept.sqlcipher'], isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a restore still importing keeps its destination', (
    tester,
  ) async {
    const importing = 'restore-cccccccccccc';
    final destination = (await tester.runAsync(
      () => Vault.open(profile: importing),
    ))!;
    await start(tester);
    final folder = '${root().path}/support/vaults/$importing';
    expect(await present(tester, File('$folder/vault.sqlite')), isTrue);
    expect(store().values['keep.vaults.$importing.sqlcipher'], isNotNull);
    await tester.pumpWidget(const SizedBox());
    await tester.settle(destination.close(), 'the vault to close');
  });

  testWidgets('the next start removes copies an interrupted export left', (
    tester,
  ) async {
    final temp = '${root().path}/temp';
    final left = [
      // RC 1.2 staged Figure ZIPs and backups beside everything else.
      File('$temp/export-${'1' * 32}'),
      File('$temp/keep-${'2' * 10}.keepvault'),
      File('$temp/keep-${'2' * 10}.keepvault-journal'),
      // A stage whose export was killed: its lock is free.
      File('$temp/keep-stage/${'3' * 32}.lock'),
      File('$temp/keep-stage/${'3' * 32}/export'),
    ];
    final unrelated = File('$temp/keep-voice-0123456789abcdef.wav');
    await tester.runAsync(() async {
      for (final file in [...left, unrelated]) {
        await file.create(recursive: true);
        await file.writeAsString('Card, album and transcript');
      }
    });
    await start(tester);
    for (final file in left) {
      expect(await present(tester, file), isFalse, reason: file.path);
    }
    expect(
      await present(tester, Directory('$temp/keep-stage/${'3' * 32}')),
      isFalse,
    );
    expect(await present(tester, unrelated), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'a stage in use survives the sweep and goes when its export ends',
    () async {
      final stages = Directory('${root().path}/temp/keep-stage');
      late File staged;
      await withExportStage('export', (file) async {
        staged = file;
        await file.writeAsString('Card, album and transcript');
        await removeInterruptedExports();
        expect(await file.readAsString(), 'Card, album and transcript');
      });
      expect(await staged.exists(), isFalse);
      expect(await stages.list().isEmpty, isTrue);
      // A failed export removes its stage the same way.
      await expectLater(
        withExportStage('export', (file) async {
          staged = file;
          await file.writeAsString('partial');
          throw const FileSystemException('Disk full');
        }),
        throwsA(isA<FileSystemException>()),
      );
      expect(await staged.exists(), isFalse);
      expect(await stages.list().isEmpty, isTrue);
    },
  );

  test(
    'a stage that fails to delete keeps its lock for the next start',
    () async {
      final stages = Directory('${root().path}/temp/keep-stage');
      final stage = RegExp(r'keep-stage[/\\][a-f0-9]{32}$');
      late File staged;
      await expectLater(
        IOOverrides.runZoned(
          () => withExportStage('export', (file) async {
            staged = file;
            await file.writeAsString('Card, album and transcript');
          }),
          createDirectory: (path) {
            final real = Zone.root.run(() => Directory(path));
            return stage.hasMatch(path) ? HeldStage(real) : real;
          },
        ),
        throwsA(isA<FileSystemException>()),
      );
      // The plaintext stage is still there, and so is the lock that finds it.
      expect(await staged.exists(), isTrue);
      expect(await File('${staged.parent.path}.lock').exists(), isTrue);
      await removeInterruptedExports();
      expect(await staged.parent.exists(), isFalse);
      expect(await stages.list().isEmpty, isTrue);
    },
  );

  test('Save As flushes the new file before it replaces the old one', () async {
    final chosen = File('${root().path}/Keep.keepvault');
    await chosen.writeAsString('previous complete backup');
    final staged = File('${root().path}/verified');
    await staged.writeAsString('replacement');
    final events = <String>[];
    await IOOverrides.runZoned(
      () => publishDesktopExport(staged, chosen),
      createFile: (path) {
        final real = Zone.root.run(() => File(path));
        return path.contains('.keep-') ? _RecordedSibling(real, events) : real;
      },
    );
    expect(events, ['flush', 'rename']);
    expect(await chosen.readAsString(), 'replacement');
  });
}
