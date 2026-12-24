import 'native_formats.dart';
import 'provider_failure.dart';
import 'blackflag.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:sqlite_async/sqlite_async.dart' show SqliteReadContext;
import 'package:flutter/foundation.dart';
import 'vault.dart';
import 'recollection.dart';
import 'reply_format.dart' show tidyReply;
import 'reply_rules.dart';
import 'providers.dart';
import 'model_label.dart';
import 'request_stats.dart';
import 'host_health.dart';
import 'attachments.dart';
import 'sync.dart';
import 'weather.dart';

part 'reflection.dart';
part 'host_benchmark.dart';

// Supporting operations keep quoted source material at user authority. A
// separate task, when present, follows the stable quotes for provider caching.
// The quotes carry a heading: a bare transcript that ends on the partner's
// line reads as a turn to answer. The protocol encoder joins the quotes and
// the task into one user turn.
List<Map<String, String>> _sourcePrompt(
  String identity,
  String quotes, [
  String? task,
]) => [
  {'role': 'system', 'content': identity},
  {'role': 'user', 'content': section('Exchanges', quotes)},
  if (task != null) {'role': 'user', 'content': section('Task', task)},
];

const _receiveTimeout = Duration(minutes: 3);

class Inference extends ChangeNotifier {
  final String operation, figure, providerId, endpoint;
  String request;
  HostDispatch? dispatch;
  HostResult? hostResult;
  String? replyHead, replyDirection;
  Message? retake;
  int get hostTokens =>
      readableTokens ?? (utf8Length(visible ?? '') / 3).ceil();
  int? get hostWait => firstTextMs == null || dispatchMs == null
      ? null
      : firstTextMs! - dispatchMs!;
  double? get hostPace {
    final first = firstTextMs;
    if (eventStream != true ||
        first == null ||
        _receivedMs <= first ||
        hostTokens < 50) {
      return null;
    }
    return hostTokens * 1000 / (_receivedMs - first);
  }

  // Null for a Figure that is not saved yet.
  MeasuredFor? of;

  int? dispatchMs;
  double? billedUsd;
  final DateTime started = DateTime.now();
  ProviderFailure? failure;
  RequestStage get stage => firstChunkMs != null
      ? RequestStage.streaming
      : requestBytes != null
      ? RequestStage.sent
      : RequestStage.local;
  ReplyFilter? _filter;
  String? response, visible, error, provider, finish, model, saved;
  StringBuffer? _streamText;
  Timer? _publishing;
  StateError? _previewFailure;
  int _receivedMs = 0;
  int textChunks = 0, bytesAfterFirstChunk = 0;
  int? firstChunkMs;
  bool _originalReplyText = false;
  // The Figure’s name, which some models write in front of their reply.
  String speaker = '';
  int? longestGapMs, bodyBytes, requestBytes, turnUs, beforeWatchMs;
  bool? eventStream;
  Map<String, Object?> stats = {};
  // Token arrivals notify only the reply widget. The room listens for
  // structural changes (pending added or settled, evidence, compaction)
  // through Conversation; rebuilding the whole room per token is wasted work.
  _StreamPreview? _streaming;
  String? get preview {
    final streaming = _streaming;
    return streaming == null || streaming.length == 0 ? null : streaming.text;
  }

  // While a reply streams its preview only grows (see _StreamPreview), so
  // FigureReply keeps what it has read and asks only for the rest. The
  // version changes whenever the preview grows; it is 0 again after the
  // stream ends.
  int get previewLength => _streaming?.length ?? 0;
  int get previewVersion => _streaming?.version ?? 0;
  String previewFrom(int start) => _streaming?.from(start) ?? '';

  /// Characters the private-channel hold and the dash formatting read on the
  /// last publish. It stays near the size of the new text however long the
  /// reply grows.
  @visibleForTesting
  int get previewScanned => _streaming?.scanned ?? 0;

  // The whole reply. A streaming preview formats through _StreamPreview.
  String _formatReply(String text) {
    if (operation != 'Conversation' || !text.contains('—')) return text;
    final output = StringBuffer();
    _formatDashes(text, 0, output, partial: false);
    final prose = output.toString();
    if (prose != text) {
      changes.add('Normalized em dashes in Figure prose.');
    }
    return prose;
  }

  // A provider can deliver several chunks per frame. The private-channel
  // hold, prose normalization and reply rules are functions of the text
  // received so far, so running them at most once per frame shows the same
  // prefixes and reaches the same reply. The wall-clock Timer is deliberate:
  // SchedulerBinding.scheduleFrameCallback does not run while frames are
  // disabled (the app in the background), which would stall the preview,
  // firstTextMs and the failure it carries to the next read.
  void appendToken(String text, int elapsedMs) {
    if (_previewFailure case final error?) throw error;
    firstChunkMs ??= elapsedMs;
    if (textChunks++ > 0) {
      bytesAfterFirstChunk += utf8Length(text);
      longestGapMs = max(longestGapMs ?? 0, elapsedMs - _receivedMs);
    }
    (_streamText ??= StringBuffer()).write(text);
    (_streaming ??= _StreamPreview(
      operation == 'Conversation',
      _filter,
    )).pending.write(text);
    _receivedMs = elapsedMs;
    _publishing ??= Timer(const Duration(milliseconds: 16), _publish);
  }

  void _publish() {
    _publishing = null;
    final streaming = _streaming;
    if (streaming == null) return;
    try {
      streaming.publish();
      if (firstTextMs == null && streaming.length > 0) {
        firstTextMs = _receivedMs;
      }
    } on FormatException catch (error) {
      // Timer callbacks run outside the request future. Propagate a bad
      // revision or an expansion limit to the next read or completion.
      _previewFailure = _refused(error);
      return;
    }
    notifyListeners();
  }

  void _endStream() {
    _publishing?.cancel();
    _publishing = null;
    _streamText = null;
    _streaming = null;
    _filter = null;
  }

  // Keep refused text that the provider delivered correctly. A FormatException
  // would be reported, and held against the host, as an unreadable response.
  static StateError _refused(FormatException error) =>
      StateError(error.message);

  void completeContent(String content, int elapsedMs) {
    _publishing?.cancel();
    _publishing = null;
    if (_previewFailure case final error?) throw error;
    try {
      final prose = visibleContent(content, this);
      visible = _filter?.consume(prose, complete: true) ?? prose;
    } on FormatException catch (error) {
      throw _refused(error);
    }
    if (_filter?.changed ?? false) changes.add('Applied Figure reply rules.');
    _originalReplyText = visible == content;
    // After the reply rules: they match text the preview has already shown.
    if (operation == 'Conversation') {
      final tidy = tidyReply(visible!, speaker: speaker);
      if (tidy != visible) {
        changes.add('Corrected asterisks, quotation marks or spacing.');
        visible = tidy;
      }
    }
    firstTextMs ??= elapsedMs;
    notifyListeners();
  }

