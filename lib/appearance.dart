import 'dart:async' show TimeoutException;
import 'dart:io' show HttpException, Platform, SocketException;
import 'dart:math' show min;
import 'dart:ui' as ui;
import 'provider_failure.dart';
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        FilteringTextInputFormatter,
        PlatformException,
        TextInputFormatter;
import 'package:flutter/gestures.dart'
    show
        GestureBinding,
        PointerDeviceKind,
        PointerDownEvent,
        PointerEvent,
        kBackMouseButton;
import 'package:material_ui/material_ui.dart';
import 'prompt_field.dart' show PromptInput;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'lab.dart' show recordLabError;
import 'keep_menu.dart' show KeepMenu;
import 'keyboard_shortcuts.dart';
import 'model_label.dart' show grouped;
import 'tokens.dart';
export 'tokens.dart';

const ink = Color(0xff0d0d0e);
const panel = Color(0xff1d1e1f);
const paper = Color(0xfff2f1ef);
const supportingText = Color(0xffb8b1a8);
// About 6:1 on a panel, and warm. The main text leads because this does not.
const muted = Color(0xffa39c93);
const brass = Color(0xffdfb779);
const danger = Color(0xffffb4ab);
// Felt more than seen. Tone separates the surfaces.
const edge = Color(0xff242526);
// A control's own fill, one step above the panel it sits on.
const control = Color(0xff272829);
const controlOff = Color(0xff55585a);
const curve = Corners.small;
const portraitCorners = Corners.small;
const portraitAlignment = Alignment(0, -.35);
const controlGap = 12.0;
const sectionGap = 20.0;
const pageInset = EdgeInsets.all(sectionGap);
const wrapGap = 8.0;

// Outlined labels straddle the border. Reserve room inside scroll and
// expansion clips as well as between consecutive fields.
double fieldGap(BuildContext context) =>
    8 + MediaQuery.textScalerOf(context).scale(8);

/// Vertical content for the app's forms and reading panels. Intrinsic groups
/// shrink to fit, scrolling sections keep the same alignment and rhythm.
Widget formSection(
  List<Widget> children, {
  double spacing = 0,
  CrossAxisAlignment align = CrossAxisAlignment.start,
  EdgeInsetsGeometry? padding,
  bool shrink = false,
  bool scroll = false,
}) {
  final column = Column(
    crossAxisAlignment: align,
    spacing: spacing,
    mainAxisSize: shrink ? MainAxisSize.min : MainAxisSize.max,
    children: children,
  );
  if (scroll) return SingleChildScrollView(padding: padding, child: column);
  return padding == null ? column : Padding(padding: padding, child: column);
}

/// Rows that belong together on one surface. It has no margin of its own, so
/// its edge lines up with the fields and headings around it.
Widget rowCard(List<Widget> rows) => Card(
  margin: EdgeInsets.zero,
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: ListTile.divideTiles(
      color: edge.withValues(alpha: .65),
      tiles: rows,
    ).toList(),
  ),
);

Widget settingsGroup(String title, List<Widget> rows) => formSection(
  [if (title.isNotEmpty) Text(title, style: heading), rowCard(rows)],
  align: CrossAxisAlignment.stretch,
  spacing: wrapGap,
  padding: const EdgeInsets.only(bottom: sectionGap),
);

Widget optionField(
  String? label,
  String? value,
  Iterable<String> values,
  ValueChanged<String> choose, {
  String Function(String)? display,
}) => DropdownButtonFormField<String>(
  // The field follows a changed [value] by itself. A key made from it would
  // build a new field after each choice and drop the keyboard's place.
  initialValue: value,
  isExpanded: true,
  isDense: false,
  itemHeight: null,
  // A dropdown cannot be told where to put its value (see [LabelledField]),
  // so the value and the arrow carry the label's room themselves.
  decoration: InputDecoration(
    labelText: label,
    contentPadding: LabelledField.plain,
  ),
  icon: LabelledField.arrow,
  selectedItemBuilder: (_) => [
    for (final v in values) LabelledField.value(display?.call(v) ?? v),
  ],
  items: [
    for (final v in values)
      DropdownMenuItem(value: v, child: Text(display?.call(v) ?? v)),
  ],
  onChanged: (v) {
    if (v != null && v != value) choose(v);
  },
);

/// One choice inside a row: its value and an arrow, without a line under it.
Widget inlineChoice<T>(
  T? value,
  Iterable<T> values,
  String Function(T) label,
  ValueChanged<T>? choose, {
  Key? key,
  bool expand = false,
}) => DropdownButtonHideUnderline(
  child: DropdownButton<T>(
    key: key,
    value: value,
    isExpanded: expand,
    borderRadius: Corners.small,
    items: [
      for (final v in values) DropdownMenuItem(value: v, child: Text(label(v))),
    ],
    onChanged: choose == null
        ? null
        : (v) {
            if (v != null) choose(v);
          },
  ),
);

/// The space between two lines of chips. A phone's chips already carry room
/// for a finger above and below, which would double the gap.
double chipRunGap(BuildContext context) =>
    Theme.of(context).materialTapTargetSize == MaterialTapTargetSize.padded
    ? 0
    : wrapGap;

Widget watchData<T>(Stream<T> stream, Widget Function(T) show) =>
    StreamBuilder<T>(
      stream: stream,
      builder: (_, snapshot) => dataView(snapshot, show),
    );

Widget dataView<T>(AsyncSnapshot<T> snapshot, Widget Function(T) show) =>
    snapshot.hasError
    ? Center(child: SelectableText(failureText(snapshot.error!)))
    : snapshot.hasData
    ? show(snapshot.requireData)
    : const Center(child: CircularProgressIndicator());

/// One vocabulary for actions in menus, settings, dialogs and the room toolbar.
/// Icon-only actions always carry the same accessible label as their menu entry.
Widget actionIcon(
  String label,
  IconData icon,
  VoidCallback? run, {
  double? size,
  bool destructive = false,
}) => IconButton(
  color: destructive ? danger : null,
  tooltip: label,
  icon: Icon(icon, size: size),
  onPressed: run,
);

/// A part of a screen that mostly stays as it is while the screen around it
/// changes. While [shows] is equal and nothing [builder] read from its context
/// changed, the widgets built last are handed back, and Flutter skips them.
/// They outlive the build that made them, so they reach what they call through
/// `now`.
class Kept<T> extends StatefulWidget {
  const Kept({
    required this.shows,
    required this.calls,
    required this.builder,
    super.key,
  });

  /// Everything the built widgets display.
  final Object shows;
  final T calls;
  final Widget Function(BuildContext context, T Function() now) builder;

  @override
  State<Kept<T>> createState() => _KeptState<T>();
}

class _KeptState<T> extends State<Kept<T>> {
  Widget? built;

  // The theme, the text size or anything else the builder looked up.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    built = null;
  }

  @override
  void didUpdateWidget(Kept<T> old) {
    super.didUpdateWidget(old);
    if (old.shows != widget.shows) built = null;
  }

  @override
  Widget build(BuildContext context) =>
      built ??= widget.builder(context, () => widget.calls);
}

// Keep the help button independent of the surrounding row's action.
Widget contextHelp(String label, String explanation) => Builder(
  builder: (context) => IconButton(
    tooltip: 'About $label',
    visualDensity: VisualDensity.standard,
    icon: const Icon(Icons.info_outline, size: 18, color: muted),
    onPressed: () => dialog<void>(
      context,
      (c) => AlertDialog(
        scrollable: true,
        title: Text(label),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 390),
          child: Text(explanation),
        ),
        actions: [dialogButton(c, 'Close')],
      ),
    ),
  ),
);

Widget explainedLabel(String label, String explanation) => Row(
  children: [
    Flexible(child: Text(label)),
    contextHelp(label, explanation),
  ],
);

/// The `builder` of a time picker. Material shrinks a picker's box along with
/// its text, but not what is in the box, and squeezes the field flat. A picker
/// is never smaller than designed.
Widget pickerText(BuildContext context, Widget? child) =>
    MediaQuery.withClampedTextScaling(minScaleFactor: 1, child: child!);

