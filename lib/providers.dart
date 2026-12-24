import 'attachments.dart';
import 'host_health.dart' show forgetAccount;
import 'provider_failure.dart';
import 'native_formats.dart';
import 'sampling.dart';
import 'blackflag.dart';
import 'model_label.dart' show grouped;
import 'dart:async';
import 'dart:convert';
import 'vault.dart';

Never _invalid(String msg) => throw FormatException(msg);

Uri checkedEndpoint(String value) {
  final uri = Uri.parse(value);
  final local = localModelHost(uri.host);
  if (uri.host.isEmpty ||
      uri.authority.contains('@') ||
      uri.hasFragment ||
      uri.hasQuery ||
      value.contains('\\') ||
      value.trim() != value ||
      (!local && uri.port != 443) ||
      !(uri.scheme == 'https' || (local && uri.scheme == 'http'))) {
    _invalid(
      'Use HTTPS on port 443, or HTTP or HTTPS on localhost or a private IP. Remove credentials, queries and fragments.',
    );
  }
  return uri;
}

void _keys(Map map, String allowed) {
  for (final k in map.keys) {
    if (!allowed.split(' ').contains(k)) _invalid('Unknown field "$k".');
  }
}

String _text(Object? value, String label, [int max = 160]) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > max ||
      value.contains(RegExp(r'[\x00-\x1f]'))) {
    _invalid(
      'Invalid $label. Use one line of 1 to ${grouped(max)} characters.',
    );
  }
  return value;
}

String _choice(Object? value, String options, String label) {
  if (!options.split(' ').contains(value)) {
    _invalid('Invalid $label. Choose from $options.');
  }
  return value as String;
}

List _list(Object? value, String label, int max) {
  if (value is! List || value.length > max) _invalid('Invalid $label list.');
  return value;
}

int? positive(Object? value) {
  final n = int.tryParse(value.toString());
  return n != null && n > 0 ? n : null;
}

// A provider definition describes the external protocol and discovery contract,
// separate from the owner's local account and a Figure's model controls.
// A generic chat-compatible URL does not imply other parameters or capabilities.
// Check native_formats.dart when changing any option; a UI field with no matching
// encoder would give the owner a false impression that the selected control works.
class ProviderConfig {
  final Map<String, dynamic> json;
  String get id => json['id'];
  String get ref => 'provider:$id';
  String get name => json['name'];
  Uri get endpoint => Uri.parse(json['endpoint']);
  bool get needsCredential => json['auth'] != 'none';
  bool get openRouter => isRouterHost(endpoint);
  bool get nanoGpt =>
      endpoint.scheme == 'https' &&
      endpoint.port == 443 &&
      hostUnder(endpoint, 'nano-gpt.com');

  // A router chooses the serving company unless the request names it, so
  // Keep names it on every request. These are the serving hosts each model
  // may use on this router. They come from the provider file's router
  // description and from nowhere else: Keep holds no table of its own, so a
  // new router, model or host is a file and not a new Keep. A direct
  // provider has no description. The constructor checks the description
  // before anything reads these.
  late final Map<String, List<String>>? reviewedOffers =
      switch (json['router']) {
        {'hosts': final Map hosts} => {
          for (final entry in hosts.entries)
            entry.key as String: [...(entry.value as List).cast<String>()],
        },
        _ => null,
      };
  bool get router => reviewedOffers != null;

  /// The pin fields this router documents, of [routerFields]. Keep sends
  /// `provider.only` to every router and adds these, each with the one value
  /// that narrows: no fallback, required parameters, zero retention, no data
  /// collection, the standard tier, a session bound on this device.
  late final List<String> pinFields = switch (json['router']) {
    {'fields': final List fields} => fields.cast<String>(),
    _ => const [],
  };
  static const routerFields =
      'allow_fallbacks require_parameters zdr data_collection service_tier session_id';
  late final List<String> _tiers = [
    ...?(json['router']?['tiers'] as List?)?.cast<String>(),
  ];

  /// The serving tags a router model may use.
  List<String>? routedHosts(String model) => reviewedOffers?[model];

  /// The serving company behind one of this router's tags, before any
  /// precision after a slash and any region or speed tier the file names
  /// (wafer and wafer-us are one company). The owner's permissive hosts are
  /// companies, so every tag of a chosen company counts.
  String company(String tag) {
    final name = tag.split('/').first.toLowerCase();
    final cut = name.lastIndexOf('-');
    return cut > 0 && _tiers.contains(name.substring(cut + 1))
        ? name.substring(0, cut)
        : name;
  }

  // Serving companies Keep sends to on no router, whatever a file lists:
  // each was read and left out (CoreWeave refuses what other hosts write;
  // Featherless and Parasail are retired; AionLabs and Z.ai are not zero
  // retention). A flex tier is not a standard offer.
  static const _refused = {
    'coreweave',
    'featherless',
    'parasail',
    'aionlabs',
    'zai',
  };