  Future<void> _receive(
    HttpClientResponse http,
    ProviderProtocol protocol,
    Stopwatch wire,
    Stopwatch watch,
    String Function(String) redact,
  ) async {
    headersMs = wire.elapsedMilliseconds;
    status = http.statusCode;
    var bytes = 0;
    final raw = StringBuffer();
    var invalidEncoding = false;
    late final String wireText;
    final sse =
        http.headers.contentType?.mimeType == 'text/event-stream' &&
        http.statusCode == 200;
    eventStream = http.statusCode == 200 ? sse : null;
    var stopped = false;
    ProviderFailure rejected(Object? body, {Issue? known}) =>
        ProviderFailure.interpret(
          body,
          status: status,
          stage: stage,
          known: known,
          effort: reasoning,
          retry: http.headers['retry-after']?.firstOrNull,
          requestId: redact(http.headers['x-request-id']?.firstOrNull ?? ''),
        );
    Map event(Object? data) {
      if (data is! Map) throw rejected(null, known: Issue.malformed);
      final config = dispatch?.route.config;
      final pricing = data['x_nanogpt_pricing'];
      final counts = data['usage'];
      final amount =
          config?.nanoGpt == true &&
              pricing is Map &&
              pricing['paymentSource'] == 'USD'
          ? pricing['cost']
          : config?.openRouter == true && counts is Map
          ? counts['cost']
          : null;
      if (amount is num && amount.isFinite && amount >= 0) {
        billedUsd = amount.toDouble();
      }
      if (data['error'] != null ||
          data['type'] == 'error' ||
          data['type'] == 'response.failed') {
        final nested = data['response'];
        throw rejected(redact(jsonEncode(nested is Map ? nested : data)));
      }
      if (data['type'] == 'response.incomplete' ||
          protocol == ProviderProtocol.responses &&
              data['status'] == 'incomplete') {
        final nested = data['response'] ?? data;
        final detail = nested is Map ? nested['incomplete_details'] : null;
        throw rejected(
          null,
          known: detail is Map && detail['reason'] == 'max_output_tokens'
              ? Issue.output
              : Issue.interrupted,
        );
      }
      final feedback = data['promptFeedback'];
      if (protocol == ProviderProtocol.gemini &&
          feedback is Map &&
          feedback['blockReason'] != null) {
        throw rejected(
          null,
          known:
              const {
                'SAFETY',
                'BLOCKLIST',
                'PROHIBITED_CONTENT',
              }.contains(feedback['blockReason'])
              ? Issue.policy
              : Issue.unknown,
        );
      }
      return data;
    }

    String? completedText;
    // One event can carry usage or a finish reason without any prose. Merge its
    // metadata independently so an empty terminal event cannot erase earlier
    // text deltas.
    String? reason;
    void accept(NativeReply reply) {
      // The inspector also shows decoded metadata. Keep the original
      // finish reason local for protocol checks, even for a short key.
      if (reply.model case final name? when name != model) model = redact(name);
      if (reply.provider case final host? when host != provider) {
        provider = redact(host);
      }
      if (reply.finish case final value?) {
        reason = value;
        finish = redact(value);
      }
      if (reply.usage case final counts?) {
        final encoded = jsonEncode(counts);
        if (redact(encoded) != encoded) {
          changes.add('Omitted usage containing a credential.');
        } else {
          // Messages reports input and output usage in different events.
          usage = protocol == ProviderProtocol.anthropic
              ? {...?usage, ...counts}
              : counts;
        }
      }
      stopped |= reply.stopped;
      if (!sse || reply.authoritative) {
        completedText = reply.text;
      } else if (reply.text.isNotEmpty) {
        appendToken(reply.text, watch.elapsedMilliseconds);
      }
    }

    // Decode UTF-8 once, preserving the exact text (including SSE framing)
    // for Last Request. Bound bytes before either buffering or decoding.
    final incoming = http
        .timeout(_receiveTimeout)
        .map((part) {
          bytes += part.length;
          if (bytes > replyByteLimit) {
            // Not an HttpException: ProviderFailure.transport would call that
            // a failed connection and drop this text.
            throw StateError(
              'The provider sent more than 16 MiB for one reply, so Keep stopped reading. Usage may be billed. Try again.',
            );
          }
          return part;
        })
        .transform(utf8.decoder)
        .handleError((Object e) {
          invalidEncoding = true;
          throw e;
        }, test: (e) => e is FormatException)
        .map((text) {
          raw.write(text);
          return text;
        });
    try {
      if (sse) {
        final events = incoming.transform(const LineSplitter());
        await for (final line in events) {
          if (!line.startsWith('data:')) continue;
          final data = line.substring(5).trim();
          if (data == '[DONE]' || data.isEmpty) continue;
          accept(protocol.streamEvent(event(jsonDecode(data))));
        }
      } else {
        await incoming.drain<void>();
      }
    } finally {
      bodyBytes = bytes;
      receiveMs = wire.elapsedMilliseconds;
      // The wire receipt redacts credentials. Decode the original payload
      // for inference so that redaction never alters the completion.
      wireText = raw.toString();
      response = invalidEncoding
          ? '[response had invalid UTF-8]'
          : redact(wireText);
      if (invalidEncoding) {
        changes.add('Invalid UTF-8 response omitted from diagnostics.');
      }
    }
    // Responses supplies an authoritative final object even without text deltas.
    if (!sse) {
      if (http.statusCode < 200 || http.statusCode >= 300) {
        throw rejected(redact(wireText));
      }
      if (wireText.trim().isEmpty) throw rejected(null, known: Issue.empty);
      final result = event(jsonDecode(wireText));
      accept(protocol.read(result));
    }
    // A complete Chat Completions body may omit its finish reason. A stream
    // must report one, and Anthropic must also deliver message_stop.
    if (sse
        ? reason != protocol.complete ||
              protocol == ProviderProtocol.anthropic && !stopped
        : reason != protocol.complete &&
              (protocol != ProviderProtocol.chat || reason != null)) {
      throw rejected(
        null,
        known: switch (reason) {
          'length' || 'max_tokens' || 'MAX_TOKENS' => Issue.output,
          'content_filter' ||
          'refusal' ||
          'SAFETY' ||
          'PROHIBITED_CONTENT' ||
          'BLOCKLIST' ||
          'SPII' => Issue.policy,
          'tool_calls' => Issue.capability,
          _ => Issue.interrupted,
        },
      );
    }
    if ((completedText ?? _streamText?.toString() ?? '').trim().isEmpty) {
      if ((_tokens.reasoning ?? 0) > 0) throw StateError(_reasonedOnly);
      throw rejected(null, known: Issue.empty);
    }
    completeContent(
      completedText ?? _streamText?.toString() ?? '',
      watch.elapsedMilliseconds,
    );
  }

  int? firstTextMs, queueMs;
  int? status, elapsed, preparationMs, connectionMs, headersMs, receiveMs;
  Map<String, dynamic>? usage;
  final List<String> changes = [];
  final List<Memory> retrieved;
  String? reasoning;
  int? rankedCount;
  final String? recollection;
  Inference(
    this.operation,
    this.figure,
    this.providerId,
    this.endpoint,
    this.request,
    this.retrieved,
    this.recollection, [
    this._filter,
  ]);

  ({
    int? cacheRead,
    int? cacheWrite,
    int? input,
    int? reasoning,
    int? reported,
    int? readable,
  })
  get _tokens {
    final u = usage ?? const <String, dynamic>{};
    int? tokens(dynamic n) => n is int && n >= 0 ? n : null;
    int? nested(String key, String member) =>
        u[key] is Map ? tokens(u[key][member]) : null;
    final cacheRead =
        tokens(u['cache_read_input_tokens'] ?? u['cachedContentTokenCount']) ??
        nested('prompt_tokens_details', 'cached_tokens') ??
        nested('input_tokens_details', 'cached_tokens');
    final cacheWrite = tokens(u['cache_creation_input_tokens']);
    final input = tokens(
      u['prompt_tokens'] ?? u['input_tokens'] ?? u['promptTokenCount'],
    );
    final reasoning =
        tokens(u['thoughtsTokenCount']) ??
        nested('completion_tokens_details', 'reasoning_tokens') ??
        nested('output_tokens_details', 'reasoning_tokens');
    final candidates = tokens(u['candidatesTokenCount']);
    final reported =
        tokens(u['completion_tokens'] ?? u['output_tokens']) ??
        (candidates == null ? null : candidates + (reasoning ?? 0));
    final separated =
        candidates ??
        (reported != null && reasoning != null && reasoning <= reported
            ? reported - reasoning
            : null);
    return (
      cacheRead: cacheRead,
      cacheWrite: cacheWrite,
      input: input,
      reasoning: reasoning,
      reported: reported,
      readable: _originalReplyText ? separated : null,
    );
  }

  int? get readableTokens => _tokens.readable;
  int? get reportedInput {
    final counts = _tokens;
    final input = counts.input;
    if (input == null) return null;
    // Anthropic's input_tokens excludes cached input. OpenAI's prompt_tokens
    // includes it, also when a gateway adds Anthropic's cache fields.
    if (usage!['prompt_tokens'] == null &&
        (usage!.containsKey('cache_read_input_tokens') ||
            usage!.containsKey('cache_creation_input_tokens'))) {
      return input + (counts.cacheRead ?? 0) + (counts.cacheWrite ?? 0);
    }
    return input;
  }

  int? estimatedInput;
  int? baselineInput;
  // The input budget this request was fitted to, after reserving output.
  int? inputRoom;
  String? requestedModel;

  // Keep the provider accounting alongside the amount of reply text delivered.
  Future<void> recordStats(Vault vault, String outcome) async {
    final (
      :cacheRead,
      :cacheWrite,
      input: _,
      :reasoning,
      :reported,
      readable: knownReadable,
    ) = _tokens;
    final visibleBytes = visible == null ? null : utf8Length(visible!);
    // A completion count can include private reasoning. Trust a separated
    // text count only when the provider's prose survived filtering unchanged.
    final readable =
        outcome == 'Completed' &&
            operation == 'Conversation' &&
            visibleBytes != null &&
            turnUs! > 0
        ? knownReadable ?? (visibleBytes / 3).ceil()
        : null;
    final estimated = readable != null && knownReadable == null;
    final rate = readable == null ? null : readable * 60000000 / turnUs!;
    String? ms(int? value) => value == null ? null : '$value ms';
    final fields = <String, Object?>{
      'Last finished request': {
        'Started (UTC)': started.toUtc().toIso8601String(),
        'Operation': operation,
        'Outcome': outcome,
        ...stats,
        'Finish reason': finish,
        'HTTP status': status,
        'Delivery': eventStream == null
            ? null
            : eventStream!
            ? 'Event stream'
            : 'Buffered',
      },
      'Client timing': {
        'Turn time': ms((turnUs! / 1000).round()),
        'First readable text': ms(
          firstTextMs == null ? null : beforeWatchMs! + firstTextMs!,
        ),
        'Preparation': ms(preparationMs),
        'Account queue': ms(queueMs),
        'Connection setup': ms(connectionMs),
        'Dispatch to headers': ms(headersMs),
        'Dispatch to last byte': ms(receiveMs),
      },
      'Stream & payload': {
        'Text chunks': eventStream == true ? textChunks : null,
        'First to last text chunk': textChunks >= 2
            ? ms(_receivedMs - firstChunkMs!)
            : null,
        'Longest text gap': ms(longestGapMs),
        'Text stream pace': firstChunkMs != null && _receivedMs > firstChunkMs!
            ? '${(bytesAfterFirstChunk * 1000 / (_receivedMs - firstChunkMs!)).round()} B/s'
            : null,
        'Request body': requestBytes == null ? null : '$requestBytes B',
        'Response body': bodyBytes == null ? null : '$bodyBytes B',
        'Readable text': visibleBytes == null ? null : '$visibleBytes B',
      },
      'Token accounting': {
        'Input tokens': reportedInput,
        if (estimatedInput != null) 'Estimated input tokens': estimatedInput,
        'Provider output tokens': reported,
        'Readable reply tokens': estimated ? '≈ $readable' : readable,
        'Reasoning tokens': reasoning,
        'Cache read tokens': cacheRead,
        'Cache write tokens': cacheWrite,
        'Reply throughput': rate == null
            ? null
            : '${estimated ? '≈ ' : ''}${rate.toStringAsFixed(1)} tok/min',
      },
    };
    try {
      await saveRequestStats(
        vault.db,
        providerId,
        outcome,
        readable,
        turnUs!,
        estimated,
        fields,
        of: of,
      );
      if (ProviderAccount.wasRemoved(providerId)) {
        await forgetRemovedAccounts(vault.db);
      }
    } catch (e) {
      // A diagnostics write must never discard a delivered reply.
      changes.add('Could not save Enthusiast stats: $e');
    }
  }
}

