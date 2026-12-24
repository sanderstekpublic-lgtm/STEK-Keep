import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart'
    show kDebugMode, mapEquals, setEquals, visibleForTesting;
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart';
import 'conversation.dart';
import 'editors.dart';
import 'appearance.dart';
import 'room_tools.dart';
import 'what_if.dart';
import 'composer_menu.dart';
import 'navigation.dart';
import 'lab.dart';
import 'recollection.dart' show savedReplyLanguage;
import 'soul_engine.dart';
import 'preferences.dart';
import 'enthusiast_stats.dart';
import 'host_controls.dart';
import 'host_health.dart';
import 'providers.dart';
import 'wandering.dart';
import 'figure_reply.dart' show spokenReply;
import 'favorites.dart';
import 'keep_menu.dart';
import 'room_header.dart';
import 'transcript.dart';
import 'vault.dart';
import 'backup.dart';
import 'figure_file.dart';
import 'figure_import.dart';
import 'opening.dart';
import 'diary.dart';
import 'help.dart';
import 'keyboard_shortcuts.dart';
import 'media.dart';
import 'dictation.dart';
import 'dart:io';
import 'dart:ui' show AppExitResponse;
import 'attachments.dart';
import 'voice.dart';
import 'weather.dart';
import 'voice_page.dart';
import 'dart:async';
import 'dart:convert';
import 'package:sqlite_async/sqlite_async.dart' show SqliteReadContext;
import 'figure_rail.dart';
import 'sync.dart';
import 'android_sync.dart';
import 'sync_page.dart';
import 'updates.dart';

// Characters of conversation kept across rooms: a five-hundredth of the
// device's memory where the platform reports it (Android, Ubuntu), within
// fixed limits. The open room is kept whatever its size.
@visibleForTesting
final int roomBudget = () {
  const least = 4 << 20, most = 32 << 20;
  if (!Platform.isAndroid && !Platform.isLinux) return most;
  try {
    final total = RegExp(
      r'MemTotal:\s+(\d+) kB',
    ).firstMatch(File('/proc/meminfo').readAsStringSync());
    if (total == null) return least;
    return (int.parse(total[1]!) * 1024 ~/ 512).clamp(least, most);
  } on FileSystemException {
    return least;
  }
}();

/// Holds a finished warm-up read before it is cached, so a test can commit a
/// change in between. Null outside tests.
@visibleForTesting
Future<void> Function(String room)? debugBeforeWarmKeep;

class KeepStudio extends StatefulWidget {
  final Vault vault;
  final Future<void> Function(Vault, Future<void>) switchVault;
  final ValueChanged<KeepAppearance> onAppearance;
  final SoulWriter compile;
  const KeepStudio(
    this.vault,
    this.switchVault,
    this.onAppearance, {
    super.key,
    this.compile = compileSoul,
  });
  @override
  State<KeepStudio> createState() => _KeepStudioState();
}

// The room is a projection of committed SQLite state plus transient UI state.
// Keep one Conversation, sync coordinator and Voice for this vault's lifetime.
// current/head can change while a request, reader or speech action is in flight;
// they are not a reliable handle to the Figure that originally began that work.
// A vault switch must stop scheduling and drain these owners before closing DB.
class _KeepStudioState extends State<KeepStudio> with WidgetsBindingObserver {
  late final deviceSync = VaultSync(
    widget.vault,
    forgetEvidence: session.forgetEvidence,
  );
  Timer? writingTimer;
  bool _departing = false;
  bool get _visible => const {
    AppLifecycleState.resumed,
    AppLifecycleState.inactive,
  }.contains(WidgetsBinding.instance.lifecycleState);
  // Windows reports a minimized window as hidden, and no scheduler reconciles
  // for a desktop process. It exchanges changes for as long as it runs. A
  // hidden Android app leaves that to KeepSyncJob.
  bool get _exchanging => !Platform.isAndroid || _visible;
  // Foreground replication is independent of paid Director work. A long
  // reflection must not delay incoming edits or delay publishing local turns.
  Future<void> awayWriting() async {
    if (_departing || !mounted || !_visible) return;
    try {
      // The foreground coordinator handles replication. An eligible
      // reflection syncs before taking its writing lease.
      await session.runAwayWriting(deviceSync);
    } on SyncFailure {
      // Device sync owns the status and diagnostic.
    } catch (e) {
      if (!mounted || _departing) return;
      // The Figure it was for is seldom the one on screen.
      final of = figures
          .where(
            (f) => session.evidence.any(
              (r) => r.figure == f.id && identical(r.failure, e),
            ),
          )
          .firstOrNull;
      final failed =
          'Automatic daily reflection failed${of == null ? '' : ' for ${of.name}'}. ${failureText(e)}';
      // A failed reply keeps its notice, which holds Undo and Change host.
      if (error == null) {
        setState(() => error = failed);
      } else {
        notify(context, failed);
      }
    }
  }

  void _remoteChanged() {
    if (!mounted || _departing) return;
    unawaited(refresh());
    // A peer may have deleted or replaced a voice sample the engine holds.
    unawaited(guarded(() => voice.forgetRemovedSamples(widget.vault)));
  }

  // The platform asks for memory back: keep only the open room, and no idle
  // Pocket TTS engine.
  @override
  void didHaveMemoryPressure() {
    _rooms.removeWhere((id, _) => id != current?.id);
    if (!_departing) unawaited(voice.releaseIdle());
  }

  void _watchWriting() {
    writingTimer ??= Timer.periodic(
      const Duration(seconds: 45),
      (_) => awayWriting(),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_departing) return;
    deviceSync.automatic.foreground(_exchanging);
    if (_visible) {
      _watchWriting();
    } else {
      writingTimer?.cancel();
      writingTimer = null;
      flushDraft();
      unawaited(voice.releaseIdle());
    }
    if (state == AppLifecycleState.resumed) {
      unawaited(awayWriting());
      unawaited(_settleSettings());
    }
    if (_warmPaused && WidgetsBinding.instance.framesEnabled) {
      unawaited(_warmRooms());
    }
  }

  late final session = Conversation(widget.vault)
    ..structural.addListener(redraw);
  void redraw() {
    if (mounted) setState(() {});
  }

  late final Future<void> _settled = Future.wait([
    session.finish(),
    voice.dispose(),
    deviceSync.settled,
    ?_transcriptRead,
    ?_writingDraft,
    ?_modeChange,
  ]).whenComplete(deviceSync.close).then((_) {});
  final attached = <String, List<TurnFile>>{};
  bool _dictating = false;
  Future<void> attach(Figure f, {bool documents = true, bool images = true}) =>
      guarded(() async {
        final file = await chooseTurnFile(
          documents: documents,
          images: images && f.route.acceptsImages,
        );
        if (file == null || !_sameHistory(f)) {
          return;
        }
        if (file.image ? !images || !f.route.acceptsImages : !documents) {
          throw const FormatException('Choose a file of the offered type.');
        }
        final files = attached[f.id] ??= [];
        checkTurnFiles([...files, file]);
        setState(() => files.add(file));
      });

