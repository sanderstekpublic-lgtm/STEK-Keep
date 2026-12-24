import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'picked_file.dart';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'package:sqlite_async/sqlite_async.dart';
import 'vault.dart';
import 'figure_file.dart' show saveStagedExport, withExportStage;
import 'editors.dart' show declareBirthday;
import 'sync.dart' show VaultSync;

// A password backup is a portable logical snapshot, not a copy of the live
// database or an export of a device's credential store. It preserves branches,
// drafts and user records while leaving installation-specific authority behind.
// A restored vault is a separate local profile that the owner can inspect;
// restoring it over the open profile would bypass the normal lifecycle and
// make it impossible to distinguish missing data from an intentional restore.
final _archiveTables = {
  ...portableRecords,
  'figures': [...portableRecords['figures']!, 'head'],
  'recollections': portableRecords['recollections']!
      .where((c) => c != 'id')
      .toList(),
  'drafts': ['figure', 'body'],
  'wandering': ['figure', 'head', 'slot'],
};

// Compare both projections. Counts cannot detect a swapped author,
// truncated blob, or changed branch pointer. Compare both sets in the same
// transaction while the encrypted archive is attached and authenticated.
// SQLCipher keeps temporary sets in memory, so compare media by ID below.
Future<void> _copyTables(
  SqliteWriteContext t, {
  required bool exporting,
  int archiveVersion = _archiveVersion,
}) async {
  final from = exporting ? 'main' : 'archive';
  final to = exporting ? 'archive' : 'main';
  // Archive 23 is the first to carry the Soul model's selections. An earlier
  // archive has no such table and restores with none chosen.
  final carriesSoul = archiveVersion >= 23;
  // Validate distinct route references inside the copy transaction. Media and
  // conversations still move entirely inside SQLCipher.
  final refs = await t.getAll(
    """SELECT endpoint COLLATE BINARY AS endpoint FROM $from.routes UNION
    SELECT endpoint COLLATE BINARY AS endpoint FROM $from.directors UNION
    ${carriesSoul ? 'SELECT endpoint COLLATE BINARY AS endpoint FROM $from.souls UNION' : ''}
    SELECT CASE WHEN json_valid(value) THEN json_extract(value,'\$.endpoint') END
    FROM $from.preferences WHERE key LIKE 'model.%'""",
  );
  final providers = jsonEncode([
    for (final row in refs)
      if (isProviderRef(row['endpoint'])) row['endpoint'],
  ]);
  const allowed = '(SELECT value FROM json_each(?1))';
  for (final MapEntry(key: table, value: columns) in _archiveTables.entries) {
    if (table == 'souls' && !carriesSoul) continue;
    if (table == 'favorites' && archiveVersion < 28) continue;
    final names = columns.join(',');
    // The leading portable column identifies the record or its owning Figure.
    // The archive writer uses CREATE TABLE AS, which drops constraints. Even
    // the live rowid schema admits NULL in a TEXT PRIMARY KEY and SQLite TEXT
    // affinity preserves BLOBs. Dart requires a string identity to open a room.
    if (!exporting &&
        await t.getOptional(
              "SELECT 1 FROM archive.$table WHERE typeof(${columns.first}) != 'text' LIMIT 1",
            ) !=
            null) {
      throw FormatException('The backup contains an invalid ID in $table.');
    }
    final args = <Object?>[];
    var projection = names, where = '';
    // A provider reference is portable. An endpoint entered directly on
    // another installation (including its cached sampler settings) is private.
    if (table == 'memories' && archiveVersion < 24) {
      projection = columns
          .map((c) => c == 'learnedAt' || c == 'eventDate' ? 'NULL AS $c' : c)
          .join(',');
    } else if (table == 'messages' && archiveVersion < 21) {
      projection = columns
          .map((c) => c == 'directed' ? '0 AS directed' : c)
          .join(',');
    } else if (table == 'figures' && archiveVersion < 27) {
      // Fields an earlier archive does not hold restore empty.
      projection = columns
          .map(
            (c) =>
                c == 'realTime' && archiveVersion < 22 ||
                    afterDarkColumns.contains(c) && archiveVersion < 23 ||
                    c == 'narrationStyle' && archiveVersion < 25 ||
                    c == 'revisionDirection' && archiveVersion < 26 ||
                    relationChoices.containsKey(c)
                ? "'' AS $c"
                : c,
          )
          .join(',');
    } else if (ModelRole.values.any((r) => r.table == table)) {
      args.add(providers);
      projection = columns
          .map(
            (c) => privateModel.containsKey(c)
                ? "CASE WHEN endpoint IS NOT NULL AND endpoint COLLATE BINARY NOT IN $allowed THEN '${privateModel[c]}' ELSE $c END AS $c"
                : c,
          )
          .join(',');
    } else if (table == 'preferences') {
      args.add(providers);
      // The first four let Keep spend provider money, read aloud or contact
      // GitHub on its own, so a restored vault starts without them.
      // afterDarkPrompt went with schema 24. Older backups still hold it.
      where =
          """WHERE key NOT IN ('room.option.prepareWandering','room.option.readReplies','room.option.refinement','room.option.checkUpdates','room.option.afterDarkPrompt') AND key NOT LIKE 'sync.mine.%' AND (key NOT LIKE 'model.%' OR
        CASE WHEN json_valid(value) THEN json_extract(value,'\$.endpoint') IN $allowed
        AND substr(key,instr(key,'["'))=json_array(json_extract(value,'\$.endpoint'),json_extract(value,'\$.model')) END)""";
    }
    final source = 'SELECT $projection FROM $from.$table $where';
    await t.execute(
      exporting
          ? 'CREATE TABLE archive.$table AS $source'
          : 'INSERT INTO main.$table ($names) $source',
      args,
    );
    // EXCEPT would index the entire album in memory. Check each archive
    // row against the live primary key instead. IDs are unique on export
    // and enforced by the destination on restore.
    if (table == 'assets' || table == 'attachments') {
      final different = columns.map((c) => 'm.$c IS NOT a.$c').join(' OR ');
      if (await t.getOptional('''
        SELECT 1 WHERE (SELECT count(*) FROM main.$table) !=
          (SELECT count(*) FROM archive.$table) OR EXISTS (
            SELECT 1 FROM archive.$table a LEFT JOIN main.$table m ON m.id=a.id
            WHERE $different)''') !=
          null) {
        throw StateError('The $table records failed comparison.');
      }
      continue;
    }
    final saved = 'SELECT $names FROM $to.$table';
    for (final (a, b) in [(source, saved), (saved, source)]) {
      if (await t.getOptional('SELECT 1 FROM ($a EXCEPT $b) LIMIT 1', args) !=
          null) {
        throw StateError('The $table records failed comparison.');
      }
    }
  }
}

