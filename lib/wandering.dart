import 'dart:async';
import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'conversation.dart';
import 'vault.dart';

class WanderingBubble extends StatefulWidget {
  final Conversation session;
  final Figure figure;
  final Message last;
  final int quietStart, quietEnd;
  const WanderingBubble(
    this.session,
    this.figure,
    this.last,
    this.quietStart,
    this.quietEnd, {
    super.key,
  });

  @override
  State<WanderingBubble> createState() => _WanderingBubbleState();
}

class _WanderingBubbleState extends State<WanderingBubble>
    with WidgetsBindingObserver {
  late final state = widget.session.vault.db.watch(
    Conversation.wanderingState,
    parameters: [widget.last.id],
  );
  final menu = MenuController();
  Timer? timer;
  int attempted = 0;
  Map<String, int> get _failed => widget.session.failedThoughts;
  bool currentRoute = false;
  DateTime get turn => DateTime.fromMicrosecondsSinceEpoch(widget.last.created);
  static const hours = [1, 3, 6, 10, 15, 21];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  bool quiet(DateTime at) =>
      widget.quietStart != widget.quietEnd &&
      inQuietHours(at, widget.quietStart, widget.quietEnd);

  int due(DateTime now) {
    if (quiet(now) || now.difference(turn).inHours >= 24) return 0;
    for (final hour in hours.reversed) {
      final at = turn.add(Duration(hours: hour));
      if (!now.isBefore(at) && !quiet(at)) return hour;
    }
    return 0;
  }

  bool get foreground =>
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  bool stillDue(int slot) =>
      mounted && foreground && currentRoute && due(DateTime.now()) == slot;

  void schedule(DateTime now) {
    timer?.cancel();
    if (!currentRoute || !foreground || now.difference(turn).inHours >= 24) {
      return;
    }
    final next = [
      for (final hour in [...hours, 24]) turn.add(Duration(hours: hour)),
      for (final day in [now.day, now.day + 1])
        for (final minute in [widget.quietStart, widget.quietEnd])
          DateTime(now.year, now.month, day, 0, minute),
    ].where((at) => at.isAfter(now)).reduce((a, b) => a.isBefore(b) ? a : b);
    timer = Timer(next.difference(now), () => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    currentRoute = ModalRoute.isCurrentOf(context) ?? false;
    final now = DateTime.now();
    schedule(now);
    final slot = due(now);
    return StreamBuilder(
      stream: state,
      builder: (context, snapshot) {
        final row = snapshot.data?.firstOrNull;
        if (slot == 0 || row == null) return const SizedBox.shrink();
        final saved = row['slot'] as int;
        if (saved < slot &&
            attempted != slot &&
            _failed[widget.last.id] != slot &&
            stillDue(slot)) {
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            if (!stillDue(slot) || attempted == slot) return;
            // Reserve the slot before awaiting inference. Rebuilds can enqueue
            // several callbacks for the same hour before any of them runs.
            attempted = slot;
            try {
              await widget.session.prepareWanderingThought(
                widget.figure,
                widget.last.id,
                slot,
                DateTime.now().difference(turn).inHours,
                () => stillDue(slot),
              );
            } catch (e) {
              // A thought dropped because the room was left is not due any more
              // and can still be prepared on the next visit.
              if (mounted && stillDue(slot)) {
                _failed[widget.last.id] = slot;
                notify(this.context, e);
              }
            }
          });
        }
        final body = row['body'] as String?;
        if (body == null) return const SizedBox.shrink();
        return MenuAnchor(
          controller: menu,
          consumeOutsideTap: true,
          style: const MenuStyle(
            padding: WidgetStatePropertyAll(EdgeInsets.zero),
          ),
          menuChildren: [
            SizedBox(
              width: min(336.0, MediaQuery.sizeOf(context).width - 24),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 4, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${widget.figure.name}’s thought',
                            style: technical,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close thought',
                          onPressed: menu.close,
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    Padding(
                      padding: const EdgeInsets.only(right: 12),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: SelectableText(body, style: reading),
                      ),
                    ),
                    Align(
                      alignment: Alignment.centerRight,
                      child: IconButton(
                        tooltip: 'Save to memory',
                        icon: const Icon(Icons.bookmark_add_outlined),
                        onPressed: () async {
                          try {
                            await widget.session.saveWanderingThought(
                              widget.last.id,
                              saved,
                            );
                            if (context.mounted) {
                              menu.close();
                              notify(context, 'Saved to memory.');
                            }
                          } catch (e) {
                            if (context.mounted) notify(context, e);
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          builder: (context, controller, _) => IconButton(
            tooltip: '${widget.figure.name} has a wandering thought',
            onPressed: controller.isOpen ? controller.close : controller.open,
            icon: const _ThoughtPip(),
          ),
        );
      },
    );
  }
}

class _ThoughtPip extends StatelessWidget {
  const _ThoughtPip();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fill = colors.secondaryContainer;
    return SizedBox(
      width: 34,
      height: 30,
      child: Stack(
        children: [
          Positioned(
            right: 1,
            top: 0,
            child: CircleAvatar(radius: 2, backgroundColor: fill),
          ),
          Positioned(
            right: 4,
            top: 4,
            child: CircleAvatar(radius: 3, backgroundColor: fill),
          ),
          Positioned(
            left: 0,
            bottom: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: fill,
                borderRadius: Corners.card,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5),
                child: Icon(
                  Icons.more_horiz,
                  size: 21,
                  color: colors.onSecondaryContainer,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