const _stops = '.,;:!?…';
final _replyDash = RegExp(
  r'(`+)[\s\S]*?(?:\1(?!`)|$)|(?<![ \t])[ \t]*—(?:[ \t]*—)*[ \t]*',
);
final _endOfPhrase = RegExp(r'''$|[\r\n”’"')\]}]|\*{1,2}(?=\s|$)''');
final _openDashEnd = RegExp(r'\*{0,2}$');
final _leadingReasoning = RegExp(
  r'^\s*<think>[\s\S]*?</think>\s*',
  caseSensitive: false,
);
// Private channels a provider can mix into a reply. The final parser and the
// streaming hold below recognize the same tags, appendices and labels.
const _tags = 'think|analysis|reasoning|tool_call|tool_response';
const _appendices = 'state|metadata|memory|reasoning';
const _labels = 'keep|let go|affect|relationship_state|memory_op';

// Only model content is eligible to become a message. Other provider fields stay in evidence.
String visibleContent(String content, Inference evidence) {
  var body = content;
  final think = _leadingReasoning.firstMatch(body);
  if (think != null) {
    body = body.substring(think.end);
    evidence.changes.add('Separated leading provider reasoning block.');
  }
  RegExp heading(String names) => RegExp(
    r'^[ \t]*##\s+(?:'
    '$names'
    r')\s*$',
    caseSensitive: false,
    multiLine: true,
  );
  final thought = heading('thought').firstMatch(body);
  if (thought != null) {
    body = body.substring(0, thought.start);
    evidence.changes.add('Omitted a private thought appendix.');
  }
  final appendix = heading(_appendices).firstMatch(body);
  if (appendix != null) {
    body = body.substring(0, appendix.start);
    evidence.changes.add('Separated a marked private appendix.');
  }
  if (RegExp(
    '</?(?:$_tags)>|'
    r'<\|(?:im_start|channel|analysis|end)\|>|^[^\S\r\n\u2028\u2029]*(?:##\s+'
    '(?:$_appendices)|(?:$_labels):'
    r'\s)',
    caseSensitive: false,
    multiLine: true,
  ).hasMatch(body)) {
    throw const FormatException(
      'The response mixes a private channel with dialogue. Inspect the raw response or regenerate.',
    );
  }
  final visible = body.trim();
  if (visible.isEmpty) {
    throw FormatException(
      (evidence._tokens.reasoning ?? 0) > 0
          ? _reasonedOnly
          : 'The provider returned no reply text. Try again, or see what came back in Last Request.',
    );
  }
  if (body != visible) evidence.changes.add('Trimmed outer whitespace.');
  return evidence._formatReply(visible);
}

// A reasoning model can finish its turn without leaving its reasoning. The
// reply is not hidden anywhere Keep could show it.
const _reasonedOnly =
    'The model reasoned and then ended without writing a reply. Regenerate. See Last Request.';

// A provider marker can span several SSE events. Withhold its possible prefix
// during streaming so private text cannot flash before final parsing.
final _streamBoundary = RegExp(
  '</?(?:$_tags)|'
  r'<\||^[^\S\r\n\u2028\u2029]*(?:##\s+'
  '(?:thought|$_appendices)|(?:$_labels):)',
  caseSensitive: false,
  multiLine: true,
);
final _unfinishedHeading = RegExp(
  // The completed heading accepts whitespace across lines. Hold a partial
  // header across those same lines so a later chunk cannot make it private
  // after it has already reached the reply.
  r'^[ \t]*#{1,2}(?:\s+(?:([a-z]+)[ \t]*)?)?(?![\s\S])',
  caseSensitive: false,
  multiLine: true,
);
final _headingMarkers = 'thought|$_appendices'.split('|');
final _labelMarkers = [for (final l in _labels.split('|')) '$l:'];
final _tagMarkers = [
  for (final t in _tags.split('|')) ...['<$t', '</$t'],
  '<|',
];

final _longestMarker = [
  ..._labelMarkers,
  ..._tagMarkers,
].map((s) => s.length).reduce(max);

/// The private-channel hold over the whole text received so far. The app
/// holds incrementally through _StreamPreview; this whole-text form is the
/// reference the tests hold that preview to.
@visibleForTesting
String streamingText(String text) {
  final visible = text.contains('<')
      ? text.replaceFirst(_leadingReasoning, '')
      : text;
  final angle = visible.lastIndexOf('<');
  final hash = visible.contains('#');
  if (angle >= 0 || hash || visible.contains(':')) {
    final boundary = _streamBoundary.firstMatch(visible);
    if (boundary != null) return visible.substring(0, boundary.start).trim();
  }
  final heading = hash ? _unfinishedHeading.firstMatch(visible) : null;
  final line =
      1 +
      max<int>(
        max(visible.lastIndexOf('\n'), visible.lastIndexOf('\r')),
        max(visible.lastIndexOf('\u2028'), visible.lastIndexOf('\u2029')),
      );
  final end =
      heading != null &&
          _headingMarkers.any(
            (n) => n.startsWith(heading[1]?.toLowerCase() ?? ''),
          )
      ? heading.start
      : _openMarker(visible.substring(line), _labelMarkers)
      ? line
      : angle >= 0 && _openMarker(visible.substring(angle), _tagMarkers)
      ? angle
      : visible.length;
  return visible.substring(0, end).trim();
}

// Normalizes em dashes in text[from..] into [output] the way _formatReply
// does for a whole reply; text[from - 1] is only left context. Returns the
// input offset, and the output length there, up to which any longer text
// formats the same. A streaming preview resumes there, so the offset is never
// inside a backtick span that may still close, before a dash whose right
// context (up to three characters for _endOfPhrase) has not arrived, or
// inside trailing spaces or tabs that a dash arriving next would join.
({int input, int output}) _formatDashes(
  String text,
  int from,
  StringBuffer output, {
  required bool partial,
}) {
  final start = output.length;
  var at = from, input = from, written = 0, settling = true;
  void settle(int offset, int length) {
    if (!settling) return;
    input = offset;
    written = length - start;
  }

  for (final match in _replyDash.allMatches(text, from)) {
    output.write(text.substring(at, match.start));
    settle(match.start, output.length);
    at = match.end;
    if (match[1] != null) {
      output.write(match[0]); // Literal text inside backticks.
      if (match.end < text.length) {
        settle(match.end, output.length);
      } else {
        settling = false;
      }
      continue;
    }
    // A trailing dash or emphasis mark still needs its right context.
    if (partial && _openDashEnd.matchAsPrefix(text, match.end) != null) {
      return (input: input, output: written);
    }
    final before = match.start == 0 ? '\n' : text[match.start - 1];
    if (_endOfPhrase.matchAsPrefix(text, match.end) != null) {
      if (!_stops.contains(before)) output.write('…');
    } else if (before != '\n' && !_stops.contains(text[match.end])) {
      output.write(_stops.contains(before) ? ' ' : ', ');
    }
    if (match.end + 3 <= text.length) {
      settle(match.end, output.length);
    } else {
      settling = false;
    }
  }
  output.write(text.substring(at));
  var safe = text.length;
  while (safe > at &&
      (text.codeUnitAt(safe - 1) == 0x20 ||
          text.codeUnitAt(safe - 1) == 0x09)) {
    safe--;
  }
  settle(safe, output.length - (text.length - safe));
  return (input: input, output: written);
}

// The line ends of a multiLine `^` (ECMAScript), which streamingText also
// uses to find the last line.
bool _lineEnd(int unit) =>
    unit == 0x0a || unit == 0x0d || unit == 0x2028 || unit == 0x2029;
bool _highSurrogate(int unit) => unit >= 0xd800 && unit <= 0xdbff;
final _nonSpace = RegExp(r'\S');
final _thinkOpen = RegExp('<think>', caseSensitive: false);
final _thinkClose = RegExp('</think>', caseSensitive: false);
final _hashLine = RegExp(r'^\s*#{1,2}\s*$');
final _openHeading = RegExp(r'^#{1,2}(?:\s+(?:[a-z]+[ \t]*)?)?$');
final _lineMarkers = [..._labelMarkers, ..._headingMarkers];

bool _openMarker(String text, List<String> markers) {
  final tail = text.trimLeft();
  if (tail.length > _longestMarker) return false;
  final rest = tail.toLowerCase();
  return markers.any((m) => m.startsWith(rest));
}

/// The streaming preview of one reply, built as its text arrives.
///
/// After each [publish] the preview is what the whole text so far gives
/// through [streamingText], partial dash formatting (_formatDashes) and
/// ReplyFilter.consume, except that a trailing high surrogate always waits
/// for its pair. ReplyFilter used to be the only place that held one, so a
/// Figure with every reply rule off could show a lone surrogate when a
/// provider split an emoji across two JSON escapes, and text layout rejects
/// malformed UTF-16.
///
/// Each stage keeps the point before which no later text can change its
/// result and reads on only from there, so a publish costs the new text plus
/// a short unsettled tail, not the whole reply. Every stage's output only
/// grows: streamingText holds a possible marker back rather than show it and
/// take it back, the dash formatting holds a dash until its right context
/// arrives, and ReplyFilter writes only what it has decided. FigureReply
/// (lib/figure_reply.dart) relies on that to keep the rows it has read.
class _StreamPreview {
  _StreamPreview(this._dashes, this._filter);
  final bool _dashes;
  final ReplyFilter? _filter;
  // Raw text that has arrived since the last publish.
  final pending = StringBuffer();

  // Stage 1, the private-channel hold of streamingText. V is the text after
  // a leading reasoning block, or all of it when there is none; _v holds V
  // from _vBase on. Offsets below are offsets in V.
  String _raw = '';
  // Deciding whether V starts after a <think> block: 0 before its first
  // characters, 1 inside it, 2 in the spaces after it, 3 decided.
  int _lead = 0;
  String _v = '';
  int _vBase = 0;
  // No marker can start before _scanFrom, whatever text arrives later.
  int _scanFrom = 0;
  // The end of the text passed on, and the last line with its first
  // non-space character (null while the line is blank).
  int _passed = 0, _lineStart = 0;
  int? _lineText;
  // The last line's text could still become a label or a heading.
  bool _lineOpen = true;
  bool _started = false, _closed = false;

