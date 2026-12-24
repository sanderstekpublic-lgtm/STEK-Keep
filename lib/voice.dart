import 'blackflag.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'provider_failure.dart';
import 'dart:convert';
import 'vault.dart';
import 'package:audioplayers/audioplayers.dart';
import 'cloned_voice.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';

const speechRates = <double>[.5, .75, .9, 1, 1.1, 1.25, 1.5, 2];
String speedLabel(double value) =>
    value == 1 ? 'Normal' : '${value == 2 ? "2" : value}×';
double localSpeed(String? value) {
  final rate = double.tryParse(value ?? '');
  return speechRates.contains(rate) ? rate! : 1;
}

// The label is shown, and it is also stored: it names the key's slot in secure
// storage and the service in every saved voice (CloudVoice.preference), which
// syncs. Changing one loses the key and breaks those voices.
enum SpeechService {
  google('Google Cloud'),
  xai('xAI');

  final String label;
  const SpeechService(this.label);
  String get credentialSlot => 'keep.speech.$label';
}

class CloudVoice {
  final SpeechService service;
  final String name, language;
  final double speed, pitch;
  const CloudVoice(
    this.service,
    this.name,
    this.language,
    this.speed,
    this.pitch,
  );

  factory CloudVoice.decode(String stored) {
    final data = jsonDecode(stored);
    if (data case {
      'service': String label,
      'voice': String name,
      'language': String language,
      'speed': num speed,
    }) {
      final service = SpeechService.values
          .where((s) => s.label == label)
          .firstOrNull;
      final pitch = data['pitch'] ?? 0;
      if (service != null &&
          pitch is num &&
          pitch >= -20 &&
          pitch <= 20 &&
          speed >= .7 &&
          speed <= 1.5 &&
          name.isNotEmpty &&
          language.isNotEmpty) {
        return CloudVoice(
          service,
          name,
          language,
          speed.toDouble(),
          pitch.toDouble(),
        );
      }
    }
    throw const FormatException(
      'Invalid saved cloud voice. Choose a voice again.',
    );
  }

  String get preference =>
      '@cloud:${jsonEncode({'service': service.label, 'voice': name, 'language': language, 'speed': speed, if (service == SpeechService.google && !name.contains('Chirp')) 'pitch': pitch})}';
}

/// The text of each cloud speech or system voice request. Google limits a
/// request's UTF-8 input bytes. Android refuses more than 4,000 characters,
/// which this many bytes never exceed.
/// Split the original string at a space or newline if possible,
/// otherwise between scalars. Decoding separate UTF-8 chunks would drop a
/// U+FEFF at the start of any piece.
Iterable<String> speechPieces(String prose, {int limit = 3900}) sync* {
  if (limit < 1) throw ArgumentError.value(limit, 'limit');
  // Even the longest UTF-8 encoding takes at most three bytes per UTF-16 unit.
  if (prose.length * 3 <= limit) {
    if (prose.isNotEmpty) yield prose;
    return;
  }
  for (var start = 0; start < prose.length;) {
    final runes = RuneIterator.at(prose, start);
    var bytes = 0, split = start, end = prose.length;
    while (runes.moveNext()) {
      final c = runes.current;
      bytes += c < 0x80
          ? 1
          : c < 0x800
          ? 2
          : c < 0x10000
          ? 3
          : 4;
      if (bytes > limit) {
        end = split > start ? split : runes.rawIndex;
        break;
      }
      if ((c == 32 || c == 10) && runes.rawIndex > start) {
        split = runes.rawIndex + 1;
      }
    }
    if (end == start) {
      throw ArgumentError.value(limit, 'limit', 'Too small for a character');
    }
    yield prose.substring(start, end);
    start = end;
  }
}

// A saved sample can coexist with a device or cloud override. One database
// snapshot decides what will play. The room reads an inactive PCM blob only
// when the editor needs to offer that sample again.
class FigureVoice {
  final String? system;
  final CloudVoice? cloud;
  final VoiceSample? sample;
  const FigureVoice({this.system, this.cloud, this.sample});

