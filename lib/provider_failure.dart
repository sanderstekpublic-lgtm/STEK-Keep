import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Only application text and narrowly validated fields may reach a diagnostic.
// Even the provider's "message" can echo the entire input or credential.
enum Issue {
  reasoning(
    'The model rejected the reasoning setting.',
    'Choose a supported reasoning level.',
  ),
  sampling(
    'The model rejected a sampling setting.',
    'Review temperature and other sampling controls.',
  ),
  capability(
    'The model cannot use a requested feature.',
    'Check the model’s capabilities.',
  ),
  context(
    'The request exceeds the context limit.',
    'Reduce the input or choose a model with more context.',
  ),
  output(
    'The output budget was reached or rejected.',
    'Check the output budget. Reasoning also uses it.',
  ),
  format(
    'The request format was rejected.',
    'Check the configured provider protocol.',
  ),
  required(
    'A required field is missing or invalid.',
    'Review the provider configuration.',
  ),
  credit(
    'The provider reported insufficient credit.',
    'Check the balance or choose another configured provider.',
  ),
  quota(
    'The usage allowance is exhausted.',
    'Review account limits and the reset time.',
  ),
  auth('Authentication failed.', 'Check the API key for this provider.'),
  denied(
    'The provider denied access.',
    'Review account permissions and model access.',
  ),
  model(
    'The requested model was not found.',
    'Refresh the catalog and check the model ID.',
  ),
  unavailable(
    'The service is unavailable.',
    'Check service availability before retrying.',
  ),
  rate('The provider is limiting requests.', 'Wait before retrying.'),
  concurrency(
    'Too many requests are running.',
    'Let an active request finish before retrying.',
  ),
  image(
    'Image input was rejected.',
    'Check the attachment and model’s image support.',
  ),
  audio(
    'The audio request was rejected.',
    'Review the audio format and service capabilities.',
  ),
  structured(
    'Structured output was rejected.',
    'Review the response format and model capabilities.',
  ),
  routing(
    'No eligible host could serve the request.',
    'Review the allowed hosts or try again later.',
  ),
  policy(
    'The provider declined this content.',
    'Review the provider’s content policy.',
  ),
  timeout('The request timed out.', 'Check connectivity and service status.'),
  connection(
    'The connection failed.',
    'Check the network and provider address.',
  ),
  malformed(
    'The service returned an unreadable response.',
    'Check the configured protocol and service status.',
  ),
  empty(
    'The service returned no usable content.',
    'Check the model and output budget.',
  ),
  interrupted(
    'The response ended before completion.',
    'Review the request before retrying.',
  ),
  // Apart from unavailable, which host_health.dart scores: one internal error
  // would pause a direct provider for 15 minutes.
  fault(
    'The provider had an internal error.',
    'Try again. If it repeats, check the service status.',
  ),
  unknown(
    'The provider rejected the request.',
    'Review the technical details before changing settings.',
  );

  final String title, action;
  const Issue(this.title, this.action);
}

enum RequestStage { local, sent, streaming }

class ProviderFailure implements Exception {
  final List<Issue> issues;

  /// Null for a request that carries no message, such as a model list.
  final RequestStage? stage;
  final String reason, details;
  // Only use this candidate after resolving against the reviewed request.
  final String? reportedHost;
  final bool upstream, providerUnavailable;
  ProviderFailure._(
    this.issues,
    this.stage,
    this.reason,
    this.details,
    this.reportedHost,
    this.upstream,
    this.providerUnavailable,
  );
  String get title => issues.map((i) => i.title).join(' ');
  String get action => issues.map((i) => i.action).toSet().join(' ');
  @override
  String toString() =>
      [title, if (reason.isNotEmpty) reason, action, details].join(' ');

  static ProviderFailure? transport(
    Object error,
    RequestStage? stage, {
    int? status,
  }) {
    if (error is ProviderFailure) return error;
    final issue = switch (error) {
      TimeoutException() => Issue.timeout,
      SocketException() ||
      HandshakeException() ||
      HttpException() => Issue.connection,
      FormatException() || TypeError() => Issue.malformed,
      _ => null,
    };
    return issue == null
        ? null
        : interpret(
            null,
            stage: stage,
            status: status,
            known: issue,
            waited: error is TimeoutException ? error.duration : null,
          );
  }

