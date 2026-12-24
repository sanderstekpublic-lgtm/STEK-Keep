import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'sync.dart';
import 'vault.dart';

// The native scheduler grants a bounded opportunity to sync. A visible or
// backgrounded Activity already owns its VaultSync; a cold process instead
// runs the same ledger in a headless engine. The activity waits for that
// engine to close before opening the active vault.
const _channel = MethodChannel('keep/background-sync');
VaultSync? _bound;

Future<void> waitForAndroidSync() async {
  if (Platform.isAndroid) await _channel.invokeMethod<void>('awaitIdle');
}

Future<void> scheduleAndroidSync(bool paired) async {
  if (await _channel.invokeMethod<bool>('schedule', paired) != true) {
    throw StateError(
      'Android declined background sync. Keep can still sync while open. Reopen Keep to try again.',
    );
  }
}

void bindAndroidSync(VaultSync sync) {
  _bound = sync;
  _channel.setMethodCallHandler((call) async {
    if (_bound != sync) return false;
    if (call.method == 'stop') {
      // The scheduler can stop its job as the room becomes visible. Interrupt
      // only background work here because this engine also serves the owner's
      // foreground sync.
      final state = WidgetsBinding.instance.lifecycleState;
      if (state != AppLifecycleState.resumed &&
          state != AppLifecycleState.inactive) {
        sync.interruptSync();
      }
      return true;
    }
    if (call.method != 'run') return false;
    final previous = sync.remoteChanges;
    try {
      await sync.sync();
      return {'success': true, 'changes': sync.remoteChanges - previous};
    } on SyncFailure {
      return false;
    }
  });
  _channel.invokeMethod<void>('ready');
}

void unbindAndroidSync(VaultSync sync) {
  if (_bound != sync) return;
  _bound = null;
  _channel.setMethodCallHandler(null);
  _channel.invokeMethod<void>('notReady');
}

@pragma('vm:entry-point')
Future<void> keepBackgroundSync() async {
  WidgetsFlutterBinding.ensureInitialized();
  Vault? vault;
  VaultSync? sync;
  var success = false, paired = true, stopping = false;
  _channel.setMethodCallHandler((call) async {
    if (call.method == 'stop') {
      stopping = true;
      sync?.interruptSync();
    }
    return null;
  });
  try {
    vault = await Vault.active();
    sync = VaultSync(vault);
    paired = await sync.pairingCode() != null;
    if (!stopping) await sync.finishRetirements();
    if (paired && !stopping) await sync.sync();
    success = !stopping;
  } catch (_) {
    // The persisted job is retried on a future scheduler opportunity. The
    // foreground session still reports concrete failures in Device sync.
  } finally {
    final changes = sync?.remoteChanges ?? 0;
    try {
      sync?.close();
      await vault?.close();
    } catch (_) {
      success = false;
    }
    await _channel.invokeMethod<void>('complete', {
      'success': success,
      'paired': paired,
      'changes': changes,
    });
  }
}
