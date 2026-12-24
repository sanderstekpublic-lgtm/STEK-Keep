import 'dart:math' as math;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'keep_menu.dart';
import 'keyboard_shortcuts.dart' show KeepShortcut;
import 'media.dart' show VaultPhotos;
import 'vault.dart';
import 'what_if.dart' show whatIfAccent;

class FigureFace extends StatelessWidget {
  final Vault vault;
  final Figure figure;
  final double size;
  const FigureFace(this.vault, this.figure, {this.size = 34, super.key});

  @override
  Widget build(BuildContext context) {
    final id = figure.portrait;
    final initial = Center(
      child: ExcludeSemantics(
        child: Text(
          figure.name.characters.firstOrNull ?? '·',
          style: heading.copyWith(
            fontSize: size * .5,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
      ),
    );
    return SizedBox.square(
      dimension: size,
      child: ClipOval(
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          child: id == null
              ? initial
              : Image(
                  key: ValueKey(id),
                  image: VaultPhotos.of(vault).face(id),
                  fit: BoxFit.cover,
                  alignment: portraitAlignment,
                  filterQuality: FilterQuality.medium,
                  excludeFromSemantics: true,
                  frameBuilder: (_, child, frame, _) =>
                      frame == null ? initial : child,
                  errorBuilder: (_, _, _) => initial,
                ),
        ),
      ),
    );
  }
}

String sinceConversation(DateTime? at, DateTime now) {
  if (at == null) return 'No conversation yet';
  final gap = now.difference(at);
  String count(int n, String unit) => '$n $unit${n == 1 ? '' : 's'} ago';
  return 'Last conversation ${switch (gap) {
    _ when gap.inMinutes < 1 => 'just now',
    _ when gap.inHours < 1 => count(gap.inMinutes, 'minute'),
    _ when gap.inDays < 1 => count(gap.inHours, 'hour'),
    _ when gap.inDays < 30 => count(gap.inDays, 'day'),
    _ when gap.inDays < 365 => count(gap.inDays ~/ 30, 'month'),
    _ => count(gap.inDays ~/ 365, 'year'),
  }}';
}

// Where a Figure's portrait returns you: the room this device visited last.
String? roomLine(RoomGroup group) {
  final room = group.resume;
  final title = room.roomLabel;
  if (title == null) return group.rooms.length > 1 ? 'Main' : null;
  return title.toLowerCase().startsWith('what if') ? title : '$title · What If';
}

/// The Figures on the rail. Pinned ones keep the order the owner gave them.
/// The rest follow by name. Opening a room never moves a portrait.
class FigureRail extends StatelessWidget {
  final Widget Function(Figure figure, double size) face;
  final List<RoomGroup> groups;
  final List<String> pins;
  final String? current;
  final bool expanded, scrolls;
  final ValueChanged<RoomGroup> onOpen;
  final ValueChanged<List<String>> onPins;
  const FigureRail({
    required this.face,
    required this.groups,
    required this.pins,
    required this.current,
    required this.expanded,
    required this.onOpen,
    required this.onPins,
    this.scrolls = true,
    super.key,
  });