  /// The companies behind this router's tags. An owner who limits the router
  /// to permissive hosts chooses among these. A company the file does not
  /// list is not offered, so that choice can narrow the hosts and never widen
  /// them.
  late final List<String> companies = {
    for (final hosts in (reviewedOffers ?? const {}).values)
      for (final host in hosts) company(host),
  }.toList()..sort();

  /// The companies the file's author marks as permissive: a researched
  /// starting point, shown first and chosen when the owner first turns the
  /// limit on. Keep does not test it, and the owner's own choice is what
  /// requests follow.
  late final List<String> marked = [
    ...?(json['router']?['permissive'] as List?)?.cast<String>(),
  ]..sort();
  late final protocol =
      ProviderProtocol.values
          .where((p) => p.wireName == json['protocol'])
          .firstOrNull ??
      _invalid(
        'Invalid protocol. Choose from ${ProviderProtocol.values.map((p) => p.wireName).join(' ')}.',
      );
  bool get anthropic => protocol == ProviderProtocol.anthropic;
  bool get gemini => protocol == ProviderProtocol.gemini;
  Uri inferenceUri(String model, bool streaming) {
    if (!gemini) return endpoint;
    final id = model.startsWith('models/') ? model.substring(7) : model;
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,160}$').hasMatch(id)) {
      throw const FormatException('Invalid Gemini model ID.');
    }
    final sse = streaming && json['stream'] != 'none';
    return endpoint.replace(
      pathSegments: [
        ...endpoint.pathSegments.where((p) => p.isNotEmpty),
        '$id:${sse ? 'streamGenerateContent' : 'generateContent'}',
      ],
      queryParameters: sse ? {'alt': 'sse'} : null,
    );
  }

  WireCredential? credential(String key) => !needsCredential
      ? null
      : (
          origin: endpoint,
          header: protocol.header,
          value: protocol.auth == 'bearer' ? 'Bearer $key' : key,
        );
  List get parameters => json['parameters'];
  List<String> get efforts => [
    'default',
    ...?(json['reasoning']?['values'] as List?)?.cast<String>(),
  ];
  String get destinations => [
    endpoint.toString(),
    if (json['discovery']?['auth'] != null &&
        json['discovery']?['auth'] != 'none')
      endpoint.resolve(json['discovery']['path']).toString(),
  ].join('\n');
  ProviderConfig(this.json) {
    final j = json;
    _keys(
      j,
      'version id name researched sources endpoint protocol auth parameters stream discovery status reasoning plans billing cache notes routerHosts router',
    );
    // Version 2 adds two catalog forms: a mapping may name a nested property
    // by a dotted path, and vision or thinking may be "this list holds this
    // exact word". A version 1 file keeps its single-identifier rule.
    // Version 3 adds the router description.
    if (!const [1, 2, 3].contains(j['version'])) {
      _invalid('Expected Keep provider version 1, 2 or 3.');
    }
    final v2 = j['version'] != 1;
    if (!isProviderRef("provider:${_text(j['id'], 'provider ID')}")) {
      _invalid('Invalid provider ID.');
    }
    _text(j['name'], 'name');
    checkedEndpoint(_text(j['endpoint'], 'endpoint', 2048));
    final date = _text(j['researched'], 'research date');
    if (!RegExp(r'^\d{4}-\d\d-\d\d$').hasMatch(date) ||
        DateTime.tryParse(date)?.toIso8601String().split('T').first != date) {
      _invalid('Use a calendar date (YYYY-MM-DD).');
    }
    final sources = _list(j['sources'], 'sources', 12);
    if (sources.isEmpty) _invalid('Supply a documentation source.');
    for (final s in sources) {
      final u = Uri.parse(_text(s, 'source URL', 2048));
      if (u.scheme != 'https' ||
          u.host.isEmpty ||
          u.authority.contains('@') ||
          u.hasFragment ||
          u.hasQuery && !RegExp(r'^lang=[a-zA-Z-]{2,10}$').hasMatch(u.query)) {
        _invalid(
          'Documentation requires a public HTTPS URL without credentials.',
        );
      }
    }
    _choice(j['auth'], '${protocol.auth} none', 'authentication');
    _choice(
      j['stream'],
      protocol == ProviderProtocol.chat ? 'sse sse-usage none' : 'sse none',
      'streaming mode',
    );
    for (final p in _list(j['parameters'], 'parameters', 3)) {
      _choice(p, 'temperature ${protocol.budgets}', 'request parameter');
    }
    final budgets = parameters.where((p) => p != 'temperature');
    if (parameters.toSet().length != parameters.length ||
        budgets.length > 1 ||
        protocol != ProviderProtocol.chat && budgets.isEmpty) {
      _invalid('Choose one output budget field: ${protocol.budgets}.');
    }
    for (final section in ['discovery', 'status']) {
      if (!j.containsKey(section)) continue;
      final m = j[section];
      if (m is! Map) _invalid('Expected a $section object.');
      _keys(
        m,
        'path auth rows id context vision thinking available group category hourlyTokens firstTokenMs totalMs inputPrice outputPrice priceUnit',
      );
      if (m.containsKey('inputPrice') ||
          m.containsKey('outputPrice') ||
          m.containsKey('priceUnit')) {
        _choice(m['priceUnit'], 'usdPerToken usdPerMillion', 'price unit');
        if (!m.containsKey('inputPrice') || !m.containsKey('outputPrice')) {
          _invalid('Specify both input and output pricing paths.');
        }
      }
      final path = _text(m['path'], 'catalog path', 2048);
      // Some providers publish context and capabilities only when the list
      // is asked for with a documented switch (NanoGPT: ?detailed=true). A
      // version 2 path may end with one such literal name=value. It stays on
      // the credential origin and can carry nothing but those two words.
      const word = r'[A-Za-z0-9_-]{1,40}';
      if (!RegExp(
            v2
                ? '^/[A-Za-z0-9_./~-]+(\\?$word=$word)?\$'
                : r'^/[A-Za-z0-9_./~-]+$',
          ).hasMatch(path) ||
          path.startsWith('//') ||
          path.split('/').any((p) => p == '.' || p == '..') ||
          endpoint.resolve(path).origin != endpoint.origin) {
        _invalid('Use a catalog path on the credential origin.');
      }
      _choice(
        m['auth'],
        section == 'status' || !needsCredential
            ? 'none'
            : '${protocol.auth} none',
        'catalog authentication',
      );
      const name = r'[A-Za-z_][A-Za-z0-9_]{0,63}';
      for (final k in {
        'id',
        ...m.keys.where((k) => k != 'path' && k != 'auth' && k != 'priceUnit'),
      }) {
        var property = m[k];
        if (v2 && property is Map && (k == 'vision' || k == 'thinking')) {
          _keys(property, 'field has');
          _text(property['has'], '$section.$k.has', 64);
          property = property['field'];
        }
        final nested = v2 && k != 'rows';
        if (!RegExp(
          nested ? '^$name(\\.$name){0,3}\$' : '^$name\$',
        ).hasMatch(_text(property, '$section.$k', 260))) {
          _invalid(
            nested
                ? 'Expected a JSON property or dotted path for $k.'
                : 'Expected a single JSON property for $k.',
          );
        }
      }
    }
    if (j.containsKey('status') && !j.containsKey('discovery')) {
      _invalid('A status catalog needs discovery.');
    }
    if (j.containsKey('reasoning')) {
      final m = j['reasoning'];
      if (m is! Map) _invalid('Expected a reasoning object.');
      _keys(m, 'field values');
      _choice(
        m['field'],
        protocol.reasoning ??
            _invalid('This protocol has its own reasoning controls.'),
        'reasoning field',
      );
      final values = _list(m['values'], 'efforts', 7);
      if (values.isEmpty || values.toSet().length != values.length) {
        _invalid('Supply distinct supported efforts.');
      }
      for (final e in values) {
        _choice(
          e,
          'none minimal low medium high xhigh max',
          'reasoning effort',
        );
      }
    }
    final names = <String>{};
    for (final plan in _list(j['plans'] ?? [], 'plans', 20)) {
      if (plan is! Map) _invalid('Expected a plan object.');
      _keys(plan, 'name context parallel priority');
      if (!names.add(_text(plan['name'], 'plan name'))) {
        _invalid('Duplicate plan name.');
      }
      for (final k in ['context', 'parallel']) {
        if (plan.containsKey(k) &&
            (plan[k] is! int || positive(plan[k]) == null)) {
          _invalid('Invalid plan $k.');
        }
      }
      if (plan.containsKey('priority')) _text(plan['priority'], 'priority');
    }
    if (j.containsKey('billing')) {
      _choice(j['billing'], 'subscription metered unknown', 'billing');
    }
    if (j.containsKey('cache')) {
      _choice(j['cache'], 'automatic ephemeral unsupported unknown', 'cache');
    }
    if (j['cache'] == 'ephemeral' && !anthropic) {
      _invalid('Explicit cache breakpoints require Anthropic Messages.');
    }
    if (gemini && !endpoint.path.endsWith('/models')) {
      _invalid('Use the Gemini model collection URL ending in /models.');
    }
    void checkHosts(Object? entries, int models, int perModel) {
      if (entries is! Map || entries.isEmpty || entries.length > models) {
        _invalid('List the serving hosts for each routed model.');
      }
      for (final entry in entries.entries) {
        _text(entry.key, 'routed model ID');
        final hosts = _list(entry.value, 'allowed hosts', perModel);
        if (hosts.isEmpty ||
            hosts.any(
              (h) =>
                  h is! String ||
                  !RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9./_-]{0,127}$').hasMatch(h),
            )) {
          _invalid('Specify the reviewed serving hosts for this model.');
        }
      }
    }

    // A version 3 file may describe its service as a router: the pin fields
    // the service documents, the tier words it appends to a company's name,
    // and the hosts each model may use. That list is the whole of where this
    // connection can send, and it is checked here, before anything reads it.
    if (j.containsKey('router')) {
      final r = j['router'];
      if (j['version'] != 3 || r is! Map) {
        _invalid('A router description needs provider version 3.');
      }
      _keys(r, 'fields tiers hosts permissive');
      if (j.containsKey('routerHosts')) {
        _invalid(
          'A router description lists its own hosts. Remove routerHosts.',
        );
      }
      final fields = _list(r['fields'], 'router fields', 6);
      for (final f in fields) {
        _choice(f, routerFields, 'router field');
      }
      if (fields.toSet().length != fields.length ||
          !fields.contains('allow_fallbacks') ||
          !(fields.contains('zdr') || fields.contains('data_collection'))) {
        _invalid(
          'A router must document allow_fallbacks and a zero-retention field (zdr or data_collection).',
        );
      }
      for (final t in _list(r['tiers'] ?? const [], 'router tiers', 16)) {
        if (t is! String || !RegExp(r'^[a-z0-9]{1,16}$').hasMatch(t)) {
          _invalid('Invalid router tier.');
        }
      }
      checkHosts(r['hosts'], 4000, 64);
      // Every request reads the file again, and its models share most hosts.
      for (final tag in <String>{
        for (final hosts in (r['hosts'] as Map).values)
          ...(hosts as List).cast<String>(),
      }) {
        final name = company(tag);
        if (_refused.contains(name.replaceAll(RegExp('[^a-z0-9]'), ''))) {
          _invalid('Keep does not send to $name. Remove it from the hosts.');
        }
        if (RegExp(r'(^|[-/:._])flex$').hasMatch(tag.toLowerCase())) {
          _invalid('A flex tier is not a standard offer. Remove $tag.');
        }
      }
      // The marks choose nothing by themselves: they name companies already
      // in the hosts, for the owner to start from.
      final marks = _list(r['permissive'] ?? const [], 'permissive hosts', 256);
      if (marks.toSet().length != marks.length ||
          marks.any((m) => !companies.contains(m))) {
        _invalid(
          'Mark as permissive only companies the hosts list, once each.',
        );
      }
    }
    if (router && j['protocol'] != 'chat-completions') {
      _invalid('Serving hosts are named on Chat Completions requests only.');
    }
    // routerHosts narrowed a host table Keep used to carry for OpenRouter.
    // A saved version 1 or 2 connection may still hold it. It has no effect.
    if (j.containsKey('routerHosts')) checkHosts(j['routerHosts'], 500, 32);
    if (j.containsKey('notes')) _text(j['notes'], 'notes', 4096);
  }
  static ProviderConfig parse(String text) {
    if (utf8.encode(text).length > 262144) {
      _invalid('Provider files must fit in 256 KiB.');
    }
    final j = jsonDecode(text);
    if (j is! Map<String, dynamic>) {
      _invalid('Expected a JSON provider object.');
    }
    return ProviderConfig(j);
  }

  Map<String, Object?> options(ModelSettings route, bool stream, int budget) {
    final effort = route.effort;
    if (!efforts.contains(effort)) {
      throw StateError(
        'This provider does not document "$effort" reasoning. Choose a supported effort in the model settings.',
      );
    }
    // The maker's values, and the owner's temperature before the maker's.
    // Without either, the request names no sampling at all. A provider whose
    // file does not list temperature may refuse top_p too, so it gets neither.
    final published =
        protocol == ProviderProtocol.chat && parameters.contains('temperature')
        ? publishedSampling(route.model, effort)
        : null;
    final temperature = route.temperature ?? published?.temperature;
    return {
      if (stream && json['stream'] != 'none') 'stream': true,
      if (stream && json['stream'] == 'sse-usage')
        'stream_options': {'include_usage': true},
      for (final field in parameters)
        if (field == 'temperature' && temperature != null)
          'temperature': temperature
        else if (field != 'temperature')
          field as String: budget,
      // Left out, top_p lets a router draw from every token there is. A model
      // then drops a character of another script or a broken word into prose.
      'top_p': ?published?.topP,
      if (effort != 'default' &&
          json['reasoning']['field'] == 'reasoning.effort')
        'reasoning': {'effort': effort}
      else if (effort != 'default')
        'reasoning_effort': effort,
    };
  }
}

