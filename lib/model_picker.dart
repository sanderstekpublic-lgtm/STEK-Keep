import 'model_label.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'picked_file.dart';
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'providers.dart';
import 'host_controls.dart';
import 'host_health.dart';
import 'vault.dart';
import 'appearance.dart';
import 'keep_menu.dart';
import 'figure_file.dart' show saveExport;

const _configurationType = XTypeGroup(
  label: 'Provider configuration (*.json)',
  extensions: ['json'],
  mimeTypes: ['application/json'],
);
const _templateType = XTypeGroup(
  label: 'Research template (*.txt)',
  extensions: ['txt'],
  mimeTypes: ['text/plain'],
);

Future<void> _export(
  BuildContext context,
  String name,
  String body,
  XTypeGroup type,
) async {
  final bytes = Uint8List.fromList(utf8.encode(body));
  if (await saveExport(bytes, name, type) && context.mounted) {
    notify(context, 'File saved.');
  }
}

const _pretty = JsonEncoder.withIndent('  ');

// Trimmed lines without blanks or repeats, in first-seen order.
String distinctLines(String text) => const LineSplitter()
    .convert(text)
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toSet()
    .join('\n');

Future<void> openProviders(BuildContext context, Vault vault) =>
    dialog<void>(context, (_) => ProvidersDialog(vault), name: 'providers');

class ProvidersDialog extends StatefulWidget {
  final Vault vault;
  const ProvidersDialog(this.vault, {super.key});
  @override
  State<ProvidersDialog> createState() => _ProvidersState();
}

class _ProvidersState extends State<ProvidersDialog>
    with PageOperation<ProvidersDialog> {
  late var accounts = load();
  Future<
    ({List<ProviderAccount> providers, List<Map<String, dynamic>> missing})
  >
  load() async {
    final (providers, rows) = await (ProviderAccount.all(), selections).wait;
    final available = providers.map((a) => a.config.ref).toSet();
    return (
      providers: providers,
      missing: [
        for (final row in rows)
          if (!available.contains(row['endpoint'])) row,
      ],
    );
  }

  void refresh() {
    if (mounted) {
      setState(() {
        accounts = load();
      });
    }
  }

  Future<void> edit(ProviderConfig? draft, {ProviderAccount? existing}) async {
    existing ??= (await accounts).providers
        .where((a) => a.config.id == draft?.id)
        .firstOrNull;
    if (!mounted) return;
    final saved = await dialog<bool>(
      context,
      edge: true,
      (_) => _ProviderEditor(draft, existing),
    );
    if (saved == true) refresh();
  }

  Future<void> import() async {
    final config = await readSelection(
      (file) async {
        if (await file.length() > 262144) {
          throw const FormatException(
            'Choose a provider JSON file under 256 KiB.',
          );
        }
        return ProviderConfig.parse(await file.readAsString());
      },
      acceptedTypeGroups: [
        const XTypeGroup(
          label: 'Provider JSON',
          extensions: ['json'],
          mimeTypes: ['application/json', 'text/plain'],
        ),
      ],
    );
    if (mounted && config != null) await edit(config);
  }

  Future<void> remove(ProviderAccount a) async {
    final yes = await confirm(
      context,
      'Remove ${a.config.name}?',
      action: 'Remove',
      detail:
          'Deletes this device’s connection, API key and measurements, and the vault’s model lists, host pins and blocks for it on every paired device. This cannot be undone. Figures keep their model selections for reassignment.',
    );
    if (yes) {
      try {
        await ProviderAccount.remove(a, widget.vault);
      } finally {
        refresh();
      }
    }
  }

  late final selections = widget.vault.db.getAll(
    """SELECT COALESCE(f.name,'Default') || ' · ' || r.role AS label,r.endpoint,r.model FROM (SELECT id,endpoint,model,'Actor' role FROM routes UNION ALL SELECT id,endpoint,model,'Director' FROM directors UNION ALL SELECT id,endpoint,model,'Soul' FROM souls) r LEFT JOIN figures f ON r.id=f.id WHERE r.model IS NOT NULL ORDER BY label""",
  );
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Providers'),
    content: SizedBox(
      width: 540,
      child: FadingEdges(
        surface: panel,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FutureBuilder(
                future: accounts,
                builder: (c, s) => Column(
                  children: [
                    if (s.hasError) problemText(context, s.error!),
                    for (final a in s.data?.providers ?? <ProviderAccount>[])
                      actionRow(
                        a.config.name,
                        task(
                          'Editing provider',
                          () => edit(a.config, existing: a),
                        ),
                        icon: Icons.dns_outlined,
                        detail: [
                          a.config.endpoint.host,
                          if (a.permissiveHosts case final only?)
                            'permissive hosts: ${only.join(', ')}'
                          else if (a.permissive)
                            'permissive',
                        ].join(' · '),
                        trailing: KeepMenu(
                          key: ValueKey(a.config.id),
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).showMenuTooltip,
                          icon: const Icon(Icons.more_vert),
                          enabled: !busy,
                          sections: [
                            [
                              KeepMenuAction(
                                'Export',
                                Icons.file_download_outlined,
                                task(
                                  'Export',
                                  () => _export(
                                    context,
                                    '${a.config.id}.keep-provider.json',
                                    _pretty.convert(a.config.json),
                                    _configurationType,
                                  ),
                                ),
                              ),
                              KeepMenuAction(
                                'Remove',
                                Icons.delete_outline,
                                task('Remove', () => remove(a)),
                              ),
                            ],
                          ],
                        ),
                      ),
                    for (final row
                        in s.data?.missing ?? const <Map<String, dynamic>>[])
                      actionRow(
                        row['label'],
                        null,
                        icon: Icons.link_off,
                        detail: 'Reassign ${row['model']}',
                      ),
                  ],
                ),
              ),
              const Divider(),
              actionRow(
                'Import Provider Configuration',
                task('Importing provider', import),
                icon: Icons.file_open_outlined,
              ),
              actionRow(
                'Export Provider Template',
                task('Exporting provider template', () async {
                  final template = await rootBundle.loadString(
                    'assets/provider-research.txt',
                  );
                  if (!context.mounted) return;
                  await _export(
                    context,
                    'Keep-provider-research-v3.txt',
                    template,
                    _templateType,
                  );
                }),
                icon: Icons.download_outlined,
                detail:
                    'Give the file and a provider name to a web-enabled AI.',
              ),
              actionRow(
                'Add custom endpoint',
                task('Adding provider', () => edit(null)),
                icon: Icons.add,
              ),
              if (problem != null) problemText(context, problem!),
            ],
          ),
        ),
      ),
    ),
    actions: [dialogButton(context, 'Done')],
  );
}