/// The `builder` of a date picker. The picker owns its text field and lets the
/// app's field theme win over its own, so the box is centred on the text here.
Widget datePickerFields(BuildContext context, Widget? child) {
  final theme = Theme.of(context);
  final media = MediaQuery.of(context);
  const box = LabelledField(below: LabelledField.label);
  const wrong = LabelledField(line: danger, below: LabelledField.label);
  final picker = pickerText(context, child);
  return Theme(
    data: theme.copyWith(
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        border: box,
        enabledBorder: box,
        focusedBorder: const LabelledField(
          line: muted,
          below: LabelledField.label,
        ),
        errorBorder: wrong,
        focusedErrorBorder: wrong,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: LabelledField.label + 14,
        ),
      ),
    ),
    // Its wide layout is for a phone on its side: it leaves the label no room
    // above. A window that is tall enough takes the upright one.
    child: media.size.height < 600
        ? picker
        : MediaQuery(
            data: media.copyWith(
              size: Size(
                min(media.size.width, media.size.height),
                media.size.height,
              ),
            ),
            child: picker,
          ),
  );
}

Widget emptyState(String title, {String? detail, Widget? action}) => Center(
  child: SingleChildScrollView(
    padding: pageInset,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: controlGap,
        children: [
          Text(title, textAlign: TextAlign.center),
          if (detail != null)
            Text(
              detail,
              style: const TextStyle(color: muted),
              textAlign: TextAlign.center,
            ),
          ?action,
        ],
      ),
    ),
  ),
);

Widget actionRow(
  String label,
  VoidCallback? run, {
  String? detail,
  IconData? icon,
  Widget? trailing,
  bool selected = false,
  bool destructive = false,
}) => ListTile(
  iconColor: destructive ? danger : null,
  textColor: destructive ? danger : null,
  title: Text(label),
  subtitle: detail == null ? null : Text(detail),
  leading: icon == null ? null : Icon(icon),
  trailing: trailing,
  selected: selected,
  onTap: run,
);

/// Voice, authoring, help, and portrait tools select one option at a time.
Widget choiceBand<T>(
  Iterable<T> values,
  T current,
  String Function(T) label,
  ValueChanged<T> choose, {
  WrapAlignment alignment = WrapAlignment.start,
  String Function(T)? identifier,
}) => Builder(
  builder: (context) => Wrap(
    spacing: wrapGap,
    runSpacing: chipRunGap(context),
    alignment: alignment,
    children: [
      for (final value in values)
        identifiedControl(
          identifier?.call(value),
          ChoiceChip(
            label: Text(label(value)),
            selected: value == current,
            showCheckmark: false,
            onSelected: (_) => choose(value),
          ),
        ),
    ],
  ),
);

Widget switchRow(
  String label,
  bool value,
  ValueChanged<bool>? change, {
  String? detail,
  EdgeInsetsGeometry? padding,
}) => SwitchListTile(
  title: Text(label),
  subtitle: detail == null ? null : Text(detail),
  contentPadding: padding,
  value: value,
  onChanged: change,
);

Future<T?> openPage<T>(BuildContext context, Widget page, {String? name}) =>
    Navigator.push<T>(
      context,
      MaterialPageRoute(
        settings: RouteSettings(name: name),
        builder: (_) => page,
      ),
    );

typedef ActionButtonBuilder =
    Widget Function({
      required VoidCallback? onPressed,
      Widget? icon,
      required Widget label,
    });
Widget actionButton(
  String label,
  VoidCallback? run, {
  ActionButtonBuilder button = TextButton.icon,
  IconData? icon,
}) => button(
  onPressed: run,
  icon: icon == null ? null : Icon(icon),
  label: Text(label),
);

// Resolve the pop target in the route's builder. A gallery or editor can sit
// above another dialog and must return its result to the immediate caller.
// A dialog that fills a phone's screen passes [edge]: it paints under the
// status bar itself. Without it the room shows through above its title.
Future<T?> dialog<T>(
  BuildContext context,
  WidgetBuilder build, {
  bool dismissible = true,
  bool edge = false,
  String? name,
}) => showDialog<T>(
  useSafeArea: !edge,
  routeSettings: RouteSettings(name: name),
  context: context,
  builder: build,
  barrierDismissible: dismissible,
);

// One confirmation surface for destructive and consequential actions. The
// detail stays selectable so identifiers and counts can be copied.
Future<bool> confirm(
  BuildContext context,
  String title, {
  String action = 'Delete',
  String? detail,
  bool destructive = true,
  String? name,
}) async =>
    await showDialog<bool>(
      context: context,
      routeSettings: RouteSettings(name: name),
      builder: (c) => AlertDialog(
        title: Text(title),
        scrollable: true,
        // A long sentence wraps instead of stretching the dialog.
        content: detail == null
            ? null
            : ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: SelectableText(detail),
              ),
        actions: [
          dialogButton(c, 'Cancel'),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            style: destructive
                ? FilledButton.styleFrom(
                    backgroundColor: Theme.of(c).colorScheme.errorContainer,
                    foregroundColor: Theme.of(c).colorScheme.onErrorContainer,
                  )
                : null,
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

// The plain dialog actions close their route with a fixed result.
Widget dialogButton(BuildContext c, String label, [Object? result]) =>
    TextButton(
      style: TextButton.styleFrom(foregroundColor: muted),
      onPressed: () => Navigator.pop(c, result),
      child: Text(label),
    );

/// What a failure says to the owner: its own sentence, without Dart's
/// "Bad state: " or "FormatException: " in front, or the message the Android or
/// Windows host sent with its refusal. Every place that shows an error reads it
/// here. A parser's FormatException keeps its position, which only the full
/// text carries. Last Request receipts keep the raw text.
String failureText(Object error) => switch (error) {
  StateError(:final message) => message,
  FormatException(:final message, source: null) => message,
  PlatformException(:final message?) => message,
  HttpException(:final message) => message,
  SocketException() => 'Could not connect. Check this device’s connection.',
  TimeoutException() => 'This took too long. Try again.',
  _ => error.toString(),
};

Future<void> copyValueToClipboard(
  BuildContext context,
  String label,
  String text,
) async {
  var message = 'Copied $label';
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } on PlatformException {
    message = 'Could not copy $label';
  }
  if (context.mounted) notify(context, message);
}

void notify(BuildContext c, Object e) {
  if (c.mounted) {
    ScaffoldMessenger.of(c)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          // A fixed width replaces the side margins, which a phone needs.
          width: MediaQuery.sizeOf(c).width > 460 ? 420 : null,
          content: Text(e is String ? e : failureText(e)),
        ),
      );
  }
}

Object presentFailure(Object error) =>
    error is ProviderFailure ? error : failureText(error);

Widget problemText(
  BuildContext context,
  Object problem, {
  VoidCallback? editActor,
}) {
  if (problem is ProviderFailure) {
    const bold = TextStyle(fontWeight: FontWeight.bold);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText.rich(
          TextSpan(
            children: [
              TextSpan(text: problem.title, style: bold),
              if (problem.reason.isNotEmpty)
                TextSpan(text: '\n${problem.reason}'),
              TextSpan(text: '\n${problem.action}'),
            ],
          ),
        ),
        if (editActor != null &&
            problem.issues.any(
              const {
                Issue.reasoning,
                Issue.sampling,
                Issue.output,
                Issue.context,
                Issue.model,
                Issue.image,
              }.contains,
            ))
          TextButton(onPressed: editActor, child: const Text('Actor settings')),
        Material(
          type: MaterialType.transparency,
          child: ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('Technical details'),
            expandedAlignment: Alignment.centerLeft,
            children: [SelectableText(problem.details, style: technical)],
          ),
        ),
      ],
    );
  }
  return SelectableText(
    failureText(problem),
    style: TextStyle(color: Theme.of(context).colorScheme.error),
  );
}

// Cancel stays unavailable while a save is running.
List<Widget> saveActions(
  BuildContext context,
  VoidCallback? save, {
  String label = 'Save',
  bool valid = true,
  List<Widget> extra = const [],
}) => [
  identifiedControl(
    'keep.editor.cancel',
    TextButton(
      style: TextButton.styleFrom(foregroundColor: muted),
      onPressed: save == null ? null : () => Navigator.pop(context),
      child: const Text('Cancel'),
    ),
  ),
  ...extra,
  identifiedControl(
    'keep.editor.save',
    FilledButton(onPressed: valid ? save : null, child: Text(label)),
  ),
];