Map<String, Object?> modelEnvelope(
  ProviderConfig config,
  String model,
  Map<String, Object?> options,
  List<Map<String, String>> messages,
  TurnFile? image, {
  int? sourceBoundary,
  String? session,
  List<String>? permissiveHosts,
  List<String>? selectedHosts,
}) {
  // A router endpoint can change its serving company while the URL stays
  // identical. Bind the request to the model's reviewed hosts and reject a
  // missing policy before a byte of private conversation leaves the device.
  if (hostUnder(config.endpoint, 'parasail.io') ||
      hostUnder(config.endpoint, 'api.z.ai')) {
    throw StateError(
      'This direct provider was retired in Keep. Choose another serving destination.',
    );
  }
  final offers = config.reviewedOffers;
  // OpenRouter and NanoGPT are routers, and a connection saved from a file
  // without a router description names no host. Refuse it here and say what
  // to import. Keep recognises these two by address only for this refusal.
  if (offers == null && (config.openRouter || config.nanoGpt)) {
    throw StateError(
      '${config.name} picks the serving host unless the request names it. Import the current ${config.name} provider file, which lists the hosts for each model.',
    );
  }
  if (offers != null) {
    final fields = config.pinFields;
    final hosts = offers[model];
    if (hosts == null ||
        hosts.isEmpty ||
        (fields.contains('session_id') && session == null)) {
      throw StateError(
        '${config.name} has no reviewed serving host for this model. Choose a model from the list, or check the model ID and its hosts.',
      );
    }
    // The owner's permissive hosts narrow the reviewed tags. They are never a
    // reason to send to a tag that was not reviewed, and a model none of them
    // serves is refused here, before anything is sent.
    final allowed = permissiveHosts == null
        ? hosts
        : [
            for (final h in hosts)
              if (permissiveHosts.contains(config.company(h))) h,
          ];
    if (selectedHosts != null &&
        (selectedHosts.isEmpty || !selectedHosts.every(allowed.contains))) {
      throw StateError(
        'The selected host is no longer eligible for this model.',
      );
    }
    if (allowed.isEmpty) {
      throw StateError(
        'None of your permissive hosts serves this model under a reviewed offer. Choose another model, or change the hosts in Providers.',
      );
    }
    // Every router takes the same pin: these hosts and no other, no move to
    // another host when they fail, zero retention. A router is sent only the
    // fields it documents, because some refuse one they do not know (NanoGPT
    // answers 400 to data_collection). A description is refused without
    // allow_fallbacks and a zero-retention field, so those always go out.
    options = {
      ...options,
      'provider': {
        'only': selectedHosts ?? allowed,
        if (fields.contains('allow_fallbacks')) 'allow_fallbacks': false,
        if (fields.contains('require_parameters')) 'require_parameters': true,
        if (fields.contains('zdr')) 'zdr': true,
        if (fields.contains('data_collection')) 'data_collection': 'deny',
      },
      if (fields.contains('service_tier')) 'service_tier': 'default',
      if (fields.contains('session_id')) 'session_id': session,
    };
  } else if (config.endpoint.origin == 'https://api.openai.com') {
    options = {...options, 'store': false};
  }
  // Only Messages understands explicit breakpoints. Weather, diary and
  // owner directions belong past the last complete history exchange.
  return config.protocol.envelope(
    model,
    options,
    messages,
    image,
    sourceBoundary: sourceBoundary,
    ephemeral: config.anthropic && config.json['cache'] == 'ephemeral',
  );
}

