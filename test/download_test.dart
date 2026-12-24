import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show failureText;
import 'package:keep/attachments.dart';
import 'package:keep/blackflag.dart';
import 'package:keep/figure_card.dart';
import 'package:keep/figure_file.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/fakes.dart';

// Exercise each wait independently with Flutter's virtual clock. The installer's
// force-close of the real client owns socket cleanup after either timeout.
class _Client extends Fake implements HttpClient {
  final _Request request;
  _Client(this.request);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => request;
}

class _Request extends Fake implements HttpClientRequest {
  final Future<HttpClientResponse> response;
  _Request(this.response);

  @override
  set followRedirects(bool _) {}

  @override
  Future<HttpClientResponse> close() => response;
}

class _Redirect extends Fake implements HttpClientResponse {
  @override
  bool get isRedirect => true;
  @override
  HttpHeaders get headers => _Location();
  @override
  Future<T> drain<T>([T? futureValue]) => Completer<T>().future;
}

// Sends every request on to the next one.
class _Loop extends _Redirect {
  @override
  Future<T> drain<T>([T? futureValue]) async => futureValue as T;
}

// As on Ubuntu, where the temporary folder is not the account's own.
class _SharedTemp extends TempPaths {
  _SharedTemp(super.root);
  @override
  Future<String?> getTemporaryPath() async => '$root/shared';
}

class _Location extends Fake implements HttpHeaders {
  @override
  String? value(String name) =>
      name == HttpHeaders.locationHeader ? '/asset' : null;
}

