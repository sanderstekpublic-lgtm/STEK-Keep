part of 'conversation.dart';

typedef LearnedMemory = ({
  String body,
  String kind,
  String horizon,
  List<String> sources,
  int? learnedAt,
  String? eventDate,
});
typedef ReflectionOutput = ({String? diary, List<LearnedMemory> memories});

String _memoryLabel(String field, String raw, Map<String, String> choices) {
  final normalized = raw.trim().toLowerCase();
  return choices.keys.firstWhere(
    (key) => key.toLowerCase() == normalized,
    orElse: () => throw FormatException('Invalid Director memory $field.'),
  );
}

// Only accept a single, fully specified calendar date literally supported
// by the cited text. Relative times and ambiguous numeric dates stay unknown.
final _calendarDate = RegExp(r'\b(\d{4})-(\d\d)-(\d\d)\b');
final _englishDate = RegExp(
  r'\b(?:(\d{1,2})(?:st|nd|rd|th)? +)?(January|February|March|April|May|June|July|August|September|October|November|December)(?: +(\d{1,2})(?:st|nd|rd|th)?)?,? +(\d{4})\b',
  caseSensitive: false,
);
String? _eventDate(Object? date, List<Message> cited) {
  if (date is! String ||
      date.length != 10 ||
      date.startsWith('0000') ||
      !_calendarDate.hasMatch(date)) {
    return null;
  }
  final day = DateTime.tryParse('${date}T00:00:00Z');
  if (day == null || !day.toIso8601String().startsWith(date)) return null;
  const months = [
    'jan',
    'feb',
    'mar',
    'apr',
    'may',
    'jun',
    'jul',
    'aug',
    'sep',
    'oct',
    'nov',
    'dec',
  ];
  for (final m in cited) {
    final text = m.publicText;
    if (_calendarDate.allMatches(text).any((hit) => hit[0] == date)) {
      return date;
    }
    for (final hit in _englishDate.allMatches(text)) {
      if ((hit[1] == null) == (hit[3] == null)) continue;
      if (int.parse(hit[4]!) == day.year &&
          int.parse((hit[1] ?? hit[3])!) == day.day &&
          months[day.month - 1] == hit[2]!.substring(0, 3).toLowerCase()) {
        return date;
      }
    }
  }
  return null;
}

LearnedMemory _readMemory(Object? value, List<Message> source) {
  if (value case {
    'body': String body,
    'kind': String kind,
    'horizon': String horizon,
    'sources': List refs,
  } when body.trim().isNotEmpty) {
    if (refs.isEmpty ||
        refs.any((n) => n is! int || n < 1 || n > source.length)) {
      throw const FormatException(
        'Each memory must cite valid message numbers.',
      );
    }
    final positions = refs.cast<int>().toSet().toList()..sort();
    final cited = [for (final n in positions) source[n - 1]];
    return (
      body: body.trim(),
      sources: [for (final m in cited) m.id],
      learnedAt: cited.last.created > 0 ? cited.last.created : null,
      eventDate: _eventDate(value['eventDate'], cited),
      kind: _memoryLabel('kind', kind, Memory.directorKinds),
      horizon: _memoryLabel('horizon', horizon, Memory.horizons),
    );
  }
  throw const FormatException(
    'Each Director memory needs text, a kind, a horizon and sources.',
  );
}

String _definitions(Map<String, String> labels) =>
    labels.entries.map((e) => '${e.key}: ${e.value}').join('\n');

// Equal endpoints remove the preference for a time of day; a window may span
// midnight. Shared by away-time writing and the room's thought bubbles.
bool inQuietHours(DateTime time, int start, int end) {
  final minute = time.hour * 60 + time.minute;
  return start == end ||
      (start < end
          ? minute >= start && minute < end
          : minute >= start || minute < end);
}