// This attaches durable identity to the actual accessible control. Labels
// may change for copy, localization or layout, but a lab script should still
// reach the same action. Merge semantics so the label, identifier and actions
// describe the same element. Don't add an alternate event handler just for
// the lab, or make protected fields public for automation convenience.
Widget identifiedControl(String? id, Widget control) => id == null
    ? control
    : MergeSemantics(
        child: Semantics(identifier: id, child: control),
      );

/// An operation owns the page's busy indicator until its future settles.
/// All callers, including repeated taps before a rebuild, share this boundary.
mixin PageOperation<T extends StatefulWidget> on State<T> {
  String? working;
  Object? problem;
  bool get busy => working != null;

  Future<void> run(String label, Future<void> Function() action) async {
    if (busy || !mounted) return;
    setState(() {
      working = label;
      problem = null;
    });
    try {
      await action();
    } catch (error) {
      problem = presentFailure(error);
      if (kDebugMode) recordLabError(failureText(error));
    } finally {
      if (mounted) setState(() => working = null);
    }
  }

  VoidCallback? task(String label, Future<void> Function() action) =>
      busy ? null : () => run(label, action);

  // A successful editor closes with its saved result. A failed save retains the draft.
  Future<void> attempt(Future<Object?> Function() save) =>
      run('Saving', () async {
        final result = await save();
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.pop(context, result);
        }
      });
}

/// Why a save was refused, under the last field of an editor. The form can be
/// longer than the screen, so it scrolls here when the refusal appears.
class _EditorProblem extends StatefulWidget {
  final Object problem;
  const _EditorProblem(this.problem, {super.key});

  @override
  State<_EditorProblem> createState() => _EditorProblemState();
}

class _EditorProblemState extends State<_EditorProblem> {
  @override
  void initState() {
    super.initState();
    reveal();
  }

  void reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final form = Scrollable.of(context).position;
    form.jumpTo(form.maxScrollExtent);
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: problemText(context, widget.problem),
  );
}

Widget editorDialog(
  BuildContext context, {
  required String title,
  String action = 'Save',
  List<Widget> extra = const [],
  double width = 540,
  Object? problem,
  Widget? header,
  Key? fieldsKey,
  bool valid = true,
  required VoidCallback? save,
  required List<Widget> fields,
}) {
  final refusal = GlobalObjectKey<_EditorProblemState>(context);
  // A second try can be refused before the next frame. The same text then
  // stays where it is and would not come into view by itself.
  final submit = save == null
      ? null
      : () {
          save();
          refusal.currentState?.reveal();
        };
  final actions = saveActions(
    context,
    submit,
    valid: valid,
    label: action,
    extra: extra,
  );
  final size = MediaQuery.sizeOf(context);
  final compact = size.width < 600 || size.height < 480;
  final content = KeyedSubtree(
    key: fieldsKey,
    child: formSection(
      [
        if (!compact) ?header,
        ...fields,
        if (problem != null) _EditorProblem(problem, key: refusal),
      ],
      padding: EdgeInsets.symmetric(vertical: fieldGap(context) * .75),
      spacing: fieldGap(context),
      align: CrossAxisAlignment.stretch,
      scroll: true,
    ),
  );
  final editor = adaptiveDialog(
    context,
    title,
    content,
    actions,
    width: width,
    full: compact,
    header: header,
  );
  return CallbackShortcuts(
    bindings: {
      // 'Send revision' or 'Apply' is no save, so Ctrl+S leaves it alone.
      if (valid && submit != null && action.startsWith('Save'))
        KeepShortcut.save.binding: submit,
    },
    child: editor,
  );
}

/// A narrow editor keeps its controls above the keyboard, with its title and
/// section picker still reachable as the fields scroll. Open it with
/// [dialog]'s `edge`: it keeps clear of the system bars in both shapes.
Widget adaptiveDialog(
  BuildContext context,
  String title,
  Widget body,
  List<Widget> actions, {
  required double width,
  required bool full,
  double? height,
  Widget? header,
  bool back = false,
}) {
  if (!full) {
    return SafeArea(
      child: AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: width,
          height: height,
          child: FadingEdges(surface: panel, child: body),
        ),
        actions: actions,
      ),
    );
  }
  final size = MediaQuery.sizeOf(context);
  final toolbarActions =
      size.width >= 600 &&
      size.height - MediaQuery.viewInsetsOf(context).bottom < 320 &&
      actions.length <= 3;
  return Dialog.fullscreen(
    child: KeepBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: _barTitle(Text(title)),
          automaticallyImplyLeading: back,
          actions: toolbarActions
              ? [...actions, const SizedBox(width: Space.s)]
              : null,
        ),
        body: SafeArea(
          child: formSection(
            [?header, Expanded(child: FadingEdges(child: body))],
            align: CrossAxisAlignment.stretch,
            spacing: controlGap,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          ),
        ),
        bottomNavigationBar: toolbarActions
            ? null
            : SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.l,
                    vertical: Space.m,
                  ),
                  child: OverflowBar(
                    alignment: MainAxisAlignment.end,
                    spacing: 8,
                    overflowSpacing: 8,
                    children: actions,
                  ),
                ),
              ),
      ),
    ),
  );
}

Widget draftField(
  String? id,
  String label,
  String initial,
  ValueChanged<String> changed, {
  int minLines = 1,
  int maxLines = 1,
  bool autofocus = false,
  bool secret = false,
  bool wrapSingleLine = false,
  String? helper,
  String? hint,
}) => identifiedControl(
  secret ? null : id,
  TextFormField(
    initialValue: initial,
    autofocus: autofocus,
    obscureText: secret,
    keyboardType: wrapSingleLine ? TextInputType.text : null,
    textInputAction: wrapSingleLine ? TextInputAction.done : null,
    inputFormatters: wrapSingleLine
        ? [FilteringTextInputFormatter.singleLineFormatter]
        : null,
    enableSuggestions: !secret,
    autocorrect: !secret,
    minLines: minLines,
    maxLines: maxLines,
    onChanged: changed,
    textAlignVertical: LabelledField.text,
    decoration: InputDecoration(
      labelText: label,
      helperText: helper,
      hintText: hint,
    ),
  ),
);

// Regroups a count while it is typed and keeps the caret behind the same digit.
class _GroupedDigits extends TextInputFormatter {
  const _GroupedDigits();
  static final _other = RegExp(r'\D');
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(_other, '');
    final caret = newValue.selection.isValid
        ? newValue.selection.extentOffset
        : newValue.text.length;
    var left = newValue.text.substring(0, caret).replaceAll(_other, '').length;
    final text = grouped(digits);
    var at = 0;
    while (left > 0) {
      if (text[at] != ',') left--;
      at++;
    }
    // Delete in front of a comma took only the comma, which is back already.
    // The caret steps over it, so the next Delete reaches the digit.
    if (at < text.length &&
        text[at] == ',' &&
        newValue.text.length < oldValue.text.length &&
        oldValue.selection.extentOffset == caret &&
        digits == oldValue.text.replaceAll(_other, '')) {
      at++;
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: at),
    );
  }
}

/// A whole number, shown with its thousands separated. [changed] receives
/// the digits alone.
Widget countField(
  String? id,
  String label,
  String initial,
  ValueChanged<String> changed, {
  Key? key,
  String? hint,
  String? unit,
}) => identifiedControl(
  id,
  TextFormField(
    key: key,
    initialValue: grouped(initial),
    keyboardType: TextInputType.number,
    inputFormatters: const [_GroupedDigits()],
    onChanged: (v) => changed(v.replaceAll(',', '')),
    textAlignVertical: LabelledField.text,
    decoration: InputDecoration(
      labelText: label,
      hintText: hint,
      suffixText: unit,
      suffixStyle: rowValue,
    ),
  ),
);

