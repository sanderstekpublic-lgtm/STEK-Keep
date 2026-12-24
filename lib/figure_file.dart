import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart' show compute, visibleForTesting;
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/common.dart'
    show CommonDatabase, CommonPreparedStatement;
import 'package:sqlite_async/sqlite_async.dart';
import 'appearance.dart' show failureText;
import 'figure_card.dart';
import 'vault.dart';
import 'reply_rules.dart';
import 'recollection.dart' show matchingLore;

// Export and import enforce the same bounds so every archive Keep writes is
// an archive Keep can read. The card text has its own smaller cap.
const _mib = 1024 * 1024;
const figureEntryLimit = 32 * _mib;
const figureArchiveLimit = 512 * _mib;
const _cardLimit = 8 * _mib;
const _entryCountLimit = 4096; // Includes the card itself.
// Identity is parsed explicitly; remaining authored fields use the shared field map.
const _cardIdentity = {'id', 'name', 'soul'};

// The one file an editable archive may hold beside its card and the album
// files the card lists. Export writes it only when the owner ticks the box
// for that export. Import never reads it and a card cannot list it, so a
// conversation never enters a vault through a Figure ZIP. Keep before this
// file existed refuses a ZIP that holds it ("files unaccounted for").
const figureTranscriptName = 'Conversation transcript.txt';

/// The open conversation as text a person can read. [path] is the selected
/// branch, oldest first; [omitted] holds the user message of each exchange
/// left out of future replies.
///
/// What is written is what the two of them said on that path. A user's
/// `((reply direction))` is an instruction to the model, so it is removed; a
/// turn that was nothing else leaves no line. An exchange the owner left out
/// of future replies stays out and is marked, so the gap is not hidden.
/// Attachments are named neither by file nor by content. The owner's profile
/// name is not in an editable Figure, so their lines are headed "You".
String writeTranscript(
  Figure f,
  List<Message> path,
  Set<String> omitted,
  DateTime now,
) {
  final out = StringBuffer();
  var written = 0;
  for (final m in path) {
    if (omitted.contains(m.id)) {
      out.write(
        '[An exchange left out of future replies is not included.]\n\n',
      );
      continue;
    }
    if (m.role == 'assistant' && omitted.contains(m.parent)) continue;
    final text = m.publicText.trim();
    if (text.isEmpty && m.files.isEmpty) continue;
    out.write(
      '${m.directed
          ? 'Director'
          : m.role == 'user'
          ? 'You'
          : f.name}:\n',
    );
    if (m.files.isNotEmpty) out.write('[Attached file not included.]\n');
    if (text.isNotEmpty) out.write('$text\n');
    out.write('\n');
    written++;
  }
  final day =
      '${now.year}-${'${now.month}'.padLeft(2, '0')}-${'${now.day}'.padLeft(2, '0')}';
  return 'Conversation with ${f.name}\n'
      'Written by Keep on $day.\n\n'
      'This is the conversation that was open when the Figure was exported: '
      '${written == 1 ? '1 message' : '$written messages'}. Other branches, '
      'earlier versions of revised or regenerated messages, attachments, '
      'reply directions, exchanges left out of future replies, memories and '
      'the diary are not in this file. Keep '
      'does not read this file when the ZIP is imported.\n\n'
      '${out.toString().trimRight()}\n';
}

