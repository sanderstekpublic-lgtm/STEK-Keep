import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'conversation.dart';
import 'host_health.dart';
import 'providers.dart';
import 'model_label.dart';
import 'vault.dart';

Future<void> manageRoute(
  BuildContext context,
  Vault vault,
  ProviderAccount account,
  String model,
) => dialog<void>(
  edge: true,
  context,
  (_) => HostControls(vault, account: account, model: model),
);

Future<void> manageHealth(BuildContext context, Vault vault) =>
    dialog<void>(context, edge: true, (_) => HostControls(vault));

Future<void> chooseBlock(BuildContext context, Vault vault, HostKey key) async {
  final choice = await dialog<HostKey>(
    context,
    (ctx) => SimpleDialog(
      title: Text('Block ${key.host}'),
      children: [
        for (final (label, scope) in [
          ('Only ${key.model} on ${key.account}', key),
          (
            'All models on ${key.account}',
            (account: key.account, model: '', host: key.host),
          ),
          (
            'Everywhere in this vault',
            (account: '', model: '', host: key.host),
          ),
        ])
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, scope),
            child: Text(label),
          ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  if (choice != null) await blockHost(vault.db, choice);
}

class HostControls extends StatefulWidget {
  final Vault vault;
  final ProviderAccount? account;
  final String? model;
  const HostControls(this.vault, {this.account, this.model, super.key});
  @override
  State<HostControls> createState() => _ControlsState();
}

class _ControlsState extends State<HostControls>
    with PageOperation<HostControls> {
  late final db = widget.vault.db;
  late final data = (HostRules.read(db), limits(db), samples()).wait;
  HostRules? updated;
  List<Map>? measured;
  String filter = '';
  String? wait, pace, throughput;
  int? strikes, hours;
  int revision = 0;

  /// Host reliability has no account and shows no measurements.
  Future<List<Map>> samples() async {
    final account = widget.account;
    if (account == null) return const [];
    return db.getAll(
      'SELECT * FROM ($hostSummary) WHERE account=? AND model=?',
      [account.config.id, widget.model],
    );
  }

  Future<void> change(Future<void> Function() operation) async {
    await operation();
    // Unblock also clears the host's points, so its row changes too.
    final (rules, rows) = await (HostRules.read(db), samples()).wait;
    if (mounted) {
      setState(() {
        updated = rules;
        measured = rows;
      });
    }
  }

  Widget hostList(
    HostRules rules,
    ProviderAccount account,
    String model,
    List<Map> samples,
  ) {
    final route = rules.route(account, model);
    return ListView(
      children: [
        Text(model, style: heading),
        Text(account.config.name),
        const SizedBox(height: 12),
        Text(route.description, style: const TextStyle(color: supportingText)),
        if (account.config.router) ...[
          const SizedBox(height: 8),
          const Text(
            'Automatic favors reliable, responsive hosts. Recent replies carry more weight than benchmarks.',
          ),
          if (account.config.nanoGpt)
            const Text('NanoGPT bills host selection as pay-as-you-go.'),
          actionRow(
            'Automatic',
            task(
              'Automatic',
              () => change(() => pinHost(db, account.config.id, model, null)),
            ),
            trailing: route.pin == null
                ? const Icon(Icons.check, semanticLabel: 'Selected')
                : null,
          ),
        ],
        for (final tag in route.tags)
          Builder(
            builder: (_) {
              final key = route.key(tag);
              final blocked = rules.blocked(key);
              final sample = samples
                  .where((r) => r['host'] == key.host)
                  .firstOrNull;
              return Card(
                color: control,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$tag · ${hostStatus(blocked, sample)}',
                        style: heading,
                      ),
                      if (sample case final row?)
                        Text(observed(row), style: technical),
                      if (blocked != null) Text(blockNote(blocked)),
                      Wrap(
                        children: [
                          if (account.config.router && blocked == null)
                            actionButton(
                              route.pin == tag ? 'Pinned' : 'Pin host',
                              route.pin == tag
                                  ? null
                                  : task(
                                      'Pin host',
                                      () => change(
                                        () => pinHost(
                                          db,
                                          key.account,
                                          model,
                                          tag,
                                        ),
                                      ),
                                    ),
                              icon: Icons.push_pin_outlined,
                            ),
                          if (blocked == null)
                            actionButton(
                              'Block host',
                              task(
                                'Block',
                                () => change(
                                  () => chooseBlock(context, widget.vault, key),
                                ),
                              ),
                              icon: Icons.block,
                            )
                          else
                            actionButton(
                              'Unblock',
                              task(
                                'Unblock',
                                () =>
                                    change(() => unblockHost(db, blocked.key)),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        if (route.tags.isEmpty)
          const Text('Review the provider file and account restrictions.'),
        const SizedBox(height: Space.m),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: actionButton(
            'Host reliability',
            task(
              'Reliability',
              () => change(() => manageHealth(context, widget.vault)),
            ),
            button: OutlinedButton.icon,
          ),
        ),
        const SizedBox(height: Space.m),
        const Text(
          'Changes apply immediately to this model across roles in this vault.',
          style: TextStyle(color: muted),
        ),
      ],
    );
  }

  Widget settings(HostRules rules, HostLimits value) {
    final profile = speedPresets.entries
        .where(
          (e) =>
              '${e.value.wait}' == (wait ?? '${value.wait}') &&
              '${e.value.pace}' == (pace ?? '${value.pace}') &&
              '${e.value.throughput}' == (throughput ?? '${value.throughput}'),
        )
        .firstOrNull
        ?.key;
    final list = rules.blocks.values.where(
      (b) => [
        b.key.host,
        b.key.account,
        b.key.model,
        b.reason,
      ].join(' ').toLowerCase().contains(filter),
    );
    return ListView(
      children: [
        const Text(
          'Last 20 scored attempts within 30 days. One point lowers priority. Two pause this route for 15 minutes, three for an hour and four for six hours. Your point limit takes precedence. Manual blocks stay until removed.',
        ),
        const SizedBox(height: 16),
        optionField(
          'Performance',
          profile ?? 'Custom',
          [...speedPresets.keys, if (profile == null) 'Custom'],
          (name) {
            final preset = speedPresets[name];
            if (preset != null) {
              setState(() {
                wait = '${preset.wait}';
                pace = '${preset.pace}';
                throughput = '${preset.throughput}';
                revision++;
              });
            }
          },
        ),
        const SizedBox(height: 12),
        KeyedSubtree(
          key: const ValueKey('duration'),
          child: optionField(
            'Automatic block duration',
            '${hours ?? value.hours}',
            const ['1', '24', '168', '0'],
            (v) => setState(() => hours = int.parse(v)),
            display: (v) => const {
              '1': '1 hour',
              '24': '24 hours',
              '168': '7 days',
              '0': 'Until I unblock',
            }[v]!,
          ),
        ),
        const SizedBox(height: 12),
        optionField(
          'Points before blocking',
          '${strikes ?? value.strikes}',
          const ['1', '2', '3', '4', '5'],
          (v) => setState(() => strikes = int.parse(v)),
        ),
        const SizedBox(height: 12),
        TextFormField(
          key: ValueKey(('wait', revision)),
          initialValue: wait ?? '${value.wait}',
          keyboardType: TextInputType.number,
          textAlignVertical: LabelledField.text,
          decoration: const InputDecoration(
            labelText: 'Longest wait for text, in seconds',
          ),
          onChanged: (v) => setState(() => wait = v),
        ),
        const SizedBox(height: 12),
        TextFormField(
          key: ValueKey(('pace', revision)),
          initialValue: pace ?? '${value.pace}',
          keyboardType: TextInputType.number,
          textAlignVertical: LabelledField.text,
          decoration: const InputDecoration(
            labelText: 'Slowest readable text, in tokens per second',
          ),
          onChanged: (v) => setState(() => pace = v),
        ),
        const SizedBox(height: 12),
        TextFormField(
          key: ValueKey(('throughput', revision)),
          initialValue: throughput ?? '${value.throughput}',
          keyboardType: TextInputType.number,
          textAlignVertical: LabelledField.text,
          decoration: const InputDecoration(
            labelText: 'Slowest effective speed, in tokens per minute',
          ),
          onChanged: (v) => setState(() => throughput = v),
        ),
        const SizedBox(height: 8),
        const Text(
          'Host timing starts at dispatch. Stream pace needs 50 readable tokens. Effective speed includes the wait for text across up to five replies, at least three and 500 tokens. Changes affect new measurements.',
          style: TextStyle(color: muted),
        ),
        const Divider(height: 32),
        Text('Blocked hosts · ${rules.blocks.length}', style: heading),
        if (rules.blocks.isNotEmpty) ...[
          TextField(
            decoration: searchDecoration('Search blocked hosts'),
            onChanged: (v) => setState(() => filter = v.trim().toLowerCase()),
          ),
          for (final b in list)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('${b.key.host} · ${hostStatus(b, null)}'),
              subtitle: Text(blockNote(b)),
              trailing: actionButton(
                'Unblock',
                task('Unblock', () => change(() => unblockHost(db, b.key))),
              ),
            ),
          if (list.isEmpty) const Text('No matching blocks.'),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: data,
    builder: (context, s) {
      final account = widget.account;
      final value = s.data?.$2;
      final rules = updated ?? s.data?.$1;
      return adaptiveDialog(
        context,
        account == null ? 'Host reliability' : 'Serving hosts',
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (problem != null) problemText(context, problem!),
            Expanded(
              child: s.hasError
                  ? problemText(context, s.error!)
                  : rules == null || value == null
                  ? const Center(child: CircularProgressIndicator())
                  : account == null
                  ? settings(rules, value)
                  : hostList(
                      rules,
                      account,
                      widget.model!,
                      measured ?? s.requireData.$3,
                    ),
            ),
          ],
        ),
        [
          dialogButton(context, 'Close'),
          if (account == null && value != null)
            actionButton(
              'Save limits',
              busy
                  ? null
                  : () => attempt(() async {
                      await configureLimits(db, (
                        strikes: strikes ?? value.strikes,
                        throughput:
                            int.tryParse(throughput ?? '${value.throughput}') ??
                            0,
                        hours: hours ?? value.hours,
                        wait: int.tryParse(wait ?? '${value.wait}') ?? 0,
                        pace: int.tryParse(pace ?? '${value.pace}') ?? 0,
                      ));
                      return null;
                    }),
            ),
        ],
        width: 560,
        height: 550,
        full:
            MediaQuery.sizeOf(context).width < 620 ||
            MediaQuery.sizeOf(context).height < 600,
        back: true,
      );
    },
  );
}

/// What a block covers and why. Unblock lifts all of it, which can be more
/// than the model whose card shows it.
String blockNote(HostBlock block) =>
    '${block.key.account.isEmpty ? "Everywhere" : block.key.account} · ${block.key.model.isEmpty ? "All models" : block.key.model}\n${block.reason}';

String _minute(Object? ms) =>
    DateTime.fromMillisecondsSinceEpoch(ms as int).toString().substring(0, 16);

String observed(Map row) {
  String rate(num n) => n.toStringAsFixed(1);
  final waits = measurements(row['waits']);
  return [
    "${row['replies']}/${row['attempts']} replies",
    "${row['failures']} failed",
    if (row['cancelled'] != 0) "${row['cancelled']} cancelled",
    if (row['attempts'] != row['cancelled'])
      '${rate(100 * (row["replies"] as int) / ((row["attempts"] as int) - (row["cancelled"] as int)))}% completed',
    if (row['host'] != null && row['confirmations'] != row['attempts'])
      "${row['confirmations']} confirmed by service",
    if (quantile(waits, .5) case final ms?)
      'Median ${rate(ms / 1000)} s to text · P95 ${rate(quantile(waits, .95)! / 1000)} s',
    if (percentile(row['rates'], .5) case final num speed)
      'Median ≈${rate(speed)} tok/s',
    if (row['throughput'] case final num rate)
      '≈${rate.round()} effective tok/min',
    if (row['cost'] case final num cost)
      '${row["priced"] == row["attempts"] ? "" : "Partial "}USD ${cost.toStringAsFixed(6)} per success · ${row["priced"]} priced',
    if (row['priced'] == 0) 'Cost unreported',
    'Last sample ${_minute(row["latest"])}',
  ].join(' · ');
}

class HostBreakdown extends StatefulWidget {
  final Vault vault;
  final String account;
  const HostBreakdown(this.vault, this.account, {super.key});
  @override
  State<HostBreakdown> createState() => _Breakdown();
}

class _Breakdown extends State<HostBreakdown>
    with
        PageOperation<HostBreakdown>,
        AutomaticKeepAliveClientMixin<HostBreakdown> {
  // Scrolled out of the list, it would lose the search and the grouping, and
  // come back empty until its queries answer.
  @override
  bool get wantKeepAlive => true;
  late final db = widget.vault.db;
  late final provider = ProviderAccount.all().then(
    (all) => all.where((a) => a.config.id == widget.account).firstOrNull,
  );
  String search = '';
  bool byHost = false;
  late final stream = db
      .watch(
        "SELECT summary.*,f.failure,f.ended,s.reason FROM ($hostSummary) summary LEFT JOIN host_samples f ON f.id=summary.last_failure LEFT JOIN host_samples s ON s.id=summary.last_strike WHERE summary.account=?",
        parameters: [widget.account],
        triggerOnTables: const ['host_samples', 'host_blocks', 'preferences'],
      )
      .asyncMap(
        (rows) async => (rows, await HostRules.read(db), await limits(db)),
      );
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return StreamBuilder(stream: stream, builder: breakdown);
  }

  Widget breakdown(
    BuildContext context,
    AsyncSnapshot<(List<Map>, HostRules, HostLimits)> snapshot,
  ) {
    if (snapshot.hasError) return problemText(context, snapshot.error!);
    if (!snapshot.hasData) return const SizedBox.shrink();
    final (rows, rules, threshold) = snapshot.requireData;
    final groups = <String, List<Map>>{};
    for (final row in rows) {
      if (!"${row['host']} ${row['model']}".toLowerCase().contains(search)) {
        continue;
      }
      (groups[(row[byHost ? 'host' : 'model'] ?? 'Host not reported')
                  as String] ??=
              [])
          .add(row);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem != null) problemText(context, problem!),
        if (rows.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Host performance', style: heading),
          TextField(
            decoration: searchDecoration('Search hosts and models'),
            onChanged: (s) => setState(() => search = s.toLowerCase().trim()),
          ),
          Wrap(
            spacing: 8,
            children: [
              for (final yes in [false, true])
                ChoiceChip(
                  label: Text(yes ? 'By host' : 'By model'),
                  selected: byHost == yes,
                  onSelected: (_) => setState(() => byHost = yes),
                ),
            ],
          ),
          if (groups.isEmpty) const Text('No matching measurements.'),
        ],
        for (final item in groups.entries)
          ExpansionTile(
            key: PageStorageKey((widget.account, byHost, item.key)),
            title: Text(item.key),
            subtitle: Text(
              byHost
                  ? observed(combineModels(item.value))
                  : '${item.value.length} host ${item.value.length == 1 ? "record" : "records"}',
            ),
            children: [
              for (final r in item.value)
                Builder(
                  builder: (_) {
                    final key = r['host'] == null ? null : hostKey(r);
                    final block = key == null ? null : rules.blocked(key);
                    return ListTile(
                      title: Text(
                        "${byHost ? r['model'] : key?.host ?? 'Host not reported'} · ${hostStatus(block, r)}",
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(observed(r)),
                          if (key != null)
                            Text(
                              "${r['strikes']} / ${threshold.strikes} points",
                            ),
                          if (r['failure'] != null)
                            Text(
                              "Last failure · ${_minute(r['ended'])}\n${r['failure']}",
                            ),
                          if (r['reason'] != null)
                            Text("Last penalty · ${r['reason']}"),
                          if (block != null) Text(blockNote(block)),
                          FutureBuilder(
                            future: provider,
                            builder: (context, s) {
                              final a = s.data, model = r['model'] as String;
                              if (a == null || !a.offers(model)) {
                                return const SizedBox.shrink();
                              }

                              final route = rules.route(a, model);
                              final options = route.tags.where(
                                (t) => route.company(t) == key?.host,
                              );
                              return Wrap(
                                children: [
                                  if (a.config.router &&
                                      block == null &&
                                      options.length == 1)
                                    actionButton(
                                      route.pin == options.single
                                          ? 'Unpin'
                                          : 'Pin host',
                                      task(
                                        'Pin host',
                                        () => pinHost(
                                          db,
                                          widget.account,
                                          model,
                                          route.pin == options.single
                                              ? null
                                              : options.single,
                                        ),
                                      ),
                                    ),
                                  actionButton(
                                    'Serving hosts',
                                    () => manageRoute(
                                      context,
                                      widget.vault,
                                      a,
                                      model,
                                    ),
                                  ),
                                  if (a.config.router)
                                    actionButton(
                                      'Benchmark hosts',
                                      () => benchmarkHosts(
                                        context,
                                        widget.vault,
                                        a,
                                        model,
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                          if (block != null)
                            actionButton(
                              'Unblock',
                              task('Unblock', () => unblockHost(db, block.key)),
                            )
                          else if (key != null)
                            actionButton(
                              'Block host',
                              task(
                                'Block',
                                () => chooseBlock(context, widget.vault, key),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
            ],
          ),
      ],
    );
  }
}

Map combineModels(List<Map> rows) {
  int sum(String key) => rows.fold<int>(0, (n, r) => n + (r[key] as int));
  final replies = sum('replies');
  final duration = sum('duration_ms');
  return {
    'host': rows.first['host'],
    for (final key in [
      'attempts',
      'replies',
      'failures',
      'cancelled',
      'confirmations',
      'priced',
    ])
      key: sum(key),
    'latest': rows
        .map((r) => r['latest'] as int)
        .reduce((a, b) => a > b ? a : b),
    for (final key in ['waits', 'rates'])
      key: [for (final r in rows) ...measurements(r[key])],
    'cost': replies == 0 || sum('priced') == 0
        ? null
        : rows.fold<double>(0, (n, r) => n + (r['charges'] as num).toDouble()) /
              replies,
    'throughput': duration == 0 ? null : 60000 * sum('token_count') / duration,
  };
}

Future<void> benchmarkHosts(
  BuildContext context,
  Vault vault,
  ProviderAccount account,
  String model,
) async {
  final route = (await HostRules.read(vault.db)).route(account, model);
  if (context.mounted) {
    await dialog<void>(
      context,
      edge: true,
      // Closing cancels a paid request and drops the replies, which are
      // nowhere else. A click beside the window is not a choice to do that.
      dismissible: false,
      (_) => _BenchmarkDialog(vault, account, route),
    );
  }
}

class _BenchmarkDialog extends StatefulWidget {
  final Vault vault;
  final ProviderAccount account;
  final HostRoute route;
  const _BenchmarkDialog(this.vault, this.account, this.route);
  @override
  State<_BenchmarkDialog> createState() => _BenchmarkState();
}

class _BenchmarkState extends State<_BenchmarkDialog> {
  late final prices = benchmarkPrices(
    widget.account.config,
    widget.route.model,
  );
  late final tags = widget.route.eligible;
  late final selected = tags.take(2).toSet();
  final results = <String, Inference>{};
  final failures = <String, Object>{};
  HostBenchmark? run;
  String? active, notice;
  @override
  void dispose() {
    run?.cancel();
    super.dispose();
  }

  Future<void> start() async {
    if (run != null) return;
    final job = HostBenchmark(widget.vault, widget.account, widget.route.model);
    setState(() {
      run = job;
    });
    try {
      for (final tag in selected) {
        if (!mounted || job.cancelled) break;
        setState(() => active = tag);
        // A failure is that host's result. Only Stop ends the sequence, so
        // every selected host gets its one request.
        try {
          final r = await job.run(tag);
          if (!mounted) return;
          setState(() => results[tag] = r);
        } catch (e) {
          if (!mounted) return;
          if (job.cancelled) {
            notice = 'Stopped. An in-flight request may still be billed.';
            break;
          }
          setState(() => failures[tag] = e);
        }
      }
    } finally {
      if (mounted) setState(() => active = null);
    }
  }

  Widget comparison(String tag, Inference r) => Card(
    color: control,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tag, style: heading),
          Text(
            [
              r.dispatch!.resolve(r.provider) == null
                  ? 'Requested · unconfirmed'
                  : 'Confirmed',
              if (r.hostWait case final ms?)
                '${(ms / 1000).toStringAsFixed(2)} s to text',
              if (r.hostPace case final speed?)
                '≈${speed.toStringAsFixed(1)} tok/s',
              if ((r.receiveMs ?? 0) > 0)
                '≈${(r.hostTokens * 60000 / r.receiveMs!).round()} tok/min',
              r.billedUsd == null
                  ? 'Cost unreported'
                  : 'USD ${r.billedUsd!.toStringAsFixed(6)}',
            ].join(' · '),
            style: technical,
          ),
          const Divider(height: 24),
          Text(r.visible!),
        ],
      ),
    ),
  );
  Widget failed(String tag, Object error) => Card(
    color: control,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tag, style: heading),
          Text(failureText(error), style: const TextStyle(color: danger)),
        ],
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: prices,
    builder: (context, snapshot) {
      final rates = snapshot.data ?? <String, double>{};
      final known = selected.where(rates.containsKey);
      final total = known.fold<double>(0, (sum, tag) => sum + rates[tag]!);
      return adaptiveDialog(
        context,
        'Benchmark hosts',
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.route.model, style: heading),
            Text(widget.account.label),
            const SizedBox(height: 12),
            Expanded(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (run == null) ...[
                      const Text(
                        'One paid request per selected host, in order. This test can guide routing with fewer than three scored attempts. It never adds points or lifts a block.',
                      ),
                      ExpansionTile(
                        title: const Text('Fictional writing prompt'),
                        children: const [Text(benchmarkPrompt)],
                      ),
                      if (tags.isEmpty) Text(widget.route.problem!),
                      if (widget.route.pin != null)
                        Text(
                          'Pinned to ${widget.route.pin}. Choose Automatic to compare hosts.',
                        ),
                      if (snapshot.connectionState != ConnectionState.done)
                        const LinearProgressIndicator(),
                      if (snapshot.hasError)
                        const Text(
                          'Published rates unavailable. Charges are unknown.',
                        ),
                      for (final tag in tags)
                        CheckboxListTile(
                          title: Text(tag),
                          subtitle: Text(
                            rates[tag] == null
                                ? 'Price unknown'
                                : '≈ USD ${rates[tag]!.toStringAsFixed(6)}',
                          ),
                          value: selected.contains(tag),
                          onChanged: (value) => setState(() {
                            if (value == true) {
                              selected.add(tag);
                            } else {
                              selected.remove(tag);
                            }
                          }),
                        ),
                    ] else ...[
                      if (active != null) ...[
                        Text(
                          'Requesting $active · ${results.length + failures.length + 1} of ${selected.length}',
                        ),
                        const LinearProgressIndicator(),
                      ],
                      if (notice != null)
                        Text(notice!, style: const TextStyle(color: danger)),
                      LayoutBuilder(
                        builder: (_, box) => Wrap(
                          children: [
                            for (final tag in selected)
                              if (results[tag] ?? failures[tag]
                                  case final outcome?)
                                SizedBox(
                                  width: box.maxWidth >= 660
                                      ? box.maxWidth / 2
                                      : box.maxWidth,
                                  child: outcome is Inference
                                      ? comparison(tag, outcome)
                                      : failed(tag, outcome),
                                ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (run == null) ...[
              const Divider(),
              Text(
                '${selected.length} ${selected.length == 1 ? "request" : "requests"} · ${known.isEmpty ? "Cost unknown" : "≈ USD ${total.toStringAsFixed(6)}"}${known.isNotEmpty && known.length < selected.length ? " + unknown charges" : ""}',
                style: heading,
              ),
              Text(
                'Estimated per request at up to ${grouped(benchmarkInput)} input and ${grouped(benchmarkBudget)} output tokens. Actual charges vary.',
                style: technical,
              ),
            ],
          ],
        ),
        [
          if (active == null)
            dialogButton(context, 'Close')
          else
            actionButton('Stop', () => run?.cancel()),
          if (run == null)
            actionButton(
              'Start benchmark',
              selected.isEmpty ||
                      snapshot.connectionState != ConnectionState.done
                  ? null
                  : start,
            ),
        ],
        width: 920,
        height: 690,
        full:
            MediaQuery.sizeOf(context).width < 620 ||
            MediaQuery.sizeOf(context).height < 600,
        back: true,
      );
    },
  );
}

String hostStatus(HostBlock? block, Map? row) {
  if (block != null) {
    final end = block.expires;
    if (end == null) return 'Blocked';
    if (end > DateTime.now().millisecondsSinceEpoch) {
      return '${block.kind == "cooldown" ? "Cooling down" : "Suspended"} · ${timeLeft(end)} left';
    }
    // The room notice and the blocked list pass no measurements and can stay
    // open past the end of a block. The host was measured all the same.
    if (row == null) return block.kind == 'ban' ? 'Block ended' : 'Pause ended';
  }
  if (row == null || row['attempts'] == row['cancelled']) return 'Unmeasured';
  return (row['strikes'] as int) > 0 || row['replies'] == 0
      ? 'Degraded'
      : 'Healthy';
}
