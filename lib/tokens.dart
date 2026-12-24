import 'package:material_ui/material_ui.dart';

/// The measurements every Keep surface shares. A corner, gap, shadow or
/// duration that is not here does not belong in the app: add to this file only
/// by replacing something in it.
abstract final class Corners {
  /// Inputs, chips and small buttons.
  static const small = BorderRadius.all(Radius.circular(14));

  /// Bubbles, menus, sheets and cards.
  static const card = BorderRadius.all(Radius.circular(20));

  /// A sheet that meets the bottom edge of the window.
  static const sheet = BorderRadius.vertical(top: Radius.circular(20));

  /// A panel docked to the left edge of the window: only its free corners.
  static const docked = BorderRadius.horizontal(right: Radius.circular(20));

  /// Fully round ends: the handle that resizes the phone portrait.
  static const pill = BorderRadius.all(Radius.circular(999));
}

abstract final class Space {
  static const xs = 4.0, s = 8.0, m = 12.0, l = 16.0, xl = 24.0, xxl = 32.0;
}

/// Level 0 is a step in tone with no outline. Level 1 floats.
abstract final class Depth {
  static const raised = [
    BoxShadow(color: Color(0x66000000), blurRadius: 24, offset: Offset(0, 8)),
  ];

  /// The same level for Material components that draw their own shadow.
  static const elevation = 10.0;

  /// Behind a modal sheet or dialog.
  static const scrim = Color(0x73000000);
}

abstract final class Motion {
  static const enter = Duration(milliseconds: 200);
  static const exit = Duration(milliseconds: 150);
  static const portrait = Duration(milliseconds: 220);
  static const light = Duration(milliseconds: 280);

  /// [duration], or none when the owner asked the system for less motion.
  static Duration of(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;
}
