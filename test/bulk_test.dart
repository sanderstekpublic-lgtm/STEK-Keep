import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
// Transitive through file_selector. Mocking the platform interface is the
// only way to answer Save As without a window.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show KeepPalette, failureText, keepTheme;
import 'package:keep/backup.dart';
import 'package:keep/figure_card.dart' show figureCardName;
import 'package:keep/figure_file.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/fakes.dart';
import 'support/room.dart' show RoomTester, useThrowawayVault;

// Save As answered with a fixed path, as if the owner picked it. [seen] runs
// while the dialog would be open.
class _SaveAs extends FileSelectorPlatform with MockPlatformInterfaceMixin {
  final String destination;
  final void Function() seen;
  var calls = 0;
  _SaveAs(this.destination, this.seen);
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    calls++;
    seen();
    return FileSaveLocation(destination);
  }
}

// A desktop backup's sibling as Windows can treat it after a failed export:
// the flush before the rename meets a full drive, and Defender, scanning the
// file just closed, holds it so it cannot be deleted. Every other call
// reaches the real file.
class _HeldSibling extends Fake implements File {
  final File real;
  _HeldSibling(this.real);
  @override
  String get path => real.path;
  @override
  File get absolute => real.absolute;
  @override
  Uri get uri => real.uri;
  @override
  Future<bool> exists() => real.exists();
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    // A journal SQLite left beside it, which the cleanup must still remove.
    await File('$path-journal').writeAsString('journal');
    throw FileSystemException(
      'Cannot flush',
      path,
      const OSError('There is not enough space on the disk', 112),
    );
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException(
        'Deletion failed',
        path,
        const OSError('The file is being used by another process', 32),
      );
}

const _password = 'harbour lantern ferry at seven';

String _name(String path) => path.split(RegExp(r'[/\\]')).last;