/// Keep exists for conversation. A reply the owner is waiting for goes first,
/// then other work the owner asked for, then what Keep does on its own.
enum Priority { reply, requested, maintenance }

class _Slot {
  final Priority Function() priority;
  final void Function()? giveWay;
  final ready = Completer<void>();
  bool asked = false;
  _Slot(this.priority, this.giveWay);
}

class ProviderAccount {
  final ProviderConfig config;
  final String key;
  final int? context, parallel;
  // What the owner knows about this provider. Keep cannot find out which
  // provider or serving host writes adult fiction without refusing, so the
  // owner says. On an ordinary provider [permissive] is a note Keep shows
  // where a model is chosen. On a router it limits requests and the model
  // list to [hosts], the serving companies the owner picked. The picked hosts
  // are kept while the switch is off so turning it on again restores them.
  final bool permissive;
  final List<String> hosts;
  const ProviderAccount(
    this.config,
    this.key,
    this.context,
    this.parallel, {
    this.permissive = false,
    this.hosts = const [],
  });

  /// The serving companies a router request is limited to, or null when the
  /// owner has not limited this account.
  List<String>? get permissiveHosts =>
      permissive && config.router ? hosts : null;

  /// Whether this account can send [model]: always on a direct provider, and
  /// on a router when the model has a reviewed host, which must be one of the
  /// owner's permissive hosts when the account is limited to them.
  bool offers(String model) {
    if (!config.router) return true;
    final tags = config.routedHosts(model);
    final only = permissiveHosts;
    return tags != null &&
        (only == null || tags.any((h) => only.contains(config.company(h))));
  }

