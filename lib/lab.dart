import 'dart:io' show pid;
import 'package:flutter/foundation.dart';
import 'lab_controls.dart';
export 'lab_controls.dart' show labFrame, labInstance;

// Compiled into the debug lab only. Report the same errors Keep presents.
String? _lastError;
void recordLabError(Object error) {
  if (kDebugMode) _lastError = labLine(error);
}

String labLine(Object? value) {
  final text = value.toString().replaceAll(RegExp(r'[\r\n]+'), ' ');
  return text.length <= 1500 ? text : '${text.substring(0, 1500)}…';
}

Future<String> Function(String operation)? labRoom;

Future<String> handleLab(
  String operation,
  String Function() location,
  bool Function() current,
) async {
  if (!kDebugMode) return 'ERROR Lab build required';
  final room = labRoom;
  final screen = room == null ? 'startup' : location();
  if (operation == 'identity') {
    final profile = room == null ? 'unavailable' : await room('profile');
    return 'OK\nkit=1\npid=$pid\nprofile=$profile\nlocation=$screen';
  }
  if (operation == 'diagnostics') {
    final state = room == null ? 'vault=unavailable' : await room(operation);
    return 'OK\nlocation=$screen\nlastError=${_lastError ?? 'none'}\n$state';
  }
  // A startup failure can leave a window with no room and no composer draft.
  if (operation == 'settle') {
    return room == null ? 'OK no room' : room(operation);
  }
  if (room == null) {
    if (operation == 'inspect') {
      return 'OK\nstate=vault unavailable; use diagnostics';
    }
    return 'ERROR The lab vault is unavailable. Use diagnostics.';
  }
  return labControls(operation, location, current);
}
