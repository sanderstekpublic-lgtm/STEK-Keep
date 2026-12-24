import 'dart:io';
import 'dart:ui' show FragmentProgram;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show BasicMessageChannel, StringCodec;
import 'studio.dart';
import 'first_start.dart';
import 'android_sync.dart' as background;
import 'cloned_voice.dart' show sweepInstalls;
import 'appearance.dart';
import 'vault.dart';
import 'backup.dart' show VaultRecovery;
import 'figure_file.dart' show removeInterruptedExports;
import 'picked_file.dart' show removeSelectionCopies;
import 'navigation.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'lab.dart';
import 'keyboard_shortcuts.dart';

@pragma('vm:entry-point')
Future<void> keepBackgroundSync() => background.keepBackgroundSync();

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kDebugMode) {
    final present = FlutterError.onError;
    FlutterError.onError = (details) {
      recordLabError(details.exception);
      present?.call(details);
    };
  }
  if (Platform.isWindows) {
    // The first HTTPS turn would stall a frame while Dart enumerates the
    // Windows root stores. Warm the same context before the first room frame.
    SecurityContext.defaultContext;
    const BasicMessageChannel<String>(
      'keep/close',
      StringCodec(),
    ).setMessageHandler(
      (_) async => (await WidgetsBinding.instance.handleRequestAppExit()).name,
    );
  }
  await background.waitForAndroidSync();
  keepNavigation.start();
  runApp(KeepApp(await FragmentProgram.fromAsset('shaders/midnight.frag')));
}

class KeepApp extends StatefulWidget {
  final FragmentProgram midnight;
  const KeepApp(this.midnight, {super.key});
  @override
  State<KeepApp> createState() => _KeepAppState();
}

class _KeepAppState extends State<KeepApp> {
  // First-frame default must agree with the room's inherited palette. An
  // intermediate legacy theme followed by an animated preference update caused
  // a startup flash, since fixed. A saved explicit choice still wins once
  // read; don't persist this fallback as if the owner had picked it.
  KeepAppearance appearance = appearanceOf(const {});
  void changeAppearance(KeepAppearance next) {
    if (next != appearance) setState(() => appearance = next);
  }

  // A process kill skips every cleanup in a finally block. Before the vault
  // opens, remove what an interrupted operation left behind. A sweep that
  // cannot tell whether a leftover is still in use throws instead of skipping
  // it: VaultRecovery shows the cause and Try again runs the sweeps again,
  // where skipping would leave conversation text or a vault key on disk
  // without a word.
  Future<Vault> openVault() async {
    try {
      await Vault.removeInterruptedRestores();
      await removeInterruptedExports();
      await removeSelectionCopies();
      await sweepInstalls();
      firstStart = await firstStartDue();
      return await Vault.active();
    } catch (error) {
      if (kDebugMode) recordLabError(error);
      rethrow;
    }
  }

  bool firstStart = false;
  late Future<Vault> opened = openVault();
  // Changing the active profile recreates the room. Its departing session still
  // owns its database handle until drafts, sync and in-flight requests settle.
  // Closing it during the widget swap races those writers.
  Future<void> switchVault(Vault next, Future<void> settled) async {
    final previous = await opened;
    if (mounted) {
      setState(() {
        opened = Future.value(next);
      });
    }
    try {
      await settled;
    } finally {
      await previous.close();
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Keep',
    navigatorObservers: [keepNavigation],
    builder: (_, child) => CallbackShortcuts(
      bindings: {
        KeepShortcut.tools.binding: () {
          keepNavigation.destinations?.call()?['tools']?.call();
        },
        KeepShortcut.back.binding: () {
          keepNavigation.navigator?.maybePop();
        },
      },
      child: KeepSurfaces(
        widget.midnight,
        appearance.background,
        glow: litGlow(appearance.palette.glow, appearance.glow),
        // Above the navigator, so dialogs and menus follow too.
        child: TextSized(appearance.text, child: child!),
      ),
    ),
    debugShowCheckedModeBanner: false,
    theme: keepTheme(appearance.palette),
    themeAnimationStyle: AnimationStyle.noAnimation,
    home: FutureBuilder(
      future: opened,
      builder: (context, s) => switch (s) {
        // Each failure gets a fresh screen with a fresh list of vaults.
        AsyncSnapshot(:final error?) => VaultRecovery(
          error,
          () => setState(() {
            opened = openVault();
          }),
          (next) => setState(() {
            opened = Future.value(next);
          }),
          key: ObjectKey(error),
        ),
        AsyncSnapshot(:final data?) when firstStart => FirstStart(
          data,
          () => setState(() => firstStart = false),
        ),
        AsyncSnapshot(:final data?) => KeepStudio(
          data,
          switchVault,
          changeAppearance,
          key: ValueKey(data.profile),
        ),
        _ => const Scaffold(body: Center(child: CircularProgressIndicator())),
      },
    ),
  );
}
