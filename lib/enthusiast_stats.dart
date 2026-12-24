import 'dart:convert';
import 'dart:math';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'request_stats.dart';
import 'host_controls.dart';
import 'vault.dart';

// request_stats.dart owns the rate calculation. The chart plots individual
// replies in completion order. Each summary divides the sum of readable
// tokens by the sum of elapsed time, so a long stall carries its full weight.
// Token estimates are labeled. These measurements belong to this device.
class EnthusiastStats extends StatefulWidget {
  final Vault vault;
  const EnthusiastStats(this.vault, {super.key});
  @override
  State<EnthusiastStats> createState() => _EnthusiastStatsState();
}

// Each query is held once. Made in build, it would start again with every
// reply it reports.
class _EnthusiastStatsState extends State<EnthusiastStats> {
  Vault get vault => widget.vault;
  late final providers = vault.db.watch(
    requestStatsProviders,
    triggerOnTables: const ['request_stats'],
  );

  @override
  Widget build(BuildContext context) => ReadingPage(
    appBar: PageBar(title: const Text('Enthusiast stats')),
    body: watchData(providers, (providers) {
      if (providers.isEmpty) {
        return emptyState(
          'No replies measured yet.',
          detail:
              'Send a message and Keep times the reply here: the wait for the first word, the pace and the cost, for each provider.',
          action: OutlinedButton.icon(
            onPressed: () => manageHealth(context, vault),
            icon: const Icon(Icons.dns_outlined),
            label: const Text('Host reliability'),
          ),
        );
      }
      final names = [
        for (final row in providers) (row['name'] ?? row['provider']) as String,
      ];
      // Two accounts can advertise the same display name. Disambiguate the
      // labels only on collision and keep tab identity tied to the stored
      // provider ID.
      final seen = <String>{};
      final duplicateNames = {
        for (final name in names)
          if (!seen.add(name)) name,
      };
      String label(int index) {
        final id = providers[index]['provider'];
        final name = names[index];
        return duplicateNames.contains(name) ? '$name ($id)' : name;
      }

      return DefaultTabController(
        length: providers.length,
        child: Column(
          children: [
            TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              tabs: [
                for (var i = 0; i < providers.length; i++) Tab(text: label(i)),
              ],
            ),
            Expanded(
              child: TabBarView(
                children: [
                  for (final row in providers)
                    _ProviderStats(
                      vault,
                      row['provider'] as String,
                      key: ValueKey(row['provider']),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    }),
  );
}

class _ProviderStats extends StatefulWidget {
  final Vault vault;
  final String provider;
  const _ProviderStats(this.vault, this.provider, {super.key});
  @override
  State<_ProviderStats> createState() => _ProviderStatsState();
}

class _ProviderStatsState extends State<_ProviderStats> {
  late final stats = widget.vault.db.watch(
    requestStatsQuery,
    parameters: [widget.provider],
    triggerOnTables: const ['request_stats'],
  );

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    Widget copy(String label, String value) => actionIcon(
      'Copy $label',
      Icons.copy_outlined,
      () => copyValueToClipboard(context, label, value),
      size: 17,
    );
    Widget meter(
      String label,
      num? rate,
      int? elapsedUs,
      int estimates,
      String sample,
    ) {
      final value = rate == null
          ? '—'
          : '${estimates > 0 ? '≈ ' : ''}${rate.toStringAsFixed(1)}';
      final time = Duration(microseconds: elapsedUs ?? 0);
      final wait = time.inHours > 0
          ? '${time.inHours}h ${time.inMinutes % 60}m'
          : time.inMinutes > 0
          ? '${time.inMinutes}m ${time.inSeconds % 60}s'
          : '${(time.inMilliseconds / 1000).toStringAsFixed(1)}s';
      final coverage = '$sample · $wait total · $estimates estimated';
      return Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 16),
          child: Column(
            spacing: 4,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(label, style: technical)),
                  copy(
                    '$label throughput',
                    rate == null ? 'No measured replies' : '$value tok/min',
                  ),
                ],
              ),
              Text(
                value,
                style: technical.copyWith(
                  fontSize: 30,
                  color: accent,
                  height: 1.1,
                ),
              ),
              const Text('readable tok/min', style: technical),
              Row(
                children: [
                  Expanded(child: Text(coverage, style: technical)),
                  copy('$label sample', coverage),
                ],
              ),
            ],
          ),
        ),
      );
    }

    Widget section(String title, Map<String, dynamic> fields) => formSection(
      [
        Text(title, style: technical.copyWith(color: accent)),
        Card(
          child: Column(
            children: ListTile.divideTiles(
              color: edge,
              tiles: [
                for (final entry in fields.entries)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 14,
                      end: 4,
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(entry.key)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${entry.value ?? '—'}',
                            textAlign: TextAlign.end,
                            style: technical.copyWith(
                              color: entry.value == null ? muted : paper,
                            ),
                          ),
                        ),
                        copy(entry.key, '${entry.value ?? 'Unavailable'}'),
                      ],
                    ),
                  ),
              ],
            ).toList(),
          ),
        ),
      ],
      spacing: wrapGap,
      align: CrossAxisAlignment.stretch,
    );
    return watchData(stats, (rows) {
      final row = rows.single;
      final rates = (jsonDecode(row['rates']) as List).cast<num>();
      final n = rates.length;
      final peak = rates.fold<num>(1, max);
      // A tab needs a detail to exist. Removing its provider deletes the rows
      // a moment before the tab goes.
      final last = jsonDecode(row['detail'] ?? '{}') as Map<String, dynamic>;
      final cards = [
        meter(
          'Current block',
          row['blockRate'],
          row['blockElapsed'],
          row['blockEstimates'],
          '$n / 30 replies',
        ),
        meter(
          'Lifetime',
          row['lifetimeRate'],
          row['elapsed'],
          (row['estimates'] as num).toInt(),
          '${row['replies']} ${row['replies'] == 1 ? 'reply' : 'replies'}',
        ),
      ];
      return ListView(
        padding: pageInset,
        children: [
          LayoutBuilder(
            builder: (_, box) => box.maxWidth >= 520
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: cards.first),
                      const SizedBox(width: 8),
                      Expanded(child: cards.last),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: cards,
                  ),
          ),
          if (n > 0) ...[
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Reply throughput · oldest first',
                    style: technical,
                  ),
                ),
                copy(
                  'block rates',
                  '${rates.map((v) => v.toStringAsFixed(1)).join(', ')} tok/min',
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Semantics(
                label:
                    'Throughput in reply order for the current block, in tokens per minute: ${rates.map((v) => v.round()).join(', ')}',
                child: SizedBox(
                  height: 36,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      for (var i = 0; i < 30; i++)
                        Expanded(
                          child: Container(
                            margin: const EdgeInsets.symmetric(horizontal: 1),
                            height: i < n ? max(2.0, 36 * rates[i] / peak) : 1,
                            color: i < n ? accent : edge,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12, horizontal: 6),
            child: Text(
              'Readable reply tokens divided by total time from Send to saved reply, including queueing and pauses. ≈ includes estimates from the delivered text.',
              style: technical,
            ),
          ),
          section('Request totals', {
            'Requests': row['requests'],
            'Failed': row['failed'],
            'Cancelled': row['cancelled'],
          }),
          actionRow(
            'Host reliability',
            () => manageHealth(context, widget.vault),
            icon: Icons.tune,
            detail: 'Speed and point limits, blocked hosts',
          ),
          HostBreakdown(widget.vault, widget.provider),
          const SizedBox(height: 16),
          for (final part in last.entries) ...[
            section(part.key, part.value as Map<String, dynamic>),
            const SizedBox(height: 16),
          ],
        ],
      );
    });
  }
}
