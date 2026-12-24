import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart' show AudioPlayer;
import 'package:flutter/services.dart'
    show MethodCall, MethodChannel, PlatformException;
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/blackflag.dart' show privateClient;
import 'package:keep/cloned_voice.dart';
import 'package:keep/dictation.dart';
import 'package:keep/figure_reply.dart' show spokenReply;
import 'package:keep/vault.dart';
import 'package:keep/voice.dart';
import 'package:keep/voice_page.dart';
import 'package:keep/preferences.dart';
import 'package:keep/appearance.dart';
import 'package:keep/sync.dart' show VaultSync;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' show GeneratedAudio;

import 'support/fakes.dart';
import 'support/room.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  final String root;
  final String? temp;
  _Paths(this.root, {this.temp});
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => temp;
}

// An app-support folder that holds the reviewed Pocket TTS pack, for the
// native speech tests. Set it yourself and place the matching Sherpa and
// ONNX Runtime DLLs beside flutter_tester (docs/development.md).
final _pocketSupport = Platform.environment['KEEP_POCKET_SUPPORT'];
const _native = 'native-speech';

/// Answers [host] from this machine with [status] and [body]. With [after],
/// the second half of the body waits for it.
Future<void> _serve(
  String host,
  int status,
  List<int> body, {
  Future<void>? after,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    await request.drain<void>();
    final response = request.response
      ..statusCode = status
      ..contentLength = body.length;
    final first = after == null ? body.length : body.length ~/ 2;
    response.add(body.sublist(0, first));
    if (after != null) {
      await response.flush();
      await after;
      response.add(body.sublist(first));
    }
    await response.close();
  });
  final old = HttpOverrides.current;
  HttpOverrides.global = ServedHere(host, server.port);
  addTearDown(() => HttpOverrides.global = old);
}

void _answer(String channel, Future<Object?> Function(MethodCall call) reply) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(channel), reply);

void _silence(String channel) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(MethodChannel(channel), null);

/// The system speech plugin with [voices]. The list receives every call.
List<MethodCall> _systemSpeech(
  Object? voices, {
  Future<Object?> Function()? speak,
}) {
  final calls = <MethodCall>[];
  _answer('flutter_tts', (call) async {
    calls.add(call);
    return switch (call.method) {
      'getVoices' => voices,
      'speak' when speak != null => await speak(),
      _ => 1,
    };
  });
  addTearDown(() => _silence('flutter_tts'));
  return calls;
}

Matcher _says(String message) =>
    throwsA(isA<StateError>().having((e) => e.message, 'message', message));

