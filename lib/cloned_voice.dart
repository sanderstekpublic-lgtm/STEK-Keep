import 'blackflag.dart';
import 'dart:async';
import 'dart:ffi' show AllocatorAlloc, Int32, Int32Pointer, Pointer;
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show min;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart' show calloc;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;
import 'vault.dart';

const _pack = 'sherpa-onnx-pocket-tts-int8-2026-01-26';
const _referenceSeconds = 20;
const _download =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/$_pack.tar.bz2';
// The upstream repack changed its archive hash. All seven model files match Keep's original Pocket TTS inputs.
const _digest =
    'f4da7c7bd465f7b91e89191487fe90504396a51d6f0bcf94d0787633e2657293';
Future<Directory> pocketDirectory() async =>
    Directory('${(await getApplicationSupportDirectory()).path}/$_pack');

// Model staging and spoken audio live in working directories that a killed
// Keep leaves behind. The owner holds an exclusive lock on the directory's
// .lock for as long as it uses it, so a sweep removes exactly those whose
// owner is gone and leaves another running Keep's alone. POSIX record locks
// never exclude the process holding them, so this process's own directories
// are also named in _claimed. Sweeps, claims and releases run one at a time.
// The owner writes one byte into .lock once it holds it. Only that armed,
// unheld lock marks a directory as abandoned: one without a lock, or with an
// empty one, is still being claimed by a running Keep (or staged by RC 1.2,
// which used no lock) and stays.
final _claimed = <String>{};
Future<void> _directoryWork = Future.value();
Future<T> _serially<T>(Future<T> Function() work) {
  final result = _directoryWork.then((_) => work());
  _directoryWork = result.then((_) {}, onError: (Object _) {});
  return result;
}

String _entryName(FileSystemEntity entry) =>
    entry.path.split(RegExp(r'[\\/]')).last;

/// Removes each [prefix]* entry of [parent] that no running Keep owns.
/// A plain file is removed only under RC 1.2's spoken-audio name, [prefix]
/// plus 16 hex digits and .wav or .mp3, which RC 1.2 wrote straight into the
/// temp folder: the temp folder is shared, so any other [prefix]* file
/// belongs to some other program and stays. One still open in a running Keep
/// cannot be deleted on Windows and is left for the next sweep.
Future<void> sweepAbandoned(Directory parent, String prefix) =>
    _serially(() => _sweep(parent, prefix));

Future<void> _sweep(Directory parent, String prefix) async {
  if (!await parent.exists()) return;
  final legacyAudio = RegExp(
    '^${RegExp.escape(prefix)}[0-9a-f]{16}\\.(wav|mp3)\$',
  );
  await for (final entry in parent.list(followLinks: false)) {
    final name = _entryName(entry);
    if (!name.startsWith(prefix) || _claimed.contains(name)) continue;
    try {
      if (entry is File) {
        if (legacyAudio.hasMatch(name)) await entry.delete();
      } else if (entry is Directory) {
        // Opened for reading, so a missing lock is never created. A shared
        // lock is enough to see that no owner holds the exclusive one.
        final lock = await File('${entry.path}/.lock').open();
        final bool abandoned;
        try {
          await lock.lock(FileLock.shared);
          abandoned = await lock.length() > 0;
        } finally {
          // Windows cannot delete an open file, so the lock goes first. No
          // one can claim the folder in between: a claim makes a new name.
          await lock.close();
        }
        if (abandoned) await entry.delete(recursive: true);
      }
    } on FileSystemException {
      // No lock yet, locked by a running Keep, in use, or another account's.
    }
  }
}

/// A working directory this process owns until [release]. createTemp makes
/// it with mode 0700 on POSIX, so other accounts cannot read it.
final class ClaimedDirectory {
  final Directory dir;
  final RandomAccessFile _lock;
  ClaimedDirectory._(this.dir, this._lock);