// The editable archive is a publication format, not a disguised vault export.
// It carries authored text and album material, not a user's entire relationship,
// diary/history or personal device configuration. The previous Tavern-style
// JSON writer was replaced with a readable YAML card in 3.2.0; retain its reader
// for existing archives. Any new portable field needs an explicit decision here
// and in figure_card.dart, rather than copying the database row verbatim.
// [transcript] is that decision for the open conversation: off unless the
// owner asks for it on this export, and then one text file, never a record.
//
// The ZIP is written straight to [stage], which must lie in a folder that
// [withExportStage] owns: it is a plaintext copy of the album, and only that
// stage's lock lets a later start find and remove it after a kill.
Future<void> writeFigure(
  Vault vault,
  Figure selected,
  File stage, {
  bool transcript = false,
}) async {
  // Read identity and its photos at one revision.
  final length = await vault.db.readTransaction((tx) async {
    final f = await vault.figure(selected.id, snapshot: tx);
    final eligible =
        "FROM assets WHERE figure=? AND (kind IN ('photo','Original document','Figure source') OR kind='legacy record' AND NOT ($conversationRecordSql))";
    final args = [f.id];
    // SQLite can read a BLOB length from its record header. Reject an
    // oversized album before transferring its payload to the Dart isolate.
    // The single MAX also selects the name of an entry of that size.
    final sizes = await tx.get(
      'SELECT count(*) AS entries, max(length(body)) AS largest, name, total(length(body)) AS bytes $eligible',
      args,
    );
    // The card is one more entry, and the transcript another.
    if ((sizes['entries'] as int) + (transcript ? 2 : 1) > _entryCountLimit) {
      throw StateError(
        'This Figure has too many files for one editable export.',
      );
    }
    // Enforce the importer's bounds before writing an archive Keep itself
    // would refuse to open. The owner keeps the full Figure in the vault.
    if ((sizes['largest'] as int? ?? 0) > figureEntryLimit) {
      throw StateError(
        '“${sizes['name']}” exceeds the 32 MiB per-file limit for editable '
        'exports. Save a copy of the original before replacing it with a '
        'smaller file. Never share a vault backup to send one Figure.',
      );
    }
    final total = sizes['bytes'] as num;
    if (total > figureArchiveLimit) throw StateError(_archiveTooLarge);
    final overrides = {
      for (final role in [ModelRole.director, ModelRole.soul])
        role.card: await tx.getOptional(
          'SELECT * FROM ${role.table} WHERE id=? AND model IS NOT NULL',
          [f.id],
        ),
    };
    // The album list is filled in on the worker, which alone sees the bodies
    // that name each file.
    final card = FigureCard(
      {
        for (final MapEntry(:key, :value) in f.fields.entries)
          if (key != 'id') key: value as String,
      },
      const [],
      {
        if (!f.followsDefault)
          'route': isProviderRef(f.route.endpoint)
              ? f.route.fields
              : {...f.route.fields, ...privateConnection},
        for (final MapEntry(key: role, value: row) in overrides.entries)
          if (row != null && isProviderRef(row['endpoint']))
            role: ModelSettings.from(row).fields,
      },
    );
    Uint8List? text;
    if (transcript) {
      // The same snapshot as the card: the branch that is open now, and the
      // exchanges left out of it.
      text = utf8.encode(
        writeTranscript(f, await vault.history(f.id, f.head, snapshot: tx), {
          for (final r in await tx.getAll(
            'SELECT id FROM omissions WHERE figure=?',
            [f.id],
          ))
            r['id'] as String,
        }, DateTime.now()),
      );
      if (text.length > figureEntryLimit) {
        throw StateError(
          'This conversation exceeds the 32 MiB per-file limit for editable '
          'exports. Export the Figure without the transcript.',
        );
      }
    }
    return _zipOnWorker(tx, (
      stage: stage.path,
      album: 'SELECT id,kind,name,body $eligible ORDER BY rowid',
      figure: f.id,
      largest: sizes['largest'] as int? ?? 0,
      portrait: f.portrait,
      card: card,
      transcript: text,
      total: total,
    ));
  });
  // The importer also bounds the file itself, including ZIP headers and the
  // deflate overhead on text entries.
  if (length > figureArchiveLimit) throw StateError(_archiveTooLarge);
}

/// The editable archive as bytes, for tests that inspect it. The app's
/// exports stream through [writeFigure] instead.
@visibleForTesting
Future<Uint8List> encodeFigure(
  Vault vault,
  Figure selected, {
  bool transcript = false,
}) => withExportStage('export', (staged) async {
  await writeFigure(vault, selected, staged, transcript: transcript);
  return staged.readAsBytes();
});

const _archiveTooLarge =
    'This Figure’s files exceed the 512 MiB editable export limit. '
    'Try without the transcript or use smaller album files. '
    'Never share a vault backup to send one Figure.';

typedef _ZipPlan = ({
  String stage,
  String album,
  String figure,
  int largest,
  String? portrait,
  FigureCard card,
  Uint8List? transcript,
  num total,
});

// Runs on the read transaction's own connection, so the worker reads the
// album at the snapshot the card's fields came from. The closure is built
// here, at top level, so it captures only [plan]: one built inside
// writeFigure would also capture the vault, which cannot cross an isolate.
Future<int> _zipOnWorker(SqliteReadContext tx, _ZipPlan plan) =>
    tx.computeWithDatabase((db) async => _zipFigure(db, plan));