// The application id identifies a portable Keep archive independently of the
// encrypted live database.
const _archiveId = 0x4b56504b;
// Archive 19 had no application id. Archive 20 added it.
// Archive 21 records which user turns directed a What If scene.
// Archive 22 carries each Figure's real date and time switch.
// Archive 23 carries each Figure's After Dark fields and the Soul model's
// selections.
// Archive 24 carries the two independent memory dates.
// Archive 25 carries the Figure's narration style.
// Archive 26 carries the Figure's revision direction.
// Archive 27 adds the two optional Figure comparisons.
// Archive 28 carries the favorite messages.
// _copyTables fills in what an earlier archive lacks, so a new version needs
// its step there.
const _archiveVersion = 28;

// SQLite owns the encrypted copy at both ends. The write lock spans ATTACH,
// copy and DETACH because a worker connection's attached database is local to
// that connection. Moving copy to another pool operation can produce missing
// tables or a partially exported snapshot. Do not introduce a plaintext
// intermediate file just to simplify the transfer.
Future<void> _withArchive(
  Vault vault,
  File file,
  String password,
  Future<void> Function(SqliteWriteContext) copy, {
  bool readOnly = false,
}) => vault.db.writeLock((tx) async {
  final path = readOnly
      ? file.absolute.uri.replace(query: 'mode=ro').toString()
      : file.path;
  try {
    await tx.execute('ATTACH DATABASE ? AS archive KEY ?', [path, password]);
  } catch (_) {
    if (!readOnly) rethrow;
    throw const FormatException(
      'Keep could not open the backup. Check the password and make sure '
      'the file is a complete, readable Keep backup.',
    );
  }
  try {
    await tx.writeTransaction(copy);
  } finally {
    await tx.execute('DETACH DATABASE archive');
  }
});

// New exports meet a practical minimum. Restoration deliberately keeps
// accepting any non-empty password: an existing backup's strength was fixed
// when it was written and cannot be improved by refusing to open it.
const _commonPasswords = {
  'password', 'passphrase', 'password1', 'password123', 'password1234',
  '12345678', '123456789', '1234567890', '123456789a', '11111111', '00000000',
  '88888888', '87654321', 'qwertyui', 'qwerty123', 'qwertyuiop', 'asdfghjkl',
  'zxcvbnm1', 'iloveyou', 'letmein1', 'welcome1', 'welcome123', 'monkey123',
  'dragon123', 'sunshine', 'princess', 'football', 'baseball', 'superman',
  'batman123', 'trustno1', 'whatever', 'starwars', 'computer', 'internet',
  'samsung1', 'android1', 'google123', 'keepvault', 'keep1234', 'sanderstek',
  'changeme', 'secret123', 'abcd1234', 'abc12345', 'a1b2c3d4', 'pass1234',
  'test1234', 'admin123', 'administrator', 'master123', 'hello123', 'freedom1',
  'shadow123', 'michael1', 'jennifer', 'pokemon1', 'nintendo', 'minecraft',
  'fortnite', 'blink182', 'metallica',
  // Bases and keyboard walks. The base comparison below makes qwerty12 and
  // welcome2024 match these.
  'qwerty', 'letmein', 'welcome', 'zxcvbnm', 'asdfghjk', '1qaz2wsx',
  'zaq12wsx', '1q2w3e4r', '1q2w3e4r5t', 'qazwsxedc', 'qwer1234', 'asdf1234',
};