/// Short-lived editors retain their draft until the owner saves or cancels.
/// A null result keeps the draft open. Validation failures stay with the form.
/// Asks before the window closes over an unsaved editor. Closing a window
/// pops no route, so a PopScope does not see it.
class ExitGuard extends StatefulWidget {
  final bool Function() unsaved;
  final String question;
  final Widget child;
  const ExitGuard({
    required this.unsaved,
    required this.question,
    required this.child,
    super.key,
  });
  @override
  State<ExitGuard> createState() => _ExitGuardState();
}

class _ExitGuardState extends State<ExitGuard> {
  late final _exit = AppLifecycleListener(
    onExitRequested: () async =>
        !widget.unsaved() ||
            await confirm(context, widget.question, action: 'Discard')
        ? ui.AppExitResponse.exit
        : ui.AppExitResponse.cancel,
  );

  @override
  void initState() {
    super.initState();
    _exit;
  }

  @override
  void dispose() {
    _exit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// With [changed], Esc, the scrim, Back and closing the window ask before
/// discarding a changed draft. Cancel is the owner's explicit choice and
/// closes at once.
Future<T?> editDraft<T>(
  BuildContext context,
  String title, {
  required List<Widget> Function(BuildContext, StateSetter, VoidCallback)
  fields,
  required T? Function() accept,
  String action = 'Save',
  double width = 420,
  bool barrierDismissible = true,
  List<Widget> Function(BuildContext, StateSetter, void Function(T))? extra,
  Future<bool> Function(T)? commit,
  String? name,
  bool Function()? valid,
  bool Function()? changed,
}) {
  String? problem;
  var busy = false;
  return dialog<T>(
    context,
    dismissible: barrierDismissible,
    edge: true,
    name: name,
    (c) => StatefulBuilder(
      builder: (c, update) {
        Future<void> submit([T? choice]) async {
          if (busy) return;
          // A refusal of the previous try says nothing about this one.
          if (problem != null) update(() => problem = null);
          try {
            final value = choice ?? accept();
            if (value == null) return;
            if (commit != null) {
              update(() => busy = true);
              if (!await commit(value)) return;
            }
            if (c.mounted && ModalRoute.of(c)?.isCurrent == true) {
              Navigator.pop(c, value);
            }
          } catch (e) {
            if (c.mounted) update(() => problem = failureText(e));
          } finally {
            if (busy && c.mounted) update(() => busy = false);
          }
        }

        return PopScope(
          // Typing does not rebuild the dialog, so a guarded editor decides
          // on each pop request whether the draft has changed.
          canPop: !busy && changed == null,
          onPopInvokedWithResult: (popped, _) async {
            // Back reaches every PopScope of a route, the outer ones first.
            // It belongs to a menu that is open in this dialog.
            if (popped || busy || changed == null || KeepMenu.openOn(c)) return;
            if (changed() &&
                !await confirm(c, 'Discard your changes?', action: 'Discard')) {
              return;
            }
            if (c.mounted && ModalRoute.of(c)?.isCurrent == true) {
              Navigator.pop(c);
            }
          },
          child: ExitGuard(
            unsaved: () => changed?.call() ?? false,
            question: 'Discard your changes?',
            child: AbsorbPointer(
              absorbing: busy,
              child: editorDialog(
                c,
                title: title,
                width: width,
                valid: valid?.call() ?? true,
                save: busy ? null : submit,
                action: action,
                fields: fields(c, update, submit),
                problem: problem,
                extra: extra?.call(c, update, submit) ?? const [],
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// One multi-line text editor. [accept] returns the dialog result, null to
/// keep editing, or throws to show why the text cannot be accepted. [extra]
/// actions close with a fixed result. The field is the only thing to type
/// in, so it opens with the cursor in it. [enterSends] accepts a prompt with
/// the key that sends the room draft; leave it off where the text is a list
/// or a long prompt and Enter has to stay a new line.
Future<T?> editText<T>(
  BuildContext context,
  String title,
  String initial,
  T? Function(String) accept, {
  String action = 'Save',
  String? label,
  String? hint,
  bool barrierDismissible = true,
  TextStyle? style,
  int minLines = 3,
  int maxLines = 9,
  double? width,
  Map<String, T> extra = const {},
  Future<bool> Function(T)? commit,
  bool prompt = false,
  bool enterSends = false,
  bool secret = false,
  String? identifier = 'keep.editor.text',
  String? note,
}) {
  assert(prompt || !enterSends);
  var text = initial;
  final decoration = InputDecoration(
    labelText: label,
    hintText: hint,
    helperText: note,
    helperMaxLines: 12,
  );
  return editDraft<T>(
    context,
    title,
    width: width ?? 420,
    action: action,
    accept: () => accept(text),
    commit: commit,
    barrierDismissible: barrierDismissible,
    changed: () => text != initial,
    fields: (_, _, submit) => [
      identifiedControl(
        secret ? null : identifier,
        prompt
            ? PromptInput(
                initialValue: text,
                onChanged: (v) => text = v,
                minLines: minLines,
                maxLines: maxLines,
                decoration: decoration,
                autofocus: true,
                onSend: enterSends ? submit : null,
              )
            : TextFormField(
                initialValue: initial,
                autofocus: true,
                obscureText: secret,
                autocorrect: !secret,
                enableSuggestions: !secret,
                onChanged: (v) => text = v,
                minLines: minLines,
                maxLines: maxLines,
                style: style,
                textAlignVertical: LabelledField.text,
                onFieldSubmitted: maxLines == 1 ? (_) => submit() : null,
                decoration: decoration,
              ),
      ),
    ],
    extra: (c, update, choose) => [
      for (final entry in extra.entries)
        TextButton(
          onPressed: () => choose(entry.value),
          child: Text(entry.key),
        ),
    ],
  );
}

/// The current value at the end of a settings row.
const rowValue = TextStyle(
  fontFamily: 'Geist',
  fontSize: 15,
  color: supportingText,
);

const technical = TextStyle(
  fontFamily: 'JetBrains Mono',
  fontSize: 14,
  color: muted,
  height: 1.45,
);
const reading = TextStyle(
  fontFamily: 'Plus Jakarta Sans',
  fontSize: 17,
  height: 1.55,
  color: paper,
);
const userWriting = TextStyle(
  fontFamily: 'Geist',
  fontSize: 16,
  height: 1.45,
  color: paper,
);
const heading = TextStyle(
  fontFamily: 'Space Grotesk',
  fontSize: 18,
  height: 1.3,
  color: paper,
  fontWeight: FontWeight.w500,
);

bool portraitHandset(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return Theme.of(context).platform == TargetPlatform.android &&
      size.width < 600 &&
      size.height > size.width;
}

const balancedPortrait = .34;
const largePortrait = .5;
const portraitSizes = {
  'Hidden': 0.0,
  'Compact': .22,
  'Balanced': balancedPortrait,
  'Large': largePortrait,
};

String portraitSizeLabel(double value) =>
    portraitSizes.entries
        .where((e) => (value - e.value).abs() < .001)
        .firstOrNull
        ?.key ??
    'Custom';

enum KeepPalette {
  keep('Keep', Color(0xff483960), Color(0xffaa7ef4), Color(0xfff5efff)),
  fuji('Fuji', Color(0xff245896), Color(0xff77aef5), Color(0xffedf4ff)),
  robot('Robot', Color(0xff285b40), Color(0xff81c99a), Color(0xffe5f6ea)),
  electricSheep(
    'Electric Sheep',
    Color(0xff762f36),
    Color(0xffff757a),
    Color(0xffffe6e5),
  ),
  voldemort(
    'Voldemort',
    Color(0xff895245),
    Color(0xffcf8874),
    Color(0xfffff0e9),
  );

  final String label;
  final Color bubble, accent, text;
  const KeepPalette(this.label, this.bubble, this.accent, this.text);
}

extension KeepGlow on KeepPalette {
  /// The accent as light on near-black: its own hue at one fixed strength.
  Color get glow => switch (this) {
    KeepPalette.keep => const Color(0xff332a40),
    KeepPalette.fuji => const Color(0xff222f41),
    KeepPalette.robot => const Color(0xff1c3324),
    KeepPalette.electricSheep => const Color(0xff442626),
    KeepPalette.voldemort => const Color(0xff44271e),
  };
}

// Shared Material styling keeps the room, secondary pages and dialogs on one
// palette contract. The palette's bubble/accent/text roles serve different
// contrast needs; use the measured colors rather than tinting every secondary
// surface independently. Changing inherited theme defaults affects dialogs
// and pickers even when the room widget itself is unchanged.
ThemeData keepTheme(KeepPalette palette) {
  final scheme = _neutralScheme.copyWith(
    primary: palette.accent,
    primaryContainer: palette.bubble,
    onPrimaryContainer: palette.text,
    error: danger,
    errorContainer: const Color(0xff591810),
    onPrimary: ink,
    surface: panel,
    onSurface: paper,
    onSurfaceVariant: muted,
    outline: controlOff,
    outlineVariant: edge,
    secondary: paper,
    onSecondary: ink,
    secondaryContainer: const Color(0xff363839),
    onSecondaryContainer: paper,
    surfaceContainerLow: const Color(0xff161718),
    surfaceContainerHigh: panel,
    surfaceTint: Colors.transparent,
    surfaceContainer: panel,
    surfaceContainerHighest: control,
  );
  const label = TextStyle(
    fontFamily: 'Geist',
    fontSize: 15,
    fontWeight: FontWeight.w500,
  );
  // Pages and dialogs name themselves in the same type.
  const title = TextStyle(
    fontFamily: 'Space Grotesk',
    fontWeight: FontWeight.w500,
    color: paper,
    fontSize: 21,
  );
  const shape = RoundedRectangleBorder(borderRadius: Corners.small);
  const card = RoundedRectangleBorder(borderRadius: Corners.card);
  Color? tint(Set<WidgetState> states) =>
      states.contains(WidgetState.pressed) ||
          states.contains(WidgetState.focused)
      ? paper.withValues(alpha: .12)
      : states.contains(WidgetState.hovered)
      ? paper.withValues(alpha: .07)
      : null;
  final overlay = WidgetStateProperty.resolveWith(tint);
  // The tone above is the keyboard's place. No button carries a line around it:
  // focus stays on a button after a click, and there it looks like a selection.
  return ThemeData(
    fontFamily: 'Geist',
    colorScheme: scheme,
    scaffoldBackgroundColor: ink,
    // A press is a quick change of tone, never a spreading ripple.
    splashFactory: NoSplash.splashFactory,
    highlightColor: paper.withValues(alpha: .08),
    splashColor: Colors.transparent,
    focusColor: paper.withValues(alpha: .12),
    hoverColor: paper.withValues(alpha: .065),
    disabledColor: muted.withValues(alpha: .60),
    visualDensity: VisualDensity.standard,
    textTheme: const TextTheme(
      bodySmall: TextStyle(fontSize: 13, height: 1.45),
      bodyMedium: TextStyle(fontSize: 15, height: 1.45),
      bodyLarge: TextStyle(fontSize: 16, height: 1.4),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: paper,
      selectionColor: paper.withValues(alpha: .24),
      selectionHandleColor: paper,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: muted),
    iconTheme: const IconThemeData(color: paper, size: 22),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(CircleBorder()),
        minimumSize: const WidgetStatePropertyAll(Size.square(48)),
        overlayColor: overlay,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? control : paper,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? muted : ink,
        ),
        overlayColor: WidgetStatePropertyAll(ink.withValues(alpha: .10)),
        minimumSize: const WidgetStatePropertyAll(Size(64, 44)),
        textStyle: const WidgetStatePropertyAll(label),
        shape: const WidgetStatePropertyAll(shape),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? muted.withValues(alpha: .60)
              : paper,
        ),
        overlayColor: overlay,
        minimumSize: const WidgetStatePropertyAll(Size(48, 44)),
        textStyle: const WidgetStatePropertyAll(label),
        shape: const WidgetStatePropertyAll(shape),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        // Without this Material draws its own.
        side: const WidgetStatePropertyAll(BorderSide.none),
        backgroundColor: const WidgetStatePropertyAll(control),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? muted : paper,
        ),
        overlayColor: overlay,
        minimumSize: const WidgetStatePropertyAll(Size(64, 44)),
        textStyle: const WidgetStatePropertyAll(label),
        shape: const WidgetStatePropertyAll(shape),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: panel,
      surfaceTintColor: Colors.transparent,
      modalBarrierColor: Depth.scrim,
      shape: const RoundedRectangleBorder(borderRadius: Corners.sheet),
      clipBehavior: Clip.antiAlias,
    ),
    drawerTheme: const DrawerThemeData(
      backgroundColor: Color(0xff161718),
      scrimColor: Depth.scrim,
      shape: RoundedRectangleBorder(borderRadius: Corners.docked),
      endShape: RoundedRectangleBorder(borderRadius: Corners.docked),
    ),
    appBarTheme: AppBarThemeData(
      toolbarHeight: pageBarHeight,
      backgroundColor: Colors.transparent,
      foregroundColor: paper,
      scrolledUnderElevation: 0,
      // The last action keeps clear of the window's edge.
      actionsPadding: const EdgeInsetsDirectional.only(end: Space.s),
      titleTextStyle: title,
    ),
    dividerTheme: const DividerThemeData(color: edge, thickness: 1, space: 1),
    chipTheme: ChipThemeData(
      backgroundColor: control,
      selectedColor: scheme.secondaryContainer,
      labelStyle: label.copyWith(fontSize: 14, color: paper),
      secondaryLabelStyle: label.copyWith(fontSize: 14, color: paper),
      iconTheme: const IconThemeData(color: paper, size: 18),
      shape: shape,
      side: BorderSide.none,
    ),
    cardTheme: const CardThemeData(
      color: panel,
      elevation: 0,
      shape: card,
      // Level with the fields and headings around it.
      margin: EdgeInsets.symmetric(vertical: Space.xs),
    ),
    inputDecorationTheme: const InputDecorationThemeData(
      filled: true,
      fillColor: control,
      border: LabelledField(),
      enabledBorder: LabelledField(),
      disabledBorder: LabelledField(),
      focusedBorder: LabelledField(line: muted),
      errorBorder: LabelledField(line: danger),
      focusedErrorBorder: LabelledField(line: danger),
      contentPadding: LabelledField.padding,
      floatingLabelBehavior: FloatingLabelBehavior.always,
      // The label is drawn at three quarters of this size.
      labelStyle: TextStyle(
        color: supportingText,
        fontSize: 17.5,
        fontWeight: FontWeight.w500,
      ),
      floatingLabelStyle: TextStyle(
        color: supportingText,
        fontSize: 17.5,
        fontWeight: FontWeight.w500,
      ),
      hintStyle: TextStyle(color: muted),
      helperStyle: TextStyle(color: supportingText),
      helperMaxLines: 8,
      errorMaxLines: 8,
    ),
    listTileTheme: ListTileThemeData(
      minVerticalPadding: 12,
      horizontalTitleGap: controlGap,
      titleTextStyle: const TextStyle(
        fontFamily: 'Geist',
        fontSize: 16,
        height: 1.4,
        fontWeight: FontWeight.w500,
        color: paper,
      ),
      subtitleTextStyle: const TextStyle(
        fontFamily: 'Geist',
        fontSize: 14,
        height: 1.5,
        color: supportingText,
      ),
      iconColor: muted,
      selectedColor: palette.accent,
      selectedTileColor: control,
      shape: shape,
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? palette.accent : controlOff,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? ink : paper,
      ),
    ),
    timePickerTheme: TimePickerThemeData(
      dialBackgroundColor: ink,
      hourMinuteColor: control,
      dayPeriodColor: control,
      dayPeriodTextColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.selected) ? paper : muted,
      ),
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: panel,
      headerBackgroundColor: panel,
      headerForegroundColor: paper,
      dividerColor: Colors.transparent,
      shape: card,
      todayBorder: const BorderSide(color: muted),
      dayBackgroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? palette.accent : null,
      ),
      dayForegroundColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? ink
            : s.contains(WidgetState.disabled)
            // Quiet, but still a calendar one can read.
            ? muted.withValues(alpha: .7)
            : paper,
      ),
      cancelButtonStyle: TextButton.styleFrom(foregroundColor: muted),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: control,
      contentTextStyle: TextStyle(
        fontFamily: 'Geist',
        fontSize: 15,
        height: 1.4,
        color: paper,
      ),
      elevation: Depth.elevation,
      shape: shape,
    ),
    // A hint is a small Keep panel, one step lighter than the menus and
    // dialogs it can lie on. Material's default is a pale slab that belongs
    // to no room here.
    tooltipTheme: const TooltipThemeData(
      decoration: BoxDecoration(
        color: control,
        borderRadius: Corners.small,
        boxShadow: Depth.raised,
      ),
      textStyle: TextStyle(
        fontFamily: 'Geist',
        fontSize: 12.5,
        height: 1.35,
        color: paper,
      ),
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      waitDuration: Duration(milliseconds: 350),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: panel,
      barrierColor: Depth.scrim,
      shape: card,
      titleTextStyle: title,
      // Keep useful space for labels inside modal forms on narrow screens.
      insetPadding: EdgeInsets.symmetric(horizontal: 24, vertical: 24),
    ),
  );
}

// Accent and message colours have explicit roles. Don't let them tint every
// picker, chip, secondary action and modal surface. One copy serves every
// theme: a room's colours can change while it opens.
final _neutralScheme = ColorScheme.fromSeed(
  seedColor: const Color(0xff777777),
  dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
  brightness: Brightness.dark,
);

/// A softly filled box with its label above it. Material centres an outlined
/// field's label on the top edge of the decoration, so the box starts below
/// that label and nothing cuts into it.
///
/// Material centres a single line on the label and the box together, half a
/// label too high for the box alone, and falls back to that for a top
/// alignment. A field therefore also sets `textAlignVertical:
/// LabelledField.text`, which follows [padding].
class LabelledField extends OutlineInputBorder {
  static const label = 14.0;
  static const padding = EdgeInsets.fromLTRB(16, label + 14, 16, 14);
  static const plain = EdgeInsets.symmetric(horizontal: 16, vertical: 14);
  static const text = TextAlignVertical.bottom;