  // Stage 2, the dash formatting. _u holds its input from _uBase on, and
  // formatting resumes at _uFrom, where _uPassed characters of the output
  // have already been passed on.
  String _u = '';
  int _uBase = 0, _uFrom = 0, _uPassed = 0;

  final _chunks = <String>[];
  String? _text;
  int length = 0, version = 0, scanned = 0;

  String get text => _text ??= _joined();

  String _joined() {
    final all = _chunks.join();
    _chunks
      ..clear()
      ..add(all);
    return all;
  }

  String from(int start) {
    if (start >= length) return '';
    var i = _chunks.length, at = length;
    while (i > 0 && at > start) {
      at -= _chunks[--i].length;
    }
    return _chunks.sublist(i).join().substring(start - at);
  }

  void publish() {
    final added = pending.toString();
    pending.clear();
    scanned = 0;
    var text = _hold(added);
    if (_dashes && text.isNotEmpty) text = _format(text);
    final filter = _filter;
    if (filter != null && text.isNotEmpty) text = filter.append(text);
    if (text.isEmpty) return;
    _chunks.add(text);
    _text = null;
    length += text.length;
    version++;
  }

  // Mirrors _leadingReasoning. Returns where V starts in _raw, or null while
  // a leading reasoning block, or the spaces after it, may still continue.
  // While it does, streamingText shows nothing.
  int? _leading() {
    if (_lead == 0) {
      final first = _nonSpace.firstMatch(_raw);
      if (first == null) return null;
      if (_thinkOpen.matchAsPrefix(_raw, first.start) == null) {
        final head = _raw.substring(first.start).toLowerCase();
        return head.length < 7 && '<think>'.startsWith(head) ? null : 0;
      }
      _raw = _raw.substring(first.start + 7);
      _lead = 1;
    }
    if (_lead == 1) {
      final close = _thinkClose.firstMatch(_raw);
      if (close == null) {
        // Only a closing tag split across chunks needs earlier text.
        _raw = _raw.substring(max(0, _raw.length - 7));
        return null;
      }
      _raw = _raw.substring(close.end);
      _lead = 2;
    }
    final first = _nonSpace.firstMatch(_raw);
    if (first == null) {
      _raw = '';
      return null;
    }
    return first.start;
  }

  String _hold(String added) {
    if (_closed) return '';
    if (_lead < 3) {
      _raw += added;
      final start = _leading();
      if (start == null) return '';
      added = _raw.substring(start);
      _raw = '';
      _lead = 3;
    }
    final at = _vBase + _v.length;
    _v += added;
    final length = at + added.length;
    int rel(int offset) => offset - _vBase;
    var cut = added.length;
    while (cut > 0 && !_lineEnd(added.codeUnitAt(cut - 1))) {
      cut--;
    }
    if (cut > 0) {
      _lineStart = at + cut;
      _lineText = null;
      _lineOpen = true;
    }
    if (_lineText == null) {
      final text = added.substring(cut).trimLeft();
      if (text.isNotEmpty) _lineText = length - text.length;
    }
    final first = _lineText;
    if (_lineOpen && first != null) {
      // Once the start of a line rules out every label and heading, later
      // text on it cannot bring one back.
      final head = _v
          .substring(rel(first), rel(min(length, first + 24)))
          .toLowerCase();
      _lineOpen =
          _lineMarkers.any((m) => m.startsWith(head)) ||
          _openHeading.hasMatch(head);
    }
    scanned += _v.length;

    var end = length;
    final boundary = _streamBoundary.allMatches(_v, rel(_scanFrom)).firstOrNull;
    if (boundary != null) {
      _closed = true;
      end = _vBase + boundary.start;
    } else {
      final heading = _unfinishedHeading
          .allMatches(_v, rel(_scanFrom))
          .firstOrNull;
      final angle = _v.lastIndexOf('<');
      if (heading != null &&
          _headingMarkers.any(
            (n) => n.startsWith(heading[1]?.toLowerCase() ?? ''),
          )) {
        end = _vBase + heading.start;
      } else if (_labelHeld(length)) {
        end = _lineStart;
      } else if (angle >= 0 && _openMarker(_v.substring(angle), _tagMarkers)) {
        end = _vBase + angle;
      } else if (length > _passed &&
          _highSurrogate(_v.codeUnitAt(rel(length - 1)))) {
        end = length - 1;
      }
      _scanFrom = max(_scanFrom, _resume(length));
    }

    var shown = '';
    if (end > _passed) {
      final piece = _v.substring(rel(_passed), rel(end));
      final kept = piece.trimRight();
      shown = _started ? kept : kept.trimLeft();
      if (shown.isNotEmpty) {
        _started = true;
        _passed = end - (piece.length - kept.length);
      }
    }
    final keep = max(_vBase, min(_scanFrom - 1, _passed));
    if (keep > _vBase) {
      _v = _v.substring(keep - _vBase);
      _vBase = keep;
    }
    return shown;
  }

  // streamingText's label hold: the last line is blank or could still
  // become a label. Its text is near the end whenever that can be true, so
  // it lies inside the window.
  bool _labelHeld(int length) {
    final first = _lineText;
    if (first == null) return true;
    if (length - first > _longestMarker) return false;
    return _openMarker(_v.substring(first - _vBase), _labelMarkers);
  }

  // The earliest offset where a marker could still begin once more text
  // arrives: within the longest marker of the end, at the start of a last
  // line whose text could still become a label or heading, or at a `#` line
  // joined to that line by blank lines (`##\s+` crosses line ends).
  int _resume(int length) {
    var resume = max(0, length - _longestMarker);
    if (!_lineOpen) return resume;
    resume = min(resume, _lineStart);
    var line = _lineStart;
    while (line > _vBase && line > 0) {
      var previous = line - 1;
      while (previous > _vBase &&
          !_lineEnd(_v.codeUnitAt(previous - 1 - _vBase))) {
        previous--;
      }
      // A line that starts before the window started before _scanFrom too.
      if (previous == _vBase && _vBase > 0) break;
      final text = _v.substring(previous - _vBase, line - 1 - _vBase);
      if (text.trim().isNotEmpty) {
        if (_hashLine.hasMatch(text)) resume = min(resume, previous);
        break;
      }
      line = previous;
    }
    return resume;
  }

  String _format(String added) {
    _u += added;
    final from = _uFrom - _uBase;
    final output = StringBuffer();
    final settled = _formatDashes(_u, from, output, partial: true);
    scanned += _u.length - from;
    final text = output.toString();
    assert(text.length >= _uPassed, 'Dash formatting took back prose.');
    final shown = text.length > _uPassed ? text.substring(_uPassed) : '';
    _uPassed = text.length - settled.output;
    _uFrom = _uBase + settled.input;
    final keep = max(_uBase, _uFrom - 1);
    if (keep > _uBase) {
      _u = _u.substring(keep - _uBase);
      _uBase = keep;
    }
    return shown;
  }
}

/// Each cancellable operation owns its connection from admission through the
/// final response byte. Cancellation before admission is remembered as well.
class _Flight {
  HttpClient? client;
  // The request this operation built, once it has built one.
  Inference? inference;
  bool cancelled = false;
  String stopNote = 'Stopped before the response finished.';
  final _stopped = Completer<Never>()..future.ignore();
  final Priority _priority;
  _Flight([this._priority = Priority.maintenance]);
  Priority get priority => _priority;

  Future<void> post(
    Inference record,
    ProviderConfig config,
    Uri uri,
    String key,
    Stopwatch connect,
    Stopwatch watch,
    String Function(String) redact,
  ) async {
    final request = await until(
      privateRequest(
        client!,
        'POST',
        uri,
        json: true,
        credential: config.credential(key),
        anthropic: config.anthropic,
        routerMetadata: isRouterHost(uri),
      ),
    );
    record.connectionMs = connect.elapsedMilliseconds;
    final payload = utf8.encode(record.request);
    record.requestBytes = payload.length;
    check();
    request.add(payload);
    record.dispatchMs = watch.elapsedMilliseconds;
    final wire = Stopwatch()..start();
    final http = await until(
      request.close().timeout(
        _receiveTimeout,
        onTimeout: () {
          request.abort();
          throw TimeoutException(null, _receiveTimeout);
        },
      ),
    );
    await record._receive(http, config.protocol, wire, watch, redact);
  }

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    _stopped.completeError(StateError('Request cancelled.'));
    client?.close(force: true);
  }

  void check() {
    if (cancelled) throw StateError('Request cancelled.');
  }

  /// A wait the owner can leave with Stop. Closing the connection ends a
  /// request that is already on the wire. The forecast, a recollection and the
  /// account queue have no connection of this flight's to close, so the turn
  /// stops waiting for them and their own work finishes without it.
  Future<T> until<T>(Future<T> work) => Future.any([work, _stopped.future]);
}

class PendingReply extends _Flight {
  final id = randomId();
  final String? replacedId;
  String? parent, expectedHead;

  PendingReply(String? head, Message? regenerate)
    : expectedHead = head,
      replacedId = regenerate?.id,
      parent = regenerate == null ? head : regenerate.parent,
      super(Priority.reply);
}

/// One recollection per Figure at a time. Started after a reply it is upkeep:
/// it waits behind the owner's requests and gives its slot to one that would
/// otherwise wait for it. Once a turn cannot fit its request without the
/// note, the same recollection is part of that turn and runs to its end.
/// A turn the owner stopped needs no note, so the recollection is upkeep
/// again from that moment and gives way like any other.
class _Recall extends _Flight {
  late final Future<void> done;

  /// The turn that cannot be asked for until this note exists, if any.
  _Flight? neededBy;

  /// A reply waits for this one to end.
  bool awaited = false;

  /// The last message of the span being condensed, once it is chosen.
  String? last;
  _Recall(this.neededBy);
  bool get required => !(neededBy?.cancelled ?? true);
  @override
  Priority get priority => required ? Priority.reply : Priority.maintenance;

