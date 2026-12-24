import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyEvent, KeyUpEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'conversation.dart' show Inference;
import 'figure_reply.dart';
import 'keep_menu.dart';
import 'keyboard_shortcuts.dart';
import 'message_card.dart';
import 'vault.dart' show Figure, Message, narratorAsides;

// The vault counts a message's time in microseconds.
DateTime messageTime(Message m) =>
    DateTime.fromMicrosecondsSinceEpoch(m.created);
DateTime dayOf(DateTime at) => DateTime(at.year, at.month, at.day);

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "Today", "Tue 14 Dec", and the year once it is not this one.
String dayLabel(DateTime day, DateTime now) {
  if (dayOf(day) == dayOf(now)) return 'Today';
  final text =
      '${_weekdays[day.weekday - 1]} ${day.day} ${_months[day.month - 1]}';
  return day.year == now.year ? text : '$text ${day.year}';
}

/// What stands above a message: a new day, a new speaker, or nothing much.
({bool day, bool group}) breakBefore(Message? previous, Message m) {
  if (previous == null) return (day: true, group: true);
  final at = messageTime(m), before = messageTime(previous);
  final day = dayOf(at) != dayOf(before);
  return (
    day: day,
    group:
        day ||
        previous.role != m.role ||
        previous.directed != m.directed ||
        at.difference(before) >= const Duration(minutes: 5),
  );
}

/// Where the transcript rests. Its slivers meet at an anchor: everything older
/// is laid out upward from it, and the anchor with everything newer downward,
/// so a reply can grow below the reader without moving what they read.
class TranscriptController extends ScrollController {
  /// While set, layout keeps the anchor's first line in view.
  bool following = false;