  static ProviderFailure interpret(
    Object? body, {
    int? status,
    String? retry,
    String? requestId,
    RequestStage? stage = RequestStage.sent,
    Issue? known,
    String? effort,
    Duration? waited,
  }) {
    final facts = <String>{if (status != null) 'HTTP $status'};
    final candidates = <(Issue, int, String)>[];
    final params = <String>{};
    final reasons = <String>{};
    final hosts = <String>{};
    var unavailable = false;
    // A stream that has begun can only report HTTP 200. Its error event then
    // carries the real status as a number.
    int? embedded;
    final wait = int.tryParse(retry ?? '');
    if (wait != null && wait > 0 && wait <= 86400) {
      reasons.add('Retry after $wait seconds.');
    }
    void identifier(Object? id) {
      if (id is String &&
          RegExp(
            r'^(?:req[_-][A-Za-z0-9_-]{6,64}|[a-fA-F0-9-]{32,36})$',
          ).hasMatch(id)) {
        facts.add('Request $id');
      }
    }

    identifier(requestId);
    int nodes = 0;
    // Walk known error envelopes only. Never scan the request, completion
    // transcript, rejected input values or arbitrary metadata.
    void inspect(Object? data, int depth, String origin) {
      if (depth > 5 || ++nodes > 32) return;
      if (data is List) {
        for (final item in data.take(8)) {
          inspect(item, depth + 1, origin);
        }
        return;
      }
      if (data is String) {
        if (data.length > 65536) return;
        final trimmed = data.trimLeft();
        if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
          try {
            inspect(jsonDecode(trimmed), depth + 1, origin);
          } on FormatException {
            /* No safe fields. */
          }
          return;
        }
        data = {'message': data};
      }
      if (data is! Map) return;
      final map = data;
      identifier(map['request_id']);
      if (map['code'] case final int code
          when status == 200 && code >= 400 && code < 600) {
        embedded ??= code;
        facts.add('$origin · $code');
      }
      final param = map['param'] ?? map['parameter'] ?? map['field'];
      final field = _fields[param];
      if (field != null) params.add(param as String);
      final raw = map['message'] ?? map['detail'] ?? map['error_description'];
      final msg = raw is String
          ? raw.substring(0, raw.length.clamp(0, 1024)).toLowerCase()
          : '';
      var unsupported = false;
      for (final key in const ['code', 'type', 'status', 'reason']) {
        final code = map[key];
        if (code is! String || code.length > 64) continue;
        final id = code.toLowerCase();
        if (key == 'code' && id == 'provider_unavailable') {
          unavailable = true;
          facts.add('provider_unavailable');
        }
        unsupported |=
            id == 'unsupported_parameter' || id == 'unsupported_value';
        final issue = _codes[id];
        if (issue != null || _generic.contains(id)) {
          facts.add('$origin · $id');
          if (issue != null) {
            // Broad wrapper codes (including permission and availability)
            // are weaker than a concrete parameter or balance diagnosis.
            final broad = const {
              Issue.unavailable,
              Issue.denied,
              Issue.rate,
            }.contains(issue);
            candidates.add((issue, broad ? 1 : 4, origin));
          }
        }
      }
      if (field != null &&
          (unsupported ||
              msg.contains('invalid value') ||
              msg.contains('not supported'))) {
        candidates.add((field, unsupported ? 4 : 3, origin));
      }
      if (!msg.contains('messages":') &&
          !msg.contains('prompt:') &&
          !msg.contains('user:')) {
        for (final entry in _patterns.entries) {
          // "max_tokens is too large" beside a stated context limit is one
          // complaint about that limit. _patterns lists context first.
          if (entry.key == Issue.output &&
              candidates.contains((Issue.context, 2, origin))) {
            continue;
          }
          if (entry.value.hasMatch(msg)) candidates.add((entry.key, 2, origin));
        }
        final choices = RegExp(
          r'supported values (?:are|include):?\s*((?:none|minimal|low|medium|high|xhigh|max)(?:,\s*(?:none|minimal|low|medium|high|xhigh|max))*)[.]?$',
        ).firstMatch(msg);
        if (choices != null && field == Issue.reasoning) {
          reasons.add('Supported reasoning levels: ${choices[1]!}.');
        }
        final limits = RegExp(
          r'maximum context length is (\d{1,9}) tokens.{0,80}requested (\d{1,9}) tokens',
        ).firstMatch(msg);
        if (limits != null) {
          reasons.add('Requested ${limits[2]!} tokens. Limit ${limits[1]!}.');
        }
      }
      for (final key in [
        'error',
        'errors',
        'details',
        'cause',
        'innererror',
        'inner_error',
        'upstream_error',
        'provider_error',
        'host_error',
      ]) {
        if (map[key] case final value?) {
          inspect(
            value,
            depth + 1,
            key.endsWith('_error') || key == 'cause' ? 'Upstream' : origin,
          );
        }
      }
      final metadata = map['metadata'];
      if (metadata is Map &&
          (metadata['provider_name'] is String ||
              metadata['provider'] is String)) {
        for (final v in [metadata['provider_name'], metadata['provider']]) {
          if (v is String && RegExp(r'^[a-zA-Z0-9_./ -]{1,96}$').hasMatch(v)) {
            hosts.add(v.toLowerCase());
          }
        }
        inspect(metadata['raw'], depth + 1, 'Upstream');
      }
    }