// On sqlite_async's database worker: one album body at a time goes from
// SQLite into the stage file, so the export holds about one album file in
// memory rather than the whole album, and no body crosses back to the
// interface isolate. Only the archive's length returns.
int _zipFigure(CommonDatabase db, _ZipPlan plan) {
  final album = db.prepare(plan.album);
  try {
    return _zipAlbum(album, plan);
  } finally {
    album.close();
  }
}

int _zipAlbum(CommonPreparedStatement album, _ZipPlan plan) {
  // Each body is copied out of SQLite into this one buffer, sized in
  // writeFigure for the largest body at the same snapshot. A row from
  // selectCursor carries a fresh Uint8List per body, which keeps the last
  // row's body alive until the collector runs, so the peak held two 32 MiB
  // bodies instead of one.
  final buffer = Uint8List(plan.largest);
  final rows = album.raw..bindText(1, plan.figure);
  final out = OutputFileStream(plan.stage);
  try {
    final zip = ZipEncoder()..startEncode(out);
    final pictures = <CardPhoto>[];
    // Columns as in the album query: id, kind, name, body.
    while (rows.step()) {
      final body = Uint8List.sublistView(
        buffer,
        0,
        rows.columnBlobInto(3, buffer),
      );
      final kind = rows.columnText(1), name = rows.columnText(2);
      final format = _format(body);
      final path = 'photos/${pictures.length}${format ?? _named(kind, name)}';
      final entry = ArchiveFile.bytes(path, body);
      // Images and PDFs are compressed already: deflate would spend CPU to
      // save nothing. Stored is the plain ZIP method, which archive's reader
      // (Keep's importer, RC 1.2 included) and any unzip tool read.
      if (format != null) entry.compression = CompressionType.none;
      // ZipEncoder.add writes the whole entry to [out] before it returns
      // (addHeader, then finish on the body it hands back), so the next row
      // may overwrite [buffer].
      zip.add(entry);
      pictures.add((
        file: path,
        kind: kind,
        name: name,
        portrait: rows.columnText(0) == plan.portrait,
      ));
    }
    final card = utf8.encode(
      writeFigureCard(FigureCard(plan.card.text, pictures, plan.card.models)),
    );
    // The importer counts the card in the expansion total and caps it
    // separately.
    if (card.length > _cardLimit) {
      throw StateError(
        'This Figure’s text exceeds the 8 MiB editable card limit. '
        'Save a copy of the text before shortening it. '
        'Never share a vault backup to send one Figure.',
      );
    }
    final transcript = plan.transcript;
    if (plan.total + card.length + (transcript?.length ?? 0) >
        figureArchiveLimit) {
      throw StateError(_archiveTooLarge);
    }
    if (transcript != null) {
      zip.add(ArchiveFile.bytes(figureTranscriptName, transcript));
    }
    zip.add(ArchiveFile.bytes(figureCardName, card));
    zip.endEncode();
    out.closeSync();
    return out.length;
  } catch (_) {
    // The failure above is what the owner reads. closeSync closes the handle
    // even when its final flush throws (archive's OutputFileStream.closeSync),
    // so a second disk error here is dropped and the handle is still released
    // for withExportStage to delete the stage.
    try {
      out.closeSync();
    } on FileSystemException {
      // Reported through the failure rethrown below.
    }
    rethrow;
  }
}

// The format an album file's leading bytes identify, as the extension that
// opens it. Each of these formats is compressed already.
String? _format(Uint8List body) {
  bool starts(List<int> magic, [int at = 0]) =>
      body.length >= at + magic.length &&
      Iterable<int>.generate(
        magic.length,
      ).every((i) => body[at + i] == magic[i]);
  if (starts([0x89, 0x50, 0x4e, 0x47])) return '.png';
  if (starts([0xff, 0xd8, 0xff])) return '.jpg';
  if (starts(ascii.encode('GIF8'))) return '.gif';
  if (starts(ascii.encode('RIFF')) && starts(ascii.encode('WEBP'), 8)) {
    return '.webp';
  }
  if (starts(ascii.encode('ftyp'), 4)) {
    return starts(ascii.encode('avif'), 8) ? '.avif' : '.heic';
  }
  if (starts(ascii.encode('%PDF'))) return '.pdf';
  return null;
}

