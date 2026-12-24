import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show MaxLengthEnforcement;
import 'appearance.dart';
import 'prompt_field.dart';

const openingLimit = 750;

// Only the caller knows which transaction owns the root. Keep both editors
// alive until that transaction succeeds, even when retrying a renamed import.
Future<bool?> chooseOpening(
  BuildContext context,
  String Function() name,
  Future<String> Function()? generate,
  Future<void> Function(String) commit, {
  Listenable? changes,
  bool Function()? valid,
}) => showDialog<bool>(
  useSafeArea: false, // It fills a phone and pads itself.
  context: context,
  barrierDismissible: false,
  routeSettings: const RouteSettings(name: 'figure.opening'),
  builder: (_) => _Opening(name, generate, commit, changes, valid),
);

class _Opening extends StatefulWidget {
  final String Function() name;
  final Future<String> Function()? generate;
  final Future<void> Function(String) commit;
  final Listenable? changes;
  final bool Function()? valid;
  const _Opening(
    this.name,
    this.generate,
    this.commit,
    this.changes,
    this.valid,
  );
  @override
  State<_Opening> createState() => _OpeningState();
}

class _OpeningState extends State<_Opening> with PageOperation<_Opening> {
  final manual = PromptController(text: ''),
      generated = PromptController(text: '');
  bool? usingSoul;
  @override
  void initState() {
    super.initState();
    widget.changes?.addListener(checkOwner);
  }

  void checkOwner() {
    if (!mounted || widget.valid?.call() != false) return;
    manual.clear();
    generated.clear();
    Navigator.of(context).removeRoute(ModalRoute.of(context)!);
  }

  @override
  void dispose() {
    widget.changes?.removeListener(checkOwner);
    manual.dispose();
    generated.dispose();
    super.dispose();
  }

  static const _writing = 'Writing';
  Future<void> generate() => run(_writing, () async {
    final text = await widget.generate!();
    if (!mounted) return;
    generated.text = text;
    usingSoul = true;
  });
  @override
  Widget build(BuildContext context) {
    final field = usingSoul == true ? generated : manual;
    final count = field.text.characters.length;
    final ready =
        usingSoul != null &&
        field.text.trim().isNotEmpty &&
        count <= openingLimit;
    // A draft can take minutes and nothing else stops it, so the person can
    // leave while it is written. Saving the opening must finish first.
    final saving = busy && working != _writing;
    return PopScope(
      canPop: !saving,
      child: adaptiveDialog(
        context,
        'First message',
        SingleChildScrollView(
          padding: const EdgeInsets.symmetric(vertical: controlGap),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: fieldGap(context),
            children: [
              Text(
                'Start the conversation as ${widget.name()}. This becomes the first reply in the room.',
              ),
              identifiedControl(
                'keep.opening.manual',
                actionRow(
                  'Write it myself',
                  busy ? null : () => setState(() => usingSoul = false),
                  icon: Icons.edit_outlined,
                  detail: manual.text.isEmpty
                      ? 'Choose the voice, setting and first move.'
                      : 'Your own draft is still here.',
                  trailing: usingSoul == false ? const Icon(Icons.check) : null,
                ),
              ),
              identifiedControl(
                'keep.opening.soul',
                actionRow(
                  generated.text.isEmpty
                      ? 'Draft with Soul Engine'
                      : 'Review Soul draft',
                  busy || widget.generate == null
                      ? null
                      : () => generated.text.isEmpty
                            ? generate()
                            : setState(() => usingSoul = true),
                  icon: Icons.auto_awesome_outlined,
                  detail: widget.generate == null
                      ? 'No Soul model is selected. Choose one in Settings or in the Figure editor.'
                      : 'Review and edit before starting.',
                  trailing: usingSoul == true ? const Icon(Icons.check) : null,
                ),
              ),
              if (busy) const LinearProgressIndicator(),
              if (problem != null) problemText(context, problem!),
              if (usingSoul != null)
                identifiedControl(
                  'keep.opening.text',
                  TextField(
                    readOnly: busy,
                    key: ValueKey(
                      usingSoul == true ? 'opening-soul' : 'opening-manual',
                    ),
                    controller: field,
                    autofocus: usingSoul == false,
                    minLines: 4,
                    maxLines: 9,
                    maxLength: openingLimit,
                    maxLengthEnforcement: MaxLengthEnforcement.none,
                    style: userWriting,
                    onChanged: (_) => setState(() {}),
                    textAlignVertical: LabelledField.text,
                    decoration: const InputDecoration(
                      labelText: 'Opening message',
                      alignLabelWithHint: true,
                    ),
                  ),
                ),
              if (usingSoul != null)
                Text(
                  'Write as the Figure. Put speech in double quotes and actions in *asterisks*. Leave the next move to your partner.',
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: muted),
                ),
            ],
          ),
        ),
        [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(context),
            child: const Text('Back'),
          ),
          identifiedControl(
            'keep.opening.start',
            FilledButton(
              onPressed: busy || !ready
                  ? null
                  : () => attempt(() async {
                      await widget.commit(field.text.trim());
                      return true;
                    }),
              child: const Text('Start conversation'),
            ),
          ),
        ],
        width: 540,
        full:
            MediaQuery.sizeOf(context).width < 600 ||
            MediaQuery.sizeOf(context).height < 480,
      ),
    );
  }
}
