import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'keyboard_shortcuts.dart';

// Match complete authored constructs. Ranges refer to the original UTF-16 text.
final _tokens = RegExp(
  r'(?<code>~~~[^\n]*\n[\s\S]*?^~~~[ \t]*$|```[^\n]*\n[\s\S]*?^```[ \t]*$|`[^`\n]+`)'
  r'|(?<heading>^[ \t]{0,3}#{1,6}[ \t]+[^\n]+)'
  r'|(?<![\\\w\[])(?<cue>\[[\p{L}][\p{L}\p{N} _/,:\-]{0,79}\])(?![\[(\]])'
  r'|(?<![\\{])(?<variable>\{\{[A-Za-z_][\w.-]*\}\})(?!\})'
  r'|(?<![\\(])(?<aside>\(\([^\n()]+\)\))(?!\))'
  r'|(?<![\\\w*])(?<emphasis>\*\*[^*\n]+\*\*|\*(?!\s)[^*\n]+(?<!\s)\*)(?![\w*])'
  r'|(?<label>^[ \t]*(?:Me:|>[ \t]|[-+*][ \t]|\d+\.[ \t]))',
  multiLine: true,
  unicode: true,
);

// Editor highlighting is decoration only. Prompt authoring is exact text;
// token coloring cannot change offsets, delimiters or the active composing
// range. Rendering a nicer-looking transformed string here would corrupt
// caret/selection positions and could alter the actual model instructions.
class PromptController extends TextEditingController {
  PromptController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) => promptSpan(
    text,
    style: style,
    composition: withComposing && value.isComposingRangeValid
        ? value.composing
        : TextRange.empty,
  );
}

TextSpan promptSpan(
  String text, {
  TextStyle? style = userWriting,
  TextRange composition = TextRange.empty,
}) {
  final spans = <InlineSpan>[];
  // Color only the original text ranges. Replacing delimiters or normalizing
  // characters here would invalidate the selection and the keyboard’s active
  // composing range, particularly for an unfinished cue.
  final composing = !composition.isCollapsed;
  void add(int start, int end, Color? color) {
    if (end <= start) return;
    final paint = TextStyle(color: color);
    if (!composing || end <= composition.start || start >= composition.end) {
      spans.add(TextSpan(text: text.substring(start, end), style: paint));
      return;
    }
    final a = composition.start.clamp(start, end);
    final b = composition.end.clamp(start, end);
    spans.add(TextSpan(text: text.substring(start, a), style: paint));
    spans.add(
      TextSpan(
        text: text.substring(a, b),
        style: paint.copyWith(decoration: TextDecoration.underline),
      ),
    );
    spans.add(TextSpan(text: text.substring(b, end), style: paint));
  }

  var at = 0;
  for (final m in _tokens.allMatches(text)) {
    add(at, m.start, null);
    final color = m.namedGroup('code') != null
        ? const Color(0xffa9cee4)
        : m.namedGroup('variable') != null || m.namedGroup('aside') != null
        ? const Color(0xffc4a7ff)
        : m.namedGroup('cue') != null || m.namedGroup('emphasis') != null
        ? const Color(0xffa9d7b4)
        : brass;
    add(m.start, m.end, color);
    at = m.end;
  }
  add(at, text.length, null);
  return TextSpan(style: style, children: spans);
}

/// Owns the controller for short-lived prompt dialogs.
class PromptInput extends StatefulWidget {
  final String initialValue;
  final int minLines, maxLines;
  final InputDecoration? decoration;
  final ValueChanged<String> onChanged;
  final bool autofocus;

  /// Sends the dialog with the key that sends the room draft. Enter never
  /// reaches the field then, so it cannot also add a line to the text sent.
  final VoidCallback? onSend;
  const PromptInput({
    super.key,
    required this.initialValue,
    required this.onChanged,
    required this.minLines,
    required this.maxLines,
    this.decoration,
    this.autofocus = false,
    this.onSend,
  });
  @override
  State<PromptInput> createState() => _PromptInputState();
}

class _PromptInputState extends State<PromptInput> {
  late final words = PromptController(text: widget.initialValue);
  @override
  void dispose() {
    words.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final field = TextField(
      controller: words,
      autofocus: widget.autofocus,
      style: userWriting,
      textAlignVertical: widget.decoration?.labelText == null
          ? null
          : LabelledField.text,
      decoration: widget.decoration ?? const InputDecoration(),
      minLines: widget.minLines,
      maxLines: widget.maxLines,
      onChanged: widget.onChanged,
    );
    final send = widget.onSend;
    if (send == null) return field;
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        // An input method finishes its own text with Enter.
        if (!words.value.composing.isCollapsed || !sendsDraft(event)) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) send();
        return KeyEventResult.handled;
      },
      child: field,
    );
  }
}