  /// A button beside a field, centred on its box whatever the field shows
  /// below it. The row aligns at the top.
  static Widget beside(BuildContext context, Widget child) {
    final type = Theme.of(context).textTheme.bodyLarge!;
    final line = MediaQuery.textScalerOf(context).scale(type.fontSize!);
    return Padding(
      padding: const EdgeInsets.only(top: label),
      child: SizedBox(
        height: line * (type.height ?? 1.2) + plain.vertical,
        child: Center(widthFactor: 1, child: child),
      ),
    );
  }

  /// What a dropdown shows inside the box: its arrow and the chosen value.
  static const arrow = Padding(
    padding: EdgeInsets.only(top: label),
    child: Icon(Icons.arrow_drop_down, size: 22),
  );
  static Widget value(String text) => Padding(
    padding: const EdgeInsets.only(top: label),
    child: Align(
      alignment: AlignmentDirectional.centerStart,
      heightFactor: 1,
      child: Builder(
        // In the type of the text fields beside it.
        builder: (c) => Text(text, style: Theme.of(c).textTheme.bodyLarge),
      ),
    ),
  );
  final Color? line;

  /// Zero for a field that never has a label, such as a search box.
  final double above;

  /// Empty room under the box, for a field that centres its text by itself.
  final double below;
  const LabelledField({this.line, this.above = label, this.below = 0})
    : super(borderRadius: Corners.small, borderSide: BorderSide.none);

