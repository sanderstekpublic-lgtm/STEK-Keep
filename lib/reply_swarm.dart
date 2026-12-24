import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PointMode;
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';

class ReplySwarm extends StatefulWidget {
  const ReplySwarm({super.key});
  @override
  State<ReplySwarm> createState() => _ReplySwarmState();
}

class _ReplySwarmState extends State<ReplySwarm>
    with SingleTickerProviderStateMixin {
  late final clock = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 60),
  );
  late final school = _School(clock);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      clock.stop();
    } else if (!clock.isAnimating) {
      clock.repeat();
    }
  }

  @override
  void dispose() {
    clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    // Focus stays in the composer after Send, so a screen reader says this
    // only when it is announced.
    liveRegion: true,
    label: 'Waiting for a reply',
    child: RepaintBoundary(
      child: SizedBox(
        height:
            MediaQuery.textScalerOf(context).scale(reading.fontSize!) *
            reading.height!,
        width: 156,
        child: CustomPaint(painter: school),
      ),
    ),
  );
}

// Leaders enter each rounded turn before the tail. Distance follows elapsed
// time, so frame delivery and the width of a room do not set swimming speed.
class _School extends CustomPainter {
  final AnimationController clock;
  _School(this.clock) : super(repaint: clock);
  static const count = 72, depths = 3;
  // Reuse one coordinate buffer per depth across paints. The progress indicator
  // runs while the room is receiving network events, so allocating a particle
  // widget or a buffer per dot per frame adds work to the busiest part of a
  // turn.
  final layers = List.generate(depths, (_) => Float32List(count ~/ depths * 2));
  static final paints = List.generate(
    depths,
    (d) => Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 1.6 + .8 * d
      ..color = brass.withValues(alpha: .38 + .24 * d),
  );
  static final seeds = List.generate(
    count,
    (i) => (
      tail: i / (count - 1),
      x: math.cos(i * 2.39996),
      y: math.sin(i * 2.39996),
    ),
  );

  @override
  void paint(Canvas canvas, Size size) {
    final t = (clock.lastElapsedDuration?.inMicroseconds ?? 0) / 1e6;
    final r = math.min(size.height * .21, size.width * .1);
    if (r <= 0) return;
    final left = r + 6, straight = math.max(0.0, size.width - 2 * left);
    final arc = math.pi * r, loop = 2 * (straight + arc);
    final head = straight * .48 + t * 104,
        trail = math.min(108.0, size.width * .30);
    final c = math.cos(1.7 * t), s = math.sin(1.7 * t);
    final mid = size.height / 2;
    for (var i = 0; i < count; i++) {
      final dot = seeds[i];
      // The return half of the loop is the outbound half turned about the
      // centre of the track. Positions are relative to that centre.
      var d = (head - dot.tail * trail) % loop;
      final back = d >= straight + arc;
      if (back) d -= straight + arc;
      var x = d - straight / 2, y = -r;
      if (d > straight) {
        final a = (d - straight) / r;
        x = straight / 2 + r * math.sin(a);
        y = -r * math.cos(a);
      }
      if (back) (x, y) = (-x, -y);
      x += left + straight / 2;
      y += mid;
      final spread = .25 + .75 * dot.tail;
      final points = layers[i % depths], at = 2 * (i ~/ depths);
      points[at] = x + (dot.x * c - dot.y * s) * 3.5 * spread;
      points[at + 1] = y + (dot.x * s + dot.y * c) * r * .78 * spread;
    }
    for (var i = 0; i < depths; i++) {
      canvas.drawRawPoints(PointMode.points, layers[i], paints[i]);
    }
  }

  @override
  bool shouldRepaint(_School old) => old.clock != clock;
}
