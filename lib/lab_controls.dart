import 'dart:convert';
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/rendering.dart'
    show MatrixUtils, RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';

// The debug process holds one semantics lease across inspections. Acquiring
// another on each command would accumulate leases and keep work alive for every
// earlier inspection.
SemanticsHandle? _semantics;

void enableLabSemantics() {
  if (kDebugMode) _semantics ??= SemanticsBinding.instance.ensureSemantics();
}

// Stable named controls are declared beside their widgets; other discoverable
// actions are transient semantics handles of this actual view. Avoid a parallel
// catalogue of every button: it would drift on new screens and make agent
// verification exercise a different route than the owner. Text I/O is restricted
// to explicitly named public fields; obscured or protected fields stay app-only.
class _Control {
  final SemanticsNode node;
  final SemanticsData data;
  _Control(this.node, this.data);

  bool get tap => data.hasAction(SemanticsAction.tap);
  bool get disabled => data.flagsCollection.isEnabled == Tristate.isFalse;
  bool get read => data.flagsCollection.isTextField;
  bool get fill =>
      read &&
      !data.flagsCollection.isReadOnly &&
      (data.hasAction(SemanticsAction.setText) || tap);
  void perform(SemanticsAction action, [Object? argument]) =>
      node.owner!.performAction(node.id, action, argument);

  String get state {
    final flags = data.flagsCollection;
    return [
      if (disabled) 'disabled',
      if (flags.isToggled == Tristate.isTrue) 'on',
      if (flags.isToggled == Tristate.isFalse) 'off',
      if (flags.isSelected == Tristate.isTrue) 'selected',
      if (flags.isFocused == Tristate.isTrue) 'focused',
    ].join(' ');
  }
}

// A mounted field can still belong to the previous route, sit outside a scroll
// viewport, or be covered by an overlay. Use the application's own hit test.
bool _visible(RenderBox box, int view) {
  if (!box.attached || !box.hasSize || box.size.isEmpty) return false;
  for (final point in const [
    Alignment.center,
    Alignment(-.9, -.9),
    Alignment(.9, -.9),
    Alignment(-.9, .9),
    Alignment(.9, .9),
  ]) {
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(
      hit,
      box.localToGlobal(point.alongSize(box.size)),
      view,
    );
    if (hit.path.any((entry) => identical(entry.target, box))) return true;
  }
  return false;
}

Element _named(String id) {
  final matches = _observe().named[id];
  if (matches == null) {
    throw FormatException(
      '$id is not mounted on this screen. Use inspect for destinations and list paging.',
    );
  }
  if (matches.length != 1) {
    throw FormatException('$id is ambiguous on this screen.');
  }
  return matches.single;
}

String _unreachable(Element element) {
  final box = element.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) {
    return 'not laid out';
  }
  for (var p = box.parent; p != null; p = p.parent) {
    if (p is RenderAbstractViewport) {
      final bounds = MatrixUtils.transformRect(
        box.getTransformTo(p),
        box.paintBounds,
      );
      if (!bounds.overlaps(p.paintBounds)) return 'off-screen';
      if (p.paintBounds.intersect(bounds) != bounds) return 'clipped';
    }
  }
  return _visible(box, View.of(element).viewId)
      ? 'no accessible action'
      : 'covered';
}

SemanticsNode? _mergedNode(RenderObject? render) {
  // Native actions live at the outermost merge boundary.
  RenderObject? ancestor = render;
  SemanticsNode? node = ancestor?.debugSemantics;
  while (ancestor != null && (node == null || node.isMergedIntoParent)) {
    ancestor = ancestor.parent;
    node = ancestor?.debugSemantics;
  }
  return node;
}

_Control? _visibleControl(String id, Element element) {
  final render = element.findRenderObject();
  if (render is! RenderBox || !_visible(render, View.of(element).viewId)) {
    return null;
  }
  final node = _mergedNode(render);
  if (node == null || !node.attached || node.isInvisible) return null;
  final data = node.getSemanticsData();
  final flags = data.flagsCollection;
  if (data.identifier != id || flags.isHidden || flags.isObscured) {
    return null;
  }
  return _Control(node, data);
}

_Control _recheck(
  String id,
  Element element,
  ModalRoute<Object?> route, [
  SemanticsNode? node,
]) {
  if (!route.isCurrent || _named(id) != element) {
    throw FormatException('The screen or $id changed during the operation.');
  }
  final item = _visibleControl(id, element);
  if (item == null || (node != null && node != item.node)) {
    final reason = item == null ? _unreachable(element) : 'replaced';
    throw FormatException('$id is $reason. Use inspect for current actions.');
  }
  if (item.disabled) {
    throw FormatException(
      '$id is disabled. Use inspect for available actions.',
    );
  }
  return item;
}

