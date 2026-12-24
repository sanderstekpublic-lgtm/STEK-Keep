import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';

typedef KeepMenuSections = List<List<KeepMenuEntry>>;

sealed class KeepMenuEntry {
  const KeepMenuEntry(this.label, this.icon, {this.id, this.tint});
  final String label;
  final IconData icon;
  final String? id;
  final Color? tint;
}

class KeepMenuAction extends KeepMenuEntry {
  const KeepMenuAction(
    super.label,
    super.icon,
    this.run, {
    super.id,
    super.tint,
    this.shortcut,
    this.toggled,
    this.current = false,
    this.detail,
  });
  final VoidCallback? run;
  final String? shortcut;
  final bool? toggled;
  // The open one in a list of alternatives, such as a Figure's rooms.
  final bool current;
  final String? detail;
}

class KeepSubmenu extends KeepMenuEntry {
  const KeepSubmenu(
    super.label,
    super.icon,
    this.sections, {
    super.id,
    super.tint,
  });
  final List<List<KeepMenuAction>> sections;
}

/// Each section is a group of adjacent rows. A submenu flies out beside its
/// row when there is room. On a phone or at large text it takes over the
/// same panel under a Back row.
class KeepMenu extends StatefulWidget {
  const KeepMenu({
    required this.tooltip,
    required this.icon,
    required this.sections,
    this.id,
    this.enabled = true,
    this.round = false,
    this.anchor,
    this.region,
    this.header,
    super.key,
  });

  /// What the menu belongs to, above its rows.
  final String? header;
  final bool round;

  /// Replaces the icon button.
  final Widget Function(VoidCallback toggle, FocusNode focus)? anchor;

  /// What a context menu acts on. [KeepMenuState.openAt] opens it at the
  /// pointer, and a click anywhere outside the menu, here too, closes it.
  final Widget? region;
  final String tooltip;
  final Widget icon;
  final List<List<KeepMenuEntry>> sections;
  final String? id;
  final bool enabled;

  /// Whether a menu is open on the route [context] belongs to. Back then
  /// closes the menu and nothing else.
  static bool openOn(BuildContext context) {
    final menu = KeepMenuState._opened;
    return menu != null &&
        ModalRoute.of(menu.context) == ModalRoute.of(context);
  }

  @override
  State<KeepMenu> createState() => KeepMenuState();
}

class KeepMenuState extends State<KeepMenu> {
  static KeepMenuState? _opened;
  final menu = MenuController();
  final anchorFocus = FocusNode();
  final branchFocus = FocusNode();
  String? submenu;
  bool open = false;

  bool keyed = false;

  /// The button had the focus before it opened the menu, so a key opened it.
  bool entered = false;

  // Taking focus on a touch opening can close a wide flyout as the user
  // taps it.
  bool get keyboard =>
      keyed ||
      anchorFocus.hasPrimaryFocus &&
          FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  /// Opens at a point on the screen, or under the anchor's middle for a
  /// keyboard, which then also moves the focus to the first row.
  void openAt(Offset? global) {
    final box = context.findRenderObject()! as RenderBox;
    keyed = global == null;
    menu.open(
      position: global == null
          ? box.size.center(Offset.zero)
          : box.globalToLocal(global),
    );
  }

  void back() {
    if (submenu == null) {
      menu.close();
    } else {
      setState(() => submenu = null);
    }
  }