  /// Removes abandoned [prefix]* siblings, then creates and locks a new one.
  static Future<ClaimedDirectory> claim(Directory parent, String prefix) =>
      _serially(() async {
        await _sweep(parent, prefix);
        final dir = await parent.createTemp(prefix);
        _claimed.add(_entryName(dir));
        RandomAccessFile? lock;
        try {
          lock = await File('${dir.path}/.lock').open(mode: FileMode.write);
          // Waits out another Keep's sweep, which holds a shared lock for a
          // moment while it looks at this directory.
          await lock.lock(FileLock.blockingExclusive);
          await lock.writeByte(1);
          return ClaimedDirectory._(dir, lock);
        } catch (_) {
          await lock?.close();
          _claimed.remove(_entryName(dir));
          await dir.delete(recursive: true);
          rethrow;
        }
      });

  /// Deletes the directory and everything in it.
  Future<void> release() => _serially(() async {
    await _lock.close();
    _claimed.remove(_entryName(dir));
    await dir.delete(recursive: true);
  });
}

/// Removes what an install that Keep did not live to finish left behind. The
/// start awaits this, so it does not queue behind a voice's own folders. A
/// folder still being claimed has no armed lock, and the sweep passes it by.
Future<void> sweepInstalls() async =>
    _sweep(await getApplicationSupportDirectory(), _installing);
const _installing = 'model-install-';

// 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
// You were not consulted on if thorough deletion was okay with you.
/// Deletes an installed voice or dictation model, with any unfinished copy.
Future<void> removeModel(Directory model) async {
  await model.delete(recursive: true);
  await sweepInstalls();
}

final _installs = <String, Future<void>>{};

/// Voice and dictation consider the final directory ready as soon as it exists.
/// [fill] must verify all digests in staging before returning a directory
/// to rename on the same volume. Concurrent callers share the in-process
/// operation. Removing its future on failure lets the owner retry setup.
/// Staging is claimed, so the next install removes what a killed one left.
/// It holds a .lock beside what [fill] writes.
Future<void> installModel(
  Directory dest,
  Future<Directory> Function(HttpClient client, String staging) fill,
) => _installs[dest.path] ??=
    () async {
      if (await dest.exists()) return;
      final staging = await ClaimedDirectory.claim(dest.parent, _installing);
      final client = privateClient()
        ..connectionTimeout = const Duration(seconds: 25);
      try {
        final verified = await fill(client, staging.dir.path);
        // Two Keep processes can finish installing into the same cache. The
        // verified directory's rename elects the winner. A failed rename with no
        // published destination still needs to reach the owner.
        try {
          await verified.rename(dest.path);
        } on FileSystemException {
          if (!await dest.exists()) rethrow;
        }
      } finally {
        client.close(force: true);
        await staging.release();
      }
    }().whenComplete(() {
      _installs.remove(dest.path);
    });

/// Bytes of the file so far, and its size: -1 when the server states none.
typedef DownloadProgress = void Function(int received, int total);

/// A [DownloadProgress] for the screen, such as '41 of 98 MB'.
String downloaded(int received, int total) => total < 0
    ? '${received ~/ 1000000} MB'
    : '${received ~/ 1000000} of ${(total / 1000000).ceil()} MB';

Future<void> downloadModelFile(
  HttpClient client,
  Uri uri,
  File output,
  String label, [
  DownloadProgress? progress,
]) async {
  final res = await publicDownload(client, uri);
  if (res.statusCode != 200) {
    throw StateError('$label download returned HTTP ${res.statusCode}.');
  }
  var received = 0;
  await res
      .timeout(const Duration(minutes: 2))
      .map((part) {
        received += part.length;
        progress?.call(received, res.contentLength);
        return part;
      })
      .pipe(output.openWrite());
}

// Hash on a worker: a model file can be several hundred megabytes.
Future<String> fileDigest(File file) => Isolate.run(
  () async => (await sha256.bind(file.openRead()).first).toString(),
);

// Mono signed 16-bit PCM as the normalized samples both Sherpa models read.
Float32List pcmSamples(Uint8List pcm) {
  final data = ByteData.sublistView(pcm);
  final samples = Float32List(pcm.length ~/ 2);
  for (var i = 0; i < samples.length; i++) {
    samples[i] = data.getInt16(i * 2, Endian.little) / 32768;
  }
  return samples;
}

// The inverse of pcmSamples, for the first [count] samples. All supported
// platforms are little-endian, the byte order of WAV and of the stored PCM.
Uint8List _pcm16(Float32List samples, int count) {
  final pcm = Int16List(count);
  for (var i = 0; i < count; i++) {
    pcm[i] = (samples[i] * 32768).round().clamp(-32768, 32767);
  }
  return pcm.buffer.asUint8List();
}

