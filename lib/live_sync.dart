part of 'sync.dart';

// Foreground synchronization is driven by committed outbox edits and the
// remote head notification. SSE is a hint, never an authenticated history:
// every pull and publish still passes through the same serialized ledger.
// Keep the hint socket separate so a stopped listener cannot abort a commit.
// The room decides when this runs: on Android while Keep is visible, on a
// desktop for as long as the vault is open.
class _AutomaticSync {
  final VaultSync owner;
  _AutomaticSync(this.owner);

  StreamSubscription? _pairing, _dirty;
  String? _paired;
  bool _visible = false, _closed = false, _connected = false;
  int _generation = 0;
  HttpClient? _listener;
  Timer? _debounce, _periodic, _reconnect, _retiring;
  Future<void>? _running;
  bool _again = false;
  // The stream's failed connections and the exchange's failures in a row.
  int _failures = 0, _missed = 0, _ticks = 0;

  void start(void Function(bool) paired) {
    _pairing = owner.vault.db
        .watch('SELECT epoch FROM sync_meta WHERE paired=1')
        .map((rows) => rows.firstOrNull?['epoch'] as String?)
        .distinct()
        .listen((code) {
          if (_closed) return;
          _stopForeground();
          _paired = code;
          paired(code != null);
          if (_visible && code != null) _startForeground();
        });
    unawaited(_finishRetirements());
  }

  // The open vault need not be paired for this.
  Future<void> _finishRetirements() async {
    if (_closed || !await owner.finishRetirements() || _closed) return;
    _retiring = Timer(const Duration(minutes: 2), _finishRetirements);
  }

  void foreground(bool visible) {
    if (_closed || _visible == visible) return;
    _visible = visible;
    if (!visible) {
      _stopForeground();
    } else if (_paired != null) {
      _startForeground();
    }
  }

  void _startForeground() {
    final generation = ++_generation;
    _failures = _missed = _ticks = 0;
    _dirty = owner.vault.db
        .watch('SELECT EXISTS(SELECT 1 FROM sync_rows WHERE dirty=1) AS n')
        .listen((rows) {
          if (_current(generation) && (rows.single['n'] as int) != 0) {
            _wake();
          }
        });
    _wake();
    unawaited(_listen(generation));
    // A disconnected or unsupported stream gets a bounded foreground poll.
    // While the stream is healthy, an occasional reconcile catches roster
    // changes (which do not necessarily advance the head) and missed events.
    // Exchanges that keep failing slow the poll down to that same two minutes.
    // A new edit or a reconnected stream still wakes it at once.
    _periodic = Timer.periodic(const Duration(seconds: 5), (_) {
      final wait = _connected ? 24 : (1 << _missed.clamp(0, 5)).clamp(1, 24);
      if (++_ticks >= wait) {
        _ticks = 0;
        _wake();
      }
    });
  }

  bool _current(int generation) =>
      !_closed && _visible && _paired != null && generation == _generation;

  void _wake() {
    if (_closed || !_visible || _paired == null) return;
    if (_running != null) {
      _again = true;
      return;
    }
    // Drain bursts of SQLite changes as a single publication.
    _debounce ??= Timer(const Duration(milliseconds: 200), () {
      _debounce = null;
      _running = _run();
    });
  }

  Future<void> _run() async {
    try {
      await owner.sync();
      _missed = 0;
    } on SyncFailure {
      _missed++;
      // Status is owned by VaultSync; reconnect/poll supplies recovery.
      // Do not spin on an unpublishable dirty row.
      _again = false;
    } finally {
      _running = null;
      if (_again) {
        _again = false;
        _wake();
      }
    }
  }

  Future<void> _listen(int generation) async {
    if (!_current(generation)) return;
    final client = _listener = privateClient()
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = await owner._exclusive(() async {
        if (!_current(generation) || await owner.pairingCode() != _paired) {
          return null;
        }
        owner._code = _paired;
        await owner._identity();
        return owner._url('control/head');
      });
      if (uri == null || !_current(generation)) return;
      final request = await privateRequest(client, 'GET', uri);
      request.headers.set(HttpHeaders.acceptHeader, 'text/event-stream');
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      // The owner's configured database origin remains the credential boundary.
      // Do not forward an authenticated stream to a different URL on redirect.
      // The same verified ledger remains available through foreground polling.
      if (response.statusCode != 200 ||
          response.headers.contentType?.mimeType != 'text/event-stream') {
        return;
      }
      _connected = true;
      _failures = 0;
      String event = '';
      await for (final line
          in response
              .timeout(const Duration(seconds: 90))
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (!_current(generation)) return;
        if (line.startsWith('event:')) {
          event = line.substring(6).trim();
        } else if (line.isEmpty) {
          if (event == 'put' || event == 'patch') _wake();
          if (event == 'cancel' || event == 'auth_revoked') {
            // Reauthorize through the normal account operation.
            if (event == 'auth_revoked') owner._expiresAtTick = 0;
            _wake();
            break;
          }
          event = '';
        }
      }
    } catch (_) {
      // Socket loss is not a data failure. A verified sync reports its own
      // errors; a reconnect and the fallback poll will try the actual ledger.
    } finally {
      client.close(force: true);
      if (identical(_listener, client)) {
        _listener = null;
        _connected = false;
      }
      if (_current(generation)) {
        final delay = Duration(seconds: 5 * (1 << _failures.clamp(0, 4)));
        _failures++;
        _reconnect = Timer(delay, () => unawaited(_listen(generation)));
      }
    }
  }

  void _stopForeground() {
    ++_generation;
    _connected = false;
    _listener?.close(force: true);
    _listener = null;
    unawaited(_dirty?.cancel());
    _dirty = null;
    _debounce?.cancel();
    _debounce = null;
    _periodic?.cancel();
    _periodic = null;
    _reconnect?.cancel();
    _reconnect = null;
    _again = false;
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _retiring?.cancel();
    _stopForeground();
    unawaited(_pairing?.cancel());
    _pairing = null;
  }
}