void main() {
  for (final phase in ['response headers', 'redirect body']) {
    testWidgets('model download times out waiting for $phase', (tester) async {
      final response = phase == 'response headers'
          ? Completer<HttpClientResponse>().future
          : Future<HttpClientResponse>.value(_Redirect());
      final result = publicDownload(
        _Client(_Request(response)),
        Uri.https('example.org', '/model'),
      );
      final checked = expectLater(result, throwsA(isA<TimeoutException>()));
      await tester.pump();
      await tester.pump(const Duration(minutes: 2));
      await checked;
    });
  }

  // The update check downloads through here too, so no model is named.
  test('a refused download does not speak of models', () async {
    Future<String> refused(Uri uri) async {
      try {
        await publicDownload(_Client(_Request(Future.value(_Loop()))), uri);
      } on FormatException catch (e) {
        return failureText(e);
      }
      fail('Keep followed $uri.');
    }

    expect(
      await refused(Uri.http('example.org', '/release')),
      'Downloads require HTTPS.',
    );
    expect(
      await refused(Uri.https('example.org', '/release')),
      'Too many download redirects.',
    );
  });

  group('Files from outside', () {
    late Directory root;
    setUp(
      () async => root = await Directory.systemTemp.createTemp('keep-files-'),
    );
    tearDown(() => root.delete(recursive: true));

    Future<TurnFile> attach(String name, List<int> bytes) async {
      final file = File('${root.path}/$name');
      await file.writeAsBytes(bytes);
      return TurnFile.read(XFile(file.path));
    }

    Future<String> refusedFile(String name, List<int> bytes) async {
      try {
        await attach(name, bytes);
      } on FormatException catch (e) {
        return failureText(e);
      }
      fail('Keep accepted $name.');
    }

    // Slow color changes with fine grain, as in a photo.
    Future<Uint8List> photo(int width, int height) async {
      final grain = Random(3);
      final pixels = Uint8List(width * height * 4);
      for (var i = 0; i < pixels.length; i++) {
        pixels[i] = i % 4 == 3
            ? 255
            : 64 + (i ~/ 4) % width * 96 ~/ width + grain.nextInt(32);
      }
      final decoded = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        pixels,
        width,
        height,
        ui.PixelFormat.rgba8888,
        decoded.complete,
      );
      final image = await decoded.future;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return Uint8List.sublistView(png!);
    }

    test('text in another encoding says what to do', () async {
      expect(
        await refusedFile('note.txt', [0xff, 0xfe, 0x41, 0]),
        'This text file is not UTF-8. Save it as UTF-8 and attach it again.',
      );
      expect((await attach('note.txt', utf8.encode('née'))).image, isFalse);
    });

    test('a picture Keep cannot decode says so', () async {
      const unreadable =
          'Keep cannot read this picture. It may be damaged, or its name may '
          'not match its format.';
      expect(
        await refusedFile('dock.png', utf8.encode('not a picture')),
        unreadable,
      );
    });

    test('a detailed photo is made small enough to attach', () async {
      final file = await attach('dock.png', await photo(2000, 1500));
      expect(file.mime, 'image/png');
      expect(file.bytes.length, lessThanOrEqualTo(2 * 1024 * 1024));
    });

    Future<EditableFigure> readZip(List<int> bytes) async {
      final zip = File('${root.path}/figure.zip');
      await zip.writeAsBytes(bytes);
      return EditableFigure.read(zip.path);
    }

    Future<String> refusedZip(List<int> bytes) async {
      try {
        await readZip(bytes);
      } on FormatException catch (e) {
        return failureText(e);
      }
      fail('Keep accepted the ZIP.');
    }

    Uint8List zipped(Map<String, List<int>> files) {
      final archive = Archive();
      for (final MapEntry(:key, :value) in files.entries) {
        archive.addFile(
          ArchiveFile.bytes(key, Uint8List.fromList(value))
            ..compression = CompressionType.none,
        );
      }
      return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
    }

    String card([List<CardPhoto> photos = const []]) => writeFigureCard(
      FigureCard(
        const {'name': 'Nell', 'soul': 'You are Nell.'},
        photos,
        const {},
      ),
    );

    test('a Figure ZIP that is refused names the cause', () async {
      expect(
        await refusedZip(
          zipped({'Nell/$figureCardName': utf8.encode(card())}),
        ),
        contains('top level'),
      );
      expect(
        await refusedZip(
          // A comment that ends in é, as a Windows code page writes it.
          zipped({
            figureCardName: [...utf8.encode(card()), ...latin1.encode('# é')],
          }),
        ),
        'Keep Figure.yaml is not UTF-8 text. Save it as UTF-8 and compress '
        'the files again.',
      );
      expect(
        await refusedZip(
          zipped({figureCardName: utf8.encode('format: 1\nname: "Nell"\n')}),
        ),
        contains('a Story'),
      );
      expect(
        await refusedZip(
          zipped({
            figureCardName: utf8.encode(card()),
            'notes.txt': utf8.encode('x'),
          }),
        ),
        contains('“notes.txt”'),
      );
    });

    test('a photo damaged inside the ZIP is refused', () async {
      const picture = 'a lantern on the dock';
      final zip = zipped({
        figureCardName: utf8.encode(
          card(const [
            (
              file: 'photos/0.png',
              kind: 'photo',
              name: 'dock.png',
              portrait: false,
            ),
          ]),
        ),
        'photos/0.png': utf8.encode(picture),
      });
      expect((await readZip(zip)).assets.single.bytes, utf8.encode(picture));
      zip[latin1.decode(zip).indexOf(picture)] ^= 1;
      expect(
        await refusedZip(zip),
        'This ZIP is damaged. Export the Figure again.',
      );
    });

    // The directory declares no size, and the entry's own trailer 64 MiB. The
    // data is not valid deflate, so only a check made before inflating it can
    // name the size.
    test('a size the directory does not declare is not inflated', () async {
      List<int> n(int value, int bytes) => [
        for (var i = 0; i < bytes; i++) value >> (8 * i) & 0xff,
      ];
      final name = utf8.encode(figureCardName), data = List.filled(20, 0xff);
      final entry = [
        ...n(0x04034b50, 4), ...n(20, 2), ...n(8, 2), ...n(8, 2), ...n(0, 4), //
        ...n(0, 4), ...n(0, 4), ...n(0, 4), ...n(name.length, 2), ...n(0, 2),
        ...name, ...data,
        ...n(0x08074b50, 4), ...n(0, 4), ...n(data.length, 4),
        ...n(64 << 20, 4),
      ];
      final directory = [
        ...n(0x02014b50, 4), ...n(20, 2), ...n(20, 2), ...n(8, 2), //
        ...n(8, 2), ...n(0, 4), ...n(0, 4), ...n(data.length, 4), ...n(0, 4),
        ...n(name.length, 2), ...n(0, 2), ...n(0, 2), ...n(0, 2), ...n(0, 2),
        ...n(0, 4), ...n(0, 4), ...name,
      ];
      expect(
        await refusedZip([
          ...entry, ...directory, //
          ...n(0x06054b50, 4), ...n(0, 4), ...n(1, 2), ...n(1, 2),
          ...n(directory.length, 4), ...n(entry.length, 4), ...n(0, 2),
        ]),
        'Incorrect size for “Keep Figure.yaml”.',
      );
    });

    test('an export is staged in a folder of this account', () async {
      PathProviderPlatform.instance = _SharedTemp(root.path);
      await withExportStage('export', (file) async {
        expect(
          file.path,
          startsWith('${root.path}/${Platform.isLinux ? 'temp' : 'shared'}/'),
        );
      });
    });
  });
}