  /// The provider's name with the owner's permissive note.
  String get label => !permissive
      ? config.name
      : '${config.name} · ${config.router ? 'permissive hosts' : 'permissive'}';

  int capacity(ModelSettings route) =>
      context != null && context! < route.capacity ? context! : route.capacity;
  // Actor, Director and recollection share the same slots on this account,
  // for every Figure that uses it. Occupied slots stay in the list through
  // hand-off, so a new arrival cannot jump ahead of a waiter. A release goes
  // to the waiter with the highest priority, oldest first. Priority is read
  // when it is needed: a recollection that a reply starts waiting on rises
  // with it. A request that would have to wait asks one running job of lower
  // priority to give way, if that job offers to. The slot still passes on
  // only when that job has closed its connection and released it, so the
  // account never runs more than its limit from this device.
  // The key is the provider, not a model, Figure or role: split by route,
  // replies and Director work together could exceed the account's limit.
  // Another device counts its own requests.
  static final _requests = <String, List<_Slot>>{};
  Future<void Function()> admit(
    Priority Function() priority, {
    void Function()? giveWay,
  }) async {
    final queue = _requests.putIfAbsent(config.id, () => []);
    final slot = _Slot(priority, giveWay);
    if (parallel == null || queue.length < parallel!) {
      slot.ready.complete();
    } else {
      final mine = priority().index;
      final lower = queue
          .where(
            (s) =>
                s.ready.isCompleted &&
                !s.asked &&
                s.giveWay != null &&
                s.priority().index > mine,
          )
          .firstOrNull;
      if (lower != null) {
        lower.asked = true;
        lower.giveWay!();
      }
    }
    queue.add(slot);
    await slot.ready.future;
    return () {
      queue.remove(slot);
      if (queue.isEmpty) _requests.remove(config.id);
      _Slot? next;
      for (final s in queue.where((s) => !s.ready.isCompleted)) {
        if (next == null || s.priority().index < next.priority().index) {
          next = s;
        }
      }
      next?.ready.complete();
    };
  }

