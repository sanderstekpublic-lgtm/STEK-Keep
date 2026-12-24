import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'picked_file.dart';
import 'package:material_ui/material_ui.dart';

import 'appearance.dart';
import 'keep_menu.dart';
import 'cloned_voice.dart';
import 'vault.dart';
import 'voice.dart';
import 'dart:async';

const _voices = {
  'ara': 'Friendly and warm',
  'eve': 'Lively · British',
  'leo': 'Commanding · British',
  'rex': 'Clear and assured',
  'sal': 'Even and smooth',
  'carina': 'Soft and comforting',
  'zagan': 'Dramatic',
  'helix': 'High energy',
  'orion': 'Rich narration',
  'luna': 'Gentle',
  'iris': 'Cheerful',
  'altair': 'Elegant',
  'zenith': 'Focused',
  'perseus': 'Steady and strong',
  'helios': 'Bright',
  'lux': 'Reflective',
  'kepler': 'Inventive',
  'rigel': 'Precise · Australian',
  'cosmo': 'Curious',
  'celeste': 'Reassuring',
  'ursa': 'Dependable',
  'sirius': 'Playful',
  'lumen': 'Articulate',
  'castor': 'Relaxed',
  'naksh': 'Thoughtful · Indian',
  'atlas': 'Confident',
  'aurora': 'Serene',
  'liora': 'Calm',
};
String _voiceName(String id) =>
    _voices.containsKey(id) ? id[0].toUpperCase() + id.substring(1) : id;

class FigureVoicePage extends StatefulWidget {
  final Vault vault;
  final Figure figure;
  final Voice voice;
  const FigureVoicePage(this.vault, this.figure, this.voice, {super.key});
  @override
  State<FigureVoicePage> createState() => _FigureVoiceState();
}

