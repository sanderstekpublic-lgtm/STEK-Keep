import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:material_ui/material_ui.dart';
import 'lab.dart';

typedef KeepDestinations = Map<String, Future<void> Function()>;
typedef _Sections = ({
  String Function() current,
  Map<String, VoidCallback> choices,
  bool Function()? saving,
});

/// Route names are public screen addresses. No message, Figure name, vault
/// contents or credential is returned to a platform caller.
final keepNavigation = KeepNavigation();

// Navigation is ordinary UI dispatch with an acknowledgement, not a separate
// app controller. Route identity can change during a transition; even equal
// named routes are not interchangeable when a dialog opens or closes. The lab
// view token and settling checks coordinate observations with actual controls.
// Keep production navigation limited to screen-level actions; the richer debug
// control protocol is not part of the release's data interface.
class KeepNavigation extends NavigatorObserver {
  static const channel = BasicMessageChannel<String>(
    'keep/navigation',
    StringCodec(),
  );
  KeepDestinations? Function()? destinations;
  Route<dynamic>? _top;
  int _revision = 0;
  String get _view => '$labInstance.$_revision.$location';
  final _stack = <Route<dynamic>>[];
  int _closing = 0;
  Completer<String>? _arrival;
  final _links = Expando<KeepDestinations>();
  void links(BuildContext context, KeepDestinations choices) {
    final route = ModalRoute.of(context);
    if (route != null) _links[route] = choices;
  }

  final _sections = Expando<_Sections>();
  void sections(
    BuildContext context, {
    required String Function() current,
    required Map<String, VoidCallback> choices,
    bool Function()? saving,
  }) {
    final route = ModalRoute.of(context);
    if (route != null) {
      _sections[route] = (current: current, choices: choices, saving: saving);
    }
  }

  // Capture the active route before the palette itself becomes the top route.
  // Editors supply local actions so a search never opens a second copy of a draft.
  KeepDestinations commandTargets(KeepDestinations room) => {
    ...room,
    if (_top != null) ...?_links[_top!],
    for (final entry
        in _currentSections?.choices.entries ??
            const <MapEntry<String, VoidCallback>>[])
      entry.key: () async => entry.value(),
  };

  bool get editingFigure =>
      _currentSections?.choices.containsKey('figure.identity') == true ||
      _currentSections?.choices.containsKey('figure.create') == true;
  bool get canLeaveForRoom => _canReturn;
  bool get saving => _currentSections?.saving?.call() == true;

  String get location {
    final top = _top;
    if (top != null) {
      final parts = _sections[top];
      if (parts != null) return parts.current();
    }
    final name = _top?.settings.name;
    if (name == '/') return 'room';
    return name ?? (_top is PopupRoute ? 'dialog' : 'page');
  }

  void start() => channel.setMessageHandler(handle);
  @override
  void didPush(Route route, Route? previousRoute) => _stack.add(route);
  @override
  void didPop(Route route, Route? previousRoute) {
    _stack.remove(route);
    // A popped dialog can still cover the revealed page until its overlay exits.
    if (kDebugMode && route is TransitionRoute) {
      _closing++;
      route.completed.then((_) => _closing--);
    }
  }

  @override
  void didRemove(Route route, Route? previousRoute) => _stack.remove(route);
  @override
  void didReplace({Route? newRoute, Route? oldRoute}) {
    if (oldRoute == null) return;
    final index = _stack.indexOf(oldRoute);
    if (index >= 0 && newRoute != null) _stack[index] = newRoute;
  }

  @override
  void didChangeTop(Route topRoute, Route? previousTopRoute) {
    _revision++;
    _top = topRoute;
    final arrival = _arrival;
    if (arrival != null && !arrival.isCompleted) arrival.complete(location);
  }

  // Returning directly to the room may close browsing routes, never a draft.
  static const _browsing = {
    '/',
    'settings',
    'enthusiast-stats',
    'providers',
    'help',
    'help.article',
    'keyboard-shortcuts',
    'figures',
    'last-request',
    'memory',
    'diary',
    'album',
    'favorites',
    'history',
    'tools',
  };
  bool get _canReturn =>
      _stack.every((r) => _browsing.contains(r.settings.name));

  /// Whether only browsing routes lie under the topmost route called [name].
  /// popUntil runs no route's PopScope, so a caller that closes everything
  /// under a page at once (the vault switch in studio.dart openVault) checks
  /// this first. Routes above that page belong to its own flow.
  bool onlyBrowsingBelow(String name) {
    final at = _stack.lastIndexWhere((r) => r.settings.name == name);
    return _stack
        .take(at < 0 ? _stack.length : at)
        .every((r) => _browsing.contains(r.settings.name));
  }

  bool _moving = false;

  _Sections? get _currentSections => _top == null ? null : _sections[_top!];
  KeepDestinations? get _currentTargets {
    final targets = destinations?.call();
    // Field shortcuts focus controls inside the editor. They are palette
    // actions, not screen addresses for the native navigation channel.
    if (_top != null) {
      _links[_top!]?.forEach((key, action) {
        if (!key.startsWith('field.')) targets?[key] = action;
      });
    }
    return targets;
  }