  @override
  LabelledField copyWith({
    BorderSide? borderSide,
    BorderRadius? borderRadius,
    double? gapPadding,
  }) => this;
  @override
  LabelledField scale(double t) => this;
  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => this;
  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => b;

  RRect _box(Rect rect) => borderRadius.toRRect(
    Rect.fromLTRB(rect.left, rect.top + above, rect.right, rect.bottom - below),
  );
  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_box(rect));
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(_box(rect));
  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) => canvas.drawRRect(_box(rect), paint);
  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) {
    if (line case final color?) {
      canvas.drawRRect(
        _box(rect).deflate(.75),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = color,
      );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is LabelledField &&
      other.line == line &&
      other.above == above &&
      other.below == below;
  @override
  int get hashCode => Object.hash(line, above, below);
}

/// Above results for a word that was corrected.
Widget correctedNote(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
  child: Semantics(
    liveRegion: true,
    child: Text(
      'Showing results for “$text”',
      style: const TextStyle(color: supportingText),
    ),
  ),
);

/// A search box has no label above it.
InputDecoration searchDecoration(String hint, {Widget? clear}) =>
    InputDecoration(
      hintText: hint,
      prefixIcon: const Icon(Icons.search, color: muted),
      suffixIcon: clear,
      border: const LabelledField(above: 0),
      enabledBorder: const LabelledField(above: 0),
      focusedBorder: const LabelledField(above: 0, line: muted),
      contentPadding: LabelledField.plain,
    );

/// The one shape of a main control: a filled circle.
Widget roundButton(
  String label,
  Widget icon,
  VoidCallback? run, {
  FocusNode? focusNode,
}) => IconButton(
  focusNode: focusNode,
  tooltip: label,
  style: IconButton.styleFrom(
    backgroundColor: control,
    disabledBackgroundColor: control,
    fixedSize: const Size.square(48),
  ),
  icon: icon,
  onPressed: run,
);

enum PageBackground { midnight, solid }

/// [glow] is how bright the spots of light behind the page are: 1 as
/// designed, 0 for none, at most [brightestGlow]. [text] is this device's text
/// size: 1 as designed, from [smallestText] to [largestText].
typedef KeepAppearance = ({
  KeepPalette palette,
  PageBackground background,
  double glow,
  double text,
});

/// Reading text keeps a contrast of 7 to 1 here, at the heart of the light.
const brightestGlow = 2.0;
const smallestText = .8, largestText = 1.5;

/// The appearance chosen in Settings, or what a new vault starts with.
KeepAppearance appearanceOf(Map<String, String> values) => (
  palette: KeepPalette.values.asNameMap()[values['palette']] ?? .keep,
  background:
      PageBackground.values.asNameMap()[values['background']] ?? .midnight,
  glow: ((int.tryParse(values['glow'] ?? '') ?? 100) / 100).clamp(
    0,
    brightestGlow,
  ),
  text: ((int.tryParse(values['textSize'] ?? '') ?? 100) / 100).clamp(
    smallestText,
    largestText,
  ),
);

/// The text size chosen in Keep on top of the one chosen in the system. It
/// never replaces the system's: somebody who needs large text everywhere has
/// already said so there. The system's own curve runs first, since Android 14
/// enlarges small text more than large.
@immutable
class KeepTextScaler extends TextScaler {
  final TextScaler system;
  final double chosen;
  const KeepTextScaler(this.system, this.chosen);

  @override
  double scale(double fontSize) => system.scale(fontSize) * chosen;

  @override
  // The interface still requires it.
  // ignore: deprecated_member_use
  double get textScaleFactor => system.textScaleFactor * chosen;

  @override
  bool operator ==(Object other) =>
      other is KeepTextScaler &&
      other.system == system &&
      other.chosen == chosen;

  @override
  int get hashCode => Object.hash(system, chosen);
}

/// [child] with its text at [size] times the size around it. Layouts that ask
/// for the text scaler follow, so no font size is set anywhere else.
class TextSized extends StatelessWidget {
  final double size;
  final Widget child;
  const TextSized(this.size, {required this.child, super.key});

  @override
  Widget build(BuildContext context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      textScaler: KeepTextScaler(MediaQuery.textScalerOf(context), size),
    ),
    child: child,
  );
}

/// [glow] at [strength], measured from the page it lies on.
Color litGlow(Color glow, double strength) {
  double channel(double page, double light) =>
      (page + (light - page) * strength).clamp(0, 1);
  return Color.from(
    alpha: 1,
    red: channel(ink.r, glow.r),
    green: channel(ink.g, glow.g),
    blue: channel(ink.b, glow.b),
  );
}