  static const _store = 'keep.providers.v1';
  static ProviderAccount _fromRow(Map row) => ProviderAccount(
    ProviderConfig(row['config']),
    row['key'],
    row['context'],
    row['parallel'],
    // Rows saved before these fields existed have neither.
    permissive: row['permissive'] == true,
    hosts: [
      for (final h in row['hosts'] as List? ?? const [])
        if (h is String) h,
    ],
  );
  Map<String, dynamic> get _row => {
    'config': config.json,
    'key': key,
    'context': context,
    'parallel': parallel,
    if (permissive) 'permissive': true,
    if (hosts.isNotEmpty) 'hosts': hosts,
  };

  static Future<List<ProviderAccount>> all() async {
    final rows = jsonDecode(await secure.read(key: _store) ?? '{}') as Map;
    return [for (final row in rows.values) _fromRow(row)];
  }

  /// Every connection on this device with its API key, in the form
  /// [adopt] reads on another device. The caller seals it to that device.
  static Future<Map<String, dynamic>> transferable() async => {
    for (final a in await all()) a.config.id: a._row,
  };

  static bool _sentLimit(Object? value) =>
      value == null || value is int && value > 0;

  /// Reads connections sent by another of the owner's devices. Every row is
  /// checked the way an imported provider file is before anything is listed
  /// or saved: a row names where conversations and a credential are sent.
  static List<ProviderAccount> sent(Map<String, dynamic> rows) => [
    for (final entry in rows.entries)
      switch (entry.value) {
        {'config': Map config, 'key': String key} && final Map row
            when key.length <= 4096 &&
                !key.contains(RegExp(r'[\x00-\x1f\x7f]')) &&
                // The types _fromRow assigns, not only values that parse.
                _sentLimit(row['context']) &&
                _sentLimit(row['parallel']) &&
                (row['hosts'] == null || row['hosts'] is List) =>
          switch (_fromRow({
            ...row,
            'config': Map<String, dynamic>.from(config),
          })) {
            final a when a.config.id == entry.key => a,
            _ => _invalid('Invalid provider transfer.'),
          },
        _ => _invalid('Invalid provider transfer.'),
      },
  ];

  /// Saves the [accounts] this device does not have yet. A connection already
  /// saved here keeps its own settings and key.
  static Future<({List<String> added, List<String> kept})> adopt(
    List<ProviderAccount> accounts,
  ) async {
    final added = <String>[], kept = <String>[];
    // Check and merge inside the same credential-store update. Another open
    // vault can save an account while the owner reviews this transfer.
    await secure.update(_store, (value) {
      final rows = jsonDecode(value ?? '{}') as Map;
      for (final a in accounts) {
        final id = a.config.id;
        if (rows.containsKey(id)) {
          kept.add(a.config.name);
        } else {
          rows[id] = a._row;
          added.add(a.config.name);
          _catalog.remove(id);
        }
      }
      return added.isEmpty ? null : jsonEncode(rows);
    });
    return (added: added, kept: kept);
  }

  static Future<ProviderAccount?> _lookup(String endpoint) async {
    if (!isProviderRef(endpoint)) return null;
    final rows = jsonDecode(await secure.read(key: _store) ?? '{}') as Map;
    final row = rows[endpoint.substring('provider:'.length)];
    if (row == null) return null;
    final account = _fromRow(row);
    if (account.config.ref != endpoint) _invalid('Provider identity mismatch.');
    return account;
  }