ReflectionOutput decodeReflection(
  String text,
  List<String> fields, {
  List<Message> source = const [],
}) {
  const fence = '```';
  // Some endpoints wrap their complete JSON object in a single Markdown fence.
  // Strip only that envelope. Any trailing commentary or partial JSON still fails.
  final lines = text.trim().split('\n');
  if (lines.length > 2 &&
      {fence, '${fence}json'}.contains(lines.first.trimRight()) &&
      lines.last == fence) {
    text = lines.sublist(1, lines.length - 1).join('\n');
  }
  final Object? data;
  try {
    data = jsonDecode(text);
  } on FormatException {
    // The parser's own error quotes the private answer.
    throw const FormatException(
      'The Director did not answer in the requested format. Nothing was saved. See Last Request.',
    );
  }
  if (data is! Map ||
      data.length != fields.length ||
      !fields.every(data.containsKey)) {
    throw const FormatException(
      'The Director response must contain exactly the requested outputs.',
    );
  }
  final diary = data['diary'], learn = data['learn'];
  if (fields.contains('diary') && (diary is! String || diary.trim().isEmpty)) {
    throw const FormatException(
      'The Director returned an empty or invalid diary.',
    );
  }
  if (fields.contains('learn') && learn is! List) {
    throw const FormatException('Expected an array of Director memories.');
  }
  return (
    diary: diary as String?,
    memories: [
      for (final item in learn as List? ?? const []) _readMemory(item, source),
    ],
  );
}

const _nothingOwed = 'No outstanding exchanges.';

// The Actor and Director share account admission and evidence collection.
// Only the Director's transaction is allowed to advance reflection coverage.
// Director is a separate at-rest interpretation of completed exchanges, not
// hidden work embedded in an Actor answer. Per-output coverage is the durable
// schedule: diary and learning can be enabled independently and may owe different
// portions of the same history. A daily 'last run' flag cannot encode those gaps.
// Automatic work is intentionally opportunistic while Keep is open/resumed; do
// not quietly introduce a requirement to wake a terminated app or spend at an
// exact hour. See DISPOSITION.md.
extension DailyReflection on Conversation {
  // Resume and the foreground timer can request away writing together. Share the
  // entire pass, including its per-Figure spending decisions, and release it
  // after failure so a later wake can retry.
  Future<void> runAwayWriting(VaultSync sync, {DateTime? now}) =>
      _away ??= drained(() => _writeWhenAway(sync, now ?? DateTime.now()))
          .whenComplete(() {
            _away = null;
          });
  Future<void> _writeWhenAway(VaultSync sync, DateTime now) async {
    final device = await writingDevice;
    final day = now.toIso8601String().split('T').first;
    final rows = await vault.db.getAll(
      "SELECT w.*,m.id AS head,m.created FROM writing w JOIN figures f ON f.id=w.id JOIN messages m ON m.id=f.head WHERE w.writer=? AND f.scenarioTitle IS NULL AND m.role='assistant' AND (w.diary=1 OR w.learn=1) AND NOT EXISTS (SELECT 1 FROM coverage c WHERE c.figure=w.id AND c.day=?)",
      [device, day],
    );
    // A vault with no eligible writer needs no quiet-hours lookup on each wake.
    if (rows.isEmpty) return;
    final prefs = {
      for (final r in await vault.db.getAll(
        "SELECT key,value FROM preferences WHERE key IN ('room.option.quietStart','room.option.quietEnd')",
      ))
        r['key']: int.tryParse(r['value']),
    };
    final start = prefs['room.option.quietStart'] ?? 1320,
        end = prefs['room.option.quietEnd'] ?? 480;
    // Prefer the quiet window and catch up only on material already idle
    // when the last window opened (including windows spanning midnight).
    final quiet = inQuietHours(now, start, end);
    var lastQuiet = DateTime(now.year, now.month, now.day, 0, start);
    if (now.isBefore(lastQuiet)) {
      lastQuiet = DateTime(now.year, now.month, now.day - 1, 0, start);
    }
    Object? failure;
    for (final row in rows) {
      final id = row['id'] as String,
          last = DateTime.fromMicrosecondsSinceEpoch(row['created']);
      if (pendingReplies.isNotEmpty ||
          now.difference(last) < const Duration(minutes: 10) ||
          (!quiet && last.isAfter(lastQuiet)) ||
          now.isBefore(_retryAfter[id] ?? DateTime(0)) ||
          (await vault.directorFor(id)).model.isEmpty) {
        continue;
      }
      try {
        final outcome = await reflect(
          id,
          sync,
          scheduledHead: row['head'] as String,
        );
        // A Figure covered on an earlier day has no row for today, so the
        // query above selects it on every wake. Finding out that it owes
        // nothing reads its whole history.
        if (outcome == _nothingOwed) {
          _retryAfter[id] = now.add(const Duration(hours: 1));
        } else {
          _retryAfter.remove(id);
        }
      } catch (e) {
        // The same exchanges tend to fail the same way, and an answer Keep
        // cannot use is charged too. Each failed request in a row doubles the
        // wait, up to 16 hours. A failure before any request stays at one.
        final failed = evidence.reversed
            .where((r) => r.figure == id && r.operation == 'Daily reflection')
            .takeWhile((r) => r.error != null)
            .length;
        _retryAfter[id] = now.add(
          Duration(hours: 1 << min(4, max(0, failed - 1))),
        );
        failure ??= e;
      }
    }
    if (failure != null) throw failure;
  }