  static List<RoomGroup> ordered(List<RoomGroup> groups, List<String> pins) {
    final byId = {for (final group in groups) group.root.id: group};
    return [
      for (final id in pins) ?byId[id],
      for (final group in groups)
        if (!pins.contains(group.root.id)) group,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final live = [
      for (final id in pins)
        if (groups.any((group) => group.root.id == id)) id,
    ];
    final list = ordered(groups, live);
    void move(String id, int to) => onPins(
      [...live]
        ..remove(id)
        ..insert(to, id),
    );
    final touch = switch (Theme.of(context).platform) {
      TargetPlatform.android || TargetPlatform.iOS => true,
      _ => false,
    };
    Widget item(BuildContext context, int index) {
      final group = list[index];
      final id = group.root.id;
      final place = live.indexOf(id);
      final chip = _FigureChip(
        key: ValueKey(id),
        face: face,
        group: group,
        active: group.rooms.any((room) => room.id == current),
        scenario: group.rooms.any(
          (room) => room.id == current && room.roomLabel != null,
        ),
        expanded: expanded,
        pinned: place >= 0,
        onOpen: () => onOpen(group),
        actions: {
          if (place < 0)
            'Pin': () => onPins([...live, id])
          else ...{
            if (place > 0) 'Move up': () => move(id, place - 1),
            if (place < live.length - 1) 'Move down': () => move(id, place + 1),
            'Unpin': () => onPins([...live]..remove(id)),
          },
        },
      );
      // A pointer drags a pinned portrait to a new place. A finger keeps the
      // long press for the menu, which moves it one step at a time.
      return place >= 0 && !touch
          ? ReorderableDragStartListener(
              key: ValueKey(id),
              index: index,
              child: chip,
            )
          : chip;
    }

    // A scrollbar would cover a third of a collapsed portrait.
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: expanded),
      child: CustomScrollView(
        primary: false,
        shrinkWrap: !scrolls,
        physics: scrolls ? null : const NeverScrollableScrollPhysics(),
        slivers: [
          SliverReorderableList(
            itemCount: live.length,
            itemBuilder: item,
            onReorderItem: (from, to) => move(live[from], to),
            proxyDecorator: (child, _, _) =>
                Material(type: MaterialType.transparency, child: child),
          ),
          if (live.isNotEmpty && live.length < list.length)
            SliverToBoxAdapter(
              child: Divider(
                height: 9,
                indent: expanded ? 12 : 14,
                endIndent: expanded ? 12 : 14,
                color: edge,
              ),
            ),
          SliverList.builder(
            itemCount: list.length - live.length,
            itemBuilder: (context, index) => item(context, live.length + index),
          ),
        ],
      ),
    );
  }
}

class _FigureChip extends StatefulWidget {
  final Widget Function(Figure figure, double size) face;
  final RoomGroup group;
  final bool active, scenario, expanded, pinned;
  final VoidCallback onOpen;
  final Map<String, VoidCallback> actions;
  const _FigureChip({
    required this.face,
    required this.group,
    required this.active,
    required this.scenario,
    required this.expanded,
    required this.pinned,
    required this.onOpen,
    required this.actions,
    super.key,
  });
  @override
  State<_FigureChip> createState() => _FigureChipState();
}

class _FigureChipState extends State<_FigureChip> {
  final menuKey = GlobalKey<KeepMenuState>();
  Offset? pressed;

  void menu() => menuKey.currentState?.openAt(pressed);

  @override
  Widget build(BuildContext context) {
    final group = widget.group;
    final name = group.root.name;
    final room = roomLine(group);
    final since = sinceConversation(group.resume.spoke, DateTime.now());
    final returnsToScenario = group.resume.roomLabel != null;
    // Opening a room rebuilds the rail, and all but two portraits stay.
    return Kept(
      shows: (
        group.root.id,
        group.root.portrait,
        name,
        room,
        since,
        returnsToScenario,
        widget.active,
        widget.scenario,
        widget.expanded,
        widget.pinned,
        widget.actions.keys.join('\n'),
      ),
      calls: null,
      builder: (context, _) =>
          chip(context, name, room, since, returnsToScenario),
    );
  }