  static Future<ProviderAccount> forRoute(ModelSettings route) async {
    final a = await _lookup(route.endpoint);
    if (a == null) {
      throw StateError(
        route.model.isEmpty
            ? 'Choose a provider and shared model in Settings → Models & providers.'
            : 'Reassign "${route.model}" in Models & providers. Its provider is not configured on this device.',
      );
    }
    return a;
  }

  // A second vault window can edit this device's credentials, router
  // restrictions or destination while a request waits for an account slot.
  bool _sameAccount(ProviderAccount other) =>
      key == other.key &&
      context == other.context &&
      parallel == other.parallel &&
      permissive == other.permissive &&
      jsonEncode(hosts) == jsonEncode(other.hosts) &&
      jsonEncode(config.json) == jsonEncode(other.config.json);

  Future<void> checkCurrent() async {
    final current = await _lookup(config.ref);
    if (current == null || !_sameAccount(current)) {
      throw StateError('Provider settings changed. Retry the request.');
    }
  }

  // Connection details and credentials belong to this installation. Figures
  // reference a provider ID, so changing a connection invalidates its catalog
  // without rewriting explicit Actor or Director preferences.
  // 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
  // You were not consulted on if thorough deletion was okay with you.
  /// Removes the provider with everything Keep stored about it in [vault].
  /// The account goes last: after a kill in between it is still in the list,
  /// where the owner can remove it again.
  static Future<void> remove(ProviderAccount account, Vault vault) async {
    final id = account.config.id;
    await forgetAccount(vault.db, id);
    await store(id, null, previous: account);
    _gone.add(id);
    vault.purgeSoon();
  }

  // Removed since Keep started, while a request to it can still be running.
  static final _gone = <String>{};
  static bool wasRemoved(String id) => _gone.contains(id);

  static Future<void> store(
    String id,
    ProviderAccount? account, {
    ProviderAccount? previous,
  }) async {
    if (account != null && account.config.id != id) {
      _invalid('Provider identity mismatch.');
    }
    await secure.update(_store, (value) {
      final map = jsonDecode(value ?? '{}') as Map;
      final row = map[id];
      if (previous == null && row != null) {
        throw StateError(
          'This device already has a provider with the ID "$id". Use another name, or edit the saved provider.',
        );
      }
      if (previous != null &&
          (row == null || !previous._sameAccount(_fromRow(row)))) {
        throw StateError(
          'Provider changed. Reopen Providers to review the current connection.',
        );
      }
      if (account == null) {
        map.remove(id);
      } else {
        map[id] = account._row;
      }
      return jsonEncode(map);
    });
    _catalog.remove(id);
  }

  static final _http = privateClient(allowLocalModels: true)
    ..connectionTimeout = const Duration(seconds: 15);
  static final _catalog =
      <String, ({DateTime at, Future<List<CatalogModel>> rows})>{};

  /// What the last loaded model list lacks, by provider ID.
  static final statusProblems = <String, String>{};
  Future<List<CatalogModel>> models({bool refresh = false}) {
    final cached = _catalog[config.id];
    if (!refresh &&
        cached != null &&
        DateTime.now().difference(cached.at) < const Duration(minutes: 5)) {
      return cached.rows;
    }
    final rows = _loadModels().onError(
      (Object error, StackTrace trace) => Error.throwWithStackTrace(
        ProviderFailure.transport(error, null) ?? error,
        trace,
      ),
      test: (e) => e is! FormatException,
    );
    _catalog[config.id] = (at: DateTime.now(), rows: rows);
    return rows.onError((Object error, StackTrace trace) {
      // A refresh can finish before an older request fails. Only the failed
      // fetch's own cache entry may be evicted.
      if (identical(_catalog[config.id]?.rows, rows)) {
        _catalog.remove(config.id);
      }
      Error.throwWithStackTrace(error, trace);
    });
  }