/// Rejects elementary mistakes only: short, common, repeated or uniformly
/// stepping passwords. Spaces, passphrases, Unicode and punctuation are
/// ordinary password material. The exact entered text is used as the key;
/// nothing here trims or normalizes it. Folding below shapes comparisons only.
void checkBackupPassword(String password) {
  // Characters are Unicode code points: four emoji are four characters, not
  // the eight UTF-16 units String.length would count.
  final runes = password.runes.toList();
  if (runes.length < 8) {
    throw const FormatException(
      'Use at least eight characters for the backup password.',
    );
  }
  // Fold case and strip separators so PaSs WoRd! and password fail alike.
  // The base also drops a trailing run of digits and separators: aaaaaaa1,
  // abcdefgh! and password2024 are a weak core with something appended.
  // A leet mapping before stripping catches p@ssw0rd; digits stay digits in
  // the plain comparison because Password1 is common on its own.
  final lower = password.toLowerCase();
  final base = lower.replaceFirst(_trailingNumber, '');
  final stripped = _fold(lower), core = _fold(base);
  for (final form in [runes, stripped.runes.toList(), core.runes.toList()]) {
    if (form.length < 4) continue;
    if (form.every((r) => r == form.first)) {
      throw const FormatException(
        'A repeated character is not a password. Mix letters, words or numbers.',
      );
    }
    final step = form[1] - form[0];
    if (step.abs() == 1 &&
        form.indexed.every((e) => e.$2 == form.first + e.$1 * step)) {
      throw const FormatException(
        'A simple sequence like 12345678 or abcdefgh is easy to guess.',
      );
    }
  }
  if ({
    stripped,
    core,
    _leet(lower),
    _leet(base),
  }.any(_commonPasswords.contains)) {
    throw const FormatException(
      'This password is too common. Choose words or a phrase only you would use.',
    );
  }
}

final _passwordSeparators = RegExp(r'[\p{P}\p{S}\p{Z}\s]', unicode: true);
final _trailingNumber = RegExp(r'[\d\p{P}\p{S}\p{Z}\s]+$', unicode: true);
String _fold(String text) => text.replaceAll(_passwordSeparators, '');
// Each look-alike maps to the letter at the same position in 'aoiesst'.
String _leet(String text) => _fold(
  text.replaceAllMapped(
    RegExp(r'[@013$57]'),
    (m) => 'aoiesst'[r'@013$57'.indexOf(m[0]!)],
  ),
);

void _checkExportPasswords(String password, String confirmation) {
  checkBackupPassword(password);
  if (password != confirmation) {
    throw const FormatException(
      'The two passwords differ. Enter the same password in both fields.',
    );
  }
}

/// Writes an encrypted backup and reopens it to check it. Both entries are
/// checked here, at the export boundary, so no caller can write a backup
/// protected by a weak or mistyped password. Restoration never applies this
/// standard. A failure can leave [file] behind for the caller to delete.
Future<void> exportVault(
  Vault vault,
  File file,
  String password,
  String confirmation,
) async {
  _checkExportPasswords(password, confirmation);
  if (await file.exists()) {
    throw StateError('Choose a fresh backup file.');
  }
  await _withArchive(vault, file, password, (t) async {
    await _copyTables(t, exporting: true);
    await t.execute('PRAGMA archive.application_id=$_archiveId');
    await t.execute('PRAGMA archive.user_version=$_archiveVersion');
  });
  await _verifyBackup(vault, file, password);
}