  Iterable<String> _available(KeepDestinations targets) =>
      _currentSections?.saving?.call() == true
      ? const {}
      : {
          if (_canReturn) 'room',
          if (_top?.settings.name != null) ...targets.keys,
          ...?_currentSections?.choices.keys,
        };

  Future<bool> _settled() async {
    final route = _top;
    final elapsed = Stopwatch()..start();
    while (_closing > 0 ||
        route is TransitionRoute &&
            (route.animation?.isAnimating == true ||
                route.secondaryAnimation?.isAnimating == true)) {
      if (elapsed.elapsedMilliseconds > 1200 || route != _top) return false;
      await labFrame();
    }
    return route == _top;
  }

  Future<String> handle(String? request) async {
    if (kDebugMode && request != null && request.startsWith('lab ')) {
      if (_moving) return 'ERROR Navigation or input is in progress';
      _moving = true;
      try {
        var op = request.substring(4);
        if (!const {'identity', 'diagnostics', 'settle'}.contains(op) &&
            !await _settled()) {
          return 'ERROR Screen changed or is still transitioning. Use inspect.';
        }
        if (op.startsWith('at ')) {
          final end = op.indexOf(' ', 3);
          if (end < 0 || op.substring(3, end) != _view) {
            return 'ERROR The observed view has changed. Current screen: $location. Use inspect before acting.';
          }
          op = op.substring(end + 1);
          if (op == 'back' || op.startsWith('open ')) {
            final targets = _currentTargets;
            if (targets == null) {
              return 'ERROR Vault unavailable. Use diagnostics.';
            }
            return await _move(op, targets, _currentSections);
          }
        }
        final observed = _view;
        final reply = await handleLab(
          op,
          () => location,
          () => observed == _view,
        );
        if (op != 'inspect' || !reply.startsWith('OK')) return reply;
        final targets = _currentTargets;
        return [
          'OK',
          'kit=1',
          'view=$_view',
          'screen=${targets == null ? 'startup' : location}',
          'back=${_currentSections?.saving?.call() != true && (navigator?.canPop() ?? false)}',
          'open=${targets == null ? '' : _available(targets).join(' ')}',
          if (reply.length > 3) reply.substring(3),
        ].join('\n');
      } catch (error) {
        return 'ERROR ${labLine(error)}';
      } finally {
        _moving = false;
      }
    }
    final targets = _currentTargets;
    if (targets == null || navigator == null) {
      return 'ERROR Keep is opening its vault';
    }
    if (request == 'where') return 'OK $location';
    final parts = _currentSections;
    if (request == 'list') {
      return ['OK', ..._available(targets)].join('\n');
    }
    if (_moving) return 'ERROR Navigation is in progress';
    _moving = true;
    try {
      return await _move(request, targets, parts);
    } finally {
      _moving = false;
    }
  }

  Future<String> _move(
    String? request,
    KeepDestinations targets,
    _Sections? parts,
  ) async {
    // The saved Figure becomes the current room when its editor returns.
    // Opening a route over that editor mid-save would capture the old room.
    if (parts?.saving?.call() == true) {
      return 'ERROR Wait for the current save to finish.';
    }
    if (request == 'back') {
      if (!await navigator!.maybePop()) return 'ERROR Already at $location';
      await WidgetsBinding.instance.endOfFrame;
      return 'OK $location';
    }
    if (request == null || !request.startsWith('open ')) {
      return 'ERROR Use list, where, back, or open <id>';
    }
    final id = switch (request.substring(5)) {
      'soul-engine' => 'figure.soul-engine',
      'audio' => 'settings.voice',
      final address => address,
    };
    bool arrivedAtTarget() =>
        id == location || (id == 'settings' && _top?.settings.name == id);
    if (arrivedAtTarget()) return 'OK $id';
    final select = parts?.choices[id];
    if (select != null) {
      select();
      await WidgetsBinding.instance.endOfFrame;
      return location == id ? 'OK $id' : 'ERROR The section did not open';
    }
    if (id == 'room') {
      if (!_canReturn) {
        return 'ERROR Save or close $location first';
      }
      navigator!.popUntil((r) => r.isFirst);
      await WidgetsBinding.instance.endOfFrame;
      return 'OK $location';
    }
    final open = targets[id];
    if (open == null) {
      return 'ERROR Unavailable destination "$id". Use list for this room';
    }
    if (_top?.settings.name == null) {
      return 'ERROR Close the current $location first';
    }
    // A new destination sits above the current screen; Back restores its draft.
    // A route future normally resolves on dismissal. Acknowledge its arrival
    // when Navigator installs it and Flutter finishes the first frame instead.
    final arrived = _arrival = Completer<String>();
    try {
      await Future.any([
        arrived.future,
        Future.sync(open).then((_) => location),
      ]).timeout(const Duration(seconds: 5));
      await WidgetsBinding.instance.endOfFrame;
      return arrivedAtTarget()
          ? 'OK $id'
          : 'ERROR Opened $location instead of $id';
    } on TimeoutException {
      return 'ERROR $id did not open';
    } catch (_) {
      return 'ERROR Could not open $id. See the app for details';
    } finally {
      _arrival = null;
    }
  }
}