class _ProviderEditor extends StatefulWidget {
  final ProviderConfig? draft;
  final ProviderAccount? previous;
  const _ProviderEditor(this.draft, this.previous);
  @override
  State<_ProviderEditor> createState() => _ProviderEditorState();
}

// Provider imports are configurations to review, not installed accounts.
// Their ID can remain unchanged while the actual destination changes.
// Preserve credential reuse only for the same reviewed destination/auth
// contract; export and import must never treat a secret as part of the
// reusable research template. Changing the destination requires entering the
// key again, and Cancel keeps the original.
class _ProviderEditorState extends State<_ProviderEditor>
    with PageOperation<_ProviderEditor> {
  late var config = widget.draft;
  late final values = <String, String>{
    'name': '',
    'url': '',
    'key': '',
    'context': widget.previous?.context?.toString() ?? '',
    'parallel': widget.previous?.parallel?.toString() ?? '',
  };
  late final opened = {...values};
  int planRevision = 0;
  bool bearer = true;
  // The owner's own knowledge, saved with the account. Keep does not detect it.
  late bool permissive = widget.previous?.permissive ?? false;
  late final hosts = {...?widget.previous?.hosts};

  bool get dirty =>
      !mapEquals(values, opened) ||
      config != widget.draft ||
      permissive != (widget.previous?.permissive ?? false) ||
      !setEquals(hosts, {...?widget.previous?.hosts});

  Widget field(String label, String key, {bool secret = false, String? hint}) =>
      TextFormField(
        key: ValueKey((
          key,
          secret ? config?.destinations : null,
          secret ? config?.json['auth'] : null,
        )),
        initialValue: values[key],
        onChanged: (v) => values[key] = v,
        obscureText: secret,
        enableSuggestions: !secret,
        autocorrect: false,
        enableIMEPersonalizedLearning: !secret,
        textAlignVertical: LabelledField.text,
        decoration: InputDecoration(
          labelText: label,
          hintText: key == 'url' || secret ? null : hint,
          helperText: key == 'url' || secret ? hint : null,
          floatingLabelBehavior: FloatingLabelBehavior.always,
        ),
      );
  // An imported definition may retain the provider ID but send discovery or
  // chat to a different host. Reusing a stored bearer requires the same destinations.
  bool get canKeepKey =>
      config != null &&
      widget.previous?.config.destinations == config!.destinations &&
      widget.previous!.config.json['auth'] == config!.json['auth'] &&
      widget.previous!.config.needsCredential;
  Future<void> jsonEditor() async {
    final changed = await editText(
      context,
      'Edit configuration',
      _pretty.convert(config!.json),
      (source) {
        final p = ProviderConfig.parse(source);
        if (p.id != config!.id) {
          throw const FormatException('Keep the provider ID when editing.');
        }
        return p;
      },
      action: 'Review',
      identifier: null,
      style: technical,
      minLines: 6,
      maxLines: 18,
      width: 550,
    );
    if (changed != null && mounted) {
      setState(() {
        if (config!.destinations != changed.destinations ||
            config!.json['auth'] != changed.json['auth']) {
          values['key'] = '';
        }
        config = changed;
      });
    }
  }

  Future<void> save() => attempt(() async {
    var p = config;
    if (p == null) {
      final endpoint = checkedEndpoint(values['url']!.trim());
      final id = values['name']!.trim().toLowerCase().replaceAll(
        RegExp(r'[^a-z0-9]+'),
        '-',
      );
      // The ID is made from the name. Say what the name needs, not that an
      // ID the dialog never shows is invalid.
      if (!isProviderRef('provider:$id')) {
        throw const FormatException(
          'Start the provider name with a letter a–z and keep it within 48 characters.',
        );
      }
      if ((await ProviderAccount.all()).any((a) => a.config.id == id)) {
        throw const FormatException(
          'A provider with this name is already set up. Choose another name, or open that one in Providers.',
        );
      }
      p = ProviderConfig({
        'version': 1,
        'id': id,
        'name': values['name']!.trim(),
        'endpoint': endpoint.toString(),
        'researched': DateTime.now().toUtc().toIso8601String().split('T').first,
        'sources': [
          'https://platform.openai.com/docs/api-reference/chat/create',
        ],
        'protocol': 'chat-completions',
        'auth': bearer ? 'bearer' : 'none',
        'stream': 'sse',
        'parameters': ['max_tokens', 'temperature'],
      });
    }
    int? limit(String key) {
      final input = values[key]!.trim();
      if (input.isEmpty) return null;
      return positive(input) ??
          (throw const FormatException(
            'Account limits must be positive whole numbers.',
          ));
    }

    final entered = values['key']!.trim();
    final key = p.needsCredential
        ? (entered.isNotEmpty
              ? entered
              : canKeepKey
              ? widget.previous!.key
              : '')
        : '';
    if (p.needsCredential &&
        (key.isEmpty || RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(key))) {
      throw const FormatException(
        'Enter a valid API key for the displayed destination.',
      );
    }
    // The transport sends a credential only over HTTPS or to this device.
    // Say so here, not on the first reply.
    if (p.needsCredential &&
        p.endpoint.scheme == 'http' &&
        p.endpoint.host != 'localhost' &&
        InternetAddress.tryParse(p.endpoint.host)?.isLoopback != true) {
      throw FormatException(
        'An API key is sent only over HTTPS or to this device (localhost). For a server on your network, ${config == null ? 'turn Bearer authentication off' : 'import a file whose auth is "none"'} or serve it over HTTPS.',
      );
    }
    // A host picked under an earlier file that this one no longer lists has
    // no chip to clear and serves nothing, so it is not saved. A router's
    // switch means nothing without a host.
    final picked = [
      for (final c in p.companies)
        if (hosts.contains(c)) c,
    ];
    if (p.router && permissive && picked.isEmpty) {
      throw const FormatException(
        'Choose at least one permissive host, or turn the switch off.',
      );
    }
    await ProviderAccount.store(
      p.id,
      ProviderAccount(
        p,
        key,
        limit('context'),
        limit('parallel'),
        permissive: permissive,
        hosts: picked,
      ),
      previous: widget.previous,
    );
    return true;
  });

  @override
  Widget build(BuildContext context) {
    final p = config;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) async {
        // Back belongs to a menu that is open in this dialog.
        if (popped || busy || KeepMenu.openOn(context)) return;
        if (dirty &&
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
        unsaved: () => dirty,
        question: 'Discard your changes?',
        child: editorDialog(
          context,
          title: p?.name ?? 'Add custom endpoint',
          width: 530,
          save: busy ? null : save,
          action: 'Save provider',
          problem: problem,
          fields: [
            if (p == null) ...[
              field('Provider name', 'name'),
              field(
                'Chat completions URL',
                'url',
                hint: 'http://localhost:8080/v1/chat/completions',
              ),
              switchRow(
                'Bearer authentication',
                bearer,
                (v) => setState(() => bearer = v),
                padding: EdgeInsets.zero,
              ),
            ] else ...[
              formSection([
                Text(
                  p.needsCredential
                      ? 'Your API key goes to'
                      : 'Keep connects to',
                  style: const TextStyle(color: supportingText),
                ),
                SelectableText(p.destinations),
                if ([
                      if (p.json['billing'] case final String how)
                        'Billing $how',
                      if (p.json['cache'] case final String how)
                        'prompt cache $how',
                    ]
                    case final facts when facts.isNotEmpty)
                  Text(
                    facts.join(' · '),
                    style: const TextStyle(color: supportingText),
                  ),
              ], spacing: Space.xs),
              if (p.needsCredential &&
                  widget.previous != null &&
                  widget.previous!.config.destinations != p.destinations)
                const Text(
                  'Destination changed. Enter the API key again to approve it.',
                ),
            ],
            if (p?.needsCredential ?? bearer)
              field(
                'API key',
                'key',
                secret: true,
                hint: canKeepKey
                    ? 'Leave blank to keep the saved API key'
                    : null,
              ),
            // A plan without a limit has nothing to fill in.
            if ([
                  for (final plan in p?.json['plans'] as List? ?? const [])
                    if (plan['context'] != null || plan['parallel'] != null)
                      plan,
                ]
                case final plans when plans.isNotEmpty)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final plan in plans)
                    ActionChip(
                      label: Text(plan['name']),
                      tooltip: plan['priority']?.toString(),
                      onPressed: () => setState(() {
                        for (final key in ['context', 'parallel']) {
                          if (plan[key] case final int limit) {
                            values[key] = '$limit';
                          }
                        }
                        planRevision++;
                      }),
                    ),
                ],
              ),
            for (final (label, c) in [
              ('Account context limit', 'context'),
              ('Concurrent requests', 'parallel'),
            ])
              countField(
                null,
                label,
                values[c]!,
                (v) => values[c] = v,
                key: ValueKey((c, planRevision)),
                hint: 'Unknown',
              ),
            if (p != null && p.router) ...[
              identifiedControl(
                'keep.provider.permissive',
                switchRow(
                  'Permissive hosts only',
                  padding: EdgeInsets.zero,
                  permissive,
                  // The file's marks are where the owner starts. They are chosen
                  // once, when the limit is first turned on with nothing picked.
                  (v) => setState(() {
                    permissive = v;
                    if (v && hosts.isEmpty) hosts.addAll(p.marked);
                  }),
                  detail: p.marked.isEmpty
                      ? 'Send requests only to the hosts you choose and list only the models they serve.'
                      : 'Send requests only to the hosts you choose and list only the models they serve. This file marks ${p.marked.length} hosts as permissive. They are listed first and chosen to start with: try them and keep the ones that write for you.',
                ),
              ),
              if (permissive)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final host in [
                      ...p.marked,
                      ...p.companies.where((c) => !p.marked.contains(c)),
                    ])
                      identifiedControl(
                        'keep.provider.host.$host',
                        FilterChip(
                          label: Text(host),
                          selected: hosts.contains(host),
                          onSelected: (on) => setState(
                            () => on ? hosts.add(host) : hosts.remove(host),
                          ),
                        ),
                      ),
                  ],
                ),
            ] else
              identifiedControl(
                'keep.provider.permissive',
                switchRow(
                  'Permissive',
                  permissive,
                  (v) => setState(() => permissive = v),
                  padding: EdgeInsets.zero,
                  detail:
                      'Your own note that this provider writes adult fiction without refusing. Keep shows it where you choose a model.',
                ),
              ),
            if (p != null)
              ExpansionTile(
                title: const Text('Research and configuration'),
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.symmetric(vertical: Space.l),
                children: [
                  SelectableText(
                    [
                      p.json['researched'],
                      ...?p.json['sources'],
                      ?p.json['notes'],
                    ].join('\n'),
                  ),
                  const SizedBox(height: controlGap),
                  actionButton('Edit configuration JSON', jsonEditor),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

// Ordering is editorial data keyed by provider and role. An owner can save an
// empty list. Only a missing preference inherits the shipped list, and
// refreshing the live catalog never rewrites either list.
String _recommendationKey(String provider, ModelRole role) =>
    'recommend.${role.label}.$provider';

typedef ModelShortlist = ({String? saved, List<String> ids});

Stream<ModelShortlist> recommendations(
  Vault vault,
  String provider,
  ModelRole role,
) => vault.db
    .watch(
      'SELECT value FROM preferences WHERE key=?',
      parameters: [_recommendationKey(provider, role)],
    )
    .asyncMap((rows) async {
      final saved = rows.firstOrNull?['value'] as String?;
      if (saved != null) {
        return (saved: saved, ids: const LineSplitter().convert(saved));
      }
      final data = await rootBundle.loadString(
        'assets/model-recommendations.tsv',
      );
      return (
        saved: null,
        ids: [
          for (final line in const LineSplitter().convert(data))
            if (line.startsWith('${role.label}\t$provider\t'))
              line.split('\t').last,
        ],
      );
    });

typedef ModelChoice = (ProviderAccount, CatalogModel);

final _breaks = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
String _compact(String value) => value.toLowerCase().replaceAll(_breaks, '');
List<String> modelTerms(String query) =>
    query.toLowerCase().split(_breaks).where((t) => t.isNotEmpty).toList();

class ModelIndex {
  final String words;
  ModelIndex(String text) : words = _compact(text);
  bool matches(List<String> terms) => terms.every(words.contains);
}

// Presentation only. The full provider ID always owns selection and routing.
String variantGroup(String id) {
  final leaf = id.split('/').last.split(':').first;
  final version = leaf.replaceFirst(
    RegExp(
      r'[-_](?:non[-_]?thinking|thinking|reasoning|uncensored|abliterated)$',
      caseSensitive: false,
    ),
    '',
  );
  return ModelLabel.parse(version).identity;
}

enum ModelGrouping {
  family('Model family'),
  creator('Creator'),
  host('Host');

  final String label;
  const ModelGrouping(this.label);
}

// Match a family in the model name, including a derivative like EVA-Qwen2.5.
// A description can identify a renamed fine-tune, but comparisons and teacher
// models in free prose are not reliable lineage.
const _families = [
  'Gemma',
  'Qwen',
  'Llama',
  'DeepSeek',
  'MiMo',
  'Kimi',
  'GLM',
  'MiniMax',
  'GPT',
  'Claude',
  'Gemini',
  'Grok',
  'Mistral',
  'Ministral',
  'Nemotron',
  'Granite',
  'Phi',
];
final _familyName = RegExp(
  r'(?:^|[^a-z0-9])(' + _families.join('|') + r')(?=$|[^a-z])',
  caseSensitive: false,
);
final _baseName = RegExp(
  r'(?:based on|built on|fine[- ]?tune(?:d)? (?:of|from|on)|derived from)\s+(?:[\w.-]+/)?(' +
      _families.join('|') +
      r')(?=$|[^a-z])|(?:^|\s)(' +
      _families.join('|') +
      r')(?=$|[^a-z])[\d. -]*(?:\d+[bm]\s*)?(?:fine[- ]?tune|derivative|adaptation)',
  caseSensitive: false,
);

String modelFamily(CatalogModel model) {
  final leaf = model.id.split('/').last.split(':').first;
  final named = _familyName.firstMatch(leaf);
  final base = named == null
      ? _baseName.firstMatch(model.description ?? '')
      : null;
  final name = named?.group(1) ?? base?.group(1) ?? base?.group(2);
  if (name != null) {
    return _families.firstWhere((f) => f.toLowerCase() == name.toLowerCase());
  }
  final word = leaf.split(_breaks).where((s) => s.isNotEmpty).firstOrNull;
  return word ?? 'Other';
}

String modelCreator(CatalogModel model) {
  final creator = model.id.contains('/')
      ? model.id.split('/').first
      : model.owner;
  return creator == null || creator.isEmpty ? 'Unknown creator' : creator;
}

class _Offer {
  final ProviderAccount account;
  final CatalogModel model;
  final HostRoute route;
  final Map<HostKey, Map> metrics;
  _Offer(this.account, this.model, this.route, this.metrics);
  late final label = ModelLabel.parse(model.id);
  late final family = modelFamily(model);
  late final creator = modelCreator(model);
  late final index = ModelIndex(
    [
      model.id,
      family,
      creator,
      label.display,
      model.category,
      model.group,
      account.config.name,
      account.config.id,
      account.config.endpoint.host,
    ].whereType<String>().join(' '),
  );
  late final hosts = {
    for (final tag in route.eligible)
      tag: ModelIndex('$tag ${route.company(tag)}'),
  };
  late final all = ModelIndex([index.words, ...route.tags].join(' '));
  Iterable<String> sections(
    ModelGrouping grouping,
    List<String> terms,
    _Filters filters,
  ) sync* {
    if (grouping != ModelGrouping.host) {
      if (all.matches(terms)) {
        yield grouping == ModelGrouping.family ? family : creator;
      }
      return;
    }
    final hostTerms = terms.where((t) => !index.words.contains(t)).toList();
    final seen = <String>{};
    for (final entry in hosts.entries) {
      final company = route.company(entry.key);
      if (entry.value.matches(hostTerms) &&
          filters.allowsTag(this, entry.key) &&
          seen.add(company)) {
        yield company;
      }
    }
  }

  late final popularity = model.tokens ?? 0;
  String get published => [
    if (model.inputPrice != null || model.outputPrice != null)
      'List USD / 1M · in ${model.inputPrice ?? "—"} · out ${model.outputPrice ?? "—"}',
    if (model.firstMs != null) 'Reported first token ${model.firstMs} ms',
    if (model.totalMs != null) 'Reported completion ${model.totalMs} ms',
  ].join(' · ');
}

class _Catalog {
  final List<_Offer> offers;
  final List<String> errors;
  _Catalog(this.offers, this.errors);
  late final popular =
      (offers
              .where((o) => o.model.available != false && o.popularity > 0)
              .toList()
            ..sort((a, b) => b.popularity.compareTo(a.popularity)))
          .take(12)
          .toList();
}

class _Filters {
  bool online = false, vision = false, thinking = false;
  String context = '', price = '', speed = '', host = '';
  bool get active =>
      online ||
      vision ||
      thinking ||
      [context, price, speed, host].any((s) => s.isNotEmpty);
  _Filters copy() => _Filters()
    ..online = online
    ..vision = vision
    ..thinking = thinking
    ..context = context
    ..price = price
    ..speed = speed
    ..host = host;
  bool allows(_Offer o) {
    final m = o.model;
    if (online && (m.available != true || o.route.eligible.isEmpty) ||
        vision && m.vision != true ||
        thinking && m.thinking != true) {
      return false;
    }
    if (context.isNotEmpty && (m.context ?? 0) < int.parse(context)) {
      return false;
    }
    if (price.isNotEmpty &&
        (m.outputPrice ?? double.infinity) > double.parse(price)) {
      return false;
    }
    if (speed.isEmpty && host.isEmpty) return true;
    return o.route.eligible.any((tag) => allowsTag(o, tag));
  }

  bool allowsTag(_Offer o, String tag) =>
      _compact(tag).contains(_compact(host)) &&
      (speed.isEmpty ||
          (percentile(o.metrics[o.route.key(tag)]?['rates'] ?? '[]', .5) ??
                  -1) >=
              double.parse(speed));
}

// Catalog discovery is optional. A provider without a catalog may still
// accept an explicit model ID; filtering and popularity are presentation,
// not the authority for a selected model's availability or credentials.
// Keep browse separate from saving a route so loading or refreshing the
// catalog never silently selects a new backend.
class ModelPicker extends StatefulWidget {
  final ProviderAccount account;
  final List<ProviderAccount>? accounts;
  final Vault vault;
  final ModelRole role;
  final String? selected;
  const ModelPicker(
    this.account,
    this.vault,
    this.role, {
    this.selected,
    this.accounts,
    super.key,
  });
  @override
  State<ModelPicker> createState() => _PickerState();
}

class _PickerState extends State<ModelPicker> {
  late var catalog = loadCatalog();
  late final key = _recommendationKey(widget.account.config.id, widget.role);
  late final preferred = recommendations(
    widget.vault,
    widget.account.config.id,
    widget.role,
  );

  Future<_Catalog> loadCatalog({bool refresh = false}) async {
    final errors = <String>[];
    final db = widget.vault.db;
    final rules = await HostRules.read(db);
    final metrics = {
      for (final row in await db.getAll(hostSummary))
        if (row['host'] != null) hostKey(row): row,
    };
    final lists = await Future.wait(
      (widget.accounts ?? [widget.account]).map((a) async {
        try {
          final offers = [
            for (final m in await a.models(refresh: refresh))
              if (a.offers(m.id)) _Offer(a, m, rules.route(a, m.id), metrics),
          ];
          if (ProviderAccount.statusProblems[a.config.id] case final missing?
              when offers.isNotEmpty) {
            errors.add('${a.config.name} · $missing');
          }
          return offers;
        } catch (e) {
          errors.add('${a.config.name} · ${failureText(e)}');
          return <_Offer>[];
        }
      }),
    );
    return _Catalog(lists.expand((group) => group).toList(), errors);
  }

  String get listName => switch (widget.role) {
    ModelRole.actor => 'Fabulous Five',
    ModelRole.director => 'Studious Several',
    ModelRole.soul => 'Soul Shortlist',
  };
  Future<void> editList(ModelShortlist opened) async {
    await editText(
      context,
      listName,
      opened.ids.join('\n'),
      distinctLines,
      label: 'Model IDs in preference order',
      commit: (draft) async {
        final changed = await widget.vault.db.writeTransaction((tx) async {
          final saved = await tx.execute(
            '''INSERT INTO preferences SELECT ?,? WHERE
               (SELECT value FROM preferences WHERE key=?) IS ?
               ON CONFLICT(key) DO UPDATE SET value=excluded.value RETURNING key''',
            [key, draft, key, opened.saved],
          );
          if (saved.isNotEmpty) await Vault.answered(tx, key);
          return saved;
        });
        if (changed.isEmpty) {
          throw StateError(
            'This list changed. Reopen it to review the latest choices.',
          );
        }
        return true;
      },
    );
  }

  final search = TextEditingController();
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  String query = '';
  String mode = 'All';
  ModelGrouping grouping = ModelGrouping.family;
  final opened = <String>{};
  var filters = _Filters();
  void refresh({bool remote = true}) =>
      setState(() => catalog = loadCatalog(refresh: remote));

  Future<void> filter() async {
    final draft = filters.copy();
    String? error;
    final result = await dialog<_Filters>(
      context,
      edge: true,
      (ctx) => StatefulBuilder(
        builder: (ctx, change) {
          Widget toggle(String label, bool value, ValueChanged<bool> apply) =>
              SwitchListTile(
                title: Text(label),
                contentPadding: EdgeInsets.zero,
                value: value,
                onChanged: (v) => change(() => apply(v)),
              );
          Widget input(
            String label,
            String value,
            ValueChanged<String> apply, {
            bool text = false,
          }) => TextFormField(
            initialValue: value,
            keyboardType: text
                ? TextInputType.text
                : const TextInputType.numberWithOptions(decimal: true),
            textAlignVertical: LabelledField.text,
            decoration: InputDecoration(labelText: label),
            onChanged: (v) => apply(v.trim()),
          );
          return editorDialog(
            ctx,
            title: 'Filter models',
            action: 'Apply',
            problem: error,
            extra: [
              actionButton('Reset', () => Navigator.pop(ctx, _Filters())),
            ],
            save: () {
              if (draft.context.isNotEmpty &&
                      (int.tryParse(draft.context) ?? -1) < 0 ||
                  [draft.price, draft.speed].where((v) => v.isNotEmpty).any((
                    v,
                  ) {
                    final n = double.tryParse(v);
                    return n == null || !n.isFinite || n < 0;
                  })) {
                change(
                  () => error =
                      'Enter nonnegative limits and a whole context size.',
                );
                return;
              }
              Navigator.pop(ctx, draft);
            },
            fields: [
              toggle('Reported online', draft.online, (v) => draft.online = v),
              toggle('Image input', draft.vision, (v) => draft.vision = v),
              toggle('Reasoning', draft.thinking, (v) => draft.thinking = v),
              input(
                'Eligible host',
                draft.host,
                (v) => draft.host = v,
                text: true,
              ),
              countField(
                null,
                'Smallest context, in tokens',
                draft.context,
                (v) => draft.context = v,
              ),
              input(
                'Highest price, in USD per 1M output tokens',
                draft.price,
                (v) => draft.price = v,
              ),
              input(
                'Slowest measured speed, in tokens per second',
                draft.speed,
                (v) => draft.speed = v,
              ),
            ],
          );
        },
      ),
    );
    if (mounted && result != null) setState(() => filters = result);
  }

  Widget offer(_Offer o) {
    final m = o.model, a = o.account, r = o.route;
    final selected =
        a.config.id == widget.account.config.id && m.id == widget.selected;
    return Card(
      color: control,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('${a.label} · ${a.config.id}', style: heading),
                ),
                if (selected)
                  const Icon(Icons.check, semanticLabel: 'Selected'),
              ],
            ),
            if (m.details.isNotEmpty) Text(m.details),
            if (o.published.isNotEmpty) Text(o.published, style: technical),
            const SizedBox(height: 8),
            Text(
              r.description,
              style: TextStyle(color: r.problem == null ? null : danger),
            ),
            for (final k in r.tags.map(r.key).toSet())
              if (o.metrics[k] case final row?)
                Text(
                  '${k.host} · ${hostStatus(r.rules.blocked(k), row)} · ${observed(row)}',
                  style: technical,
                )
              else if (r.rules.blocked(k) case final block?)
                Text(
                  '${k.host} · ${hostStatus(block, null)} · ${block.reason}',
                  style: technical,
                ),
            if (r.tags.every((t) => !o.metrics.containsKey(r.key(t))) &&
                r.eligible.isNotEmpty)
              const Text('Unmeasured', style: technical),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                if (a.config.router)
                  actionButton(
                    'Benchmark hosts',
                    () => benchmarkHosts(context, widget.vault, a, m.id),
                  ),
                actionButton('Serving hosts', () async {
                  await manageRoute(context, widget.vault, a, m.id);
                  if (mounted) refresh(remote: false);
                }, icon: Icons.dns_outlined),
                FilledButton(
                  onPressed: r.problem != null
                      ? null
                      : () => Navigator.pop(context, (a, m)),
                  child: const Text('Select'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget browse(_Catalog catalog, AsyncSnapshot<ModelShortlist> picks) {
    final ids = picks.data?.ids ?? const <String>[];
    final preferred = {
      for (final o in catalog.offers)
        if (o.account.config.id == widget.account.config.id) o.model.id: o,
    };
    final terms = modelTerms(query);
    final source = switch (mode) {
      'Popular' => catalog.popular,
      'Shortlist' => [for (final id in ids) ?preferred[id]],
      _ => catalog.offers,
    };
    final groups = <String, Map<String, List<_Offer>>>{};
    final labels = <String, String>{};
    final unique = <String>{};
    for (final o in source) {
      if (!filters.allows(o) || mode != 'All' && !o.all.matches(terms)) {
        continue;
      }
      for (final section
          in mode == 'All' ? o.sections(grouping, terms, filters) : [mode]) {
        final family = section.toLowerCase();
        labels.putIfAbsent(family, () => section);
        ((groups[family] ??= {})[o.model.id] ??= []).add(o);
        unique.add(o.model.id);
      }
    }
    final total = unique.length;
    final families = groups.keys.toList()..sort();
    final rows = <WidgetBuilder>[];
    void flip(String id) => setState(() {
      if (!opened.remove(id)) opened.add(id);
    });
    // The arrow alone does not tell a screen reader whether a row is open.
    Widget fold(bool open, Widget row) => MergeSemantics(
      child: Semantics(expanded: open, child: row),
    );
    for (final family in families) {
      final models = groups[family]!;
      final familyKey = 'family/$family';
      final expanded =
          mode != 'All' ||
          ((terms.isNotEmpty || families.length == 1) !=
              opened.contains(familyKey));
      if (mode == 'All') {
        rows.add(
          (_) => fold(
            expanded,
            ListTile(
              title: Text(labels[family]!, style: heading),
              trailing: Text('${models.length}', style: technical),
              leading: Icon(expanded ? Icons.expand_more : Icons.chevron_right),
              onTap: () => flip(familyKey),
            ),
          ),
        );
      }
      if (!expanded) continue;
      final keys = models.keys.toList();
      if (mode == 'All') keys.sort();
      final versions = <String, List<String>>{};
      final versionLabels = <String, String>{};
      for (final id in keys) {
        final label = mode == 'All' ? variantGroup(id) : id;
        final group = mode == 'All' ? label.toLowerCase() : id;
        versionLabels.putIfAbsent(group, () => label);
        (versions[group] ??= []).add(id);
      }
      for (final version in versions.entries) {
        if (version.value.length > 1) {
          final groupKey = 'variants/$family/${version.key}';
          final visible = terms.isNotEmpty != opened.contains(groupKey);
          rows.add(
            (_) => fold(
              visible,
              ListTile(
                title: Text(versionLabels[version.key]!),
                trailing: Text(
                  '${version.value.length} variants',
                  style: technical,
                ),
                leading: Icon(
                  visible ? Icons.expand_more : Icons.chevron_right,
                ),
                onTap: () => flip(groupKey),
              ),
            ),
          );
          if (!visible) continue;
        }
        for (final id in version.value) {
          final offers = models[id]!;
          final key = 'model/$family/$id';
          final show =
              (total == 1 && families.length == 1) != opened.contains(key);
          rows.add(
            (_) => fold(
              show,
              ListTile(
                leading: Icon(show ? Icons.expand_more : Icons.chevron_right),
                title: Text(offers.first.label.display),
                subtitle: Text(
                  [
                    id,
                    offers.map((o) => o.account.config.name).join(' · '),
                  ].join('\n'),
                  style: technical,
                ),
                onTap: () => flip(key),
              ),
            ),
          );
          if (show) {
            for (final o in offers) {
              rows.add((_) => offer(o));
            }
          }
        }
      }
    }
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: choiceBand(
                  const ['All', 'Shortlist', 'Popular'],
                  mode,
                  (name) => name,
                  (name) => setState(() {
                    mode = name;
                    opened.clear();
                  }),
                ),
              ),
            ),
            actionIcon(
              'Edit $listName',
              Icons.edit_outlined,
              picks.hasData ? () => editList(picks.requireData) : null,
            ),
          ],
        ),
        if (mode == 'All')
          Row(
            children: [
              const Text('Group by'),
              const SizedBox(width: 12),
              Expanded(
                child: inlineChoice(
                  grouping,
                  ModelGrouping.values,
                  (g) => g.label,
                  (g) => setState(() {
                    grouping = g;
                    opened.clear();
                  }),
                  key: const ValueKey('keep.model.grouping'),
                  expand: true,
                ),
              ),
            ],
          ),
        if (catalog.offers.isEmpty)
          Expanded(
            child: catalog.errors.isEmpty
                ? emptyState('This account lists no models.')
                : emptyState(
                    'Keep couldn’t retrieve the model catalog.',
                    detail: catalog.errors.join('\n'),
                    action: actionButton(
                      'Try again',
                      refresh,
                      icon: Icons.refresh,
                    ),
                  ),
          )
        else
          Expanded(
            child: ListView.builder(
              // Serving hosts reloads the catalog, which takes this list off the
              // screen for a moment. The place in it comes back by this key.
              key: PageStorageKey((mode, query, filters, grouping)),
              itemCount: rows.length + 1,
              itemBuilder: (ctx, i) {
                if (i > 0) return rows[i - 1](ctx);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (picks.hasError) problemText(context, picks.error!),
                    for (final error in catalog.errors)
                      problemText(context, error),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        [
                          '$total ${total == 1 ? "model" : "models"}',
                          if (mode == 'All' && grouping == ModelGrouping.host)
                            'Eligible hosts · view only',
                          if (mode == 'Shortlist')
                            '$listName · ${widget.account.label}',
                          if (mode == 'Popular') 'Reported usage · 48 hours',
                          if (filters.active) 'Filtered',
                        ].join(' · '),
                        style: technical,
                      ),
                    ),
                    if (total == 0)
                      Text(
                        mode == 'Popular'
                            ? 'No matching models with published usage.'
                            : mode == 'Shortlist'
                            ? picks.hasData && ids.isEmpty
                                  ? 'Your $listName for ${widget.account.config.name} is empty. Choose Edit $listName to add model IDs.'
                                  : 'No matching models in this shortlist.'
                            : 'No matching models.',
                      ),
                    if (total == 0 && (query.isNotEmpty || filters.active))
                      actionButton(
                        'Clear search and filters',
                        () => setState(() {
                          search.clear();
                          query = '';
                          filters = _Filters();
                        }),
                      ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
    stream: preferred,
    builder: (_, picks) => adaptiveDialog(
      context,
      'Browse models',
      Column(
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(
                child: identifiedControl(
                  'keep.model.search',
                  TextField(
                    controller: search,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: searchDecoration(
                      'Search models, providers, hosts',
                      clear: query.isEmpty
                          ? null
                          : actionIcon(
                              'Clear search',
                              Icons.clear,
                              () => setState(() {
                                search.clear();
                                query = '';
                                opened.clear();
                              }),
                            ),
                    ),
                    onChanged: (v) => setState(() {
                      query = v.trim();
                      mode = 'All';
                      opened.clear();
                    }),
                  ),
                ),
              ),
              actionIcon(
                'Filter models',
                filters.active ? Icons.filter_alt : Icons.tune,
                filter,
              ),
            ],
          ),
          Expanded(
            child: FutureBuilder(
              future: catalog,
              builder: (_, s) {
                if (s.hasError) {
                  return SingleChildScrollView(
                    child: problemText(context, s.error!),
                  );
                }
                if (s.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                return browse(s.requireData, picks);
              },
            ),
          ),
        ],
      ),
      [
        actionButton('Refresh', refresh, icon: Icons.refresh),
        dialogButton(context, 'Close'),
      ],
      width: 760,
      height: 620,
      full:
          Platform.isAndroid ||
          MediaQuery.sizeOf(context).width < 640 ||
          MediaQuery.sizeOf(context).height < 600,
      back: true,
    ),
  );
}
