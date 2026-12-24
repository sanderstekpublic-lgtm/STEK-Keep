import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:keep/provider_failure.dart';
import 'package:keep/appearance.dart';

void main() {
  final mimo = {
    'code': 'unsupported_reasoning_effort',
    'param': 'reasoning_effort',
    'type': 'invalid_request_error',
    'message':
        'Invalid value for reasoning_effort on model "xiaomi/mimo-v2.6-flash": "max". Supported values are: none, high.',
    'request_id': 'req_a234abcd',
  };
  test('host parameter evidence survives code casing and a generic type', () {
    for (final code in ['UNSUPPORTED_VALUE', 'Unsupported_Parameter']) {
      final failure = ProviderFailure.interpret({
        'status': 'UNAVAILABLE',
        'host_error': {
          'code': code,
          'type': 'invalid_request_error',
          'param': 'reasoning_effort',
        },
      }, status: 503);
      expect(failure.issues, [Issue.reasoning]);
      expect(failure.details, contains('Upstream'));
    }
  });
  test('specific upstream evidence outranks the router wrapper', () {
    final failure = ProviderFailure.interpret(
      jsonEncode({
        'error': {
          'type': 'invalid_request_error',
          'metadata': {
            'provider_name': 'fixture',
            'raw': jsonEncode({'error': mimo}),
          },
        },
      }),
      status: 400,
      effort: 'max',
    );
    expect(failure.issues, [Issue.reasoning]);
    expect(failure.reason, contains('none, high'));
    expect(failure.details, contains('Upstream'));
    expect(failure.details, contains('req_a234abcd'));
    expect(
      ProviderFailure.interpret({
        'code': 'no_eligible_providers',
        'cause': {'message': 'bad request'},
      }).issues,
      [Issue.routing],
    );
    expect(
      ProviderFailure.interpret({
        'error': {
          'host_error': {'code': 'context_length_exceeded'},
        },
      }, status: 502).issues,
      [Issue.context],
    );
  });
  test(
    'unsupported values, simultaneous complaints and contradictory hosts',
    () {
      final multi = ProviderFailure.interpret({
        'errors': [
          mimo,
          {'code': 'unsupported_parameter', 'param': 'temperature'},
        ],
      });
      expect(multi.issues, containsAll([Issue.sampling, Issue.reasoning]));
      final both = ProviderFailure.interpret({
        'errors': [
          {'code': 'invalid_api_key'},
          {'code': 'context_length_exceeded'},
        ],
      });
      expect(both.issues, [Issue.unknown]);
      expect(both.reason, contains('conflicting'));
    },
  );
  test('plain errors, service identifiers and conservative classification', () {
    for (final pair in <(Object, Issue)>[
      ('insufficient credits', Issue.credit),
      ('concurrency limit exceeded', Issue.concurrency),
      ('no eligible hosts', Issue.routing),
      ('model does not support streaming', Issue.capability),
      ('image input not supported', Issue.image),
      ('audio input not supported', Issue.audio),
      ('structured output not supported', Issue.structured),
      ('invalid json', Issue.format),
      ('missing required parameter', Issue.required),
      ('max_tokens must be smaller', Issue.output),
      (
        {
          'error': {'type': 'overloaded_error'},
        },
        Issue.unavailable,
      ),
      (
        {
          'error': {'status': 'UNAUTHENTICATED'},
        },
        Issue.auth,
      ),
      (
        {
          'error': {'code': 'insufficient_quota'},
        },
        Issue.quota,
      ),
      (
        {
          'error': {'code': 'content_policy_violation'},
        },
        Issue.policy,
      ),
      (
        {
          'error': {'code': 'model_not_found'},
        },
        Issue.model,
      ),
      ('{malformed', Issue.unknown),
      ({'error': 42}, Issue.unknown),
      ('please use maximum reasoning', Issue.unknown),
      (
        {
          'error': {'input': mimo, 'message': 'prompt: insufficient credits'},
        },
        Issue.unknown,
      ),
    ]) {
      expect(ProviderFailure.interpret(pair.$1, status: 400).issues, [
        pair.$2,
      ], reason: pair.$1.toString());
    }
    expect(ProviderFailure.interpret(null, status: 403).issues, [Issue.denied]);
    expect(
      ProviderFailure.interpret(null, status: 429, retry: '3').reason,
      contains('3 seconds'),
    );
    expect(ProviderFailure.interpret(null, status: 400).issues, [
      Issue.unknown,
    ]);
  });
  test('statuses that need no wording to be understood', () {
    for (final body in [
      null,
      {
        'error': {
          'code': 402,
          'message':
              'This request requires more credits, or fewer max_tokens. You requested up to 4300 tokens, but can only afford 1200.',
        },
      },
    ]) {
      expect(ProviderFailure.interpret(body, status: 402).issues, [
        Issue.credit,
      ]);
    }
    for (final body in [
      null,
      {
        'error': {'type': 'server_error'},
      },
    ]) {
      expect(ProviderFailure.interpret(body, status: 500).issues, [
        Issue.fault,
      ]);
    }
  });
  test('an error inside a successful stream keeps its own status', () {
    ProviderFailure streamed(int code) => ProviderFailure.interpret(
      jsonEncode({
        'error': {'code': code, 'message': 'Provider returned error'},
      }),
      status: 200,
    );
    expect(streamed(429).issues, [Issue.rate]);
    expect(streamed(502).issues, [Issue.unavailable]);
    expect(streamed(502).details, contains('502'));
    expect(streamed(7).issues, [Issue.unknown]);
    // A real HTTP status is not overruled by the body.
    expect(
      ProviderFailure.interpret({
        'error': {'code': 502},
      }, status: 429).issues,
      [Issue.rate],
    );
  });
  test('codes for a wrong key and a missing model', () {
    for (final (body, status, issue) in [
      (
        {
          'error': {
            'code': 400,
            'status': 'INVALID_ARGUMENT',
            'message': 'API key not valid. Please pass a valid API key.',
            'details': [
              {'reason': 'API_KEY_INVALID'},
            ],
          },
        },
        400,
        Issue.auth,
      ),
      (
        {
          'type': 'error',
          'error': {'type': 'not_found_error', 'message': 'model: missing'},
        },
        404,
        Issue.model,
      ),
      (
        {
          'error': {
            'code': 404,
            'status': 'NOT_FOUND',
            'message': 'models/missing is not found',
          },
        },
        404,
        Issue.model,
      ),
    ]) {
      expect(ProviderFailure.interpret(body, status: status).issues, [
        issue,
      ], reason: '$body');
    }
  });
  test('a context refusal is one, whichever server words it', () {
    for (final error in [
      {
        'code': 400,
        'type': 'exceed_context_size_error',
        'message':
            'request (9000 tokens) exceeds the available context size (8192 tokens), try increasing it',
      },
      {
        'message':
            'request (9000 tokens) exceeds the available context size (8192 tokens), try increasing it',
      },
      {
        'message':
            "'max_tokens' or 'max_completion_tokens' is too large: 4300. This model's maximum context length is 32768 tokens and your request has 30000 input tokens",
      },
      {
        'type': 'invalid_request_error',
        'message': 'prompt is too long: 210000 tokens > 200000 maximum',
      },
    ]) {
      expect(ProviderFailure.interpret({'error': error}, status: 400).issues, [
        Issue.context,
      ], reason: '$error');
    }
    expect(
      ProviderFailure.interpret({
        'error': {'message': 'max_tokens is too large: 9000.'},
      }, status: 400).issues,
      [Issue.output],
    );
  });
  test('a router without a fitting endpoint names what did not fit', () {
    for (final (message, issue) in [
      ('No endpoints found that support image input', Issue.image),
      (
        'No endpoints found that can handle the requested parameters.',
        Issue.routing,
      ),
    ]) {
      expect(
        ProviderFailure.interpret({
          'error': {'code': 404, 'message': message},
        }, status: 404).issues,
        [issue],
      );
    }
  });
  test('a timeout says how long nothing arrived', () {
    final failure = ProviderFailure.transport(
      TimeoutException(null, const Duration(minutes: 3)),
      RequestStage.sent,
    )!;
    expect(failure.issues, [Issue.timeout]);
    expect(failure.reason, contains('180 seconds'));
    expect(failure.reason, contains('billed'));
  });
  testWidgets(
    'technical disclosure and deliberate recovery never render upstream prose',
    (tester) async {
      final failure = ProviderFailure.interpret(
        {
          'error': {
            ...mimo,
            'message': '<b>secret</b> Authorization: Bearer confidential',
            'request_id': 'bad value',
          },
        },
        stage: RequestStage.streaming,
        effort: 'max',
      );
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) => problemText(c, failure, editActor: () => opens++),
            ),
          ),
        ),
      );
      expect(find.textContaining('billed', findRichText: true), findsWidgets);
      expect(opens, 0);
      await tester.tap(find.text('Technical details'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('unsupported_reasoning_effort'),
        findsOneWidget,
      );
      expect(failure.toString(), isNot(contains('secret')));
      expect(failure.toString(), isNot(contains('confidential')));
      expect(failure.toString(), isNot(contains('bad value')));
      await tester.tap(find.text('Actor settings'));
      expect(opens, 1);
    },
  );
}