void main() {
  test('invalid saved PCM never enters native synthesis', () async {
    for (final (rate, bytes) in [
      (0, 2),
      (48001, 2),
      (16000, 0),
      (16000, 3),
      (8000, 320002),
    ]) {
      await expectLater(
        synthesizeClone(
          VoiceSample(rate, Uint8List(bytes)),
          'Hello',
          into: Directory.systemTemp,
        ),
        throwsFormatException,
      );
    }
  });
  test('a sentence the engine returns no audio for fails at its position', () {
    // sherpa returns no samples and rate 0 when its native call fails.
    expect(
      () => clonePiece(
        GeneratedAudio(samples: Float32List(0), sampleRate: 0),
        sentence: 2,
        of: 3,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'The local voice engine produced no audio for sentence 2 of 3.',
        ),
      ),
    );
    final piece = clonePiece(
      GeneratedAudio(
        samples: Float32List.fromList([.5, -.5]),
        sampleRate: 24000,
      ),
      sentence: 1,
      of: 1,
    );
    expect(Int16List.sublistView(piece), [16384, -16384]);
  });
  test('a reply reaches the engine sentence by sentence, no pause added', () {
    // Automatic reading and Read aloud (studio.dart) pass spokenReply, which
    // puts every paragraph and list item on its own line. RC 1.2's single
    // call left no longer pause at those joins than these pieces do.
    final text = spokenReply('One. Two!\n\nThree?\n- Four\n\nFive.');
    expect(text, 'One. Two!\nThree?\n- Four\nFive.');
    expect(clonePieces(text), ['One.', 'Two!', 'Three?', '- Four', 'Five.']);
    expect(clonePieces('\n\n  One.\r\n'), ['One.']);
  });
  test('the full stop of a title does not end a sentence', () {
    expect(clonePieces('Dr. Wren smiled. Mr. Osric left.'), [
      'Dr. Wren smiled.',
      'Mr. Osric left.',
    ]);
  });
  test('a line without words never reaches the engine', () {
    expect(clonePieces('He waits.\n...\n—\nThen he speaks.'), [
      'He waits.',
      'Then he speaks.',
    ]);
    expect(
      () => PocketWorker().read(VoiceSample(16000, Uint8List(2)), '...'),
      _says('This text has no words to read.'),
    );
  });
  test('long dictation cuts at a pause without losing or replaying audio', () {
    const second = 16000;
    final samples = Int16List(23 * second)..fillRange(0, 23 * second, 2500);
    samples.fillRange(7 * second - 1600, 7 * second + 1600, 0);
    final pcm = samples.buffer.asUint8List();
    final chunks = dictationWindows(pcm).toList();
    expect(chunks.first.length, 7 * second * 2);
    var offset = 0;
    for (final chunk in chunks) {
      expect(chunk.offsetInBytes, offset);
      expect(chunk.buffer, pcm.buffer);
      expect(chunk.length, inInclusiveRange(2 * second * 2, 9 * second * 2));
      offset += chunk.length;
    }
    expect(offset, pcm.length);
    expect(dictationWindows(chunks.first).single.length, chunks.first.length);
  });

  group('model files the owner already has', () {
    late Directory root, own;
    late PathProviderPlatform paths;
    setUp(() async {
      paths = PathProviderPlatform.instance;
      root = await Directory.systemTemp.createTemp('keep-models-');
      own = await Directory.systemTemp.createTemp('keep-own-files-');
      PathProviderPlatform.instance = _Paths(root.path);
    });
    tearDown(() async {
      PathProviderPlatform.instance = paths;
      await root.delete(recursive: true);
      await own.delete(recursive: true);
    });

    // Nothing is installed, nothing is left half-made, and the owner's own
    // file is where it was.
    Future<void> nothingInstalled(Directory model) async {
      expect(await model.exists(), isFalse);
      expect(await root.list().toList(), isEmpty);
    }

    test(
      'a file that is not the reviewed Pocket TTS package is refused',
      () async {
        final wrong = File('${own.path}/$pocketPackage');
        await wrong.writeAsString('not the package');
        await expectLater(
          installPocketVoice(wrong.path),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'That file is not the reviewed Pocket TTS package, $pocketPackage.',
            ),
          ),
        );
        await nothingInstalled(await pocketDirectory());
        expect(await wrong.readAsString(), 'not the package');
      },
    );

    test('a refused download says so without Dart’s prefix', () async {
      await _serve('github.com', 404, const []);
      Object? failure;
      try {
        await installPocketVoice();
      } catch (e) {
        failure = e;
      }
      expect(failureText(failure!), 'Voice download returned HTTP 404.');
      await nothingInstalled(await pocketDirectory());
    });

    test('a download reports how far it is', () async {
      final body = Uint8List(2500000);
      // The rest is sent once the first part has been reported: how the system
      // cuts up a body sent at once is its own business.
      final reported = Completer<void>();
      await _serve('github.com', 200, body, after: reported.future);
      final client = privateClient();
      addTearDown(() => client.close(force: true));
      final file = File('${own.path}/model');
      final seen = <(int, int)>[];
      await downloadModelFile(
        client,
        Uri.parse('https://github.com/model'),
        file,
        'Voice',
        (received, total) {
          seen.add((received, total));
          if (!reported.isCompleted) reported.complete();
        },
      );
      expect(await file.length(), body.length);
      expect(seen.first.$1, lessThan(body.length));
      expect(seen.last, (body.length, body.length));
      expect(downloaded(41200000, 97800000), '41 of 98 MB');
      expect(downloaded(41200000, -1), '41 MB');
    });

    test('engines unloaded before they start do not wait for each other', () async {
      await (await pocketDirectory()).create();
      final worker = PocketWorker();
      final clip = VoiceSample(16000, Uint8List(2));
      worker.read(clip, 'Hello');
      final settled = worker.settled;
      final first = worker.unload();
      worker.read(clip, 'Hello');
      final second = worker.unload();
      await Future.wait([
        settled,
        first,
        second,
      ]).timeout(const Duration(seconds: 5));
    });

    test('a dictation folder with a changed file is refused', () async {
      for (final name in [
        'tokens.txt',
        'joiner.int8.onnx',
        'decoder.int8.onnx',
        'encoder.int8.onnx',
      ]) {
        await File('${own.path}/$name').writeAsString('changed');
      }
      await expectLater(
        installDictation(own.path),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('The dictation file '),
          ),
        ),
      );
      await nothingInstalled(await dictationDirectory());
      expect(await own.list().length, 4);
    });

    test('a dictation folder with a file missing is refused', () async {
      await expectLater(
        installDictation(own.path),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            startsWith('That folder has no tokens.txt. It needs tokens.txt, '),
          ),
        ),
      );
      await nothingInstalled(await dictationDirectory());
    });

    test('a later install removes what an interrupted one left', () async {
      // A killed install leaves its staging folder with an armed lock that
      // nobody holds.
      final stale = await Directory(
        '${root.path}/model-install-stale',
      ).create();
      await File('${stale.path}/.lock').writeAsBytes([1]);
      await File(
        '${stale.path}/encoder.int8.onnx',
      ).writeAsBytes(Uint8List(1 << 20));
      await expectLater(installDictation(own.path), throwsFormatException);
      expect(await stale.exists(), isFalse);
      await nothingInstalled(await dictationDirectory());
    });

    // Another Keep between createTemp and holding its lock, or RC 1.2, which
    // stages installs without one. A sweep that made the lock itself would
    // take it and delete the folder under the running install.
    test('a staging folder another Keep is still claiming stays', () async {
      final unlocked = await Directory(
        '${root.path}/model-install-unlocked',
      ).create();
      await File('${unlocked.path}/tokens.txt').writeAsString('downloading');
      final unarmed = await Directory(
        '${root.path}/model-install-unarmed',
      ).create();
      await File('${unarmed.path}/.lock').create();
      await expectLater(installDictation(own.path), throwsFormatException);
      expect(await File('${unlocked.path}/tokens.txt').exists(), isTrue);
      expect(await File('${unlocked.path}/.lock').exists(), isFalse);
      expect(await File('${unarmed.path}/.lock').exists(), isTrue);
    });

    test(
      'an install another Keep is running keeps its staging folder',
      skip: Platform.isWindows
          ? null
          : 'POSIX locks never exclude the process that holds them',
      () async {
        final busy = await Directory(
          '${root.path}/model-install-busy',
        ).create();
        final lock = await File(
          '${busy.path}/.lock',
        ).open(mode: FileMode.write);
        await lock.lock(FileLock.exclusive);
        try {
          await expectLater(installDictation(own.path), throwsFormatException);
          expect(await busy.exists(), isTrue);
        } finally {
          await lock.close();
        }
        await busy.delete(recursive: true);
      },
    );
  });

  group('spoken audio', () {
    late Directory root;
    late PathProviderPlatform paths;
    setUp(() async {
      paths = PathProviderPlatform.instance;
      root = await Directory.systemTemp.createTemp('keep-spoken-');
      PathProviderPlatform.instance = _Paths(root.path, temp: root.path);
    });
    tearDown(() async {
      PathProviderPlatform.instance = paths;
      await root.delete(recursive: true);
    });

    test('audio a killed Keep left behind is removed', () async {
      // RC 1.2 wrote spoken audio straight into the temp folder.
      final legacy = File('${root.path}/keep-voice-0123456789abcdef.mp3');
      await legacy.writeAsBytes(Uint8List(64));
      // Same prefix, not RC 1.2's name: another program's file in shared temp.
      final foreign = File('${root.path}/keep-voice-notes.wav');
      await foreign.writeAsBytes(Uint8List(64));
      final left = await Directory('${root.path}/keep-voice-left').create();
      await File('${left.path}/.lock').writeAsBytes([1]);
      await File('${left.path}/keep-voice-a.wav').writeAsBytes(Uint8List(64));
      final unrelated = File('${root.path}/other.wav');
      await unrelated.writeAsBytes(Uint8List(64));
      final voice = Voice();
      await voice.dispose();
      expect(await legacy.exists(), isFalse);
      expect(await left.exists(), isFalse);
      expect(await unrelated.exists(), isTrue);
      expect(await foreign.exists(), isTrue);
    });

    test('audio is written to a private folder that closing removes', () async {
      final voice = Voice();
      final dir = await voice.spokenAudio;
      expect(dir.parent.path, root.path);
      expect(dir.path.split(RegExp(r'[\\/]')).last, startsWith('keep-voice-'));
      if (!Platform.isWindows) {
        // No access for the group or other accounts on Ubuntu's shared /tmp.
        expect(FileStat.statSync(dir.path).mode & 0x3F, 0);
      }
      // A second room in this process keeps the first room's folder.
      final other = Voice();
      await other.dispose();
      expect(await dir.exists(), isTrue);
      await voice.dispose();
      expect(await dir.exists(), isFalse);
      expect(await root.list().toList(), isEmpty);
    });

    test(
      'audio another Keep is playing stays',
      skip: Platform.isWindows
          ? null
          : 'POSIX locks never exclude the process that holds them',
      () async {
        final busy = await Directory('${root.path}/keep-voice-busy').create();
        final lock = await File(
          '${busy.path}/.lock',
        ).open(mode: FileMode.write);
        await lock.lock(FileLock.exclusive);
        try {
          await Voice().dispose();
          expect(await busy.exists(), isTrue);
        } finally {
          await lock.close();
        }
      },
    );
  });

  group(
    'local synthesis',
    skip: _pocketSupport == null
        ? 'Set KEEP_POCKET_SUPPORT to an app-support folder with Pocket TTS'
        : null,
    () {
      late Directory root;
      late PathProviderPlatform paths;
      late FlutterSecureStoragePlatform store;
      late VoiceSample clip;
      setUp(() async {
        paths = PathProviderPlatform.instance;
        store = FlutterSecureStoragePlatform.instance;
        root = await Directory.systemTemp.createTemp('keep-pocket-');
        final support = await Directory('${root.path}/support').create();
        final temp = await Directory('${root.path}/temp').create();
        PathProviderPlatform.instance = _Paths(support.path, temp: temp.path);
        FlutterSecureStoragePlatform.instance = MemoryStore();
        // Link the reviewed pack instead of copying seven model files.
        final model = await pocketDirectory();
        final pack =
            '$_pocketSupport/${model.path.split(RegExp(r'[\\/]')).last}';
        await Link(model.path).create(pack);
        // The pack's own speech, imported as the owner's WAV would be: twenty
        // seconds, the longest reference. Noise is no voice sample: Pocket
        // babbles to its forty-second cap on every sentence and reports no
        // progress until that is generated, so no Stop could be prompt.
        clip = await VoiceSample.fromWav('$pack/test_wavs/bria.wav');
      });
      tearDown(() async {
        // The link's path comes from the test's support folder.
        await Link((await pocketDirectory()).path).delete();
        PathProviderPlatform.instance = paths;
        FlutterSecureStoragePlatform.instance = store;
        await root.delete(recursive: true);
      });

      final long = List.filled(
        40,
        'I left three paper boats beside the lighthouse.',
      ).join(' ');
      // No key is stored, so this fails at once without network or audio.
      const cloud = FigureVoice(
        cloud: CloudVoice(SpeechService.xai, 'eve', 'en', 1, 0),
      );
      // A reading speaks its first sentences while the rest is synthesized.
      // flutter_tester has no audio plugin and nothing may play aloud, so the
      // Voice hands its audio to a sink that only takes it.
      Future<void> silent(Uint8List wav) async {}

      // The time from asking for a reading to its first piece of audio.
      Future<int> firstPiece(PocketWorker worker, String text) async {
        final watch = Stopwatch()..start();
        final reading = worker.read(clip, text);
        try {
          expect(await reading.next(), isNotNull);
          return watch.elapsedMilliseconds;
        } finally {
          // The rest, so the next reading finds the engine idle.
          await reading.next(whole: true);
          reading.close();
        }
      }

      test('a file that is no WAV is not called short', tags: _native, () async {
        final file = File('${root.path}/notes.wav');
        await file.writeAsString('The lantern stayed lit.');
        await expectLater(
          VoiceSample.fromWav(file.path),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              startsWith('Keep could not read that WAV file.'),
            ),
          ),
        );
      });

      test('two readings share one engine', tags: _native, () async {
        final worker = PocketWorker();
        addTearDown(worker.unload);
        const text = 'The lantern stayed lit. The rain moved on.';
        final cold = await firstPiece(worker, text);
        final warm = await firstPiece(worker, text);
        expect(worker.engineLoads, 1);
        expect(warm, lessThan(cold * 0.6));
      });

      test(
        'an idle engine is freed and the next reading loads it again',
        tags: _native,
        () async {
          final worker = PocketWorker(idleTimeout: const Duration(seconds: 2));
          addTearDown(worker.unload);
          await firstPiece(worker, 'Hello there.');
          expect(worker.loaded, isTrue);
          await Future<void>.delayed(const Duration(seconds: 3));
          expect(worker.loaded, isFalse);
          await firstPiece(worker, 'Hello again.');
          expect(worker.engineLoads, 2);
        },
      );

      test(
        'a long reading starts speaking after its first sentence',
        tags: _native,
        () async {
          final vault = await Vault.open();
          addTearDown(vault.close);
          final watch = Stopwatch()..start();
          final heard = Completer<(int, Uint8List)>();
          final voice = Voice(
            sink: (wav) async {
              if (!heard.isCompleted) {
                heard.complete((watch.elapsedMilliseconds, wav));
              }
            },
          );
          final reading = voice.readAloud(
            vault,
            'room',
            long,
            preview: FigureVoice(sample: clip),
          );
          final (ms, wav) = await heard.future;
          // The whole reply takes about twenty seconds to synthesize.
          expect(ms, lessThan(5000));
          expect(ascii.decode(wav.sublist(0, 4)), 'RIFF');
          expect(
            ByteData.sublistView(wav).getUint32(24, Endian.little),
            greaterThanOrEqualTo(8000),
          );
          await voice.stop();
          await reading;
          await voice.dispose();
        },
      );

      // studio.dart calls releaseIdle when Keep is hidden or the platform
      // asks for memory back.
      test(
        'a hidden Keep frees an idle engine and keeps one that is reading',
        tags: _native,
        () async {
          final vault = await Vault.open();
          addTearDown(vault.close);
          final heard = Completer<void>();
          final voice = Voice(
            sink: (wav) async {
              if (!heard.isCompleted) heard.complete();
            },
          );
          final reading = voice.readAloud(
            vault,
            'room',
            long,
            preview: FigureVoice(sample: clip),
          );
          await heard.future;
          await voice.releaseIdle();
          expect(voice.pocket.loaded, isTrue);
          await voice.stop();
          await reading;
          await voice.releaseIdle();
          expect(voice.pocket.loaded, isFalse);
          await voice.dispose();
        },
      );

      // studio.dart calls forgetRemovedSamples after deleteFigure and after
      // each pull that changed records.
      test(
        'deleting a vault sample frees the engine that encoded it',
        tags: _native,
        () async {
          final vault = await Vault.open();
          addTearDown(vault.close);
          await vault.db.writeTransaction(
            (tx) => Figure(id: 'f1', name: 'Ada', soul: 'Soul.').insert(tx),
          );
          await clip.save(vault, 'f1');
          final voice = Voice(sink: silent);
          // An unsaved sample previewed in Voice was never in the vault.
          final unsaved = VoiceSample(
            clip.rate,
            Uint8List.fromList(clip.pcm.sublist(0, clip.rate * 2 * 5)),
          );
          await voice.readAloud(
            vault,
            'f1',
            'Hello there.',
            preview: FigureVoice(sample: unsaved),
          );
          await voice.forgetRemovedSamples(vault);
          expect(voice.pocket.loaded, isTrue);
          await voice.readAloud(vault, 'f1', 'Hello again.');
          await voice.forgetRemovedSamples(vault);
          expect(voice.pocket.loaded, isTrue);
          // The Figure's deletion cascades to its sample.
          await vault.db.execute("DELETE FROM figures WHERE id='f1'");
          await voice.forgetRemovedSamples(vault);
          expect(voice.pocket.loaded, isFalse);
          await voice.dispose();
        },
      );

      // 300 ms lands in engine setup; 4 s lands inside synthesis.
      for (final delay in [300, 4000]) {
        test(
          'Stop after $delay ms frees the queue at once',
          tags: _native,
          () async {
            final vault = await Vault.open();
            addTearDown(vault.close);
            final voice = Voice(sink: silent);
            final first = voice.readAloud(
              vault,
              'room',
              long,
              preview: FigureVoice(sample: clip),
            );
            await Future<void>.delayed(Duration(milliseconds: delay));
            final watch = Stopwatch()..start();
            await voice.stop();
            await expectLater(
              voice.readAloud(vault, 'room', 'Hello', preview: cloud),
              throwsStateError,
            );
            expect(watch.elapsedMilliseconds, lessThan(3000));
            await first;
            await voice.dispose();
          },
        );
      }

      test(
        'erasing waits until no audio of the stopped reading is on disk',
        tags: _native,
        () async {
          final vault = await Vault.open();
          addTearDown(vault.close);
          final voice = Voice(sink: silent);
          final first = voice.readAloud(
            vault,
            'room',
            long,
            preview: FigureVoice(sample: clip),
          );
          final dir = await voice.spokenAudio;
          await Future<void>.delayed(const Duration(seconds: 4));
          final watch = Stopwatch()..start();
          await voice.settle();
          expect(watch.elapsedMilliseconds, lessThan(3000));
          expect(
            [
              for (final entry in dir.listSync())
                entry.path.split(RegExp(r'[\\/]')).last,
            ],
            ['.lock'],
          );
          await first;
          await voice.dispose();
        },
      );
    },
  );

  group('readings', () {
    useThrowawayVault();
    const automatic = FigureVoice(system: '@system');
    const cloud = FigureVoice(
      cloud: CloudVoice(SpeechService.xai, 'eve', 'en', 1, 0),
    );
    final noSystemVoice = Platform.isLinux
        ? 'Ubuntu has no system voice in Keep'
        : null;

    Future<Vault> studio() async {
      final vault = await Vault.open();
      addTearDown(vault.close);
      return vault;
    }

    test(
      'a device without a speech engine asks for a voice',
      skip: noSystemVoice,
      () async {
        _systemSpeech(null);
        final vault = await studio();
        final voice = Voice();
        addTearDown(voice.dispose);
        await expectLater(
          voice.readAloud(vault, 'nell', 'Hello', preview: automatic),
          _says('Install a local system voice to read replies.'),
        );
      },
    );

    test(
      'a system voice reads a long reply within Android’s limit',
      skip: noSystemVoice,
      () async {
        final calls = _systemSpeech([
          {'name': 'Local', 'locale': 'en-US', 'network_required': '0'},
        ]);
        final vault = await studio();
        final voice = Voice();
        addTearDown(voice.dispose);
        final prose = List.filled(1500, 'lantern').join(' ');
        await voice.readAloud(vault, 'nell', prose, preview: automatic);
        final spoken = [
          for (final call in calls)
            if (call.method == 'speak') call.arguments as String,
        ];
        expect(spoken.length, greaterThan(1));
        expect(spoken.join(), prose);
        for (final piece in spoken) {
          expect(piece.length, lessThanOrEqualTo(4000));
        }
      },
    );

    // The Android plugin never answers a request its engine refused.
    test(
      'Stop ends a system voice request the plugin never answers',
      skip: noSystemVoice,
      () async {
        final started = Completer<void>();
        final calls = _systemSpeech(
          [
            {'name': 'Local', 'locale': 'en-US', 'network_required': '0'},
          ],
          speak: () {
            if (started.isCompleted) return Future.value(1);
            started.complete();
            return Completer<Object?>().future;
          },
        );
        final vault = await studio();
        final voice = Voice();
        final first = voice.readAloud(
          vault,
          'nell',
          'First',
          preview: automatic,
        );
        await started.future;
        await voice.stop();
        await first;
        await voice.readAloud(vault, 'nell', 'Second', preview: automatic);
        await voice.dispose();
        expect(
          [
            for (final call in calls)
              if (call.method == 'speak') call.arguments,
          ],
          ['First', 'Second'],
        );
      },
    );

    final own = Platform.localeName.split('.').first.replaceAll('_', '-');
    test(
      'the automatic voice speaks this device’s own English',
      skip:
          noSystemVoice ??
          (own.startsWith('en') ? null : 'This device is not in English'),
      () async {
        final calls = _systemSpeech([
          {'name': 'Elsewhere', 'locale': 'en-AA', 'network_required': '0'},
          {'name': 'Own', 'locale': own, 'network_required': '0'},
        ]);
        final vault = await studio();
        final voice = Voice();
        addTearDown(voice.dispose);
        await voice.readAloud(vault, 'nell', 'Hello', preview: automatic);
        final chosen = calls.singleWhere((call) => call.method == 'setVoice');
        expect((chosen.arguments as Map)['name'], 'Own');
      },
    );

    test('a cloud voice without its key says where to enter it', () async {
      final vault = await studio();
      final voice = Voice();
      addTearDown(voice.dispose);
      await expectLater(
        voice.readAloud(vault, 'nell', 'Hello', preview: cloud),
        _says(
          'Enter the xAI API key on this device first: Figure editor → Speech & audio → Speech voice.',
        ),
      );
    });

    test('a cloud answer without audio names what to check', () async {
      await _serve('api.x.ai', 200, const []);
      final vault = await studio();
      await secure.write(
        key: SpeechService.xai.credentialSlot,
        value: 'invented',
      );
      final voice = Voice();
      addTearDown(voice.dispose);
      await expectLater(
        voice.readAloud(vault, 'nell', 'Hello', preview: cloud),
        _says(
          'xAI returned no audio for this text. Check the voice and language under Speech voice. The request may have been billed.',
        ),
      );
    });

    test('a player that never starts is not blamed on the service', () async {
      await _serve('api.x.ai', 200, const [1, 2, 3]);
      const player = 'xyz.luan/audioplayers';
      for (final channel in [
        '$player.global',
        '$player.global/events',
      ]) {
        _answer(channel, (_) async => null);
        addTearDown(() => _silence(channel));
      }
      // It accepts every call and never reports the clip as prepared.
      _answer(player, (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['playerId'];
          _answer('$player/events/$id', (_) async => null);
        }
        return null;
      });
      addTearDown(() => _silence(player));
      final wait = AudioPlayer.preparationTimeout;
      AudioPlayer.preparationTimeout = const Duration(milliseconds: 50);
      addTearDown(() => AudioPlayer.preparationTimeout = wait);
      final vault = await studio();
      await secure.write(
        key: SpeechService.xai.credentialSlot,
        value: 'invented',
      );
      final voice = Voice();
      addTearDown(voice.dispose);
      await expectLater(
        voice.readAloud(vault, 'nell', 'Hello', preview: cloud),
        _says('This device could not play the audio. Read it again.'),
      );
    });

    test('going back to a saved sample sends nothing to paired devices', () async {
      final vault = await studio();
      await vault.db.writeTransaction((tx) async {
        await Figure(id: 'nell', name: 'Nell', soul: 'Soul.').insert(tx);
        // As pairing creates them (track in test/vault_test.dart).
        await tx.execute(
          'CREATE TABLE sync_rows(kind TEXT,id TEXT,figure TEXT NOT NULL,v INTEGER NOT NULL,writer TEXT NOT NULL,gone INTEGER NOT NULL,dirty INTEGER NOT NULL, PRIMARY KEY(kind,id))',
        );
        await tx.execute(
          'CREATE TABLE ledger_objects(ref TEXT PRIMARY KEY, name TEXT UNIQUE)',
        );
        await VaultSync.trackContent(tx);
      });
      Future<(Object?, Object?)> tracked() async {
        final row = await vault.db.get(
          "SELECT v,dirty FROM sync_rows WHERE kind='assets' AND id='voice-nell'",
        );
        return (row['v'], row['dirty']);
      }

      await VoiceSample(16000, Uint8List(64000)).save(vault, 'nell');
      await vault.db.execute('UPDATE sync_rows SET dirty=0');
      final (revision, _) = await tracked();
      await vault.db.execute(
        "INSERT INTO preferences VALUES('voice.nell','@system')",
      );
      await VoiceSample(16000, Uint8List(64000)).save(vault, 'nell');
      expect(await tracked(), (revision, 0));
      expect((await FigureVoice.load(vault, 'nell')).system, isNull);
      await VoiceSample(24000, Uint8List(96000)).save(vault, 'nell');
      expect(await tracked(), ((revision! as int) + 1, 1));
    });
  });

  group('the Speech voice page', () {
    useThrowawayVault();
    late Vault vault;
    late Voice voice;

    // Nell speaks with [preference], and both services have a key.
    Future<void> openPage(WidgetTester t, String preference) async {
      final nell = (await t.runAsync(() async {
        vault = await Vault.open();
        await vault.db.writeTransaction((tx) async {
          await Figure(id: 'nell', name: 'Nell', soul: 'Soul.').insert(tx);
          await tx.execute("INSERT INTO preferences VALUES('voice.nell',?)", [
            preference,
          ]);
        });
        for (final service in SpeechService.values) {
          await secure.write(key: service.credentialSlot, value: 'invented');
        }
        // Its folder sweep queues behind those of earlier tests, whose own
        // clocks have stopped by now.
        voice = Voice();
        return vault.figure('nell');
      }))!;
      await t.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: FigureVoicePage(vault, nell, voice),
        ),
      );
      await t.until(
        () => find.text('Opening voice').evaluate().isEmpty,
        'the voice page',
      );
      await t.rest();
    }

    Future<void> closePage(WidgetTester t) async {
      await t.pumpWidget(const SizedBox());
      await t.settle(voice.dispose(), 'the voice to close');
      await t.settle(vault.close(), 'the vault to close');
    }

    Future<Object?> saved(WidgetTester t) async => (await t.runAsync(
      () => vault.db.get(
        "SELECT value FROM preferences WHERE key='voice.nell'",
      ),
    ))!['value'];

    testWidgets('choosing Custom voice again keeps its ID', (t) async {
      await openPage(
        t,
        const CloudVoice(SpeechService.xai, 'my-voice', 'en', 1, 0).preference,
      );
      await t.tap(find.text('xAI'));
      await t.rest();
      await t.tap(find.widgetWithText(ListTile, 'Custom voice'));
      await t.pumpAndSettle();
      final again = find.widgetWithText(MenuItemButton, 'Custom voice');
      await t.ensureVisible(again);
      await t.pumpAndSettle();
      await t.tap(again);
      await t.pumpAndSettle();
      await t.tap(find.text('Save'));
      await t.rest();
      expect(find.text('xAI speech'), findsNothing);
      expect(await saved(t), contains('my-voice'));
      await closePage(t);
    });

    testWidgets('a saved speech key can be removed', (t) async {
      final preference = const CloudVoice(
        SpeechService.xai,
        'eve',
        'en',
        1,
        0,
      ).preference;
      await openPage(t, preference);
      await t.tap(find.text('xAI'));
      await t.rest();
      await t.tap(find.text('Remove saved key'));
      await t.rest();
      await t.tap(find.widgetWithText(FilledButton, 'Remove'));
      await t.rest();
      expect(find.text('Remove saved key'), findsNothing);
      expect(find.text('API key for this device'), findsOneWidget);
      final keys = (await t.runAsync(
        () async => [
          for (final service in SpeechService.values)
            await secure.read(key: service.credentialSlot),
        ],
      ))!;
      expect(keys, ['invented', null]);
      await t.tap(find.text('Save'));
      await t.pumpAndSettle();
      expect(find.text('Enter the xAI API key.'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.rest();
      expect(await saved(t), preference);
      await closePage(t);
    });

    testWidgets('the pitch is announced in semitones', (t) async {
      await openPage(
        t,
        const CloudVoice(
          SpeechService.google,
          'en-US-Standard-C',
          'en-US',
          1,
          1,
        ).preference,
      );
      await t.tap(find.text('Google Cloud'));
      await t.rest();
      expect(find.text('Pitch · 1 semitone'), findsOneWidget);
      final slider = t.widget<Slider>(find.byType(Slider));
      expect(slider.semanticFormatterCallback!(-3), 'Pitch -3 semitones');
      await t.tap(find.text('Cancel'));
      await t.rest();
      await closePage(t);
    });

    testWidgets('the system voice in use is marked as selected', (t) async {
      _systemSpeech([
        {'name': 'Local', 'locale': 'en-US', 'network_required': '0'},
      ]);
      await openPage(t, 'Local');
      await t.tap(find.text('System'));
      await t.rest();
      bool marked(String label) =>
          t.widget<ListTile>(find.widgetWithText(ListTile, label)).selected;
      expect(marked('Local · en-US'), isTrue);
      expect(marked('Automatic'), isFalse);
      await t.tap(find.text('Automatic'));
      await t.rest();
      expect(await saved(t), '@system');
      await closePage(t);
    }, skip: Platform.isLinux);
  });

  final onlyWindows = Platform.isWindows ? null : 'Keep dictates on Windows';
  group('the microphone button', skip: onlyWindows, () {
    useThrowawayVault();

    // What happened, in order: what the button told the room, and what it
    // asked of the recorder. [refusal] is how the recorder answers a start.
    Future<List<String>> openMicrophone(
      WidgetTester t, {
      PlatformException? refusal,
    }) async {
      final events = <String>[];
      const recorder = 'com.llfbandit.record';
      _answer('$recorder/messages', (call) async {
        final id = (call.arguments as Map)['recorderId'];
        switch (call.method) {
          case 'create':
            _answer('$recorder/events/$id', (_) async => null);
            _answer('$recorder/eventsRecord/$id', (_) async => null);
          case 'startStream' || 'stop':
            events.add(call.method);
            if (call.method == 'startStream' && refusal != null) throw refusal;
        }
        return null;
      });
      addTearDown(() => _silence('$recorder/messages'));
      await t.runAsync(
        () async => (await dictationDirectory()).create(recursive: true),
      );
      await t.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(
            body: DictationButton(
              (decode) async {
                await decode();
              },
              listening: (on) async {
                events.add('listening $on');
              },
            ),
          ),
        ),
      );
      await t.tap(find.byType(IconButton));
      return events;
    }

    testWidgets('the room hears of the microphone before it opens', (t) async {
      final events = await openMicrophone(t);
      await t.until(
        () => find.byTooltip('Finish dictation').evaluate().isNotEmpty,
        'the recording',
      );
      expect(events, ['listening true', 'startStream']);
      await t.tap(find.byType(IconButton));
      await t.until(
        () => find
            .text('The microphone returned no audio.')
            .evaluate()
            .isNotEmpty,
        'the end of the recording',
      );
      expect(events, [
        'listening true',
        'startStream',
        'stop',
        'listening false',
      ]);
      await t.pumpWidget(const SizedBox());
      await t.rest();
    });

    testWidgets('leaving the room while recording ends it there', (t) async {
      final events = await openMicrophone(t);
      await t.until(
        () => find.byTooltip('Finish dictation').evaluate().isNotEmpty,
        'the recording',
      );
      await t.pumpWidget(const SizedBox());
      await t.rest();
      expect(events, ['listening true', 'startStream', 'stop', 'listening false']);
    });

    testWidgets('a microphone Windows blocks says where to allow it', (
      t,
    ) async {
      final events = await openMicrophone(
        t,
        refusal: PlatformException(
          code: 'record',
          message: 'Access is denied.',
          details: '0x80070005',
        ),
      );
      await t.until(
        () => find
            .textContaining('Windows blocks the microphone for Keep.')
            .evaluate()
            .isNotEmpty,
        'the reason',
      );
      expect(events, ['listening true', 'startStream', 'listening false']);
      await t.pumpWidget(const SizedBox());
      await t.rest();
    });
  });

  testWidgets('Speech settings change speed and refinement without recording', (
    tester,
  ) async {
    final saved = <String, String>{};
    final portrait = ValueNotifier<double>(.3);
    addTearDown(portrait.dispose);
    final paths = PathProviderPlatform.instance;
    addTearDown(() => PathProviderPlatform.instance = paths);
    PathProviderPlatform.instance = _Paths(Directory.systemTemp.path);
    await tester.pumpWidget(
      MaterialApp(
        theme: keepTheme(KeepPalette.keep),
        home: PreferencesPage(
          saved,
          (k, v) async {
            saved[k] = v;
          },
          portrait,
          {
            'portrait.size': () async {},
            for (final group in settingsLinks.values)
              for (final id in group.keys) id: () async {},
          },
          initial: 'Voice',
        ),
      ),
    );
    Future<void> choose(String label) async {
      final item = label == 'Fully refine'
          ? find.widgetWithText(MenuItemButton, label)
          : find.text(label).last;
      await tester.ensureVisible(item);
      await tester.pumpAndSettle();
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    await choose('Normal');
    await choose('1.25×');
    expect(saved['speechRate'], '1.25');
    await choose('Read new replies aloud');
    expect(saved['readReplies'], 'on');
    if (Platform.isWindows) {
      await choose('Dictation');
      await choose('No refinement');
      await choose('Fully refine');
      expect(saved['refinement'], 'full');
    }
  });

  group('cloud speech requests', () {
    test('an impossible byte limit fails instead of looping', () {
      expect(() => speechPieces('😀', limit: 3).toList(), throwsArgumentError);
    });
    void holds(String prose, int limit) {
      final pieces = speechPieces(prose, limit: limit).toList();
      expect(pieces.join(), prose);
      for (final piece in pieces) {
        expect(piece, isNotEmpty);
        expect(utf8.encode(piece).length, lessThanOrEqualTo(limit));
      }
    }

    test('text within the limit is one request', () {
      expect(speechPieces('A short line.').toList(), ['A short line.']);
      expect(speechPieces('').toList(), isEmpty);
    });

    test('a long passage is cut after a space or a line break', () {
      final prose = List.filled(900, 'word and another').join(' ');
      final pieces = speechPieces(prose).toList();
      expect(pieces.length, greaterThan(1));
      holds(prose, 3900);
      for (final piece in pieces.take(pieces.length - 1)) {
        expect(piece, endsWith(' '));
      }
      expect(speechPieces('one two\nthree four', limit: 10).toList(), [
        'one two\n',
        'three four',
      ]);
    });

    test('a space that falls exactly on the limit stays within it', () {
      // Ten bytes, then a space as the eleventh.
      expect(speechPieces('abcde fghi jkl', limit: 10).toList(), [
        'abcde ',
        'fghi jkl',
      ]);
      holds('abcdefghij klmno', 10);
    });

    test('text without spaces is cut between characters, never inside one', () {
      holds('日本語のテキストを読み上げます' * 40, 100);
      holds('😀' * 60, 10);
      holds('A. \uFEFFhome', 7);
      holds('é' * 51, 10);
      expect(speechPieces('😀😀😀', limit: 10).toList(), ['😀😀', '😀']);
    });
  });
}
