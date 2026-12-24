// An idle room draws nothing.
import 'dart:ui' show AppLifecycleState;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';

import 'support/room.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  useThrowawayVault();
  setUpAll(loadFonts);

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('an idle room asks for no frame on ${platform.name}', (
      t,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = platform == TargetPlatform.android
            ? const Size(384, 832)
            : const Size(1440, 900);
        addTearDown(t.view.reset);
        await t.runAsync(seedVault);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await t.openApp();
        var frames = 0;
        for (var n = 0; n < 60; n++) {
          await t.pump(const Duration(milliseconds: 100));
          if (binding.hasScheduledFrame) frames++;
        }
        expect(frames, 0, reason: '${binding.transientCallbackCount} tickers');
        await t.closeApp();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