class KeepSurfaces extends InheritedWidget {
  final ui.FragmentProgram program;
  final PageBackground background;
  final Color glow;
  const KeepSurfaces(
    this.program,
    this.background, {
    required this.glow,
    required super.child,
    super.key,
  });

  @override
  bool updateShouldNotify(KeepSurfaces oldWidget) =>
      oldWidget.background != background ||
      oldWidget.program != program ||
      oldWidget.glow != glow;
}

class KeepBackdrop extends StatelessWidget {
  final Widget child;
  final PageBackground? preview;
  const KeepBackdrop({required this.child, this.preview, super.key});

  @override
  Widget build(BuildContext context) {
    final surfaces = context.dependOnInheritedWidgetOfExactType<KeepSurfaces>();
    // Keep the child in the same slot when switching backgrounds. Replacing
    // the subtree here would destroy the current page and its editing state.
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child:
              surfaces != null &&
                  (preview ?? surfaces.background) == PageBackground.midnight
              ? RepaintBoundary(
                  child: _Midnight(surfaces.program, surfaces.glow),
                )
              : const ColoredBox(color: ink),
        ),
        child,
      ],
    );
  }
}

/// Text that scrolls out of [child] dissolves into the page instead of being
/// cut through. The two ends differ on purpose: what leaves at the top thins
/// out over a long way, what arrives at the bottom comes in quickly.
///
/// A fade is never taller than what is scrolled away behind it, so nothing at
/// rest is dimmed: the first line of a page and the newest reply stay clear.
class FadingEdges extends StatefulWidget {
  final Widget child;
  final double top, bottom;

  /// The colour behind [child] when that is not the page, as in a dialog.
  final Color? surface;
  const FadingEdges({
    required this.child,
    this.top = 40,
    this.bottom = 28,
    this.surface,
    super.key,
  });

  @override
  State<FadingEdges> createState() => _FadingEdgesState();
}

class _FadingEdgesState extends State<FadingEdges> {
  late final edges = _Edges(widget.top, widget.bottom);

  @override
  void didUpdateWidget(FadingEdges old) {
    super.didUpdateWidget(old);
    edges.limit(widget.top, widget.bottom);
  }

  @override
  void dispose() {
    edges.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final surfaces = context.dependOnInheritedWidgetOfExactType<KeepSurfaces>();
    final flat =
        widget.surface ??
        (surfaces?.background == PageBackground.midnight ? null : ink);
    return NotificationListener<Notification>(
      onNotification: (n) {
        final event = n is ScrollMetricsNotification ? n.asScrollUpdate() : n;
        if (event is ScrollNotification &&
            event.depth == 0 &&
            event.metrics.axis == Axis.vertical) {
          edges.scrolled(event.metrics, event.context);
        }
        return false;
      },
      child: _Midnight(
        surfaces?.program,
        surfaces?.glow ?? ink,
        edges: edges,
        flat: flat,
        child: widget.child,
      ),
    );
  }
}

/// How much of each fade shows, and the list it belongs to. The fades are
/// painted, not built: scrolling repaints and lays nothing out.
class _Edges extends ChangeNotifier {
  double _maxTop, _maxBottom;
  double top = 0, bottom = 0;
  RenderBox? view;
  _Edges(this._maxTop, this._maxBottom);

  void limit(double top, double bottom) {
    _maxTop = top;
    _maxBottom = bottom;
  }

  void scrolled(ScrollMetrics at, BuildContext? list) {
    if (!at.hasContentDimensions || !at.hasPixels) return;
    // A reversed list grows upward: what comes after it lies above.
    final up = at.axisDirection == AxisDirection.up;
    final above = up ? at.extentAfter : at.extentBefore;
    final below = up ? at.extentBefore : at.extentAfter;
    final box = list?.findRenderObject();
    final nextTop = above.clamp(0.0, _maxTop);
    final nextBottom = below.clamp(0.0, _maxBottom);
    if (nextTop == top && nextBottom == bottom && box == view) return;
    top = nextTop;
    bottom = nextBottom;
    view = box is RenderBox ? box : null;
    notifyListeners();
  }
}

// The glow crosses from one color scheme to the next. Only this layer repaints
// while it does, and nothing repaints once it has. With [edges] it paints
// only the page's strips over what scrolls in [child].
class _Midnight extends StatefulWidget {
  final ui.FragmentProgram? program;
  final Color glow;
  final _Edges? edges;
  final Color? flat;
  final Widget? child;
  const _Midnight(this.program, this.glow, {this.edges, this.flat, this.child});
  @override
  State<_Midnight> createState() => _MidnightState();
}

class _MidnightState extends State<_Midnight>
    with SingleTickerProviderStateMixin {
  ui.FragmentShader? shader;
  late final fade = AnimationController(
    vsync: this,
    duration: Motion.light,
    value: 1,
  );
  late Color from = widget.glow;

  @override
  void didUpdateWidget(_Midnight old) {
    super.didUpdateWidget(old);
    if (old.glow == widget.glow) return;
    from = Color.lerp(from, old.glow, fade.value)!;
    if (MediaQuery.disableAnimationsOf(context)) {
      fade.value = 1;
    } else {
      fade.forward(from: 0);
    }
  }

  @override
  void dispose() {
    fade.dispose();
    shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final edges = widget.edges;
    final painter = _PaperPainter(
      widget.flat == null ? shader ??= widget.program!.fragmentShader() : null,
      MediaQuery.devicePixelRatioOf(context),
      fade,
      from,
      widget.glow,
      edges,
      widget.flat,
      place,
    );
    return CustomPaint(
      painter: edges == null ? painter : null,
      foregroundPainter: edges == null ? null : painter,
      child: widget.child,
    );
  }

  /// Where [list] lies in this box, and this box on the page, so a strip and
  /// the page behind it paint the same light.
  (Rect, Offset, Size)? place(RenderBox list) {
    RenderBox? page;
    context.visitAncestorElements((e) {
      if (e.widget is! KeepBackdrop) return true;
      page = e.renderObject as RenderBox?;
      return false;
    });
    final box = context.findRenderObject()! as RenderBox;
    if (!list.attached || !list.hasSize) return null;
    return (
      list.localToGlobal(Offset.zero, ancestor: box) & list.size,
      page == null
          ? Offset.zero
          : box.localToGlobal(Offset.zero, ancestor: page),
      page?.size ?? box.size,
    );
  }
}

class _PaperPainter extends CustomPainter {
  final ui.FragmentShader? shader;
  final double scale;
  final Animation<double> fade;
  final Color from, to;
  final _Edges? edges;
  final Color? flat;
  final (Rect, Offset, Size)? Function(RenderBox list) place;
  _PaperPainter(
    this.shader,
    this.scale,
    this.fade,
    this.from,
    this.to,
    this.edges,
    this.flat,
    this.place,
  ) : super(repaint: edges == null ? fade : Listenable.merge([fade, edges]));

  @override
  void paint(Canvas canvas, Size size) {
    final edges = this.edges;
    if (edges == null) {
      _light(canvas, Offset.zero & size, Offset.zero, size, 0, 0);
      return;
    }
    final list = edges.view;
    final placed = list == null || edges.top + edges.bottom == 0
        ? null
        : place(list);
    if (placed == null) return;
    final (box, at, page) = placed;
    if (edges.top > 0) {
      _strip(
        canvas,
        Rect.fromLTWH(box.left, box.top, box.width, edges.top),
        at,
        page,
        leaving: true,
      );
    }
    if (edges.bottom > 0) {
      _strip(
        canvas,
        Rect.fromLTRB(
          box.left,
          box.bottom - edges.bottom,
          box.right,
          box.bottom,
        ),
        at,
        page,
        leaving: false,
      );
    }
  }

  void _strip(
    Canvas canvas,
    Rect strip,
    Offset at,
    Size page, {
    required bool leaving,
  }) {
    final solid = leaving ? strip.top : strip.bottom;
    final clear = leaving ? strip.bottom : strip.top;
    if (flat case final color?) {
      // The same two curves as the shader's.
      double cover(double t) =>
          leaving ? (1 - t) * (1 - t) : 1 - t * t * (3 - 2 * t);
      const steps = [0.0, .125, .25, .375, .5, .625, .75, .875, 1.0];
      canvas.drawRect(
        strip,
        Paint()
          ..shader = ui.Gradient.linear(Offset(0, solid), Offset(0, clear), [
            for (final t in steps) color.withValues(alpha: cover(t)),
          ], steps),
      );
      return;
    }
    _light(canvas, strip, at, page, solid + at.dy, clear + at.dy);
  }