// An album file is named by its position, with the extension its contents
// call for so the extracted file opens: the format from its leading bytes
// ([_format]), else the extension of its album name, else .txt for Keep's
// text records.
String _named(String kind, String name) {
  final named = RegExp(r'\.([A-Za-z0-9]{1,8})$').firstMatch(name);
  if (named != null) return '.${named[1]!.toLowerCase()}';
  return kind == 'photo' ? '.bin' : '.txt';
}

typedef CardAsset = ({
  String kind,
  String name,
  Uint8List bytes,
  bool portrait,
});

// This decoded representation is the boundary between untrusted file contents
// and the vault transaction. Validation/preview must describe the same material
// Save inserts; do not reopen the chosen path on confirmation because the file
// could have changed. The generated vault/asset IDs belong to the destination,
// not the source archive, so importing a card does not take over another Figure.
class EditableFigure {
  final Map<String, Object?> fields;
  final List<CardAsset> assets;
  final Map<String, ModelSettings> models;
  const EditableFigure(this.fields, this.assets, this.models);
  String get name => fields['name'] as String;
  String get soul => fields['soul'] as String;

  static Future<EditableFigure> read(String path) => compute(_readCard, path);

  // Preview and save share the decoded archive. Nothing is written until the
  // destination name and the role overrides can commit with all its assets.
  Future<String> insert(SqliteWriteContext tx, String name) async {
    final id = randomId();
    await Figure.insertFields(tx, {...fields, 'id': id, 'name': name});
    for (final entry in models.entries) {
      await entry.value.save(
        tx,
        id,
        role: ModelRole.values.firstWhere((r) => r.card == entry.key),
      );
    }
    for (final asset in assets) {
      final assetId = randomId();
      await tx.execute('INSERT INTO assets VALUES(?,?,?,?,?)', [
        assetId,
        id,
        asset.kind,
        asset.name,
        asset.bytes,
      ]);
      if (asset.portrait) {
        await tx.execute('UPDATE figures SET portrait=? WHERE id=?', [
          assetId,
          id,
        ]);
      }
    }
    return id;
  }
}