// Fictional album bodies: a format signature, then bytes that do not repeat.
Uint8List _body(List<int> signature, int length) => Uint8List.fromList([
  ...signature,
  for (var i = signature.length; i < length; i++) (i * 131 + 7) & 0xff,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final (:root, store: _) = useThrowawayVault();
  setUp(() => Directory('${root().path}/saved').create());

  List<String> filesUnder(String path) => [
    for (final f in Directory(path).listSync(recursive: true))
      if (f is File) f.path,
  ];

  test('a Figure ZIP stores images and PDFs and deflates text', () async {
    final vault = await Vault.open();
    addTearDown(vault.close);
    final png = _body([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], 4096);
    final jpeg = _body([0xff, 0xd8, 0xff, 0xe0], 4096);
    final pdf = _body('%PDF-1.7\n'.codeUnits, 4096);
    final notes = Uint8List.fromList(
      ('Wren keeps the harbour light on a windy coast. ' * 40).codeUnits,
    );
    await vault.db.writeTransaction((tx) async {
      await Figure(
        id: 'room',
        name: 'Wren',
        soul: 'You are Wren, who keeps the harbour light.',
      ).insert(tx);
      for (final (id, kind, name, body) in [
        ('a1', 'photo', 'Harbour.png', png),
        ('a2', 'photo', 'Pier.jpg', jpeg),
        ('a3', 'Original document', 'Tide table.pdf', pdf),
        ('a4', 'Figure source', 'Notes', notes),
      ]) {
        await tx.execute('INSERT INTO assets VALUES(?,?,?,?,?)', [
          id,
          'room',
          kind,
          name,
          body,
        ]);
      }
      await tx.execute("UPDATE figures SET portrait='a1' WHERE id='room'");
    });
    final figure = await vault.figure('room');
    final zip = ZipDecoder().decodeBytes(await encodeFigure(vault, figure));
    final entries = {for (final f in zip.files) f.name: f};
    expect(entries.keys, [
      'photos/0.png',
      'photos/1.jpg',
      'photos/2.pdf',
      'photos/3.txt',
      figureCardName,
    ]);
    for (final name in ['photos/0.png', 'photos/1.jpg', 'photos/2.pdf']) {
      expect(entries[name]!.compression, CompressionType.none, reason: name);
    }
    expect(entries['photos/3.txt']!.compression, CompressionType.deflate);
    expect(entries[figureCardName]!.compression, CompressionType.deflate);
    expect(entries['photos/0.png']!.content, png);
    expect(entries['photos/3.txt']!.content, notes);

    // The export itself: written to its stage, published at the Save As
    // path, and the stage gone afterwards.
    final destination = '${root().path}/saved/Wren.zip';
    final saveAs = _SaveAs(destination, () {});
    FileSelectorPlatform.instance = saveAs;
    await shareFigure(vault, figure);
    expect(saveAs.calls, 1);
    expect(filesUnder('${root().path}/temp'), isEmpty);
    final imported = await EditableFigure.read(destination);
    expect(imported.name, 'Wren');
    expect([for (final a in imported.assets) a.bytes], [png, jpeg, pdf, notes]);
    expect(
      [for (final a in imported.assets) a.portrait],
      [true, false, false, false],
    );
  });

  test(
    'an export that fails keeps its own error when its stage cannot go',
    () async {
      final stage = RegExp(r'keep-stage[/\\][a-f0-9]{32}$');
      late File staged;
      Object thrown = 'nothing thrown';
      try {
        await IOOverrides.runZoned(
          () => withExportStage('export', (file) async {
            staged = file;
            await file.writeAsString('Card, album and transcript');
            throw StateError('Save As failed: the destination is full.');
          }),
          createDirectory: (path) {
            final real = Zone.root.run(() => Directory(path));
            return stage.hasMatch(path) ? HeldStage(real) : real;
          },
        );
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isA<StateError>());
      final message = failureText(thrown);
      expect(message, startsWith('Save As failed: the destination is full.'));
      expect(message, contains('Deletion failed'));
      // What is left keeps its lock, and the next start removes it.
      expect(await staged.exists(), isTrue);
      expect(await File('${staged.parent.path}.lock').exists(), isTrue);
      await removeInterruptedExports();
      expect(filesUnder('${root().path}/temp'), isEmpty);
    },
  );

  test(
    'a desktop backup that fails keeps its own error when its file cannot go',
    () async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      await vault.db.writeTransaction(
        (tx) =>
            Figure(id: 'room', name: 'Wren', soul: 'You are Wren.').insert(tx),
      );
      final saved = '${root().path}/saved';
      final sibling = RegExp(r'[/\\]\.keep-[a-f0-9]+\.tmp$');
      Object thrown = 'nothing thrown';
      try {
        await IOOverrides.runZoned(
          () => saveBackupBeside(
            vault,
            File('$saved/Keep.keepvault'),
            _password,
            _password,
          ),
          createFile: (path) {
            final real = Zone.root.run(() => File(path));
            return sibling.hasMatch(path) ? _HeldSibling(real) : real;
          },
        );
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isA<StateError>());
      final message = failureText(thrown);
      // The full drive comes first, then the file the owner has to delete.
      expect(message, startsWith('FileSystemException: Cannot flush'));
      expect(message, contains('being used by another process'));
      final left = filesUnder(saved);
      expect(left.map(_name), [matches(r'^\.keep-[a-f0-9]+\.tmp$')]);
      expect(message, contains(_name(left.single)));
      // The journal after it was still removed, and nothing was published.
      expect(await File('${left.single}-journal').exists(), isFalse);
    },
  );

  test('a restore is in the database file before it is marked ready', () async {
    final source = await Vault.open();
    addTearDown(source.close);
    await source.db.writeTransaction(
      (tx) =>
          Figure(id: 'room', name: 'Wren', soul: 'You are Wren.').insert(tx),
    );
    final backup = File('${root().path}/saved/Keep.keepvault');
    await exportVault(source, backup, _password, _password);
    final restored = await restoreBackup(backup, _password);
    addTearDown(restored.close);
    final folder = '${root().path}/support/vaults/${restored.profile}';
    expect(await File('$folder/ready').exists(), isTrue);
    // Everything the import committed has left the write-ahead log, so the
    // database file alone holds the restore the marker vouches for.
    final wal = File('$folder/vault.sqlite-wal');
    expect(await wal.exists() ? await wal.length() : 0, 0);
    expect((await restored.figure('room')).name, 'Wren');
  });

  test('a backup carries the favorites of every branch', () async {
    final source = await Vault.open();
    addTearDown(source.close);
    await source.db.writeTransaction(
      (tx) =>
          Figure(id: 'room', name: 'Wren', soul: 'You are Wren.').insert(tx),
    );
    final first = await source.append('room', null, null, 'user', 'Hello');
    final left = await source.append('room', first, first, 'assistant', 'One');
    final kept = await source.append('room', first, left, 'assistant', 'Two');
    await source.setFavorite('room', left, true);
    await source.setFavorite('room', kept, true);
    final backup = File('${root().path}/saved/Keep.keepvault');
    await exportVault(source, backup, _password, _password);
    final restored = await restoreBackup(backup, _password);
    addTearDown(restored.close);
    expect(
      {for (final m in await restored.favoriteMessages('room')) m.body},
      {'One', 'Two'},
    );
  });

  testWidgets('a desktop backup is written once, beside the chosen file', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 2000);
    addTearDown(tester.view.reset);
    final temp = '${root().path}/temp', saved = '${root().path}/saved';
    final destination = '$saved/Keep.keepvault';
    final album = _body([0xff, 0xd8, 0xff, 0xe0], 1 << 20);
    // What exists while Save As is open: any backup bytes already written.
    // Only the owner's previous file in the saved folder is excused; a staged
    // copy carries the same name (temp/keep-stage/<hex>/Keep.keepvault).
    final atSaveAs = <String>[];
    final saveAs = _SaveAs(destination, () {
      for (final dir in [temp, saved]) {
        for (final path in filesUnder(dir)) {
          final previous = dir == saved && _name(path) == 'Keep.keepvault';
          if (File(path).lengthSync() > 0 && !previous) atSaveAs.add(path);
        }
      }
    });
    FileSelectorPlatform.instance = saveAs;
    final vault = (await tester.runAsync(() async {
      final vault = await Vault.open();
      await vault.db.writeTransaction(
        (tx) =>
            Figure(id: 'room', name: 'Wren', soul: 'You are Wren.').insert(tx),
      );
      await vault.db.execute(
        "INSERT INTO assets VALUES('a1','room','photo','Pier.jpg',?)",
        [album],
      );
      // The owner's previous backup at the chosen name.
      await File(destination).writeAsString('previous backup');
      return vault;
    }))!;
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: VaultPage(vault, (_) async {}),
        ),
      );
      await tester.pump();
      final fields = find.byType(TextField);
      final save = find.text('Save encrypted backup');
      Future<String> export(String password, String confirmation) async {
        await tester.enterText(fields.at(0), password);
        await tester.enterText(fields.at(1), confirmation);
        await tester.ensureVisible(save);
        await tester.pump();
        await tester.tap(save);
        await tester.pump();
        final busy = find.byType(LinearProgressIndicator);
        final clock = Stopwatch()..start();
        while (busy.evaluate().isNotEmpty) {
          if (clock.elapsed > const Duration(minutes: 2)) {
            fail('The backup export did not finish');
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
        return '${(tester.state(find.byType(VaultPage)) as dynamic).problem}';
      }

      // A mistyped confirmation is refused before Save As opens.
      expect(
        await export(_password, '$_password!'),
        contains('The two passwords differ'),
      );
      expect(saveAs.calls, 0);

      expect(await export(_password, _password), 'Encrypted backup saved.');
      expect(saveAs.calls, 1);
      // No backup existed anywhere while the owner was choosing the file.
      expect(atSaveAs, isEmpty);
      // The published backup replaced the old file, and nothing else is
      // left in the owner's folder or the temporary folder.
      expect(filesUnder(saved).map(_name), ['Keep.keepvault']);
      expect(filesUnder(temp), isEmpty);
    } finally {
      await tester.pumpWidget(const SizedBox());
      await tester.settle(vault.close(), 'the vault to close');
    }
    final restored = (await tester.runAsync(() async {
      final restored = await Vault.open(profile: 'restore-0123456789ab');
      try {
        await importVault(restored, File(destination), _password);
        return (await restored.db.get(
          "SELECT body FROM assets WHERE id='a1'",
        ))['body'];
      } finally {
        await restored.close();
      }
    }))!;
    expect(restored, album);
  });
}
