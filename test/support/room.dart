// A throwaway vault with invented Figures, and what a widget test needs to
// drive the whole app over it. Nothing here reads a real vault.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keep/first_start.dart' show passFirstStart;
import 'package:keep/main.dart' show KeepApp;
import 'package:keep/providers.dart';
import 'package:keep/studio.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'fakes.dart';

/// Gives every test of a file its own empty data folder and key store. Both
/// are replaced before each test, so read them inside one.
({Directory Function() root, MemoryStore Function() store})
useThrowawayVault() {
  late Directory root;
  late MemoryStore store;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('keep-test-');
    await Directory('${root.path}/support').create(recursive: true);
    await Directory('${root.path}/temp').create(recursive: true);
    PathProviderPlatform.instance = TempPaths(root.path);
    FlutterSecureStoragePlatform.instance = store = MemoryStore();
  });
  tearDown(() => root.delete(recursive: true));
  return (root: () => root, store: () => store);
}

extension RoomTester on WidgetTester {
  /// Lets SQLite's worker answer, one 16 ms frame at a time, until [ready].
  Future<void> until(bool Function() ready, String what) async {
    final clock = Stopwatch()..start();
    while (!ready()) {
      if (clock.elapsed > const Duration(seconds: 10)) {
        fail('Timed out waiting for $what');
      }
      await runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await pump(const Duration(milliseconds: 16));
    }
  }

  /// Waits for [work] while frames run. A vault closes this way, never through
  /// [runAsync]: a database worker that a widget's own read started reports its
  /// end inside the fake clock, which stands still during [runAsync].
  Future<T> settle<T>(Future<T> work, String what) async {
    var done = false;
    final result = work.whenComplete(() => done = true);
    await until(() => done, what);
    return result;
  }

  /// Real time for photo reads and decodes, then every animation to its end.
  Future<void> rest() async {
    for (var n = 0; n < 12; n++) {
      await runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await pump(const Duration(milliseconds: 50));
    }
    await pumpAndSettle();
  }

  dynamic get studio => state(find.byType(KeepStudio, skipOffstage: false));

  Future<void> startApp() async {
    final program = (await runAsync(
      () => ui.FragmentProgram.fromAsset('shaders/midnight.frag'),
    ))!;
    await pumpWidget(KeepApp(program));
  }

  /// Starts the app where the first start was never passed.
  Future<void> openFirstStart() async {
    await startApp();
    await until(
      () => find.text('Welcome to Keep').evaluate().isNotEmpty,
      'the first start',
    );
    await rest();
  }

  /// Opens a row of the first start and picks [name] from its list.
  Future<void> choosePlace(String row, String name) async {
    await tap(find.text(row));
    await pumpAndSettle();
    await enterText(find.byType(TextField), name.toLowerCase());
    await pumpAndSettle();
    await tap(find.widgetWithText(ListTile, name));
    await pumpAndSettle();
  }

  /// Starts the whole app over the vault in the test's data folder, past the
  /// first start.
  Future<void> openApp() async {
    await runAsync(passFirstStart);
    await startApp();
    await until(
      () => find.byType(KeepStudio).evaluate().isNotEmpty && studio.loaded,
      'the room',
    );
    await rest();
  }

  Future<void> closeApp() async {
    final vault = widget<KeepStudio>(
      find.byType(KeepStudio, skipOffstage: false),
    ).vault;
    await pumpWidget(const SizedBox());
    await settle(vault.close(), 'the vault to close');
  }
}

/// The app's own fonts and icons in place of the test font's boxes.
Future<void> loadFonts() async {
  final manifest = jsonDecode(await rootBundle.loadString('FontManifest.json'));
  for (final family in manifest as List) {
    final loader = FontLoader(family['family'] as String);
    for (final font in family['fonts'] as List) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}

/// A plain picture with a wide bright shape, so a wrong crop shows.
Future<List<int>> invented(Color top, Color bottom, {ui.Size? size}) async {
  final area = size ?? const ui.Size(600, 800);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Offset.zero & area,
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, Offset(0, area.height), [
        top,
        bottom,
      ]),
  );
  canvas.drawOval(
    Rect.fromCenter(
      center: Offset(area.width / 2, area.height * .42),
      width: area.width * .5,
      height: area.height * .45,
    ),
    Paint()..color = const Color(0xffe8d9c8),
  );
  final image = await recorder.endRecording().toImage(
    area.width.toInt(),
    area.height.toInt(),
  );
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}

const _asks = [
  'Did the ferry come in before the fog did?',
  'What did the captain say?',
  'Leave the lantern lit. I am on my way up from the harbour with the bread and the rope you asked for.',
  'Tell me about the chart on the wall.',
];
const _answers = [
  '*She sets the lantern on the sill and looks at you, **really** looks, before she answers.* It did, barely. The harbour bell rang twice.\n\nYou should have heard the captain.',
  '"Never again," mostly. *She laughs into her sleeve.* That is what every autumn sounds like.',
  '*The door is already open when you reach the step.*\n\nYou are soaked through. Sit by the stove.',
  'My grandmother drew it. Half of those rocks have moved since.\n\n- The red line is the winter route.\n- The small cross is where she lost her ring.',
];