  static Future<FigureVoice> load(
    Vault vault,
    String id, {
    bool showSample = false,
  }) async {
    final row = await vault.db.get(
      '''SELECT p.value, a.name, a.body FROM (SELECT ? AS id) f
         LEFT JOIN preferences p ON p.key='voice.'||f.id
         LEFT JOIN assets a ON (p.value IS NULL OR ?) AND a.figure=f.id AND a.kind='voice sample'
         ORDER BY a.id='voice-'||f.id DESC LIMIT 1''',
      [id, showSample ? 1 : 0],
    );
    final String? value = row['value'];
    final sample = VoiceSample.fromRow(row);
    return value != null && value.startsWith('@cloud:')
        ? FigureVoice(
            cloud: CloudVoice.decode(value.substring(7)),
            sample: sample,
          )
        : FigureVoice(system: value, sample: sample);
  }

  String get systemLabel => cloud != null
      ? 'Choose a system voice'
      : system == null && sample != null
      ? 'Using saved sample'
      : system == null || system == '@system'
      ? 'Automatic'
      : system!;
}

// Room-owned playback coordinator. System, local clone and cloud synthesis
// differ in cost, latency, privacy and lifecycle, but share ordered playback.
// Stop advances a generation rather than just silencing the current player:
// synthesis or a credential read may finish after a Figure switch. Without
// that ownership check, an old room's voice can start again over the new room.
class Voice {
  Voice({this.sink}) {
    _swept.ignore();
  }

  /// Takes the place of the audio player for saved-sample readings and
  /// receives each WAV the player would get: flutter_tester has no audio
  /// plugin, so the native speech tests pass a silent sink.
  final Future<void> Function(Uint8List wav)? sink;

  // Spoken audio is conversation prose outside the vault. Each Voice writes
  // it only into its own claimed keep-voice-* folder (mode 0700 on Ubuntu,
  // where the temp folder is the shared /tmp) and removes the folder on
  // dispose. A killed Keep leaves its folder, so every new Voice removes the
  // ones no running Keep holds. A sweep failure is reported by the claim,
  // which sweeps again, when a reading needs spoken audio.
  static const _spokenPrefix = 'keep-voice-';
  final Future<void> _swept = getTemporaryDirectory().then(
    (temp) => sweepAbandoned(temp, _spokenPrefix),
  );
  Future<ClaimedDirectory>? _spoken;
  Future<Directory> _spokenAudio() async {
    final claim = _spoken ??= getTemporaryDirectory().then(
      (temp) => ClaimedDirectory.claim(temp, _spokenPrefix),
    );
    try {
      return (await claim).dir;
    } catch (_) {
      // Nothing was made. The next reading tries again.
      if (identical(_spoken, claim)) _spoken = null;
      rethrow;
    }
  }

  @visibleForTesting
  Future<Directory> get spokenAudio => _spokenAudio();

  // Creating FlutterTts installs its platform message handler. Rooms using only
  // local clones, cloud speech or text never need a system speech session.
  final active = ValueNotifier(false);
  FlutterTts? _speaker;
  // The system voice's request in flight. Stop completes it.
  Completer<void>? _uttering;
  AudioPlayer? _player;
  Future<void> _tail = Future.value();
  int _generation = 0;
  // The Pocket TTS engine of this Voice's saved-sample readings. It stays
  // loaded between readings and is freed after 90 s without one, on dispose,
  // by PocketWorker.unloadAll in voice_page.dart, and through releaseIdle and
  // forgetRemovedSamples from studio.dart. Stop cancels its synthesis so the
  // engine ends early and the queue moves on at once, instead of waiting out
  // audio nobody will hear.
  final _pocket = PocketWorker();
  @visibleForTesting
  PocketWorker get pocket => _pocket;

  /// Frees the engine (about 550 MB) when nothing is reading or queued.
  /// studio.dart calls it when Keep is hidden and when the platform asks for
  /// memory back, since Android ends background apps first when memory runs
  /// short. The next reading loads the engine again.
  Future<void> releaseIdle() =>
      active.value ? Future.value() : _pocket.unload();