/// Saves an encrypted backup at [destination] on desktop. SQLite writes the
/// backup once, into a sibling in the destination's folder, and one
/// same-volume rename publishes it. Nothing is staged in the system
/// temporary folder, so a full system drive cannot fail a backup saved to
/// another drive. Until the rename the file already at [destination],
/// perhaps the owner's only good backup, stays readable. A process kill can
/// leave the unpublished sibling, encrypted with the backup password.
Future<void> saveBackupBeside(
  Vault vault,
  File destination,
  String password,
  String confirmation,
) async {
  final sibling = File('${destination.parent.path}/.keep-${randomId(8)}.tmp');
  (Object, StackTrace)? failed;
  try {
    await exportVault(vault, sibling, password, confirmation);
    // Its checks can read the system's cache, and the attached file was
    // committed at whatever synchronous level SQLite gives an attached
    // database. Put it on disk before the rename replaces the previous file,
    // or a power loss can keep the new name with unwritten contents.
    final written = await sibling.open(mode: FileMode.append);
    try {
      await written.flush();
    } finally {
      await written.close();
    }
    await sibling.rename(destination.path);
  } catch (error, trace) {
    failed = (error, trace);
    rethrow;
  } finally {
    // A failure inside SQLite can also leave the sibling's journal files in
    // the owner's folder. Every one is tried: on Windows a delete fails with
    // errno 32 while Defender scans the file just closed, and that must not
    // skip the rest or replace the export's own failure, such as a full
    // drive or a failed integrity check, as withExportStage
    // (figure_file.dart) also guards.
    final left = <String>[];
    Object? cleanup;
    for (final suffix in ['', '-journal', '-wal', '-shm']) {
      final file = File('${sibling.path}$suffix');
      try {
        if (await file.exists()) await file.delete();
      } catch (e) {
        cleanup ??= e;
        left.add(file.path);
      }
    }
    if (cleanup != null) {
      final leftover = BackupLeftover(failed?.$1, cleanup, left);
      if (failed == null) throw leftover;
      Error.throwWithStackTrace(leftover, failed.$2);
    }
  }
}

/// A desktop backup that left part of its unpublished sibling in the owner's
/// folder. removeInterruptedExports (figure_file.dart) sweeps only the
/// temporary directory, never the owner's folders, so the message names each
/// file for the owner to delete. [error] is the backup's own failure, named
/// first; null when the backup was saved and only the cleanup failed.
class BackupLeftover extends StateError {
  final Object? error;
  final Object cleanup;
  final List<String> files;
  BackupLeftover(this.error, this.cleanup, this.files)
    : super(
        '${error == null ? 'Encrypted backup saved.' : failureText(error)}'
        '\n\nKeep could not remove ${files.join(', ')} '
        '(${failureText(cleanup)}). '
        '${files.length == 1 ? 'It is' : 'They are'} part of an unfinished '
        'backup, encrypted with the backup password. Delete '
        '${files.length == 1 ? 'it' : 'them'} from that folder: Keep does '
        'not clean up there on its own.',
      );
}

// Reopens a backup just written, read-only, and checks it as a restore
// would: every page against SQLite's structure and its authentication code.
Future<void> _verifyBackup(Vault vault, File file, String password) async {
  try {
    await _withArchive(vault, file, password, (t) async {
      if ((await t.get('PRAGMA archive.integrity_check')).values.first !=
          'ok') {
        throw StateError(
          'The new backup failed SQLite integrity checking, so it was not '
          'saved.',
        );
      }
      if ((await t.getAll(
        'PRAGMA archive.cipher_integrity_check',
      )).isNotEmpty) {
        throw StateError(
          'The new backup failed authentication, so it was not saved.',
        );
      }
    }, readOnly: true);
  } on FormatException {
    // _withArchive words a refused read-only ATTACH for a restore.
    throw StateError(
      'Keep could not reopen the new backup to verify it, so it was not '
      'saved.',
    );
  }
}

