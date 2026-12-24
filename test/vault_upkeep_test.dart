// Opening, restoring, deleting and reading a vault: what each says when it
// cannot go on, and what it leaves behind.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Transitive through file_selector. Mocking the platform interface is the
// only way to answer a file picker without a window.
// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show KeepPalette, failureText, keepTheme;
import 'package:keep/backup.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/fakes.dart';
import 'support/room.dart';

const _password = 'harbour lantern ferry at seven';
const _restored = 'restore-aaaaaaaaaaaa', _other = 'restore-bbbbbbbbbbbb';

/// A file picker that would choose nothing. It counts how often it opened.
class _Picker extends FileSelectorPlatform with MockPlatformInterfaceMixin {
  var calls = 0;
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    calls++;
    return null;
  }
}

/// A key store that refuses to delete [kept].
class _Refusing extends MemoryStore {
  String? kept;
  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) async {
    if (key == kept) throw StateError('Credential store unavailable');
    await super.delete(key: key, options: options);
  }
}

/// A database Windows will not delete, as while Defender scans the file just
/// closed.
class _HeldDatabase extends Fake implements File {
  final File real;
  _HeldDatabase(this.real);
  @override
  String get path => real.path;
  @override
  Future<bool> exists() => real.exists();
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException(
        'Deletion failed',
        path,
        const OSError('The file is being used by another process', 32),
      );
}

/// A backup whose bytes go bad after it was written. Keep asks for the
/// absolute path only when it reopens the file.
class _DamagedBackup extends Fake implements File {
  final File real;
  _DamagedBackup(this.real);
  @override
  String get path => real.path;
  @override
  Future<bool> exists() => real.exists();
  @override
  File get absolute {
    real.writeAsBytesSync(List.filled(4096, 42));
    return real.absolute;
  }
}

