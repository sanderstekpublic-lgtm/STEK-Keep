import 'dart:async' show unawaited;
import 'dart:io';
import 'attachments.dart';
import 'host_health.dart' show forgetRemovedAccounts;
import 'request_stats.dart' show openRequestStats;
import 'sync.dart' show VaultSync;
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart'
    show kDebugMode, mapEquals, visibleForTesting;
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:unorm_dart/unorm_dart.dart' show nfc;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:sqlite_async/native.dart';
import 'package:sqlite_async/sqlite_async.dart';

part 'room_groups.dart';

final _random = Random.secure();
// Erasure and editable export share the same historical record filter.
const conversationRecordPrefixes = [
  'canonical.',
  'reply.',
  'card.',
  'inner.',
  'reflection.',
  'recall.',
  'memory.',
  'diary.',
  'maintenance.',
  'turn.',
  'turn-outcome',
  'recovery.turns',
  'wire.edits',
  'scene.bodies',
  'whatif.private.',
  'whatif.event.',
  'whatif.branch.',
  'whatif.scene.cursor',
];
final conversationRecordSql = conversationRecordPrefixes
    .map((prefix) => "name GLOB '$prefix*'")
    .join(' OR ');

// On-disk schema, encrypted-backup format, editable Figure format and signed
// ledger protocol are independently versioned. Raising this number needs a step
// in open(): every vault from schema 20 up is stamped with the new number
// there, so a missing step leaves the old tables under it and nothing reports
// it. open() refuses only a schema below 20 or above this one. A previous
// destructive schema upgrade has been repaired since; populated
// upgrade/restore evidence matters more than a fresh database opening
// successfully.
const vaultVersion = 30;

// Blank means the author has supplied no comparison. These are authored
// relationships, never estimates from pictures or dimensions.
const relationChoices = {
  'heightRelation': {
    '': 'Off',
    'taller': 'Taller than you',
    'same': 'About your height',
    'shorter': 'Shorter than you',
  },
  'attractionRelation': {
    '': 'Off',
    'hotter': 'Hotter than you',
    'same': 'About as attractive as you',
    'uglier': 'Uglier than you',
  },
};
const _roomStateSchema = '''
CREATE TABLE room_state(figure TEXT PRIMARY KEY REFERENCES figures ON DELETE CASCADE,
  opened INTEGER NOT NULL, directing INTEGER NOT NULL DEFAULT 0)''';
typedef FigurePhoto = ({String name, Uint8List bytes});

enum PortraitVariant {
  desktop('Desktop'),
  mobilePortrait('Mobile portrait'),
  mobileLandscape('Mobile landscape');

  const PortraitVariant(this.label);
  final String label;
}

const fullPortrait = Rect.fromLTRB(0, 0, 1, 1);

String randomId([int bytes = 16]) => List.generate(
  bytes,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

final class _EncryptedFile extends NativeSqliteOpenFactory {
  final String key;
  _EncryptedFile(String path, this.key) : super(path: path);
  @override
  void configureConnection(
    sqlite.Database database,
    SqliteOpenOptions options,
  ) {
    if (database.select('PRAGMA cipher_version').isEmpty) {
      throw StateError('The encrypted database driver is unavailable.');
    }
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(key)) {
      throw StateError('The vault key is unreadable.');
    }
    database.execute('PRAGMA key = "x\'$key\'"');
    database.execute('PRAGMA foreign_keys=ON');
    database.execute('PRAGMA secure_delete=ON');
    database.execute('PRAGMA trusted_schema=OFF');
    super.configureConnection(database, options);
  }
}

final secure = _DeviceCredentials();

/// A non-blocking lock refused because another Keep holds it:
/// ERROR_LOCK_VIOLATION on Windows, EAGAIN or EACCES from fcntl elsewhere.
/// Ubuntu can start a second window.
bool lockHeldElsewhere(FileSystemException e) {
  final code = e.osError?.errorCode;
  return Platform.isWindows ? code == 33 : code == 11 || code == 13;
}

class _DeviceCredentials {
  static const store = FlutterSecureStorage();

  // The Windows plugin rewrites one DPAPI file for all vaults. Its own lock
  // covers one process. Serialize readers too, since a legacy read can migrate a key.
  Future<T> _access<T>(Future<T> Function() operation) async {
    if (!Platform.isWindows) return operation();
    final dir = await getApplicationSupportDirectory();
    final lock = await File(
      '${dir.path}/credentials.lock',
    ).open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.blockingExclusive, 0, 1);
      return await operation();
    } finally {
      await lock.close();
    }
  }

  Future<String?> read({required String key}) =>
      _access(() => store.read(key: key));
  Future<void> write({required String key, required String value}) =>
      _access(() => store.write(key: key, value: value));
  Future<void> update(String key, String? Function(String?) change) =>
      _access(() async {
        final next = change(await store.read(key: key));
        if (next != null) await store.write(key: key, value: next);
      });
  Future<void> delete({required String key}) =>
      _access(() => store.delete(key: key));
  Future<Map<String, String>> under(String prefix) => _access(
    () async =>
        (await store.readAll())
          ..removeWhere((key, _) => !key.startsWith(prefix)),
  );
}

/// A vault that something else holds: another Keep window, or work this one has
/// not finished. The vault itself is sound, so nothing may offer to delete it.
class VaultInUse extends StateError {
  VaultInUse(super.message);
}

class Vault {
  // This vault family starts fresh. Never inherit the previous family's
  // active restore, encryption key or signed pairing on either platform.
  static const activeProfileKey = 'keep.vaults.active';
  static final _restoreProfile = RegExp(r'^restore-[a-f0-9]{12}$');
  final String profile;
  final SqliteDatabase db;
  final Directory _directory;
  final RandomAccessFile _lock;
  // When the database was last written before this opening, whose own upgrade
  // can write to it. Null for a vault that is new.
  final DateTime? _modified;
  // Profiles whose lock this isolate holds or is taking. On Android and Ubuntu
  // a file lock belongs to the process: probing it through a second handle
  // succeeds, and closing that handle releases the holder's lock. So a profile
  // is claimed here before its lock file is opened, and given up only after
  // that handle is closed. Without it, removeInterruptedRestores would delete a
  // restore this process is importing.
  static final _held = <String>{};
  Vault._(this.profile, this.db, this._directory, this._lock, this._modified);
  static Future<Vault> active() async {
    final profile = await secure.read(key: activeProfileKey) ?? 'studio';
    return open(profile: profile, savedRestore: profile != 'studio');
  }

  static Future<List<String>> profiles() async {
    final root = await getApplicationSupportDirectory();
    final names = <String>[];
    // The start screen lists vaults when none could open, even with no folder.
    final vaults = Directory('${root.path}/vaults');
    if (!await vaults.exists()) return names;
    await for (final child in vaults.list(followLinks: false)) {
      if (child is! Directory) continue;
      final name = child.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (name == 'studio' ||
          (_restoreProfile.hasMatch(name) &&
              await File('${child.path}/ready').exists())) {
        names.add(name);
      }
    }
    return names;
  }

  /// When a restored vault finished its import: the time of its ready marker.
  static Future<DateTime> restoredAt(String profile) async {
    final root = await getApplicationSupportDirectory();
    return File('${root.path}/vaults/$profile/ready').lastModified();
  }