// Restore into a fresh database and validate the complete portable snapshot
// before activation. A wrong password, damaged archive or incompatible schema
// must leave the current profile unchanged. Earlier writers used archive
// version 19; the explicit reader below preserves their authored material.
// Treat backup format changes as migrations of populated data, not merely
// successful parsing of an empty vault.
Future<void> importVault(Vault empty, File source, String passphrase) async {
  if (!await source.exists() || passphrase.isEmpty) {
    throw StateError('Select the encrypted backup and enter its password.');
  }
  await _withArchive(empty, source, passphrase, (t) async {
    final populated = [
      for (final table in _archiveTables.keys) 'SELECT 1 FROM main.$table',
      'SELECT 1 FROM main.sync_meta WHERE epoch IS NOT NULL',
    ].join(' UNION ALL ');
    if (await t.getOptional('$populated LIMIT 1') != null) {
      throw StateError('Restoration requires a new destination vault.');
    }
    // A live database carries installation-specific state and has a
    // different restore contract. Accept only what exportVault writes.
    final version = (await t.get('PRAGMA archive.user_version')).values.first;
    final marker = (await t.get('PRAGMA archive.application_id')).values.first;
    if (marker == _archiveId && version is int && version > _archiveVersion) {
      throw const FormatException(
        'A newer Keep wrote this backup. Update Keep, then open it again.',
      );
    }
    if (version is! int ||
        version < 19 ||
        version > _archiveVersion ||
        version != 19 && marker != _archiveId ||
        version == 19 &&
            (marker != 0 ||
                await t.getOptional(
                      "SELECT 1 FROM archive.sqlite_schema WHERE type!='table' OR name IN ('router_sessions','eras') LIMIT 1",
                    ) !=
                    null)) {
      throw const FormatException('Unsupported backup version.');
    }
    if ((await t.get('PRAGMA archive.integrity_check')).values.first != 'ok') {
      throw const FormatException(
        'The backup failed SQLite integrity checking.',
      );
    }
    if ((await t.getAll('PRAGMA archive.cipher_integrity_check')).isNotEmpty) {
      throw const FormatException('The backup failed authentication.');
    }
    await t.execute('PRAGMA defer_foreign_keys=ON');
    // A missing archive table fails its INSERT and rolls the restore back.
    await _copyTables(t, exporting: false, archiveVersion: version);
    await reconcileRoomNames(t);
    // Vault.open ran this on the empty vault. A backup from RC 2.1.4 or
    // earlier holds the shared layout, and left for the next start it would
    // replace whatever the owner chooses before then.
    await Vault.keepPortraitLayout(t);
    if (version == 19) {
      // Retain nonredundant authoring text from the old writer as Figure
      // documents. Its adjudicated identity, when present, was authoritative.
      for (final field in ['portrayal', 'activePortrayal']) {
        await t.execute(
          """INSERT INTO assets SELECT lower(hex(randomblob(16))),
              id,'Figure source',?,CAST($field AS BLOB) FROM archive.figures WHERE $field!=''""",
          [field],
        );
      }
      await t.execute("""INSERT INTO assets SELECT lower(hex(randomblob(16))),
            f.id,'Figure source','Earlier Soul',CAST(f.soul AS BLOB) FROM figures f
            JOIN archive.identities i ON i.id=f.id WHERE i.body!=f.soul""");
      await t.execute(
        'UPDATE figures SET soul=i.body FROM archive.identities i WHERE i.id=figures.id AND figures.soul!=i.body',
      );
    }
    if ((await t.getAll('PRAGMA main.foreign_key_check')).isNotEmpty) {
      throw const FormatException('The backup contains broken references.');
    }
    for (final asset in await t.getAll(
      "SELECT kind,name,body FROM main.assets WHERE kind='$soulCompileKind'",
    )) {
      SoulCompile.validateAsset(asset);
    }
    // Citation lists live outside foreign keys. A malformed list would
    // otherwise break every reply in the restored room. Missing historical
    // turns are allowed and simply make their material ineligible.
    for (final table in ['memories', 'diaries']) {
      if (await t.getOptional("""
        SELECT 1 FROM main.$table WHERE CASE
          WHEN typeof(sources)!='text' OR NOT json_valid(sources) THEN 1
          WHEN json_type(sources)!='array' THEN 1
          ELSE EXISTS(SELECT 1 FROM json_each(sources) WHERE type!='text')
        END LIMIT 1
      """) !=
          null) {
        throw FormatException('Invalid source list in $table.');
      }
    }
    // Foreign keys verify that each parent exists. They cannot verify that
    // each branch reaches a root. Walking outwards from roots visits all
    // valid messages once, including inactive branches, before activation.
    if (await t.getOptional('''
      WITH RECURSIVE rooted(id) AS (
        SELECT id FROM main.messages WHERE parent IS NULL
        UNION ALL SELECT m.id FROM main.messages m JOIN rooted r ON m.parent=r.id
      ) SELECT 1 WHERE (SELECT count(*) FROM rooted)!=(SELECT count(*) FROM main.messages)
    ''') !=
        null) {
      throw const FormatException(
        'The backup contains circular message ancestry.',
      );
    }
  }, readOnly: true);
}