String _value(String text) {
  final encoded = base64.encode(utf8.encode(text));
  return encoded.length + 3 <= 65536
      ? 'OK\n$encoded'
      : 'ERROR Field exceeds the 64 KiB reply limit.';
}

// A live handle belongs to this lab process and widget instance. Flutter may
// recycle an element for a different list item. Replacing its owner widget
// retires the old handle even if the replacement has the same caption.
final labInstance = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
final _instances = Expando<({Object owner, String id})>();
int _sequence = 0;
String _handle(Element element, Object owner) {
  final prior = _instances[element];
  if (identical(prior?.owner, owner)) return prior!.id;
  final id = 'keep.live.$labInstance.${++_sequence}';
  _instances[element] = (owner: owner, id: id);
  return id;
}

typedef _LiveControl = ({
  String label,
  _Control? control,
  ScrollPosition? scroll,
});

// Take captions from the interactive widget. A tile's subtitle, the field
// value, selectable document text and the transcript are not control names.
String? _caption(Widget w) => switch (w) {
  ListTile(title: Text(:final data)) => data,
  SwitchListTile(:final title) => title is Text ? title.data : null,
  Tooltip(:final message) => message,
  IconButton(:final tooltip) => tooltip,
  ChoiceChip(:final label) ||
  ActionChip(:final label) ||
  FilterChip(:final label) => label is Text ? label.data : null,
  SimpleDialogOption(child: Text(:final data)) ||
  PopupMenuItem(child: Text(:final data)) ||
  DropdownMenuItem(child: Text(:final data)) => data,
  // Composite menu items expose their title and explanation through
  // semantics. Use the first line, just as for a composite button.
  PopupMenuItem() || ButtonStyleButton() || DropdownButton() || Slider() => '',
  _ => null,
};

String _line(String text) => text
    .split(RegExp(r'[\r\n]'))
    .first
    .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
    .trim();

// Named controls remain addressable below the fold. Only visible, unclaimed
// controls get live handles. Both come from the same visit to the active UI.
({
  Map<String, List<Element>> named,
  Map<Element, String> labels,
  Map<String, _LiveControl> live,
  List<String> details,
})
_observe({bool includeLive = false, bool describe = false}) {
  final named = <String, List<Element>>{};
  final labels = <Element, String>{};
  final live = <String, _LiveControl>{};
  final details = <String>[];
  final captions = <SemanticsNode, ({Element source, String label})>{};
  void visit(
    Element element,
    Element? source,
    String? caption,
    Element? owner,
  ) {
    final w = element.widget;
    if (w is Offstage && w.offstage || w is TickerMode && !w.enabled) return;
    late final active = ModalRoute.isCurrentOf(element) == true;
    if (w is Semantics) {
      final id = w.properties.identifier;
      if (id != null && id.startsWith('keep.') && active) {
        (named[id] ??= []).add(element);
        owner = element;
      }
    }
    if (owner != null && describe) {
      final label = w is TextField
          ? w.decoration?.labelText ?? w.decoration?.hintText
          : _caption(w);
      if (label != null && label.isNotEmpty) {
        labels.putIfAbsent(owner, () => _line(label));
      }
    }
    if (w is TextField && owner != null) return;
    if (w is EditableText) return;
    if (!includeLive || owner != null) {
      element.visitChildren((child) => visit(child, null, null, owner));
      return;
    }
    if (describe) {
      final title = switch (w) {
        AlertDialog(title: Text(:final data)) ||
        SimpleDialog(title: Text(:final data)) ||
        AppBar(title: Text(:final data)) => data,
        _ => null,
      };
      if (title != null && active) {
        details.add('title=${_line(title)}');
      }
      if (w case Semantics(
        properties: SemanticsProperties(header: true),
        child: Text(data: final heading?),
      ) when active) {
        details.add('heading=${_line(heading)}');
      }
    }
    // Only explicitly identified fields support text I/O.
    if (w is TextField) {
      final box = element.findRenderObject();
      if (describe &&
          active &&
          box is RenderBox &&
          _visible(box, View.of(element).viewId)) {
        final label =
            w.decoration?.labelText ?? w.decoration?.hintText ?? 'Text field';
        details.add(
          _describe(
            '-',
            [],
            w.obscureText ? 'protected field' : 'app-only field',
            _line(label),
          ),
        );
      }
      return;
    }
    final name = _caption(w);
    if (name != null && (name.isNotEmpty || source == null)) {
      source = element;
      caption = name;
      // A lazy list can merge the row's action into an enclosing indexed node.
      // Use its actual control caption even when the action lives above the tile.
      if (name.isNotEmpty) {
        final node = _mergedNode(element.findRenderObject());
        if (node != null) {
          final data = node.getSemanticsData();
          if (_line(data.label) == name || data.tooltip == name) {
            captions[node] = (source: element, label: name);
          }
        }
      }
    }
    element.visitChildren((child) => visit(child, source, caption, null));
    if (element case StatefulElement(state: final ScrollableState scroll)) {
      final p = scroll.position;
      final box = element.findRenderObject();
      if (p.hasContentDimensions &&
          p.hasViewportDimension &&
          p.viewportDimension > 0 &&
          p.maxScrollExtent > p.minScrollExtent &&
          active &&
          box is RenderBox &&
          _visible(box, View.of(element).viewId)) {
        live[_handle(element, scroll)] = (
          label: 'Scroll ${p.axis.name}',
          control: null,
          scroll: p,
        );
      }
    }
    if (element is RenderObjectElement && element.renderObject is RenderBox) {
      final box = element.renderObject as RenderBox;
      final node = box.debugSemantics;
      if (node != null &&
          node.attached &&
          !node.isMergedIntoParent &&
          !node.isInvisible) {
        final data = node.getSemanticsData();
        final flags = data.flagsCollection;
        if (data.identifier.isEmpty &&
            !flags.isHidden &&
            !flags.isObscured &&
            !flags.isTextField &&
            (data.hasAction(SemanticsAction.tap) ||
                data.hasAction(SemanticsAction.increase) ||
                data.hasAction(SemanticsAction.decrease) ||
                flags.isEnabled == Tristate.isFalse) &&
            active &&
            _visible(box, View.of(element).viewId)) {
          final bound = captions[node];
          final label = _line(
            bound?.label ??
                (caption == '' ? data.label : caption ?? data.tooltip),
          );
          live[_handle(
            element,
            bound?.source.widget ?? source?.widget ?? w,
          )] = (
            label: label.isEmpty ? 'Unlabelled control' : label,
            control: _Control(node, data),
            scroll: null,
          );
        }
      }
    }
  }

  WidgetsBinding.instance.rootElement?.visitChildren(
    (e) => visit(e, null, null, null),
  );
  return (named: named, labels: labels, live: live, details: details);
}