  /// The message the owner went to, by date, favorite or the latest button.
  String? anchor;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TranscriptPosition(
    this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

// Scroll position belongs to the transcript interaction, not the stream.
// A growing reply can change layout extents without an explicit new message.
// Preserve the reader's chosen position when they stop following; forcing
// scroll-to-bottom on every token steals the view while inspecting older prose.
class _TranscriptPosition extends ScrollPositionWithSingleContext {
  final TranscriptController controller;

  _TranscriptPosition(
    this.controller, {
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  double get landing {
    // Stop with the opening and a little preceding context in view.
    final margin = (viewportDimension * .15).clamp(0.0, 48.0);
    return margin - viewportDimension;
  }

  // Arrow keys, Page Up and the scrollbar track move the page without a user
  // scroll. The reader has the position then too.
  @override
  void jumpTo(double value) {
    controller.following = false;
    super.jumpTo(value);
  }

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    controller.following = false;
    return super.animateTo(to, duration: duration, curve: curve);
  }

  /// Goes to the anchor's first line and stays with it until it is in view.
  void goToAnchor() {
    if (hasContentDimensions) jumpTo(minScrollExtent.clamp(landing, 0.0));
    controller.following = true;
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if (controller.following) {
      // From here the reader owns the scroll position until the next reply
      // starts or they go somewhere else.
      final cutoff = landing;
      final target = minScrollExtent.clamp(cutoff, 0.0);
      if (minScrollExtent <= cutoff) controller.following = false;
      if ((target - pixels).abs() > .01) {
        // Let the viewport redo this layout before painting it.
        correctBy(target - pixels);
        return false;
      }
    } else if (!hasContentDimensions && pixels < minScrollExtent) {
      // A room can be revisited without the live reply it last scrolled past.
      correctBy(minScrollExtent - pixels);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

typedef MessageActions = ({
  List<List<KeepMenuAction>> sections,
  List<KeepMenuAction> quick,
});

/// A message's text for the pointer to select. The selection ends with it when
/// the message leaves the page.
class _Selection extends StatefulWidget {
  const _Selection({
    required this.changed,
    required this.gone,
    required this.child,
  });
  final void Function(String? text) changed;
  final VoidCallback gone;
  final Widget child;

  @override
  State<_Selection> createState() => _SelectionState();
}

class _SelectionState extends State<_Selection> {
  @override
  void dispose() {
    widget.gone();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SelectionArea(
    // The message's own menu copies a selection. Two menus on one click
    // would cover each other.
    contextMenuBuilder: (_, _) => const SizedBox.shrink(),
    onSelectionChanged: (content) => widget.changed(content?.plainText),
    child: widget.child,
  );
}

/// Lays out only what is in view while a room opens. The cards just past the
/// edges follow in the next frame, so the frame that opens the room is short.
class _OpeningFrame extends StatefulWidget {
  const _OpeningFrame({required this.builder, super.key});
  final Widget Function(ScrollCacheExtent? cache) builder;

  @override
  State<_OpeningFrame> createState() => _OpeningFrameState();
}

class _OpeningFrameState extends State<_OpeningFrame> {
  bool opening = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => opening = false);
    });
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(opening ? const ScrollCacheExtent.pixels(0) : null);
}

class Transcript extends StatefulWidget {
  const Transcript({
    required this.figure,
    required this.messages,
    required this.controller,
    required this.favorites,
    required this.actions,
    required this.pickDay,
    required this.touch,
    this.pending,
    this.pendingId,
    this.openingId,
    super.key,
  });

  final Figure figure;

  /// The open branch, without a reply that is being replaced.
  final List<Message> messages;
  final TranscriptController controller;
  final Set<String> favorites;

  /// [selected] is the text the pointer has selected inside the message.
  final MessageActions Function(Message m, String? selected) actions;
  final void Function(DateTime day) pickDay;
  final bool touch;

  /// The reply on its way, and the message it becomes when it lands.
  final Inference? pending;
  final String? pendingId, openingId;

  @override
  State<Transcript> createState() => TranscriptState();
}

class TranscriptState extends State<Transcript> {
  final focus = FocusNode(debugLabel: 'transcript');
  final away = ValueNotifier(false);
  // Only what the pointer last selected matters to the menu it opens.
  String? selected, selectedIn, cursor;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(measure);
    focus.addListener(_focused);
  }

  void _focused() => setState(() {});

  @override
  void didUpdateWidget(Transcript oldWidget) {
    super.didUpdateWidget(oldWidget);
    final id = widget.pendingId;
    if (id != null && id != oldWidget.pendingId ||
        widget.figure.id != oldWidget.figure.id) {
      widget.controller.anchor = null;
    }
    if (widget.figure.id != oldWidget.figure.id) cursor = selected = null;
  }

  @override
  void dispose() {
    widget.controller.removeListener(measure);
    focus.dispose();
    away.dispose();
    super.dispose();
  }

  void measure() {
    if (!widget.controller.hasClients) return;
    final at = widget.controller.position;
    if (!at.hasContentDimensions) return;
    final below = at.pixels - at.minScrollExtent;
    away.value =
        below > at.viewportDimension ||
        widget.pendingId != null && !widget.controller.following && below > 48;
  }

  /// Puts [id]'s first line at the top of the view.
  void land(String id) => setState(() {
    widget.controller
      ..anchor = id
      ..following = true;
  });

  void latest() {
    final controller = widget.controller;
    if (widget.pendingId != null || widget.openingId != null) {
      // Already the anchor: go back to its opening line.
      setState(() => controller.anchor = null);
    } else {
      final last = widget.messages.lastOrNull;
      if (last == null) return;
      land(last.id);
    }
    (controller.position as _TranscriptPosition).goToAnchor();
  }

  void openMenu(Message m, Offset? at) {
    final now = DateTime.now(), time = messageTime(m);
    final header = m.created > 0
        ? '${dayLabel(time, now)}, '
              '${TimeOfDay.fromDateTime(time).format(context)}'
        : m.speaker(widget.figure);
    final text = selectedIn == m.id ? selected : null;
    final sections = widget.actions(m, text).sections;
    if (widget.touch) {
      showKeepSheet(context, header, sections);
    } else {
      menuKey.currentState?.show(at, header, sections);
    }
  }

  final menuKey = GlobalKey<KeepContextMenuState>(),
      cursorTop = GlobalKey(),
      cursorEnd = GlobalKey();

  /// How far the page fades at each end.
  double get fadeAbove => portraitHandset(context) ? 40 : 88;
  static const fadeBelow = 28.0;

  static bool _asksForMenu(KeyEvent event) =>
      const SingleActivator(
        LogicalKeyboardKey.contextMenu,
      ).accepts(event, HardwareKeyboard.instance) ||
      KeepShortcut.portraitMenu.binding.accepts(
        event,
        HardwareKeyboard.instance,
      );

  KeyEventResult onKey(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final list = widget.messages;
    if (list.isEmpty) return KeyEventResult.ignored;
    if (_asksForMenu(event)) {
      openMenu(
        list.where((m) => m.id == cursor).firstOrNull ?? list.last,
        null,
      );
      return KeyEventResult.handled;
    }
    // Shift+End extends the text selected in a message. The key passes here
    // before it reaches that shortcut, which sits above the app.
    if (event.logicalKey == KeepShortcut.latest.key &&
        !HardwareKeyboard.instance.isShiftPressed) {
      latest();
      return KeyEventResult.handled;
    }
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => -1,
      LogicalKeyboardKey.arrowDown => 1,
      _ => 0,
    };
    if (step == 0 || !focus.hasPrimaryFocus) return KeyEventResult.ignored;
    final at = list.indexWhere((m) => m.id == cursor);
    final next = (at < 0 ? list.length - 1 : at + step).clamp(
      0,
      list.length - 1,
    );
    setState(() => cursor = list[next].id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final edge = step < 0 ? cursorTop : cursorEnd;
      if (edge.currentContext case final card? when card.mounted) {
        // The marker has no height. Ask for the fade beyond it as well, or
        // the card would stop underneath it.
        card.findRenderObject()!.showOnScreen(
          rect: step < 0
              ? Rect.fromLTWH(0, -fadeAbove, 1, fadeAbove)
              : const Rect.fromLTWH(0, 0, 1, fadeBelow),
        );
      } else if (mounted) {
        // Scrolled so far away that its card is not built.
        land(list[next].id);
      }
    });
    return KeyEventResult.handled;
  }

  Widget selection(String id, Widget text) => widget.touch
      ? text
      : _Selection(
          changed: (text) {
            selected = text;
            selectedIn = id;
          },
          gone: () {
            if (selectedIn == id) selected = selectedIn = null;
          },
          child: text,
        );

  /// Clear page between the newest message and the composer.
  Widget get rest => SizedBox(height: widget.touch ? Space.xxl : Space.xl);

  Widget divider(DateTime day) => Center(
    child: TextButton(
      style: TextButton.styleFrom(
        foregroundColor: muted,
        minimumSize: Size(64, widget.touch ? 48 : 32),
        textStyle: metaText.copyWith(fontWeight: FontWeight.w500),
      ),
      onPressed: () => widget.pickDay(day),
      child: Text(dayLabel(day, DateTime.now())),
    ),
  );

  Widget card(int index) {
    final m = widget.messages[index];
    final (:day, :group) = breakBefore(
      index == 0 ? null : widget.messages[index - 1],
      m,
    );
    final user = m.role == 'user';
    final time = messageTime(m);
    final actions = widget.actions(m, null);
    final onBubble = Theme.of(context).colorScheme.onPrimaryContainer;
    final current = focus.hasPrimaryFocus && cursor == m.id;
    final body = MessageCard(
      user: user,
      touch: widget.touch,
      speaker: m.speaker(widget.figure),
      time: group && m.created > 0
          ? '${m.directed ? 'Director · ' : ''}'
                '${TimeOfDay.fromDateTime(time).format(context)}'
          : null,
      // The day above already opened the space.
      gap: !group
          ? Space.s
          : day
          ? Space.m
          : Space.xl,
      favorite: widget.favorites.contains(m.id),
      current: current,
      latest: index == widget.messages.length - 1 && widget.pendingId == null,
      quick: actions.quick,
      actions: [for (final section in actions.sections) ...section],
      openMenu: (at) => openMenu(m, at),
      child: !user
          ? FigureReply(
              saved: m.body,
              selection: (text) => selection(m.id, text),
            )
          : selection(
              m.id,
              formSection([
                if (m.files.isNotEmpty)
                  Text(
                    m.files.join(' · '),
                    style: technical.copyWith(color: onBubble),
                  ),
                if (m.publicText case final text when text.isNotEmpty)
                  Text(
                    text,
                    style: userWriting.copyWith(color: onBubble),
                    textWidthBasis: TextWidthBasis.longestLine,
                  ),
                if (!m.directed)
                  for (final cue in narratorAsides(
                    m.body,
                  ).where((cue) => cue.isNotEmpty))
                    Text(
                      'Reply direction · $cue',
                      style: technical.copyWith(color: onBubble),
                    ),
              ]),
            ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (day && m.created > 0)
          Padding(
            padding: EdgeInsets.only(top: widget.touch ? Space.l : 0),
            child: divider(time),
          ),
        if (current) SizedBox(key: cursorTop),
        // The focus is in this message: on its text or one of its buttons.
        Focus(
          key: ValueKey(m.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) {
            if (!_asksForMenu(event)) return KeyEventResult.ignored;
            openMenu(m, null);
            return KeyEventResult.handled;
          },
          child: body,
        ),
        if (current) SizedBox(key: cursorEnd),
        if (index == widget.messages.length - 1 && widget.pendingId == null)
          rest,
      ],
    );
  }

  Widget lane(Widget child) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: Space.l),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: transcriptWidth),
        child: child,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final messages = widget.messages, controller = widget.controller;
    final pendingId = widget.pendingId;
    // Everything from here on is laid out below the anchor.
    final anchored = controller.anchor == null
        ? -1
        : messages.indexWhere((m) => m.id == controller.anchor);
    final start = anchored >= 0
        ? anchored
        : pendingId == null &&
              widget.openingId != null &&
              messages.lastOrNull?.id == widget.openingId
        ? messages.length - 1
        : messages.length;
    final arriving = pendingId != null
        ? lane(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Focus(
                  // The same wrapper and key as in card(), so the reveal stays
                  // mounted when its message is saved.
                  key: ValueKey(pendingId),
                  canRequestFocus: false,
                  skipTraversal: true,
                  child: MessageCard(
                    user: false,
                    touch: widget.touch,
                    speaker: widget.figure.name,
                    gap: Space.xl,
                    child: FigureReply(
                      stream: widget.pending,
                      selection: (text) => selection(pendingId, text),
                    ),
                  ),
                ),
                rest,
              ],
            ),
          )
        : null;
    final opening = anchored >= 0
        ? null
        : arriving ?? (start == messages.length - 1 ? lane(card(start)) : null);
    final slivers = [
      // Slivers before the centre are laid out away from it: the first item
      // is the anchor, and later ones follow below.
      if (opening != null)
        SliverToBoxAdapter(child: opening)
      else
        SliverList.builder(
          itemCount: messages.length - start + (arriving == null ? 0 : 1),
          itemBuilder: (_, i) => start + i == messages.length
              ? KeyedSubtree(key: ValueKey(pendingId), child: arriving!)
              : KeyedSubtree(
                  key: ValueKey(messages[start + i].id),
                  child: lane(card(start + i)),
                ),
        ),
      SliverPadding(
        key: const ValueKey('conversation history'),
        padding: const EdgeInsets.only(top: Space.s),
        sliver: SliverList.builder(
          itemCount: start,
          itemBuilder: (_, i) => KeyedSubtree(
            key: ValueKey(messages[start - 1 - i].id),
            child: lane(card(start - 1 - i)),
          ),
        ),
      ),
    ];
    final scroll = _OpeningFrame(
      key: ValueKey(widget.figure.id),
      builder: (cache) => CustomScrollView(
        key: PageStorageKey(widget.figure.id),
        controller: controller,
        reverse: true,
        center: const ValueKey('conversation history'),
        scrollCacheExtent: cache,
        slivers: slivers,
      ),
    );
    return KeepContextMenu(
      key: menuKey,
      child: Focus(
        focusNode: focus,
        onKeyEvent: onKey,
        child: Stack(
          children: [
            Positioned.fill(
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (_) {
                  measure();
                  return false;
                },
                child: NotificationListener<UserScrollNotification>(
                  onNotification: (event) {
                    if (event.depth == 0 &&
                        event.direction != ScrollDirection.idle) {
                      controller.following = false;
                    }
                    return false;
                  },
                  child: FadingEdges(
                    top: fadeAbove,
                    bottom: fadeBelow,
                    child: scroll,
                  ),
                ),
              ),
            ),
            Positioned(
              right: Space.l,
              bottom: Space.m,
              child: ValueListenableBuilder(
                valueListenable: away,
                builder: (context, show, _) => AnimatedSwitcher(
                  duration: Motion.of(context, Motion.enter),
                  reverseDuration: Motion.of(context, Motion.exit),
                  child: show
                      ? DecoratedBox(
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            boxShadow: Depth.raised,
                          ),
                          child: identifiedControl(
                            'keep.room.latest',
                            roundButton(
                              'Go to the newest message',
                              const Icon(Icons.arrow_downward),
                              latest,
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
