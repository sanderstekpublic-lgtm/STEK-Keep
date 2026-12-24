import 'dart:convert';
import 'provider_failure.dart';
import 'attachments.dart';

// Each protocol has its own credential header, output budget, streaming usage
// and reasoning control. Native protocols require their single budget field.
// Protocol adapters translate one semantic message list into each provider's
// real envelope and reply events. The Conversation owns context and the HTTP
// boundary, not these encoders. A compatible response shape does not make
// reasoning, output budgets, streaming completion or caching interchangeable;
// change both encoding and receipt interpretation when extending a protocol.
enum ProviderProtocol {
  chat(
    'chat-completions',
    'Authorization',
    'max_tokens max_completion_tokens',
    'stop',
    readChat,
    'reasoning_effort reasoning.effort',
  ),
  anthropic(
    'anthropic-messages',
    'x-api-key',
    'max_tokens',
    'end_turn',
    readAnthropic,
  ),
  responses(
    'responses',
    'Authorization',
    'max_output_tokens',
    'completed',
    readResponses,
    'reasoning.effort',
  ),
  gemini(
    'gemini-content',
    'x-goog-api-key',
    'maxOutputTokens',
    'STOP',
    readGemini,
  );

  final String wireName, header, budgets, complete;
  final String? reasoning;
  final NativeReply Function(Map) read;
  const ProviderProtocol(
    this.wireName,
    this.header,
    this.budgets,
    this.complete,
    this.read, [
    this.reasoning,
  ]);
  String get auth => header == 'Authorization' ? 'bearer' : 'api-key';

  // Inference._receive (conversation.dart) turns every error, block and
  // incomplete status a provider reports into a ProviderFailure before an
  // event or a whole body reaches these readers.
  NativeReply streamEvent(Map event) {
    final type = event['type'];
    if (this == responses) {
      return switch (type) {
        'response.output_text.delta' => NativeReply(text: event['delta']),
        'response.completed' => read(event['response']),
        _ => const NativeReply(),
      };
    }
    if (this == anthropic) {
      return switch (type) {
        'message_start' => read(event['message']),
        'content_block_start' => read({
          'content': [event['content_block']],
        }),
        'content_block_delta' when event['delta']?['type'] == 'text_delta' =>
          NativeReply(text: event['delta']['text']),
        'message_delta' => NativeReply(
          finish: event['delta']?['stop_reason'],
          usage: event['usage'],
        ),
        'message_stop' => const NativeReply(stopped: true),
        _ => const NativeReply(),
      };
    }
    return read(event);
  }

  Map<String, Object?> envelope(
    String model,
    Map<String, Object?> options,
    List<Map<String, String>> messages,
    TurnFile? image, {
    required bool ephemeral,
    int? sourceBoundary,
  }) {
    final system = <Map<String, Object?>>[], turns = <Map<String, Object?>>[];
    final lastReply = ephemeral
        ? sourceBoundary ??
              messages.lastIndexWhere((m) => m['role'] == 'assistant')
        : -1;
    for (final (index, m) in messages.indexed) {
      final role = m['role']!, text = m['content']!;
      final attached = index == messages.length - 1 ? image : null;
      final marked = ephemeral && (role == 'system' || index == lastReply);
      late final block = <String, Object?>{
        if (this != gemini) 'type': this == responses ? 'input_text' : 'text',
        'text': text,
        if (marked) 'cache_control': {'type': 'ephemeral'},
      };
      // Messages and Gemini carry system instructions outside the turn list.
      // Preserve the position of every remaining turn when lifting the system
      // blocks out.
      if (role == 'system' && (this == anthropic || this == gemini)) {
        system.add(block);
        continue;
      }
      final wireRole = this == gemini && role == 'assistant' ? 'model' : role;
      final content = this == gemini ? 'parts' : 'content';
      final plain = this != gemini && attached == null && !marked;
      final previous = turns.lastOrNull;
      // Two turns in a row from one role become one turn. A Director task
      // follows its quoted exchanges, and an excluded reply leaves two partner
      // messages side by side. Some chat templates refuse a request whose
      // roles do not alternate. A cache mark stays on its own block.
      if (previous != null &&
          role != 'system' &&
          previous['role'] == wireRole) {
        final earlier = previous[content];
        turns.last = {
          'role': wireRole,
          content: plain && earlier is String
              ? '$earlier\n\n$text'
              : [
                  if (earlier is String)
                    {
                      if (this != gemini)
                        'type': this == responses ? 'input_text' : 'text',
                      'text': earlier,
                    }
                  else
                    ...earlier as List,
                  block,
                  if (attached != null) _image(attached),
                ],
        };
      } else if (plain) {
        turns.add(m);
      } else {
        turns.add({
          'role': wireRole,
          content: [block, if (attached != null) _image(attached)],
        });
      }
    }
    return switch (this) {
      gemini => {
        'systemInstruction': {'parts': system},
        'contents': turns,
        'generationConfig': {
          for (final e in options.entries)
            if (e.key != 'stream') e.key: e.value,
        },
      },
      responses => {'model': model, ...options, 'store': false, 'input': turns},
      _ => {
        'model': model,
        if (system.isNotEmpty) 'system': system,
        'messages': turns,
        ...options,
      },
    };
  }

