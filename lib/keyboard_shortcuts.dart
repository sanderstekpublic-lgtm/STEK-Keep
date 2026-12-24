import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Whether this key sends the text being written: Enter on Windows and
/// Ctrl+Enter everywhere. Shift, Alt and the Windows key leave Enter to the
/// field, so Shift+Enter starts a new line. The room draft and the one-field
/// dialogs share this rule. An Android keyboard can deliver its own Enter as a
/// key event, which is why plain Enter sends on Windows only.
bool sendsDraft(KeyEvent event) {
  if (event.logicalKey != LogicalKeyboardKey.enter &&
      event.logicalKey != LogicalKeyboardKey.numpadEnter) {
    return false;
  }
  final keyboard = HardwareKeyboard.instance;
  return !keyboard.isShiftPressed &&
      !keyboard.isAltPressed &&
      !keyboard.isMetaPressed &&
      (keyboard.isControlPressed || Platform.isWindows);
}

/// Help draws the same keys used by the room, editors and navigation.
enum KeepShortcut {
  tools(
    'Search commands, settings and Figures',
    LogicalKeyboardKey.keyK,
    control: true,
  ),
  figures('Open Figures', LogicalKeyboardKey.keyO, control: true),
  create('Create a Figure', LogicalKeyboardKey.keyN, control: true),
  compose('Focus your draft', LogicalKeyboardKey.keyL, control: true),
  sidebar('Toggle the sidebar', LogicalKeyboardKey.keyB, control: true),
  stop('Stop a reply or playback', LogicalKeyboardKey.escape),
  settings('Open Settings', LogicalKeyboardKey.comma, control: true),
  guide('Show keyboard shortcuts', LogicalKeyboardKey.slash, control: true),
  help('Open Help', LogicalKeyboardKey.f1),
  portraitMenu(
    'Open a focused portrait’s or message’s menu (or the Menu key)',
    LogicalKeyboardKey.f10,
    shift: true,
  ),
  latest('Go to the newest message', LogicalKeyboardKey.end),
  asterisk('Insert an asterisk', LogicalKeyboardKey.keyX, shift: true),
  director('Toggle Director mode', LogicalKeyboardKey.tab, shift: true),
  send('Send your message', LogicalKeyboardKey.enter, control: true),
  enter('Send on Windows', LogicalKeyboardKey.enter),
  line('Start a new line', LogicalKeyboardKey.enter, shift: true),
  save('Save your edits', LogicalKeyboardKey.keyS, control: true),
  back('Go back one screen', LogicalKeyboardKey.arrowLeft, alt: true);

  const KeepShortcut(
    this.label,
    this.key, {
    this.control = false,
    this.shift = false,
    this.alt = false,
  });

  final String label;
  final LogicalKeyboardKey key;
  final bool control, shift, alt;
  SingleActivator get binding => SingleActivator(
    key,
    control: control,
    shift: shift,
    alt: alt,
    includeRepeats: this == asterisk || this == director,
  );

  List<String> get keys => [
    if (control) 'Ctrl',
    if (shift) 'Shift',
    if (alt) 'Alt',
    key == LogicalKeyboardKey.arrowLeft ? '←' : key.keyLabel,
  ];
}