class _FigureVoiceState extends State<FigureVoicePage>
    with PageOperation<FigureVoicePage> {
  final phrase = TextEditingController(
    text: 'There you are. Come sit with me a while.',
  );
  VoiceSample? candidate;
  FigureVoice selected = const FigureVoice();
  bool installed = false;
  String get id => widget.figure.id;
  @override
  void initState() {
    super.initState();
    run('Opening voice', refresh);
  }

  @override
  void dispose() {
    unawaited(widget.voice.stop());
    phrase.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    selected = await FigureVoice.load(widget.vault, id, showSample: true);
    installed = await (await pocketDirectory()).exists();
  }

  Future<void> choose() async {
    final sample = await readSelection(
      (file) => VoiceSample.fromWav(file.path),
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'Wave audio',
          extensions: ['wav'],
          mimeTypes: ['audio/wav', 'audio/x-wav'],
        ),
      ],
    );
    if (sample != null) candidate = sample;
  }

  // The checks and unpacking after the last byte take a while too: that is
  // setup, not a download.
  void downloading(int received, int total) {
    final line = received == total
        ? 'Setting up Pocket TTS'
        : 'Downloading Pocket TTS · ${downloaded(received, total)}';
    if (mounted && busy && line != working) setState(() => working = line);
  }

  // The owner already holds the package: kept from an earlier setup or fetched
  // by hand. It is checked like a download before anything is unpacked.
  Future<void> importPocket() async {
    await readSelection(
      (file) => installPocketVoice(file.path),
      acceptedTypeGroups: [
        // Android's picker has no type for .bz2 and would grey the file out.
        if (!Platform.isAndroid)
          const XTypeGroup(label: 'Pocket TTS package', extensions: ['bz2']),
      ],
    );
    await refresh();
  }

  Future<void> selectSystem() async {
    final options = await widget.voice.available();
    if (!mounted) return;
    final name = await dialog<String>(
      context,
      (c) => SimpleDialog(
        title: const Text('System voice'),
        children: [
          for (final (value, label, current) in [
            ('@system', 'Automatic', selected.systemLabel == 'Automatic'),
            for (final v in options)
              (
                v['name'],
                "${v['name']} · ${v['locale']}",
                v['name'] == selected.system,
              ),
          ])
            ListTile(
              title: Text(label),
              selected: current,
              trailing: current ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(c, value),
            ),
        ],
      ),
    );
    if (name != null) await select(name);
  }

  Future<void> select(String value) async {
    await widget.voice.stop();
    await widget.vault.db.writeTransaction((tx) async {
      await tx.execute(
        "INSERT OR REPLACE INTO preferences SELECT 'voice.'||id,? FROM figures WHERE id=?",
        [value, id],
      );
      await Vault.answered(tx, 'voice.$id');
    });
    await refresh();
  }

  // The Figure owns its voice and controls. The installation owns the
  // credential, so restoring a Figure or moving it to another device can
  // require a new local credential.
  Future<void> configureCloud(SpeechService service) async {
    final google = service == SpeechService.google;
    final saved = selected.cloud?.service == service ? selected.cloud : null;
    var voice = saved?.name ?? (google ? 'en-US-Standard-C' : 'eve');
    var custom = google || !_voices.containsKey(voice);
    var language = saved?.language ?? (google ? 'en-US' : 'en');
    var speed = saved?.speed ?? 1.0, pitch = saved?.pitch ?? 0.0;
    var key = '';
    var hasKey =
        (await secure.read(key: service.credentialSlot))?.isNotEmpty == true;
    if (!mounted) return;
    String semitones(double v) =>
        '${v.round()} ${v.round().abs() == 1 ? 'semitone' : 'semitones'}';
    final opened = (voice, language, speed, pitch);
    final use = await editDraft<bool>(
      context,
      '${service.label} speech',
      changed: () =>
          key.isNotEmpty || (voice, language, speed, pitch) != opened,
      fields: (_, update, _) => [
        if (!google)
          KeepMenu(
            tooltip: 'Voice',
            icon: const SizedBox.shrink(),
            sections: [
              [
                for (final entry in _voices.entries)
                  KeepMenuAction(
                    _voiceName(entry.key),
                    Icons.record_voice_over_outlined,
                    () => update(() {
                      custom = false;
                      voice = entry.key;
                    }),
                    detail: entry.value,
                    current: entry.key == voice,
                  ),
              ],
              [
                KeepMenuAction(
                  'Custom voice',
                  Icons.edit_outlined,
                  () => update(() {
                    // The field keeps the text it opened with, so choosing
                    // this again must not empty the voice behind it.
                    if (custom) return;
                    custom = true;
                    voice = '';
                  }),
                  current: custom,
                ),
              ],
            ],
            anchor: (toggle, focus) => ListTile(
              focusNode: focus,
              title: Text(custom ? 'Custom voice' : _voiceName(voice)),
              subtitle: custom ? null : Text(_voices[voice]!),
              trailing: const Icon(Icons.expand_more),
              onTap: toggle,
            ),
          ),
        if (custom)
          KeyedSubtree(
            key: const ValueKey('customVoice'),
            child: draftField(
              'keep.voice.id',
              'Voice ID',
              voice,
              (v) => update(() => voice = v),
            ),
          ),
        draftField(
          'keep.voice.language',
          'Language',
          language,
          (v) => language = v,
        ),
        draftField(
          null,
          hasKey ? 'Replace API key' : 'API key for this device',
          key,
          (v) => key = v,
          helper: hasKey ? 'Leave blank to keep the saved key.' : null,
          secret: true,
        ),
        actionRow(
          'Speed',
          null,
          trailing: inlineChoice(
            speed,
            {.7, .75, .9, 1.0, 1.1, 1.25, 1.5, speed}.toList()..sort(),
            speedLabel,
            (v) => update(() => speed = v),
          ),
        ),
        if (google && !voice.contains('Chirp')) ...[
          Text('Pitch · ${semitones(pitch)}'),
          Slider(
            value: pitch,
            min: -20,
            max: 20,
            divisions: 40,
            semanticFormatterCallback: (v) => 'Pitch ${semitones(v)}',
            onChanged: (v) => update(() => pitch = v),
          ),
        ],
      ],
      accept: () {
        if (voice.trim().isEmpty) {
          throw const FormatException('Enter a voice ID.');
        }
        if (language.trim().isEmpty) {
          throw FormatException(
            'Enter a language, such as ${google ? 'en-US' : 'en'}.',
          );
        }
        if (!hasKey && key.trim().isEmpty) {
          throw FormatException('Enter the ${service.label} API key.');
        }
        return true;
      },
      extra: (c, update, _) => [
        if (hasKey)
          actionButton('Remove saved key', () async {
            if (!await confirm(
              c,
              'Remove the ${service.label} key from this device?',
              detail:
                  'Voices from ${service.label} stay silent on this device until you enter a key again.',
              action: 'Remove',
            )) {
              return;
            }
            try {
              await secure.delete(key: service.credentialSlot);
            } catch (e) {
              if (c.mounted) notify(c, e);
              return;
            }
            if (c.mounted) update(() => hasKey = false);
          }),
      ],
    );
    if (use != true) return;
    if (key.trim().isNotEmpty) {
      await secure.write(key: service.credentialSlot, value: key.trim());
    }
    await select(
      CloudVoice(
        service,
        voice.trim(),
        language.trim(),
        speed,
        pitch,
      ).preference,
    );
  }

  Future<void> preview(FigureVoice choice) =>
      widget.voice.readAloud(widget.vault, id, phrase.text, preview: choice);

  @override
  Widget build(BuildContext context) {
    final clip = candidate ?? selected.sample;
    final usingSample =
        selected.sample != null &&
        selected.system == null &&
        selected.cloud == null;
    final system = selected.cloud == null && !usingSample;
    final canPreview =
        selected.cloud != null || (usingSample ? installed : !Platform.isLinux);
    final previewSample = candidate != null;
    return ReadingPage(
      appBar: PageBar(
        title: Text('${widget.figure.name}’s voice'),
        actions: [
          contextHelp(
            'Voice',
            'Cloud voices send the text to the selected speech service and may incur charges. Pocket TTS runs on this device after installation. System voices depend on the installed speech engine.',
          ),
        ],
      ),
      body: ListView(
        padding: pageInset,
        children: [
          if (working != null) Text(working!, style: technical),
          if (problem != null) problemText(context, problem!),
          settingsGroup('Voice', [
            if (!Platform.isLinux)
              actionRow(
                'System',
                task('Choosing voice', selectSystem),
                detail: system ? selected.systemLabel : 'Installed voices',
                trailing: Icon(system ? Icons.check : Icons.chevron_right),
              ),
            for (final service in SpeechService.values)
              actionRow(
                service.label,
                task('Choosing voice', () => configureCloud(service)),
                detail: selected.cloud?.service == service
                    ? '${_voiceName(selected.cloud!.name)} · ${speedLabel(selected.cloud!.speed)}'
                    : 'Choose a voice',
                trailing: Icon(
                  selected.cloud?.service == service
                      ? Icons.check
                      : Icons.chevron_right,
                ),
              ),
          ]),
          settingsGroup('Local voice', [
            if (installed)
              actionRow(
                'Pocket TTS',
                task('Removing Pocket TTS', () async {
                  if (!await confirm(
                    context,
                    'Remove Pocket TTS from this device?',
                    detail: 'Saved voice samples stay in your vault.',
                    action: 'Remove',
                  )) {
                    return;
                  }
                  // A loaded engine would keep reading with the removed
                  // model for up to 90 s and hold its memory meanwhile.
                  await widget.voice.stop();
                  await PocketWorker.unloadAll();
                  await removeModel(await pocketDirectory());
                  await refresh();
                }),
                detail: 'Installed',
                trailing: const Icon(Icons.delete_outline),
              )
            else
              actionRow(
                'Pocket TTS',
                task('Setting up Pocket TTS', () async {
                  final existing = await dialog<bool>(
                    context,
                    (c) => AlertDialog(
                      title: const Text('Set up Pocket TTS'),
                      content: const Text('Local speech · 98 MB'),
                      actions: [
                        dialogButton(c, 'Cancel'),
                        dialogButton(c, 'Choose package', true),
                        FilledButton(
                          onPressed: () => Navigator.pop(c, false),
                          child: const Text('Download'),
                        ),
                      ],
                    ),
                  );
                  if (existing == true) await importPocket();
                  if (existing == false) {
                    await installPocketVoice(null, downloading);
                    await refresh();
                  }
                }),
                detail: 'Set up · 98 MB',
                trailing: const Icon(Icons.download_outlined),
              ),
            actionRow(
              candidate != null
                  ? 'New sample'
                  : selected.sample == null
                  ? 'Choose a WAV file'
                  : 'Saved sample',
              task('Opening sample', choose),
              detail: clip == null
                  ? '3–20 seconds of one voice'
                  : '${(clip.pcm.length / (2 * clip.rate)).toStringAsFixed(1)} seconds',
              trailing: Icon(
                usingSample && candidate == null
                    ? Icons.check
                    : Icons.folder_open,
              ),
            ),
          ]),
          if (clip != null)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (!usingSample || candidate != null)
                  FilledButton(
                    onPressed: task('Saving voice', () async {
                      await widget.voice.stop();
                      // The engine's voice-embedding cache and its worker's
                      // copy come from the sample being replaced.
                      await PocketWorker.unloadAll();
                      await clip.save(widget.vault, id);
                      candidate = null;
                      await refresh();
                    }),
                    child: const Text('Use sample'),
                  ),
                if (candidate != null)
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => setState(() => candidate = null),
                    child: const Text('Discard'),
                  )
                else if (selected.sample != null)
                  TextButton(
                    onPressed: task('Removing sample', () async {
                      if (!await confirm(
                        context,
                        'Remove saved sample?',
                        action: 'Remove',
                        detail:
                            'This permanently deletes the sample${widget.figure.roomLabel == null ? ' and its copies in this Figure’s What If rooms' : ''}, here and on every paired device. It cannot be undone.',
                      )) {
                        return;
                      }
                      await widget.voice.stop();
                      // Deleted means deleted: nothing the engine derived
                      // from the sample stays loaded.
                      await PocketWorker.unloadAll();
                      for (final row in await widget.vault.db.getAll(
                        "SELECT id FROM assets WHERE figure=? AND kind='voice sample'",
                        [id],
                      )) {
                        await widget.vault.deleteAsset(id, row['id']);
                      }
                      await refresh();
                    }),
                    child: const Text('Remove sample'),
                  ),
              ],
            ),
          const SizedBox(height: 16),
          TextField(
            controller: phrase,
            minLines: 1,
            maxLines: 3,
            textAlignVertical: LabelledField.text,
            decoration: const InputDecoration(labelText: 'Preview line'),
          ),
          const SizedBox(height: controlGap),
          Wrap(
            spacing: wrapGap,
            runSpacing: wrapGap,
            children: [
              FilledButton(
                onPressed: !(previewSample ? installed : canPreview)
                    ? null
                    : task('Speaking preview', () async {
                        if (phrase.text.trim().isEmpty) {
                          throw const FormatException('Enter a preview line.');
                        }
                        await preview(
                          previewSample ? FigureVoice(sample: clip) : selected,
                        );
                      }),
                child: Text(previewSample ? 'Preview sample' : 'Preview voice'),
              ),
              ValueListenableBuilder(
                valueListenable: widget.voice.active,
                builder: (_, active, _) => active
                    ? TextButton(
                        onPressed: widget.voice.stop,
                        child: const Text('Stop'),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