  Map<String, Object?> _image(TurnFile image) {
    final data = base64Encode(image.bytes);
    late final url = 'data:${image.mime};base64,$data';
    return switch (this) {
      anthropic => {
        'type': 'image',
        'source': {'type': 'base64', 'media_type': image.mime, 'data': data},
      },
      gemini => {
        'inlineData': {'mimeType': image.mime, 'data': data},
      },
      responses => {'type': 'input_image', 'image_url': url, 'detail': 'low'},
      chat => {
        'type': 'image_url',
        'image_url': {'url': url, 'detail': 'low'},
      },
    };
  }
}

class NativeReply {
  final String text;
  final String? finish, model, provider;
  final Map<String, dynamic>? usage;
  // Responses delivers an authoritative final text even after streaming
  // provisional deltas. Anthropic signals stream completion with message_stop.
  final bool authoritative, stopped;
  const NativeReply({
    this.text = '',
    this.finish,
    this.model,
    this.provider,
    this.usage,
    this.authoritative = false,
    this.stopped = false,
  });
}

// Gemini can interleave thought and visible parts in the same candidate.
// Usage can arrive separately from content. The raw trace retains both.
NativeReply readGemini(Map event) {
  final choices = event['candidates'] as List?;
  if (choices != null && choices.length > 1) {
    throw const FormatException('Expected one Gemini candidate.');
  }
  final answer = choices?.firstOrNull;
  final visible = StringBuffer();
  for (final p in answer?['content']?['parts'] as List? ?? const []) {
    if (p['functionCall'] != null || p['executableCode'] != null) {
      throw const FormatException('Unexpected tool use in a reply.');
    }
    if (p['thought'] != true && p['text'] is String) visible.write(p['text']);
  }
  return NativeReply(
    text: visible.toString(),
    finish: answer?['finishReason'],
    model: event['modelVersion'],
    usage: event['usageMetadata'],
  );
}

NativeReply readResponses(Map response) {
  final text = StringBuffer();
  if (response['status'] != 'completed') {
    throw FormatException('Incomplete model response (${response['status']}).');
  }
  for (final item in response['output'] as List) {
    if (item['type'] == 'reasoning') continue;
    if (item['type'] != 'message' || item['role'] != 'assistant') {
      throw const FormatException('Unexpected output item in a reply.');
    }
    for (final part in item['content'] as List) {
      if (part['type'] == 'refusal') {
        throw ProviderFailure.interpret(null, known: Issue.policy);
      }
      if (part['type'] == 'output_text') text.write(part['text'] as String);
    }
  }
  return NativeReply(
    text: text.toString(),
    authoritative: true,
    finish: response['status'],
    model: response['model'],
    usage: response['usage'],
  );
}

// A Chat Completions stream chunk carries a delta where a complete response
// carries a message. Both share the choice, finish, usage and router fields.
NativeReply readChat(Map event) {
  final choice = (event['choices'] as List?)?.firstOrNull;
  final message = choice?['delta'] ?? choice?['message'];
  if (message?['refusal'] is String &&
      (message['refusal'] as String).isNotEmpty) {
    throw ProviderFailure.interpret(null, known: Issue.policy);
  }
  // Some servers send an empty list with every complete message.
  if (message?['tool_calls'] case final calls?
      when calls is! List || calls.isNotEmpty) {
    throw const FormatException('Unexpected tool call in a reply.');
  }
  return NativeReply(
    text: message?['content'] is String ? message['content'] : '',
    finish: choice?['finish_reason'],
    model: event['model'],
    usage: event['usage'] is Map<String, dynamic> ? event['usage'] : null,
    provider: event['provider'],
  );
}

NativeReply readAnthropic(Map message) {
  final blocks = message['content'] as List? ?? const [];
  if (blocks.any((b) => b['type'] == 'tool_use')) {
    throw const FormatException('Unexpected tool call in a reply.');
  }
  return NativeReply(
    text: [
      for (final b in blocks)
        if (b['type'] == 'text') b['text'] as String,
    ].join(),
    finish: message['stop_reason'],
    model: message['model'],
    usage: message['usage'],
  );
}