  /// Frees the engine once a vault sample it has encoded is no longer in
  /// [vault], stopping a reading that uses it. Deleted means deleted: the
  /// engine's embedding cache and its worker's copy derive from the sample.
  /// studio.dart calls it after deleteFigure and after every pull that
  /// changed records, which is how a peer's deletion or replacement of a
  /// sample, or of its Figure, arrives. voice_page.dart unloads the engine
  /// itself before it replaces or removes a sample.
  Future<void> forgetRemovedSamples(Vault vault) async {
    for (final clip in _pocket.storedSamples) {
      if (!await _inVault(vault, clip)) return _pocket.unload();
    }
  }

  // A What If room holds a copy of its Figure's sample (vault.dart), so the
  // bytes count, not the row.
  static Future<bool> _inVault(Vault vault, VoiceSample clip) async =>
      await vault.db.getOptional(
        "SELECT 1 FROM assets WHERE kind='voice sample' AND CAST(name AS INTEGER)=? AND body=? LIMIT 1",
        [clip.rate, clip.pcm],
      ) !=
      null;
  HttpClient? _speechClient;
  // All speech backends share this order. Stop invalidates queued work as well
  // as current playback. Keep a failed item visible to its caller while
  // allowing the following item to speak.
  Future<void> readAloud(
    Vault vault,
    String id,
    String text, {
    FigureVoice? preview,
  }) {
    final generation = _generation;
    active.value = true;
    final next = _tail.then((_) async {
      if (generation != _generation) return;
      try {
        final choice = preview ?? await FigureVoice.load(vault, id);
        if (generation != _generation) return;
        if (choice.cloud case final cloud?) {
          await _cloud(text, cloud, generation);
          return;
        }
        final rate = localSpeed(
          (await vault.db.getOptional(
            "SELECT value FROM preferences WHERE key='room.option.speechRate'",
          ))?['value'],
        );
        if (generation != _generation) return;
        if (choice.sample case final clip? when choice.system == null) {
          // A preview may be an unsaved sample (voice_page.dart).
          final stored = preview == null || await _inVault(vault, clip);
          if (generation != _generation) return;
          await _clone(clip, text, generation, rate, stored);
        } else {
          await _system(text, choice.system, generation, rate);
        }
      } catch (_) {
        if (generation == _generation) rethrow;
      }
    });
    final queued = _tail = next.catchError((Object _) {});
    return next.whenComplete(() {
      if (identical(queued, _tail)) active.value = false;
    });
  }

  // Plays a saved-sample reading while the worker synthesizes the rest. Each
  // turn plays every sentence finished since the previous turn, so a reading
  // starts after its first sentence, and the joins between plays, where the
  // player adds its start-up time, stay few.
  Future<void> _clone(
    VoiceSample clip,
    String text,
    int generation,
    double rate,
    bool stored,
  ) async {
    final reading = _pocket.read(clip, text, stored: stored);
    try {
      while (true) {
        final wav = await reading.next();
        if (wav == null || generation != _generation) return;
        if (sink case final sink?) {
          await sink(wav);
        } else {
          await _playBytes(wav, 'wav', 'audio/wav', generation, rate);
        }
      }
    } finally {
      reading.close();
    }
  }