/// The file name of the reviewed Pocket TTS package, as upstream publishes it.
const pocketPackage = '$_pack.tar.bz2';

/// Installs Pocket TTS from the reviewed package. Keep downloads it, or takes
/// [existing], a copy the owner already holds, so setup does not depend on
/// upstream still serving the file. Either way only the package with the
/// reviewed SHA-256 is unpacked. The check runs on Keep's own copy in staging,
/// so the bytes that were checked are the bytes that are unpacked.
Future<void> installPocketVoice([
  String? existing,
  DownloadProgress? progress,
]) async => installModel(await pocketDirectory(), (client, staging) async {
  final archive = '$staging/model.tar.bz2';
  if (existing != null) {
    await File(existing).copy(archive);
  } else {
    await downloadModelFile(
      client,
      Uri.parse(_download),
      File(archive),
      'Voice',
      progress,
    );
  }
  if (await fileDigest(File(archive)) != _digest) {
    throw FormatException(
      existing != null
          ? 'That file is not the reviewed Pocket TTS package, $pocketPackage.'
          : 'The downloaded voice model differs from the reviewed package.',
    );
  }
  // Streams the verified archive without an intermediate tar file.
  await Isolate.run(
    () => extractFileToDisk(archive, '$staging/ready', verify: true),
  );
  return Directory('$staging/ready/$_pack');
});

// The reference sample is Figure material, not an installation's model cache.
// Save the selected bytes so playback, backup and sync do not depend on the
// original user-selected path remaining available. Model runtime files are
// device setup, separately installed and not a portable Figure asset.
class VoiceSample {
  final int rate;
  final Uint8List pcm;
  const VoiceSample(this.rate, this.pcm);
  static Future<VoiceSample> fromWav(String path) => Isolate.run(() {
    sherpa.initBindings();
    final wav = sherpa.readWave(path);
    final rate = wav.sampleRate;
    // What sherpa returns for a file it cannot open or decode.
    if (wav.samples.isEmpty || rate <= 0) {
      throw const FormatException(
        'Keep could not read that WAV file. Save it as 16-bit PCM and choose it again.',
      );
    }
    if (rate < 8000 || rate > 48000 || wav.samples.length < rate * 3) {
      throw const FormatException(
        'Choose a WAV with at least three seconds of speech, sampled at 8–48 kHz.',
      );
    }
    return VoiceSample(
      rate,
      _pcm16(wav.samples, min(wav.samples.length, _referenceSeconds * rate)),
    );
  });
  static VoiceSample? fromRow(Map<String, Object?>? row) {
    if (row == null || row['body'] == null) return null;
    return VoiceSample(
      int.parse((row['name'] as String).split(' ').first),
      row['body'] as Uint8List,
    );
  }

  Future<void> save(Vault vault, String figure) => vault.db.writeTransaction((
    tx,
  ) async {
    // One deterministic record per Figure. Concurrent replacements on two
    // devices arbitrate as one synced row by (revision, writer) instead of
    // independent insert/delete pairs that can leave zero or two samples.
    await tx.execute(
      "DELETE FROM assets WHERE figure=? AND kind='voice sample' AND id!=?",
      [figure, 'voice-$figure'],
    );
    // Going back to a saved sample writes the same bytes. Without the
    // condition a paired vault would send the whole recording again.
    await tx.execute(
      'INSERT INTO assets VALUES(?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,body=excluded.body WHERE name!=excluded.name OR body!=excluded.body',
      ['voice-$figure', figure, 'voice sample', '$rate Hz PCM', pcm],
    );
    // The saved sample becomes the active voice in the same transaction;
    // a leftover system/cloud preference must not shadow it.
    await tx.execute('DELETE FROM preferences WHERE key=?', ['voice.$figure']);
    await Vault.answered(tx, 'voice.$figure');
  });
}

// Restored and synced samples can bypass the WAV importer.
void _checkSample(VoiceSample clip) {
  if (clip.rate < 8000 ||
      clip.rate > 48000 ||
      clip.pcm.isEmpty ||
      clip.pcm.length.isOdd ||
      clip.pcm.length > 2 * clip.rate * _referenceSeconds) {
    throw const FormatException('Invalid voice sample. Choose a new WAV file.');
  }
}