  // Room actions report a failure on the room's error line. The Figure editor
  // and Settings run them too, and cover that line.
  Future<void> guarded(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      setState(() => error = presentFailure(e));
      if (ModalRoute.of(context)?.isCurrent == false) notify(context, e);
    }
  }

  bool _sameHistory(Figure f) =>
      mounted &&
      !_departing &&
      figures.any(
        (r) => r.id == f.id && r.historyGeneration == f.historyGeneration,
      );

  // Finish belongs to the vault. Switching rooms may dispose the microphone
  // while decoding or editing, but the original draft still owns the text.
  Future<void> finishDictation(
    Figure f,
    Refinement mode,
    Future<String> Function() decode,
  ) => session.drained(
    () => guarded(() async {
      final words = await decode();
      if (!_sameHistory(f)) return;
      String text;
      try {
        text = await refineDictation(session, f, mode, words);
      } catch (e) {
        if (!mounted || !_sameHistory(f)) return;
        notify(
          context,
          'Couldn’t refine. Using the original transcript. ${failureText(e)}',
        );
        text = words;
      }
      await _transcriptRead;
      if (!_sameHistory(f)) return;
      // The text field reports only typing to _typedAhead.
      if (session.pendingReplies.containsKey(f.id)) _typedAhead.add(f.id);
      if (current?.id == f.id) {
        addToDraft(f.id, text);
      } else {
        await widget.vault.db.execute(
          """INSERT INTO drafts(figure,body) SELECT id,? FROM figures
             WHERE id=? AND (SELECT generation FROM eras WHERE id=figures.id) IS ?
             ON CONFLICT(figure) DO UPDATE SET body=trim(drafts.body||' '||excluded.body)""",
          [text, f.id, f.historyGeneration],
        );
      }
    }),
  );

  final draft = TextEditingController();
  final draftFocus = FocusNode(debugLabel: 'Room composer');
  Future<void>? _modeChange;
  final scrollback = TranscriptController();
  final transcript = GlobalKey<TranscriptState>();
  final _composer = GlobalKey();
  Set<String> favorites = const {};
  StreamSubscription<Set<String>>? _favoritesWatch;
  String? _favoritesOf;
  String? _openingReply;
  Timer? draftTimer;
  Future<void>? _writingDraft;
  bool _draftFailed = false;

  @override
  Future<AppExitResponse> didRequestAppExit() async =>
      session.pendingReplies.isNotEmpty &&
          !await confirm(
            context,
            'A reply is still arriving',
            detail: 'Closing Keep now loses it.',
            action: 'Close Keep',
          )
      ? AppExitResponse.cancel
      : await _saveBeforeLeaving() ||
            !mounted ||
            // While the save keeps failing, a full disk for one, nothing else
            // would let this window close.
            await confirm(
              context,
              'Close without saving your draft?',
              detail:
                  'Keep could not save what you typed.${error == null ? '' : ' ${failureText(error!)}'}\n\nTo copy the text first, choose Cancel.',
              action: 'Close Keep',
            )
      ? AppExitResponse.exit
      : AppExitResponse.cancel;

  Future<bool> _saveBeforeLeaving() async {
    if (!mounted) return true;
    if (_draftFailed && current != null) writeDraft(current!.id, draft.text);
    // Editing can continue while the database writer is busy.
    Future<void>? pending;
    do {
      flushDraft();
      pending = _writingDraft;
      await pending;
    } while (mounted &&
        (pending != _writingDraft || draftTimer?.isActive == true));
    return !_draftFailed;
  }

  void writeDraft(String id, String text) {
    draftTimer?.cancel();
    _writingDraft = _saveDraft(id, text);
  }

  Future<void> _saveDraft(String id, String text) async {
    try {
      if (text.isEmpty) {
        await widget.vault.db.execute('DELETE FROM drafts WHERE figure=?', [
          id,
        ]);
      } else {
        await widget.vault.db.execute(Vault.saveDraftSql, [text, id]);
      }
      _draftFailed = false;
    } catch (e) {
      if (!mounted) return;
      _draftFailed = current?.id == id && draft.text == text;
      setState(() => error = failureText(e));
    }
  }

  // Assigning draft.text drops the caret, and a focused field then takes the
  // next typed words in front of this text.
  void _setDraft(String text) => draft.value = TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: text.length),
  );

  void addToDraft(String id, String text) {
    _setDraft([draft.text, text].where((s) => s.trim().isNotEmpty).join(' '));
    writeDraft(id, draft.text);
  }

  // Flush under the outgoing Figure ID before switching the composer or
  // disposing the room. A pending debounce would otherwise save the new
  // Figure’s text under the previous owner.
  void flushDraft() {
    final f = current;
    if (f != null && draftTimer?.isActive == true) writeDraft(f.id, draft.text);
  }

  final voice = Voice();
  // The gallery sits on its own route. Share the room's committed snapshot
  // with that route so peer edits appear while the gallery is open.
  final _galleryFigures = ValueNotifier(<Figure>[]);
  List<Figure> get figures => _galleryFigures.value;
  List<RoomGroup> groups = [];
  Figure? current;
  List<Message> messages = [];
  Object? error;
  bool loaded = false;
  bool _readAgain = false;
  String? _requestedFigure;
  Future<void>? _transcriptRead;
  // Rooms read in this run, most recent last. One whose head and history
  // generation are unchanged opens from here without a loading frame, and a
  // changed one reads only what is new. Memory only, gone with the vault.
  final _rooms =
      <
        String,
        ({String? head, String? generation, List<Message> messages, int size})
      >{};
  // History generations from the latest room read, set where that read drops
  // erased and deleted rooms. Warm-up can finish on an older snapshot after
  // the drop, so it caches a room only if it still matches these.
  var _readGenerations = <String, String?>{};
  final _switches = <String>[];

  Future<List<Message>> _history(Figure f, SqliteReadContext snapshot) async {
    final kept = _rooms[f.id];
    final same = kept != null && kept.generation == f.historyGeneration;
    if (same && kept.head == f.head) return kept.messages;
    return widget.vault.history(
      f.id,
      f.head,
      snapshot: snapshot,
      known: same ? kept.messages : const [],
    );
  }

  static int _sizeOf(List<Message> history) =>
      history.fold(0, (sum, m) => sum + m.body.length);
  int get _roomSize => _rooms.values.fold(0, (sum, room) => sum + room.size);

  // The first room in the map gives way first. [ahead] puts one there that was
  // read before it was ever opened, so the likeliest of those, which are read
  // first, stay longest, and visited rooms stay longer still.
  void _keepRoom(Figure f, List<Message> history, {bool ahead = false}) {
    final kept = _rooms.remove(f.id);
    final others = ahead ? Map.of(_rooms) : null;
    if (ahead) _rooms.clear();
    _rooms[f.id] = (
      head: f.head,
      generation: f.historyGeneration,
      messages: history,
      size: kept != null && identical(kept.messages, history)
          ? kept.size
          : _sizeOf(history),
    );
    if (others != null) _rooms.addAll(others);
    var total = _roomSize;
    for (final id in _rooms.keys.toList()) {
      if (total <= roomBudget) break;
      if (id != current?.id && id != f.id) total -= _rooms.remove(id)!.size;
    }
  }

  // After the open room is on screen, read every room the budget holds, the
  // likeliest first: pinned Figures, then the most recently visited. A room
  // not read yet replaces the whole window with the loading frame and builds
  // all of it again, which takes longer than one frame.
  // Each read starts right after a frame in which no animation such as the
  // typing reveal or a fling is running. Its decode still lands when the rows
  // arrive, one chunk the size of a cold open of that room (Vault.history).
  // Not scheduleTask with Priority.idle: while any Ticker is registered the
  // scheduler re-polls a starved idle task with a zero-delay Timer on every
  // event-loop turn (SchedulerBinding._runTasks). That spins a core for the
  // whole animation, and under the widget tests' fake clock it never yields,
  // so the test process grows without bound. endOfFrame schedules no frame
  // while the app is hidden, so warm-up queues only while frames run, stops at
  // the next room once they stop, and didChangeAppLifecycleState starts it
  // again when they return.
  Future<void> _warmRooms() async {
    _warmPaused = false;
    final scheduler = WidgetsBinding.instance;
    final pins = pinnedFigures;
    final likely = [
      for (final id in pins) ...groups.where((g) => g.root.id == id),
      ...groups.where((g) => !pins.contains(g.root.id)).toList()
        ..sort((a, b) => b.resume.opened.compareTo(a.resume.opened)),
    ].map((g) => g.resume.id).where((id) => id != current?.id);
    for (final id in likely) {
      if (!mounted || _departing) return;
      if (_rooms.containsKey(id)) continue;
      if (_roomSize >= roomBudget) return;
      if (!scheduler.framesEnabled) {
        _warmPaused = true;
        return;
      }
      do {
        await scheduler.endOfFrame;
      } while (scheduler.transientCallbackCount > 0 && mounted && !_departing);
      if (!mounted || _departing) return;
      if (!scheduler.framesEnabled) {
        _warmPaused = true;
        return;
      }
      try {
        final (room, history) = await widget.vault.db.readTransaction((
          tx,
        ) async {
          final room = await widget.vault.figure(id, snapshot: tx);
          return (
            room,
            await widget.vault.history(id, room.head, snapshot: tx),
          );
        });
        // kDebugMode is a compile-time constant: a release build drops this
        // call, so the mutable hook can never run there.
        if (kDebugMode) {
          if (debugBeforeWarmKeep case final hold?) await hold(id);
        }
        if (mounted &&
            !_departing &&
            !_rooms.containsKey(id) &&
            _readGenerations.containsKey(id) &&
            _readGenerations[id] == room.historyGeneration) {
          // No room read earlier gives way to this one. A shorter room may
          // still fit.
          if (_roomSize + _sizeOf(history) > roomBudget) continue;
          _keepRoom(room, history, ahead: true);
          // Its portrait too: size, crops and a held decode let the room's
          // first frame draw it in place (VaultPhotos.prime, lib/media.dart).
          if (room.portrait case final photo?) {
            await VaultPhotos.of(widget.vault).prime(photo);
          }
        }
      } catch (_) {
        // A room deleted meanwhile has nothing to warm. Opening it reports.
      }
    }
  }

  static const _optionPrefix = 'room.option.';
  static bool _askedForUpdate = false;
  final roomPreferences = ValueNotifier<Map<String, String>>(const {});
  Map<String, String> get roomOptions => roomPreferences.value;
  late final StreamSubscription<List<Map<String, Object?>>> _preferencesWatch;

  // Two devices had chosen differently before settings reached every device.
  // The owner decides once, and the room waits for no other screen to do it.
  late final StreamSubscription<List<String>> _unsettledWatch;
  List<String> _unsettled = const [];
  bool _settling = false;
  Future<void> _settleSettings() async {
    if (_settling ||
        _unsettled.isEmpty ||
        !loaded ||
        !mounted ||
        _departing ||
        !_visible ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _settling = true;
    final here = _touch ? 'phone' : 'computer';
    final names = {
      for (final key in _unsettled)
        switch (key) {
          'room.option.palette' => 'Color scheme',
          'room.option.glow' => 'Glow',
          'room.option.background' => 'Background',
          'room.option.pinnedFigures' => 'Pinned Figures',
          'room.option.directing' => 'Director mode',
          'room.option.refinement' => 'Dictation refinement',
          'room.option.prepareWandering' => 'Wandering thoughts',
          'room.option.checkUpdates' => 'Update check',
          _ when key.startsWith('voice.') => 'Figure voices',
          _ when key.startsWith('host.') => 'Host limits, pins and blocks',
          _ => 'Other settings',
        },
    };
    try {
      final mine = await dialog<bool>(
        context,
        (c) => AlertDialog(
          title: const Text('Which settings should stay?'),
          scrollable: true,
          content: Text(
            'Your settings now apply to every paired device. This $here and '
            'your other device had different choices for:\n\n'
            '${names.join('\n')}',
          ),
          actions: [
            dialogButton(c, 'Use the other device’s', false),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text('Use this $here’s'),
            ),
          ],
        ),
        name: 'settings.choose',
        dismissible: false,
      );
      if (mine != null) {
        await guarded(() => settleSettings(widget.vault, mine: mine));
        if (mounted) await refresh();
      }
    } finally {
      _settling = false;
    }
  }

  void watchFavorites(Figure? f) {
    if (_favoritesOf == f?.id) return;
    _favoritesOf = f?.id;
    unawaited(_favoritesWatch?.cancel());
    favorites = const {};
    _favoritesWatch = f == null
        ? null
        : widget.vault.favorites(f.id).listen((next) {
            if (mounted && current?.id == f.id && !setEquals(favorites, next)) {
              setState(() => favorites = next);
            }
          });
  }

  @override
  void initState() {
    super.initState();
    keepNavigation.destinations = destinations;
    if (kDebugMode) labRoom = _labState;
    // Route widgets and the room observe the same committed preferences. A
    // pull can update Settings while that route is already on screen.
    _preferencesWatch = widget.vault.db
        .watch(
          "SELECT key,value FROM preferences WHERE key GLOB '$_optionPrefix*' OR key IN (?,?,?,?)",
          parameters: [...Vault.deviceChoices.values],
        )
        .listen(
          (rows) {
            if (!mounted) return;
            final firstPreferences = !portraitInitialized;
            final values = {
              for (final row in rows)
                if ((row['key'] as String).startsWith(_optionPrefix))
                  (row['key'] as String).substring(_optionPrefix.length):
                      row['value'] as String,
              for (final MapEntry(key: name, value: own)
                  in Vault.deviceChoices.entries)
                for (final row in rows)
                  if (row['key'] == own) name: row['value'] as String,
            };
            // The size lives in portraitShare from here on: a drag moves it
            // without building the room again.
            final size = values.remove('portraitShare');
            if (firstPreferences) {
              portraitShare.value =
                  (double.tryParse(size ?? '') ?? balancedPortrait).clamp(
                    0,
                    .55,
                  );
              portraitInitialized = true;
            }
            if (firstPreferences || !mapEquals(roomOptions, values)) {
              setState(() => roomPreferences.value = values);
            }
            widget.onAppearance(appearanceOf(values));
            // Once per run, and only for an owner who turned it on.
            if (!_askedForUpdate && values['checkUpdates'] == 'on') {
              _askedForUpdate = true;
              unawaited(
                newerAtOpening().then((release) {
                  if (release != null && mounted) {
                    notify(
                      context,
                      '${releaseName(release)} is available. Open Settings → System.',
                    );
                  }
                }),
              );
            }
          },
          onError: (Object e) {
            if (mounted) {
              setState(() {
                portraitInitialized = true;
                error = failureText(e);
              });
            }
          },
        );
    _unsettledWatch = unsettledSettings(widget.vault).listen((keys) {
      _unsettled = keys;
      unawaited(_settleSettings());
    });
    refresh();
    WidgetsBinding.instance.addObserver(this);
    deviceSync.changes.addListener(_remoteChanged);
    deviceSync.automatic.start((paired) {
      if (Platform.isAndroid) {
        unawaited(guarded(() => scheduleAndroidSync(paired)));
      }
    });
    deviceSync.automatic.foreground(_exchanging);
    if (_visible) {
      _watchWriting();
      unawaited(awayWriting());
    }
    if (Platform.isAndroid) bindAndroidSync(deviceSync);
  }

  @override
  void dispose() {
    if (kDebugMode && labRoom == _labState) labRoom = null;
    if (keepNavigation.destinations == destinations) {
      keepNavigation.destinations = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    _departing = true;
    // The vault is leaving this window: nothing read from it stays cached.
    _rooms.clear();
    VaultPhotos.of(widget.vault).clear();
    writingTimer?.cancel();
    deviceSync.automatic.close();
    if (Platform.isAndroid) unbindAndroidSync(deviceSync);
    unawaited(_preferencesWatch.cancel());
    unawaited(_favoritesWatch?.cancel());
    unawaited(_unsettledWatch.cancel());
    _pressed?.cancel();
    session.structural.removeListener(redraw);
    deviceSync.changes.removeListener(_remoteChanged);
    flushDraft();
    unawaited(_settled);
    portraitShare.dispose();
    _galleryFigures.dispose();
    roomPreferences.dispose();
    draft.dispose();
    draftFocus.dispose();
    scrollback.dispose();
    super.dispose();
  }

  // Only opening a chat changes the visit order. Replies, edits and sync can
  // refresh the room while it is switching or after a peer deletes it.
  Future<void> refresh([String? selected]) async {
    if (!mounted || _departing) return;
    if (selected != null) {
      _requestedFigure = selected;
      // A room read before stays behind the current one until it is ready,
      // a frame or two later. Only a first visit shows the loading frame.
      if (loaded && current?.id != selected && !_rooms.containsKey(selected)) {
        setState(() => loaded = false);
      }
    }
    _readAgain = true;
    return _transcriptRead ??= _loadRoom();
  }

  Future<void> _loadRoom() async {
    final vault = widget.vault;
    while (mounted && _readAgain) {
      _readAgain = false;
      try {
        final target = _requestedFigure;
        _requestedFigure = null;
        final clock = Stopwatch()..start();
        final warm = target != null && _rooms.containsKey(target);
        if (target != null) {
          if (target != current?.id && !await _saveBeforeLeaving()) {
            if (mounted) setState(() => loaded = true);
            continue;
          }
          // A plain refresh (sync, reply) must not consume a selection
          // while its outgoing draft is saving. Only another choice wins.
          if (!mounted || _requestedFigure != null) continue;
          await vault.rememberRoom(target);
        }
        if (!mounted || _readAgain) continue;
        final (
          list,
          next,
          history,
          draftText,
        ) = await vault.db.readTransaction((tx) async {
          final list = await vault.figures(snapshot: tx);
          final wanted = await vault.lastRoom(tx);
          final next =
              list.where((f) => f.id == wanted).firstOrNull ?? list.firstOrNull;
          final history = next == null ? <Message>[] : await _history(next, tx);
          await VaultPhotos.of(vault).forgetDeleted(tx);
          final saved = next != null && next.id != current?.id
              ? await tx.getOptional('SELECT body FROM drafts WHERE figure=?', [
                  next.id,
                ])
              : null;
          return (list, next, history, saved?['body'] as String?);
        });
        if (!mounted || _readAgain) continue;
        if (next != null && next.id != target && next.id != current?.id) {
          await vault.rememberRoom(next.id);
          // Remembering the room yields to other selections. Publish this
          // snapshot only if it still wins after the preference write, or a late
          // refresh can briefly put the owner back in the room they just left.
          if (!mounted || _readAgain) continue;
        }
        final generations = {for (final f in list) f.id: f.historyGeneration};
        final removed = {
          for (final f in figures)
            if (!generations.containsKey(f.id) ||
                generations[f.id] != f.historyGeneration)
              f.id,
        };
        if (removed.isNotEmpty) {
          // A peer may erase history while this device still has a request
          // or playback in progress. The draft goes with the history, also
          // the copy in the composer, which would be saved again.
          if (next?.id == current?.id && removed.contains(next?.id)) {
            unawaited(voice.stop());
            draftTimer?.cancel();
            draft.clear();
          }
          vault.forgetBranches(removed);
          _typedAhead.removeAll(removed);
          session.forgetHistory(removed);
          attached.removeWhere((id, _) => removed.contains(id));
          _directions.removeWhere((of, _) => removed.contains(of.$1));
        }
        // An erased or deleted conversation leaves no copy here either,
        // including one a warm-up read is still holding.
        _readGenerations = generations;
        _rooms.removeWhere(
          (id, room) =>
              !generations.containsKey(id) ||
              generations[id] != room.generation,
        );
        if (next?.id != current?.id) {
          // The focused field can accept a final edit before the loading
          // frame detaches it. Never replace its controller on a failed flush.
          final outgoing = current;
          if (outgoing != null && generations.containsKey(outgoing.id)) {
            if (!await _saveBeforeLeaving()) {
              await vault.rememberRoom(outgoing.id);
              if (mounted) setState(() => loaded = true);
              continue;
            }
            if (!mounted || _readAgain || _departing) continue;
          }
          if (current != null) unawaited(voice.stop());
          draftTimer?.cancel();
          _draftFailed = false;
          draft.text = draftText ?? '';
          // Written before Keep was closed, under a message still without a
          // reply. It can be the next message, so Retry leaves it alone.
          if (outgoing == null &&
              draft.text.trim().isNotEmpty &&
              history.lastOrNull?.role == 'user') {
            _typedAhead.add(next!.id);
          }
          _openingReply = null;
          scrollback
            ..following = false
            ..anchor = null;
        }
        if (Platform.isWindows &&
            (!loaded || current?.roomCaption != next?.roomCaption)) {
          final room = next?.roomCaption;
          const BasicMessageChannel<String>(
            'keep/window-title',
            StringCodec(),
          ).send(room == null ? 'Keep' : 'Keep · $room');
        }
        // Each room has its own text field, so Undo stays in its room. A new
        // one does not take over the keyboard from a field that had it, so the
        // focus is given again.
        if (next?.id != current?.id) {
          if (draftFocus.hasPrimaryFocus) {
            draftFocus.unfocus();
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) draftFocus.requestFocus();
            });
          }
        }
        setState(() {
          // A notice about erased history goes with it. It can hold the whole
          // request.
          if (current?.id != next?.id || removed.contains(next?.id)) {
            error = null;
          }
          groups = RoomGroup.from(list);
          _galleryFigures.value = list;
          current = next;
          messages = history;
          loaded = true;
        });
        watchFavorites(next);
        if (next != null) _keepRoom(next, history);
        // Only _labState reads these lines.
        if (kDebugMode && target != null && next?.id == target) {
          final read = clock.elapsedMicroseconds;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _switches.add(
              '${warm ? 'warm' : 'cold'} ${history.length} messages, read ${read ~/ 1000} ms, shown ${clock.elapsedMilliseconds} ms',
            );
            if (_switches.length > 12) _switches.removeAt(0);
          });
        }
        unawaited(_settleSettings());
        if (!_warmed) {
          _warmed = true;
          unawaited(_warmRooms());
        }
      } catch (e) {
        if (mounted && !_readAgain) {
          _requestedFigure = null;
          setState(() {
            error = failureText(e);
            loaded = true;
          });
        }
      }
    }
    _transcriptRead = null;
  }

  Future<T?> open<T>(Widget page, String name) =>
      openPage<T>(context, page, name: name);

  Future<String> _labState(String operation) async {
    if (operation == 'profile') return widget.vault.profile;
    if (operation == 'settle') {
      await _transcriptRead;
      return await _saveBeforeLeaving()
          ? 'OK settled'
          : 'ERROR Could not save draft';
    }
    final sync = deviceSync.status.value;
    final syncState =
        sync?.state.name ??
        (await deviceSync.pairingCode() == null
            ? 'unpaired'
            : 'awaiting-status');
    final last = session.evidence.lastOrNull;
    return [
      'profile=${widget.vault.profile}',
      'roomError=${labLine(error?.toString() ?? 'none')}',
      'sync=$syncState',
      if (sync?.lastFailure case final failure?)
        'syncError=${labLine(failure.detail)}',
      'pendingReplies=${session.pendingReplies.length}',
      for (final opened in _switches) 'roomOpened=$opened',
      'lastRequest=${last?.operation ?? 'none'}',
      if (last != null) ...[
        'started=${last.started.toUtc().toIso8601String()}',
        'status=${last.status ?? 'no-http-status'}',
        'elapsedMs=${last.elapsed ?? 'pending'}',
        if (last.visible != null)
          'visibleReply=${last.visible!.isEmpty ? 'empty' : 'present'}',
        if (last.saved != null) 'saveNote=${labLine(last.saved)}',
        if (last.model != null) 'model=${labLine(last.model)}',
        if (last.finish != null) 'finish=${labLine(last.finish)}',
        if (last.error != null) 'requestError=${labLine(last.error)}',
      ],
    ].join('\n');
  }

  KeepDestinations? destinations() => loaded ? screenActions(current) : null;

  // One dispatch map for Search Keep, Settings, navigation and the lab. Labels
  // are presentation; stable IDs distinguish actions with identical captions
  // (models.actor vs figure.actor). Add a destination here rather than creating
  // an agent-only path: all callers must exercise the same permission, loading,
  // editor and save behavior. Keep the IDs scoped to the current selection.
  KeepDestinations screenActions(Figure? f, {VoidCallback? onDeleted}) {
    final v = widget.vault;
    final screens = <String, Future<void> Function()>{
      'tools': tools,
      'figures': gallery,
      'settings': preferences,
      for (final id in settingIndex.keys)
        settingAddress(id): () => preferences(section: id),
      'enthusiast-stats': () => open(EnthusiastStats(v), 'enthusiast-stats'),
      'figure.create': () => edit(null),
      'figure.import': importFigure,
      'providers': () => openProviders(context, v),
      'models.actor': () => editModel(),
      'models.director': () => editModel(null, ModelRole.director),
      'models.soul': () => editModel(null, ModelRole.soul),
      'birthday': () async {
        if (await declareBirthday(context, v, edit: true)) await refresh();
      },
      'profile': () async {
        if (await editUserProfile(context, v)) await refresh();
      },
      'vault': openVault,
      'sync': () => open(SyncPage(deviceSync, refresh), 'sync'),
      'help': () => open(const HelpPage(), 'help'),
      'keyboard-shortcuts': () =>
          open(const KeyboardShortcutsPage(), 'keyboard-shortcuts'),
      'portrait.size': portraitSize,
      'last-request': inspect,
      if (session.evidence.isNotEmpty)
        for (final tab in ['reply', 'trace'])
          'last-request.$tab': () =>
              open<void>(Inspector(session, initialTab: tab), 'last-request'),
      if (f != null) ...{
        for (final id in figureSections.keys)
          if (id != 'soul-engine' || f.roomLabel == null)
            'figure.$id': () => edit(f, section: id),
        'figure.export': () => exportFigure(f),
        'figure.erase': () => eraseHistory(f),
        'figure.delete': () => deleteFigure(f, onDeleted: onDeleted),
        'figure.actor': () => editModel(f),
        'figure.director': () => editModel(f, ModelRole.director),
        'figure.soul': () => editModel(f, ModelRole.soul),
        if (f.roomLabel == null)
          'soul-engine': () => edit(f, section: 'soul-engine'),
        'audio': () => preferences(section: 'Voice'),
        'what-if.create': () => whatIf(f),
        if (f.roomLabel != null)
          'what-if.rename': () => whatIf(f, rename: true),
        'history': () => historical(f),
        if (messages.isNotEmpty) 'date': () => goToDate(f),
        'favorites': () => openFavorites(f),
        'memory': () => open(MemoriesPage(v, f, session, deviceSync), 'memory'),
        'diary': () => open(DiaryPage(session, f, deviceSync), 'diary'),
        'album': () async {
          await open(AlbumPage(v, f), 'album');
          await refresh();
        },
        'voice': () => open(FigureVoicePage(v, f, voice), 'voice'),
        'weather': () => open(WeatherPage(v, f), 'weather'),
      },
    };
    return screens.map((id, open) => MapEntry(id, () => guarded(open)));
  }

  Widget button(IconData icon, String tooltip, VoidCallback? onPressed) =>
      actionIcon(tooltip, icon, onPressed);

  // A wide Windows rail expands in place. Other layouts open the drawer.
  final _roomScaffold = GlobalKey<ScaffoldState>();

  void toggleSidebar() {
    final scaffold = _roomScaffold.currentState!;
    if (!scaffold.hasDrawer) {
      setState(() => railOpen = !railOpen);
    } else if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
    } else {
      scaffold.openDrawer();
    }
  }

  // A phone or tablet has no keyboard to show shortcuts for.
  bool get _touch => switch (Theme.of(context).platform) {
    TargetPlatform.android || TargetPlatform.iOS => true,
    _ => false,
  };

  Widget menu() => Kept(
    shows: _touch,
    calls: null,
    builder: (_, _) => actionIcon(
      _touch
          ? 'Navigation'
          : 'Navigation (${KeepShortcut.sidebar.keys.join('+')})',
      Icons.menu,
      toggleSidebar,
      size: 28,
    ),
  );

  Future<void> whatIf(Figure f, {bool rename = false}) async {
    // The same names the vault reserves: a detached What If is a root whose
    // own title its rooms may not reuse.
    final root = f.parentFigure ?? f.id;
    final names = figures
        .where(
          (r) =>
              (r.parentFigure == root || r.id == root) &&
              (!rename || r.id != f.id),
        )
        .map((r) => r.roomLabel ?? '');
    final id = await dialog<String>(
      context,
      (_) => WhatIfDialog(f, nextRoomName(names), (title, premise) async {
        if (!_sameHistory(f) || current?.id != f.id) {
          throw StateError('The room changed. Reopen the conversation.');
        }
        if (rename) {
          await widget.vault.renameWhatIf(f, title);
          return f.id;
        }
        if (!await _saveBeforeLeaving()) {
          throw StateError('Could not save the current draft.');
        }
        return widget.vault.createWhatIf(f, premise, title: title);
      }, rename: rename),
      name: rename ? 'what-if.rename' : 'what-if.create',
      dismissible: false,
    );
    if (id != null && mounted) await refresh(id);
  }

  Future<void> startWithFigure(Figure f) => guarded(() async {
    final vault = widget.vault;
    final route = await vault.modelFor(ModelRole.soul, f.id);
    if (!mounted || current?.id != f.id || current?.head != null) return;
    final saved = await chooseOpening(
      context,
      () => f.name,
      route.model.isEmpty
          ? null
          : () async => draftOpening(
              session,
              f,
              route,
              await savedReplyLanguage(vault),
              await vault.declaredBirthday(),
            ),
      (text) async {
        if (!mounted ||
            !_sameHistory(f) ||
            current?.id != f.id ||
            current?.head != null) {
          throw StateError(
            'The room changed. Go back and review the conversation.',
          );
        }
        await vault.append(
          f.id,
          null,
          null,
          'assistant',
          text,
          generation: f.historyGeneration,
        );
      },
      changes: _galleryFigures,
      valid: () => _sameHistory(f),
    );
    if (saved == true && mounted && !_departing) await showSavedOpening(f.id);
  });

  // Reading the room after a commit cannot undo the saved opening.
  Future<void> showSavedOpening(String id) async {
    await refresh(id);
    if (mounted &&
        !_departing &&
        error != null &&
        (current?.id != id || current?.head == null)) {
      setState(
        () => error =
            'First message saved. Reopen the Figure to see it. ${failureText(error!)}',
      );
    }
  }

  Future<void> edit(
    Figure? existing, {
    String section = 'identity',
    String? focusField,
  }) async {
    final profile = existing == null
        ? await widget.vault.sharedProfile()
        : null;
    final figure =
        existing ??
        Figure(
          id: randomId(),
          name: '',
          soul: '',
          userName: profile?['name'] ?? '',
          userSex: profile?['userSex'] ?? '',
          about: profile?['about'] ?? '',
          route: await widget.vault.everyFigure(),
        );
    final birthday = await widget.vault.declaredBirthday();
    final replyLanguage = await savedReplyLanguage(widget.vault);
    if (!mounted) return;
    var snapshot = figure;
    var recompiled = false;
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      useSafeArea: false,
      routeSettings: RouteSettings(
        name: existing == null ? 'figure.create' : 'figure.$section',
      ),
      builder: (_) => StatefulBuilder(
        builder: (c, update) => FigureEditor(
          widget.vault,
          snapshot,
          key: ObjectKey(snapshot),
          creating: existing == null,
          section: section,
          focusField: focusField,
          birthday: birthday,
          replyLanguage: replyLanguage,
          screens: screenActions(
            snapshot,
            onDeleted: () {
              if (c.mounted) Navigator.pop(c, false);
            },
          ),
          compile: (f, route, size, {manuscript}) =>
              widget.compile(session, f, route, size, manuscript: manuscript),
          stop: session.stopDraft,
          opening: (f, route) =>
              draftOpening(session, f, route, replyLanguage, birthday),
          onCompiled: () async {
            final next = await widget.vault.figure(figure.id);
            if (c.mounted) {
              update(() {
                snapshot = next;
                recompiled = true;
                section = 'soul-engine';
                focusField = null;
              });
            }
          },
        ),
      ),
    );
    if (saved == true || recompiled) {
      if (existing == null) {
        await showSavedOpening(figure.id);
      } else {
        await refresh();
      }
    }
  }

  Future<void> editModel([
    Figure? figure,
    ModelRole role = ModelRole.actor,
  ]) async {
    final id = figure?.id ?? everyFigureId;
    final choice = role == ModelRole.actor
        ? figure?.route ?? await widget.vault.everyFigure()
        : await widget.vault.modelFor(role, id);
    final follows = role == ModelRole.actor
        ? figure?.followsDefault ?? false
        : await widget.vault.followsDefault(role, id);
    if (!mounted) return;
    final saved = await dialog<bool>(
      context,
      edge: true,
      (_) => ModelEditor(
        widget.vault,
        id,
        '${figure?.roomCaption ?? 'Default'} · ${role.label} model',
        choice,
        following: follows,
        role: role,
      ),
      name: "${figure == null ? 'models' : 'figure'}.${role.name}",
    );
    if (saved == true) await refresh();
  }

  Future<void> send({
    String? text,
    Message? revise,
    Message? regenerate,
    String? direction,
    Inference? retry,
  }) async {
    final f = current;
    if (f == null) return;
    try {
      await _modeChange;
      if (!mounted || _departing || current?.id != f.id) return;
      if (!await declareBirthday(context, widget.vault) ||
          !mounted ||
          current?.id != f.id ||
          session.pendingReplies.containsKey(f.id)) {
        return;
      }
      if (error != null) setState(() => error = null);
      final original = revise ?? regenerate;
      if (!_sameHistory(f) ||
          original != null && !messages.any((m) => m.id == original.id)) {
        throw StateError(
          'The selected conversation changed. Please try again.',
        );
      }
      final files = revise == null && text != null
          ? List.of(attached[f.id] ?? <TurnFile>[])
          : <TurnFile>[];
      var stopped = false;
      String? replyId;
      if (regenerate != null) {
        _directions[(f.id, regenerate.id)] = direction?.trim() ?? '';
      }
      await session.send(
        current!,
        text: text,
        revise: revise,
        regenerate: regenerate,
        direction: direction,
        retry: retry,
        files: files,
        // An accepted user turn is durable even if inference fails. Release
        // only the attachments this send consumed; a revision or retake
        // replays its parent's committed files, and a file attached during
        // the save stays for the next turn. Preserve anything typed too.
        onUserSaved: () {
          attached[f.id]?.removeWhere(files.contains);
          if (revise == null) clearSent(f.id, text);
          if (mounted && current?.id == f.id) refresh();
        },
        onSettled: () async {
          // The session forgets the turn once this returns.
          final turn = session.pendingReplies[f.id];
          stopped = turn?.cancelled ?? false;
          replyId = turn?.id;
          // A room being opened has perhaps read its chat already.
          if (mounted && (current?.id == f.id || _transcriptRead != null)) {
            await refresh();
          }
        },
      );
      // A direction no reply used stays in the composer after Stop, as it
      // does after a provider failure.
      if (regenerate == null && !stopped) clearSent(f.id, direction);
      if (!stopped) _directions.remove((f.id, regenerate?.id));
      if (!stopped && mounted && current?.id == f.id) {
        final latest = session.evidence
            .where((r) => r.figure == f.id && r.operation == 'Conversation')
            .lastOrNull;
        if (latest?.hostResult?.banned == true) setState(() => error = latest);
      }
      if (!stopped &&
          mounted &&
          !_departing &&
          _visible &&
          ModalRoute.of(context)?.isCurrent == true &&
          current?.id == f.id &&
          replyId != null &&
          messages.lastOrNull?.id == replyId &&
          !_dictating &&
          roomOptions['readReplies'] == 'on') {
        unawaited(
          guarded(
            () => voice.readAloud(
              widget.vault,
              f.id,
              spokenReply(messages.last.body),
            ),
          ),
        );
      }
    } catch (e) {
      if (!mounted || _departing) return;
      if (current?.id == f.id) {
        setState(() => error = e is RouteUnavailable ? e : presentFailure(e));
      } else {
        notify(context, 'No reply from ${f.roomCaption}. ${failureText(e)}');
      }
    }
  }

  // The direction of a regeneration that failed or was stopped, by reply.
  final _directions = <(String figure, String? reply), String>{};

  // Rooms whose composer holds a message begun while a reply was on its way.
  // If that reply fails, Retry must not take the message as its direction.
  final _typedAhead = <String>{};

  // A successful outbound save only consumes the text actually submitted.
  // A long request can overlap a Figure switch or more typing. Clearing the
  // controller unconditionally in finally would erase the next draft even
  // though the request being settled belongs to the previous message.
  void clearSent(String id, String? sent) {
    if (sent == null || !mounted) return;
    if (current?.id != id) {
      // The owner opened another room mid-turn. The debounce already stored
      // the text as that Figure's draft, where it would come back into the
      // composer and be sent a second time. Remove it only if it is unchanged.
      final db = widget.vault.db;
      unawaited(
        guarded(() async {
          await _writingDraft;
          final body =
              (await db.getOptional('SELECT body FROM drafts WHERE figure=?', [
                    id,
                  ]))?['body']
                  as String?;
          if (body?.trim() != sent.trim()) return;
          await db.execute('DELETE FROM drafts WHERE figure=? AND body=?', [
            id,
            body,
          ]);
        }),
      );
      return;
    }
    if (draft.text.trim() != sent.trim()) return;
    draft.clear();
    writeDraft(id, '');
  }

  // A pull can delete the room and select another while History is open.
  // Move only the cursor of the Figure that owns the chosen message.
  Future<void> branch(Figure f, String id) async {
    await widget.vault.db.execute(
      'UPDATE figures SET head=? WHERE id=? AND EXISTS(SELECT 1 FROM messages WHERE id=? AND figure=?)',
      [id, f.id, id, f.id],
    );
    await refresh();
  }

  // Bound to the Figure whose menu offered it, like every other Figure
  // action: a pull can select another room while that menu is open.
  Future<void> historical(Figure f) async {
    // Every branch is listed, three lines a message, so replies are cut here.
    // The owner's messages stay whole: preview hides a complete aside only.
    final rows = await widget.vault.db.getAll(
      '''SELECT m.id,m.parent,m.role,m.created,m.directed,
           CASE m.role WHEN 'user' THEN m.body ELSE substr(m.body,1,600) END AS body,
           (SELECT json_group_array(name) FROM attachments WHERE message=m.id) AS filenames
         FROM messages m WHERE figure=? ORDER BY created DESC''',
      [f.id],
    );
    if (!mounted) return;
    final all = [for (final r in rows) Message.fromRow(r)];
    // The list holds every branch in time order. Mark where each other
    // branch ends: that row is the one that brings its whole chat back.
    final ends = otherBranchEnds(all, f.head);
    final picked = await dialog<Message>(
      context,
      (c) => AlertDialog(
        title: const Text('Conversation history'),
        content: SizedBox(
          width: 540,
          height: all.isEmpty ? 144 : 440,
          child: all.isEmpty
              ? emptyState(
                  'No conversation history yet.',
                  detail: 'Messages and alternate branches will appear here.',
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                        'Choosing a message opens the chat up to it. Later messages stay in this list, and choosing the last one brings them back.',
                        style: Theme.of(c).textTheme.bodySmall,
                      ),
                    ),
                    if (ends.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                        child: Text(
                          '${ends.length == 1 ? 'This conversation has another branch' : 'This conversation has ${ends.length} other branches'}. '
                          'A row marked “Another branch ends here” opens that branch with every message on it.',
                          style: Theme.of(c).textTheme.bodySmall,
                        ),
                      ),
                    Expanded(
                      // A tile paints its selected colour on the nearest Material.
                      // Without one here that is the dialog, and a half-scrolled
                      // selected row shows through below the list.
                      child: FadingEdges(
                        surface: panel,
                        child: Material(
                          type: MaterialType.transparency,
                          clipBehavior: Clip.hardEdge,
                          child: ListView.builder(
                            itemCount: all.length,
                            itemBuilder: (_, i) {
                              final m = all[i];
                              final hidden = ends[m.id];
                              return ListTile(
                                title: Text(
                                  m.body.isEmpty
                                      ? m.files.join(' · ')
                                      : m.preview,
                                  maxLines: 3,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  hidden == null
                                      ? m.speaker(f)
                                      : '${m.speaker(f)}\nAnother branch ends here · '
                                            '${hidden == 1 ? '1 message' : '$hidden messages'} not in this chat',
                                ),
                                trailing: hidden == null
                                    ? null
                                    : const Icon(Icons.call_split, size: 18),
                                selected: m.id == f.head,
                                onTap: () => Navigator.pop(c, m),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
        actions: [dialogButton(c, 'Close')],
      ),
      name: 'history',
    );
    if (picked == null) return;
    final reply = picked.role == 'user'
        ? await widget.vault.db.getOptional(
            "SELECT * FROM messages WHERE parent=? AND role='assistant' ORDER BY created DESC LIMIT 1",
            [picked.id],
          )
        : null;
    await branch(f, reply == null ? picked.id : reply['id'] as String);
  }

  Future<String?> editText(
    String title,
    String original, {
    String? label,
    String action = 'Save',
    int minLines = 3,
    bool nonEmpty = false,
    String? note,
    Future<bool> Function(String)? commit,
  }) async {
    if (!mounted) return null;
    return editPrompt(
      context,
      title,
      original,
      label: label,
      action: action,
      minLines: minLines,
      nonEmpty: nonEmpty,
      note: note,
      commit: commit,
    );
  }

  // Revise, Regenerate and Edit reply add a sibling of [m] and move the chat
  // to it. Anything that followed [m] stays on the branch it was written on.
  // Say so before the save when that is more than the reply being replaced.
  String? branchNote(Message m) {
    final at = messages.indexWhere((x) => x.id == m.id);
    final after = at < 0 ? 0 : messages.length - at - 1;
    if (after < (m.role == 'user' ? 2 : 1)) return null;
    return 'This starts a new branch here. '
        '${after == 1 ? 'The message after it leaves this chat and stays' : 'The $after messages after it leave this chat and stay'} '
        'in Conversation history.';
  }

  Future<void> inspect() => open(Inspector(session), 'last-request');

  // The transcript is chosen for one export and never remembered: the switch
  // is off every time this opens.
  Future<void> exportFigure(Figure f) async {
    var transcript = false;
    final go = await dialog<bool>(
      context,
      (c) => StatefulBuilder(
        builder: (c, update) => AlertDialog(
          title: const Text('Export editable Figure'),
          scrollable: true,
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              spacing: controlGap,
              children: [
                Text(
                  'Anyone with this ZIP can read ${f.name}’s card, including '
                  'filled After Dark fields even when After Dark is off. '
                  'Review the original photos and documents before sharing.',
                ),
                const Text(
                  'Never send a vault backup to share a Figure. '
                  'It contains your other Figures and private chats too.',
                ),
                switchRow(
                  'Include current conversation as a readable transcript',
                  transcript,
                  (v) => update(() => transcript = v),
                  detail: 'Adds private chat text to the ZIP.',
                  padding: EdgeInsets.zero,
                ),
                if (transcript)
                  Text(
                    'The ZIP will contain private chat text: what you and '
                    '${f.name} wrote in the conversation that is open now, as '
                    'a text file anyone who has the ZIP can read. The '
                    'transcript does not restore the conversation.',
                    style: TextStyle(color: Theme.of(c).colorScheme.error),
                  ),
              ],
            ),
          ),
          actions: [
            dialogButton(c, 'Cancel'),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Export'),
            ),
          ],
        ),
      ),
      name: 'figure.export',
    );
    if (go != true || !mounted) return;
    if (await shareFigure(widget.vault, f, transcript: transcript) && mounted) {
      notify(context, 'Figure exported.');
    }
  }

  // Cancel the in-flight turn before deleting its sources, then clear only
  // this Figure's transient receipt/attachment state. Vault.eraseHistory owns
  // durable data removal; this layer owns what the room still has in memory.
  // A cursor-only refresh would leave private erased material in Last Request
  // and could allow the flight to try saving a reply to deleted history.
  Future<void> eraseHistory(Figure f) async {
    if (!await confirm(
      context,
      'Erase history for “${f.roomCaption}”?',
      name: 'figure.erase',
      action: 'Erase history',
      detail:
          'This permanently erases the conversation history on every branch with its attachments and favorites, the draft, the diary and unpinned memories, here and on every paired device. The Figure’s opening message and pinned memories stay. It cannot be undone.',
    )) {
      return;
    }
    session.cancelTurn(f.id);
    if (current?.id == f.id) {
      flushDraft();
      // A stopped local synthesis of this history ends, and its audio is
      // deleted, before the history is.
      await voice.settle();
    }
    await widget.vault.eraseHistory(f.id);
    if (!mounted) return;
    if (current?.id == f.id) {
      draft.clear();
      // Text typed during the erase may have been saved after it.
      writeDraft(f.id, '');
    }
    await refresh();
  }

  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  Future<void> deleteFigure(Figure f, {VoidCallback? onDeleted}) async {
    final scenario = f.roomLabel != null;
    final count = figures.where((r) => r.parentFigure == f.id).length;
    final also = count == 0
        ? ''
        : ' and ${count == 1 ? 'its What If room' : 'all $count of its What If rooms'}';
    if (!await confirm(
      context,
      'Delete “${f.roomCaption}”?',
      name: 'figure.delete',
      action: scenario ? 'Delete What If' : 'Delete Figure',
      detail: scenario
          ? 'This permanently deletes this What If$also, including conversation, memories, diary and media, here and on every paired device. It cannot be undone.${f.parentFigure == null ? '' : ' The original Figure and its other rooms stay.'}'
          : 'This permanently deletes the Figure$also, including conversations, memories, diary and media, here and on every paired device. It cannot be undone.',
    )) {
      return;
    }
    final returnToMain = current?.id == f.id ? f.parentFigure : null;
    for (final id in await widget.vault.deleteFigure(f.id)) {
      session.cancelTurn(id);
    }
    // The deletion took the rooms' voice samples with it. Not awaited: the
    // engine leaves the sentence it is in before it is freed.
    unawaited(guarded(() => voice.forgetRemovedSamples(widget.vault)));
    onDeleted?.call();
    await refresh(returnToMain);
  }

  Future<void> openVault() => open(
    VaultPage(widget.vault, (next) async {
      // popUntil below closes every route under the vault page without
      // asking any of them, and Search Keep can open this page over a Figure
      // or profile editor. Refuse while one is open, so its changes stay.
      if (!keepNavigation.onlyBrowsingBelow('vault')) {
        await next.close();
        throw StateError(
          'Save or close the open editor before switching vaults.',
        );
      }
      // Keep the vault picker and all current-room services available if
      // persisting the selection fails. Only a committed profile can depart.
      if (!await _saveBeforeLeaving()) {
        await next.close();
        throw StateError(
          'Could not save the draft. Try again before switching vaults.',
        );
      }
      await next.activate();
      if (!mounted) {
        await next.close();
        return;
      }
      flushDraft();
      _departing = true;
      writingTimer?.cancel();
      deviceSync.automatic.close();
      if (Platform.isAndroid) unbindAndroidSync(deviceSync);
      // All routes above the room belong to the departing vault.
      Navigator.of(context).popUntil((route) => route.isFirst);
      return widget.switchVault(next, _settled);
    }),
    'vault',
  );

  Future<void> replyAction(
    String action,
    Figure f,
    Message m,
  ) => guarded(() async {
    switch (action) {
      case 'Revise' || 'Regenerate':
        final user = m.role == 'user';
        final hasPicture =
            user &&
            m.files.isNotEmpty &&
            await widget.vault.db.getOptional(
                  "SELECT 1 FROM attachments WHERE message=? AND mime LIKE 'image/%' LIMIT 1",
                  [m.id],
                ) !=
                null;
        final edited = await editText(
          user
              ? (m.directed ? 'Revise scene direction' : 'Revise message')
              : 'Regenerate reply',
          user ? m.body : _directions[(f.id, m.id)] ?? '',
          label: user ? null : 'Optional direction for this reply',
          action: user ? 'Send revision' : 'Regenerate',
          minLines: 2,
          nonEmpty: user && !hasPicture,
          note: branchNote(m),
          // A reply, a peer's sync or an erase can change the room while the
          // owner types. Check before the box closes, so a refusal keeps the
          // typed text on screen with its cause. Closing the box resumes
          // here without waiting on a read, and send() checks again.
          commit: (_) async {
            await _transcriptRead;
            if (!_sameHistory(f) ||
                current?.id != f.id ||
                !messages.any((x) => x.id == m.id)) {
              throw StateError(
                'This ${user ? 'message' : 'reply'} is no longer in the open chat.',
              );
            }
            return true;
          },
        );
        if (edited == null) return;
        await (user
            ? send(text: edited, revise: m)
            : send(regenerate: m, direction: edited));
      case 'Read aloud':
        await voice.readAloud(widget.vault, f.id, spokenReply(m.body));
      case 'Leave out of future replies'
          when await confirm(
            context,
            'Leave this exchange out of future replies?',
            detail:
                'The exchange stays in this chat, but ${f.name} no longer sees it. This cannot be undone.',
            action: 'Leave out',
            destructive: false,
          ):
        await widget.vault.db.execute(
          'INSERT OR IGNORE INTO omissions VALUES(?,?)',
          [m.role == 'user' ? m.id : m.parent, f.id],
        );
      case 'Edit reply':
        var saved = false;
        await editText(
          'Edit reply',
          m.body,
          note: branchNote(m),
          // A reply or a peer can move the head while the owner types. Save
          // against the room as it is now, inside the dialog, so a failure
          // keeps the typed correction on screen.
          commit: (text) async {
            if (text.isEmpty) {
              throw const FormatException('A reply cannot be empty.');
            }
            if (text == m.body) return true;
            // A landed reply calls refresh() only after its commit. Wait for
            // a read already running, so the save starts from its head.
            await _transcriptRead;
            final live = current;
            if (!mounted ||
                live?.id != f.id ||
                !messages.any((x) => x.id == m.id)) {
              throw StateError('This reply is no longer in the open chat.');
            }
            try {
              await widget.vault.append(
                f.id,
                m.parent,
                live!.head,
                'assistant',
                text,
                generation: live.historyGeneration,
              );
            } on StateError {
              // The head moved after that read and before any refresh began.
              // Vault.append's wording points at branches, which is not where
              // this text is. Read the room now so the next Save uses it.
              await refresh();
              throw StateError(
                'The chat moved on while you were editing, so nothing was saved. Your text is still here. Press Save again to save it.',
              );
            }
            saved = true;
            return true;
          },
        );
        if (saved) await refresh();
    }
  });

  Future<void> saveOption(String key, String value) => widget.vault
      .chooseSetting(Vault.deviceChoices[key] ?? '$_optionPrefix$key', value);

  // The Memory and Diary pages start the same request. From the room the
  // outcome or the failure is reported the same way, without leaving it.
  Future<void> reflectNow(Figure f, {bool memoryOnly = false}) async {
    final outcome = await session
        .reflect(f.id, deviceSync, memoryOnly: memoryOnly)
        .then<Object>((summary) => summary, onError: (Object e) => e);
    if (mounted) notify(context, outcome);
  }

  Future<void> preferences({String? section}) {
    return dialog<void>(
      context,
      edge: true,
      (_) => SettingsFrame(
        child: ValueListenableBuilder(
          valueListenable: roomPreferences,
          builder: (_, values, _) => PreferencesPage(
            values,
            // Restoring a default is an explicit value, an ordinary edit. A
            // deletion would outrank a choice made on another device before the
            // two had synced.
            saveOption,
            portraitShare,
            screenActions(current),
            initial: section ?? 'Profile',
            preview: (key, value) =>
                widget.onAppearance(appearanceOf({...values, key: value})),
          ),
        ),
      ),
      name: 'settings',
    );
  }

  bool portraitInitialized = false;
  final portraitShare = ValueNotifier(balancedPortrait);
  Future<void> savePortrait() => guarded(
    () => saveOption('portraitShare', portraitShare.value.toString()),
  );

  Future<void> portraitSize() async {
    final value = await dialog<double>(
      context,
      (c) => SimpleDialog(
        title: const Text('Portrait size'),
        // Level with the rows.
        titlePadding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
        children: [
          for (final MapEntry(key: label, value: fraction)
              in portraitSizes.entries)
            actionRow(
              label,
              () => Navigator.pop(c, fraction),
              trailing: portraitHandset(c)
                  ? null
                  : Text('${(fraction * 100).round()}%', style: rowValue),
              selected: (portraitShare.value - fraction).abs() < .001,
            ),
        ],
      ),
      name: 'portrait.size',
    );
    if (value != null && mounted) {
      portraitShare.value = value;
      await savePortrait();
    }
  }

  Future<void> narratorAside(Figure f) async {
    final cue = await editText('Direct the scene', '');
    if (cue != null && cue.isNotEmpty && mounted && current?.id == f.id) {
      addToDraft(f.id, '(($cue))');
    }
  }

  List<KeepCommand> commands(Figure? f, KeepDestinations screens) {
    final editing = !keepNavigation.canLeaveForRoom;
    if (f != null) {
      for (final key in figureFieldLabels.keys) {
        if ((key == 'revisionDirection' || relationChoices.containsKey(key)) &&
            f.roomLabel != null) {
          continue;
        }
        if (legacyFigureFields.contains(key) &&
            (editing || f.fields[key] == '')) {
          continue;
        }
        screens.putIfAbsent(
          'field.$key',
          () =>
              () => guarded(
                () =>
                    edit(f, section: figureFieldSection(key), focusField: key),
              ),
        );
      }
    }
    final busy = f != null && session.pendingReplies.containsKey(f.id);
    final composing = !busy && messages.lastOrNull?.role != 'user';
    final list = commandIndex(
      screens,
      figureSections,
      creating: keepNavigation.location.startsWith('figure.create'),
      uprightPhone: portraitHandset(context),
    );
    final priority = <KeepCommand>[];
    for (final group in groups) {
      final active = group.rooms.any((r) => r.id == f?.id);
      final hasRooms = group.rooms.length > 1 || group.root.roomLabel != null;
      for (final entry in group.rooms) {
        final scenario = entry.roomLabel != null;
        final main = !scenario && hasRooms;
        final scope = scenario
            ? '${group.root.name} · What If'
            : main
            ? group.root.name
            : 'Figure';
        (active && hasRooms ? priority : list).add(
          KeepCommand(
            main ? 'Main' : entry.label,
            scope,
            scenario ? Icons.call_split : Icons.person_outline,
            editing
                ? null
                : () {
                    Navigator.popUntil(context, (r) => r.isFirst);
                    selectFigure(entry);
                  },
            id: 'keep.tools.room.${entry.id}',
            current: hasRooms && entry.id == f?.id,
            scenario: scenario,
            aliases: 'switch conversation|open ${group.root.name}',
          ),
        );
      }
    }
    if (priority.isNotEmpty) {
      priority.addAll(
        list.where((item) => item.id == 'keep.tools.what-if.create'),
      );
      list.removeWhere((item) => item.id == 'keep.tools.what-if.create');
      if (f?.roomLabel != null) {
        priority.add(
          KeepCommand(
            'Rename What If',
            f!.label,
            Icons.edit_outlined,
            editing ? null : screens['what-if.rename'],
            id: 'keep.tools.what-if.rename',
          ),
        );
        priority.add(
          KeepCommand(
            'Delete What If',
            f.label,
            Icons.delete_outline,
            editing ? null : screens['figure.delete'],
            id: 'keep.tools.what-if.delete',
          ),
        );
      }
      list.insertAll(0, priority);
    }
    void room(String label, VoidCallback? run) {
      list.add(
        KeepCommand(
          label,
          'Conversation',
          Icons.chat_bubble_outline,
          run == null || editing
              ? null
              : () {
                  Navigator.popUntil(context, (r) => r.isFirst);
                  run();
                },
        ),
      );
    }

    room(
      'Director mode',
      f == null || !composing ? null : () => toggleDirector(f),
    );
    room(
      'Attach a document',
      f == null || !composing ? null : () => attach(f, images: false),
    );
    room(
      'Attach a picture',
      f == null ||
              !composing ||
              !f.route.acceptsImages ||
              attached[f.id]?.any((a) => a.image) == true
          ? null
          : () => attach(f, documents: false),
    );
    room(
      'Add narrator aside',
      f == null || !composing || f.directing
          ? null
          : () => guarded(() => narratorAside(f)),
    );
    room('Focus draft', f == null ? null : draftFocus.requestFocus);
    if (f != null) {
      room('Erase history', screens['figure.erase']);
      if (f.roomLabel == null) room('Delete Figure', screens['figure.delete']);
      room('Stop reply', busy ? () => session.cancelTurn(f.id) : null);
      room(
        'Stop playback',
        voice.active.value ? () => guarded(voice.stop) : null,
      );
      room(
        'Unsay',
        messages.lastOrNull?.role == 'user' ? () => unsay(f) : null,
      );
      for (final user in [true, false]) {
        final m = messages.reversed
            .where((m) => m.role == (user ? 'user' : 'assistant'))
            .firstOrNull;
        for (final name
            in user
                ? ['Revise']
                : [
                    if (m?.parent != null) 'Regenerate',
                    'Edit reply',
                    'Read aloud',
                    if (m?.parent != null) 'Leave out of future replies',
                  ]) {
          room(
            '$name · latest ${user ? 'message' : 'reply'}',
            m == null || busy && ['Revise', 'Regenerate'].contains(name)
                ? null
                : () => replyAction(name, f, m),
          );
        }
      }
    }
    return list;
  }

  bool _openingTools = false;
  Future<void> tools() async {
    // The location only becomes 'tools' once the palette is pushed. A second
    // press during the room read below must not push a second palette.
    if (_openingTools ||
        keepNavigation.location == 'tools' ||
        keepNavigation.saving) {
      return;
    }
    _openingTools = true;
    final Future<VoidCallback?> palette;
    try {
      await _transcriptRead;
      if (!mounted || _departing) return;
      // A gallery draft may belong to a different Figure than the open room.
      // Let the editor provide all Figure-specific targets while it is active.
      final room = keepNavigation.editingFigure ? null : current;
      palette = showCommandPalette(
        context,
        commands(room, keepNavigation.commandTargets(screenActions(room))),
        live: keepNavigation.location == 'room'
            ? (
                changes: _galleryFigures,
                build: () => commands(current, screenActions(current)),
              )
            : null,
      );
    } finally {
      // The push is synchronous, so the location guards from here on.
      _openingTools = false;
    }
    final chosen = await palette;
    if (mounted) chosen?.call();
  }

  void toggleDirector(Figure f) {
    draftFocus.requestFocus();
    _modeChange = guarded(() async {
      await widget.vault.toggleDirecting(f.id);
      await refresh();
    });
  }

  bool railOpen = false;
  bool _revealed = false;
  bool _warmed = false;
  bool _warmPaused = false;

  // Portrait layout and image decoding finish during build. Reveal the
  // entire Windows row on the next frame, once per vault, never on sync.
  void _revealRoom() {
    final room = current;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_revealed && loaded && current == room) {
        setState(() => _revealed = true);
      }
    });
  }

  void selectFigure(Figure f, {bool resume = false}) {
    final group = groups.where((g) => g.root.id == f.id).firstOrNull;
    final selected = resume
        ? group?.resume
        : figures.where((r) => r.id == f.id).firstOrNull;
    if (selected == null) {
      setState(() => error = 'That conversation was deleted.');
      return;
    }
    if (error != null) setState(() => error = null);
    // A switch still running keeps the room it is leaving on screen. Choosing
    // that room again must reach refresh, or the switch it overrides wins.
    if (current?.id != selected.id || _transcriptRead != null) {
      refresh(selected.id);
    }
  }

  Future<void> importFigure() async {
    final id = await open<String>(
      ImportFigurePage(widget.vault, session),
      'figure.import',
    );
    if (id != null && mounted) await showSavedOpening(id);
  }

  // Creation and import open a conversation. Editing returns to this gallery.
  Future<void> gallery() async {
    void leave(VoidCallback then) {
      Navigator.pop(context);
      then();
    }

    final screens = screenActions(current);
    final selected = await open<Figure>(
      ReadingPage(
        maxWidth: 1632,
        appBar: PageBar(
          title: const Text('Figures'),
          actions: [
            if (MediaQuery.sizeOf(context).width < 560) ...[
              actionIcon(
                'Create',
                Icons.person_add_alt,
                () => leave(screens['figure.create']!),
              ),
              actionIcon(
                'Import Figure',
                Icons.file_open_outlined,
                () => leave(screens['figure.import']!),
              ),
            ] else ...[
              actionButton(
                'Create',
                () => leave(screens['figure.create']!),
                icon: Icons.person_add_alt,
              ),
              actionButton(
                'Import Figure',
                () => leave(screens['figure.import']!),
                icon: Icons.file_open_outlined,
              ),
            ],
          ],
        ),
        body: ValueListenableBuilder(
          valueListenable: _galleryFigures,
          builder: (_, visible, _) => visible.isEmpty
              ? emptyState(
                  'No Figures yet.',
                  detail:
                      'Create a Figure or import a saved one to start a conversation.',
                  action: actionButton(
                    'Create a Figure',
                    () => leave(screens['figure.create']!),
                    icon: Icons.person_add_alt,
                  ),
                )
              : FigureGallery(
                  vault: widget.vault,
                  figures: [for (final group in groups) group.root],
                  onOpen: (f) => Navigator.pop(context, f),
                  onEdit: (f) async {
                    try {
                      await edit(f);
                      await WidgetsBinding.instance.endOfFrame;
                    } catch (e) {
                      if (mounted) notify(context, e);
                    }
                  },
                ),
        ),
      ),
      'figures',
    );
    if (selected != null && mounted) selectFigure(selected, resume: true);
  }

  Widget navigation(bool drawer, KeepDestinations screens) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final expanded = drawer || (wide && railOpen);
    final f = current;
    Widget link(
      IconData icon,
      String title,
      VoidCallback action, [
      bool selected = false,
      String? detail,
    ]) {
      void open() {
        if (drawer) Navigator.pop(context);
        action();
      }

      final hint = _touch ? null : detail;

      return expanded
          ? ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              minLeadingWidth: 20,
              horizontalTitleGap: 10,
              leading: Icon(icon, size: 20, color: selected ? null : muted),
              title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: hint == null
                  ? null
                  : Text(
                      hint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: technical,
                    ),
              selected: selected,
              onTap: open,
            )
          : Kept(
              shows: (icon, title, hint, selected),
              calls: open,
              builder: (context, now) => IconButton(
                tooltip: hint == null ? title : '$title\n$hint',
                onPressed: () => now()(),
                icon: Icon(
                  icon,
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : muted,
                ),
              ),
            );
    }

    // The collapsed rail has no room for a name. Its section rule takes the
    // What If color, so nothing there looks like a button that does nothing.
    Widget header(String label, {Widget? title, Color? rule}) => expanded
        ? Padding(
            padding: const EdgeInsets.fromLTRB(14, 16, 12, 6),
            child:
                title ??
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: muted),
                ),
          )
        : Tooltip(
            message: label,
            child: Divider(
              height: 20,
              thickness: 2,
              indent: 6,
              endIndent: 6,
              color: rule ?? const Color(0xff818385),
            ),
          );
    // Who, then this Figure's tools, then the wrench. Creating and importing
    // a Figure live in the gallery, and the profile lives in Settings.
    final top = [
      link(
        Icons.search,
        'Search Keep',
        screens['tools']!,
        false,
        KeepShortcut.tools.keys.join('+'),
      ),
      link(
        Icons.people_outline,
        'Figures',
        screens['figures']!,
        false,
        KeepShortcut.figures.keys.join('+'),
      ),
    ];
    Widget faces({required bool scrolls}) => FigureRail(
      face: (figure, size) => FigureFace(widget.vault, figure, size: size),
      groups: groups,
      pins: pinnedFigures,
      current: f?.id,
      expanded: expanded,
      scrolls: scrolls,
      onOpen: (group) {
        if (drawer) Navigator.pop(context);
        selectFigure(group.root, resume: true);
      },
      // The new order shows at once, before the preferences watch brings the
      // saved value back. A failed save puts the saved order back.
      onPins: (next) {
        final saved = roomOptions[_pinnedFigures];
        final order = jsonEncode(next);
        void show(String? pins) => setState(
          () => roomPreferences.value = {
            for (final MapEntry(:key, :value) in roomOptions.entries)
              if (key != _pinnedFigures) key: value,
            _pinnedFigures: ?pins,
          },
        );
        show(order);
        unawaited(
          guarded(() async {
            try {
              await saveOption(_pinnedFigures, order);
            } catch (_) {
              // Only while this order is still on screen. A later move or a
              // peer's order that the watch delivered meanwhile stays.
              if (mounted && roomOptions[_pinnedFigures] == order) show(saved);
              rethrow;
            }
          }),
        );
      },
    );
    final tools = [
      if (f != null) ...[
        if (f.roomLabel == null)
          header(f.name)
        else
          header(
            f.roomCaption,
            title: RoomHeading(
              f,
              style: const TextStyle(fontSize: 13, color: muted),
            ),
            rule: whatIfAccent,
          ),
        link(Icons.edit_outlined, 'Figure editor', screens['figure.identity']!),
        link(Icons.bookmarks_outlined, 'Memory', screens['memory']!),
        link(Icons.menu_book_outlined, 'Diary', screens['diary']!),
        link(Icons.history, 'Conversation history', screens['history']!),
        // Stays until a failed request offers its own details. A failure may
        // leave no reply to open a receipt from.
        link(
          Icons.receipt_long_outlined,
          'Last Request',
          screens['last-request']!,
        ),
      ],
    ];
    final inset = EdgeInsets.symmetric(horizontal: expanded ? 8 : 2);
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: Corners.docked,
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          // The portraits scroll by themselves so thirty Figures never push
          // the tools away. A short window has no room to hold both still.
          final roomy =
              box.maxHeight >= MediaQuery.textScalerOf(context).scale(720);
          return Column(
            children: [
              if (!drawer)
                Align(
                  alignment: expanded ? Alignment.centerLeft : Alignment.center,
                  child: menu(),
                ),
              if (roomy)
                Padding(
                  padding: inset,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: top,
                  ),
                ),
              Expanded(
                // ListTile paints its selection on the nearest Material. Keep
                // that ink inside the list, clear of the fixed rows.
                child: Material(
                  type: MaterialType.transparency,
                  clipBehavior: Clip.hardEdge,
                  child: roomy
                      ? Padding(padding: inset, child: faces(scrolls: true))
                      : ListView(
                          primary: false,
                          padding: inset,
                          children: [...top, faces(scrolls: false), ...tools],
                        ),
                ),
              ),
              if (roomy)
                Padding(
                  padding: inset,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: tools,
                  ),
                ),
              const Divider(),
              link(
                Icons.settings_outlined,
                'Settings',
                screens['settings']!,
                false,
                KeepShortcut.settings.keys.join('+'),
              ),
            ],
          );
        },
      ),
    );
  }

  static const _pinnedFigures = 'pinnedFigures';
  List<String> get pinnedFigures => _listed(_pinnedFigures);
  List<String> _listed(String option) => switch (roomOptions[option]) {
    final String saved when saved.isNotEmpty =>
      (jsonDecode(saved) as List).cast<String>(),
    _ => const [],
  };

  MessageActions messageActions(Figure f, Message m, String? selected) {
    final user = m.role == 'user';
    // A turn cannot be taken again while another one is in flight.
    final free = !session.pendingReplies.containsKey(f.id);
    VoidCallback run(String action) =>
        () => replyAction(action, f, m);
    final copy = KeepMenuAction(
      'Copy',
      Icons.copy_outlined,
      () => copyValueToClipboard(
        context,
        selected?.isNotEmpty == true ? 'selection' : 'message',
        selected?.isNotEmpty == true ? selected! : m.publicText,
      ),
      id: 'keep.message.copy',
    );
    final marked = favorites.contains(m.id);
    final favorite = KeepMenuAction(
      marked ? 'Remove from favorites' : 'Add to favorites',
      marked ? Icons.star_rounded : Icons.star_border_rounded,
      () => guarded(() => widget.vault.setFavorite(f.id, m.id, !marked)),
      id: 'keep.message.favorite',
    );
    final again = user
        ? KeepMenuAction(
            'Revise',
            Icons.edit_outlined,
            free ? run('Revise') : null,
          )
        : m.parent == null
        ? KeepMenuAction('Edit reply', Icons.edit_outlined, run('Edit reply'))
        : KeepMenuAction(
            'Regenerate',
            Icons.refresh,
            free ? run('Regenerate') : null,
          );
    return (
      quick: [favorite, copy, again],
      sections: [
        [
          copy,
          if (_touch)
            KeepMenuAction(
              'Select text',
              Icons.text_fields_outlined,
              () => selectText(m),
            ),
          favorite,
        ],
        [
          again,
          if (!user) ...[
            if (m.parent != null)
              KeepMenuAction(
                'Edit reply',
                Icons.edit_outlined,
                run('Edit reply'),
              ),
            KeepMenuAction(
              'Read aloud',
              Icons.volume_up_outlined,
              run('Read aloud'),
            ),
          ],
        ],
        if (!user && m.parent != null)
          [
            KeepMenuAction(
              'Leave out of future replies',
              Icons.visibility_off_outlined,
              run('Leave out of future replies'),
            ),
          ],
      ],
    );
  }

  Future<void> selectText(Message m) => dialog<void>(
    context,
    (c) => AlertDialog(
      scrollable: true,
      content: SelectableText(
        m.publicText,
        style: m.role == 'user' ? userWriting : reading,
      ),
      actions: [dialogButton(c, 'Close')],
    ),
  );

  // Only days with a message in the open chat can be chosen, so every answer
  // leads somewhere.
  Future<void> goToDate(Figure f, [DateTime? from]) async {
    final days = {
      for (final m in messages)
        if (m.created > 0) dayOf(messageTime(m)),
    };
    if (days.isEmpty) return;
    final sorted = days.toList()..sort();
    final start = from == null ? sorted.last : dayOf(from);
    final day = await showDatePicker(
      context: context,
      builder: datePickerFields,
      initialDate: days.contains(start) ? start : sorted.last,
      firstDate: sorted.first,
      lastDate: sorted.last,
      selectableDayPredicate: (day) => days.contains(dayOf(day)),
      helpText: 'Go to a date in this chat',
      confirmText: 'Go',
      errorInvalidText: 'There are no messages on that day.',
      routeSettings: const RouteSettings(name: 'date'),
    );
    if (day == null || !mounted || current?.id != f.id) return;
    final first = messages
        .where((m) => m.created > 0 && dayOf(messageTime(m)) == dayOf(day))
        .firstOrNull;
    if (first != null) transcript.currentState?.land(first.id);
  }

  Future<void> openFavorites(Figure f) async {
    final m = await open<Message>(FavoritesPage(widget.vault, f), 'favorites');
    if (m == null || !mounted || current?.id != f.id) return;
    if (!messages.any((x) => x.id == m.id)) {
      // It is on another branch. Open that branch whole, as History does.
      await branch(f, await widget.vault.branchEnd(f.id, m.id));
      // The branch has to be on the page before the page can go to it.
      await WidgetsBinding.instance.endOfFrame;
    }
    if (mounted && current?.id == f.id) transcript.currentState?.land(m.id);
  }

  Future<void> unsay(Figure f) async {
    final typed = draft.text, id = messages.last.id;
    flushDraft();
    try {
      final withdrawn = await widget.vault.unsay(f.id, id, draft: typed);
      if (withdrawn == null || !_sameHistory(f)) return;
      // The running reply can belong to another branch.
      if (session.pendingReplies[f.id]?.parent == id) session.cancelTurn(f.id);
      session.forgetEvidence({f.id});
      attached[f.id] = [...withdrawn.files, ...?attached[f.id]];
      if (current?.id != f.id) return;
      final changed = draft.text != typed;
      _setDraft(Vault.withdrawnDraft(withdrawn.text, draft.text));
      if (changed) writeDraft(f.id, draft.text);
      await refresh();
    } catch (e) {
      if (mounted) setState(() => error = failureText(e));
    }
  }

  // One button is Send, Stop and Retry in turn. The second tap of a double
  // tap would land on whatever the first one turned it into.
  Timer? _pressed;
  void pressOnce(VoidCallback act) {
    if (_pressed?.isActive ?? false) return;
    _pressed = Timer(kDoubleTapTimeout, () {});
    act();
  }

  // The draft controller outlives layout changes. Keep the composer identity
  // stable when the keyboard changes viewport height or the portrait moves;
  // a focus-loss regression came from changing it. Enter and the Send button
  // converge on submit; the composing range lets the IME finish input without
  // accidentally submitting a turn.
  Widget composer(Figure f, PendingReply? pending, KeepDestinations screens) {
    final busy = pending != null;

    final unanswered = !busy && messages.lastOrNull?.role == 'user';
    final VoidCallback? toggleMode = busy || unanswered
        ? null
        : () => toggleDirector(f);
    final refinement = Refinement.from(roomOptions['refinement']);
    void submit() {
      if (busy) return;
      final text = draft.text.trim();
      // The pending user message already owns its attachments and place in
      // history. Retry attaches direction to that reply without adding a turn.
      if (unanswered) {
        send(direction: _typedAhead.contains(f.id) ? null : text);
      } else if (text.isNotEmpty ||
          attached[f.id]?.any((file) => file.image) == true) {
        _typedAhead.remove(f.id);
        send(text: text);
      }
    }

    final input = identifiedControl(
      'keep.room.composer',
      TextField(
        key: ValueKey(f.id),
        controller: draft,
        focusNode: draftFocus,
        style: userWriting,
        onChanged: (value) {
          if (value.trim().isEmpty) {
            _typedAhead.remove(f.id);
          } else if (busy) {
            _typedAhead.add(f.id);
          }
          draftTimer?.cancel();
          draftTimer = Timer(
            const Duration(milliseconds: 250),
            () => writeDraft(f.id, value),
          );
        },
        minLines: 1,
        maxLines: 5,
        decoration: InputDecoration(
          isDense: true,
          contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          hintMaxLines: 1,
          hintText: unanswered
              ? 'Optional direction for this reply'
              : attached[f.id]?.isNotEmpty == true &&
                    !attached[f.id]!.any((file) => file.image)
              ? 'Add a message to send with the file'
              : f.directing
              ? 'Direct the scene'
              : 'Message ${f.name}',
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          filled: false,
        ),
      ),
    );
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 12),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            borderRadius: Corners.card,
            boxShadow: Depth.raised,
            // An outline only while it says something about the next message.
            border: f.directing || f.roomLabel != null
                ? Border.all(color: f.directing ? brass : whatIfAccent)
                : null,
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: Focus(
                    canRequestFocus: false,
                    onKeyEvent: (_, event) {
                      final value = draft.value;
                      if (!value.composing.isCollapsed) {
                        return KeyEventResult.ignored;
                      }
                      final keyboard = HardwareKeyboard.instance;
                      if (KeepShortcut.asterisk.binding.accepts(
                            event,
                            keyboard,
                          ) &&
                          value.selection.isValid) {
                        final range = value.selection;
                        draft.value = TextEditingValue(
                          text: value.text.replaceRange(
                            range.start,
                            range.end,
                            '*',
                          ),
                          selection: TextSelection.collapsed(
                            offset: range.start + 1,
                          ),
                        );
                        writeDraft(f.id, draft.text);
                        return KeyEventResult.handled;
                      }
                      if (toggleMode != null &&
                          KeepShortcut.director.binding.accepts(
                            event,
                            keyboard,
                          )) {
                        if (event is KeyDownEvent) toggleMode();
                        return KeyEventResult.handled;
                      }
                      // End still moves through a draft that has text.
                      if (event is KeyDownEvent &&
                          event.logicalKey == KeepShortcut.latest.key &&
                          value.text.isEmpty) {
                        transcript.currentState?.latest();
                        return KeyEventResult.handled;
                      }
                      if (!sendsDraft(event)) return KeyEventResult.ignored;
                      if (event is KeyDownEvent) submit();
                      return KeyEventResult.handled;
                    },
                    child: input,
                  ),
                ),
                Row(
                  children: [
                    ComposerMenu(
                      key: ValueKey(f.id),
                      draft: draft,
                      directing: f.directing,
                      toggleMode: toggleMode,
                      acceptsImages: f.route.acceptsImages,
                      attachDocument: busy || unanswered
                          ? null
                          : () => attach(f, images: false),
                      attachPicture:
                          busy ||
                              unanswered ||
                              attached[f.id]?.any((file) => file.image) == true
                          ? null
                          : () => attach(f, documents: false),
                      addAside: busy || unanswered
                          ? null
                          : () => guarded(() => narratorAside(f)),
                      screens: screens,
                      rooms: [
                        for (final group in groups)
                          if (group.rooms.any((r) => r.id == f.id) &&
                              (group.rooms.length > 1 ||
                                  group.root.roomLabel != null))
                            for (final r in group.rooms)
                              (
                                id: r.id,
                                label: r.roomLabel ?? 'Main',
                                scenario: r.roomLabel != null,
                                current: r.id == f.id,
                                open: () => selectFigure(r),
                              ),
                      ],
                      afterDark: f.afterDark,
                      // A reply in flight was assembled for the other setting.
                      toggleAfterDark: busy || unanswered
                          ? null
                          : () => guarded(() async {
                              await widget.vault.saveFigure(f.id, {
                                'afterDark': f.afterDark ? '' : 'on',
                              }, opened: f);
                              await refresh();
                            }),
                    ),
                    const Spacer(),
                    ValueListenableBuilder(
                      valueListenable: voice.active,
                      builder: (_, active, _) => active
                          ? button(
                              Icons.stop_circle_outlined,
                              'Stop playback',
                              () => guarded(voice.stop),
                            )
                          : const SizedBox.shrink(),
                    ),
                    if (Theme.of(context).platform == TargetPlatform.windows)
                      DictationButton(
                        (decode) => finishDictation(f, refinement, decode),
                        key: ValueKey((f.id, f.historyGeneration)),
                        // The open microphone would write a reading into the
                        // draft.
                        listening: (on) {
                          _dictating = on;
                          return on ? voice.stop() : Future.value();
                        },
                      ),
                    if (messages.lastOrNull?.role == 'user' &&
                        pending?.replacedId == null)
                      button(Icons.undo, 'Unsay', () => unsay(f)),
                    // A running turn owns this button as Stop. The user message
                    // stays, so Retry and Unsay follow as for any unanswered
                    // turn, and a stopped regeneration leaves the saved reply.
                    identifiedControl(
                      busy ? 'keep.room.stop' : 'keep.room.send',
                      ValueListenableBuilder(
                        valueListenable: draft,
                        builder: (_, value, _) => IconButton.filled(
                          style: IconButton.styleFrom(
                            fixedSize: const Size.square(48),
                            disabledBackgroundColor: control,
                            disabledForegroundColor: muted,
                            backgroundColor: f.roomLabel == null
                                ? null
                                : whatIfAccent,
                            foregroundColor: ink,
                          ),
                          tooltip: busy
                              ? 'Stop reply'
                              : unanswered
                              ? 'Retry reply'
                              : 'Send',
                          onPressed: pending == null
                              ? unanswered ||
                                        value.text.trim().isNotEmpty ||
                                        attached[f.id]?.any((a) => a.image) ==
                                            true
                                    ? () => pressOnce(submit)
                                    : null
                              : pending.cancelled
                              ? null
                              : () => pressOnce(() => session.cancelTurn(f.id)),
                          icon: Icon(
                            busy
                                ? Icons.stop
                                : unanswered
                                ? Icons.refresh
                                : Icons.arrow_upward,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget roomMenu(Figure f, KeepDestinations screens) => RoomActions(
    screens,
    key: ValueKey(f.id),
    sidebar: Theme.of(context).platform == TargetPlatform.windows,
    readReplies: roomOptions['readReplies'] == 'on',
    toggleReadReplies: () => guarded(
      () => saveOption(
        'readReplies',
        roomOptions['readReplies'] == 'on' ? 'off' : 'on',
      ),
    ),
    suggestMemory: () => reflectNow(f, memoryOnly: true),
    reflect: () => reflectNow(f),
  );

  Widget search(KeepDestinations screens) =>
      roundButton('Search Keep', const Icon(Icons.search), screens['tools']!);

  Widget chat(Figure? f, KeepDestinations screens) {
    final windows = Theme.of(context).platform == TargetPlatform.windows;
    final revealing = !_revealed && windows;
    if (f == null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              Image.asset(
                'assets/keep-mark.png',
                frameBuilder: !revealing
                    ? null
                    : (_, child, frame, _) {
                        if (frame != null) _revealRoom();
                        return child;
                      },
                errorBuilder: (_, error, stack) {
                  if (revealing) _revealRoom();
                  return const Icon(Icons.broken_image_outlined);
                },
                width: (MediaQuery.sizeOf(context).shortestSide * .34).clamp(
                  96.0,
                  256.0,
                ),
                excludeFromSemantics: true,
              ),
              Text('Figures', style: heading.copyWith(fontSize: 28)),
              // Nothing else clears an error here until a Figure opens.
              if (error != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: problemText(context, error!)),
                    identifiedControl(
                      'keep.room.dismissError',
                      IconButton(
                        tooltip: 'Dismiss error',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() => error = null),
                      ),
                    ),
                  ],
                ),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  actionButton(
                    'Create a Figure',
                    screens['figure.create']!,
                    button: FilledButton.icon,
                    icon: Icons.add,
                  ),
                  actionButton(
                    'Import Figure',
                    screens['figure.import']!,
                    button: OutlinedButton.icon,
                    icon: Icons.file_open_outlined,
                  ),
                ],
              ),
              actionButton('Your profile', screens['profile']!),
            ],
          ),
        ),
      );
    }
    final pending = session.pendingReplies[f.id];
    final busy = pending != null;
    final retake = pending?.replacedId;
    // The retake is a preview of a fork off this head. If History or sync
    // moves the head, the preview must stop masking the selected branch.
    final cut = retake != null && pending!.expectedHead == f.head
        ? messages.indexWhere((message) => message.id == retake)
        : -1;
    final count = cut >= 0 ? cut : messages.length;
    final showPending =
        pending != null &&
        (cut >= 0 ||
            (retake == null &&
                messages.lastOrNull?.role == 'user' &&
                messages.last.id == pending.parent));
    if (showPending && _openingReply != pending.id) {
      _openingReply = pending.id;
      scrollback.following = true;
    } else if (!showPending && _openingReply != messages.lastOrNull?.id) {
      _openingReply = null;
      scrollback.following = false;
    }
    final conversation = count == 0 && !showPending
        ? Center(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    onPressed: screens['figure.identity'],
                    child: Text(
                      f.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: heading.copyWith(fontSize: 30),
                    ),
                  ),
                  if (f.head == null && !busy)
                    identifiedControl(
                      'keep.room.opening',
                      FilledButton.tonalIcon(
                        onPressed: () => startWithFigure(f),
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('Write first message as Figure'),
                      ),
                    ),
                ],
              ),
            ),
          )
        : Transcript(
            key: transcript,
            figure: f,
            messages: count == messages.length
                ? messages
                : messages.sublist(0, count),
            controller: scrollback,
            favorites: favorites,
            actions: (m, selected) => messageActions(f, m, selected),
            pickDay: (day) => guarded(() => goToDate(f, day)),
            touch: _touch,
            pending: showPending ? pending.inference : null,
            pendingId: showPending ? pending.id : null,
            openingId: _openingReply,
          );
    final empty = count == 0 && !showPending;
    // Read above Scaffold. Its resized body has already consumed the inset.
    final keyboardOpen = MediaQuery.viewInsetsOf(context).bottom > 0;
    final center =
        empty &&
        !keyboardOpen &&
        error == null &&
        (attached[f.id]?.isEmpty ?? true);
    final failed = error is Inference
        ? error as Inference
        : session.evidence
              .where(
                (e) =>
                    error != null &&
                    e.figure == f.id &&
                    e.operation == 'Conversation' &&
                    identical(e.failure, error),
              )
              .lastOrNull;
    final result = failed?.hostResult;
    final route = error is RouteUnavailable
        ? (error as RouteUnavailable).route
        : failed?.dispatch?.route;
    Future<void> changeHost() async {
      final a = (await ProviderAccount.all())
          .where((a) => a.config.id == route!.config.id)
          .firstOrNull;
      if (a == null) {
        throw StateError(
          'The provider is no longer configured. Choose another Actor model for this Figure.',
        );
      }
      if (mounted) await manageRoute(context, widget.vault, a, route!.model);
    }

    final unavailable =
        failed?.failure?.providerUnavailable == true && result?.points == 2;
    final next = result?.next;
    final notices = <Widget>[
      if (error != null)
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (route != null)
                      Text(
                        [
                          if (result?.key case final key?)
                            failed?.stats['Routed backend'] == null
                                ? 'Requested ${key.host}'
                                : key.host
                          // A reported name that matched no requested tag
                          // leaves key null (measureHost); it was reported.
                          else if (failed?.stats['Reported host (unrecognized)']
                              case final host?)
                            'Reported $host · not the requested ${failed!.stats['Requested host']}'
                          // requestBytes is unset until the body is written
                          // (conversation.dart, _Flight.post).
                          else if (failed != null &&
                              failed.requestBytes == null)
                            'Not sent'
                          else if (failed != null)
                            'Host not reported',
                          if (unavailable) 'Provider unavailable',
                          route.model,
                          route.config.name,
                        ].join(' · '),
                        style: const TextStyle(
                          color: danger,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    if (unavailable)
                      Text(
                        'HTTP ${failed?.status ?? "–"} · ${result!.strikes}/${result.limit} points · ${hostStatus(result.block, null)}',
                      )
                    else if (error is! Inference)
                      problemText(
                        context,
                        error!,
                        editActor: failed == null
                            ? null
                            : screens['figure.actor'],
                      ),
                    if (result != null && result.reason != null && !unavailable)
                      Text(
                        '${result.banned ? "Automatically blocked" : "Penalty"} · ${result.strikes} of ${result.limit} points · ${result.block == null ? "Degraded" : hostStatus(result.block, null)}${error is Inference ? " · ${result.reason}" : ""}',
                        style: const TextStyle(color: danger),
                      ),
                    if (next != null) Text('Next eligible host · $next'),
                    if (route != null)
                      Wrap(
                        children: [
                          if (next != null &&
                              failed != null &&
                              failed.replyHead == f.head)
                            actionButton(
                              'Retry with $next',
                              () => send(
                                retry: failed,
                                direction: failed.replyDirection,
                                regenerate: failed.retake,
                              ),
                            ),
                          if (unavailable)
                            actionButton(
                              'Details',
                              () => dialog<void>(
                                context,
                                (ctx) => AlertDialog(
                                  title: const Text('Provider unavailable'),
                                  content: SingleChildScrollView(
                                    child: problemText(ctx, error!),
                                  ),
                                  actions: [dialogButton(ctx, 'Close')],
                                ),
                              ),
                            ),
                          if (result?.key case final key?)
                            if (result!.banned)
                              actionButton(
                                'Undo',
                                () => guarded(() async {
                                  final db = widget.vault.db;
                                  await unblockHost(db, key);
                                  // The same failure can also have paused the
                                  // host for the whole account (measureHost).
                                  final rules = await HostRules.read(db);
                                  final wider = rules.blocked(key);
                                  if (wider != null && wider.automatic) {
                                    await unblockHost(db, wider.key);
                                  }
                                  if (mounted) setState(() => error = null);
                                }),
                              ),
                          if (result?.key case final key?)
                            actionButton(
                              'Block permanently',
                              () => guarded(() async {
                                await chooseBlock(context, widget.vault, key);
                                if (!mounted) return;
                                final rules = await HostRules.read(
                                  widget.vault.db,
                                );
                                if (mounted &&
                                    rules.blocked(key)?.automatic == false) {
                                  setState(() => error = null);
                                }
                              }),
                            ),
                          actionButton(
                            'Change host',
                            () => guarded(changeHost),
                          ),
                          if (error is RouteUnavailable)
                            actionButton(
                              'Actor settings',
                              screens['figure.actor'],
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            identifiedControl(
              'keep.room.dismissError',
              IconButton(
                tooltip: 'Dismiss error',
                icon: const Icon(Icons.close),
                onPressed: () => setState(() => error = null),
              ),
            ),
          ],
        ),
      if (attached[f.id] case final files? when files.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final file in files)
                InputChip(
                  tooltip: file.name,
                  label: Text(
                    file.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onDeleted: () => setState(() => files.remove(file)),
                ),
            ],
          ),
        ),
    ];
    final lane = LayoutBuilder(
      builder: (context, box) => Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (center &&
              box.maxHeight > MediaQuery.textScalerOf(context).scale(320))
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: conversation,
            )
          else
            Expanded(child: conversation),
          if (notices.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: box.maxHeight * .36),
              child: SingleChildScrollView(
                primary: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: notices,
                ),
              ),
            ),
          // Let the text field scroll internally when an IME leaves less
          // space than the normal five-line draft.
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: box.maxHeight * (notices.isEmpty ? 1 : .64),
            ),
            // The key keeps the composer's element, and so its focus, when a
            // notice appears above it and when a first or removed portrait
            // builds the room anew around it.
            child: KeyedSubtree(
              key: _composer,
              child: composer(f, pending, screens),
            ),
          ),
        ],
      ),
    );
    return RoomPortrait(
      widget.vault,
      f,
      portraitShare,
      portraitSize,
      savePortrait,
      Stack(
        children: [
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: lane,
            ),
          ),
          if (windows)
            Positioned(
              top: Space.s,
              right: Space.m,
              child: Column(
                spacing: Space.s,
                children: [
                  roomMenu(f, screens),
                  if (f.roomLabel != null)
                    WhatIfMark(f, screens['figure.identity']!),
                ],
              ),
            ),
        ],
      ),
      keyboardOpen: keyboardOpen,
      onFirstPaint: revealing ? _revealRoom : null,
      header: portraitHandset(context) || windows
          ? null
          : RoomHeader(
              figure: f,
              menu: menu(),
              openFigure: screens['figure.identity']!,
              actions: [search(screens), roomMenu(f, screens)],
            ),
      phoneControls: portraitHandset(context)
          ? (reveal) => PhoneControls(
              vault: widget.vault,
              figure: f,
              menu: roundButton(
                'Navigation',
                const Icon(Icons.menu),
                toggleSidebar,
              ),
              search: search(screens),
              more: roomMenu(f, screens),
              openFigure: screens['figure.identity']!,
              reveal: reveal,
            )
          : null,
      placement: roomOptions['portraitPlacement'] ?? 'Auto',
      fitEntire: roomOptions['fitPortrait'] == 'on',
      thought:
          roomOptions['prepareWandering'] == 'on' &&
              !busy &&
              messages.lastOrNull?.role == 'assistant'
          ? WanderingBubble(
              session,
              f,
              messages.last,
              int.tryParse(roomOptions['quietStart'] ?? '') ?? 1320,
              int.tryParse(roomOptions['quietEnd'] ?? '') ?? 480,
              key: ValueKey(messages.last.id),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final desktop = Theme.of(context).platform == TargetPlatform.windows;
    if (!loaded || (desktop && !portraitInitialized)) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final f = current;
    final screens = screenActions(f);

    final room = CallbackShortcuts(
      // Search Keep and Back are bound above the Navigator (main.dart), so they
      // also work over a page.
      bindings: {
        KeepShortcut.sidebar.binding: toggleSidebar,
        KeepShortcut.figures.binding: screens['figures']!,
        KeepShortcut.create.binding: screens['figure.create']!,
        if (f != null) KeepShortcut.compose.binding: draftFocus.requestFocus,
        if (f != null)
          KeepShortcut.stop.binding: () {
            if (session.pendingReplies.containsKey(f.id)) {
              session.cancelTurn(f.id);
            } else {
              guarded(voice.stop);
            }
          },
        KeepShortcut.settings.binding: screens['settings']!,
        KeepShortcut.guide.binding: screens['keyboard-shortcuts']!,
        KeepShortcut.help.binding: screens['help']!,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: _roomScaffold,
          backgroundColor: Colors.transparent,
          drawer: !desktop || narrow
              ? Drawer(child: SafeArea(child: navigation(true, screens)))
              : null,
          appBar: !desktop && f == null
              ? AppBar(
                  // The bar centres only what it sees is an IconButton.
                  leading: Center(child: menu()),
                  titleSpacing: 0,
                  title: const Text('Keep'),
                  actions: [search(screens)],
                )
              : null,
          body: SafeArea(
            // On an upright phone RoomPortrait places the image and bar
            // separately so only the artwork can extend into the status bar.
            top: f != null && !portraitHandset(context),
            bottom: false,
            child: Row(
              children: [
                if (desktop) ...[
                  SizedBox(
                    width: railOpen && !narrow ? 244 : 52,
                    child: navigation(false, screens),
                  ),
                ],
                Expanded(child: chat(f, screens)),
              ],
            ),
          ),
        ),
      ),
    );
    if (!desktop) return KeepBackdrop(child: room);
    return KeepBackdrop(
      child: AnimatedOpacity(
        opacity: _revealed ? 1 : 0,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: Offstage(offstage: !_revealed, child: room),
      ),
    );
  }
}