/// Restores [backup] into a new local profile, ready to open. A failure
/// removes the destination with everything it received.
Future<Vault> restoreBackup(File backup, String passphrase) async {
  final destination = await Vault.open(profile: 'restore-${randomId(6)}');
  try {
    await importVault(destination, backup, passphrase);
    // The import committed to the write-ahead log, which with SQLite's
    // NORMAL synchronous setting (sqlite_async's default) is not on disk at
    // commit. The ready marker makes the folder a vault the list shows and
    // the start's sweep keeps (Vault.removeInterruptedRestores), so a power
    // loss after it must not leave a schema-only vault. A completed
    // checkpoint syncs the log, copies it into the database file and syncs
    // that; TRUNCATE also empties the log. Vault.markRestored does not flush
    // the marker itself, so a power loss just after it can still lose the
    // marker, and the next start then removes the restore as interrupted.
    final checkpoint = await destination.db.execute(
      'PRAGMA wal_checkpoint(TRUNCATE)',
    );
    if (checkpoint.first['busy'] != 0) {
      throw StateError(
        'Keep could not finish writing the restored vault to disk. Open the '
        'backup again.',
      );
    }
    await destination.markRestored();
  } catch (error, trace) {
    // An error from this cleanup would replace the restore's own, such as a
    // wrong password. Windows can still hold the file just closed.
    try {
      await destination.deleteLocalRestore();
    } catch (cleanup) {
      Error.throwWithStackTrace(
        StateError(
          '${failureText(error)}\n\nKeep could not remove the unfinished '
          'vault (${failureText(cleanup)}). Keep removes it the next time it '
          'starts.',
        ),
        trace,
      );
    }
    rethrow;
  }
  return destination;
}

// Restored vaults have random names. When each was restored tells them apart.
typedef _ListedVault = ({String profile, DateTime? restored});

Future<List<_ListedVault>> _listVaults() async => [
  for (final p in await Vault.profiles())
    (profile: p, restored: p == 'studio' ? null : await Vault.restoredAt(p)),
];

String _openLabel(String profile) =>
    profile == 'studio' ? 'Open main vault' : 'Open $profile';

String? _restoredLabel(BuildContext context, DateTime? restored) {
  if (restored == null) return null;
  final at = restored.toLocal();
  return 'Restored · ${MaterialLocalizations.of(context).formatFullDate(at)}, '
      '${TimeOfDay.fromDateTime(at).format(context)}';
}

// Checked before the picker opens, so a forgotten password does not cost the
// owner a dialog and, on Android, a copy of the whole backup.
void _checkRestorePassword(String password) {
  if (password.isEmpty) {
    throw StateError('Enter the backup password, then choose the backup.');
  }
}

class VaultPage extends StatefulWidget {
  final Vault vault;
  final Future<void> Function(Vault) select;
  const VaultPage(this.vault, this.select, {super.key});
  @override
  State<VaultPage> createState() => _VaultPageState();
}

class _VaultPageState extends State<VaultPage> with PageOperation<VaultPage> {
  final password = TextEditingController();
  final confirmation = TextEditingController();
  // Restoring needs the one password the backup was written with. It has its
  // own field so the export pair keeps its confirm-again wording.
  final restorePassword = TextEditingController();
  late var profiles = _listVaults();
  @override
  void dispose() {
    password.dispose();
    confirmation.dispose();
    restorePassword.dispose();
    super.dispose();
  }

  static const _backupName = 'Keep.keepvault';
  static const _backupType = XTypeGroup(
    label: 'Encrypted Keep vault (*.keepvault)',
    extensions: ['keepvault'],
  );

  // A canceled picker saves nothing and keeps both entries.
  Future<void> export() async {
    if (!await (Platform.isAndroid ? _exportStaged() : _exportBeside())) {
      return;
    }
    if (!mounted) return;
    problem = 'Encrypted backup saved.';
    password.clear();
    confirmation.clear();
  }

  // Android's document saver copies from a file Keep owns, so the backup is
  // staged first and the picker comes after it.
  Future<bool> _exportStaged() => withExportStage(_backupName, (file) async {
    if (!mounted) return false;
    // exportVault checks strength and the exact match before any vault work,
    // and the finished file before the owner is told it is saved.
    await exportVault(widget.vault, file, password.text, confirmation.text);
    if (!mounted) return false;
    return saveStagedExport(file, _backupName, _backupType);
  });

  // The passwords are checked before Save As, so a mistyped confirmation
  // does not cost the owner a dialog. The backup is then written once,
  // beside the chosen file.
  Future<bool> _exportBeside() async {
    final secret = password.text, again = confirmation.text;
    _checkExportPasswords(secret, again);
    final where = await getSaveLocation(
      suggestedName: _backupName,
      acceptedTypeGroups: [_backupType],
    );
    if (where == null || !mounted) return false;
    await saveBackupBeside(widget.vault, File(where.path), secret, again);
    return true;
  }

  // The restored profile remains available if activation fails.
  Future<void> restore() async {
    _checkRestorePassword(restorePassword.text);
    await readSelection((picked) async {
      if (!mounted) return;
      final destination = await restoreBackup(
        File(picked.path),
        restorePassword.text,
      );
      try {
        await switchTo(destination);
      } catch (_) {
        if (mounted) profiles = _listVaults();
        rethrow;
      }
    });
  }

  static const _deletes =
      'This permanently deletes this local vault and its contents from this device.';

