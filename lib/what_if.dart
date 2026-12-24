import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'navigation.dart';
import 'prompt_field.dart';
import 'vault.dart';

const whatIfAccent = Color(0xff4dd6c1);

class WhatIfDialog extends StatefulWidget {
  final Figure source;
  final String suggested;
  final bool rename;
  final Future<String> Function(String title, String premise) save;
  const WhatIfDialog(
    this.source,
    this.suggested,
    this.save, {
    required this.rename,
    super.key,
  });
  @override
  State<WhatIfDialog> createState() => _WhatIfDialogState();
}

class _WhatIfDialogState extends State<WhatIfDialog> {
  late final title = TextEditingController(
    text: widget.rename ? widget.source.roomLabel : null,
  );
  late final _openedTitle = title.text;
  String premise = '';
  bool get changed => premise.trim().isNotEmpty || title.text != _openedTitle;
  String? error;
  bool saving = false;
  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final id = await widget.save(title.text.trim(), premise.trim());
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = failureText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Like the Figure editor, keep another navigation request from taking
    // the dialog's return value while a database write is in flight.
    keepNavigation.sections(
      context,
      current: () => widget.rename ? 'what-if.rename' : 'what-if.create',
      choices: const {},
      saving: () => saving,
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        if (popped || saving) return;
        if (changed &&
            !await confirm(
              context,
              'Discard your changes?',
              action: 'Discard',
            )) {
          return;
        }
        if (context.mounted) Navigator.pop(context);
      },
      child: ExitGuard(
        unsaved: () => changed,
        question: 'Discard your changes?',
        child: AlertDialog(
          scrollable: true,
          contentPadding: const EdgeInsets.fromLTRB(24, 24, 24, 24),
          title: Text(widget.rename ? 'Rename What If' : 'New What If'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: AbsorbPointer(
              absorbing: saving,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: controlGap,
                children: [
                  identifiedControl(
                    'keep.what-if.name',
                    TextField(
                      controller: title,
                      autofocus: widget.rename,
                      maxLength: 64,
                      textAlignVertical: LabelledField.text,
                      decoration: InputDecoration(
                        labelText: 'Room name (optional)',
                        hintText: widget.suggested,
                        floatingLabelBehavior: FloatingLabelBehavior.always,
                      ),
                      onSubmitted: widget.rename ? (_) => submit() : null,
                    ),
                  ),
                  if (!widget.rename) ...[
                    identifiedControl(
                      'keep.what-if.premise',
                      PromptInput(
                        initialValue: '',
                        minLines: 3,
                        maxLines: 8,
                        autofocus: true,
                        decoration: const InputDecoration(
                          labelText: 'Scene premise',
                        ),
                        onChanged: (text) => premise = text,
                        onSend: submit,
                      ),
                    ),
                    Text(
                      'Starts a separate conversation with a snapshot of ${widget.source.roomCaption}. After Dark, birthday sharing and Real date and time start off, and the room uses the Figure’s own fields, not a compiled Figure.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                  if (error != null) problemText(context, error!),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(foregroundColor: muted),
              onPressed: saving ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            identifiedControl(
              'keep.what-if.save',
              FilledButton(
                onPressed: saving ? null : submit,
                child: Text(widget.rename ? 'Save' : 'Create'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Keep the room title legible when the Figure name and controls compete for
// the same line. The accessible label always includes the full identity.
class RoomHeading extends StatelessWidget {
  final Figure figure;
  final TextStyle? style;
  const RoomHeading(this.figure, {this.style, super.key});
  @override
  Widget build(BuildContext context) {
    final title = figure.roomLabel;
    if (title == null) {
      return Text(
        figure.name,
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    return Tooltip(
      message: figure.roomCaption,
      child: Semantics(
        label: figure.roomCaption,
        excludeSemantics: true,
        child: LayoutBuilder(
          builder: (context, box) {
            final narrow =
                box.maxWidth < MediaQuery.textScalerOf(context).scale(180);
            return Row(
              children: [
                if (!narrow) ...[
                  Flexible(
                    flex: 2,
                    child: Text(
                      figure.name,
                      style: style,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 5),
                ],
                const Icon(Icons.call_split, color: whatIfAccent, size: 17),
                const SizedBox(width: 5),
                Flexible(
                  flex: 3,
                  child: Text(
                    title,
                    style: (style ?? DefaultTextStyle.of(context).style)
                        .copyWith(color: whatIfAccent),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