  void giveWay() {
    if (required) return;
    stopNote =
        'Set aside so a reply could start. Keep writes it after a later reply.';
    cancel();
  }
}

/// Why upkeep for a Figure is sitting out the next [skip] replies.
typedef _RecallHold = ({
  String conditions,
  int failures,
  int interruptions,
  int skip,
});

/// What one ranked memory costs in the Actor request: the line
/// conversationMessages quotes it as, plus its framing. fidelity_test.dart
/// sizes its corpus with this same function.
int memoryCost(Memory m) => textTokens('${m.kind}: ${m.body}') + 8;

/// Memories take at most a quarter of the Actor's input [limit], and never
/// the room the identity and the current turn need ([minimum]).
int memoryAllowance(int limit, int minimum) => min(limit - minimum, limit ~/ 4);

HttpClient _modelClient() =>
    privateClient(allowLocalModels: true)
      ..connectionTimeout = const Duration(seconds: 20);

// Calibrate comparable, completed text turns from the session inspector.
// Use a conservative upper estimate when providers disagree across turns.
// Never shrink the reserve on a few unusually cheap or cached requests.
// A host that refused a comparable turn for its context counted more than
// the room that turn was fitted to. That alone sets a floor, or the retry
// would send the same request and be refused again. The Director learns
// from its own refused reflections through [operation] (reflection.dart).
double actorScale(
  Iterable<Inference> evidence,
  String provider,
  String model,
  int size, {
  String operation = 'Conversation',
}) {
  final ratios = <double>[];
  var floor = 1.0;
  for (final r in evidence) {
    final raw = r.baselineInput;
    if (raw == null ||
        raw < 256 ||
        raw * 2 < size ||
        raw > size * 2 ||
        r.providerId != provider ||
        r.requestedModel != model ||
        r.operation != operation) {
      continue;
    }
    final room = r.inputRoom;
    if (room != null && r.failure?.issues.contains(Issue.context) == true) {
      floor = max(floor, min(2.0, max(1.05, room / raw * 1.05)));
      continue;
    }
    if (r.error != null || r.visible == null || r.turnUs == null) {
      continue;
    }
    final count = r.reportedInput;
    if (count == null || count <= 0) continue;
    ratios.add(count / raw);
    if (ratios.length == 5) break;
  }
  if (ratios.length < 3) return floor;
  // With five samples tolerate a single outlier. With fewer, err high.
  ratios.sort();
  final upper = ratios.length == 5 ? ratios[3] : ratios.last;
  return max(floor, upper <= 1 ? 1.0 : min(2.0, upper * 1.05));
}

// CONVERSATION OWNERSHIP: one session per open vault, not per visible Figure.
// Kotlin's Room/TurnPipeline split rebuilt inspector state on room changes;
// Keep instead owns evidence, flights and background work here (DISPOSITION.md).
// UI selection is not operation ownership: another Figure can open while a reply
// is running. Moving these maps into a room widget would lose cancellation,
// receipts and outstanding writes when navigation or the active branch changes.
class Conversation extends ChangeNotifier {
  Future<String>? _writer;
  Future<String> get writingDevice => _writer ??= _loadWriter();

  Future<String> _loadWriter() async {
    try {
      late String id;
      await secure.update('keep.reconstruction.writing-device', (saved) {
        id = saved ?? randomId();
        return saved == null ? id : null;
      });
      return id;
    } catch (_) {
      _writer = null;
      rethrow;
    }
  }

  final Vault vault;
  final List<Inference> evidence = [];
  final pendingReplies = <String, PendingReply>{};
  // The room rebuilds on structural changes only. Token arrivals notify the
  // reply widget through its Inference; a full-room rebuild per token repeats
  // navigation, composer and portrait work that cannot change mid-reply.
  final structural = ChangeNotifier();
  void _structural() {
    structural.notifyListeners();
    notifyListeners();
  }

  final _replyShuffles = <String, ({String source, ReplyShuffle shuffle})>{};
  final _idleClients = <HttpClient>[];
  void cancelTurn(String figure) => pendingReplies[figure]?.cancel();

  final _compacting = <String, _Recall>{};

  /// Whether a reply waits for the recollection that is being written.
  @visibleForTesting
  bool replyAwaitsRecall(String figure) =>
      _compacting[figure]?.awaited ?? false;

  _Flight? _drafting;

  /// Ends the Soul compile or opening draft that is being written.
  void stopDraft() => _drafting?.cancel();
  final _recallHolds = <String, _RecallHold>{};
  // Notes written per Figure this session. A turn reads its context before
  // it waits on the provider, so a note can land while its reply is in flight.
  final _notes = <String, int>{};
  final _reflections = <String, _Flight>{};
  Iterable<String> get writingDiary => _reflections.keys;
  final _running = <Future<void>>{};
  Conversation(this.vault);

  // The same lifetime covers a turn's preparation, network operation and
  // persistence. A profile switch also waits for nested background work.
  Future<T> drained<T>(Future<T> Function() work) {
    final done = Completer<void>();
    _running.add(done.future);
    return Future.sync(work).whenComplete(() {
      _running.remove(done.future);
      done.complete();
    });
  }

  Future<void> finish() async {
    while (_running.isNotEmpty) {
      await Future.wait(_running);
    }
    for (final client in _idleClients) {
      client.close();
    }
    _idleClients.clear();
    clearRecallCache();
  }

  // The Actor settings and input limit a recollection ran under. A hold
  // lasts only while they stay the same, since a different model, budget or
  // context is a different request.
  String _recallConditions(Figure f, int limit) =>
      '${jsonEncode(f.route.fields)} $limit';

  // Upkeep after a saved reply. Each attempt is a paid request, so one that
  // failed sits out 1, 3, 7 and then 15 replies. One that gave way to a reply
  // starts again after the next reply, then sits out one more reply each
  // time it gives way again, three at most. A reply that cannot fit without
  // the note asks for it directly and ignores the hold, so upkeep that keeps
  // giving way still gets done before the context overflows.
  void _recallAfterReply(
    Figure f,
    ContextSlice slice,
    int size,
    int limit,
    Map<String, String> documents,
  ) {
    final hold = _recallHolds[f.id];
    if (hold != null &&
        hold.skip > 0 &&
        hold.conditions == _recallConditions(f, limit)) {
      _recallHolds[f.id] = (
        conditions: hold.conditions,
        failures: hold.failures,
        interruptions: hold.interruptions,
        skip: hold.skip - 1,
      );
      return;
    }
    // Each compacted span refers only to immutable source messages.
    // Its model failure stays in the session inspector.
    unawaited(
      _recall(f, slice, size, limit, documents).catchError((Object _) {}),
    );
  }

  Future<void> _recall(
    Figure f,
    ContextSlice slice,
    int total,
    int limit,
    Map<String, String> documents, {
    _Flight? neededBy,
  }) {
    final running = _compacting[f.id];
    if (running != null) {
      if (neededBy != null) running.awaited = true;
      // Upkeep started from another branch writes a note this turn's
      // transcript cannot use.
      final span = running.last;
      final elsewhere =
          neededBy != null &&
          span != null &&
          !slice.recent.any((m) => m.id == span);
      if (!running.cancelled && !elsewhere) {
        if (neededBy != null) running.neededBy = neededBy;
        return running.done;
      }
      // It gave way a moment ago and is still letting go of its slot, or it
      // is condensing another branch. Upkeep has nothing to add. A reply that
      // needs the note starts a new one once that one ends, unless the owner
      // stopped that reply in the meantime.
      if (neededBy == null) return Future.value();
      return running.done.catchError((Object _) {}).then((_) async {
        if (neededBy.cancelled) return;
        await _recall(f, slice, total, limit, documents, neededBy: neededBy);
      });
    }
    final recall = _compacting[f.id] = _Recall(neededBy);
    return recall.done =
        drained(() async {
          try {
            final target = min(8192, limit ~/ 2);
            // Include only complete exchanges. Leave the last three messages
            // intact: the previous exchange and the turn being answered.
            var cut = 0, remaining = total, sourceTokens = 0;
            for (var i = 0; i < slice.recent.length - 3; i++) {
              final m = slice.recent[i];
              final size = textTokens(contextText(m, documents));
              if (sourceTokens + size > limit - 500) break;
              sourceTokens += size;
              remaining -= size;
              if (m.role == 'assistant') {
                cut = i + 1;
                if (remaining + 700 <= target) break;
              }
            }
            if (cut == 0) {
              throw StateError(
                'The recent exchanges and Figure instructions exceed this model’s input budget.',
              );
            }
            final source = slice.recent.take(cut).toList();
            recall.last = source.last.id;
            // The fitted limit, which an account's declared context can
            // make smaller than the route's capacity. activeContext recalls
            // a note only within the same allowance.
            final noteLimit = recallAllowance(limit);
            // partnerLabel (recollection.dart) labels transcript lines. In
            // the middle of a sentence an unnamed partner's role is lower case.
            final partner = partnerLabel(f);
            final result = await infer(
              f,
              'Recollection',
              _sourcePrompt(
                'You are ${f.name}. Recall what happened with ${partner == f.partner ? partner : partner.toLowerCase()} in up to ${min(300, noteLimit ~/ 3)} words. ${f.userSex.isEmpty ? '' : 'Partner sex: ${f.userSex}. '}Preserve who did what, what each of you promised or imagined, the physical details that mattered, and what is unresolved.',
                attributedText(f, source, documents: documents),
              ),
              beforeDispatch: () => _checkIncluded(f.id, source),
            );
            if (textTokens(result.visible!) > noteLimit) {
              result.error =
                  'The recollection exceeded its space in the next request. The original exchanges remain active.';
              throw StateError(result.error!);
            }
            await vault.db.execute(
              'INSERT INTO recollections(figure,first,last,body,basis) VALUES(?,?,?,?,?) ON CONFLICT(figure,first,last) DO UPDATE SET body=excluded.body,basis=excluded.basis',
              [
                f.id,
                source.first.id,
                source.last.id,
                result.visible,
                recollectionBasis(source),
              ],
            );
            _recallHolds.remove(f.id);
            _notes[f.id] = (_notes[f.id] ?? 0) + 1;
          } catch (_) {
            final conditions = _recallConditions(f, limit);
            final held = _recallHolds[f.id];
            final before = held?.conditions == conditions ? held : null;
            final gaveWay = recall.cancelled;
            final failures = min(
              4,
              (before?.failures ?? 0) + (gaveWay ? 0 : 1),
            );
            final interruptions = gaveWay
                ? (before?.interruptions ?? 0) + 1
                : 0;
            final skip = gaveWay
                ? min(interruptions - 1, 3)
                : (1 << failures) - 1;
            if (await stillThere(vault.db, (
              figure: f.id,
              era: f.historyGeneration,
            ))) {
              _recallHolds[f.id] = (
                conditions: conditions,
                failures: failures,
                interruptions: interruptions,
                skip: skip,
              );
            }
            // Only this attempt's own request. A failure before the request
            // was built leaves no record to annotate.
            final record = recall.inference;
            if (!gaveWay && record?.error != null) {
              record!.saved =
                  'No recollection was saved. Keep tries again after $skip more ${skip == 1 ? 'reply' : 'replies'}, or when a reply cannot fit without it.';
            }
            rethrow;
          }
        }).whenComplete(() {
          _compacting.remove(f.id);
          _structural();
        });
  }