const _direct = {
  'tap': SemanticsAction.tap,
  'increase': SemanticsAction.increase,
  'decrease': SemanticsAction.decrease,
};
List<String> _actions(_Control c, {bool field = false}) => [
  if (!c.disabled) ...[
    if (field && c.read) 'read',
    if (field && c.fill) 'fill',
    if (field && c.read && c.data.flagsCollection.isFocused == Tristate.isTrue)
      'unfocus',
    for (final action in _direct.values)
      if (c.data.hasAction(action)) action.name,
  ],
];

List<String> _directions(ScrollPosition p) => [
  if (p.extentAfter > .5) 'next',
  if (p.extentBefore > .5) 'previous',
];

String _describe(String id, List<String> actions, String state, String label) =>
    [
      id,
      actions.isEmpty ? '-' : actions.join(' '),
      state.isEmpty ? 'visible' : state,
      label.length > 120 ? '${label.substring(0, 120)}…' : label,
    ].join('\t');

Future<void> labFrame() => WidgetsBinding.instance.endOfFrame.timeout(
  const Duration(seconds: 2),
  onTimeout: () => throw const FormatException(
    'Flutter did not present a frame. Inspect the lab before repeating an action.',
  ),
);

Future<String> labControls(
  String request,
  String Function() location,
  bool Function() current,
) async {
  if (!kDebugMode) return 'ERROR Controls require the lab build';
  enableLabSemantics();
  final opened = location();
  await labFrame();
  if (!current()) return 'ERROR The view changed. Use inspect.';
  if (request == 'controls' || request == 'inspect') {
    final inspect = request == 'inspect';
    final commands = <String>[];
    final observed = _observe(includeLive: inspect, describe: inspect);
    for (final entry in observed.named.entries) {
      if (entry.value.length != 1) {
        if (inspect) commands.add(_describe(entry.key, [], 'ambiguous', ''));
        continue;
      }
      final item = _visibleControl(entry.key, entry.value.single);
      final actions = item == null ? ['reveal'] : _actions(item, field: true);
      if (inspect) {
        commands.add(
          _describe(
            entry.key,
            actions,
            item?.state ?? _unreachable(entry.value.single),
            observed.labels[entry.value.single] ??
                (item == null || item.read ? '' : _line(item.data.label)),
          ),
        );
      } else if (actions.isNotEmpty) {
        commands.add('${entry.key} ${actions.join(' ')}');
      }
    }
    commands.sort();
    if (inspect) {
      commands.insertAll(0, observed.details);
      for (final MapEntry(:key, :value) in observed.live.entries) {
        final p = value.scroll;
        commands.add(
          _describe(
            key,
            p == null ? _actions(value.control!) : _directions(p),
            value.control?.state ?? '',
            value.label,
          ),
        );
      }
    }
    return ['OK', ...commands].join('\n');
  }
  final parts = request.split(' ');
  if (parts.length < 2 ||
      !RegExp(r'^keep\.[a-zA-Z0-9_.-]+$').hasMatch(parts[1])) {
    return 'ERROR Expected an exact Keep control identifier';
  }
  try {
    final id = parts[1];
    final action = parts.first;
    if (parts.length != (action == 'fill' ? 3 : 2) ||
        (!_direct.containsKey(action) &&
            !const {
              'reveal',
              'read',
              'fill',
              'unfocus',
              'next',
              'previous',
            }.contains(action))) {
      return 'ERROR Invalid action or arguments. Use inspect for available actions.';
    }
    if (id.startsWith('keep.live.')) {
      final target = _observe(includeLive: true).live[id];
      if (target == null) {
        return 'ERROR Stale handle on $opened. Use inspect to select the current control.';
      }
      final p = target.scroll;
      if (p != null && _directions(p).contains(action)) {
        final step = p.viewportDimension * .85 * (action == 'next' ? 1 : -1);
        p.jumpTo((p.pixels + step).clamp(p.minScrollExtent, p.maxScrollExtent));
      } else if (target.control case final c?
          when _actions(c).contains(action)) {
        c.perform(_direct[action]!);
      } else {
        return 'ERROR $action is unavailable for ${target.label}. Use inspect for its current state and actions.';
      }
      await labFrame();
      return 'OK ${location()}';
    }
    final element = _named(id);
    final route = ModalRoute.of(element)!;
    var control = _visibleControl(id, element);
    if (control == null) {
      await Scrollable.ensureVisible(element, alignment: .5);
      await labFrame();
      if (!current()) return 'ERROR The view changed. Use inspect.';
      control = _recheck(id, element, route);
    }
    if (control.disabled) {
      return 'ERROR $id is disabled. Use inspect for available actions.';
    }
    switch (parts.first) {
      case 'unfocus'
          when control.read &&
              control.data.flagsCollection.isFocused == Tristate.isTrue:
        FocusManager.instance.primaryFocus?.unfocus();
        await labFrame();
        return 'OK ${location()}';
      case 'reveal':
        return 'OK $id';
      case final verb
          when _direct.containsKey(verb) &&
              control.data.hasAction(_direct[verb]!):
        control.perform(_direct[verb]!);
        await labFrame();
        return 'OK ${location()}';
      case 'read' when control.read:
        return _value(control.data.value);
      case 'fill' when control.fill:
        final String text;
        try {
          final bytes = base64.decode(parts[2]);
          if (base64.encode(bytes) != parts[2]) {
            return 'ERROR Expected standard base64';
          }
          text = utf8.decode(bytes);
        } on FormatException {
          return 'ERROR Expected base64-encoded UTF-8 text';
        }
        if (control.data.flagsCollection.isFocused != Tristate.isTrue &&
            control.tap) {
          control.perform(SemanticsAction.tap);
          await labFrame();
          if (!current()) return 'ERROR The view changed. Use inspect.';
          control = _recheck(id, element, route, control.node);
        }
        if (control.data.flagsCollection.isFocused != Tristate.isTrue ||
            !control.data.hasAction(SemanticsAction.setText)) {
          return 'ERROR The field did not accept editing focus';
        }
        control.perform(SemanticsAction.setText, text);
        await labFrame();
        if (!current()) {
          return 'ERROR The view changed. Inspect before repeating the edit.';
        }
        final actual = _recheck(id, element, route, control.node);
        if (actual.data.flagsCollection.isFocused != Tristate.isTrue ||
            actual.data.value != text) {
          return 'ERROR Focus or exact field readback changed';
        }
        return _value(actual.data.value);
      default:
        return 'ERROR $id does not offer $action. Available: ${_actions(control, field: true).join(' ')}.';
    }
  } on FormatException catch (error) {
    return 'ERROR ${error.message}';
  }
}
