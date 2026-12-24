import 'package:file_selector/file_selector.dart';
import 'picked_file.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sqlite_async/sqlite_async.dart';
import 'appearance.dart';
import 'figure_file.dart';
import 'vault.dart';
import 'conversation.dart';
import 'opening.dart';
import 'recollection.dart' show savedReplyLanguage;
import 'soul_engine.dart' show draftOpening;

// Name collision is a review decision, not identity matching. A Figure's
// display name is not its primary key. Import creates a separate Figure with
// new IDs and the displayed content; a peer can add a namesake between preview
// and Save, so the transaction checks again instead of overwriting the peer.
class ImportFigurePage extends StatefulWidget {
  final Vault vault;
  final Conversation session;
  const ImportFigurePage(this.vault, this.session, {super.key});
  @override
  State<ImportFigurePage> createState() => _ImportFigurePageState();
}

Future<bool> _taken(SqliteReadContext db, String name) async =>
    await db.getOptional(
      'SELECT id FROM figures WHERE name=? COLLATE NOCASE LIMIT 1',
      [name],
    ) !=
    null;

class _ImportFigurePageState extends State<ImportFigurePage>
    with PageOperation<ImportFigurePage> {
  String? fileName;
  EditableFigure? figure;
  bool collision = false;

  Future<void> pick() => run('Reading the selected export…', () async {
    final card = await readSelection(
      (picked) {
        // Only a chosen file replaces the shown Figure. A cancelled picker
        // keeps it.
        if (mounted) {
          setState(() {
            fileName = picked.name;
            figure = null;
            collision = false;
          });
        }
        return EditableFigure.read(picked.path);
      },
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'Keep Figure ZIP',
          extensions: ['zip'],
          mimeTypes: ['application/zip', 'application/x-zip-compressed'],
        ),
      ],
    );
    if (!mounted || card == null) return;
    final matches = await _taken(widget.vault.db, card.name);
    if (!mounted) return;
    figure = card;
    collision = matches;
  });

  Future<String> availableName(SqliteReadContext db, String original) async {
    if (!collision && await _taken(db, original)) {
      collision = true;
      throw StateError(
        'A Figure with this name was just added. You can import a separate copy.',
      );
    }
    if (!collision) return original;
    var n = 1;
    while (true) {
      final name = n == 1 ? '$original (copy)' : '$original (copy $n)';
      if (!await _taken(db, name)) return name;
      n++;
    }
  }

  Future<void> save() => run('Importing', () async {
    final card = figure!, vault = widget.vault;
    var name = await availableName(vault.db, card.name);
    // Never dispatch to a model or endpoint supplied by an imported card.
    final route = await vault.modelFor(ModelRole.soul, everyFigureId);
    if (!mounted) return;
    String? id;
    final saved = await chooseOpening(
      context,
      () => name,
      route.model.isEmpty
          ? null
          : () async {
              final profile = await vault.sharedProfile();
              final draft = Figure.fromRow({
                ...card.fields,
                'id': randomId(),
                'name': name,
                'userName': profile?['name'] ?? '',
                'userSex': profile?['userSex'] ?? '',
                'about': profile?['about'] ?? '',
              });
              return draftOpening(
                widget.session,
                draft,
                route,
                await savedReplyLanguage(vault),
                null,
              );
            },
      (opening) async {
        id = await vault.db.writeTransaction((tx) async {
          if (await _taken(tx, name)) {
            collision = true;
            name = await availableName(tx, card.name);
            throw StateError(
              'That name is taken. Review your text and press Start conversation again to import as “$name”.',
            );
          }
          final inserted = await card.insert(tx, name);
          await Vault.insertOpening(tx, inserted, opening);
          return inserted;
        });
      },
    );
    if (mounted && saved == true) Navigator.pop(context, id);
  });

  @override
  Widget build(BuildContext context) {
    final f = figure;
    return PopScope(
      canPop: !busy,
      child: ReadingPage(
        appBar: PageBar(title: const Text('Import Figure')),
        body: ListView(
          padding: pageInset,
          children: [
            if (fileName != null) Text(fileName!, style: technical),
            if (busy) ...[
              const SizedBox(height: 12),
              const LinearProgressIndicator(),
              if (fileName != null) Text(working!),
            ],
            if (f == null && !busy) ...[
              const Text('Choose a Keep Figure ZIP.'),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: actionButton(
                  'Choose file',
                  pick,
                  button: FilledButton.icon,
                  icon: Icons.folder_open,
                ),
              ),
            ],
            if (f != null) ...[
              if (f.assets.where((a) => a.portrait).firstOrNull
                  case final photo?)
                SizedBox(
                  height: 144,
                  child: Image.memory(
                    photo.bytes,
                    fit: BoxFit.contain,
                    cacheHeight: 288,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.broken_image_outlined),
                  ),
                ),
              const SizedBox(height: 12),
              Text(f.name, style: heading.copyWith(fontSize: 24)),
              if (f.soul.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(f.soul),
                ),
              if (f.assets.isNotEmpty)
                ExpansionTile(
                  title: Text('Included files (${f.assets.length})'),
                  children: [
                    for (final asset in f.assets) actionRow(asset.name, null),
                  ],
                ),
              // The models come along and Keep uses them, so they show here.
              for (final role in ModelRole.values)
                if (f.models[role.card] case final model?)
                  Text('${role.label} model from this card: ${model.model}'),
              const SizedBox(height: controlGap),
              const Text(
                'Choose the first message before importing. Optional generation uses your default Soul model.',
              ),
              if (collision) ...[
                const SizedBox(height: controlGap),
                const Text(
                  'A Figure with this name already exists. Import a separate copy or go back to keep the existing Figure.',
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: controlGap,
                runSpacing: wrapGap,
                children: [
                  actionButton(
                    collision ? 'Import separate copy' : 'Import and open',
                    busy ? null : save,
                    button: FilledButton.icon,
                  ),
                  actionButton('Choose another file', busy ? null : pick),
                ],
              ),
            ],
            if (problem != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: problemText(context, problem!),
              ),
          ],
        ),
      ),
    );
  }
}
