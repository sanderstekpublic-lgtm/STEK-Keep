import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart' show failureText;
import 'package:keep/updates.dart';

import 'support/fakes.dart';

void main() {
  test('the build Keep reports is the one pubspec.yaml releases', () {
    final line = File(
      'pubspec.yaml',
    ).readAsLinesSync().firstWhere((l) => l.startsWith('version: '));
    expect(line.trim(), 'version: $keepVersion+$keepBuild');
    expect(
      File('PRODUCT-VERSION.md').readAsLinesSync().first.trim(),
      releaseName((
        stage: keepStage,
        version: keepVersion,
        build: keepBuild,
      )).replaceFirst('Keep ', '# Keep — '),
    );
  });

  test('a release record is read and anything else is refused', () {
    final next = parseRelease({
      'version': '9.0.1',
      'stage': 'K',
      'build': keepBuild + 1,
      'sourceRevision': 'ignored',
      'files': [],
    });
    expect(releaseName(next), 'Keep K9.0.1');
    for (final (stage, version, name) in [
      ('K', '1.0.0', 'Keep K1.0'),
      ('K', '1.10.0', 'Keep K1.10'),
      ('K', '2.0.0', 'Keep K2.0'),
      ('RC', '2.0.1', 'Keep RC 2.0.1'),
    ]) {
      expect(releaseName((stage: stage, version: version, build: 1)), name);
    }
    expect(newer(next), isTrue);
    expect(
      newer((stage: keepStage, version: keepVersion, build: keepBuild)),
      isFalse,
    );
    // The release candidates had higher numbers. Only the build decides.
    expect(newer((stage: 'RC', version: '2.1.6', build: 2132)), isFalse);
    for (final bad in <Object?>[
      null,
      'RC 1.0.0',
      {'version': '1.0', 'stage': 'RC', 'build': 5},
      {'version': '1.0.0', 'stage': 'RC', 'build': '5'},
      {'version': '1.0.0', 'stage': 'RC 2', 'build': 5},
      {'version': '1.0.0/../x', 'stage': 'RC', 'build': 5},
      {'version': '1.0.0', 'stage': 'RC', 'build': 0},
      {'version': '1.0.0', 'build': 5},
    ]) {
      expect(() => parseRelease(bad), throwsFormatException, reason: '$bad');
    }
  });

  test('a page in place of the release record is not quoted', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      req.response.write('<html><body>Sign in to the harbour</body></html>');
      await req.response.close();
    });
    final old = HttpOverrides.current;
    HttpOverrides.global = ServedHere('github.com', server.port);
    addTearDown(() => HttpOverrides.global = old);
    Object? failure;
    try {
      await latestRelease();
    } catch (e) {
      failure = e;
    }
    expect(
      failureText(failure!),
      'GitHub returned something other than Keep’s release record.',
    );
  });

  test('the Android download is the named release file', () {
    expect(
      apkLink((stage: 'K', version: '1.2.3', build: 9)),
      'https://github.com/sanderstekpublic-lgtm/STEK-Keep/releases/download/v1.2.3/Keep-K-1.2.3-Android-arm64.apk',
    );
  });
}