// One engine call per sentence or line, so Stop waits at most for the
// sentence in progress even where the engine reports no progress inside it.
// Pocket TTS chunks its input the same way. The full stop of a title such as
// Dr. ends no sentence.
final _sentence = RegExp(
  r'[^\n]+?(?:(?<!\b(?:Mr|Mrs|Ms|Dr|Prof|St))[.!?…]+["”’)\]]*(?=\s)|$)',
  multiLine: true,
);
// A line such as '...' has nothing to say, and the engine may answer it with
// no audio, which would end the reading there.
final _speakable = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// The sentences of [text] as Pocket TTS speaks them, one engine call each.
/// A reply arrives as figure_reply.dart spokenReply makes it: every
/// paragraph and list item on its own line, joined by a single '\n'. No
/// pause is added at a join. RC 1.2's single call left none longer than
/// these pieces do at line joins.
/// The 1.9 s silence it made inside the bench's paragraph reply also comes
/// with no line break in the text, so it is the engine's, not pacing.
List<String> clonePieces(String text) => [
  for (final match in _sentence.allMatches(text))
    if (match[0]!.trim() case final sentence when _speakable.hasMatch(sentence))
      sentence,
];

/// Sentence [sentence] of [of] as 16-bit mono PCM. [rate] is that of the
/// reading's earlier sentences, 0 for the first. sherpa's generateWithConfig
/// returns no samples and rate 0 when the native call fails, so a sentence
/// without audio is an error that names it, never a silent gap or a 0 Hz
/// file.
@visibleForTesting
Uint8List clonePiece(
  sherpa.GeneratedAudio audio, {
  required int sentence,
  required int of,
  int rate = 0,
}) {
  if (audio.samples.isEmpty || audio.sampleRate <= 0) {
    throw StateError(
      'The local voice engine produced no audio for sentence $sentence of $of.',
    );
  }
  if (rate != 0 && audio.sampleRate != rate) {
    throw StateError(
      'The local voice engine changed its sample rate at sentence $sentence of $of.',
    );
  }
  return _pcm16(audio.samples, audio.samples.length);
}

// A mono 16-bit WAV of [pieces] at [rate], made in memory so that Windows
// and Android play a reading without its prose touching disk.
Uint8List _wav(List<Uint8List> pieces, int rate) {
  final length = pieces.fold(0, (n, piece) => n + piece.length);
  final wav = Uint8List(44 + length);
  final header = ByteData.sublistView(wav, 0, 44);
  void tag(int at, String name) => wav.setAll(at, name.codeUnits);
  tag(0, 'RIFF');
  header.setUint32(4, 36 + length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  header
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little) // PCM
    ..setUint16(22, 1, Endian.little) // mono
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little);
  tag(36, 'data');
  header.setUint32(40, length, Endian.little);
  var at = 44;
  for (final piece in pieces) {
    wav.setAll(at, piece);
    at += piece.length;
  }
  return wav;
}

sherpa.OfflineTtsConfig _pocketConfig(String root) => sherpa.OfflineTtsConfig(
  model: sherpa.OfflineTtsModelConfig(
    numThreads: 2,
    pocket: sherpa.OfflineTtsPocketModelConfig(
      lmFlow: '$root/lm_flow.int8.onnx',
      lmMain: '$root/lm_main.int8.onnx',
      encoder: '$root/encoder.onnx',
      decoder: '$root/decoder.int8.onnx',
      textConditioner: '$root/text_conditioner.onnx',
      vocabJson: '$root/vocab.json',
      tokenScoresJson: '$root/token_scores.json',
    ),
  ),
);

final class _Request {
  final int id, rate;
  final List<String> pieces;
  // The sample's PCM, sent only when the voice differs from the one the
  // worker already holds.
  final Uint8List? reference;
  const _Request(this.id, this.pieces, this.rate, this.reference);
}

sherpa.OfflineTts? _loadPocket(SendPort reply, String root) {
  try {
    sherpa.initBindings();
    return sherpa.OfflineTts(_pocketConfig(root));
  } catch (error) {
    reply.send('Pocket TTS could not load its model. $error');
    return null;
  }
}