  Future<void>? _away;
  final _retryAfter = <String, DateTime>{};
  void _reflectionChanged() => notifyListeners();

  // Only the current, included reply in a locally opted-in room can own a pip.
  // Watch this same projection in the UI and recheck it across provider waits.
  static const wanderingState = '''
    SELECT f.id AS figure, m.id AS head, coalesce(w.slot,0) AS slot, w.body
    FROM figures f JOIN messages m ON m.id=f.head AND m.figure=f.id
    LEFT JOIN wandering w ON w.figure=f.id AND w.head=m.id
    WHERE m.id=? AND m.role='assistant'
      AND EXISTS(SELECT 1 FROM preferences WHERE key='room.option.prepareWandering' AND value='on')
      AND NOT EXISTS(SELECT 1 FROM omissions WHERE id IN (m.id,m.parent))
      AND NOT EXISTS(SELECT 1 FROM messages WHERE figure=f.id AND created>m.created)
    ''';
  final _preparingThoughts = <(String, int), Future<void>>{};

  /// The slot whose thought failed, by message. Every visit to the room builds
  /// a new bubble, which would ask and pay for the same thought again.
  final failedThoughts = <String, int>{};

  Future<void> prepareWanderingThought(
    Figure f,
    String head,
    int slot,
    int elapsedHours,
    bool Function() isDue,
  ) => _preparingThoughts.putIfAbsent(
    (head, slot),
    () =>
        drained(() async {
          const eligible =
              'SELECT figure,head FROM ($wanderingState) WHERE slot<?';
          final args = [head, slot];
          if (!isDue() || await vault.db.getOptional(eligible, args) == null) {
            return;
          }
          final history = await vault.history(f.id, head);
          final included = await includedHistory(vault, f.id, history);
          // The Actor's fitted limit, which an account's declared context can
          // make smaller than the route's. A note too big for the Actor's
          // allowance must not stand in for the exchanges quoted below.
          final account = await ProviderAccount.forRoute(f.route);
          final slice = await activeContext(
            vault,
            f,
            history,
            included,
            limit: account.capacity(f.route) - f.route.budget,
          );
          if (slice.recent.lastOrNull?.id != head) return;
          final recent = slice.recent.reversed.take(6).toList().reversed;
          final answer = await infer(
            f,
            'Wandering thought',
            _sourcePrompt(
              [
                figureIdentity(f, actor: false),
                section('Wandering thought voice', f.thoughtVoice),
                section(
                  'Task',
                  'It has been about $elapsedHours hours since this exchange. In one or two sentences, give one passing thought in your own voice about a detail that stayed with you. Time away from the chat tells you nothing about where either person went.',
                ),
              ].where((s) => s.isNotEmpty).join('\n\n'),
              attributedText(f, recent, separator: '\n'),
            ),
            beforeDispatch: () async {
              await _checkIncluded(f.id, included);
              if (!isDue() ||
                  await vault.db.getOptional(eligible, args) == null) {
                throw StateError('This wandering thought is no longer due.');
              }
            },
          );
          await vault.db.execute(
            '''INSERT INTO wandering(figure,head,slot,body)
         SELECT figure,head,?,? FROM ($eligible) WHERE true
         ON CONFLICT(figure) DO UPDATE SET head=excluded.head,slot=excluded.slot,body=excluded.body''',
            [slot, answer.visible!, ...args],
          );
        }).whenComplete(() {
          _preparingThoughts.remove((head, slot));
        }),
  );

  // The thought moves into the memory. A copy left behind would outlive the
  // memory, and could be saved a second time.
  Future<void> saveWanderingThought(String head, int slot) => drained(
    () => vault.db.writeTransaction((tx) async {
      await tx.execute(
        '''INSERT INTO memories(id,figure,kind,body,pinned,sources)
         SELECT ?,figure,'Figure interpretation',body,0,?
         FROM ($wanderingState) WHERE slot=? AND body IS NOT NULL''',
        [
          randomId(),
          jsonEncode([head]),
          head,
          slot,
        ],
      );
      await tx.execute(
        'UPDATE wandering SET body=NULL WHERE head=? AND slot=?',
        [head, slot],
      );
    }),
  );

  void forgetHistory(Set<String> figures) {
    for (final id in figures) {
      cancelTurn(id);
      _compacting[id]?.cancel();
      _reflections[id]?.cancel();
      _replyShuffles.remove(id);
      _notes.remove(id);
      _recallHolds.remove(id);
      _retryAfter.remove(id);
    }
    failedThoughts.clear();
    forgetEvidence(figures);
  }

  void forgetEvidence([Set<String>? figures]) {
    evidence.removeWhere((e) => figures == null || figures.contains(e.figure));
    clearRecallCache();
    _structural();
  }

  // Last Request is a session inspector, not an archive. Bound the retained
  // wire bodies so a long session cannot accumulate hundreds of full prompts
  // and responses. A count alone is not a bound: a raw stream repeats provider
  // metadata on every token and a request can carry an image, so the text is
  // also capped. A record still shown as a pending reply keeps its place;
  // eviction only drops finished records from the front.
  static const evidenceLimit = 40, evidenceCodeUnits = 16 << 20;
  void _trimEvidence() {
    int size(Inference r) => r.request.length + (r.response?.length ?? 0);
    var total = evidence.fold(0, (n, e) => n + size(e));
    // Keep the latest operation and active replies. Finishing an overlapping
    // response can change the byte total without a new request.
    while (evidence.length > 1 &&
        (evidence.length > evidenceLimit || total > evidenceCodeUnits)) {
      final oldest = evidence
          .where(
            (r) =>
                r != evidence.last &&
                r.elapsed != null &&
                !pendingReplies.values.any((p) => identical(p.inference, r)),
          )
          .firstOrNull;
      if (oldest == null) break;
      total -= size(oldest);
      evidence.remove(oldest);
    }
  }

  // Reuse the same omission rules for queued work, including the reply
  // to an excluded user message. Never send a stale assembled prompt.
  Future<void> _checkIncluded(String figure, List<Message> source) async {
    if ((await includedHistory(vault, figure, source)).length !=
        source.length) {
      throw StateError(
        'A message was left out. Retry with the updated history.',
      );
    }
  }