  // A menu a pointer opened has no focus, so its own Escape never hears the
  // key and the room would take it as Stop.
  KeyEventResult escape(KeyEvent event) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        focused != null && MenuController.maybeOf(focused)?.isOpen == true) {
      return KeyEventResult.ignored;
    }
    back();
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(escape);
    if (_opened == this) _opened = null;
    anchorFocus.dispose();
    branchFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final region = widget.region;
    if (region == null) return menuAnchor(context);
    // The anchor counts as inside its menu, so it lies over the region
    // without taking part in hit tests.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        region,
        Positioned.fill(child: IgnorePointer(child: menuAnchor(context))),
      ],
    );
  }

  Widget menuAnchor(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final compact =
        MediaQuery.sizeOf(context).width < 600 || scaler.scale(16) > 22;
    final panel = MenuStyle(
      backgroundColor: WidgetStatePropertyAll(colors.surfaceContainerHigh),
      shadowColor: const WidgetStatePropertyAll(Color(0x66000000)),
      elevation: const WidgetStatePropertyAll(Depth.elevation),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
      minimumSize: const WidgetStatePropertyAll(Size(232, 0)),
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: Corners.card),
      ),
    );
    // A pointer row is as tight as the text allows. A finger needs 48.
    final row = ButtonStyle(
      visualDensity: VisualDensity.standard,
      minimumSize: WidgetStatePropertyAll(Size(0, compact ? 48 : 36)),
      shape: const WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: Corners.small),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10),
      ),
      // A pointer moves the focus from row to row, and the tone shows it.
      side: const WidgetStatePropertyAll(BorderSide.none),
    );
    final separator = Divider(
      height: 11,
      indent: 10,
      endIndent: 10,
      thickness: 1 / MediaQuery.devicePixelRatioOf(context),
      color: const Color(0x12ffffff),
    );
    // A room name can run to 64 characters. The panel stays a menu. It grows
    // with the size of the labels: Android 14 enlarges a number like 250 less
    // than it enlarges small text.
    final widest = BoxConstraints(maxWidth: 250 * scaler.scale(14) / 14);
    Widget label(String text) => ConstrainedBox(
      constraints: widest,
      child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    final sections = widget.sections.where((entries) => entries.isNotEmpty);
    final entries = sections.expand((entries) => entries);
    // Start a keyboard opening on the first available action, or on the first
    // branch when no action is available.
    final first = entries
        .whereType<KeepMenuAction>()
        .where((item) => item.run != null)
        .firstOrNull;
    final firstBranch = entries.whereType<KeepSubmenu>().firstOrNull;
    Widget action(KeepMenuAction item) {
      final button = MenuItemButton(
        autofocus: keyboard && item == first,
        style: row,
        leadingIcon: item.toggled == true
            ? Icon(Icons.check_rounded, size: 18, color: colors.primary)
            : Icon(item.icon, size: 18, color: item.tint),
        trailingIcon: item.current
            ? Padding(
                padding: const EdgeInsetsDirectional.only(start: 14),
                child: Icon(
                  Icons.check_rounded,
                  size: 18,
                  color: item.tint ?? colors.primary,
                ),
              )
            : compact || item.shortcut == null
            ? null
            : Padding(
                padding: const EdgeInsetsDirectional.only(start: 18),
                child: Text(
                  item.shortcut!,
                  style: TextStyle(
                    fontSize: 13,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
        onPressed: item.run,
        child: item.detail == null
            ? label(item.label)
            : Padding(
                padding: const EdgeInsets.symmetric(vertical: Space.s),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    label(item.label),
                    ConstrainedBox(
                      constraints: widest,
                      child: Text(
                        item.detail!,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: muted),
                      ),
                    ),
                  ],
                ),
              ),
      );
      return identifiedControl(
        item.id,
        item.toggled != null
            ? Semantics(toggled: item.toggled, child: button)
            : item.current
            ? Semantics(selected: true, child: button)
            : button,
      );
    }

    List<Widget> rows(List<List<KeepMenuAction>> sections) => [
      for (final (i, entries)
          in sections.where((entries) => entries.isNotEmpty).indexed) ...[
        if (i != 0) separator,
        ...entries.map(action),
      ],
    ];

    Widget branch(KeepSubmenu group) {
      final icon = Icon(group.icon, size: 18, color: group.tint);
      final chevron = Icon(
        Icons.chevron_right_rounded,
        size: 18,
        color: colors.onSurfaceVariant,
      );
      if (compact) {
        // Move the same focused button between its original position and
        // the Back row so keyboard navigation survives both transitions.
        final inside = submenu == group.label;
        return KeyedSubtree(
          key: ValueKey(group.label),
          child: identifiedControl(
            inside && group.id != null ? '${group.id}.back' : group.id,
            MenuItemButton(
              autofocus: keyboard && first == null && group == firstBranch,
              style: row,
              leadingIcon: inside
                  ? const Icon(Icons.arrow_back, size: 18)
                  : icon,
              trailingIcon: inside ? null : chevron,
              semanticsLabel: inside
                  ? 'Back to ${widget.tooltip.toLowerCase()}'
                  : null,
              closeOnActivate: false,
              onPressed: inside
                  ? back
                  : () => setState(() => submenu = group.label),
              child: label(group.label),
            ),
          ),
        );
      }
      return identifiedControl(
        group.id,
        SubmenuButton(
          focusNode: group == firstBranch ? branchFocus : null,
          style: row,
          menuStyle: panel,
          alignmentOffset: const Offset(10, 0),
          clipBehavior: Clip.antiAlias,
          submenuIcon: WidgetStatePropertyAll(chevron),
          leadingIcon: icon,
          menuChildren: rows(group.sections),
          child: label(group.label),
        ),
      );
    }

    final current = compact && submenu != null
        ? entries
              .whereType<KeepSubmenu>()
              .where((entry) => entry.label == submenu)
              .firstOrNull
        : null;
    return PopScope(
      canPop: !open,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && open) back();
      },
      child: MenuAnchor(
        controller: menu,
        childFocusNode: anchorFocus,
        alignmentOffset: const Offset(0, 7),
        style: panel,
        clipBehavior: Clip.antiAlias,
        consumeOutsideTap: true,
        onOpen: () {
          FocusManager.instance.addEarlyKeyEventHandler(escape);
          _opened = this;
          // A SubmenuButton cannot ask for the focus itself.
          if (!compact && first == null && firstBranch != null && keyboard) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && open) branchFocus.requestFocus();
            });
          }
          setState(() => open = true);
        },
        onClose: () {
          FocusManager.instance.removeEarlyKeyEventHandler(escape);
          if (_opened == this) _opened = null;
          setState(() {
            open = false;
            keyed = false;
            submenu = null;
          });
          // Opening a menu gives its button the focus. After a click that
          // would leave the button lit until something else is chosen. The
          // menu's own nodes are gone after this frame, and a chosen action
          // runs later in the same callbacks.
          if (!entered) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !open) {
                anchorFocus.unfocus(
                  disposition: UnfocusDisposition.previouslyFocusedChild,
                );
              }
            });
          }
        },
        menuChildren: [
          if (widget.header case final header?)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
              child: Text(
                header,
                style: const TextStyle(fontSize: 12, color: muted),
              ),
            ),
          if (current != null) ...[
            branch(current),
            separator,
            ...rows(current.sections),
          ] else
            for (final (i, entries) in sections.indexed) ...[
              if (i != 0) separator,
              for (final entry in entries)
                switch (entry) {
                  KeepMenuAction() => action(entry),
                  KeepSubmenu() => branch(entry),
                },
            ],
        ],
        builder: (context, controller, _) {
          if (widget.region != null) return const SizedBox.expand();
          final VoidCallback? toggle = !widget.enabled
              ? null
              : controller.isOpen
              ? controller.close
              : () {
                  entered = anchorFocus.hasPrimaryFocus;
                  controller.open();
                };
          return widget.anchor?.call(toggle ?? () {}, anchorFocus) ??
              identifiedControl(
                widget.id,
                widget.round
                    ? roundButton(
                        widget.tooltip,
                        widget.icon,
                        toggle,
                        focusNode: anchorFocus,
                      )
                    : IconButton(
                        focusNode: anchorFocus,
                        tooltip: widget.tooltip,
                        icon: widget.icon,
                        onPressed: toggle,
                      ),
              );
        },
      ),
    );
  }
}

