import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'keep_menu.dart';

/// About 67 characters of a reply. A line past 75 loses the reader on the way
/// back; one under 60 breaks too often. It grows with the text.
double proseWidth(TextScaler scaler) =>
    500 * scaler.scale(reading.fontSize!) / reading.fontSize!;

/// The column messages are laid out in. A reply starts at its left edge and a
/// message ends at its right.
const transcriptWidth = 680.0;

/// The row under a message for its actions. A pointer always leaves room for
/// it, so nothing moves when it appears.
const _actionRow = 36.0;

const metaText = TextStyle(
  fontFamily: 'Geist',
  fontSize: 12,
  height: 1.35,
  letterSpacing: .2,
  color: muted,
);

/// One message or reply, with every way to act on it: a pointer gets a small
/// toolbar and a context menu, a finger a long press, a keyboard and a screen
/// reader the same list.
class MessageCard extends StatefulWidget {
  const MessageCard({
    required this.user,
    required this.touch,
    required this.speaker,
    required this.child,
    this.time,
    this.gap = 0,
    this.favorite = false,
    this.current = false,
    this.latest = false,
    this.quick = const [],
    this.actions = const [],
    this.openMenu,
    super.key,
  });

  final bool user, touch, favorite;
  final String speaker;

  /// Set on the first message of a group, and shown in the gap above it.
  final String? time;
  final double gap;

  /// The keyboard's place in the transcript.
  final bool current;

  /// The newest message keeps its actions in sight.
  final bool latest;

  /// What a pointer reaches without the menu. The first one is the favorite,
  /// which stays in sight while it is set.
  final List<KeepMenuAction> quick;
  final List<KeepMenuAction> actions;

  /// Null while a reply is still arriving.
  final void Function(Offset? at)? openMenu;
  final Widget child;

  @override
  State<MessageCard> createState() => _MessageCardState();
}

class _MessageCardState extends State<MessageCard> {
  bool hovered = false;
  Offset? pressed;

  void hover(bool value) {
    if (hovered != value) setState(() => hovered = value);
  }

  Widget act(
    String label,
    IconData icon,
    VoidCallback? run, [
    Color color = muted,
  ]) => IconButton(
    tooltip: label,
    style: IconButton.styleFrom(
      minimumSize: const Size.square(_actionRow),
      fixedSize: const Size.square(_actionRow),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: const RoundedRectangleBorder(borderRadius: Corners.small),
    ),
    icon: Icon(icon, size: 20, color: color),
    onPressed: run,
  );

  @override
  Widget build(BuildContext context) {
    final widget = this.widget;
    final colors = Theme.of(context).colorScheme;
    final user = widget.user, touch = widget.touch;
    final openMenu = widget.openMenu;
    final tools =
        openMenu != null && (hovered || widget.current || widget.latest);
    final quick = widget.quick;
    Widget? row() {
      if (touch) {
        return widget.favorite
            ? Padding(
                padding: const EdgeInsets.only(top: Space.xs),
                child: Icon(
                  Icons.star_rounded,
                  size: 18,
                  color: colors.primary,
                  semanticLabel: 'Favorite',
                ),
              )
            : null;
      }
      final buttons = [
        if (quick.isNotEmpty && (tools || widget.favorite))
          act(
            quick.first.label,
            quick.first.icon,
            quick.first.run,
            widget.favorite ? colors.primary : muted,
          ),
        if (tools) ...[
          for (final action in quick.skip(1))
            act(action.label, action.icon, action.run),
          Builder(
            builder: (context) => act('More', Icons.more_horiz, () {
              final box = context.findRenderObject()! as RenderBox;
              openMenu(box.localToGlobal(box.size.bottomLeft(Offset.zero)));
            }),
          ),
        ],
      ];
      return SizedBox(
        height: _actionRow,
        // The icons, not their hover shapes, line up with the text.
        child: Transform.translate(
          offset: Offset(user ? 8 : -8, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: user ? buttons.reversed.toList() : buttons,
          ),
        ),
      );
    }

    final Widget body = user
        ? DecoratedBox(
            decoration: BoxDecoration(
              color: colors.primaryContainer,
              borderRadius: Corners.card,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: Space.l,
                vertical: Space.m,
              ),
              child: widget.child,
            ),
          )
        : widget.child;
    final time = widget.time;
    // With a pointer the row above has already opened most of the space.
    final gap = touch ? widget.gap : math.max(0.0, widget.gap - Space.l);
    final card = LayoutBuilder(
      builder: (context, box) {
        final width = user
            ? box.maxWidth * .8
            : math.min(
                box.maxWidth,
                proseWidth(MediaQuery.textScalerOf(context)),
              );
        final content = ConstrainedBox(
          constraints: BoxConstraints(maxWidth: width),
          child: body,
        );
        return Column(
          crossAxisAlignment: user
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          children: [
            // The time sits in the space a new speaker needs anyway.
            ConstrainedBox(
              constraints: BoxConstraints(minHeight: gap),
              child: time == null
                  ? null
                  : Padding(
                      padding: EdgeInsets.only(
                        top: math.max(0, gap - Space.s),
                        bottom: Space.xs,
                      ),
                      child: ExcludeSemantics(
                        child: Text(time, style: metaText),
                      ),
                    ),
            ),
            content,
            ?row(),
          ],
        );
      },
    );
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: [widget.speaker, ?time].join(', '),
      onLongPress: openMenu == null ? null : () => openMenu(null),
      customSemanticsActions: openMenu == null
          ? null
          : {
              for (final action in widget.actions)
                CustomSemanticsAction(label: action.label): ?action.run,
            },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: Corners.card,
          border: widget.current
              ? Border.all(color: colors.primary, width: 2)
              : null,
        ),
        // The same widgets surround a reply before and after it lands, so
        // its text keeps typing instead of starting over.
        child: touch
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onLongPress: openMenu == null ? null : () => openMenu(null),
                child: card,
              )
            : MouseRegion(
                onEnter: (_) => hover(true),
                onExit: (_) => hover(false),
                // The text under the pointer owns the click for its own
                // selection, so the button is read here, not in the arena.
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) =>
                      pressed = event.buttons == kSecondaryMouseButton
                      ? event.position
                      : null,
                  onPointerUp: (event) {
                    final from = pressed;
                    pressed = null;
                    if (from != null && (event.position - from).distance < 8) {
                      openMenu?.call(event.position);
                    }
                  },
                  child: card,
                ),
              ),
      ),
    );
  }
}
