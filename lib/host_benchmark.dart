part of 'conversation.dart';

// The prompt has no Figure, profile, session history, tools or file inputs.
const benchmarkPrompt =
    'Write a complete 170–210 word fictional scene in close third person. At midnight a lighthouse keeper hears a knock from inside the lamp. Give the keeper a practical problem, include two lines of dialogue, and end on a concrete image that changes the meaning of the knock. Return only the scene.';
// The scene takes about 300 tokens. The rest is for models that reason first:
// reasoning counts against this limit, and a reply cut off by it measures
// nothing and is billed all the same.
const benchmarkBudget = 2048;
const _prompt = [
  {'role': 'user', 'content': benchmarkPrompt},
];
int get benchmarkInput => estimateTokens(_prompt);

Future<Map<String, double>> benchmarkPrices(
  ProviderConfig c,
  String model,
) async {
  if (!c.router || (!c.nanoGpt && !c.openRouter)) return {};
  final uri = c.nanoGpt
      ? Uri.https(
          'api.nano-gpt.com',
          '/',
        ).replace(pathSegments: ['api', 'models', model, 'providers'])
      : Uri.https('openrouter.ai', '/').replace(
          pathSegments: [
            'api',
            'v1',
            'models',
            ...model.split('/'),
            'endpoints',
          ],
        );
  // The timeouts below start once the connection is open.
  final client = privateClient()
    ..connectionTimeout = const Duration(seconds: 12);
  try {
    final req = await privateRequest(client, 'GET', uri);
    final res = await req.close().timeout(const Duration(seconds: 12));
    if (res.statusCode != 200) {
      throw StateError('Price lookup returned HTTP ${res.statusCode}.');
    }
    final body = await boundedJson(
      res,
      2 * 1024 * 1024,
    ).timeout(const Duration(seconds: 12));
    if (body is! Map) throw const FormatException('Invalid price list.');
    final entries = c.nanoGpt ? body['providers'] : body['data']?['endpoints'];
    final result = <String, double>{};
    if (entries is List) {
      for (final row in entries.whereType<Map>()) {
        final id = c.nanoGpt ? row['provider'] : row['tag'];
        final p = c.nanoGpt
            ? (row['effectivePricing']?['effective_price'] ?? row['pricing'])
            : row['pricing'];
        if (id is! String || p is! Map) continue;
        double? price(String field) => double.tryParse(p[field].toString());
        final input = price(c.nanoGpt ? 'inputPer1kTokens' : 'prompt'),
            output = price(c.nanoGpt ? 'outputPer1kTokens' : 'completion');
        if (input == null ||
            output == null ||
            input < 0 ||
            output < 0 ||
            !input.isFinite ||
            !output.isFinite) {
          continue;
        }
        result[id] =
            (benchmarkInput * input + benchmarkBudget * output) /
                (c.nanoGpt ? 1000 : 1) +
            (price('request') ?? 0);
      }
    }
    return result;
  } finally {
    client.close(force: true);
  }
}

class HostBenchmark {
  final Vault vault;
  final ProviderAccount account;
  final String model;
  final _flight = _Flight();
  HostBenchmark(this.vault, this.account, this.model);
  void cancel() => _flight.cancel();
  bool get cancelled => _flight.cancelled;
  Future<Inference> run(String tag) async {
    final c = account.config;
    final route = ModelSettings(
      endpoint: c.ref,
      model: model,
      budget: benchmarkBudget,
    );
    if (account.capacity(route) < benchmarkInput + benchmarkBudget) {
      throw StateError('Benchmark exceeds the account context limit.');
    }
    if (c.needsCredential && account.key.isEmpty) {
      throw StateError(
        'Enter the API key for ${c.name} in Settings → Models & providers → Providers.',
      );
    }
    _flight.check();
    final admission = account.admit(() => _flight.priority);
    late final void Function() release;
    try {
      release = await _flight.until(admission);
    } catch (_) {
      unawaited(admission.then((free) => free()));
      rethrow;
    }
    final connect = Stopwatch()..start();
    Inference? record;
    try {
      await account.checkCurrent();
      final normal = (await HostRules.read(vault.db)).route(account, model);
      if (!normal.eligible.contains(tag)) {
        throw StateError('$tag is no longer eligible.');
      }
      final dispatch = HostDispatch(normal, [tag]);
      final uri = c.inferenceUri(model, true);
      final body = jsonEncode(
        modelEnvelope(
          c,
          model,
          c.options(route, true, benchmarkBudget),
          _prompt,
          null,
          session: c.pinFields.contains('session_id') ? randomId(16) : null,
          selectedHosts: c.router ? [tag] : null,
          permissiveHosts: account.permissiveHosts,
        ),
      );
      record = Inference('Benchmark', '', c.id, uri.toString(), body, [], null)
        ..dispatch = dispatch;
      final key = c.needsCredential ? account.key : '';
      _flight.check();
      _flight.client = _modelClient();
      await _flight.post(
        record,
        c,
        uri,
        key,
        connect,
        Stopwatch()..start(),
        (s) => key.isEmpty ? s : s.replaceAll(key, '[redacted]'),
      );
      _flight.check();
      if (record.provider != null &&
          dispatch.resolve(record.provider) == null) {
        throw StateError(
          'Service reported ${record.provider}, not the requested $tag.',
        );
      }
      final duration = record.receiveMs!;
      if (record.hostTokens >= 50 && duration > 0) {
        await vault.db.execute(
          'INSERT OR REPLACE INTO host_benchmarks(account,model,host,ended,wait_ms,pace,throughput) VALUES(?,?,?,?,?,?,?)',
          [
            c.id,
            model,
            normal.company(tag),
            DateTime.now().millisecondsSinceEpoch,
            record.hostWait,
            record.hostPace,
            record.hostTokens * 60000 / duration,
          ],
        );
      }
      return record;
    } catch (e) {
      // The same reading of a failure as in Conversation.infer.
      final failure =
          _flight.cancelled ||
              record?.requestBytes == null &&
                  (e is FormatException || e is TypeError)
          ? null
          : ProviderFailure.transport(
              e,
              record?.stage ?? RequestStage.local,
              status: record?.status,
            );
      if (failure == null) rethrow;
      throw failure;
    } finally {
      record?._endStream();
      _flight.client?.close(force: true);
      _flight.client = null;
      release();
    }
  }
}