/// One menu for a whole region: whatever is asked for opens at the pointer.
/// A list of a thousand messages then needs one menu, not a thousand.
class KeepContextMenu extends StatefulWidget {
  final Widget child;
  const KeepContextMenu({required this.child, super.key});

  static KeepContextMenuState of(BuildContext context) =>
      context.findAncestorStateOfType<KeepContextMenuState>()!;

  @override
  State<KeepContextMenu> createState() => KeepContextMenuState();
}

class KeepContextMenuState extends State<KeepContextMenu> {
  final menu = GlobalKey<KeepMenuState>();
  String? header;
  KeepMenuSections sections = const [];

  void show(Offset? at, String? header, KeepMenuSections sections) {
    setState(() {
      this.header = header;
      this.sections = sections;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) menu.currentState?.openAt(at);
    });
  }

  @override
  Widget build(BuildContext context) => KeepMenu(
    key: menu,
    tooltip: 'Actions',
    icon: const SizedBox.shrink(),
    header: header,
    sections: sections,
    region: widget.child,
  );
}

/// The same rows for a finger: a sheet from the bottom edge.
Future<void> showKeepSheet(
  BuildContext context,
  String? header,
  List<List<KeepMenuAction>> sections,
) async {
  final run = await showModalBottomSheet<VoidCallback>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    sheetAnimationStyle: AnimationStyle(
      duration: Motion.of(context, Motion.enter),
      reverseDuration: Motion.of(context, Motion.exit),
    ),
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(Space.s),
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                header,
                style: const TextStyle(fontSize: 12, color: muted),
              ),
            ),
          for (final (i, entries)
              in sections.where((entries) => entries.isNotEmpty).indexed) ...[
            if (i != 0) const Divider(height: 17, indent: 16, endIndent: 16),
            for (final item in entries)
              identifiedControl(
                item.id,
                ListTile(
                  enabled: item.run != null,
                  leading: Icon(item.icon, size: 22),
                  title: Text(item.label),
                  onTap: () => Navigator.pop(context, item.run),
                ),
              ),
          ],
        ],
      ),
    ),
  );
  run?.call();
}