    if (known == null) inspect(body, 0, 'Provider');
    final fallback =
        known ??
        switch (embedded ?? status) {
          401 => Issue.auth,
          402 => Issue.credit,
          403 => Issue.denied,
          408 || 504 => Issue.timeout,
          429 => Issue.rate,
          500 => Issue.fault,
          502 || 503 => Issue.unavailable,
          _ => Issue.unknown,
        };
    // A router can wrap an exact host code in a generic rejection. Compare
    // evidence across layers before deciding. Never pick a host by list order.
    final best = candidates.fold<int>(0, (n, c) => n > c.$2 ? n : c.$2);
    final winners = candidates.where((c) => c.$2 == best);
    final selected = winners.map((e) => e.$1).toSet();
    if (selected.isEmpty) selected.add(fallback);
    if (winners.any((c) => c.$1 == Issue.routing && c.$3 == 'Provider') &&
        winners
            .where((c) => c.$3 == 'Provider')
            .every((c) => c.$1 == Issue.routing)) {
      selected
        ..clear()
        ..add(Issue.routing);
      reasons.clear();
    } else if (selected.length > 1 && !selected.every(_fields.containsValue)) {
      selected
        ..clear()
        ..add(Issue.unknown);
      reasons
        ..clear()
        ..add('The service returned conflicting explanations.');
    }
    if (winners.any((e) => e.$3 == 'Upstream' && selected.contains(e.$1))) {
      facts.add('Upstream service reported the error');
    }
    if (params.isNotEmpty) facts.add('Fields: ${params.join(', ')}');
    if (selected.contains(Issue.reasoning) &&
        const {
          'none',
          'minimal',
          'low',
          'medium',
          'high',
          'xhigh',
          'max',
        }.contains(effort)) {
      reasons.add('Selected reasoning: $effort.');
    }
    if (selected.contains(Issue.unknown) && reasons.isEmpty) {
      reasons.add('The cause could not be established.');
    }
    if (waited != null && stage != RequestStage.local) {
      reasons.add('Nothing arrived for ${waited.inSeconds} seconds.');
    }
    if (stage == RequestStage.local) {
      reasons.add('Nothing was sent.');
    } else if (stage == RequestStage.streaming ||
        stage != null &&
            selected.any(
              const {
                Issue.timeout,
                Issue.connection,
                Issue.interrupted,
                Issue.malformed,
                Issue.empty,
              }.contains,
            )) {
      reasons.add(
        stage == RequestStage.streaming
            ? 'Generation started. Usage may be billed.'
            : 'The request may have been processed and billed.',
      );
    }
    if (facts.isEmpty) facts.add('No confirmed provider code');
    return ProviderFailure._(
      List.unmodifiable(selected),
      stage,
      reasons.join(' '),
      facts.join('\n'),
      hosts.isEmpty
          ? null
          : hosts.length == 1
          ? hosts.single
          : '',
      facts.contains('Upstream service reported the error'),
      unavailable,
    );
  }
}