  void cancelReflection(String id) => _reflections[id]?.cancel();

  Future<String> reflect(
    String id,
    VaultSync sync, {
    String? scheduledHead,
    bool memoryOnly = false,
  }) => drained(() async {
    final automatic = scheduledHead != null;
    if (_reflections.containsKey(id)) return 'Reflection is already running.';
    final flight = _reflections[id] = _Flight(
      automatic ? Priority.maintenance : Priority.requested,
    );
    _reflectionChanged();
    String? lease;
    try {
      final f = await vault.figure(id);
      // An earlier Figure may have occupied the writer for minutes. A new
      // branch has not qualified for the previous head's idle window.
      if (automatic && f.head != scheduledHead) return 'Conversation changed.';
      final route = await vault.directorFor(id);
      if (route.model.isEmpty) {
        if (automatic) return 'No Director selected.';
        throw StateError('Choose a Director model in Models & providers.');
      }
      final settings = await vault.db.getOptional(
        'SELECT * FROM writing WHERE id=?',
        [id],
      );
      final device = await writingDevice;
      if (automatic && settings?['writer'] != device) {
        return 'Assigned to another device.';
      }
      // The two switches are consent for automatic writing. Reflect now is a
      // request for a diary entry whatever they say.
      final diary = !memoryOnly && (!automatic || settings?['diary'] == 1);
      final learn = memoryOnly || settings?['learn'] == 1;
      final history = await includedHistory(
        vault,
        id,
        await vault.history(id, f.head),
      );
      final done = {
        for (final r in await vault.db.getAll(
          'SELECT id FROM coverage WHERE figure=?',
          [id],
        ))
          r['id'],
      };
      final day = DateTime.now().toIso8601String().split('T').first;
      final pairs = [
        for (var i = 1; i < history.length; i++)
          if (history[i].role == 'assistant' &&
              history[i - 1].role == 'user' &&
              history[i].parent == history[i - 1].id)
            (
              owner: history[i - 1],
              reply: history[i],
              owed: [
                if (diary && !done.contains('${history[i].id}-diary')) 'diary',
                if (learn && !done.contains('${history[i].id}-learn')) 'learn',
              ],
            ),
      ];
      // A single head or daily timestamp cannot say which output saw which
      // exchange. Start at the oldest outstanding gap and keep the requested output
      // set constant for the whole call. An empty memories array can still
      // account for those source IDs.
      final start = pairs.indexWhere((p) => p.owed.isNotEmpty);
      if (start < 0) return _nothingOwed;
      final outputs = pairs[start].owed;
      final group = pairs
          .skip(start)
          .takeWhile((p) => listEquals(p.owed, outputs));
      final documents = await vault.attachmentContextFor(f, [
        for (final p in group) ...[p.owner, p.reply],
      ]);
      final account = await ProviderAccount.forRoute(route);
      final limit = account.capacity(route) - route.budget;
      // Fitting counts bytes/3. A host that refused an earlier reflection for
      // its context counts more; without this the retry sends the same size
      // and is refused again. A refused request was fitted close to [limit],
      // so that is the size it is compared at.
      final scale = actorScale(
        evidence.reversed,
        account.config.id,
        route.model,
        limit,
        operation: 'Daily reflection',
      );
      int counted(int estimate) => (estimate * scale).ceil();
      final identity = figureIdentity(f, actor: false);
      final directive = [
        'Reflect privately on the supplied exchanges. Return one JSON object with this exact shape: '
            '${jsonEncode({
              if (outputs.contains('diary')) 'diary': 'your entry',
              if (outputs.contains('learn')) 'learn': [
                  {
                    'body': 'short attributed memory',
                    'kind': 'one kind',
                    'horizon': 'one horizon',
                    'sources': [1],
                    'eventDate': null,
                  },
                ],
            })}.',
        if (outputs.contains('diary'))
          'diary: a nonempty first-person diary entry. Distinguish impressions from events.',
        if (outputs.contains('learn'))
          'learn: Return [] when nothing merits remembering. '
              'Prioritize explicit requests to remember concrete details and corrections. '
              'Keep each fact separate. A guess, tease or prediction does not establish someone’s actions, motives or habits. '
              'Resolve first person to the speaker of each cited line. A question alone makes no claim to correct. '
              'In sources list only the numbered messages that establish each memory, as integers. '
              'Use eventDate for the event’s full explicit date (YYYY-MM-DD) or null. Never infer dates. '
              'In the transcript "${f.name}:" marks the Figure and "${partnerLabel(f)}:" marks the user. '
              'Refer to them in memories as ${f.name} and ${f.userName.isEmpty ? "the user" : f.userName}, respectively. '
              'Use one exact label from each list. Classify the substance of the memory, not the act of telling it.\n'
              'Kind - what is being remembered?\n${_definitions(Memory.directorKinds)}\n'
              'Horizon - how long will it matter in conversation? Judge the current relevance, '
              'independently of kind, emotional intensity or permanence of the event.\n${_definitions(Memory.horizons)}',
      ].join('\n\n');
      final exchanges = <String>[];
      final passages = <String>[];
      final citedMessages = <Message>[];
      var used = estimateTokens(_sourcePrompt(identity, '', directive));
      for (final pair in group) {
        final turns = [pair.owner, pair.reply];
        final passage = [
          for (final (i, m) in turns.indexed)
            '${learn ? "[${citedMessages.length + i + 1}] " : ""}${attributedText(f, [m], documents: documents)}',
        ].join('\n\n');
        final cost =
            (utf8Length(passage + (passages.isEmpty ? '' : '\n\n')) / 3).ceil();
        if (counted(used + cost) > limit) {
          if (citedMessages.isEmpty) {
            throw StateError(
              'The oldest outstanding exchange needs about ${grouped(counted(used + cost))} input tokens. The Director model allows ${grouped(limit)} after reserving ${grouped(route.budget)} for its output. Raise Context or lower Output budget in the Director model settings.',
            );
          }
          break;
        }
        passages.add(passage);
        citedMessages.addAll(turns);
        exchanges.add(pair.reply.id);
        used += cost;
      }
      lease = await sync.writingLease(id);
      if (lease == null) return 'Another device is reflecting.';
      final deadline = DateTime.now().add(const Duration(minutes: 9));
      final ids = jsonEncode([for (final m in citedMessages) m.id]),
          exchangeIds = jsonEncode(exchanges),
          outputNames = jsonEncode(outputs);
      Future<void> check(SqliteReadContext tx) async {
        if (flight.cancelled ||
            lease != 'local' && !DateTime.now().isBefore(deadline)) {
          throw StateError('Reflection cancelled or reservation expired.');
        }
        // The cited exchanges stay valid while the selected branch only
        // grows: a message sent from the room during the Director request
        // keeps the reflected head as an ancestor. A branch switch or an
        // erase does not. Omissions and coverage are checked below.
        final live = await tx.getOptional(
          '''WITH RECURSIVE path(id) AS (
               SELECT head FROM figures WHERE id=?1
               UNION SELECT m.parent FROM messages m JOIN path p ON m.id=p.id
               WHERE m.figure=?1 AND m.parent IS NOT NULL AND p.id IS NOT ?2
             )
             SELECT EXISTS(SELECT 1 FROM path WHERE id=?2) AS reflected,w.*
             FROM figures f LEFT JOIN writing w ON w.id=f.id WHERE f.id=?1''',
          [id, f.head],
        );
        if (live?['reflected'] != 1 ||
            (automatic &&
                (live?['writer'] != device ||
                    outputs.any((o) => live?[o] != 1)))) {
          throw StateError('The branch or writing assignment changed.');
        }
        if (await tx.getOptional(
              '''SELECT 1 FROM omissions WHERE figure=? AND id IN (SELECT value FROM json_each(?))
             UNION ALL
             SELECT 1 FROM coverage WHERE figure=? AND ((exchange IN (SELECT value FROM json_each(?))
               AND output IN (SELECT value FROM json_each(?))) OR (? AND day=?)) LIMIT 1''',
              [id, ids, id, exchangeIds, outputNames, automatic ? 1 : 0, day],
            ) !=
            null) {
          throw StateError('The selected sources or their coverage changed.');
        }
      }