Matcher _says(String text) =>
    predicate<Object>((e) => failureText(e).contains(text), 'says "$text"');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();

  MemoryStore store() => FlutterSecureStoragePlatform.instance as MemoryStore;
  Future<String> vaults() async =>
      '${(await getApplicationSupportDirectory()).path}/vaults';
  Future<File> backupFile() async =>
      File('${(await getTemporaryDirectory()).path}/Keep.keepvault');

  Future<Vault> studio() async {
    final vault = await Vault.open();
    addTearDown(vault.close);
    return vault;
  }

  Future<void> insert(Vault vault, String id, String name) =>
      vault.db.writeTransaction(
        (tx) => Figure(id: id, name: name, soul: 'You are $name.').insert(tx),
      );

  Future<List<String>> folders() async => [
    await for (final entry in Directory(await vaults()).list())
      entry.uri.pathSegments.where((s) => s.isNotEmpty).last,
  ];

  group('opening', () {
    test('a vault still open here says so and opens once it closes', () async {
      final first = await Vault.open();
      await expectLater(Vault.open(), throwsA(_says('still finishing work')));
      // The refused opening left the first one its claim.
      await expectLater(Vault.open(), throwsA(_says('still finishing work')));
      await first.close();
      await (await Vault.open()).close();
    });

    test('a vault from a newer Keep says to update', () async {
      final vault = await Vault.open();
      await vault.db.writeTransaction(
        (tx) => tx.execute('PRAGMA user_version=${vaultVersion + 1}'),
      );
      await vault.close();
      await expectLater(Vault.open(), throwsA(_says('Update Keep')));
    });

    test(
      'the last change of a restore is not the upgrade that reads it',
      () async {
        final vault = await Vault.open(profile: _restored);
        await vault.markRestored();
        await vault.db.writeTransaction(
          (tx) => tx.execute('PRAGMA user_version=29'),
        );
        await vault.close();
        final written = DateTime(2026, 1, 2);
        await File(
          '${await vaults()}/$_restored/vault.sqlite',
        ).setLastModified(written);
        final opened = await Vault.open(profile: _restored, savedRestore: true);
        addTearDown(opened.close);
        expect((await opened.restoreDates()).modified, written);
      },
    );
  });

  test('the next start finishes a deletion that was interrupted', () async {
    final refusing = _Refusing()..kept = 'keep.vaults.$_restored.sqlcipher';
    FlutterSecureStoragePlatform.instance = refusing;
    final vault = await Vault.open(profile: _restored);
    await vault.markRestored();
    await secure.write(key: 'keep.vaults.sync.$_restored.project', value: '{}');
    await expectLater(vault.deleteLocalRestore(), throwsStateError);
    expect(await Vault.profiles(), isEmpty);

    refusing.kept = null;
    await Vault.removeInterruptedRestores();
    expect(await folders(), isEmpty);
    expect(refusing.values.keys.where((k) => k.contains(_restored)), isEmpty);
  });

  test('only a restored vault that is not in use can be deleted', () async {
    final main = await Vault.open();
    await insert(main, 'wren', 'Wren');
    await expectLater(
      main.deleteLocalRestore(),
      throwsA(_says('Choose a restored vault to delete.')),
    );
    expect((await main.figure('wren')).name, 'Wren');
    await main.close();

    final active = await Vault.open(profile: _restored);
    await active.markRestored();
    await secure.write(key: Vault.activeProfileKey, value: _restored);
    await expectLater(
      active.deleteLocalRestore(),
      throwsA(_says('Switch to another vault')),
    );
    expect(
      await File('${await vaults()}/$_restored/vault.sqlite').exists(),
      isTrue,
    );

    await secure.write(key: Vault.activeProfileKey, value: 'studio');
    await secure.write(key: 'keep.vaults.sync.$_restored.project', value: '{}');
    final idle = await Vault.open(profile: _restored, savedRestore: true);
    await idle.deleteLocalRestore();
    expect(await folders(), ['studio']);
    expect(store().values.keys.where((k) => k.contains(_restored)), isEmpty);
    expect((await (await studio()).figure('wren')).name, 'Wren');
  });

  group('backups', () {
    test('a backup that cannot be reopened is not reported as saved', () async {
      final vault = await studio();
      await insert(vault, 'wren', 'Wren');
      await expectLater(
        exportVault(
          vault,
          _DamagedBackup(await backupFile()),
          _password,
          _password,
        ),
        throwsA(_says('could not reopen the new backup')),
      );
    });

    test('the previous archive restores; unknown ones are refused', () async {
      final vault = await studio();
      await insert(vault, 'wren', 'Wren');
      final file = await backupFile();
      await exportVault(vault, file, _password, _password);
      late int current;
      void stamp(int Function() version, [String? change]) {
        final archive = sqlite.sqlite3.open(file.path);
        try {
          archive.execute("PRAGMA key='$_password'");
          current =
              archive.select('PRAGMA user_version').first.values.first as int;
          if (change != null) archive.execute(change);
          archive.execute('PRAGMA user_version=${version()}');
        } finally {
          archive.close();
        }
      }

      stamp(() => current + 1);
      await expectLater(
        restoreBackup(file, _password),
        throwsA(_says('A newer Keep wrote this backup')),
      );
      stamp(() => 18);
      await expectLater(
        restoreBackup(file, _password),
        throwsA(_says('Unsupported backup version')),
      );
      // Archive 27 has no favorites.
      stamp(() => 27, 'DROP TABLE favorites');
      final restored = await restoreBackup(file, _password);
      addTearDown(restored.close);
      expect((await restored.figure('wren')).name, 'Wren');
    });

    test('a shared portrait size becomes this device’s own at once', () async {
      final vault = await studio();
      await vault.db.execute(
        "INSERT INTO preferences VALUES('room.option.portraitShare','0.5')",
      );
      final file = await backupFile();
      await exportVault(vault, file, _password, _password);
      final restored = await restoreBackup(file, _password);
      addTearDown(restored.close);
      final rows = {
        for (final row in await restored.db.getAll('SELECT * FROM preferences'))
          row['key']: row['value'],
      };
      expect(rows[Vault.portraitLayout['portraitShare']], '0.5');
      expect(rows, isNot(contains('room.option.portraitShare')));
    });

    test('a wrong password leaves no vault and no key', () async {
      final vault = await studio();
      final file = await backupFile();
      await exportVault(vault, file, _password, _password);
      await expectLater(
        restoreBackup(file, 'wrong'),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Check the password'),
          ),
        ),
      );
      expect(await folders(), ['studio']);
      expect(store().values.keys.where((k) => k.contains('restore-')), isEmpty);
    });

    test('a failed cleanup does not hide why the restore failed', () async {
      final vault = await studio();
      final file = await backupFile();
      await exportVault(vault, file, _password, _password);
      final database = RegExp(r'restore-[a-f0-9]{12}[/\\]vault\.sqlite$');
      Object thrown = 'nothing thrown';
      try {
        await IOOverrides.runZoned(
          () => restoreBackup(file, 'wrong'),
          createFile: (path) {
            final real = Zone.root.run(() => File(path));
            return database.hasMatch(path) ? _HeldDatabase(real) : real;
          },
        );
      } catch (e) {
        thrown = e;
      }
      final message = failureText(thrown);
      expect(message, startsWith('Keep could not open the backup.'));
      expect(message, contains('being used by another process'));
      // As it promises, the next start removes the rest.
      await Vault.removeInterruptedRestores();
      expect(await folders(), ['studio']);
    });
  });

  group('models', () {
    ModelSettings tuned(double temperature) => ModelSettings(
      endpoint: 'provider:lab',
      model: 'b',
      temperature: temperature,
    );

    test('Use default keeps the controls for the next time', () async {
      final vault = await studio();
      await insert(vault, 'nell', 'Nell');
      Future<String?> remembered() async => (await vault.db.getOptional(
        'SELECT value FROM preferences WHERE key=?',
        [modelPreference('nell', 'provider:lab', 'b')],
      ))?['value'];
      await vault.saveModel('nell', tuned(.7));
      expect(await remembered(), isNull);
      await vault.useDefault('nell');
      expect((await vault.figure('nell')).followsDefault, isTrue);
      expect(jsonDecode((await remembered())!)['temperature'], .7);
      // Chosen again, the row holds the controls and the copy is gone.
      await vault.saveModel('nell', tuned(1.1));
      expect(await remembered(), isNull);
      expect((await vault.figure('nell')).route.temperature, 1.1);
    });

    test('a What If made before any model follows the shared one', () async {
      final vault = await studio();
      await insert(vault, 'nell', 'Nell');
      final room = await vault.createWhatIf(
        await vault.figure('nell'),
        'A late ferry.',
      );
      await vault.saveModel(everyFigureId, tuned(.7));
      final figure = await vault.figure(room);
      expect(figure.route.model, 'b');
      expect(figure.followsDefault, isTrue);
    });
  });

  group('reading Figures', () {
    test('the newest of two compiled texts is the one used', () async {
      final vault = await studio();
      await insert(vault, 'nell', 'Nell');
      Future<void> compiled(String id, int at, [int? edited]) =>
          vault.db.execute(
            "INSERT INTO assets VALUES(?,'nell','Soul compile','plain',?)",
            [
              id,
              utf8.encode(
                jsonEncode(
                  SoulCompile(
                    mode: 'plain',
                    text: 'From $id.',
                    model: 'Soul',
                    basis: 'x',
                    size: 'standard',
                    at: at,
                    edited: edited,
                  ).fields,
                ),
              ),
            ],
          );
      Future<void> reads(String text) async {
        expect((await vault.figure('nell')).compiled?.text, text);
        expect((await vault.compilation('nell', 'plain'))?.text, text);
      }

      await compiled('a', 1);
      await compiled('b', 2);
      await reads('From b.');
      // An edit counts from when the owner made it, not from the compile.
      await compiled('c', 1, 9);
      await reads('From c.');
    });

    test('an opening nobody answered is not a conversation', () async {
      final vault = await studio();
      await insert(vault, 'nell', 'Nell');
      await vault.db.writeTransaction(
        (tx) => Vault.insertOpening(tx, 'nell', 'Hello.'),
      );
      final opening = (await vault.figure('nell')).head;
      expect(opening, isNotNull);
      expect((await vault.figure('nell')).spoke, isNull);
      final asked = await vault.append(
        'nell',
        opening,
        opening,
        'user',
        'Good evening.',
      );
      final answered = await vault.append(
        'nell',
        asked,
        asked,
        'assistant',
        'Come in.',
      );
      final created = (await vault.db.get(
        'SELECT created FROM messages WHERE id=?',
        [answered],
      ))['created'];
      expect(
        (await vault.figure('nell')).spoke?.microsecondsSinceEpoch,
        created,
      );
      await vault.eraseHistory('nell');
      expect((await vault.figure('nell')).head, isNotNull);
      expect((await vault.figure('nell')).spoke, isNull);
    });

    test('names sort without regard to capitals', () async {
      final vault = await studio();
      for (final (id, name) in [('1', 'Wren'), ('2', 'nell'), ('3', 'Osric')]) {
        await insert(vault, id, name);
      }
      expect(
        [for (final figure in await vault.figures()) figure.name],
        ['nell', 'Osric', 'Wren'],
      );
    });
  });

  group('the Local vault page', () {
    Future<void> seedRestore(String profile) async {
      final vault = await Vault.open(profile: profile);
      await insert(vault, 'nell', 'Nell');
      await vault.markRestored();
      await vault.close();
    }

    Future<void> show(WidgetTester t, Widget page) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1280, 2000);
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(theme: keepTheme(KeepPalette.keep), home: page),
      );
    }

    bool shown(Finder finder) => finder.evaluate().isNotEmpty;
    dynamic page(WidgetTester t) => t.state(find.byType(VaultPage));

    Future<void> leave(WidgetTester t, Vault vault) async {
      await t.pumpWidget(const SizedBox());
      await t.settle(vault.close(), 'the vault to close');
    }

    Future<void> askToDelete(WidgetTester t, String profile) async {
      final delete = find.byTooltip('Delete $profile');
      await t.until(() => shown(delete), 'the restored vault');
      await t.tap(delete);
      await t.until(
        () => shown(find.text('Delete restored vault?')),
        'the question',
      );
      await t.pump(const Duration(milliseconds: 500));
    }

    testWidgets('names the main vault and says when each was restored', (
      t,
    ) async {
      final vault = (await t.runAsync(() async {
        await (await Vault.open()).close();
        await seedRestore(_restored);
        await seedRestore(_other);
        return Vault.open(profile: _restored, savedRestore: true);
      }))!;
      await show(t, VaultPage(vault, (_) async {}));
      await t.until(() => shown(find.text('Open $_other')), 'the list');
      expect(find.text('Open main vault'), findsOneWidget);
      expect(find.textContaining('studio'), findsNothing);
      expect(find.textContaining('Restored · '), findsOneWidget);
      await leave(t, vault);
    });

    testWidgets('asks for the password before it opens the picker', (t) async {
      final picker = _Picker();
      FileSelectorPlatform.instance = picker;
      final vault = (await t.runAsync(() async {
        await seedRestore(_restored);
        return Vault.open();
      }))!;
      await show(t, VaultPage(vault, (_) async {}));
      await t.until(() => shown(find.text('Open $_restored')), 'the list');
      await t.tap(find.text('Open backup in a separate vault'));
      await t.until(() => page(t).problem != null, 'the refusal');
      expect(page(t).problem, contains('Enter the backup password'));
      expect(picker.calls, 0);
      await leave(t, vault);
    });

    testWidgets('deletes a restored vault that cannot open', (t) async {
      late Directory folder;
      final vault = (await t.runAsync(() async {
        await seedRestore(_restored);
        folder = Directory('${await vaults()}/$_restored');
        await File('${folder.path}/vault.sqlite').writeAsBytes([]);
        return Vault.open();
      }))!;
      await show(t, VaultPage(vault, (_) async {}));
      await askToDelete(t, _restored);
      expect(find.textContaining('missing, empty or damaged'), findsOneWidget);
      await t.tap(find.text('Delete vault'));
      await t.until(
        () => !shown(find.text('Open $_restored')),
        'the vault to leave the list',
      );
      expect(page(t).problem, 'Restored vault deleted.');
      expect(folder.existsSync(), isFalse);
      expect(store().values.keys.where((k) => k.contains(_restored)), isEmpty);
      await leave(t, vault);
    });

    testWidgets('asks first and deletes only the restored vault it names', (
      t,
    ) async {
      late String root;
      final vault = (await t.runAsync(() async {
        await seedRestore(_restored);
        await seedRestore(_other);
        root = await vaults();
        return Vault.open();
      }))!;
      Iterable<String> keysOf(String profile) =>
          store().values.keys.where((k) => k.contains(profile));
      await show(t, VaultPage(vault, (_) async {}));
      await askToDelete(t, _restored);
      expect(find.textContaining('Figures · Nell'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.until(() => !(page(t).busy as bool), 'the vault to close');
      await t.pump(const Duration(milliseconds: 500));
      // Kept, and free to be opened again.
      await t.runAsync(() async {
        final kept = await Vault.open(profile: _restored, savedRestore: true);
        await kept.close();
      });
      await askToDelete(t, _restored);
      await t.tap(find.text('Delete vault'));
      await t.until(
        () => !shown(find.text('Open $_restored')),
        'the vault to leave the list',
      );
      expect(page(t).problem, 'Restored vault deleted.');
      expect(Directory('$root/$_restored').existsSync(), isFalse);
      expect(keysOf(_restored), isEmpty);
      expect(find.text('Open $_other'), findsOneWidget);
      expect(File('$root/$_other/vault.sqlite').existsSync(), isTrue);
      expect(keysOf(_other), isNotEmpty);
      await leave(t, vault);
    });

    testWidgets('says what deleting a paired vault leaves behind', (t) async {
      final vault = (await t.runAsync(() async {
        await seedRestore(_restored);
        final paired = await Vault.open(profile: _restored, savedRestore: true);
        await paired.db.execute('UPDATE sync_meta SET paired=1');
        await paired.close();
        return Vault.open();
      }))!;
      await show(t, VaultPage(vault, (_) async {}));
      await askToDelete(t, _restored);
      expect(find.textContaining('This vault is paired'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.until(
        () => !(page(t).busy as bool) && shown(find.text('Open $_restored')),
        'the vault to close and stay listed',
      );
      await leave(t, vault);
    });

    testWidgets('Try again starts Keep once, however often it is pressed', (
      t,
    ) async {
      await t.runAsync(() => seedRestore(_restored));
      var starts = 0;
      await show(
        t,
        VaultRecovery(StateError('No key.'), () => starts++, (_) {}),
      );
      await t.until(() => shown(find.text('Open $_restored')), 'the list');
      await t.tap(find.text('Try again'));
      await t.tap(find.text('Try again'));
      await t.pump();
      await t.tap(find.text('Try again'));
      expect(starts, 1);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    });
  });
}