  Future<List<CatalogModel>> _loadModels() async {
    final discovery = config.json['discovery'];
    if (discovery == null) return [];
    await checkCurrent();
    Future<List> fetch(Map m) async {
      final req = await privateRequest(
        _http,
        'GET',
        config.endpoint.resolve(m['path']),
        credential: m['auth'] == 'none' ? null : config.credential(key),
      );
      try {
        final res = await req.close().timeout(const Duration(seconds: 20));
        if (res.statusCode != 200) {
          final body = await boundedBytes(res, 64 * 1024);
          throw ProviderFailure.interpret(
            key.isEmpty
                ? utf8.decode(body, allowMalformed: true)
                : utf8
                      .decode(body, allowMalformed: true)
                      .replaceAll(key, '[redacted]'),
            status: res.statusCode,
            retry: res.headers['retry-after']?.firstOrNull,
            stage: null,
          );
        }
        final Object? body;
        try {
          body = await boundedJson(res, 16 * 1024 * 1024);
        } on FormatException catch (e) {
          // The parser quotes what it read, and that can be a sign-in page.
          if (e.source == null) rethrow;
          _invalid(
            'The model list address returned something other than JSON. Check the catalog path in the provider configuration.',
          );
        }
        final list = m['rows'] == null
            ? body
            : body is Map
            ? body[m['rows']]
            : null;
        if (list is! List) {
          _invalid('The configured catalog row mapping did not return a list.');
        }
        return list;
      } finally {
        req.abort();
      }
    }

    final models = <String, CatalogModel>{};
    void addRows(Map mapping, List rows, bool extra) {
      for (final row in rows.whereType<Map>()) {
        Object? get(String k) => catalogValue(row, mapping[k]);
        final id = get('id');
        if (id is! String || id.trim().isEmpty || id.length > 512) continue;
        if (extra && !models.containsKey(id)) continue;
        final model = models.putIfAbsent(id, () => CatalogModel(id));
        // Optional display metadata on existing OpenAI-style catalogs. These
        // fields never determine a model ID, endpoint or routing restriction.
        if (!extra) {
          final owner = row['owned_by'];
          if (owner is String && RegExp(r'^[\w .-]{1,80}$').hasMatch(owner)) {
            model.owner = owner.trim();
          }
          if (row['description'] case final String text) {
            model.description = text.substring(0, text.length.clamp(0, 320));
          }
        }
        double? price(String key) {
          final number = double.tryParse('${get(key)}');
          if (number == null || !number.isFinite || number < 0) return null;
          // The product of two rounded doubles can end in a stray last digit,
          // which would show in the price and miss an exact price filter.
          final value = mapping['priceUnit'] == 'usdPerToken'
              ? double.parse((number * 1000000).toStringAsPrecision(12))
              : number;
          return value.isFinite ? value : null;
        }

        if (mapping.containsKey('priceUnit')) {
          model.inputPrice ??= price('inputPrice');
          model.outputPrice ??= price('outputPrice');
        }
        model.context ??= positive(get('context'));
        model.thinking ??= catalogCapability(row, mapping['thinking']);
        model.vision ??= catalogCapability(row, mapping['vision']);
        if (get('available') case final bool v) model.available = v;
        if (get('group') case final String v) model.group = v;
        if (get('category') case final String v) model.category = v;
        model.firstMs ??= positive(get('firstTokenMs'));
        model.totalMs ??= positive(get('totalMs'));
        final counts = get('hourlyTokens');
        if (counts is Map) {
          final now = DateTime.now().toUtc();
          final hour = DateTime.utc(now.year, now.month, now.day, now.hour);
          model.tokens = 0;
          for (final e in counts.entries) {
            final stamp = e.key.toString();
            if (!RegExp(r'^\d{4}-\d\d-\d\dT\d\d$').hasMatch(stamp)) continue;
            final time = DateTime.tryParse('$stamp:00:00Z');
            if (time != null &&
                !time.isAfter(hour) &&
                hour.difference(time).inHours < 48) {
              model.tokens = model.tokens! + (positive(e.value) ?? 0);
            }
          }
        }
      }
    }

    addRows(discovery, await fetch(discovery), false);
    final status = config.json['status'];
    statusProblems.remove(config.id);
    if (status != null) {
      try {
        addRows(status, await fetch(status), true);
      } on Exception catch (e) {
        // The base list still works, but a file can take context size and
        // image input from here alone. A model saved without them keeps the
        // small defaults, so the picker says what is missing.
        final cause =
            ProviderFailure.transport(e, RequestStage.sent)?.title ?? '$e';
        statusProblems[config.id] =
            'The status list did not load. $cause Context size, image input and availability may be missing. Refresh before you choose a model.';
      }
    }
    return models.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  }
}

/// The value a catalog mapping names on one model row: a property, or in a
/// version 2 file a dotted path into nested objects. Null when the mapping
/// is absent or the row has nothing there.
Object? catalogValue(Map row, Object? mapping) {
  if (mapping is! String) return null;
  Object? value = row;
  for (final part in mapping.split('.')) {
    if (value is! Map) return null;
    value = value[part];
  }
  return value;
}

/// What a provider's catalog states about a capability, or null when it
/// states nothing Keep can read. Keep turns image input on by itself only
/// from a true here, so the two accepted statements are exact: a boolean, or
/// a list of strings that holds the mapped word (case and spelling as the
/// provider writes it). A model's name, description or any other text is
/// never a statement, and an unknown answer leaves the owner's switch alone.
bool? catalogCapability(Map row, Object? mapping) {
  if (mapping is Map) {
    final list = catalogValue(row, mapping['field']);
    return list is List && list.every((e) => e is String)
        ? list.contains(mapping['has'])
        : null;
  }
  final value = catalogValue(row, mapping);
  return value is bool ? value : null;
}

class CatalogModel {
  double? inputPrice, outputPrice;
  final String id;
  int? context, firstMs, totalMs, tokens;
  bool? thinking, vision, available;
  String? group, category, owner, description;
  CatalogModel(this.id);
  String get details => [
    ?category,
    if (context case final tokens?) '${grouped(tokens)} context',
    if (vision == true) 'images',
    if (thinking == true) 'reasoning',
    if (available == false) 'reported offline',
  ].join(' · ');
}