EditableFigure _readCard(String path) {
  final input = InputFileStream(path);
  try {
    if (input.length > figureArchiveLimit) {
      throw const FormatException('Figure archives can contain up to 512 MiB.');
    }
    final entries = <String, ZipFileHeader>{};
    final paths = <String>{};
    var size = 0;
    // Inspect the central directory before materializing any image. Enforce
    // a total expansion bound and normalize path aliases once for the archive.
    // A zip64 size can read as negative. The library rejects that only for
    // an entry it opens, and directories and the transcript are never
    // opened, so one such entry would cancel the bound for every other.
    for (final h in ZipDirectory().headers(input, verify: true)) {
      size += h.uncompressedSize;
      final name = h.filename.replaceAll('\\', '/');
      final parts = name.split('/');
      if (h.uncompressedSize < 0 ||
          h.compressedSize < 0 ||
          size > figureArchiveLimit ||
          entries.length >= _entryCountLimit ||
          name.startsWith('/') ||
          name.contains(':') ||
          parts.contains('..') ||
          parts.contains('.') ||
          !paths.add(name.toLowerCase()) ||
          (h.externalFileAttributes >> 16) & 0xf000 == 0xa000) {
        throw const FormatException(
          'Figure ZIP contains an unsafe, repeated or oversized entry.',
        );
      }
      entries[name] = h;
    }
    final yamlCard = entries[figureCardName];
    final jsonCard = entries[legacyFigureCardName];
    if (yamlCard != null && jsonCard != null) {
      throw const FormatException(
        'This ZIP holds two Figure cards. Keep only Keep Figure.yaml.',
      );
    }
    final card = yamlCard ?? jsonCard;
    if (card == null) {
      throw const FormatException(
        'This ZIP has no Keep Figure card at its top level. If you edited an '
        'export, compress its files, not the folder that holds them.',
      );
    }
    final cardName = yamlCard != null ? figureCardName : legacyFigureCardName;
    Uint8List read(ZipFileHeader h, int limit) {
      if (h.uncompressedSize > limit) {
        throw const FormatException('An entry exceeds the supported size.');
      }
      // With verify alone, archive returns an entry whose checksum is wrong.
      final entry = h.file!
        ..verify = true
        ..throwOnError = true;
      // archive stops inflating at the entry's size. A central size of zero
      // makes it take that size from the end of the entry instead, which none
      // of the bounds here have seen.
      if (entry.uncompressedSize != h.uncompressedSize) {
        throw FormatException('Incorrect size for “${h.filename}”.');
      }
      return entry.getStream().toUint8List();
    }

    final cardBytes = read(card, _cardLimit);
    final String source;
    try {
      source = utf8.decode(cardBytes);
    } on FormatException {
      throw FormatException(
        '$cardName is not UTF-8 text. Save it as UTF-8 and compress the files '
        'again.',
      );
    }
    final parsed = yamlCard != null
        ? readFigureCard(source)
        : readLegacyFigureCard(jsonDecode(source));
    final name = parsed.text['name'], soul = parsed.text['soul'];
    if (name == null || name.trim().isEmpty || soul == null) {
      throw const FormatException(
        'The card needs a name and a Story (its “soul” field).',
      );
    }
    final fields = Figure(id: '', name: name, soul: soul).fields;
    for (final key in fields.keys) {
      if (!_cardIdentity.contains(key) && parsed.text[key] != null) {
        fields[key] = parsed.text[key];
      }
    }
    // The YAML reader checks this by line. An older JSON card arrives here.
    if (!const {'', 'male', 'female'}.contains(fields['sex'])) {
      throw const FormatException(
        'The card’s "sex" needs "male", "female" or "".',
      );
    }
    ReplyRules(fields['replyRules'] as String);
    matchingLore(fields['lore'] as String, '').toList();
    final models = <String, ModelSettings>{};
    final supporting = <CardAsset>[];
    void retain(String name, String body) => supporting.add((
      kind: 'Figure source',
      name: name,
      bytes: utf8.encode(body),
      portrait: false,
    ));
    // Older writers carried an extra authored identity in the card itself.
    if (parsed.portrayal case final text?
        when text.isNotEmpty && text != soul) {
      retain('portrayal', text);
    }
    for (final role in [for (final r in ModelRole.values) r.card]) {
      if (parsed.models[role] == null) continue;
      final model = ModelSettings.from(parsed.models[role]);
      final temperature = model.temperature;
      if (temperature != null && !(temperature >= 0 && temperature <= 2)) {
        throw const FormatException('Temperature must be between 0 and 2.');
      }
      if (model.endpoint.isEmpty) {
        // A reviewed card can carry the choice of model without giving the
        // recipient a connection to the author's device.
        retain(
          'Imported model selection',
          jsonEncode({...model.fields, ...privateConnection}),
        );
        continue;
      }
      if (!isProviderRef(model.endpoint) ||
          model.model.isEmpty ||
          model.budget <= 0 ||
          model.capacity <= model.budget) {
        throw const FormatException('The card has an invalid model choice.');
      }
      models[role] = model;
    }
    final files = <String, CardAsset>{};
    var portraits = 0;
    for (final asset in parsed.photos) {
      final key = asset.file;
      final h = entries[key];
      if (h == null || key == cardName || files.containsKey(key)) {
        throw FormatException(
          'The card lists “$key”, which is missing from the ZIP or listed twice.',
        );
      }
      // Listing the transcript as an album file would bring a conversation
      // in as a source document.
      if (key == figureTranscriptName) {
        throw const FormatException(
          'The card lists the conversation transcript as an album file. '
          'Remove that entry from Keep Figure.yaml.',
        );
      }
      if (!const {
            'photo',
            'Original document',
            'Figure source',
            'legacy record',
          }.contains(asset.kind) ||
          (asset.portrait && asset.kind != 'photo') ||
          (asset.portrait && ++portraits > 1)) {
        throw FormatException(
          '“$key” has an unknown kind, or more than one photo is the portrait.',
        );
      }
      files[key] = (
        kind: asset.kind,
        name: asset.name,
        bytes: read(h, figureEntryLimit),
        portrait: asset.portrait,
      );
    }
    // The transcript is the one unlisted file allowed. It is bounded with
    // the other entries above and never opened.
    final extra = entries.keys
        .where(
          (k) =>
              !k.endsWith('/') &&
              k != cardName &&
              k != figureTranscriptName &&
              !files.containsKey(k),
        )
        .firstOrNull;
    if (extra != null) {
      throw FormatException(
        'The ZIP holds “$extra”, which the card does not list. Delete it from '
        'the ZIP, or list it under “photos” in the card.',
      );
    }
    return EditableFigure(fields, [...files.values, ...supporting], models);
  } on TypeError {
    throw const FormatException(
      'The card contains an invalid field. Export the Figure again.',
    );
  } on ArchiveException {
    throw const FormatException(
      'This ZIP is damaged. Export the Figure again.',
    );
  } finally {
    input.closeSync();
  }
}