// The worker isolate: one engine, one request at a time. It replies with
// (id, piece, rate) per sentence and (id, failure or null) at the end of a
// request. A port message cannot reach it while it is inside the engine, so
// Stop arrives through the flag at [start].$3: every request whose id is at
// most its value is cancelled. A null message unloads the engine.
void _pocketMain((SendPort, String, int) start) {
  final (reply, root, address) = start;
  final stop = Pointer<Int32>.fromAddress(address);
  final tts = _loadPocket(reply, root);
  if (tts == null) return;
  sherpa.OfflineTtsGenerationConfig? voice;
  final inbox = RawReceivePort();
  inbox.handler = (Object? message) {
    if (message is! _Request) {
      // Free before exit: Isolate.exit skips finally blocks and sherpa has
      // no finalizer, so an engine not freed here stays for the process's
      // lifetime.
      tts.free();
      inbox.close();
      Isolate.exit();
    }
    final request = message;
    bool stopped() => stop.value >= request.id;
    try {
      if (request.reference case final pcm?) {
        // The engine keeps the voice embedding of this reference in its
        // cache, so later readings with the same sample skip encoding it.
        voice = sherpa.OfflineTtsGenerationConfig(
          referenceAudio: pcmSamples(pcm),
          referenceSampleRate: request.rate,
          numSteps: 10,
          silenceScale: 1.0,
          extra: const {
            'max_reference_audio_len': _referenceSeconds,
            'temperature': 0.7,
            'seed': 7,
          },
        );
      }
      final config = voice!;
      var rate = 0;
      for (final (i, text) in request.pieces.indexed) {
        if (stopped()) break;
        final audio = tts.generateWithConfig(
          text: text,
          config: config,
          // Returning 0 asks the engine to stop.
          onProgress: (_, _) => stopped() ? 0 : 1,
        );
        if (stopped()) break;
        final piece = clonePiece(
          audio,
          sentence: i + 1,
          of: request.pieces.length,
          rate: rate,
        );
        rate = audio.sampleRate;
        reply.send((request.id, piece, rate));
      }
      reply.send((request.id, null));
    } catch (error) {
      reply.send((request.id, error is StateError ? error.message : '$error'));
    }
  };
  reply.send(inbox.sendPort);
}

/// A reading on a [PocketWorker]. Its sentences arrive while earlier ones
/// play.
final class PocketReading {
  PocketReading._(this._session, this._id);
  final _Session _session;
  final int _id;
  final _ready = <Uint8List>[];
  var _rate = 0;
  var _ended = false;
  Object? _failure;
  Completer<void>? _wake;

  void _add(Uint8List piece, int rate) {
    if (_ended) return;
    _rate = rate;
    _ready.add(piece);
    _signal();
  }

  void _end([Object? failure]) {
    if (_ended) return;
    _ended = true;
    _failure = failure;
    _signal();
  }

  void _signal() {
    _wake?.complete();
    _wake = null;
  }

  /// Every sentence synthesized since the last call, as one WAV; waits for
  /// at least one, or with [whole] for the end of the reading. Null once the
  /// reading is over or stopped. A failure is thrown after the sentences
  /// before it have been returned, or at once with [whole].
  Future<Uint8List?> next({bool whole = false}) async {
    while (!_ended && (whole || _ready.isEmpty)) {
      await (_wake ??= Completer<void>()).future;
    }
    if (_failure case final failure? when whole || _ready.isEmpty) {
      throw failure;
    }
    if (_ready.isEmpty) return null;
    final wav = _wav(_ready, _rate);
    _ready.clear();
    return wav;
  }

  /// Ends the reading. If its synthesis is still running, this stops every
  /// reading issued on the engine so far, later ones included.
  void close() {
    _ready.clear();
    if (!_ended) _session.cancelAll();
  }
}

// One worker isolate with its engine, from spawn to exit.
final class _Session {
  _Session(this._owner) {
    _port.handler = _receive;
    _ready.future.ignore();
    _sessions.add(this);
    unawaited(_spawn());
  }

  // Every session of this process, including those still unloading.
  static final _sessions = <_Session>{};