  /// A restore becomes a vault only when its ready marker records a finished
  /// import. A process kill during the import, or before the marker, skips
  /// the in-process cleanup and leaves a folder the vault list never shows,
  /// with its database, its write-ahead log and its key. Remove each of these
  /// whose lock is free. A held lock is an import still running, in this or
  /// another Keep window.
  static Future<void> removeInterruptedRestores() async {
    final root = await getApplicationSupportDirectory();
    final vaults = Directory('${root.path}/vaults');
    if (!await vaults.exists()) return;
    await for (final child in vaults.list(followLinks: false)) {
      if (child is! Directory) continue;
      final name = child.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!_restoreProfile.hasMatch(name) ||
          await File('${child.path}/ready').exists()) {
        continue;
      }
      await _discard(child, name, saved: false);
    }
  }

  // Removes a restore without opening its database. False when its lock is
  // held, or when an unfinished one turns out to have finished.
  static Future<bool> _discard(
    Directory folder,
    String name, {
    required bool saved,
  }) async {
    if (!_held.add(name)) return false;
    try {
      final lock = await File(
        '${folder.path}/vault.lock',
      ).open(mode: FileMode.append);
      try {
        try {
          await lock.lock();
        } on FileSystemException catch (e) {
          // Any other failure says nothing about who holds the restore. In the
          // start's sweep it stops the start with its cause (main.dart
          // openVault).
          if (!lockHeldElsewhere(e)) rethrow;
          return false;
        }
        // Read again under the lock: the import may have finished.
        if (!saved && await File('${folder.path}/ready').exists()) return false;
        await _removeRestore(folder.path, name);
      } finally {
        await lock.close();
      }
      await folder.delete(recursive: true);
      return true;
    } finally {
      _held.remove(name);
    }
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  // The caller holds the restore's lock. The ready marker goes first: without
  // it the next start finishes a deletion that was interrupted here, where a
  // restore still marked ready would stay in the list and never open.
  static Future<void> _removeRestore(String path, String profile) async {
    for (final name in [
      'ready',
      'vault.sqlite',
      'vault.sqlite-shm',
      'vault.sqlite-wal',
    ]) {
      final file = File('$path/$name');
      if (await file.exists()) await file.delete();
    }
    await secure.delete(key: 'keep.vaults.$profile.sqlcipher');
    await VaultSync.removeLocalRestoreCredentials(profile);
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Deletes a restored vault that cannot open, so [deleteLocalRestore] has no
  /// vault to work on.
  static Future<void> deleteUnopenedRestore(String profile) async {
    if (!_restoreProfile.hasMatch(profile)) {
      throw StateError('Choose a restored vault to delete.');
    }
    if (await secure.read(key: activeProfileKey) == profile) {
      throw StateError('Switch to another vault before deleting this one.');
    }
    final root = await getApplicationSupportDirectory();
    final folder = Directory('${root.path}/vaults/$profile');
    if (!await folder.exists()) {
      throw StateError('This restored vault is no longer available.');
    }
    if (!await _discard(folder, profile, saved: true)) {
      throw VaultInUse(
        'This vault is still in use. Close other Keep windows and try again.',
      );
    }
  }

  static Future<Vault> open({
    String profile = 'studio',
    bool savedRestore = false,
  }) async {
    if (!RegExp(r'^[a-z0-9-]{1,60}$').hasMatch(profile)) {
      throw ArgumentError('Invalid vault profile');
    }
    final root = await getApplicationSupportDirectory();
    final dir = Directory('${root.path}/vaults/$profile');
    if (!savedRestore) await dir.create(recursive: true);
    // A saved restore is never created here. Without its folder the lock
    // file below cannot open, and the owner would see a path error.
    if (savedRestore && !await dir.exists()) {
      throw StateError('This restored vault is no longer available.');
    }
    // A vault left during a reply stays open until the reply ends (main.dart
    // switchVault), and its row in the vault list is there meanwhile.
    if (!_held.add(profile)) {
      throw VaultInUse(
        'Keep is still finishing work in this vault. Try again in a moment.',
      );
    }
    final RandomAccessFile lock;
    try {
      lock = await File('${dir.path}/vault.lock').open(mode: FileMode.append);
    } catch (_) {
      _held.remove(profile);
      rethrow;
    }
    try {
      try {
        await lock.lock();
      } on FileSystemException catch (e) {
        if (!lockHeldElsewhere(e)) rethrow;
        throw VaultInUse(
          'This vault is open in another Keep window. Close that window and try again.',
        );
      }
      final file = File('${dir.path}/vault.sqlite');
      if (!savedRestore &&
          _restoreProfile.hasMatch(profile) &&
          await file.exists()) {
        throw StateError('This restore destination already exists.');
      }
      // Distinguish interrupted first setup from a previously usable vault.
      // Even opening an empty file with SQLCipher can write a header.
      final ready = File('${dir.path}/ready');
      final initialized = await ready.exists();
      if (savedRestore && !initialized) {
        throw StateError('This restored vault is no longer available.');
      }
      if (initialized && (!await file.exists() || await file.length() == 0)) {
        throw StateError('This vault is missing, empty or damaged.');
      }
      final slot = 'keep.vaults.$profile.sqlcipher';
      var key = await secure.read(key: slot);
      if (key == null) {
        // A missing secure-store entry can coexist with an intact encrypted
        // file after a restore. Generating a replacement here would strand it.
        if (await file.exists()) {
          throw StateError('This vault needs its original key or a backup.');
        }
        key = randomId(32);
        await secure.write(key: slot, value: key);
      }
      final modified = initialized ? await _lastWritten(dir) : null;
      final db = SqliteDatabase.withFactory(_EncryptedFile(file.path, key));
      try {
        // The profile lock also owns schema creation.
        final version =
            (await db.get('PRAGMA user_version')).values.first as int;
        if (version == 0 && !initialized) {
          await db.writeTransaction((tx) async {
            await tx.executeMultiple(_schema);
            await tx.execute(
              'INSERT INTO sync_meta(id,device,seed) VALUES(1,?,?)',
              [randomId(), randomId(32)],
            );
          });
        } else if (version >= 20 && version < vaultVersion) {
          await db.writeTransaction((tx) async {
            if (version == 20) {
              await tx.execute('ALTER TABLE wandering ADD COLUMN body TEXT');
            }
            if (version < 22) {
              await tx.execute(
                'ALTER TABLE messages ADD COLUMN directed INTEGER NOT NULL DEFAULT 0',
              );
              await tx.execute(_roomStateSchema);
            }
            if (version < 23) {
              await tx.execute(
                "ALTER TABLE figures ADD COLUMN realTime TEXT NOT NULL DEFAULT '' CHECK(realTime IN ('','on'))",
              );
            }
            if (version < 24) {
              // Schema 24 gives each Figure its own After Dark fields, empty
              // for every existing Figure, and publishes their edits from a
              // paired vault. The vault-wide After Dark prompt they replace is
              // removed with its setting.
              for (final column in afterDarkColumns) {
                await tx.execute(
                  "ALTER TABLE figures ADD COLUMN $column TEXT NOT NULL DEFAULT ''",
                );
              }
              await tx.execute(
                "DELETE FROM preferences WHERE key='room.option.afterDarkPrompt'",
              );
              await tx.execute(_modelTable('souls'));
              await tx.execute('DROP TRIGGER remove_figure_preferences');
              await tx.execute(_removeFigurePreferences);
            }
            if (version < 25) {
              // Older reflections linked every memory to an entire batch.
              await tx.execute(
                'ALTER TABLE memories ADD COLUMN learnedAt INTEGER',
              );
              await tx.execute(
                'ALTER TABLE memories ADD COLUMN eventDate TEXT',
              );
            }
            if (version < 26) {
              await tx.execute(
                "ALTER TABLE figures ADD COLUMN narrationStyle TEXT NOT NULL DEFAULT ''",
              );
            }
            if (version < 27) {
              await tx.execute(
                "ALTER TABLE figures ADD COLUMN revisionDirection TEXT NOT NULL DEFAULT ''",
              );
            }
            if (version < 28) {
              for (final key in relationChoices.keys) {
                await tx.execute(
                  "ALTER TABLE figures ADD COLUMN $key TEXT NOT NULL DEFAULT ''",
                );
              }
            }
            // Schema 29 keeps what a paired vault last agreed for each Figure
            // and the profile, so offline edits to different fields on two
            // devices both survive (VaultSync._merge in sync.dart). RC 1.2
            // refuses a schema 29 vault; going back means restoring a backup.
            if (version < 29 &&
                await tx.getOptional(
                      "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='sync_rows'",
                    ) !=
                    null) {
              await VaultSync.keepFieldBases(tx);
            }
            // Schema 30 adds the owner's favorite messages, and the colours a
            // room takes from its portrait, which stay on this device.
            if (version < 30) await tx.executeMultiple(_favoriteAndLightSchema);
            // Install tracking only in an enrolled vault, after all tables
            // and columns exist. Preserve revisions and pending changes.
            if (await tx.getOptional(
                  "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='sync_rows'",
                ) !=
                null) {
              await VaultSync.trackContent(tx);
            }
            await tx.execute('PRAGMA user_version=$vaultVersion');
          });
        } else if (version > vaultVersion) {
          throw StateError(
            'A newer version of Keep saved this vault. Update Keep to open it, '
            'or restore a backup made before the upgrade.',
          );
        } else if (version != vaultVersion) {
          throw StateError('Unsupported vault version $version.');
        }
        await db.writeTransaction((tx) async {
          await keepPortraitLayout(tx);
          await tx.executeMultiple(_deletionTriggers);
          await _finishDeletions(tx);
          await reconcileRoomNames(tx);
        });
        await openRequestStats(db);
        try {
          await forgetRemovedAccounts(db);
        } catch (_) {
          // The provider list could not be read. The next start tries again;
          // it must not keep the owner out of the vault.
        }
        // Restores become ready only after import. Studio has no import step.
        if (profile == 'studio' && !initialized) await ready.create();
        final vault = Vault._(profile, db, dir, lock, modified);
        // Keep can have been killed between a deletion and this step.
        unawaited(vault.purgeDeleted());
        return vault;
      } catch (_) {
        await db.close();
        rethrow;
      }
    } catch (_) {
      await lock.close();
      _held.remove(profile);
      rethrow;
    }
  }

  // What a deletion left unfinished, in a vault from an earlier version or
  // after a kill.
  static Future<void> _finishDeletions(SqliteWriteContext tx) async {
    final tracked =
        await tx.getOptional(
          "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='sync_rows'",
        ) !=
        null;
    if (tracked &&
        await tx.getOptional('SELECT 1 FROM sync_meta WHERE epoch IS NULL') !=
            null) {
      // Not paired: no device waits for these deletions.
      await VaultSync.trackContent(tx);
      await tx.execute('DELETE FROM sync_rows WHERE gone=1');
    }
    // Every Figure has an era, so having one does not show that its history
    // was erased. Devices that each add a missing one agree on its value. An
    // erase that has not been sent yet stays ahead of that.
    final missing = await tx.getAll(
      'SELECT id FROM figures WHERE id NOT IN (SELECT id FROM eras)',
    );
    if (missing.isNotEmpty) {
      if (tracked) {
        await tx.execute(
          "UPDATE sync_rows SET v=v+1 WHERE kind='eras' AND dirty=1",
        );
      }
      await tx.executeBatch('INSERT INTO eras VALUES(?,?)', [
        for (final row in missing) [row['id'], firstEra(row['id'])],
      ]);
    }
    // Before K1.0 a kept thought carried its message's ID in its own. A paired
    // vault renames it on the device that saved it, or two would.
    for (final row in await tx.getAll(
      '''SELECT id FROM memories m WHERE id GLOB 'wandering-*'
         AND NOT EXISTS(SELECT 1 FROM json_each(m.sources) s JOIN messages ON messages.id=s.value)
         AND EXISTS(SELECT 1 FROM sync_meta WHERE epoch IS NULL OR m.id GLOB '*-'||device)''',
    )) {
      await _renameMemory(tx, row['id']);
    }
    await forgetDeleted(tx);
  }

  /// The era of a Figure whose history was never erased, where the version
  /// that made the Figure recorded none.
  static String firstEra(String figure) => sha256
      .convert(utf8.encode('keep/era/$figure'))
      .toString()
      .substring(0, 32);

  // A new row and a deleted one: sync has no change of ID.
  static Future<void> _renameMemory(SqliteWriteContext tx, String id) async {
    final row = {
      ...await tx.get('SELECT * FROM memories WHERE id=?', [id]),
    };
    row['id'] = randomId();
    await tx.execute('DELETE FROM memories WHERE id=?', [id]);
    await tx.execute(
      'INSERT INTO memories(${row.keys.join(',')}) VALUES(${List.filled(row.length, '?').join(',')})',
      [...row.values],
    );
  }

  Future<void>? _purging;
  bool _purgeAgain = false, _closed = false;

  /// Removes deleted text from the vault's files. A deletion overwrites its
  /// pages (secure_delete), but until a checkpoint only in the write-ahead
  /// log, whose older pages still hold the text, encrypted. Call it after
  /// every committed deletion. A reader in the way is waited for.
  Future<void> purgeDeleted() {
    _purgeAgain = true;
    return _purging ??= () async {
      try {
        while (_purgeAgain && !_closed) {
          _purgeAgain = false;
          final result = await db.execute('PRAGMA wal_checkpoint(TRUNCATE)');
          if (result.first['busy'] != 0) {
            _purgeAgain = true;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        }
      } catch (_) {
        // Closing the vault removes the log. A failed disk write is repeated
        // at the next deletion and at the next start.
      } finally {
        _purging = null;
      }
    }();
  }

  Future<void> close() async {
    _closed = true;
    _branches.clear();
    try {
      await db.close();
    } finally {
      await _lock.close();
      _held.remove(profile);
    }
  }

  Future<void> markRestored() => File('${_directory.path}/ready').create();

  // A newly opened candidate owns its lock until the active-profile pointer
  // commits. If the credential store is unavailable, release that candidate
  // so a retry can reopen it. The current room is still running at this point.
  Future<void> activate() async {
    try {
      await secure.write(key: activeProfileKey, value: profile);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<({DateTime restored, DateTime modified})> restoreDates() async {
    return (
      restored: await restoredAt(profile),
      modified: _modified ?? await _lastWritten(_directory),
    );
  }

  static Future<DateTime> _lastWritten(Directory folder) async {
    final main = await File('${folder.path}/vault.sqlite').lastModified();
    final wal = await File('${folder.path}/vault.sqlite-wal').stat();
    return wal.size > 0 && wal.modified.isAfter(main) ? wal.modified : main;
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  Future<void> deleteLocalRestore() async {
    if (!_restoreProfile.hasMatch(profile)) {
      throw StateError('Choose a restored vault to delete.');
    }
    final path = _directory.path;
    try {
      await db.close();
      if (await secure.read(key: activeProfileKey) == profile) {
        throw StateError('Switch to another vault before deleting this one.');
      }
      // Keep the lock through deletion. A stale vault-list entry checks the
      // ready marker under this same lock before it can open a saved restore.
      await _removeRestore(path, profile);
    } finally {
      await _lock.close();
      _held.remove(profile);
    }
    await File('$path/vault.lock').delete();
    await _directory.delete();
  }

  // Keep the existing sync and backup column. Only explicit sex values
  // enter prompts. Older free-form pronouns stay untouched until a choice.
  static const _profileSex =
      "CASE WHEN p.pronouns IN ('male','female') THEN p.pronouns ELSE '' END AS userSex";

  Future<Map<String, dynamic>?> sharedProfile({SqliteReadContext? snapshot}) =>
      (snapshot ?? db).getOptional(
        "SELECT name,$_profileSex,about FROM profile p WHERE id='every'",
      );

  Future<DateTime?> declaredBirthday() async => DateTime.tryParse(
    (await db.getOptional(
          "SELECT value FROM preferences WHERE key='profile.birthdate'",
        ))?['value'] ??
        '',
  );

  Future<ModelSettings> everyFigure() async => ModelSettings.from(
    await db.getOptional('SELECT * FROM routes WHERE id=?', [everyFigureId]),
  );

  Future<void> saveModel(
    String id,
    ModelSettings selected, {
    ModelRole role = ModelRole.actor,
  }) => db.writeTransaction((tx) => _writeModel(tx, id, role, selected));

  Future<void> _writeModel(
    SqliteWriteContext tx,
    String id,
    ModelRole role,
    ModelSettings selected,
  ) async {
    await _rememberModel(tx, id, role);
    // The selected offering's controls are in its row from here on. A
    // remembered copy would go stale.
    await tx.execute('DELETE FROM preferences WHERE key=?', [
      modelPreference(role.scope(id), selected.endpoint, selected.model),
    ]);
    await selected.save(tx, id, role: role);
  }

  // Keeps the controls of the offering about to be replaced, so that choosing
  // it again brings them back.
  Future<void> _rememberModel(
    SqliteWriteContext tx,
    String id,
    ModelRole role,
  ) async {
    final row = await tx.getOptional(
      "SELECT * FROM ${role.table} WHERE id=? AND model!=''",
      [id],
    );
    if (row == null) return;
    await tx.execute('INSERT OR REPLACE INTO preferences VALUES(?,?)', [
      modelPreference(role.scope(id), row['endpoint'], row['model']),
      jsonEncode(ModelSettings.from(row).fields),
    ]);
  }

  // The Director and the Soul model resolve the same way: the Figure's own
  // selection, else Every Figure's, else none.
  Future<ModelSettings> modelFor(
    ModelRole role,
    String id, {
    SqliteReadContext? snapshot,
  }) async => ModelSettings.from(
    await (snapshot ?? db).getOptional(
      'SELECT * FROM ${role.table} WHERE id IN (?,?) AND model IS NOT NULL ORDER BY id=? DESC LIMIT 1',
      [id, everyFigureId, id],
    ),
  );

  Future<ModelSettings> directorFor(String id, {SqliteReadContext? snapshot}) =>
      modelFor(ModelRole.director, id, snapshot: snapshot);

  Future<bool> followsDefault(ModelRole role, String id) async =>
      await db.getOptional(
        'SELECT id FROM ${role.table} WHERE id=? AND model IS NOT NULL',
        [id],
      ) ==
      null;

  Future<void> useDefault(String id, {ModelRole role = ModelRole.actor}) =>
      db.writeTransaction((tx) => _resetModel(tx, id, role));

  Future<void> _resetModel(
    SqliteWriteContext tx,
    String id,
    ModelRole role,
  ) async {
    await _rememberModel(tx, id, role);
    await tx.execute(
      'UPDATE ${role.table} SET ${modelColumns.map((c) => '$c=NULL').join(',')} WHERE id=?',
      [id],
    );
  }

  // One compiled Figure is kept for After Dark and one for the Figure
  // without it. The Soul model wrote it from the authored fields, which stay
  // as the owner wrote them. It is a Figure asset, so it reaches paired
  // devices and backups with the Figure and leaves with it. Two devices that
  // each wrote one before they met both hold two rows: the newest wording
  // counts, and equal times fall back to the ID so both show the same text.
  static const _newestCompile =
      r"ORDER BY coalesce(json_extract(CAST(body AS TEXT),'$.edited'),json_extract(CAST(body AS TEXT),'$.at')) DESC,id LIMIT 1";
  Future<SoulCompile?> compilation(
    String id,
    String mode, {
    SqliteReadContext? snapshot,
  }) async {
    final row = await (snapshot ?? db).getOptional(
      "SELECT CAST(body AS TEXT) AS text FROM assets WHERE figure=? AND kind='$soulCompileKind' AND name=? $_newestCompile",
      [id, mode],
    );
    return SoulCompile.from(mode, row?['text']);
  }

  Future<void> _writeCompilation(
    SqliteWriteContext tx,
    String figure,
    String mode,
    SoulCompile? compile,
  ) async {
    await tx.execute(
      "DELETE FROM assets WHERE figure=? AND kind='$soulCompileKind' AND name=?",
      [figure, mode],
    );
    if (compile == null) return;
    await tx.execute('INSERT INTO assets VALUES(?,?,?,?,?)', [
      randomId(),
      figure,
      soulCompileKind,
      compile.mode,
      utf8.encode(jsonEncode(compile.fields)),
    ]);
  }

  /// The chats in Director mode, and the owner's pinned Figures. Each is a list
  /// of Figure IDs in one setting, so it reaches every device.
  static const directingKey = 'room.option.directing',
      pinnedKey = 'room.option.pinnedFigures';
  // Before the first change under RC 2.1.3 each device has its own marks.
  static const _directing =
      """coalesce((SELECT f.id IN (SELECT value FROM json_each(preferences.value))
      FROM preferences WHERE key='$directingKey'),rs.directing,0)""";

  // An explicit choice owns the whole route, including a deliberately unset sampler.
  static final _resolvedFigures =
      '''SELECT f.*,
    $_directing AS directing, coalesce(rs.opened,0) AS opened,
    (SELECT created FROM messages WHERE id=f.head AND (parent IS NOT NULL OR role='user')) AS spoke,
    (SELECT generation FROM eras WHERE id=f.id) AS historyGeneration,
    COALESCE(p.about,'') AS about, COALESCE(p.name,'') AS userName, $_profileSex, r.id AS route_owner,
    (SELECT CAST(body AS TEXT) FROM assets WHERE figure=f.id AND kind='$soulCompileKind'
      AND name=CASE WHEN f.afterDark='on' THEN 'afterDark' ELSE 'plain' END $_newestCompile) AS compiled,
    ${modelColumns.map((c) => 'r.$c').join(',')}
    FROM figures f LEFT JOIN room_state rs ON rs.figure=f.id LEFT JOIN profile p ON p.id='every' LEFT JOIN routes r ON r.id=COALESCE(
      (SELECT id FROM routes WHERE id=f.id AND model IS NOT NULL),'$everyFigureId')''';
  Future<List<Figure>> figures({SqliteReadContext? snapshot}) async =>
      (await (snapshot ?? db).getAll(
        '$_resolvedFigures ORDER BY f.name COLLATE NOCASE,f.id',
      )).map(Figure.fromRow).toList();
  Future<Figure> figure(String id, {SqliteReadContext? snapshot}) async =>
      Figure.fromRow(
        await (snapshot ?? db).get('$_resolvedFigures WHERE f.id=?', [id]),
      );

  // A restored or pre-selection-history vault can have conversations before
  // this device has recorded its first visit. A local visit always wins.
  Future<String?> lastRoom(SqliteReadContext tx) async =>
      (await tx.get('''SELECT coalesce(
        (SELECT figure FROM room_state ORDER BY opened DESC LIMIT 1),
        (SELECT figure FROM messages ORDER BY created DESC,id DESC LIMIT 1)
      ) AS figure'''))['figure']
          as String?;

  Future<void> rememberRoom(String id) => db.execute(
    '''INSERT INTO room_state(figure,opened) SELECT id,(SELECT coalesce(max(opened),0)+1 FROM room_state)
       FROM figures WHERE id=? AND id IS NOT (SELECT figure FROM room_state ORDER BY opened DESC LIMIT 1)
       ON CONFLICT(figure) DO UPDATE SET opened=excluded.opened''',
    [id],
  );

  /// A setting this device had chosen before RC 2.1.3 sent settings to every
  /// device, where another device had chosen differently. It waits under this
  /// prefix, on this device only, until the owner says which one stays.
  static const waiting = 'sync.mine.';

  /// How the portrait stands on this device: its size, placement and fit. A
  /// phone and a computer each keep their own, so these never sync. The
  /// system's name keeps a backup from one of them from setting the other.
  static final portraitLayout = {
    'portraitShare': 'room.portrait.${Platform.operatingSystem}',
    'portraitPlacement': 'room.portraitPlacement.${Platform.operatingSystem}',
    'fitPortrait': 'room.fitPortrait.${Platform.operatingSystem}',
  };

  /// Every choice in Settings that stays on this device. A phone in the hand
  /// and a monitor across a desk need different text. The text size was never
  /// shared, so it takes no part in [keepPortraitLayout].
  static final deviceChoices = {
    ...portraitLayout,
    'textSize': 'room.textSize.${Platform.operatingSystem}',
  };

  /// RC 2.1.3 and 2.1.4 shared these three under room.option. What was chosen
  /// here becomes this device's own. A size that came from another device
  /// gives way to the one this device had before. The shared rows then go
  /// without a deletion to send: a device still on RC 2.1.4 keeps using them.
  static Future<void> keepPortraitLayout(SqliteWriteContext tx) async {
    final paired =
        await tx.getOptional(
          "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='sync_rows'",
        ) !=
        null;
    for (final MapEntry(key: name, value: own) in portraitLayout.entries) {
      final shared = 'room.option.$name';
      final rows = {
        for (final row in await tx.getAll(
          'SELECT key,value FROM preferences WHERE key IN (?,?)',
          [shared, '$waiting$shared'],
        ))
          row['key']: row['value'],
      };
      if (rows.isEmpty) continue;
      final elsewhere =
          paired &&
          await tx.getOptional(
                "SELECT 1 FROM sync_rows WHERE kind='preferences' AND id=? AND writer!=(SELECT device FROM sync_meta)",
                [shared],
              ) !=
              null;
      final chosen =
          rows['$waiting$shared'] ??
          (name == 'portraitShare' && elsewhere ? null : rows[shared]);
      if (chosen != null) {
        await tx.execute('INSERT OR REPLACE INTO preferences VALUES(?,?)', [
          own,
          chosen,
        ]);
      }
      await tx.execute('DELETE FROM preferences WHERE key IN (?,?)', [
        shared,
        '$waiting$shared',
      ]);
      if (paired) {
        await tx.execute(
          "DELETE FROM sync_rows WHERE kind='preferences' AND id=?",
          [shared],
        );
      }
    }
  }

  /// Saves the owner's choice of a setting. That also answers the question
  /// which device's choice should stay.
  Future<void> chooseSetting(String key, String value) => _chosen(key, (
    tx,
  ) async {
    await tx.execute(
      'INSERT INTO preferences VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value WHERE value!=excluded.value',
      [key, value],
    );
  });

  Future<void> _chosen(
    String key,
    Future<void> Function(SqliteWriteContext tx) save,
  ) => db.writeTransaction((tx) async {
    await save(tx);
    await answered(tx, key);
  });

  static Future<void> answered(SqliteWriteContext tx, String key) =>
      tx.execute('DELETE FROM preferences WHERE key=?', ['$waiting$key']);

  Future<void> toggleDirecting(String id) => _chosen(
    directingKey,
    (tx) => tx.execute(
      '''INSERT INTO preferences SELECT '$directingKey',json_group_array(id)
       FROM (SELECT f.id FROM figures f LEFT JOIN room_state rs ON rs.figure=f.id
         WHERE $_directing != (f.id=?) ORDER BY f.id) WHERE true
       ON CONFLICT(key) DO UPDATE SET value=excluded.value''',
      [id],
    ),
  );

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// A deleted Figure or voice sample leaves nothing naming it in the settings.
  /// Runs with every deletion of a Figure, at the end of a pull and at start.
  static Future<void> forgetDeleted(SqliteWriteContext tx) async {
    await tx.execute(
      '''UPDATE preferences SET value=(SELECT json_group_array(j.value)
       FROM json_each(preferences.value) j WHERE j.value IN (SELECT id FROM figures))
       WHERE key IN ('$directingKey','$pinnedKey','$waiting$directingKey','$waiting$pinnedKey')
       AND CASE WHEN json_valid(value) THEN
       EXISTS(SELECT 1 FROM json_each(preferences.value) j
         WHERE j.value NOT IN (SELECT id FROM figures)) END''',
    );
    await tx.execute(
      '''DELETE FROM preferences WHERE key GLOB '${waiting}voice.*'
       AND (substr(key,${waiting.length + 'voice.'.length + 1}) NOT IN (SELECT id FROM figures)
         OR value='' AND substr(key,${waiting.length + 'voice.'.length + 1})
           NOT IN (SELECT figure FROM assets WHERE kind='voice sample'))''',
    );
    await tx.execute(
      '''DELETE FROM preferences WHERE key GLOB 'voice.*'
       AND substr(key,${'voice.'.length + 1}) NOT IN (SELECT id FROM figures)''',
    );
    // Without the Figure the two devices may agree after all.
    await tx.execute(
      '''DELETE FROM preferences WHERE key IN ('$waiting$directingKey','$waiting$pinnedKey')
       AND value=coalesce((SELECT value FROM preferences p
         WHERE p.key=substr(preferences.key,${waiting.length + 1})),'[]')''',
    );
  }

  // A message's parent never changes. Selecting an earlier branch changes only the cursor.
  // Deduplicate ancestry keys only. This terminates even on a damaged cycle
  // without sorting or materializing the transcript text.
  static const _branch = '''WITH RECURSIVE path(id,parent) AS (
      SELECT id,parent FROM messages WHERE figure=?1 AND id=?2
      UNION SELECT m.id,m.parent FROM messages m JOIN path p ON m.id=p.parent WHERE m.figure=?1
    )''';

  /// Reports each branch read once its rows are decoded on the calling
  /// isolate: the message rows fetched, and whether the walk reached the root
  /// without meeting a known message, which is a full reconstruction.
  /// Tests can count reads per send, room return and warm-up step, and
  /// inject a delay here. Release builds omit the
  /// call. If decoding moves, report the rows when they reach the caller
  /// so the benchmark still counts those reads.
  @visibleForTesting
  static void Function(int rows, {required bool full})? debugBranchRead;

  // The latest branch of each Figure that a reader still holds, so a send, a
  // wandering thought or a reflection (conversation.dart send and
  // prepareWanderingThought, reflection.dart) in a long room reads only the
  // turns after it instead of decoding the whole branch again. The references
  // are weak on purpose: the studio's room cache (studio.dart _rooms) decides
  // how long a branch stays in memory and drops it on erase, deletion, memory
  // pressure and budget. Nothing here keeps a dropped conversation alive.
  final _branches = <String, WeakReference<List<Message>>>{};

  // A branch brought by the caller replaces the one held here: only the
  // studio brings one, from its room cache, and it refreshes the open room
  // after every turn. A read without one only fills an empty place. A send's
  // or a reflection's branch is dropped when that work ends, and putting it
  // in place of the room's would lose both to the next garbage collection.
  List<Message> _heldBranch(
    String id,
    List<Message> branch, {
    required bool brought,
  }) {
    _branches.removeWhere((_, held) => held.target == null);
    if (brought || !_branches.containsKey(id)) {
      _branches[id] = WeakReference(branch);
    }
    return branch;
  }

  // A message and its parent never change once written, so a branch read
  // earlier is still true up to wherever the new head joins it. Pass that
  // branch as [known] to read only what follows the join; without one, the
  // branch this Figure's room still holds is used. Joints are message ids,
  // which an erase never reuses, so a branch from before an erase never joins
  // the new history and a stale one costs a full read, never stale content.
  // The result equals a full read.
  Future<List<Message>> history(
    String id,
    String? head, {
    SqliteReadContext? snapshot,
    List<Message> known = const [],
  }) async {
    if (head == null) return [];
    final brought = known.isNotEmpty;
    final base = brought ? known : _branches[id]?.target ?? const <Message>[];
    // A reply, a regeneration and a withdrawal all join near the end. A
    // Revise or a History selection can fork far above it, so every 64th
    // earlier turn stops the walk too: that read covers the new turns and at
    // most 64 known ones, not the whole branch back to the root. Each of
    // those turns is decoded again and equals the known one.
    final from = max(0, base.length - 64);
    final joints = {
      for (var i = 0; i < from; i += 64) base[i].id: i,
      for (var i = from; i < base.length; i++) base[i].id: i,
    };
    final rows = await (snapshot ?? db).getAll(
      '''WITH RECURSIVE path(id,parent) AS (
        SELECT id,parent FROM messages WHERE figure=?1 AND id=?2
        UNION SELECT m.id,m.parent FROM messages m JOIN path p ON m.id=p.parent
        WHERE m.figure=?1 AND p.id NOT IN (SELECT value FROM json_each(?3))
      ) SELECT m.*, (SELECT json_group_array(name) FROM attachments WHERE message=m.id) AS filenames
      FROM path JOIN messages m ON m.id=path.id''',
      [id, head, jsonEncode(joints.keys.toList())],
    );
    if (rows.isEmpty) return [];
    final messages = {for (final row in rows) row['id']: Message.fromRow(row)};
    final branch = <Message>[];
    for (String? cursor = head; cursor != null;) {
      if (joints[cursor] case final joint?) {
        if (kDebugMode) debugBranchRead?.call(rows.length, full: false);
        return _heldBranch(id, [
          ...base.take(joint + 1),
          ...branch.reversed,
        ], brought: brought);
      }
      final message = messages.remove(cursor);
      if (message == null) {
        throw const FormatException(
          'The conversation has broken message ancestry.',
        );
      }
      branch.add(message);
      cursor = message.parent;
    }
    if (kDebugMode) debugBranchRead?.call(rows.length, full: true);
    return _heldBranch(id, branch.reversed.toList(), brought: brought);
  }

  // Represent the act of sharing a picture on every eligible branch, even
  // after its pixels are no longer in the current multimodal request. Derive
  // it from committed attachment MIME, never a filename or invented user prose.
  Future<Map<String, String>> attachmentContextFor(
    Figure figure,
    List<Message> messages,
  ) async {
    final attached = {
      for (final m in messages)
        if (m.files.isNotEmpty) m.id: m,
    };
    final documents = <String, String>{};
    if (attached.isEmpty) return documents;
    final partner = figure.partner.toLowerCase() == 'you'
        ? 'Your partner'
        : figure.partner;
    for (final r in await db.getAll(
      "SELECT message, name, mime, CASE WHEN mime LIKE 'text/%' THEN body END AS body "
      "FROM attachments WHERE message IN (SELECT value FROM json_each(?)) ORDER BY rowid",
      [jsonEncode(attached.keys.toList())],
    )) {
      final String message = r['message'];
      final mime = r['mime'] as String;

      final context = mime.startsWith('image/')
          ? (attached[message]!.directed
                ? '[Scene reference picture supplied by the director.]'
                : '[$partner shows you a picture.]')
          : mime.startsWith('text/')
          ? 'Attached ${r['name']}\n${utf8.decode(r['body'])}'
          : null;
      if (context != null) {
        documents[message] = [?documents[message], context].join('\n\n');
      }
    }
    return documents;
  }

  // Parent describes ancestry; expectedHead describes concurrent cursor ownership.
  // They are deliberately different during edits and alternative branches.
  // The compare-and-advance and all message bytes commit together; a failed CAS
  // must not leave a phantom turn, and moving the cursor must not mutate earlier
  // messages used in recollection fingerprints, diary coverage or sync.
  Future<String> append(
    String figure,
    String? parent,
    String? expectedHead,
    String role,
    String body, {
    List<TurnFile> files = const [],
    bool directed = false,
    String? generation,
  }) => db.writeTransaction((tx) async {
    final id = randomId();
    // An empty cursor can be empty again after an erase. The era the caller
    // read (Figure.historyGeneration) is compared here, since the room can
    // change after that read.
    if ((await tx.execute(
      'UPDATE figures SET head=? WHERE id=? AND head IS ? '
      'AND (?4 IS NULL OR (SELECT generation FROM eras WHERE id=figures.id)=?4) '
      'RETURNING id',
      [id, figure, expectedHead, generation],
    )).isEmpty) {
      throw StateError(
        'The active conversation changed. Select the intended branch and retry.',
      );
    }
    await tx.execute(
      'INSERT INTO messages(id,figure,parent,role,body,created,directed) VALUES(?,?,?,?,?,?,?)',
      [
        id,
        figure,
        parent,
        role,
        body,
        DateTime.now().microsecondsSinceEpoch,
        directed ? 1 : 0,
      ],
    );
    for (final file in files) {
      await tx.execute('INSERT INTO attachments VALUES(?,?,?,?,?,?)', [
        randomId(),
        figure,
        id,
        file.name,
        file.mime,
        file.bytes,
      ]);
    }
    return id;
  });

  Future<List<Memory>> memories(
    String id, {
    Iterable<String>? ids,
  }) async => (await db.getAll(
    'SELECT * FROM memories WHERE figure=? ${ids == null ? '' : 'AND id IN (SELECT value FROM json_each(?))'}',
    [id, if (ids != null) jsonEncode(ids.toList())],
  )).map(Memory.fromRow).toList();

  // A reply belongs to the user turn sent to the provider. A cursor move
  // during inference may change what is on screen, but cannot orphan it.
  Future<bool> saveReply(
    String figure,
    String parent,
    String? expectedHead,
    String body, {
    required String id,
  }) => db.writeTransaction((tx) async {
    if ((await tx.execute(
      """INSERT INTO messages(id,figure,parent,role,body,created)
        SELECT ?,figure,id,'assistant',?,? FROM messages WHERE id=? AND figure=? AND role='user' RETURNING id""",
      [id, body, DateTime.now().microsecondsSinceEpoch, parent, figure],
    )).isEmpty) {
      throw StateError('The originating user message was deleted.');
    }
    return (await tx.execute(
      'UPDATE figures SET head=? WHERE id=? AND head IS ? RETURNING id',
      [id, figure, expectedHead],
    )).isNotEmpty;
  });

  static const saveDraftSql =
      'INSERT INTO drafts SELECT id,? FROM figures WHERE id=? ON CONFLICT(figure) DO UPDATE SET body=excluded.body';

  static String withdrawnDraft(String message, String draft) =>
      [message, draft].where((s) => s.isNotEmpty).join(' ');

  Future<({String text, List<TurnFile> files})?> unsay(
    String figure,
    String id, {
    required String draft,
  }) => db
      .writeTransaction((tx) async {
        final row = await tx.getOptional(
          """SELECT body,parent FROM messages WHERE id=? AND figure=? AND role='user'
      AND id=(SELECT head FROM figures WHERE id=?) AND NOT EXISTS(SELECT 1 FROM messages WHERE parent=?)""",
          [id, figure, figure, id],
        );
        if (row == null) return null;
        await tx.execute('UPDATE figures SET head=? WHERE id=?', [
          row['parent'],
          figure,
        ]);
        final files = await messageFiles(tx, id);
        await tx.execute('DELETE FROM messages WHERE id=?', [id]);
        // Losing the process after commit must still leave the wording in the composer.
        final text = row['body'] as String;
        await tx.execute(saveDraftSql, [withdrawnDraft(text, draft), figure]);
        return (text: text, files: files);
      })
      .whenComplete(purgeSoon);

  void purgeSoon() => unawaited(purgeDeleted());

  /// Drops the branches of deleted or erased rooms from memory.
  void forgetBranches(Set<String> figures) =>
      _branches.removeWhere((id, _) => figures.contains(id));

  // OpenRouter uses this opaque value for routing and cache affinity. This
  // table stays outside backup and sync. A new Figure, What If, or erased
  // conversation must never disclose an earlier conversation's identity.
  // The no-op upsert keeps an existing token and lets RETURNING report it.
  Future<String> routerSession(String figure) async => (await db.execute(
    'INSERT INTO router_sessions(figure,token) VALUES(?,?) '
    'ON CONFLICT(figure) DO UPDATE SET token=token RETURNING token',
    [figure, randomId(16)],
  )).single['token'];

  // Erase is neither Figure deletion nor merely clearing the active cursor.
  // It removes all branches and other conversation-derived content, not the
  // owner's authored identity/album or pinned memories. The era identifies
  // obsolete history across devices; the sync projection and local deletion
  // triggers must agree about it. A retained pin becomes standalone, so dropping
  // its old source links matters for Actor eligibility after the transcript dies.
  // Explicit memory deletion is still terminal even for a pinned memory.
  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  Future<void> eraseHistory(String figure) async {
    await db.writeTransaction((tx) => _eraseHistory(tx, figure));
    forgetBranches({figure});
    unawaited(purgeDeleted());
  }

  Future<void> _eraseHistory(SqliteWriteContext tx, String figure) async {
    // Both opening writers create an assistant root. Follow the selected
    // branch so an edited opening survives and discarded versions stay gone.
    final opening = await tx.getOptional(
      """$_branch SELECT m.body,m.created FROM path JOIN messages m ON m.id=path.id
      WHERE m.parent IS NULL AND m.role='assistant'""",
      [
        figure,
        (await tx.get('SELECT head FROM figures WHERE id=?', [figure]))['head'],
      ],
    );
    await tx.execute(
      'INSERT INTO eras VALUES(?,?) ON CONFLICT(id) DO UPDATE SET generation=excluded.generation',
      [figure, randomId()],
    );
    for (final statement in [
      'UPDATE figures SET head=NULL WHERE id=?',
      'DELETE FROM messages WHERE figure=?',
      'DELETE FROM diaries WHERE figure=?',
      'DELETE FROM memories WHERE figure=? AND pinned=0',
      // Retained memories are standalone after an erase. Publish the detached
      // row with the transcript's deletion so peers also lose its source links.
      "UPDATE memories SET sources='[]',learnedAt=NULL WHERE figure=? AND sources!='[]'",
      """DELETE FROM assets WHERE figure=? AND
        (kind IN ('fictional thought','excluded transcript','source transcript','attachment','memory for review')
          OR kind='legacy record' AND ($conversationRecordSql))""",
      'DELETE FROM drafts WHERE figure=?',
      ..._measurements,
    ]) {
      await tx.execute(statement, [figure]);
    }
    for (final row in await tx.getAll(
      "SELECT id FROM memories WHERE figure=? AND id GLOB 'wandering-*'",
      [figure],
    )) {
      await _renameMemory(tx, row['id']);
    }
    // A fresh ID keeps offline descendants from reattaching after the reset.
    // The time stays the opening's own, not the time of the erase.
    if (opening != null) {
      await insertOpening(
        tx,
        figure,
        opening['body'] as String,
        created: opening['created'] as int,
      );
    }
    // The revision counters must not tell how often this was done, or how
    // many turns the history had.
    if (await tx.getOptional(
          "SELECT 1 FROM sqlite_schema WHERE type='table' AND name='sync_rows'",
        ) !=
        null) {
      await tx.execute(
        "UPDATE sync_rows SET v=v+1+abs(random()%1000) WHERE kind IN ('eras','heads') AND id=?",
        [figure],
      );
    }
  }

  // Diagnostics of the requests made for a Figure (openRequestStats).
  static const _measurements = [
    'DELETE FROM request_stats WHERE figure=?',
    'DELETE FROM host_samples WHERE figure=?',
  ];

  // Offline Director output may never have reached the device that
  // erased the chat. Its sources are JSON lists, outside SQLite's cascades.
  // Leave new writing, manual entries and unrelated branches alone.
  static Future<void> settleErasedWriting(
    SqliteWriteContext tx,
    String id,
  ) async {
    const stale = """figure=? AND sources!='[]' AND EXISTS (
      SELECT 1 FROM json_each(sources) src
      WHERE NOT EXISTS (SELECT 1 FROM messages WHERE id=src.value AND figure=?))""";
    await tx.execute('DELETE FROM diaries WHERE $stale', [id, id]);
    await tx.execute('DELETE FROM memories WHERE pinned=0 AND $stale', [
      id,
      id,
    ]);
    await tx.execute(
      "UPDATE memories SET sources='[]',learnedAt=NULL WHERE pinned=1 AND $stale",
      [id, id],
    );
    for (final statement in [
      'DELETE FROM drafts WHERE figure=?',
      ..._measurements,
    ]) {
      await tx.execute(statement, [id]);
    }
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Deletes a Figure or a What If with everything that belongs to it. The What
  /// Ifs of a Figure go with it (_deletionTriggers), also one that arrived while
  /// the owner read the prompt. Returns the rooms deleted.
  Future<Set<String>> deleteFigure(String id) async {
    final deleted = await db.writeTransaction((tx) async {
      final rooms = {
        for (final row in await tx.getAll(
          'SELECT id FROM figures WHERE id=?1 OR parentFigure=?1',
          [id],
        ))
          row['id'] as String,
      };
      await tx.execute('DELETE FROM figures WHERE id=?', [id]);
      await forgetDeleted(tx);
      return rooms;
    });
    forgetBranches(deleted);
    unawaited(purgeDeleted());
    return deleted;
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  // The day an entry was written goes with it. The exchange stays covered, or
  // the next automatic run would write the deleted passage again.
  Future<void> deleteDiaryEntry(String figure, String id) async {
    await db.writeTransaction((tx) async {
      await tx.execute(
        '''UPDATE coverage SET day='' WHERE figure=?1 AND output='diary' AND exchange IN (
             SELECT s.value FROM diaries d,json_each(d.sources) s WHERE d.id=?2 AND d.figure=?1)''',
        [figure, id],
      );
      await tx.execute('DELETE FROM diaries WHERE id=? AND figure=?', [
        id,
        figure,
      ]);
    });
    unawaited(purgeDeleted());
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  // A photo or voice sample is copied into each What If of its Figure, so the
  // copies go with it. Deleting inside a What If leaves the other rooms' files.
  Future<void> deleteAsset(String figure, String id) async {
    await db.writeTransaction((tx) async {
      for (final copy in await tx.getAll(
        '''SELECT a.id,a.figure FROM assets a JOIN figures f ON f.id=a.figure
           JOIN assets o ON o.id=?1 AND o.figure=?2 AND o.kind=a.kind
           WHERE a.id=o.id OR f.parentFigure=?2 AND length(a.body)=length(o.body) AND a.body=o.body''',
        [id, figure],
      )) {
        // Pick a replacement only for a portrait. Doing this before the delete
        // keeps the album order.
        await tx.execute(
          "UPDATE figures SET portrait=(SELECT id FROM assets WHERE figure=?1 AND kind='photo' AND id<>?2 ORDER BY rowid LIMIT 1) WHERE id=?1 AND portrait=?2",
          [copy['figure'], copy['id']],
        );
        await tx.execute('DELETE FROM assets WHERE id=?', [copy['id']]);
      }
      await forgetDeleted(tx);
    });
    unawaited(purgeDeleted());
  }

  // A scenario is an independently authored Figure, not a transcript fork
  // that continues inheriting the main room's live identity or model selection.
  // Snapshot the effective routes (including shared defaults), portrait and
  // voice together; a later settings edit must not rewrite the earlier scenario.
  // Privacy/spending switches are not blindly cloned via the text field map.
  Future<String> createWhatIf(
    Figure selected,
    String premise, {
    String title = '',
  }) => db.writeTransaction((tx) async {
    if (premise.trim().isEmpty) {
      throw const FormatException('Enter a scene premise.');
    }
    final id = randomId();
    // Copy the committed identity and route together. The room widget may
    // predate a sync pull or an owner edit made while naming the branch.
    final parent = await figure(selected.id, snapshot: tx);
    await Figure.insertFields(tx, {
      ...parent.fields,
      'id': id,
      'parentFigure': parent.parentFigure ?? parent.id,
      'scenarioTitle': await _roomName(
        tx,
        parent.parentFigure ?? parent.id,
        title,
        figureName: parent.name,
      ),
      'scene': premise,
    });
    // An empty selection would count as the room's own and keep it from ever
    // following Every Figure.
    if (parent.route.model.isNotEmpty) await parent.route.save(tx, id);
    await tx.execute(
      'INSERT INTO preferences SELECT ?,value FROM preferences WHERE key=?',
      ['voice.$id', 'voice.${parent.id}'],
    );
    final director = await directorFor(parent.id, snapshot: tx);
    if (director.model.isNotEmpty) {
      await director.save(tx, id, role: ModelRole.director);
    }
    for (final asset in await tx.getAll(
      "SELECT id,kind,name FROM assets WHERE figure=? AND (id=? OR kind='voice sample')",
      [parent.id, parent.portrait],
    )) {
      final copy = randomId();
      await tx.execute(
        'INSERT INTO assets SELECT ?,?,kind,name,body FROM assets WHERE id=?',
        [copy, id, asset['id']],
      );
      if (asset['id'] == parent.portrait) {
        await tx.execute('UPDATE figures SET portrait=? WHERE id=?', [
          copy,
          id,
        ]);
        await tx.execute(
          '''INSERT INTO portraitCrops
            SELECT ?||'.'||variant,?,?,variant,x0,y0,x1,y1 FROM portraitCrops WHERE photo=?''',
          [copy, id, copy, parent.portrait],
        );
      }
    }
    return id;
  });

  Stream<Set<String>> favorites(String figure) => db
      .watch(
        'SELECT message FROM favorites WHERE figure=?',
        parameters: [figure],
      )
      .map((rows) => {for (final row in rows) row['message'] as String});

  // Two devices can mark the same message before they meet, so removing the
  // mark removes every record of it.
  Future<void> setFavorite(String figure, String message, bool favorite) =>
      favorite
      ? db.execute(
          'INSERT INTO favorites SELECT ?,figure,id FROM messages m '
          'WHERE figure=? AND id=? AND NOT EXISTS(SELECT 1 FROM favorites WHERE message=m.id)',
          [randomId(), figure, message],
        )
      : db.execute('DELETE FROM favorites WHERE figure=? AND message=?', [
          figure,
          message,
        ]);

  Future<List<Message>> favoriteMessages(String figure) async => [
    for (final row in await db.getAll(
      '''SELECT m.*, (SELECT json_group_array(name) FROM attachments WHERE message=m.id) AS filenames
         FROM messages m WHERE figure=? AND id IN (SELECT message FROM favorites WHERE figure=?)
         ORDER BY created DESC''',
      [figure, figure],
    ))
      Message.fromRow(row),
  ];

  /// The newest end of the chat that runs through [message], so opening an
  /// older message brings what followed it along.
  Future<String> branchEnd(String figure, String message) async {
    final row = await db.get(
      """WITH RECURSIVE below(id,created) AS (
        SELECT id,created FROM messages WHERE figure=?1 AND id=?2
        UNION SELECT m.id,m.created FROM messages m JOIN below b ON m.parent=b.id AND m.figure=?1)
      SELECT id FROM below b WHERE NOT EXISTS(SELECT 1 FROM messages WHERE parent=b.id AND figure=?1)
      ORDER BY created DESC LIMIT 1""",
      [figure, message],
    );
    return row['id'] as String;
  }

  Future<void> renameWhatIf(Figure opened, String title) =>
      db.writeTransaction((tx) => _renameWhatIf(tx, opened, title));

  Future<void> _renameWhatIf(
    SqliteWriteContext tx,
    Figure opened,
    String title,
  ) async {
    final row = await tx.getOptional(
      'SELECT name,parentFigure,scenarioTitle FROM figures WHERE id=?',
      [opened.id],
    );
    if (opened.roomLabel == null ||
        row == null ||
        row['parentFigure'] != opened.parentFigure ||
        row['scenarioTitle'] != opened.roomLabel) {
      throw StateError('This What If changed. Reopen it before renaming.');
    }
    final name = await _roomName(
      tx,
      opened.parentFigure ?? opened.id,
      title,
      figureName: row['name'] as String,
      except: opened.id,
    );
    if (name != opened.roomLabel) {
      await tx.execute('UPDATE figures SET scenarioTitle=? WHERE id=?', [
        name,
        opened.id,
      ]);
    }
  }

  Future<void> saveFigure(
    String id,
    Map<String, String> fields, {
    Figure? opened,
    String? roomName,
    FigurePhoto? portrait,
    Map<PortraitVariant, Rect> crops = const {},
    Map<ModelRole, ModelSettings?> models = const {},
    Map<String, ({SoulCompile? before, SoulCompile? after})> compilations =
        const {},
    String? opening,
  }) => db.writeTransaction((tx) async {
    if (opened == null) {
      await Figure.insertFields(tx, {'id': id, ...fields});
      if (opening != null) await insertOpening(tx, id, opening);
    } else {
      final before = await tx.getOptional('SELECT * FROM figures WHERE id=?', [
        id,
      ]);
      if (before == null) {
        throw StateError('This Figure was deleted. Close the Figure editor.');
      }
      if (roomName != null) await _renameWhatIf(tx, opened, roomName);
      // Merge disjoint edits. Comparing the raw opening row also protects
      // whitespace that the editor normalizes only when the field changes.
      final changed = <String, String>{};
      for (final MapEntry(:key, :value) in fields.entries) {
        if (value == opened._row[key] || value == before[key]) continue;
        if (before[key] != opened._row[key]) {
          final label = figureFieldLabels[key]?.$1 ?? 'This setting';
          throw StateError('$label changed. Reopen the Figure editor.');
        }
        changed[key] = value;
      }
      if (portrait != null && before['portrait'] != opened.portrait) {
        throw StateError('The portrait changed. Reopen the Figure editor.');
      }
      if (changed.isNotEmpty) {
        await tx.execute(
          'UPDATE figures SET ${changed.keys.map((k) => "$k=?").join(",")} WHERE id=?',
          [...changed.values, id],
        );
      }
      // A room title is read against its own Figure name and its original's,
      // so a new name can turn a title into one older versions gave rooms.
      if (changed['name'] case final name?) {
        for (final row in await tx.getAll(
          'SELECT scenarioTitle FROM figures WHERE (id=? OR parentFigure=?) AND scenarioTitle IS NOT NULL',
          [id, id],
        )) {
          final title = row['scenarioTitle'] as String;
          if (_nameKey(title) == _olderRoomKey(name)) {
            throw FormatException(
              '“$title” is how older versions of Keep named rooms, so with this Figure name Keep would replace that room name. Rename the What If first.',
            );
          }
        }
      }
    }
    for (final entry in models.entries) {
      final choice = entry.value;
      if (choice == null) {
        await _resetModel(tx, id, entry.key);
      } else {
        await _writeModel(tx, id, entry.key, choice);
      }
    }
    for (final MapEntry(key: mode, value: (:before, :after))
        in compilations.entries) {
      final current = await compilation(id, mode, snapshot: tx);
      if (mapEquals(current?.fields, after?.fields)) continue;
      if (!mapEquals(current?.fields, before?.fields)) {
        throw StateError('Compiled Figure changed. Reopen the Figure editor.');
      }
      await _writeCompilation(tx, id, mode, after);
    }
    // Commit the original photo and active reference with the editor save so
    // Barghest sees a complete Figure and a canceled draft leaves no asset.
    if (portrait != null) {
      final photo = await insertPhoto(tx, id, portrait, select: true);
      await _storePortraitCrops(tx, photo, id, crops);
    }
  });

  static Future<void> insertOpening(
    SqliteWriteContext tx,
    String figure,
    String body, {
    int? created,
  }) async {
    final id = randomId();
    await tx.execute(
      "INSERT INTO messages(id,figure,parent,role,body,created,directed) VALUES(?,?,NULL,'assistant',?,?,0)",
      [id, figure, body, created ?? DateTime.now().microsecondsSinceEpoch],
    );
    await tx.execute('UPDATE figures SET head=? WHERE id=?', [id, figure]);
  }

  static Future<String> insertPhoto(
    SqliteWriteContext tx,
    String figure,
    FigurePhoto photo, {
    bool select = false,
  }) async {
    final id = randomId();
    await tx.execute('INSERT INTO assets VALUES(?,?,?,?,?)', [
      id,
      figure,
      'photo',
      photo.name,
      photo.bytes,
    ]);
    await tx.execute(
      'UPDATE figures SET portrait=${select ? '?' : 'COALESCE(portrait,?)'} WHERE id=?',
      [id, figure],
    );
    return id;
  }

  static const _portraitCrops =
      'SELECT variant,x0,y0,x1,y1 FROM portraitCrops WHERE photo=?';

  static Map<PortraitVariant, Rect> _readPortraitCrops(
    Iterable<Map<String, Object?>> rows,
  ) => {
    for (final row in rows)
      PortraitVariant.values.byName(row['variant'] as String): Rect.fromLTRB(
        (row['x0'] as num).toDouble(),
        (row['y0'] as num).toDouble(),
        (row['x1'] as num).toDouble(),
        (row['y1'] as num).toDouble(),
      ),
  };

  Future<Map<PortraitVariant, Rect>> portraitCrops(String photo) async =>
      _readPortraitCrops(await db.getAll(_portraitCrops, [photo]));

  Stream<Map<PortraitVariant, Rect>> watchPortraitCrops(String photo) =>
      db.watch(_portraitCrops, parameters: [photo]).map(_readPortraitCrops);

  Future<void> savePortraitCrops(
    String photo,
    Map<PortraitVariant, Rect> crops, {
    required Map<PortraitVariant, Rect> original,
  }) => db.writeTransaction((tx) async {
    final asset = await tx.getOptional(
      "SELECT figure FROM assets WHERE id=? AND kind='photo'",
      [photo],
    );
    if (asset == null) throw StateError('This photo was deleted.');
    final current = _readPortraitCrops(
      await tx.getAll(_portraitCrops, [photo]),
    );
    for (final MapEntry(:key, :value) in crops.entries) {
      final saved = current[key] ?? fullPortrait;
      if (saved != value && saved != (original[key] ?? fullPortrait)) {
        throw StateError('The ${key.label} crop changed. Reopen the photo.');
      }
    }
    await _storePortraitCrops(tx, photo, asset['figure'], crops);
  });

  static Future<void> _storePortraitCrops(
    SqliteWriteContext tx,
    String photo,
    String figure,
    Map<PortraitVariant, Rect> crops,
  ) async {
    // Reset is a full-image rectangle, an ordinary edit. A deletion would
    // outrank a crop made on another device before the two had synced.
    for (final entry in crops.entries) {
      final rect = entry.value, variant = entry.key.name;
      await tx.execute(
        '''INSERT INTO portraitCrops VALUES(?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET x0=excluded.x0,y0=excluded.y0,x1=excluded.x1,y1=excluded.y1
        WHERE x0!=excluded.x0 OR y0!=excluded.y0 OR x1!=excluded.x1 OR y1!=excluded.y1''',
        [
          '$photo.$variant',
          figure,
          photo,
          variant,
          rect.left,
          rect.top,
          rect.right,
          rect.bottom,
        ],
      );
    }
  }

  static const _sameMemory = '''id=? AND figure=? AND
    (kind,body,trigger,horizon,chapter,retired,eventDate) IS (?,?,?,?,?,?,?)''';

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  // By identity: a change that arrived behind the prompt does not save it.
  Future<void> deleteMemory(String figure, String id) async {
    await db.execute('DELETE FROM memories WHERE id=? AND figure=?', [
      id,
      figure,
    ]);
    unawaited(purgeDeleted());
  }

  Future<void> setMemoryPin(String figure, String id, bool pinned) =>
      db.execute(
        'UPDATE memories SET pinned=? WHERE id=? AND figure=? AND pinned!=?',
        [pinned ? 1 : 0, id, figure, pinned ? 1 : 0],
      );

  Future<bool> saveMemory(
    String figure, {
    Memory? original,
    required String kind,
    required String body,
    required String trigger,
    required String horizon,
    required String? eventDate,
    required String chapter,
    required bool retired,
  }) async {
    // This is the owner authoring path, independent of the selected kind.
    // An open editor must never put back a pin or source list changed by sync.
    return (await db.execute(
      original != null
          ? '''UPDATE memories SET kind=?,body=?,trigger=?,horizon=?,chapter=?,retired=?,eventDate=?
               WHERE $_sameMemory RETURNING id'''
          : 'INSERT INTO memories(kind,body,trigger,horizon,chapter,retired,eventDate,id,figure,pinned) VALUES(?,?,?,?,?,?,?,?,?,1) RETURNING id',
      [
        kind,
        body,
        trigger,
        horizon,
        chapter,
        retired ? 'yes' : '',
        eventDate,
        original?.id ?? randomId(),
        figure,
        ...?original?._editable,
      ],
    )).isNotEmpty;
  }
}

final _providerRef = RegExp(r'^provider:[a-z][a-z0-9-]{0,47}$');
// Portability is a positive identifier test shared by backup, sync and card
// export. The real connection and its credentials are configured locally;
// a model label alone is not a destination. Do not widen this to arbitrary
// endpoint strings to fix an import: private connection behavior intentionally
// differs among encrypted backup, peer merge and editable card (see audit).
bool isProviderRef(Object? value) =>
    value is String && _providerRef.hasMatch(value);

const privateConnection = {'endpoint': '', 'pin': ''};
const privateModel = {...privateConnection, 'model': 'Custom model'};

String modelPreference(String figure, String url, String model) =>
    'model.$figure.${jsonEncode([url, model])}';

// User records shared by encrypted backup and signed sync. The explicit
// column lists are the authorized wire projections. Backups additionally
// preserve local drafts and thought schedules. Signed branch cursors and
// erasure generations are ledger projections rather than portable tables.

// Treat each added column as a data-format and disclosure decision, not simply
// a schema update. Inspect backup.dart, sync.dart, figure_file.dart and the
// protection audit: they share record definitions but intentionally differ in
// which local preferences, model selections and branch state travel. Never
// replace explicit projections with SELECT * from all tables. New fields must
// have a defined restore/default behavior and compatible receiving-side logic.
final portableRecords = <String, List<String>>{
  'figures': [
    'id',
    'name',
    'soul',
    'sex',
    'partner',
    'relationship',
    'style',
    'portrait',
    ...figureTextColumns,
    ...figureOptionColumns,
    'replyRules',
    'parentFigure',
    'scenarioTitle',
  ],
  'routes': ['id', ...modelColumns],
  'weather': ['id', 'name', 'latitude', 'longitude', 'unit', 'enabled'],
  'directors': ['id', ...modelColumns],
  'souls': ['id', ...modelColumns],
  'coverage': ['id', 'figure', 'exchange', 'output', 'day'],
  'messages': ['id', 'figure', 'parent', 'role', 'body', 'created', 'directed'],
  'memories': [
    'id',
    'figure',
    'kind',
    'body',
    'pinned',
    ...memoryDefaults.keys,
    'learnedAt',
    'eventDate',
  ],
  'diaries': ['id', 'figure', 'body', 'created', 'sources'],
  'assets': ['id', 'figure', 'kind', 'name', 'body'],
  'portraitCrops': ['id', 'figure', 'photo', 'variant', 'x0', 'y0', 'x1', 'y1'],
  'profile': ['id', 'about', 'name', 'pronouns'],
  'preferences': ['key', 'value'],
  'recollections': ['id', 'figure', 'first', 'last', 'body', 'basis'],
  'omissions': ['id', 'figure'],
  'writing': ['id', 'writer', 'diary', 'learn'],
  'attachments': ['id', 'figure', 'message', 'name', 'mime', 'body'],
  'favorites': ['id', 'figure', 'message'],
};

const everyFigureId = 'every';
// Authored Figure text beyond name and Soul. The schema and sync share it.
const figureTextColumns = [
  'knowledge',
  'scene',
  'lore',
  'thoughtVoice',
  'instincts',
  'appearance',
  'interaction',
  'narrationStyle',
  'revisionDirection',
  'heightRelation',
  'attractionRelation',
  'narration',
  'voiceExample',
  ...afterDarkColumns,
];
// What the owner likes with this one Figure under After Dark, in their own
// words. Each Figure has its own.
const afterDarkColumns = [
  'darkBody',
  'darkActs',
  'darkRoles',
  'darkKinks',
  'darkTalk',
];
// Keep legacy columns readable and editable without offering empty legacy
// fields on new Figures. The card and sync keys remain unchanged.
const legacyFigureFields = {
  'relationship',
  'interaction',
  'style',
  'voiceExample',
  ...afterDarkColumns,
};
// Label and minimum editor lines for each authored Figure field. The editable
// card names its fields with the same labels.
const figureFieldLabels = {
  'name': ('Figure name', 1),
  'soul': ('Story', 4),
  'appearance': ('Appearance', 2),
  'heightRelation': ('Relative height', 1),
  'attractionRelation': ('Relative attractiveness', 1),
  'instincts': ('Personality', 4),
  'relationship': ('Your relationship', 2),
  'partner': ('What this Figure calls you', 1),
  'interaction': ('How you interact', 2),
  'style': ('Speaking voice & style', 3),
  'voiceExample': ('Dialogue examples', 2),
  'thoughtVoice': ('Wandering thought voice', 2),
  'scene': ('Scene', 3),
  'narrationStyle': ('Narration style', 4),
  'revisionDirection': ('Revision direction', 3),
  'narration': ('Response directive', 2),
  'knowledge': ('Key knowledge', 3),
  'lore': ('World lore', 2),
  'darkBody': ('What you love about this Figure’s body', 2),
  'darkActs': ('What you want the two of you to do', 2),
  'darkRoles': ('Who runs it', 2),
  'darkKinks': ('Kinks and dynamic', 2),
  'darkTalk': ('Looks and dirty talk', 2),
};
const figureOptionColumns = ['afterDark', 'shareBirthday', 'realTime'];
const memoryDefaults = {
  'trigger': '',
  'horizon': 'Weekly',
  'chapter': '',
  'sources': '[]',
  'retired': '',
};
const modelColumns = [
  'model',
  'endpoint',
  'pin',
  'effort',
  'budget',
  'capacity',
  'temperature',
];

// Rebuilding figures via rename/create/drop redirects the child foreign keys
// to the renamed table. Dropping that table then cascades through a populated
// vault, and the sync triggers mark those child deletions for publication. A
// local DDL mistake can reach the paired devices.
// Do not assume an ordinary table rebuild preserves FK relationships:
// inspect the dependent schema, replication effects and populated data before
// introducing a migration, and preserve original vaults until it is verified.
// A new vault receives the whole current schema in one transaction. Sync adds
// its own tracking tables and triggers atomically at first enrollment.
String _messageChild(String key) =>
    'FOREIGN KEY(figure,$key) REFERENCES messages(figure,id) ON DELETE CASCADE';

// SQLite expresses ownership so all writers agree, including sync and restore.
// Cross-record foreign keys include the Figure; a reference to a message/photo
// in another Figure is not a valid local relationship. Defer cursor/portrait
// and replicated reference resolution where the rows arrive as one transaction.
// Do not replace constraints with UI-only checks: an offline peer or archive
// can supply rows without ever exercising that editor. Sync's reference
// settlement applies these relationships after all incoming records are known.
final _schema =
    '''
CREATE TABLE figures(id TEXT PRIMARY KEY, name TEXT NOT NULL, soul TEXT NOT NULL,
  partner TEXT NOT NULL, relationship TEXT NOT NULL, style TEXT NOT NULL, head TEXT, portrait TEXT,
  ${figureTextColumns.map((c) => "$c TEXT NOT NULL DEFAULT ''").join(',')},
  ${figureOptionColumns.map((c) => "$c TEXT NOT NULL DEFAULT '' CHECK($c IN ('','on'))").join(',')},
  replyRules TEXT NOT NULL DEFAULT '', sex TEXT NOT NULL DEFAULT '' CHECK(sex IN ('','male','female')),
  parentFigure TEXT REFERENCES figures(id) ON DELETE SET NULL, scenarioTitle TEXT,
  FOREIGN KEY(id,head) REFERENCES messages(figure,id) DEFERRABLE INITIALLY DEFERRED,
  FOREIGN KEY(id,portrait) REFERENCES assets(figure,id) DEFERRABLE INITIALLY DEFERRED);
CREATE TABLE messages(id TEXT PRIMARY KEY, figure TEXT NOT NULL REFERENCES figures ON DELETE CASCADE,
  parent TEXT CHECK(parent!=id), role TEXT NOT NULL CHECK(role IN ('user','assistant')),
  body TEXT NOT NULL, created INTEGER NOT NULL, directed INTEGER NOT NULL DEFAULT 0, UNIQUE(figure,id),
  FOREIGN KEY(figure,parent) REFERENCES messages(figure,id));
CREATE INDEX message_order ON messages(figure,created);
CREATE INDEX message_children ON messages(parent);
CREATE TABLE memories(id TEXT PRIMARY KEY, figure TEXT NOT NULL REFERENCES figures ON DELETE CASCADE,
  kind TEXT NOT NULL, body TEXT NOT NULL, pinned INTEGER NOT NULL,
  ${memoryDefaults.entries.map((e) => "${e.key} TEXT NOT NULL DEFAULT '${e.value}'").join(',')},
  learnedAt INTEGER, eventDate TEXT);
CREATE INDEX memory_figure ON memories(figure);
CREATE TABLE diaries(id TEXT PRIMARY KEY, figure TEXT NOT NULL REFERENCES figures ON DELETE CASCADE,
  body TEXT NOT NULL, created INTEGER NOT NULL, sources TEXT NOT NULL DEFAULT '[]');
CREATE INDEX diary_order ON diaries(figure,created,id);
CREATE TABLE recollections(figure TEXT NOT NULL, first TEXT NOT NULL, last TEXT NOT NULL,
  body TEXT NOT NULL, id TEXT GENERATED ALWAYS AS (first||'~'||last) VIRTUAL,
  basis TEXT NOT NULL DEFAULT '', PRIMARY KEY(figure,first,last), ${_messageChild('first')}, ${_messageChild('last')});
CREATE UNIQUE INDEX recall_id ON recollections(id);
CREATE TABLE preferences(key TEXT PRIMARY KEY, value TEXT NOT NULL);
-- The current witness and the owner's decision to pair belong to this file.
-- Pairing activation and local disconnect never depend on another store.
CREATE TABLE sync_meta(id INTEGER PRIMARY KEY CHECK(id=1),device TEXT NOT NULL,seed TEXT NOT NULL,
  pulling INTEGER NOT NULL DEFAULT 0, paired INTEGER NOT NULL DEFAULT 0, epoch TEXT, rev INTEGER, digest TEXT);
CREATE TABLE assets(id TEXT PRIMARY KEY, figure TEXT NOT NULL REFERENCES figures ON DELETE CASCADE,
  kind TEXT NOT NULL, name TEXT NOT NULL, body BLOB NOT NULL, UNIQUE(figure,id));
CREATE INDEX figure_assets ON assets(figure,kind);
${ModelRole.values.map((r) => '${_modelTable(r.table)};').join('\n')}
CREATE TABLE profile(id TEXT PRIMARY KEY CHECK(id='every'), about TEXT NOT NULL,
  name TEXT NOT NULL DEFAULT '', pronouns TEXT NOT NULL DEFAULT '');
CREATE TABLE drafts(figure TEXT PRIMARY KEY REFERENCES figures ON DELETE CASCADE, body TEXT NOT NULL);
$_roomStateSchema;
CREATE TABLE omissions(id TEXT PRIMARY KEY, figure TEXT NOT NULL, ${_messageChild('id')});
CREATE TABLE attachments(id TEXT PRIMARY KEY, figure TEXT NOT NULL,
  message TEXT NOT NULL, name TEXT NOT NULL, mime TEXT NOT NULL, body BLOB NOT NULL, ${_messageChild('message')});
CREATE INDEX attachment_message ON attachments(message);
CREATE TABLE writing(id TEXT PRIMARY KEY REFERENCES figures ON DELETE CASCADE,
  writer TEXT NOT NULL, diary INTEGER NOT NULL, learn INTEGER NOT NULL);
CREATE TABLE wandering(figure TEXT PRIMARY KEY, head TEXT NOT NULL, slot INTEGER NOT NULL, body TEXT, ${_messageChild('head')});
CREATE TABLE coverage(id TEXT PRIMARY KEY, figure TEXT NOT NULL,
  exchange TEXT NOT NULL, output TEXT NOT NULL, day TEXT NOT NULL, UNIQUE(exchange,output), ${_messageChild('exchange')});
CREATE TABLE weather(id TEXT PRIMARY KEY REFERENCES figures ON DELETE CASCADE, name TEXT NOT NULL,
  latitude REAL NOT NULL, longitude REAL NOT NULL, unit TEXT NOT NULL, enabled INTEGER NOT NULL);
CREATE TABLE portraitCrops(id TEXT PRIMARY KEY NOT NULL,
  figure TEXT NOT NULL, photo TEXT NOT NULL,
  variant TEXT NOT NULL CHECK(variant IN ('desktop','mobilePortrait','mobileLandscape')),
  x0 REAL NOT NULL, y0 REAL NOT NULL, x1 REAL NOT NULL, y1 REAL NOT NULL, CHECK(id=photo||'.'||variant),
  CHECK(x0>=0 AND x1-x0>=0.049 AND x1<=1 AND y0>=0 AND y1-y0>=0.049 AND y1<=1),
  FOREIGN KEY(figure,photo) REFERENCES assets(figure,id) ON DELETE CASCADE);
CREATE INDEX portrait_crops_photo ON portraitCrops(photo);
-- The router session stays on this installation, outside backup and sync. A
-- synced erase marker still invalidates it on every peer.
CREATE TABLE router_sessions(figure TEXT PRIMARY KEY REFERENCES figures(id) ON DELETE CASCADE,
  token TEXT NOT NULL);
$_favoriteAndLightSchema
CREATE TABLE eras(id TEXT PRIMARY KEY REFERENCES figures(id) ON DELETE CASCADE, generation TEXT NOT NULL);
CREATE TRIGGER reset_router_INSERT AFTER INSERT ON eras
  BEGIN DELETE FROM router_sessions WHERE figure=NEW.id; END;
CREATE TRIGGER reset_router_UPDATE AFTER UPDATE ON eras WHEN OLD.generation!=NEW.generation
  BEGIN DELETE FROM router_sessions WHERE figure=NEW.id; END;
-- Every route scope shares one sentinel. SQLite cascades per-Figure routes.
$_removeFigurePreferences;
PRAGMA user_version=$vaultVersion;
''';

// Parts of a deletion that hold for every writer: an editor, a pull or a
// restore. They are created at each opening, so an older vault has them too.
const _deletionTriggers = '''
CREATE TRIGGER IF NOT EXISTS delete_what_ifs BEFORE DELETE ON figures
  BEGIN DELETE FROM figures WHERE parentFigure=OLD.id; END;
CREATE TRIGGER IF NOT EXISTS delete_saved_thought AFTER DELETE ON memories
  BEGIN UPDATE wandering SET body=NULL WHERE figure=OLD.figure AND body=OLD.body; END;
CREATE TRIGGER IF NOT EXISTS begin_era AFTER INSERT ON figures
  WHEN (SELECT pulling FROM sync_meta)=0
  BEGIN INSERT OR IGNORE INTO eras VALUES(NEW.id,lower(hex(randomblob(16)))); END;
''';

// A favorite has its own random ID, never the message's. A deletion outranks
// content for the same record in sync, so a message marked again after its
// mark was removed has to arrive as a new record.
final _favoriteAndLightSchema =
    '''
CREATE TABLE IF NOT EXISTS favorites(id TEXT PRIMARY KEY, figure TEXT NOT NULL,
  message TEXT NOT NULL, ${_messageChild('message')});
CREATE INDEX IF NOT EXISTS favorite_message ON favorites(message);
-- Unused. RC 2.1.0 kept colors read from portraits here, on one device.
-- Dropping the tables would need a schema change.
CREATE TABLE IF NOT EXISTS portrait_light(photo TEXT NOT NULL REFERENCES assets(id) ON DELETE CASCADE,
  crop TEXT NOT NULL, seeds TEXT NOT NULL, PRIMARY KEY(photo,crop));
CREATE TABLE IF NOT EXISTS room_light(figure TEXT PRIMARY KEY REFERENCES figures ON DELETE CASCADE,
  choice TEXT NOT NULL);
''';

String _modelTable(String table) =>
    '''CREATE TABLE $table(id TEXT PRIMARY KEY, model TEXT, endpoint TEXT, pin TEXT,
  effort TEXT, budget INTEGER, capacity INTEGER, temperature REAL,
  figure TEXT GENERATED ALWAYS AS (NULLIF(id,'$everyFigureId')) VIRTUAL REFERENCES figures(id) ON DELETE CASCADE)''';

const _removeFigurePreferences =
    '''CREATE TRIGGER remove_figure_preferences AFTER DELETE ON figures
  BEGIN DELETE FROM preferences WHERE key='voice.'||OLD.id OR instr(key,'model.'||OLD.id||'.')=1
  OR instr(key,'model.director.'||OLD.id||'.')=1 OR instr(key,'model.soul.'||OLD.id||'.')=1; END''';

// The three model roles have the same controls and separate selections. The
// Actor writes replies, the Director writes the diary and memories, and the
// Soul model compiles a Figure for the Actor when the owner asks it to.
enum ModelRole {
  actor('routes', 'Actor', 'route'),
  director('directors', 'Director', 'director'),
  soul('souls', 'Soul', 'soulModel');

  final String table, label, card;
  const ModelRole(this.table, this.label, this.card);
  // The owner of a remembered offering's controls (modelPreference).
  String scope(String id) => this == actor ? id : '$name.$id';
}

const soulCompileKind = 'Soul compile';

// What the Soul model wrote for one Figure, with what it was written from.
// basis is the digest of the authored text it read: a different digest today
// means the owner has edited the Figure since. The owner can change the text
// itself in Soul Engine; edited is when they last did, and is absent from a
// compile nobody has touched.
class SoulCompile {
  final String mode, text, model, basis, size;
  final int at;
  final int? edited;
  const SoulCompile({
    required this.mode,
    required this.text,
    required this.model,
    required this.basis,
    required this.size,
    required this.at,
    this.edited,
  });
  // Validate both modes on ingress, even if this Figure currently uses
  // the other one. Keep unknown asset names for newer writers.
  static void validateAsset(Map row) {
    if (row['kind'] != soulCompileKind ||
        !const {'plain', 'afterDark'}.contains(row['name'])) {
      return;
    }
    try {
      from(row['name'], utf8.decode(row['body']));
    } on FormatException {
      throw const FormatException('Invalid compiled Figure data.');
    } on TypeError {
      throw const FormatException('Invalid compiled Figure fields.');
    }
  }

  static SoulCompile? from(String mode, String? stored) {
    if (stored == null) return null;
    final row = jsonDecode(stored) as Map;
    return SoulCompile(
      mode: mode,
      text: row['text'],
      model: row['model'],
      basis: row['basis'],
      size: row['size'],
      at: row['at'],
      edited: row['edited'],
    );
  }

  /// The same compile with the owner's wording in place of the model's.
  SoulCompile rewritten(String words, int when) => SoulCompile(
    mode: mode,
    text: words,
    model: model,
    basis: basis,
    size: size,
    at: at,
    edited: when,
  );

  Map<String, Object?> get fields => {
    'text': text,
    'model': model,
    'basis': basis,
    'size': size,
    'at': at,
    'edited': ?edited,
  };
}

// A model route is all-or-nothing. Null model in a Figure override means
// inherit the Every Figure row; null temperature in a selected route means
// omit that sampler. Per-column COALESCE between shared and explicit choices
// would erase this distinction. The three model roles have identical controls
// but independent selection rows and call purposes.
class ModelSettings {
  final String model, endpoint, pin, effort;
  final int budget, capacity;
  final double? temperature;
  // Catalog selection or the owner's manual image-input setting determines
  // the saved capability. The UI and dispatch check must agree.
  bool get acceptsImages => pin.startsWith('vision');
  const ModelSettings({
    this.model = '',
    this.endpoint = '',
    this.pin = '',
    this.effort = 'default',
    this.budget = 4300,
    this.capacity = 16384,
    this.temperature,
  });
  factory ModelSettings.from(Map? row) {
    if (row == null || row['model'] == null) return const ModelSettings();
    return ModelSettings(
      model: row['model'],
      endpoint: row['endpoint'],
      pin: row['pin'],
      effort: row['effort'],
      budget: row['budget'],
      capacity: row['capacity'],
      temperature: row['temperature'],
    );
  }
  Map<String, Object?> get fields => {
    'model': model,
    'endpoint': endpoint,
    'pin': pin,
    'effort': effort,
    'budget': budget,
    'capacity': capacity,
    'temperature': temperature,
  };
  Future<void> save(
    SqliteWriteContext tx,
    String id, {
    ModelRole role = ModelRole.actor,
  }) async {
    final values = fields;
    await tx.execute(
      'INSERT INTO ${role.table}(id,${values.keys.join(',')}) VALUES(${List.filled(values.length + 1, '?').join(',')}) '
      'ON CONFLICT(id) DO UPDATE SET ${values.keys.map((c) => '$c=excluded.$c').join(',')}',
      [id, ...values.values],
    );
  }
}

// Figure fields are authored identity; this object's route, cursor and shared
// profile fields describe a resolved read snapshot. Those latter fields are
// not all part of fields (the authoring/export projection). New Figure fields
// require an explicit decision about identity compiler, editor, persistence,
// What If snapshots, editable export, backup and sync. Do not use _row as
// the public card or whole-row save payload.
class Figure {
  // A committed row or an editor draft keyed by the same column names.
  final Map<String, dynamic> _row;
  final ModelSettings route;
  Figure.fromRow(Map<String, dynamic> row)
    : _row = row,
      route = ModelSettings.from(row);
  Figure({
    required String id,
    required String name,
    required String soul,
    String userName = '',
    String userSex = '',
    String about = '',
    this.route = const ModelSettings(),
  }) : _row = {
         'id': id,
         'name': name,
         'soul': soul,
         'userName': userName,
         'userSex': userSex,
         'about': about,
       };
  String _text(String key) => _row[key] ?? '';
  String get id => _row['id'];
  String get name => _text('name');
  String get soul => _text('soul');
  String get sex => _text('sex');
  String get knowledge => _text('knowledge');
  String get scene => _text('scene');
  String get lore => _text('lore');
  String get thoughtVoice => _text('thoughtVoice');
  String get instincts => _text('instincts');
  String get appearance => _text('appearance');
  String get interaction => _text('interaction');
  String get narration => _text('narration');
  String get narrationStyle => _text('narrationStyle');
  String get revisionDirection => _text('revisionDirection');
  String get voiceExample => _text('voiceExample');
  String get darkBody => _text('darkBody');
  String get darkActs => _text('darkActs');
  String get darkRoles => _text('darkRoles');
  String get darkKinks => _text('darkKinks');
  String get darkTalk => _text('darkTalk');
  String get replyRules => _text('replyRules');
  String get relationship => _text('relationship');
  String get style => _text('style');
  String get about => _text('about');
  String get userName => _text('userName');
  String get userSex => _text('userSex');
  String get nickname => _row['partner'] ?? 'You';
  String? get head => _row['head'];
  String? get portrait => _row['portrait'];
  // Preserve the original text and model snapshot after an album selection.
  Figure withPortrait(String? id) => Figure.fromRow({..._row, 'portrait': id});
  String? get parentFigure => _row['parentFigure'];
  String? get roomLabel => _row['scenarioTitle'];
  String? get historyGeneration => _row['historyGeneration'];
  bool get directing => _row['directing'] == 1;
  bool get followsDefault => _row['route_owner'] != id;
  bool get afterDark => _row['afterDark'] == 'on';
  bool get shareBirthday => _row['shareBirthday'] == 'on';
  bool get realTime => _row['realTime'] == 'on';
  // The compiled Figure for the mode this Figure is in, when one was made.
  String get compileMode => afterDark ? 'afterDark' : 'plain';
  String? get compiledRecord => _row['compiled'];
  late final SoulCompile? compiled = SoulCompile.from(
    compileMode,
    compiledRecord,
  );
  String get userDisplayName => userName.isEmpty ? 'You' : userName;
  String get partner => nickname.isNotEmpty && nickname.toLowerCase() != 'you'
      ? nickname
      : userDisplayName;
  int get opened => _row['opened'] ?? 0;
  // When the selected branch last gained a message. Null while it holds none, or
  // only the Figure's opening, which nobody has answered.
  DateTime? get spoke => switch (_row['spoke']) {
    final int at => DateTime.fromMicrosecondsSinceEpoch(at),
    _ => null,
  };
  String get label => roomLabel ?? name;
  String get roomCaption {
    final title = roomLabel;
    if (title == null) return name;
    return _numbered.hasMatch(_nameKey(title))
        ? '$name · $title'
        : '$name · What If — $title';
  }

  Map<String, Object?> get fields => {
    for (final c in [
      'id',
      'name',
      'soul',
      'sex',
      ...figureTextColumns,
      'replyRules',
      'partner',
      'relationship',
      'style',
    ])
      c: c == 'partner' ? nickname : _text(c),
  };
  static Future<void> insertFields(
    SqliteWriteContext tx,
    Map<String, Object?> values,
  ) async {
    await tx.execute(
      'INSERT INTO figures(${values.keys.join(',')}) VALUES(${List.filled(values.length, '?').join(',')})',
      values.values.toList(),
    );
  }

  Future<void> insert(SqliteWriteContext tx) async {
    await insertFields(tx, fields);
    if (!followsDefault) await route.save(tx, id);
  }
}

// Consume an unfinished tail once, so repeated openers cannot make the
// composer rescan the entire remaining draft at each parenthesis.
final _aside = RegExp(r'\(\(([\s\S]*?)(\)\)|$)');
Iterable<String> narratorAsides(String text) sync* {
  for (final match in _aside.allMatches(text)) {
    if (match[2]!.isNotEmpty) yield match[1]!.trim();
  }
}

/// The last message of every branch of one Figure except the open one,
/// mapped to how many of that branch's messages the open chat does not show.
/// Revise, Edit reply and Regenerate on an earlier message add a sibling and
/// move the cursor, so the turns that followed stay on a branch that ends in
/// one of these. [all] is every message of the Figure; [head] is its cursor.
Map<String, int> otherBranchEnds(Iterable<Message> all, String? head) {
  final byId = {for (final m in all) m.id: m};
  final parents = {for (final m in all) m.parent};
  // Count the distance back to the open chat or a separate root once
  // per message. Many alternative replies can share a long unseen branch.
  final distance = <String, int>{};
  for (
    var m = byId[head];
    m != null && !distance.containsKey(m.id);
    m = byId[m.parent]
  ) {
    distance[m.id] = 0;
  }
  final ends = <String, int>{};
  for (final leaf in all) {
    if (parents.contains(leaf.id) || distance[leaf.id] == 0) continue;
    final path = <String>[];
    Message? m = leaf;
    while (m != null && !distance.containsKey(m.id)) {
      distance[m.id] = -1; // A second visit before unwinding means a cycle.
      path.add(m.id);
      m = byId[m.parent];
    }
    var depth = m == null ? 0 : distance[m.id]!;
    if (depth < 0) continue;
    for (final id in path.reversed) {
      distance[id] = ++depth;
    }
    ends[leaf.id] = depth;
  }
  return ends;
}

class Message {
  String get publicText => role == 'user' && !directed
      ? body.replaceAllMapped(_aside, (m) => m[2]!.isEmpty ? m[0]! : '').trim()
      : body;

  /// The words alone, for a line or two in a list.
  String get preview => publicText
      .replaceAll('*', '')
      .replaceAll(RegExp(r'\s*\n\s*'), '\n')
      .trim();
  String speaker(Figure f) => directed
      ? 'Director'
      : role == 'user'
      ? f.userDisplayName
      : f.name;
  final bool directed;
  final String id, role, body;
  final String? parent;
  final List<String> files;
  final int created;
  const Message(
    this.id,
    this.parent,
    this.role,
    this.body, [
    this.files = const [],
    this.created = 0,
    this.directed = false,
  ]);
  factory Message.fromRow(sqlite.Row r) => Message(
    r['id'],
    r['parent'],
    r['role'],
    r['body'],
    r.containsKey('filenames') && r['filenames'] != '[]'
        ? (jsonDecode(r['filenames']) as List).cast<String>()
        : const [],
    r['created'] ?? 0,
    r['directed'] == 1,
  );
}

class Memory {
  static const horizons = {
    'Weekly':
        'A short-lived situation, such as a plan for the next few days or a passing mood.',
    'Season':
        'An ongoing chapter with no fixed end, such as grieving a loss, recovering or moving house. Its effects can recur after the chapter passes.',
    'Lifetime':
        'A durable part of someone’s life or relationship that will still inform conversations years from now, such as family ties or an established way of earning a living.',
  };
  static const directorKinds = {
    'Established fact':
        'A directly stated personal fact, preference or circumstance.',
    'Observed event':
        'A specific occurrence or action supported by the exchange.',
    'Figure interpretation':
        'The Figure’s inference or impression. Preserve uncertainty.',
    'Hypothetical':
        'An imagined or conditional scenario that has not occurred.',
    'Promise': 'An explicit commitment. Identify who owes what.',
    'Unresolved thread':
        'An open question or pending decision worth revisiting.',
    'Correction':
        'An explicit revision to earlier information. State what changed.',
  };
  static final kinds = List<String>.unmodifiable([
    'User-authored',
    ...directorKinds.keys,
  ]);
  final String id, kind, body;
  final bool pinned;
  final String trigger, horizon, chapter, sources;
  // Source message time (UTC microseconds) and the explicit civil date
  // of the event are independent. Neither is the extraction time.
  final int? learnedAt;
  final String? eventDate;
  final String? diaryId;
  final bool retired;
  const Memory(
    this.id,
    this.kind,
    this.body,
    this.pinned, {
    this.trigger = '',
    this.learnedAt,
    this.eventDate,
    this.diaryId,
    this.horizon = 'Weekly',
    this.chapter = '',
    this.sources = '[]',
    this.retired = false,
  });
  List<Object?> get _editable => [
    kind,
    body,
    trigger,
    horizon,
    chapter,
    retired ? 'yes' : '',
    eventDate,
  ];
  factory Memory.fromRow(sqlite.Row r) => Memory(
    r['id'],
    r['kind'],
    r['body'],
    r['pinned'] == 1,
    trigger: r['trigger'],
    learnedAt: r['learnedAt'],
    eventDate: r['eventDate'],
    horizon: r['horizon'],
    chapter: r['chapter'],
    sources: r['sources'],
    retired: r['retired'] == 'yes',
  );
}
