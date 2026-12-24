import 'dart:ui' show lerpDouble;

import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'figure_rail.dart' show FigureFace;
import 'vault.dart';
import 'what_if.dart' show RoomHeading, whatIfAccent;

/// The bar over a room on a tablet, a phone on its side or in an Ubuntu
/// window: a menu, whose room it is, and what belongs to the whole chat.
/// Windows has none of it: its sidebar already leads everywhere.
class RoomHeader extends StatelessWidget {
  static const height = 56.0;
  final Figure figure;
  final Widget menu;
  final VoidCallback openFigure;
  final List<Widget> actions;
  const RoomHeader({
    required this.figure,
    required this.menu,
    required this.openFigure,
    required this.actions,
    super.key,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.xs),
      child: Row(
        spacing: Space.xs,
        children: [
          menu,
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _Name(figure, openFigure),
            ),
          ),
          ...actions,
        ],
      ),
    ),
  );
}

class _Name extends StatelessWidget {
  final Figure figure;
  final VoidCallback open;
  final Widget? face;
  const _Name(this.figure, this.open, {this.face});

  @override
  Widget build(BuildContext context) => TextButton(
    style: TextButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: Space.s),
      minimumSize: const Size(48, 48),
      foregroundColor: paper,
    ),
    onPressed: open,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 10,
      children: [
        ?face,
        Flexible(
          child: RoomHeading(figure, style: heading.copyWith(fontSize: 18)),
        ),
      ],
    ),
  );
}

/// An upright phone's controls. They stand on both sides of the portrait, so
/// it starts right under the camera and no row is spent on them. When the
/// portrait leaves, for the keyboard or by choice, they close up into a bar
/// that says whose room it is.
class PhoneControls extends StatelessWidget {
  /// Two buttons, one over the other.
  static const besideHeight = 108.0;
  final Vault vault;
  final Figure figure;
  final Widget menu, search, more;
  final VoidCallback openFigure;
  const PhoneControls({
    required this.vault,
    required this.figure,
    required this.menu,
    required this.search,
    required this.more,
    required this.openFigure,
    required this.reveal,
    super.key,
  });

  /// 1 beside the whole portrait, 0 as a bar.
  final double reveal;

  static double heightAt(double reveal, double portrait) => lerpDouble(
    RoomHeader.height,
    portrait < besideHeight ? besideHeight : portrait,
    reveal,
  )!;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      if (reveal < 1)
        Positioned(
          left: 56,
          right: 108,
          top: Space.xs,
          height: 48,
          child: Opacity(
            opacity: 1 - reveal,
            child: Align(
              alignment: Alignment.centerLeft,
              child: _Name(
                figure,
                openFigure,
                face: FigureFace(vault, figure, size: 32),
              ),
            ),
          ),
        ),
      if (figure.roomLabel != null && reveal > 0)
        Positioned(
          left: Space.s,
          top: 56,
          child: Opacity(
            opacity: reveal,
            child: WhatIfMark(figure, openFigure),
          ),
        ),
      Positioned(left: Space.s, top: Space.xs, child: menu),
      Positioned(
        right: lerpDouble(60, Space.s, reveal),
        top: lerpDouble(Space.xs, 56, reveal),
        child: search,
      ),
      Positioned(right: Space.s, top: Space.xs, child: more),
    ],
  );
}

/// Tells a What If from the main room where no heading does.
class WhatIfMark extends StatelessWidget {
  final Figure figure;
  final VoidCallback open;
  const WhatIfMark(this.figure, this.open, {super.key});

  @override
  Widget build(BuildContext context) => roundButton(
    figure.roomCaption,
    const Icon(Icons.call_split, color: whatIfAccent),
    open,
  );
}