  final PocketWorker _owner;
  final _port = RawReceivePort();
  // Stop's signal to the worker (see _pocketMain). It is freed only after
  // the isolate has exited, since the worker may read it until then.
  final Pointer<Int32> _flag = calloc<Int32>();
  final _ready = Completer<SendPort>();
  final _exited = Completer<void>();
  final _open = <int, PocketReading>{};
  var _issued = 0, _pending = 0, _unloading = false;
  (int, Uint8List)? _reference;
  // Every sample this engine has encoded: its embedding cache holds them all,
  // not only the latest. stored marks those read from the vault (see
  // Voice.forgetRemovedSamples), as opposed to an unsaved one being previewed.
  final _voices = <({VoiceSample clip, bool stored})>[];
  Completer<void>? _quiet;

  Future<void> _spawn() async {
    try {
      final model = await pocketDirectory();
      if (!await model.exists()) {
        throw StateError(
          'Set up Pocket TTS on this device first: Figure editor → Speech & audio → Speech voice.',
        );
      }
      // Leave before waiting as well: two sessions unloaded this early would
      // otherwise wait for each other forever.
      if (_unloading) return _finish();
      // At most one engine (about 550 MB) per process: an idle one, such as
      // that of a closing vault's Voice, is freed first, and one being freed
      // is waited for. Two stay only while both are reading.
      await Future.wait([
        for (final other in [..._sessions])
          if (!identical(other, this) &&
              (other._unloading || other._pending == 0))
            other.unload(),
      ]);
      // Unloaded while waiting: no engine is built for nothing.
      if (_unloading) return _finish();
      await Isolate.spawn(
        _pocketMain,
        (_port.sendPort, model.path, _flag.address),
        onExit: _port.sendPort,
        onError: _port.sendPort,
      );
      _owner.engineLoads++;
    } catch (error) {
      _fail(error);
      _finish();
    }
  }

  void _receive(Object? message) {
    switch (message) {
      case SendPort worker:
        _ready.complete(worker);
      case String failure:
        // The engine did not load; the isolate exits next.
        _fail(StateError(failure));
      case (int id, Uint8List piece, int rate):
        _open[id]?._add(piece, rate);
      case (int id, String? failure):
        _open.remove(id)?._end(failure == null ? null : StateError(failure));
        if (_pending > 0 && --_pending == 0) {
          _quiet?.complete();
          _quiet = null;
          if (!_unloading) _owner._rest(this);
        }
      case [final Object? error, _]:
        // An uncaught error in the worker; the isolate exits next.
        _fail(StateError('The local voice engine failed. $error'));
      case null:
        _fail(StateError('The local voice engine stopped unexpectedly.'));
        _finish();
    }
  }

  PocketReading read(VoiceSample clip, List<String> pieces, bool stored) {
    final reading = PocketReading._(this, ++_issued);
    _open[reading._id] = reading;
    _pending++;
    final known = _reference;
    final same =
        known != null && known.$1 == clip.rate && _samePcm(known.$2, clip.pcm);
    _reference = (clip.rate, clip.pcm);
    final at = _voices.indexWhere(
      (v) => v.clip.rate == clip.rate && _samePcm(v.clip.pcm, clip.pcm),
    );
    if (at < 0) {
      _voices.add((clip: clip, stored: stored));
    } else if (stored) {
      _voices[at] = (clip: _voices[at].clip, stored: true);
    }
    final request = _Request(
      reading._id,
      pieces,
      clip.rate,
      same ? null : clip.pcm,
    );
    _ready.future.then((worker) => worker.send(request), onError: (_) {});
    return reading;
  }

  // Cancels every request issued so far, sent or still waiting for the
  // engine to load. The readings end at once; the worker finishes the
  // sentence it is in on its own.
  void cancelAll() {
    if (!_exited.isCompleted) _flag.value = _issued;
    for (final reading in _open.values) {
      reading._end();
    }
    _open.clear();
  }

  Future<void> get settled =>
      _pending == 0 ? Future.value() : (_quiet ??= Completer<void>()).future;

  Future<void> unload() {
    if (!_unloading) {
      _unloading = true;
      if (identical(_owner._session, this)) _owner._forget();
      cancelAll();
      // By message, never Isolate.kill: a kill does not interrupt the engine
      // and skips the worker's free, which leaks the engine for the life of
      // the process. The worker reads the message once its sentence stops.
      _ready.future.then((worker) => worker.send(null), onError: (_) {});
    }
    return _exited.future;
  }

