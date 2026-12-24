// A loopback provider that answers each request as the test decides, for tests
// of what Keep sends to a model.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/providers.dart';

typedef Lab = ({ProviderAccount account, List<Map> requests});

/// About [words] * 2 estimated tokens: five-letter words and a space each.
String longText(String tag, String word, int words) =>
    '$tag ${List.filled(words, word).join(' ')}';

/// Answers [body] with [text], streamed when the request asked for a stream.
Future<void> answer(HttpResponse res, Map body, String text) async {
  if (body['stream'] == true) {
    res.headers.contentType = ContentType('text', 'event-stream');
    res.write(
      'data: ${jsonEncode({
        'choices': [
          {
            'delta': {'content': text},
            'finish_reason': 'stop',
          },
        ],
      })}\n\n',
    );
  } else {
    res.headers.contentType = ContentType.json;
    res.write(
      jsonEncode({
        'choices': [
          {
            'message': {'role': 'assistant', 'content': text},
            'finish_reason': 'stop',
          },
        ],
      }),
    );
  }
  await res.close();
}

/// Stores a one-slot provider as 'lab'. [respond] writes each response.
Future<Lab> serveLab(
  Future<void> Function(Map body, HttpResponse res) respond, {
  int? context,
}) async {
  final old = HttpOverrides.current;
  HttpOverrides.global = null;
  addTearDown(() => HttpOverrides.global = old);
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  final account = ProviderAccount(
    ProviderConfig({
      'version': 1,
      'id': 'lab',
      'name': 'Lab',
      'endpoint': 'http://127.0.0.1:${server.port}/v1/chat/completions',
      'researched': '2026-12-07',
      'sources': ['https://example.com/docs'],
      'protocol': 'chat-completions',
      'auth': 'bearer',
      'stream': 'sse',
      'parameters': ['max_tokens', 'temperature'],
    }),
    'fictional-lab-credential',
    context,
    1,
  );
  await ProviderAccount.store('lab', account);
  final requests = <Map>[];
  server.listen((req) async {
    final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
    requests.add(body);
    await respond(body, req.response);
  });
  return (account: account, requests: requests);
}