  // Its callbacks read [widget] when they run, not when they are built.
  Widget chip(
    BuildContext context,
    String name,
    String? room,
    String since,
    bool returnsToScenario,
  ) {
    final group = widget.group;
    final colors = Theme.of(context).colorScheme;
    final ring = widget.scenario ? whatIfAccent : colors.primary;
    final face = DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: widget.active ? ring : Colors.transparent,
          width: 2,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: widget.face(group.root, widget.expanded ? 26 : 32),
      ),
    );
    return identifiedControl(
      'keep.rail.figure.${group.root.id}',
      Semantics(
        label: [name, ?room, since, if (widget.pinned) 'Pinned'].join(', '),
        selected: widget.active,
        button: true,
        excludeSemantics: true,
        onTap: () => widget.onOpen(),
        onLongPress: menuAtCentre,
        // The open menu's rows hang from the menu's place in this tree, which
        // is excluded here, so a screen reader cannot reach them.
        customSemanticsActions: {
          for (final label in widget.actions.keys)
            CustomSemanticsAction(label: label): () =>
                widget.actions[label]?.call(),
        },
        // The keyboard reaches the same menu with the menu key or
        // Shift+F10.
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.contextMenu): menuAtCentre,
            KeepShortcut.portraitMenu.binding: menuAtCentre,
          },
          child: KeepMenu(
            key: menuKey,
            tooltip: name,
            icon: const SizedBox.shrink(),
            sections: [
              [
                for (final label in widget.actions.keys)
                  KeepMenuAction(label, switch (label) {
                    'Move up' => Icons.arrow_upward,
                    'Move down' => Icons.arrow_downward,
                    _ => Icons.push_pin_outlined,
                  }, () => widget.actions[label]?.call()),
              ],
            ],
            region: card(name, room, since, ring, face, returnsToScenario),
          ),
        ),
      ),
    );
  }

  // The place of the last right click is not this opening's.
  void menuAtCentre() {
    pressed = null;
    menu();
  }

  Widget card(
    String name,
    String? room,
    String since,
    Color ring,
    Widget face,
    bool returnsToScenario,
  ) =>
      // Just enough to know where the portrait returns you. The pointer
      // arriving rebuilds the chip, so the elapsed time is read then.
      MouseRegion(
        onEnter: (_) => setState(() {}),
        child: Tooltip(
          richMessage: TextSpan(
            children: [
              TextSpan(
                text: name,
                style: heading.copyWith(fontSize: 14.5, color: paper),
              ),
              if (room != null)
                TextSpan(
                  text: '\n$room',
                  style: TextStyle(
                    color: returnsToScenario ? whatIfAccent : paper,
                  ),
                ),
              TextSpan(
                text: '\n$since',
                style: const TextStyle(color: muted),
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(14, 10, 16, 11),
          // Beside the rail, level with the portrait, never over its
          // neighbours. In the drawer of a narrow window there is no room
          // beside it, so the card moves back over the row and lets clicks
          // through.
          ignorePointer: true,
          positionDelegate: (place) => Offset(
            math.min(
              place.target.dx + place.targetSize.width / 2 + 10,
              math.max(
                0,
                place.overlaySize.width - place.tooltipSize.width - 8,
              ),
            ),
            (place.target.dy - place.tooltipSize.height / 2).clamp(
              8.0,
              place.overlaySize.height - place.tooltipSize.height - 8,
            ),
          ),
          child: GestureDetector(
            onSecondaryTapDown: (details) => pressed = details.globalPosition,
            onSecondaryTap: menu,
            child: Material(
              color: widget.active && widget.expanded
                  ? Theme.of(context).colorScheme.surfaceContainerHighest
                  : Colors.transparent,
              borderRadius: Corners.small,
              child: InkWell(
                customBorder: widget.expanded
                    ? const RoundedRectangleBorder(borderRadius: curve)
                    : const CircleBorder(),
                onTap: () => widget.onOpen(),
                onLongPress: menuAtCentre,
                child: widget.expanded
                    ? Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            face,
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w500,
                                  color: widget.active
                                      ? Theme.of(
                                          context,
                                        ).colorScheme.onPrimaryContainer
                                      : null,
                                ),
                              ),
                            ),
                            if (returnsToScenario)
                              const Icon(
                                Icons.call_split,
                                size: 16,
                                color: whatIfAccent,
                              ),
                            if (widget.pinned)
                              const Padding(
                                padding: EdgeInsets.only(left: 6),
                                child: Icon(
                                  Icons.push_pin_outlined,
                                  size: 14,
                                  color: muted,
                                ),
                              ),
                          ],
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Center(child: face),
                      ),
              ),
            ),
          ),
        ),
      );
}