  void _fail(Object error) {
    if (identical(_owner._session, this)) _owner._forget();
    for (final reading in _open.values) {
      reading._end(error);
    }
    _open.clear();
    _pending = 0;
    _quiet?.complete();
    _quiet = null;
    if (!_ready.isCompleted) _ready.completeError(error);
  }

  // After the isolate's exit, or when it never started.
  void _finish() {
    if (_exited.isCompleted) return;
    // A session unloaded before its isolate started never answers its
    // requests, and Voice.settle may be waiting for them.
    _pending = 0;
    _quiet?.complete();
    _quiet = null;
    _port.close();
    calloc.free(_flag);
    _sessions.remove(this);
    _exited.complete();
  }
}

bool _samePcm(Uint8List a, Uint8List b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// One Pocket TTS engine on a worker isolate, reused by consecutive
/// readings with its voice-embedding cache, and freed after [idleTimeout]
/// without a reading. Spawn, model load and encoding the sample are paid
/// once per idle period instead of once per reading.
final class PocketWorker {
  PocketWorker({this.idleTimeout = const Duration(seconds: 90)});
  final Duration idleTimeout;
  _Session? _session;
  Timer? _idle;

  /// Engines this worker has built.
  @visibleForTesting
  int engineLoads = 0;

  /// Whether an engine is loaded or loading.
  @visibleForTesting
  bool get loaded => _session != null;

  /// Starts speaking [text] in the voice of [clip]. Readings on one worker
  /// are synthesized one after another; [PocketReading.close] ends each.
  /// [stored] says that [clip] is a sample in the vault.
  PocketReading read(VoiceSample clip, String text, {bool stored = false}) {
    _checkSample(clip);
    final pieces = clonePieces(text);
    if (pieces.isEmpty) {
      throw StateError('This text has no words to read.');
    }
    _idle?.cancel();
    _idle = null;
    return (_session ??= _Session(this)).read(clip, pieces, stored);
  }

  /// The vault samples the loaded engine has encoded.
  List<VoiceSample> get storedSamples => [
    for (final v
        in _session?._voices ?? const <({VoiceSample clip, bool stored})>[])
      if (v.stored) v.clip,
  ];

  /// Stops every reading on this worker. The engine stays loaded.
  void cancel() => _session?.cancelAll();

  /// Completes once the worker has stopped working on every reading issued
  /// so far, stopped ones included.
  Future<void> get settled => _session?.settled ?? Future.value();

  /// Stops every reading and frees the engine.
  Future<void> unload() => _session?.unload() ?? Future.value();

  void _rest(_Session session) {
    _idle?.cancel();
    _idle = Timer(idleTimeout, () {
      if (identical(_session, session)) unawaited(session.unload());
    });
  }

  void _forget() {
    _session = null;
    _idle?.cancel();
    _idle = null;
  }

  /// Frees every engine in the process, stopping readings that use one:
  /// before Pocket TTS is removed, and when a voice sample is replaced or
  /// removed, since an engine's cache and its worker hold what the sample
  /// produced.
  static Future<void> unloadAll() => Future.wait([
    for (final session in [..._Session._sessions]) session.unload(),
  ]);

  /// Frees every engine that no reading is using: dictation loads its own
  /// model (about 1 GB) and does not keep an idle Pocket TTS (about 550 MB)
  /// resident beside it.
  static Future<void> releaseIdle() => Future.wait([
    for (final session in [..._Session._sessions])
      if (session._pending == 0) session.unload(),
  ]);
}

/// The whole reading of [text] as one WAV file in [into], made on an engine
/// of its own that is freed afterwards. Uses the same sentences and pauses
/// as [PocketWorker].
Future<File> synthesizeClone(
  VoiceSample clip,
  String text, {
  required Directory into,
}) async {
  final worker = PocketWorker();
  final out = File('${into.path}/keep-voice-${randomId(8)}.wav');
  try {
    final wav = await worker.read(clip, text).next(whole: true);
    if (wav == null) {
      throw StateError('The local voice engine produced no playable audio.');
    }
    await out.writeAsBytes(wav);
    return out;
  } catch (_) {
    if (await out.exists()) await out.delete();
    rethrow;
  } finally {
    await worker.unload();
  }
}