  // A normal turn is intentionally a sequence of independent commitments:
  // 1. Durable owner message and attachments (including when no model works).
  // 2. Select one branch, fit its sources, and send the exact assembled request.
  // 3. Save the completion to that branch; move the cursor only if still current.
  // Do not make this a transaction spanning inference: the remote call is slow,
  // nontransactional and may fail after the provider has processed the input.
  // Holding SQLite's writer over that call would block sync, draft saves and
  // branch changes; rolling back on HTTP failure would also destroy retry input.
  Future<void> send(
    Figure selected, {
    String? text,
    Message? revise,
    Message? regenerate,
    String? direction,
    Inference? retry,
    List<TurnFile> files = const [],
    void Function()? onUserSaved,
    Future<void> Function()? onSettled,
  }) => drained(() async {
    final figureId = selected.id;
    if (pendingReplies.containsKey(figureId)) {
      throw StateError('A reply is already in progress.');
    }
    if (retry != null &&
        (selected.id != retry.figure ||
            selected.head != retry.replyHead ||
            selected.route.model != retry.dispatch?.route.model ||
            selected.route.endpoint != retry.dispatch?.route.config.ref ||
            retry.hostResult?.next == null ||
            text != null)) {
      throw StateError(
        'The conversation or model changed. Review the current turn before retrying.',
      );
    }
    final pending = PendingReply(selected.head, regenerate);
    if (text != null) pending.parent = null;
    pendingReplies[figureId] = pending;
    final preparation = Stopwatch()..start();
    _structural();
    try {
      // The forecast is a network read independent of the transcript. Start it
      // with the turn so it overlaps local preparation. ignore() only keeps an
      // early-ending turn from reporting it unhandled; the await below still
      // receives its result or failure.
      final forecast = Weather.conditions(vault, figureId)..ignore();
      final f = await vault.figure(figureId);
      if (f.head != selected.head ||
          f.historyGeneration != selected.historyGeneration) {
        throw StateError(
          'The selected conversation changed. Please try again.',
        );
      }
      final rules = ReplyRules(f.replyRules);
      if (_replyShuffles[f.id]?.source != f.replyRules) {
        _replyShuffles.remove(f.id);
      }
      final language = await savedReplyLanguage(vault);
      final birthday = f.shareBirthday ? await vault.declaredBirthday() : null;
      final head = f.head;
      if (regenerate == null) {
        pending.expectedHead = head;
        if (text == null) pending.parent = head;
      }
      var supplied = files;
      // A retake or retry has no new file picker selection. Replay the bytes
      // committed with its parent, including when the original file has moved.
      if (text == null && pending.parent != null) {
        supplied = await messageFiles(vault.db, pending.parent!);
      } else if (revise != null && files.isEmpty) {
        supplied = await messageFiles(vault.db, revise.id);
      }
      final image = supplied.where((a) => a.image).firstOrNull;
      if (text != null) {
        if (text.trim().isEmpty && image == null) {
          throw const FormatException('Enter a message.');
        }
        if (revise == null &&
            head != null &&
            (await vault.db.get('SELECT role FROM messages WHERE id=?', [
                  head,
                ]))['role'] ==
                'user') {
          throw StateError('Retry or revise the unanswered message.');
        }
        checkTurnFiles(supplied);
        // The owner's turn is durable before any provider requirement. An
        // unconfigured model must not discard the typed message.
        final saved = await vault.append(
          f.id,
          revise == null ? head : revise.parent,
          head,
          'user',
          text.trim(),
          files: supplied,
          directed: revise?.directed ?? selected.directing,
          generation: f.historyGeneration,
        );
        pending.parent = pending.expectedHead = saved;
        onUserSaved?.call();
      }
      final account = await ProviderAccount.forRoute(f.route);
      if (image != null && !f.route.acceptsImages) {
        throw StateError(
          'Choose a model that takes images, or turn on Model accepts images in the Actor model settings.',
        );
      }
      final parent = pending.parent;
      final history = await vault.history(f.id, parent);
      if (history.isEmpty || history.last.role != 'user') {
        throw StateError('Select a user message to answer.');
      }
      // Rank memories and compact the same eligible branch for this request.
      final notes = _notes[f.id];
      final limit = account.capacity(f.route) - f.route.budget;
      final included = await includedHistory(vault, f.id, history);
      var slice = await activeContext(
        vault,
        f,
        history,
        included,
        limit: limit,
      );
      if (slice.recent.lastOrNull?.id != parent) {
        throw StateError(
          'This turn was excluded from future replies. Choose an included message to answer.',
        );
      }
      final ranked = await actorMaterial(vault, f, included);
      // Weather can be slow or unavailable while conversation is online. The
      // turn goes out without it. A late reading is cached for the next turn.
      final weather = await pending.until(
        forecast
            .timeout(const Duration(seconds: 3))
            .catchError((_) => null, test: (e) => e is Exception),
      );
      final documents = await vault.attachmentContextFor(f, slice.recent);
      List<Map<String, String>> assemble(
        List<Memory> chosen, [
        ContextSlice? context,
      ]) => conversationMessages(
        f,
        chosen,
        context ?? slice,
        weather: weather?.forecast.line,
        direction: direction,
        documents: documents,
        replyLanguage: language,
        birthday: birthday,
      );
      final scale = image == null
          ? actorScale(
              evidence.reversed,
              account.config.id,
              f.route.model,
              estimateTokens(assemble(const [])),
            )
          : 1.0;
      int estimate(List<Map<String, String>> assembled) =>
          (estimateTokens(assembled) * scale).ceil();
      final minimum = estimate(
        assemble(const [], (recent: [history.last], recalled: null)),
      );
      if (minimum > limit) {
        throw StateError(
          'Identity, current input and applicable lore need about ${grouped(minimum)} input tokens. The Actor model has ${grouped(limit)} after reserving output. Increase context or reduce output by at least ${grouped(minimum - limit)} tokens.',
        );
      }
      // Leave room for the actual exchange after reserving the model's output.
      // Long optional passages are skipped individually, so a smaller later
      // diary impression can still reach the Actor.
      final allowance = memoryAllowance(limit, minimum);
      var memories = withinBudget(ranked, allowance, memoryCost);
      late List<Map<String, String>> messages;
      int measure() => estimate(messages = assemble(memories));
      // Drops the lowest-ranked passages until the request fits or none is left.
      int fitted() {
        var size = measure();
        while (size > limit && memories.isNotEmpty) {
          memories.removeLast();
          size = measure();
        }
        return size;
      }

      var size = fitted();
      while (size > limit) {
        // This reply cannot be asked for until the note exists, so the
        // recollection is part of the turn, not upkeep.
        await pending.until(
          _recall(f, slice, size, limit, documents, neededBy: pending),
        );
        await _checkIncluded(f.id, included);
        slice = await activeContext(vault, f, history, included, limit: limit);
        // The note made room. Choose again from the whole ranking: the list
        // above was emptied while the transcript alone was over the limit,
        // and the reply would otherwise go out with no memories at all.
        memories = withinBudget(ranked, allowance, memoryCost);
        final reduced = fitted();
        if (reduced >= size) {
          throw StateError(
            'The conversation still does not fit after Keep condensed it. Raise Context or lower Output budget in the Actor model settings, or shorten the Figure.',
          );
        }
        size = reduced;
      }
      // Only use spare space. The sample cannot evict a memory, force
      // compaction or by itself trigger paid background upkeep.
      final upkeepSize = size;
      if (f.roomLabel == null) {
        final styled = withEarlierVoice(messages, included, slice);
        if (!identical(styled, messages)) {
          final styledSize = estimate(styled);
          if (styledSize <= limit) {
            messages = styled;
            size = styledSize;
          }
        }
      }
      final filter = rules.isEmpty
          ? null
          : ReplyFilter(
              rules,
              _replyShuffles[f.id]?.shuffle,
              input: history.last.body,
              context: messages.skip(1).map((m) => m['content']!),
            );
      final response = await infer(
        f,
        'Conversation',
        messages,
        memories: memories,
        rankedCount: ranked.length,
        recollection: slice.recalled,
        preparation: preparation,
        inputTokens: size,
        image: image,
        account: account,
        filter: filter,
        once: retry?.hostResult?.next,
        direction: direction,
        regenerate: regenerate,
        // An account queue can outlive the turn or its sharing permissions.
        // Branch switches are fine, but a withdrawn turn must never go out.
        // The reply language is rechecked too: the request carries it.
        beforeDispatch: () async {
          await _checkIncluded(f.id, included);
          if (await savedReplyLanguage(vault) != language) {
            throw StateError('Reply language changed. Retry the reply.');
          }
          if (weather != null && !await Weather.current(vault, f.id, weather)) {
            throw StateError(
              'Weather sharing or conditions changed. Retry the reply.',
            );
          }
          if (memories.isNotEmpty &&
              !await stillEligible(vault, f, included, memories)) {
            forgetEvidence({f.id});
            throw StateError(
              'A memory or diary entry changed. Retry the reply.',
            );
          }
          final current = await vault.db.getOptional(
            """SELECT realTime,shareBirthday FROM figures
               JOIN messages ON messages.figure=figures.id
               WHERE figures.id=? AND messages.id=?""",
            [f.id, parent],
          );
          if (current == null) {
            throw StateError('The originating user message was deleted.');
          }
          if (f.realTime &&
              f.roomLabel == null &&
              current['realTime'] != 'on') {
            throw StateError('Date and time sharing changed. Retry the reply.');
          }
          if (birthday != null &&
              (current['shareBirthday'] != 'on' ||
                  await vault.declaredBirthday() != birthday)) {
            throw StateError('Birthday sharing changed. Retry the reply.');
          }
        },
      );
      // Stop, Unsay or an erase ended this turn while the reply was in flight.
      // The owner asked for that, and after Unsay or an erase the reply has
      // no message to belong to.
      if (pending.cancelled) {
        response.saved =
            'The turn was stopped or withdrawn during inference. The reply was not saved.';
        return;
      }
      try {
        if (!await vault.saveReply(
          f.id,
          parent!,
          pending.expectedHead,
          response.visible!,
          id: pending.id,
        )) {
          response.saved =
              'The active conversation moved during inference. The reply is saved on its original branch in Conversation history.';
        }
        if (filter != null) {
          _replyShuffles[f.id] = (
            source: f.replyRules,
            shuffle: filter.shuffle,
          );
        }
        // A note that landed during this turn already shortened the next
        // request. This turn's own size no longer says upkeep is due.
        if (upkeepSize >= min(12288, limit * 3 ~/ 4) &&
            slice.recent.length >= 5 &&
            _notes[f.id] == notes) {
          _recallAfterReply(f, slice, upkeepSize, limit, documents);
        }
      } catch (e) {
        response.error = 'Reply received. Saving failed. $e';
        rethrow;
      }
    } catch (_) {
      // Stop closes the connection, and withdrawing also deletes the parent
      // message, so the turn fails wherever it is. That failure is the
      // requested outcome, not an error for the room to show.
      if (pending.cancelled) return;
      rethrow;
    } finally {
      try {
        try {
          // The saved branch must be available to the room before the turn
          // is complete. The same monotonic clock spans prep, queue and stalls.
          await onSettled?.call();
        } finally {
          final record = pending.inference;
          if (record != null && record.turnUs != null) {
            record.turnUs = preparation.elapsedMicroseconds;
            await record.recordStats(
              vault,
              pending.cancelled
                  ? 'Cancelled'
                  : record.error == null
                  ? 'Completed'
                  : 'Failed',
            );
          }
        }
      } finally {
        pendingReplies.remove(figureId);
        _trimEvidence();
        _structural();
      }
    }
  });