  // [at] is this box's place on the page. The shader works in page points.
  void _light(
    Canvas canvas,
    Rect area,
    Offset at,
    Size page,
    double solid,
    double clear,
  ) {
    final glow = Color.lerp(from, to, fade.value)!;
    shader!
      ..setFloat(0, page.width)
      ..setFloat(1, page.height)
      ..setFloat(2, scale)
      ..setFloat(3, glow.r * 255)
      ..setFloat(4, glow.g * 255)
      ..setFloat(5, glow.b * 255)
      ..setFloat(6, solid)
      ..setFloat(7, clear);
    canvas
      ..save()
      ..translate(-at.dx, -at.dy)
      ..drawRect(area.shift(at), Paint()..shader = shader)
      ..restore();
  }

  @override
  bool shouldRepaint(_PaperPainter old) =>
      old.scale != scale ||
      old.from != from ||
      old.to != to ||
      old.flat != flat;
}

/// A persistent section list on wide windows, one compact selector on phones.
/// The caller owns the current section and any unsaved form controllers.
class SectionWorkspace extends StatelessWidget {
  final Map<String, String> labels;
  final String current;
  final ValueChanged<String> select;
  final Widget child;
  final String prefix;
  final Widget? header;
  static bool wide(BuildContext context, double width) =>
      width >= 760 && MediaQuery.textScalerOf(context).scale(16) <= 22;
  const SectionWorkspace({
    required this.labels,
    required this.current,
    required this.select,
    required this.child,
    required this.prefix,
    this.header,
    super.key,
  });
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide = SectionWorkspace.wide(context, box.maxWidth);
      IconData symbol(String id) => switch (id) {
        'Profile' || 'identity' => Icons.person_outline,
        'Appearance' => Icons.palette_outlined,
        'Conversation' => Icons.chat_bubble_outline,
        'Automation' => Icons.schedule,
        'Models & providers' || 'models' => Icons.tune,
        'Voice' || 'speech' => Icons.volume_up_outlined,
        'Dictation' => Icons.mic_none,
        'Vault & sync' => Icons.sync,
        'Diagnostics' => Icons.query_stats,
        'System' => Icons.settings_outlined,
        'Help' => Icons.help_outline,
        'voice' => Icons.record_voice_over_outlined,
        'scene' => Icons.public,
        'soul-engine' => Icons.auto_awesome_outlined,
        'prompt' => Icons.article_outlined,
        'portrait' => Icons.photo_outlined,
        _ => Icons.edit_outlined,
      };
      Widget link(String id) => identifiedControl(
        '$prefix.$id',
        ListTile(
          selected: current == id,
          leading: Icon(symbol(id), size: 19),
          minLeadingWidth: 20,
          horizontalTitleGap: 10,
          contentPadding: const EdgeInsets.symmetric(horizontal: 12),
          // Only the open section has a fill. A second one under the pointer
          // reads as a second selection.
          hoverColor: Colors.transparent,
          title: Text(labels[id]!),
          onTap: () => select(id),
        ),
      );
      final content = Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: FadingEdges(child: child),
        ),
      );
      if (wide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 238,
              child: Material(
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                child: Column(
                  children: [
                    ?header,
                    Expanded(
                      child: ListView(
                        primary: false,
                        padding: const EdgeInsets.all(controlGap),
                        children: [for (final id in labels.keys) link(id)],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: content),
          ],
        );
      }
      return Column(
        children: [
          ?header,
          // Set in like the fields and cards under it, with the one arrow
          // every other list of choices in Keep has.
          Padding(
            padding: EdgeInsets.fromLTRB(
              Space.l,
              header == null ? Space.s : 0,
              Space.l,
              Space.s,
            ),
            child: Material(
              color: panel,
              borderRadius: Corners.small,
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                leading: Icon(symbol(current)),
                title: Text(
                  labels[current]!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: heading,
                ),
                trailing: const Icon(Icons.expand_more),
                onTap: () async {
                  final id = await showModalBottomSheet<String>(
                    context: context,
                    useSafeArea: true,
                    isScrollControlled: true,
                    builder: (c) => SafeArea(
                      child: ListView(
                        shrinkWrap: true,
                        children: [
                          for (final entry in labels.entries)
                            identifiedControl(
                              '$prefix.${entry.key}',
                              ListTile(
                                leading: Icon(symbol(entry.key)),
                                title: Text(entry.value),
                                trailing: entry.key == current
                                    ? const Icon(Icons.check)
                                    : null,
                                selected: entry.key == current,
                                onTap: () => Navigator.pop(c, entry.key),
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
                  if (id != null && context.mounted) select(id);
                },
              ),
            ),
          ),
          Expanded(child: content),
        ],
      );
    },
  );
}

/// The height of every top bar. A Scaffold reads the theme's height only for
/// a plain AppBar. For PageBar it reserves what [PageBar.preferredSize]
/// says, so both read this one value or the page shows an empty band.
double get pageBarHeight => 64;

Widget _barTitle(Widget title) => Builder(
  builder: (context) => DefaultTextStyle.merge(
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
    style: MediaQuery.sizeOf(context).width < 600
        ? const TextStyle(fontSize: 18, height: 1.18)
        : const TextStyle(height: 1.18),
    child: title,
  ),
);

class PageBar extends StatelessWidget implements PreferredSizeWidget {
  final Widget title;
  final List<Widget>? actions;
  final bool back;
  const PageBar({
    super.key,
    required this.title,
    this.actions,
    this.back = true,
  });

  @override
  Size get preferredSize => Size.fromHeight(pageBarHeight);

  @override
  Widget build(BuildContext context) => AppBar(
    title: _barTitle(title),
    titleSpacing: back ? 12 : 16,
    automaticallyImplyLeading: back,
    actions: actions,
    leading:
        back &&
            Platform.isWindows &&
            ModalRoute.of(context)?.impliesAppBarDismissal == true
        ? const MouseBackButton()
        : null,
  );
}

class MouseBackButton extends StatefulWidget {
  final String? tooltip;
  const MouseBackButton({super.key, this.tooltip});

  @override
  State<MouseBackButton> createState() => _MouseBackButtonState();
}

class _MouseBackButtonState extends State<MouseBackButton> {
  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_mouseBack);
    }
  }

  @override
  void dispose() {
    if (Platform.isWindows) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_mouseBack);
    }
    super.dispose();
  }

  void _mouseBack(PointerEvent event) {
    // A covered page can still have a mounted arrow. Only the current route
    // can handle the press, so a dialog without Back keeps its draft. Acting
    // on the down event gives one action per press and release.
    if (event is PointerDownEvent &&
        event.kind == PointerDeviceKind.mouse &&
        event.buttons == kBackMouseButton &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.maybePop(context);
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip:
        widget.tooltip ?? MaterialLocalizations.of(context).backButtonTooltip,
    // The mouse and arrow share the route's pop guard. Menus go up a
    // level in place through it.
    onPressed: () => Navigator.maybePop(context),
    icon: const BackButtonIcon(),
  );
}

/// Keeps long-form tools readable on a wide monitor and full width on a phone.
class ReadingPage extends StatelessWidget {
  final PreferredSizeWidget appBar;
  final Widget body;
  final Widget? floatingActionButton;
  final double maxWidth;
  const ReadingPage({
    super.key,
    required this.appBar,
    required this.body,
    this.floatingActionButton,
    this.maxWidth = 840,
  });
  @override
  Widget build(BuildContext context) => KeepBackdrop(
    child: Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Scaffold(
          backgroundColor: Colors.transparent,
          appBar: appBar,
          floatingActionButton: floatingActionButton,
          body: SafeArea(
            top: false,
            // A workspace fades its own section, beside its list of them.
            child: body is SectionWorkspace ? body : FadingEdges(child: body),
          ),
        ),
      ),
    ),
  );
}