  // On Linux the player turns bytes into a temp file it never deletes, which
  // would leave every spoken passage on disk. Keep writes the file itself and
  // removes it when playback ends.
  Future<void> _playBytes(
    Uint8List audio,
    String extension,
    String mimeType,
    int generation, [
    double rate = 1,
  ]) async {
    if (!Platform.isLinux) {
      return _play(BytesSource(audio, mimeType: mimeType), generation, rate);
    }
    final file = File(
      '${(await _spokenAudio()).path}/keep-voice-${randomId(8)}.$extension',
    );
    try {
      await file.writeAsBytes(audio);
      await _play(
        DeviceFileSource(file.path, mimeType: mimeType),
        generation,
        rate,
      );
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  Completer<void>? _playing;
  Future<void> _play(Source source, int generation, [double rate = 1]) async {
    if (generation != _generation) return;
    final player = _player ??= AudioPlayer();
    final done = _playing = Completer<void>();
    done.future.ignore();
    // Subscribe before invoking play. A short clip can complete before the
    // platform call returns, leaving this item and every later queued item
    // waiting forever if the listener is installed afterward.
    final events = player.onPlayerComplete.listen(
      (_) {
        if (!done.isCompleted) done.complete();
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    );
    try {
      await player.play(source);
      if (generation != _generation) {
        await player.stop();
        return;
      }
      if (rate != 1 || player.playbackRate != 1) {
        await player.setPlaybackRate(rate);
      }
      await done.future;
    } on TimeoutException {
      // audioplayers waits 30 seconds for the device to prepare a clip.
      await player.stop();
      throw StateError('This device could not play the audio. Read it again.');
    } catch (_) {
      await player.stop();
      rethrow;
    } finally {
      _playing = null;
      await events.cancel();
    }
  }

  Future<void> _cloud(
    String prose,
    CloudVoice selection,
    int generation,
  ) async {
    final key = await secure.read(key: selection.service.credentialSlot);
    if (generation != _generation) return;
    if (key == null || key.isEmpty) {
      throw StateError(
        'Enter the ${selection.service.label} API key on this device first: Figure editor → Speech & audio → Speech voice.',
      );
    }
    final client = _speechClient = privateClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      for (final text in speechPieces(prose)) {
        if (generation != _generation) return;
        final audio = await _synthesize(client, text, selection, key);
        await _playBytes(audio, 'mp3', 'audio/mpeg', generation);
      }
    } finally {
      client.close(force: true);
      if (identical(_speechClient, client)) _speechClient = null;
    }
  }

  // One request and its audio. Playback stays outside: a failure here is
  // explained as the service's or the network's, and as possibly billed.
  static Future<Uint8List> _synthesize(
    HttpClient client,
    String text,
    CloudVoice selection,
    String key,
  ) async {
    final google = selection.service == SpeechService.google;
    final serviceUri = Uri.https(
      google ? 'texttospeech.googleapis.com' : 'api.x.ai',
      google ? '/v1/text:synthesize' : '/v1/tts',
    );
    var stage = RequestStage.local;
    try {
      final req = await privateRequest(
        client,
        'POST',
        serviceUri,
        json: true,
        credential: (
          origin: serviceUri,
          header: google ? 'X-Goog-Api-Key' : 'Authorization',
          value: google ? key : 'Bearer $key',
        ),
      );
      stage = RequestStage.sent;
      req.add(
        utf8.encode(
          jsonEncode(
            google
                ? {
                    'input': {'text': text},
                    'voice': {
                      'name': selection.name,
                      'languageCode': selection.language,
                    },
                    'audioConfig': {
                      'audioEncoding': 'MP3',
                      if (selection.speed != 1.0)
                        'speakingRate': selection.speed,
                      if (selection.pitch != 0) 'pitch': selection.pitch,
                    },
                  }
                : {
                    'text': text,
                    'voice_id': selection.name,
                    'language': selection.language,
                    'speed': selection.speed,
                  },
          ),
        ),
      );
      final res = await req.close().timeout(const Duration(seconds: 60));
      // Limit each synthesized piece independently, including error bodies.
      final body = await boundedBytes(
        res,
        res.statusCode == 200 ? 32 * 1024 * 1024 : 64 * 1024,
      );
      if (res.statusCode != 200) {
        throw ProviderFailure.interpret(
          utf8.decode(body, allowMalformed: true).replaceAll(key, '[redacted]'),
          status: res.statusCode,
          retry: res.headers['retry-after']?.firstOrNull,
        );
      }
      final Uint8List audio = google
          ? base64Decode(jsonDecode(utf8.decode(body))['audioContent'])
          : body;
      if (audio.isEmpty) {
        throw StateError(
          '${selection.service.label} returned no audio for this text. Check the voice and language under Speech voice. The request may have been billed.',
        );
      }
      return audio;
    } catch (error, trace) {
      Error.throwWithStackTrace(
        ProviderFailure.transport(error, stage) ?? error,
        trace,
      );
    }
  }

  Future<List<Map<String, String>>> available() async {
    // The system speech plugin has no Linux side. Say what works there,
    // not that a plugin method is missing.
    if (Platform.isLinux) {
      throw StateError(
        'Ubuntu has no system voice in Keep. Use a WAV sample or a cloud voice.',
      );
    }
    // Android answers null when no speech engine is connected.
    final voices =
        await (_speaker ??= FlutterTts()).getVoices as List? ?? const [];
    return [
      for (final v in voices.whereType<Map>())
        if (!Platform.isAndroid || v['network_required'] == '0')
          {
            for (final k in ['name', 'locale', 'identifier'])
              if (v[k] is String) k: v[k] as String,
          },
    ]..sort(
      (a, b) => ('${a['locale']} ${a['name']}').compareTo(
        '${b['locale']} ${b['name']}',
      ),
    );
  }

  Future<void> _system(
    String prose,
    String? name,
    int generation,
    double rate,
  ) async {
    final voices = await available();
    if (voices.isEmpty) {
      throw StateError('Install a local system voice to read replies.');
    }
    if (generation != _generation) return;
    // The choice belongs to the Figure on every device, and Windows and
    // Android have no voice in common: elsewhere it is the automatic one,
    // which speaks this device's own English before any other.
    final own = Platform.localeName.split('.').first.replaceAll('_', '-');
    final voice =
        voices.where((v) => v['name'] == name).firstOrNull ??
        voices
            .where((v) => own.startsWith('en') && v['locale'] == own)
            .firstOrNull ??
        voices
            .where((v) => v['locale']?.startsWith('en') ?? false)
            .firstOrNull ??
        voices.first;
    final speaker = _speaker!;
    if (await speaker.setVoice(voice) == 0) {
      throw StateError('The selected system voice is unavailable.');
    }
    await speaker.setSpeechRate(Platform.isWindows ? rate - .5 : rate / 2);
    if (generation != _generation) return;
    await speaker.awaitSpeakCompletion(true);
    for (final piece in speechPieces(prose)) {
      if (generation != _generation) return;
      final uttering = _uttering = Completer<void>();
      try {
        final said = await Future.any<Object?>([
          speaker.speak(piece),
          uttering.future,
        ]);
        if (said == 0) {
          throw StateError('The selected system voice could not speak.');
        }
      } finally {
        _uttering = null;
      }
    }
  }

  Future<void> stop() {
    _pocket.cancel();
    _generation++;
    active.value = false;
    // The plugin's Stop completes the native Speak result, which only the
    // in-flight call owns and which may be completed only once. The Android
    // plugin never completes a Speak its engine refused, so Stop also ends the
    // wait here. Otherwise the queue, and with it an erase or a vault switch,
    // would wait forever.
    final uttering = _uttering;
    _uttering = null;
    _speechClient?.close(force: true);
    final playing = _playing;
    final stopped =
        Future.wait<void>([
              if (uttering != null) _speaker!.stop().then<void>((_) {}),
              if (_player case final player?) player.stop(),
            ])
            .whenComplete(() {
              if (playing != null && !playing.isCompleted) playing.complete();
              uttering?.complete();
            })
            .then<void>((_) {});
    // New work must not race the previous native Stop.
    _tail = Future.wait([
      _tail,
      stopped,
    ]).then<void>((_) {}, onError: (Object _) {});
    return stopped;
  }

  /// Stops, then waits until the stopped readings are over: a cancelled
  /// local synthesis has stopped and no audio of it is left on disk.
  Future<void> settle() async {
    final stopped = stop();
    final settled = _tail;
    await stopped;
    await settled;
    // Stop lets the queue move on before the engine has left the sentence
    // it was in; erasing a history also waits for that.
    await _pocket.settled;
  }

  Future<void> dispose() async {
    await stop();
    await _tail;
    await _pocket.unload();
    await _player?.dispose();
    active.dispose();
    await _swept.then((_) {}, onError: (Object _) {});
    // A failed claim made no folder; the reading that needed it reported why.
    final spoken = await _spoken?.then<ClaimedDirectory?>(
      (claimed) => claimed,
      onError: (Object _) => null,
    );
    await spoken?.release();
  }
}