  Future<void> deleteRestore(String profile) async {
    if (profile == widget.vault.profile) return;
    final Vault restore;
    try {
      restore = await Vault.open(profile: profile, savedRestore: true);
    } on VaultInUse {
      rethrow;
    } catch (error) {
      // A vault that cannot open can still be deleted. The question gives the
      // reason in place of what the vault holds.
      if (!mounted) return;
      if (await confirm(
        context,
        'Delete restored vault?',
        action: 'Delete vault',
        detail:
            '$profile\n\n'
            'Keep could not open this vault. ${failureText(error)}\n\n'
            '$_deletes',
      )) {
        await finishDeleting(() => Vault.deleteUnopenedRestore(profile));
      }
      return;
    }
    var confirmed = false;
    try {
      final dates = await restore.restoreDates();
      final figures = await restore.db.getAll(
        "SELECT name || COALESCE(' · ' || scenarioTitle,'') AS label FROM figures ORDER BY name COLLATE NOCASE, id",
      );
      final int messages = (await restore.db.get(
        'SELECT count(*) AS total FROM messages',
      ))['total'];
      final paired =
          await restore.db.getOptional(
            'SELECT 1 FROM sync_meta WHERE paired=1',
          ) !=
          null;
      final sync = VaultSync(restore);
      final retiring = await sync.retiring().whenComplete(sync.close);
      if (!mounted) return;
      final locale = MaterialLocalizations.of(context);
      final names = figures.isEmpty
          ? 'None'
          : figures.map((figure) => figure['label']).join(', ');
      confirmed = await confirm(
        context,
        'Delete restored vault?',
        action: 'Delete vault',
        detail:
            '$profile\n'
            'Restored · ${locale.formatFullDate(dates.restored.toLocal())}\n'
            'Figures · $names\n'
            'Messages · ${locale.formatDecimal(messages)}\n'
            'Last modified · ${locale.formatFullDate(dates.modified.toLocal())}\n\n'
            '$_deletes'
            '${!paired
                ? ''
                : retiring
                ? '\n\nYou retired its hosted vault. Keep still deletes that as soon as your project can be reached.'
                : '\n\nThis vault is paired. Its synced vault stays in your project and on your other devices, which list this device until you choose Remove there. Changes and deletions this vault has not sent yet are not sent.'}',
      );
    } finally {
      if (!confirmed) await restore.close();
    }
    if (!confirmed) return;
    await finishDeleting(restore.deleteLocalRestore);
  }

  Future<void> finishDeleting(Future<void> Function() delete) async {
    try {
      await delete();
      problem = 'Restored vault deleted.';
    } finally {
      if (mounted) profiles = _listVaults();
    }
  }

  // The picker owns the open handle until it hands it to the room. If the picker
  // closed during the open, this is the last chance to release the profile lock.
  Future<void> switchTo(Vault next) async {
    if (!mounted) {
      await next.close();
      return;
    }
    await widget.select(next);
  }

  // Backup passwords are never suggested, corrected or shown.
  Widget secret(TextEditingController controller, String label, String help) =>
      TextField(
        controller: controller,
        enabled: !busy,
        obscureText: true,
        enableSuggestions: false,
        autocorrect: false,
        textAlignVertical: LabelledField.text,
        decoration: InputDecoration(labelText: label, helperText: help),
      );

  Widget action(String title, IconData icon, Future<void> Function() work) =>
      actionRow(title, task(title, work), icon: icon);

  Widget button(String title, IconData icon, Future<void> Function() work) =>
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: actionButton(
          title,
          task(title, work),
          button: OutlinedButton.icon,
          icon: icon,
        ),
      );

  @override
  Widget build(BuildContext context) => ReadingPage(
    appBar: PageBar(title: const Text('Local vault')),
    body: ListView(
      padding: pageInset,
      children: [
        rowCard([
          actionRow(
            'Current vault',
            null,
            icon: Icons.inventory_2_outlined,
            detail: widget.vault.profile == 'studio'
                ? 'Main vault'
                : widget.vault.profile,
          ),
          action(
            'Your date of birth',
            Icons.person_outline,
            () => declareBirthday(context, widget.vault, edit: true),
          ),
        ]),
        const SizedBox(height: Space.xl),
        const Text('Back up', style: heading),
        const Text(
          'This backup includes the whole vault, including private chats, '
          'photos and your date of birth. Keep the file and password private. '
          'To share one Figure, use Export editable Figure instead.',
        ),
        const SizedBox(height: Space.l),
        secret(
          password,
          'Password · 1 of 2',
          'Enter a password to protect your backup. You will enter it again to confirm.',
        ),
        SizedBox(height: fieldGap(context)),
        secret(
          confirmation,
          'Confirm password · 2 of 2',
          'Enter the same password again to prevent typing errors.',
        ),
        const SizedBox(height: controlGap),
        button('Save encrypted backup', Icons.save_alt, export),
        const SizedBox(height: Space.xl),
        const Text('Restore', style: heading),
        const SizedBox(height: Space.l),
        secret(
          restorePassword,
          'Backup password',
          'Enter the password the backup was saved with.',
        ),
        const SizedBox(height: controlGap),
        button('Open backup in a separate vault', Icons.restore, restore),
        if (busy) LinearProgressIndicator(semanticsLabel: working),
        if (problem case final message?)
          Semantics(
            liveRegion: true,
            child: SelectableText(message.toString()),
          ),
        FutureBuilder(
          future: profiles,
          builder: (context, s) => Column(
            children: [
              if (s.hasError) SelectableText(failureText(s.error!)),
              for (final (profile: p, :restored) in s.data ?? <_ListedVault>[])
                if (p != widget.vault.profile)
                  actionRow(
                    _openLabel(p),
                    detail: _restoredLabel(context, restored),
                    task(
                      'Open vault',
                      () => Vault.open(
                        profile: p,
                        savedRestore: p != 'studio',
                      ).then(switchTo),
                    ),
                    trailing: p == 'studio'
                        ? null
                        : actionIcon(
                            'Delete $p',
                            Icons.delete_outline,
                            task('Delete vault', () => deleteRestore(p)),
                            destructive: true,
                          ),
                  ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// The start screen when the active vault cannot open. Every other way in
/// waits for the owner to choose it: the main vault, another restored vault,
/// or a backup opened in a separate vault. None opens on its own.
class VaultRecovery extends StatefulWidget {
  final Object error;
  final VoidCallback retry;
  final void Function(Vault) select;
  const VaultRecovery(this.error, this.retry, this.select, {super.key});
  @override
  State<VaultRecovery> createState() => _VaultRecoveryState();
}

class _VaultRecoveryState extends State<VaultRecovery>
    with PageOperation<VaultRecovery> {
  final restorePassword = TextEditingController();
  late var others = _others();
  @override
  void dispose() {
    restorePassword.dispose();
    super.dispose();
  }

  // The active pointer names the vault that failed. Offer every other one.
  Future<List<_ListedVault>> _others() async {
    final failed = await secure.read(key: Vault.activeProfileKey) ?? 'studio';
    final listed = await _listVaults();
    return [
      if (failed != 'studio') (profile: 'studio', restored: null),
      for (final v in listed)
        if (v.profile != 'studio' && v.profile != failed) v,
    ];
  }

  // The start replaces this screen when it ends, with the room or with a fresh
  // screen for the next failure (main.dart). Until then the screen stays busy:
  // a second start would find the vault held by the first and lose it.
  void tryAgain() {
    if (busy) return;
    setState(() => working = 'Try again');
    widget.retry();
  }

  // Activation releases the vault if the pointer cannot be written, and the
  // owner stays on this screen with the cause.
  Future<void> enter(Vault next) async {
    await next.activate();
    if (!mounted) {
      await next.close();
      return;
    }
    widget.select(next);
  }

  Future<void> restore() async {
    _checkRestorePassword(restorePassword.text);
    await readSelection((picked) async {
      if (!mounted) return;
      final next = await restoreBackup(File(picked.path), restorePassword.text);
      try {
        await enter(next);
      } catch (_) {
        if (mounted) others = _others();
        rethrow;
      }
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: SingleChildScrollView(
        padding: pageInset,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 540),
          child: Column(
            spacing: controlGap,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectableText(
                'Could not open this vault. ${failureText(widget.error)}',
              ),
              actionButton('Try again', busy ? null : tryAgain),
              FutureBuilder(
                future: others,
                builder: (context, s) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (s.hasError) SelectableText(failureText(s.error!)),
                    for (final (profile: p, :restored)
                        in s.data ?? <_ListedVault>[])
                      actionRow(
                        _openLabel(p),
                        detail: _restoredLabel(context, restored),
                        task(
                          'Open vault',
                          () async => enter(
                            await Vault.open(
                              profile: p,
                              savedRestore: p != 'studio',
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              TextField(
                controller: restorePassword,
                enabled: !busy,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                textAlignVertical: LabelledField.text,
                decoration: const InputDecoration(
                  labelText: 'Backup password',
                  helperText: 'Enter the password the backup was saved with.',
                ),
              ),
              actionButton(
                'Open backup in a separate vault',
                task('Open backup in a separate vault', restore),
                button: OutlinedButton.icon,
                icon: Icons.restore,
              ),
              if (busy) LinearProgressIndicator(semanticsLabel: working),
              if (problem case final message?)
                Semantics(
                  liveRegion: true,
                  child: SelectableText(message.toString()),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