  // Every model operation enters the same account scheduler: replies,
  // reflections, recollections, thoughts, Soul compiles, openings and dictation
  // edits. Sharing the account limit preserves the provider contract even when
  // they target different models on one account.
  // Transport is deliberately common to every paid model operation. The caller
  // owns the purpose, model selection and domain commit; this method owns encoding,
  // account admission, the actual HTTP lifecycle and diagnostic evidence.
  // Do not take the visible reply from a second completion or rebuild Last Request
  // from prompt objects: provider encoders alter the wire representation, and
  // evidence of what was sent is different from what was displayed or saved.
  // Conversation accounting waits for saveReply; other operations record their
  // transport outcome here, with later domain failures reported separately.
  Future<Inference> infer(
    Figure f,
    String operation,
    List<Map<String, String>> messages, {
    List<Memory> memories = const [],
    int? rankedCount,
    String? recollection,
    Stopwatch? preparation,
    int? inputTokens,
    int? sourceBoundary,
    TurnFile? image,
    ProviderAccount? account,
    ModelSettings? selected,
    Future<void> Function()? beforeDispatch,
    ReplyFilter? filter,
    String? once,
    String? direction,
    Message? regenerate,
    // Admission rank for an operation that registers no flight of its own.
    Priority rank = Priority.maintenance,
    bool draft = false,
  }) => drained(() async {
    final route = selected ?? f.route;
    final connection = account ?? await ProviderAccount.forRoute(route);
    final config = connection.config;
    final replying = operation == 'Conversation';
    final flight =
        switch (operation) {
          'Conversation' => pendingReplies[f.id],
          'Daily reflection' => _reflections[f.id],
          'Recollection' => _compacting[f.id],
          _ => null,
        } ??
        _Flight(rank);
    if (draft) _drafting = flight;
    // Every operation streams, also those that show no preview. Many servers
    // send no header for a buffered response until it is complete, so a long
    // reflection or compile would run into _receiveTimeout and count against
    // the host. For a stream that limit means silence, not a slow answer.
    final uri = config.inferenceUri(route.model, true);
    final budget = route.budget;
    final options = config.options(route, true, budget);
    final sessionId = config.pinFields.contains('session_id')
        ? draft
              ? randomId(16)
              : await vault.routerSession(f.id)
        : null;
    String envelope(HostDispatch? dispatch) => jsonEncode(
      modelEnvelope(
        config,
        route.model,
        options,
        messages,
        image,
        sourceBoundary: sourceBoundary,
        session: sessionId,
        selectedHosts: config.router ? dispatch?.targets : null,
        permissiveHosts: connection.permissiveHosts,
      ),
    );
    flight.check();
    final record = Inference(
      operation,
      f.id,
      config.id,
      uri.toString(),
      envelope(null),
      memories,
      recollection,
      filter,
    );
    if (flight is PendingReply) {
      record.replyHead = flight.expectedHead;
      record.replyDirection = direction;
      record.retake = regenerate;
    }
    record.of = draft && f.historyGeneration == null
        ? null
        : (figure: f.id, era: f.historyGeneration);
    record.speaker = f.name;
    record.reasoning = route.effort;
    record.rankedCount = rankedCount;
    if (replying && image == null) {
      record.requestedModel = route.model;
      record.baselineInput = estimateTokens(messages);
      record.estimatedInput = inputTokens;
    } else if (operation == 'Daily reflection') {
      // What actorScale needs to learn from a reflection the host refused.
      record.requestedModel = route.model;
      record.baselineInput = estimateTokens(messages);
    }
    flight.inference = record;
    evidence.add(record);
    _trimEvidence();
    _structural();
    final watch = Stopwatch()..start();
    record.beforeWatchMs = preparation?.elapsedMilliseconds ?? 0;
    void Function()? release;
    var key = '';
    String redact(String value) =>
        key.isEmpty ? value : value.replaceAll(key, '[credential redacted]');
    try {
      final estimated = inputTokens ?? estimateTokens(messages);
      final room = connection.capacity(route) - budget;
      record.inputRoom = room;
      if (estimated > room) {
        throw StateError(
          'Input is estimated at ${grouped(estimated)} tokens. The active input budget is ${grouped(room)}.',
        );
      }
      key = config.needsCredential ? connection.key : '';
      if (config.needsCredential && key.isEmpty) {
        throw StateError(
          'Enter the API key for ${config.name} in Settings → Models & providers → Providers.',
        );
      }
      // Queue time begins after assembly. A saturated account must not inflate
      // the request-preparation measurement shown in Last Request.
      record.preparationMs = preparation?.elapsedMilliseconds;
      final queued = Stopwatch()..start();
      final admission = connection.admit(
        () => flight.priority,
        giveWay: flight is _Recall ? flight.giveWay : null,
      );
      try {
        release = await flight.until(admission);
      } catch (_) {
        // A stopped turn keeps its place in the queue only to pass the slot
        // on. Dropping the place would strand every request behind it.
        unawaited(admission.then((free) => free()));
        rethrow;
      }
      record.queueMs = queued.elapsedMilliseconds;
      final connect = Stopwatch()..start();
      await connection.checkCurrent();
      if (draft) {
        final profile = await vault.sharedProfile();
        if ((profile?['name'] ?? '') != f.userName ||
            (profile?['userSex'] ?? '') != f.userSex ||
            (profile?['about'] ?? '') != f.about) {
          throw StateError('Your profile changed. Reopen the Figure editor.');
        }
      } else {
        final live = await vault.figure(f.id);
        final destination = operation == 'Daily reflection'
            ? await vault.directorFor(f.id)
            : live.route;
        if (once != null && live.head != record.replyHead ||
            !mapEquals(destination.fields, route.fields) ||
            live.historyGeneration != f.historyGeneration ||
            live.userName != f.userName ||
            live.userSex != f.userSex ||
            live.about != f.about ||
            live.afterDark != f.afterDark ||
            live.compiledRecord != f.compiledRecord ||
            !mapEquals(live.fields, f.fields)) {
          forgetEvidence({f.id});
          throw StateError(
            'Figure, profile or model changed. Retry the request.',
          );
        }
      }
      if (beforeDispatch != null) await beforeDispatch();
      flight.check();
      final dispatch = await dispatchHosts(
        vault.db,
        connection,
        route.model,
        once: once,
      );
      record.dispatch = dispatch;
      if (config.router) record.request = envelope(dispatch);
      flight.check();
      flight.client = _idleClients.isEmpty
          ? _modelClient()
          : _idleClients.removeLast();
      await flight.post(record, config, uri, key, connect, watch, redact);
      return record;
    } catch (e) {
      // requestBytes is set only when the body goes on the wire (_Flight.post).
      // Until then record.request is the pre-dispatch envelope, whose router
      // provider.only lists every allowed host, blocked ones included.
      if (record.requestBytes == null && !flight.cancelled) {
        record.changes.add('Not sent.');
      }
      // A stopped request fails with whatever the closed socket reports.
      // Last Request names what stopped it, not that transport error.
      final failure =
          flight.cancelled ||
              record.requestBytes == null &&
                  (e is FormatException || e is TypeError)
          ? null
          : ProviderFailure.transport(e, record.stage, status: record.status);
      if (failure != null) {
        // A failed payload can echo the request. Retain the bounded diagnosis
        // rather than exposing that envelope through the inspector or logs.
        record.response = null;
        record.error = redact(failure.toString());
        if (record.error != failure.toString()) throw StateError(record.error!);
        record.failure = failure;
        throw failure;
      }
      if (flight.cancelled) record.response = null;
      final detail = e.toString();
      final safe = redact(detail);
      record.error = flight.cancelled ? flight.stopNote : safe;
      if (draft && flight.cancelled) {
        throw StateError('Stopped. Nothing was saved.');
      }
      if (safe != detail) throw StateError(safe);
      rethrow;
    } finally {
      if (identical(_drafting, flight)) _drafting = null;
      record.turnUs = (preparation ?? watch).elapsedMicroseconds;
      final reported = record.failure?.reportedHost ?? record.provider;
      final routed = record.dispatch?.resolve(reported);
      record.stats = {
        'Provider': redact(config.name),
        'Requested host': ?record.dispatch?.requested,
        'Routed backend': ?routed,
        // A name the service reported that matches no requested tag is never
        // scored or blockable (HostDispatch.resolve), but it is the only
        // record of where the turn went: the catch above has dropped
        // record.response for a failure. The room notice (studio.dart) and the Last Request header
        // (editors.dart) read this key. An empty reportedHost means the
        // failure metadata named several hosts (ProviderFailure.interpret).
        if (routed == null &&
            reported != null &&
            record.dispatch?.requested != null)
          'Reported host (unrecognized)': reported.isEmpty
              ? 'More than one host'
              : redact(reported),
        'Model': redact(record.model ?? route.model),
        'Protocol': config.protocol.wireName,
        'Output budget': budget,
      };
      record.elapsed = watch.elapsedMilliseconds;
      record._endStream();
      _trimEvidence();
      final client = flight.client;
      if (client != null) {
        flight.client = null;
        if (record.error == null && !flight.cancelled) {
          _idleClients.add(client);
        } else {
          client.close(force: true);
        }
      }
      // Settle health before admitting the next queued request. Local saves
      // and cancellations are never treated as provider failures.
      try {
        final dispatch = record.dispatch;
        if (dispatch != null && record.dispatchMs != null) {
          final result = await measureHost(
            vault.db,
            dispatch,
            reported: record.failure?.reportedHost ?? record.provider,
            failure: record.failure,
            completed: record.error == null,
            cancelled: flight.cancelled,
            status: record.status,
            usd: record.billedUsd,
            waitMs: replying ? record.hostWait : null,
            pace: replying ? record.hostPace : null,
            tokens: replying ? record.hostTokens : 0,
            of: record.of,
            duration:
                record.receiveMs ?? (record.elapsed! - record.dispatchMs!),
          );
          record.hostResult = result;
          if (result.key != null) {
            record.stats['Host points'] = '${result.strikes} / ${result.limit}';
          }
          if (result.reason != null) {
            record.stats['Last penalty'] = result.reason;
          }
          if (result.banned) {
            record.stats['Automatically blocked'] = result.key!.host;
          }
        }
      } catch (e) {
        record.changes.add('Could not save host reliability: $e');
      } finally {
        release?.call();
      }
      // The Figure or its history can have been deleted while this request was
      // prepared or running. Last Request keeps nothing of it either.
      if (record.of != null && !await stillThere(vault.db, record.of)) {
        forgetEvidence({f.id});
      }
      if (!replying) {
        await record.recordStats(
          vault,
          flight.cancelled
              ? 'Cancelled'
              : record.error == null
              ? 'Completed'
              : 'Failed',
        );
        _structural();
      }
    }
  });
}