const _fields = {
  'reasoning_effort': Issue.reasoning,
  'reasoning.effort': Issue.reasoning,
  'reasoning': Issue.reasoning,
  'temperature': Issue.sampling,
  'top_p': Issue.sampling,
  'top_k': Issue.sampling,
  'frequency_penalty': Issue.sampling,
  'presence_penalty': Issue.sampling,
  'max_tokens': Issue.output,
  'max_output_tokens': Issue.output,
  'max_completion_tokens': Issue.output,
  'response_format': Issue.structured,
  'image': Issue.image,
  'audio': Issue.audio,
  'messages': Issue.required,
};
const _generic = {
  'invalid_request_error',
  'bad_request',
  'unsupported_value',
  'unsupported_parameter',
  'api_error',
  'provider_error',
  'invalid_argument',
  'server_error',
};
const _codes = {
  'provider_unavailable': Issue.unavailable,
  'unsupported_reasoning_effort': Issue.reasoning,
  'unsupported_reasoning': Issue.reasoning,
  'context_length_exceeded': Issue.context,
  'exceed_context_size_error': Issue.context,
  'max_tokens_exceeded': Issue.output,
  'invalid_json': Issue.format,
  'missing_required_parameter': Issue.required,
  'insufficient_quota': Issue.quota,
  'insufficient_credits': Issue.credit,
  'insufficient_balance': Issue.credit,
  'invalid_api_key': Issue.auth,
  'api_key_invalid': Issue.auth,
  'authentication_error': Issue.auth,
  'unauthenticated': Issue.auth,
  'permission_error': Issue.denied,
  'permission_denied': Issue.denied,
  'model_not_found': Issue.model,
  'not_found_error': Issue.model,
  'not_found': Issue.model,
  'model_decommissioned': Issue.model,
  'overloaded_error': Issue.unavailable,
  'unavailable': Issue.unavailable,
  'rate_limit_exceeded': Issue.rate,
  'rate_limit_error': Issue.rate,
  'concurrency_limit_exceeded': Issue.concurrency,
  'unsupported_image': Issue.image,
  'unsupported_audio': Issue.audio,
  'unsupported_response_format': Issue.structured,
  'no_eligible_providers': Issue.routing,
  'no_available_hosts': Issue.routing,
  'content_policy_violation': Issue.policy,
  'content_filter': Issue.policy,
};
final _patterns = <Issue, RegExp>{
  Issue.reasoning: RegExp(
    r'\b(?:unsupported|invalid|unrecognized)(?: value for)? [\x27"]?reasoning[_ .](?:effort|level)\b|\breasoning[_ .]effort.{0,40}(?:not supported|unsupported|must be one of)',
  ),
  Issue.sampling: RegExp(
    r'\b(?:temperature|top_[pk]|frequency_penalty|presence_penalty)\b.{0,40}(?:not supported|unsupported|must be between|cannot be combined)|unsupported (?:parameter: )?[\x27"]?(?:temperature|top_[pk])\b',
  ),
  Issue.context: RegExp(
    r'\b(?:maximum context length is|context (?:window|length) (?:exceeded|limit exceeded)|too many input tokens|exceeds the available context size|prompt is too long)\b',
  ),
  Issue.output: RegExp(
    r'\bmax_(?:completion_|output_)?tokens.{0,40}(?:too large|must be|exceeds)',
  ),
  Issue.credit: RegExp(
    r'\b(?:insufficient (?:balance|credits?|funds)|credit balance is too low)\b',
  ),
  Issue.quota: RegExp(r'\b(?:quota exceeded|exceeded your current quota)\b'),
  Issue.auth: RegExp(
    r'^(?:invalid api key|incorrect api key provided|authentication failed)\b',
  ),
  Issue.model: RegExp(
    r'\bmodel\b.{0,80}\b(?:does not exist|not found|has been retired)\b',
  ),
  Issue.routing: RegExp(
    r'\bno (?:eligible|allowed|available) (?:hosts|providers|endpoints)\b|\bno endpoints found\b(?! that support image input)',
  ),
  Issue.concurrency: RegExp(
    r'\b(?:too many concurrent requests|concurrency limit exceeded)\b',
  ),
  Issue.rate: RegExp(r'\brate limit (?:exceeded|reached)\b'),
  Issue.image: RegExp(
    r'\b(?:image inputs?|images|vision) (?:is |are )?not supported\b|\bno endpoints found that support image input\b',
  ),
  Issue.audio: RegExp(r'\baudio (?:input |output )?(?:is )?not supported\b'),
  Issue.structured: RegExp(
    r'\b(?:response_format|structured output|json_schema).{0,30}not supported\b',
  ),
  Issue.capability: RegExp(
    r'\bmodel does not support (?:this (?:feature|operation)|tools|streaming)\b',
  ),
  Issue.format: RegExp(r'^(?:invalid json|malformed request body)\b'),
  Issue.required: RegExp(r'\bmissing required (?:field|parameter)\b'),
  Issue.policy: RegExp(
    r'\b(?:content policy violation|blocked by (?:the )?safety filter|(?:input|prompt|content) was flagged)\b',
  ),
};
