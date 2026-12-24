import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'conversation.dart';
import 'vault.dart';
import 'sync.dart';

// Diary/learning consent and the assigned writer are durable Figure settings,
// not this page's ownership of an inference operation. Director coverage lives
// separately per exchange/output. Editing a diary is not a chat edit; turning
// off generation must not erase diary material already eligible for Actor recall.
class DiaryPage extends StatefulWidget {
  final Conversation session;
  final Figure figure;
  final VaultSync sync;
  const DiaryPage(this.session, this.figure, this.sync, {super.key});
  @override
  State<DiaryPage> createState() => _DiaryPageState();
}

class _DiaryPageState extends State<DiaryPage> with PageOperation<DiaryPage> {
  late final entries = widget.session.vault.db.watch(
    'SELECT id,body,created FROM diaries WHERE figure=? ORDER BY created DESC',
    parameters: [widget.figure.id],
  );
  // Diary and memory have separate spending consent. Changing one switch
  // preserves the other and records the installation responsible for unattended
  // work. Manual writing requires no background enrollment.
  Future<void> configure(
    String field,
    bool enabled,
  ) => run('Saving consent', () async {
    final owner = await widget.session.writingDevice;
    await widget.session.vault.db.execute(
      'INSERT INTO writing(id,writer,diary,learn) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET writer=excluded.writer,$field=excluded.$field',
      [
        widget.figure.id,
        owner,
        field == 'diary' && enabled ? 1 : 0,
        field == 'learn' && enabled ? 1 : 0,
      ],
    );
  });

  late final settings = widget.session.writingDevice.asStream().asyncExpand(
    (device) => widget.session.vault.db.watch(
      'SELECT writer=? AS local,diary,learn FROM writing WHERE id=?',
      parameters: [device, widget.figure.id],
    ),
  );

  // Created once per page. Building them inline restarted the query on every
  // date selection and diary update.
  late final director = widget.session.vault.directorFor(widget.figure.id);
  late final coverageRows = widget.session.vault.db.watch(
    """
    WITH RECURSIVE branch(id,parent,role,created) AS (
      SELECT id,parent,role,created FROM messages WHERE id=(SELECT head FROM figures WHERE id=?)
      -- Foreign keys establish parent existence. UNION visits each parent once
      -- even if an older imported branch has a cycle.
      UNION SELECT m.id,m.parent,m.role,m.created FROM messages m JOIN branch b ON m.id=b.parent
    ), exchanges AS (
      SELECT b.id,b.created FROM branch b JOIN messages owner ON owner.id=b.parent
      WHERE b.role='assistant' AND owner.role='user'
        AND NOT EXISTS (SELECT 1 FROM omissions WHERE id IN (b.id,b.parent))
    ), outputs(output) AS (VALUES ('diary'),('learn'))
    SELECT o.output, count(x.id)-count(c.exchange) AS outstanding,
      max(CASE WHEN c.exchange IS NOT NULL THEN x.created END) AS latestTime
    FROM outputs o LEFT JOIN exchanges x ON true
    LEFT JOIN coverage c ON c.exchange=x.id AND c.output=o.output GROUP BY o.output
    ORDER BY o.output
    """,
    parameters: [widget.figure.id],
  );

  Future<void> write() async {
    setState(() => problem = null);
    try {
      final status = await widget.session.reflect(
        widget.figure.id,
        widget.sync,
      );
      if (mounted) setState(() => problem = status);
    } catch (e) {
      if (mounted) setState(() => problem = presentFailure(e));
    }
  }

  Future<void> editEntry(Map row) async {
    // An empty result is the delete action. Saving requires visible text.
    await editText<String>(
      context,
      'Edit diary entry',
      row['body'] as String,
      (v) => v.trim().isEmpty
          ? throw const FormatException(
              'An entry needs text. Use Delete entry to remove it.',
            )
          : v,
      width: 420,
      minLines: 4,
      maxLines: 10,
      extra: {'Delete entry': ''},
      commit: (body) async {
        final vault = widget.session.vault;
        if (body.isEmpty) {
          if (!await confirm(
            context,
            'Delete this diary entry?',
            action: 'Delete',
            detail:
                'This permanently deletes the entry, here and on every paired device. It cannot be undone.',
          )) {
            return false;
          }
          await vault.deleteDiaryEntry(widget.figure.id, row['id']);
          widget.session.forgetEvidence({widget.figure.id});
          return true;
        }
        final saved = await vault.db.execute(
          'UPDATE diaries SET body=? WHERE id=? AND figure=? AND body=? RETURNING id',
          [body, row['id'], widget.figure.id, row['body']],
        );
        if (saved.isEmpty) {
          throw StateError(
            'This entry changed or was deleted. Reopen it to edit.',
          );
        }
        widget.session.forgetEvidence({widget.figure.id});
        return true;
      },
    );
  }

  DateTime? selected;