// A staged export is a plaintext Figure ZIP, with its album and perhaps its
// transcript, or an encrypted backup. Each one lives in keep-stage/<id>/ in
// [_stageParent] while its operation holds keep-stage/<id>.lock. A process
// kill skips the cleanup in [withExportStage], so each start runs
// [removeInterruptedExports], which removes every stage whose lock is free.
// Another Keep window's export holds its lock and keeps its stage.
const _stageFolder = 'keep-stage';
// Every account on an Ubuntu PC shares /tmp. Another account could read a
// stage there, and its own export or start would fail on a folder it may
// neither write to nor clear. The cache folder belongs to one account.
Future<Directory> _stageParent() =>
    Platform.isLinux ? getApplicationCacheDirectory() : getTemporaryDirectory();
final _stageLock = RegExp(r'^([a-f0-9]{32})\.lock$');
// RC 1.2 staged beside everything else, under these names.
final _unlockedStage = RegExp(
  r'^(export-[a-f0-9]{32}|keep-[a-f0-9]{10}\.keepvault(-journal|-wal|-shm)?)$',
);
// Stages this isolate owns. On Android and Ubuntu a file lock belongs to the
// process: probing it through a second handle succeeds, and closing that
// handle releases the owner's lock. removeInterruptedExports skips these, or
// it would delete an export in progress here.
final _stages = <String>{};

/// Runs [use] with a fresh file called [name] in its own stage, and deletes
/// the stage when [use] ends, whatever the outcome.
Future<T> withExportStage<T>(
  String name,
  Future<T> Function(File staged) use,
) async {
  final root = '${(await _stageParent()).path}/$_stageFolder';
  final id = randomId();
  final folder = Directory('$root/$id');
  final lockFile = File('$root/$id.lock');
  await Directory(root).create(recursive: true);
  _stages.add(id);
  try {
    final lock = await lockFile.open(mode: FileMode.append);
    (Object, StackTrace)? failed;
    try {
      await lock.lock();
      await folder.create();
      return await use(File('${folder.path}/$name'));
    } catch (error, trace) {
      failed = (error, trace);
      rethrow;
    } finally {
      // The sweep finds a stage only through its lock file, so the lock file
      // outlives the folder: a folder that fails to delete keeps it, and the
      // next start removes both.
      try {
        try {
          if (await folder.exists()) await folder.delete(recursive: true);
        } finally {
          await lock.close();
        }
        if (await lockFile.exists()) await lockFile.delete();
      } catch (cleanup) {
        // An error thrown here would replace the export's own failure, the
        // one the owner needs to act on, such as a full disk at Save As.
        if (failed == null) rethrow;
        Error.throwWithStackTrace(
          ExportStageFailure(failed.$1, cleanup),
          failed.$2,
        );
      }
    }
  } finally {
    _stages.remove(id);
  }
}

/// An export that failed and then could not remove its stage. The message
/// names the export's failure first. What is left of the stage keeps its
/// lock file, so [removeInterruptedExports] removes it at the next start.
class ExportStageFailure extends StateError {
  final Object error;
  final Object cleanup;
  ExportStageFailure(this.error, this.cleanup)
    : super(
        '${failureText(error)}\n\nKeep could not remove the temporary copy '
        'of this export (${failureText(cleanup)}). Keep removes it the next '
        'time it starts.',
      );
}