/// Adds [turns] messages under [figure] as one branch and opens its end. The
/// times are fixed in a past year, so what a screen says never depends on the
/// day a test runs.
Future<String?> talk(
  Vault vault,
  String figure,
  int turns, {
  String tag = 'm',
  String? parent,
  DateTime? start,
}) async {
  final from = start ?? DateTime(2025, 3, 3, 18, 5);
  await vault.db.writeTransaction((tx) async {
    for (var i = 0; i < turns; i++) {
      final id = '$tag$i';
      await tx.execute(
        'INSERT INTO messages(id,figure,parent,role,body,created) VALUES(?,?,?,?,?,?)',
        [
          id, figure, parent, //
          i.isEven ? 'user' : 'assistant',
          (i.isEven ? _asks : _answers)[(i ~/ 2) % _asks.length],
          from.add(Duration(hours: i * 7)).microsecondsSinceEpoch,
        ],
      );
      parent = id;
    }
    await tx.execute('UPDATE figures SET head=? WHERE id=?', [parent, figure]);
  });
  return parent;
}

/// Three invented Figures: Nell with a portrait, a long chat and favorites,
/// Osric whose last message has no reply yet, and Wren without any chat.
Future<void> seedVault() async {
  final vault = await Vault.open();
  final red = await invented(const Color(0xffb5562f), const Color(0xff2a120c));
  final blue = await invented(const Color(0xff3f74a8), const Color(0xff0c1624));
  await vault.db.writeTransaction((tx) async {
    for (final (id, name) in [
      ('nell', 'Nell'), ('osric', 'Osric'), ('wren', 'Wren'), //
    ]) {
      await Figure(id: id, name: name, soul: 'You are $name.').insert(tx);
    }
    for (final (id, photo) in [('nell', red), ('osric', blue)]) {
      await tx.execute(
        "INSERT INTO assets(id,figure,kind,name,body) VALUES(?,?,'photo','p.png',?)",
        ['$id-photo', id, photo],
      );
      await tx.execute('UPDATE figures SET portrait=? WHERE id=?', [
        '$id-photo', id, //
      ]);
    }
    await tx.execute(
      "INSERT INTO preferences VALUES('profile.birthdate','1990-01-01')",
    );
  });
  await talk(vault, 'nell', 24);
  await talk(vault, 'osric', 5, tag: 'o');
  for (final id in ['m3', 'm12', 'm23']) {
    await vault.setFavorite('nell', id, true);
  }
  for (final id in ['wren', 'osric', 'nell']) {
    await vault.rememberRoom(id);
  }
  await vault.close();
}

/// Points every model at [endpoint], a provider on this machine.
Future<void> useProvider(Vault vault, String endpoint) async {
  await ProviderAccount.store(
    'lab',
    ProviderAccount(
      ProviderConfig({
        'version': 1,
        'name': 'Lab',
        'id': 'lab',
        'researched': '2026-12-07',
        'sources': ['https://example.com/docs'],
        'protocol': 'chat-completions',
        'endpoint': endpoint,
        'stream': 'sse',
        'auth': 'none',
        'parameters': ['max_tokens'],
      }),
      '',
      null,
      1,
    ),
  );
  for (final role in ModelRole.values) {
    await vault.saveModel(
      everyFigureId,
      const ModelSettings(endpoint: 'provider:lab', model: 'test'),
      role: role,
    );
  }
}

/// A provider on this machine that answers only when a test says so.
class FakeProvider {
  FakeProvider._(this._server) {
    _server.listen((request) async {
      requests.add(await utf8.decodeStream(request));
      _open.add(request.response);
    });
  }
  final HttpServer _server;
  final requests = <String>[];
  final _open = <HttpResponse>[];

  static Future<FakeProvider> start(WidgetTester t) async {
    final old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    // The server belongs to real time, so runAsync can wait for it.
    final fake = (await t.runAsync(
      () async => FakeProvider._(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      ),
    ))!;
    addTearDown(() => fake._server.close(force: true));
    return fake;
  }

  String get endpoint => 'http://127.0.0.1:${_server.port}/v1/chat/completions';

  /// Answers every request that waits.
  Future<void> reply(WidgetTester t, String text) => _answer(t, (response) {
    response.headers.contentType = ContentType('text', 'event-stream');
    for (final choice in [
      {
        'delta': {'content': text},
      },
      {'delta': <String, Object?>{}, 'finish_reason': 'stop'},
    ]) {
      response.write(
        'data: ${jsonEncode({
          'choices': [choice],
        })}\n\n',
      );
    }
  });

  /// Refuses them. A 5xx would also block the host for a while.
  Future<void> fail(WidgetTester t) => _answer(t, (response) {
    response
      ..statusCode = 400
      ..write('{"error":{"message":"No."}}');
  });

  Future<void> _answer(
    WidgetTester t,
    void Function(HttpResponse response) write,
  ) async {
    await t.until(() => _open.isNotEmpty, 'a request');
    await t.runAsync(() async {
      for (final response in _open.toList()) {
        _open.remove(response);
        write(response);
        // The owner may have stopped this one.
        await response.close().catchError((Object _) => null);
      }
    });
  }
}