      final result = await infer(
        f,
        'Daily reflection',
        _sourcePrompt(identity, passages.join('\n\n'), directive),
        // The quoted exchanges are stable across diary and memory requests.
        // Only the Director task following the quotes may change independently.
        sourceBoundary: 1,
        account: account,
        selected: route,
        // A queue wait can outlive the selected branch or the hosted lease.
        beforeDispatch: () => check(vault.db),
        inputTokens: used,
      );
      try {
        // Earlier away-time writing recorded a day before inference succeeded.
        // Parse, revalidate ownership and branch, then commit the output and
        // its coverage in one SQLite transaction. Losing a lease or cancelling
        // leaves that interval available.
        final output = decodeReflection(
          result.visible!,
          outputs,
          source: citedMessages,
        );
        await vault.db.writeTransaction((tx) async {
          await check(tx);
          if (output.diary != null) {
            await tx.execute(
              'INSERT INTO diaries(id,figure,body,created,sources) VALUES(?,?,?,?,?)',
              [
                randomId(),
                id,
                output.diary,
                DateTime.now().millisecondsSinceEpoch,
                ids,
              ],
            );
          }
          // Classification never changes existing memories or owner pins.
          for (final memory in output.memories) {
            await tx.execute(
              "INSERT INTO memories(id,figure,kind,body,horizon,pinned,sources,learnedAt,eventDate) VALUES(?,?,?,?,?,0,?,?,?)",
              [
                randomId(),
                id,
                memory.kind,
                memory.body,
                memory.horizon,
                jsonEncode(memory.sources),
                memory.learnedAt,
                memory.eventDate,
              ],
            );
          }
          await tx.execute(
            '''INSERT INTO coverage(id,figure,exchange,output,day)
               SELECT e.value||'-'||o.value,?,e.value,o.value,?
               FROM json_each(?) e CROSS JOIN json_each(?) o''',
            [id, day, exchangeIds, outputNames],
          );
        });
      } catch (e) {
        result.error = e.toString();
        rethrow;
      }
      // A context limit can split one owed group across requests. Report
      // remaining work from the number actually committed, including later
      // groups with different requested outputs.
      final more = pairs
          .skip(start + exchanges.length)
          .any((p) => p.owed.isNotEmpty);
      return 'Reflected on ${exchanges.length} ${exchanges.length == 1 ? "exchange" : "exchanges"}. ${more ? "More exchanges remain." : "Up to date."}';
    } catch (_) {
      // The closed connection reports a transport error that names the
      // provider's address. This still throws, so an automatic run waits
      // before it asks again.
      if (flight.cancelled) {
        throw StateError('Reflection cancelled. Nothing was saved.');
      }
      rethrow;
    } finally {
      try {
        if (lease != null && lease != 'local') {
          await sync.writingLease(id, release: lease);
        }
      } finally {
        _reflections.remove(id);
        _reflectionChanged();
      }
    }
  });
}