/// Removes the stages an interrupted export left behind.
Future<void> removeInterruptedExports() async {
  final parent = await _stageParent();
  String name(FileSystemEntity e) =>
      e.uri.pathSegments.where((s) => s.isNotEmpty).last;
  for (final entry in await parent.list(followLinks: false).toList()) {
    if (entry is File && _unlockedStage.hasMatch(name(entry))) {
      await entry.delete();
    }
  }
  final root = Directory('${parent.path}/$_stageFolder');
  if (!await root.exists()) return;
  for (final entry in await root.list(followLinks: false).toList()) {
    final id = _stageLock.firstMatch(name(entry))?.group(1);
    if (entry is! File || id == null || _stages.contains(id)) continue;
    final lock = await entry.open(mode: FileMode.append);
    try {
      try {
        await lock.lock();
      } on FileSystemException catch (e) {
        // Any other failure says nothing about who holds the stage. It stops
        // the start with its cause (main.dart openVault).
        if (!lockHeldElsewhere(e)) rethrow;
        continue;
      }
      final folder = Directory('${root.path}/$id');
      if (await folder.exists()) await folder.delete(recursive: true);
    } finally {
      await lock.close();
    }
    // Reached only once the folder is gone, as in [withExportStage].
    if (await entry.exists()) await entry.delete();
  }
}

// Stages in-memory export bytes for [saveStagedExport]. Returns false when the
// owner cancels the destination picker.
Future<bool> saveExport(Uint8List bytes, String filename, XTypeGroup type) =>
    withExportStage('export', (staged) async {
      await staged.writeAsBytes(bytes);
      return saveStagedExport(staged, filename, type);
    });

// Staged exports use Android's document saver or the desktop Save As dialog.
// The caller deletes the staged file. On desktop we verify the copy against
// the staged file's hash. Encrypted desktop backups bypass this picker:
// saveBackupBeside in backup.dart writes and verifies a temporary file beside
// the chosen destination before renaming it. Returns false on cancellation.
// Picker cancellation is not a successful export. Preserve that distinction
// for each caller and keep the stage alive until the destination operation
// completes. The native Save As flow is also where the file type is chosen;
// neither returning a suggested path nor staging bytes establishes delivery.
Future<bool> saveStagedExport(
  File staged,
  String filename,
  XTypeGroup type,
) async {
  if (Platform.isAndroid) {
    return await FlutterFileDialog.saveFile(
          params: SaveFileDialogParams(
            sourceFilePath: staged.path,
            fileName: filename,
          ),
        ) !=
        null;
  }
  final where = await getSaveLocation(
    suggestedName: filename,
    acceptedTypeGroups: [type],
  );
  if (where == null) return false;
  await publishDesktopExport(staged, File(where.path));
  return true;
}

/// The selected name may already hold the owner's only good backup. Copy
/// and verify beside it, then publish with one same-volume rename. Disk-full
/// and sharing errors can occur at different stages. Until rename succeeds
/// the old destination remains readable. A process kill can leave the
/// unpublished sibling behind.
Future<void> publishDesktopExport(File staged, File destination) async {
  final sibling = File('${destination.parent.path}/.keep-${randomId(8)}.tmp');
  await sibling.create(exclusive: true);
  try {
    await staged.copy(sibling.path);
    if (!await _sameContents(sibling.path, staged.path)) {
      throw StateError('The saved file failed verification.');
    }
    // The hash above reads the cache. Put the copy on disk before the rename
    // replaces the previous file, or a power loss can keep the new name with
    // unwritten contents.
    final written = await sibling.open(mode: FileMode.append);
    try {
      await written.flush();
    } finally {
      await written.close();
    }
    await sibling.rename(destination.path);
  } finally {
    if (await sibling.exists()) await sibling.delete();
  }
}

// A backup can be gigabytes. Hash both copies off the interface isolate.
Future<bool> _sameContents(String a, String b) => Isolate.run(
  () async =>
      await sha256.bind(File(a).openRead()).first ==
      await sha256.bind(File(b).openRead()).first,
);

/// Returns false when the owner cancels the destination picker.
Future<bool> shareFigure(Vault v, Figure f, {bool transcript = false}) {
  final filename =
      '${f.name.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')}.zip';
  return withExportStage('export', (staged) async {
    await writeFigure(v, f, staged, transcript: transcript);
    return saveStagedExport(
      staged,
      filename,
      const XTypeGroup(
        label: 'Keep Figure archive (*.zip)',
        extensions: ['zip'],
      ),
    );
  });
}