  @override
  Widget build(BuildContext context) => ReadingPage(
    appBar: PageBar(
      title: Text('${widget.figure.name} · Diary'),
      actions: [
        ListenableBuilder(
          listenable: widget.session,
          builder: (_, _) {
            final busy = widget.session.writingDiary.contains(widget.figure.id);
            return actionIcon(
              busy ? 'Cancel reflection' : 'Reflect now',
              busy ? Icons.stop : Icons.edit_note,
              busy
                  ? () => widget.session.cancelReflection(widget.figure.id)
                  : write,
            );
          },
        ),
      ],
    ),
    body: watchData(entries, (rows) {
      final dates = <DateTime, List<Map>>{};
      for (final row in rows) {
        final day = DateUtils.dateOnly(
          DateTime.fromMillisecondsSinceEpoch(row['created']),
        );
        (dates[day] ??= []).add(row);
      }
      final today = DateUtils.dateOnly(DateTime.now());
      // Sync or Forget can remove the last entry on the selected day. The
      // calendar needs a selectable initial date even when its old selection has
      // disappeared.
      final day = dates.containsKey(selected)
          ? selected!
          : dates.keys.firstOrNull ?? today;
      final first = dates.keys.lastOrNull ?? today;
      final last = dates.keys.firstOrNull ?? today;
      final calendar = Card(
        child: CalendarDatePicker(
          initialDate: day,
          firstDate: DateTime(first.year, 1),
          lastDate: DateTime(max(last.year, today.year), 12, 31),
          selectableDayPredicate: (d) =>
              dates.isEmpty ? d == today : dates.containsKey(d),
          onDateChanged: (d) => setState(() => selected = d),
        ),
      );
      final entry = Card(
        child: formSection(
          [
            Text(
              MaterialLocalizations.of(context).formatFullDate(day),
              style: heading.copyWith(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
            if (dates[day] == null)
              Text(
                widget.figure.roomLabel == null
                    ? 'No diary entries yet. After a conversation, use Reflect now or enable Away-time diary.'
                    : 'No diary entries yet. After a conversation, use Reflect now.',
              ),
            for (final row in dates[day] ?? <Map>[]) ...[
              SelectableText(row['body'], style: reading),
              actionButton('Edit entry', () => editEntry(row)),
            ],
          ],
          spacing: 8,
          padding: const EdgeInsets.all(18),
        ),
      );
      return LayoutBuilder(
        builder: (_, box) => formSection(
          [
            if (box.maxWidth >= 690)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: controlGap,
                children: [
                  SizedBox(width: 340, child: calendar),
                  Expanded(child: entry),
                ],
              )
            else ...[
              calendar,
              entry,
            ],
            if (widget.figure.roomLabel == null)
              ExpansionTile(
                // Keep the vault subscription for the lifetime of this page.
                maintainState: true,
                title: explainedLabel(
                  'Automatic daily reflection',
                  'The assigned device sends completed exchanges to the Director to write diary entries or learn memories. Each reflection is a model request beyond your chat and may incur charges. Quiet hours are a preference, not a guaranteed schedule.',
                ),
                children: [
                  StreamBuilder(
                    stream: settings,
                    builder: (_, s) {
                      if (s.hasError) {
                        return problemText(context, failureText(s.error!));
                      }
                      final row = s.data?.firstOrNull;
                      return Column(
                        children: [
                          for (final (field, label) in [
                            ('diary', 'Away-time diary'),
                            ('learn', 'Proactive memories'),
                          ])
                            SwitchListTile(
                              title: Text(label),
                              subtitle: Text(
                                row?[field] == 1 && row?['local'] != 1
                                    ? 'Assigned to another device. Switch on here to take over.'
                                    : 'Prefer quiet hours on this device.',
                              ),
                              value: row?['local'] == 1 && row?[field] == 1,
                              onChanged: s.hasData && !busy
                                  ? (v) => configure(field, v)
                                  : null,
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            FutureBuilder(
              future: director,
              builder: (_, s) => s.hasError
                  ? problemText(context, failureText(s.error!))
                  : actionRow(
                      'Director model',
                      null,
                      detail: !s.hasData
                          ? 'Loading…'
                          : s.data?.model.isNotEmpty == true
                          ? s.data!.model
                          : 'Choose a Director model in Models & providers.',
                    ),
            ),
            StreamBuilder(
              stream: coverageRows,
              builder: (_, s) => Column(
                children: [
                  if (s.hasError) problemText(context, failureText(s.error!)),
                  for (final row in s.data ?? [])
                    actionRow(
                      row['output'] == 'diary'
                          ? 'Diary coverage'
                          : 'Memory coverage',
                      null,
                      detail:
                          'Last covered exchange · ${switch (row['latestTime']) {
                            final int at => MaterialLocalizations.of(context).formatShortDate(DateTime.fromMicrosecondsSinceEpoch(at)),
                            _ => 'none',
                          }}\n${row['outstanding']} outstanding',
                    ),
                ],
              ),
            ),
            if (problem case final p?)
              p is String ? SelectableText(p) : problemText(context, p),
          ],
          align: CrossAxisAlignment.stretch,
          spacing: controlGap,
          padding: box.maxWidth < 380
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 16)
              : pageInset,
          scroll: true,
        ),
      );
    }),
  );
}
