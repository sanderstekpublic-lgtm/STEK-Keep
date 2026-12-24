import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keep/appearance.dart';
import 'package:keep/host_health.dart';
import 'package:keep/model_picker.dart';
import 'package:keep/providers.dart';
import 'package:keep/vault.dart';
import 'package:material_ui/material_ui.dart';

import 'support/room.dart';

ProviderConfig _config(String endpoint, {Map<String, Object?>? routerHosts}) =>
    ProviderConfig({
      'version': 1,
      'id': 'lab',
      'name': 'Lab',
      'endpoint': endpoint,
      'researched': '2026-12-07',
      'sources': ['https://example.com/docs'],
      'protocol': 'chat-completions',
      'auth': 'bearer',
      'stream': 'sse',
      'parameters': ['max_tokens', 'temperature'],
      'routerHosts': ?routerHosts,
    });

const _router = 'https://openrouter.ai/api/v1/chat/completions';
ProviderConfig _openRouter() => ProviderConfig.parse(
  File('docs/openrouter.keep-provider.json').readAsStringSync(),
);
List<String> _listed(ProviderConfig config, String model) => [
  ...(config.json['router']['hosts'] as Map)[model],
];
const _direct = 'https://api.arliai.com/v1/chat/completions';
const _model = 'deepseek/deepseek-v4-flash';
const _messages = [
  {'role': 'user', 'content': 'Which knot holds a fender?'},
];

Map<String, Object?> _envelope(
  ProviderConfig config,
  String model, {
  List<String>? permissiveHosts,
}) => modelEnvelope(
  config,
  model,
  const {'max_tokens': 64},
  _messages,
  null,
  session: config.router ? 'session-1' : null,
  permissiveHosts: permissiveHosts,
);

Matcher _refuses(String part) => throwsA(
  isA<FormatException>()
      .having((e) => e.source, 'source', isNull)
      .having((e) => e.message, 'message', contains(part)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('reviewed companies come from the reviewed tags', () {
    final router = _openRouter();
    expect(router.company('deepinfra/fp8'), 'deepinfra');
    expect(router.company('cloudflare'), 'cloudflare');
    final companies = router.companies;
    expect(companies, containsAll(['deepinfra', 'wafer']));
    expect(companies, isNot(contains('deepinfra/fp8')));
    expect(companies.toSet().length, companies.length);
    expect(_config(_direct).companies, isEmpty);
  });

  group('a router described by its provider file', () {
    const endpoint = 'https://router.example/v1/chat/completions';
    Map<String, dynamic> file({
      Object? fields = const ['allow_fallbacks', 'zdr'],
      Object? tiers = const ['us'],
      Object? hosts = const {
        'lab/model-a': ['kitani', 'wafer', 'wafer-us'],
        'lab/model-b': ['kitani'],
      },
      int version = 3,
      String at = endpoint,
    }) => {
      'version': version,
      'id': 'lab-router',
      'name': 'Lab Router',
      'endpoint': at,
      'researched': '2026-12-11',
      'sources': ['https://example.com/docs'],
      'protocol': 'chat-completions',
      'auth': 'bearer',
      'stream': 'sse',
      'parameters': ['max_tokens', 'temperature'],
      'router': {'fields': fields, 'tiers': ?tiers, 'hosts': hosts},
    };

    test('any endpoint is pinned, with the fields its service documents', () {
      final config = ProviderConfig(file());
      expect(config.router, true);
      expect(config.openRouter, false);
      // No session: this router documents none, and Keep must not need one.
      final body = modelEnvelope(
        config,
        'lab/model-a',
        const {'max_tokens': 64},
        _messages,
        null,
      );
      expect(body['provider'], {
        'only': ['kitani', 'wafer', 'wafer-us'],
        'allow_fallbacks': false,
        'zdr': true,
      });
      expect(body.containsKey('service_tier'), false);
      expect(body.containsKey('session_id'), false);
    });

    test('a router that documents a session is not sent without one', () {
      final config = ProviderConfig(
        file(fields: ProviderConfig.routerFields.split(' ')),
      );
      expect(
        () => modelEnvelope(
          config,
          'lab/model-b',
          const {'max_tokens': 64},
          _messages,
          null,
        ),
        throwsStateError,
      );
      final body = _envelope(config, 'lab/model-b');
      expect(body['provider'], {
        'only': ['kitani'],
        'allow_fallbacks': false,
        'require_parameters': true,
        'zdr': true,
        'data_collection': 'deny',
      });
      expect(body['service_tier'], 'default');
      expect(body['session_id'], 'session-1');
    });

    test('a tier belongs to its company, and permissive hosts narrow', () {
      final config = ProviderConfig(file());
      expect(config.companies, ['kitani', 'wafer']);
      expect(
        (_envelope(
              config,
              'lab/model-a',
              permissiveHosts: ['wafer'],
            )['provider']
            as Map)['only'],
        ['wafer', 'wafer-us'],
      );
      expect(
        () => _envelope(config, 'lab/model-b', permissiveHosts: ['wafer']),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('None of your permissive hosts'),
          ),
        ),
      );
      // Without the file's tier word the same tag is a company of its own.
      expect(ProviderConfig(file(tiers: null)).companies, [
        'kitani',
        'wafer',
        'wafer-us',
      ]);
    });

    test('a model the file does not list is refused and not offered', () {
      final config = ProviderConfig(file());
      expect(
        () => _envelope(config, 'lab/unlisted'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Lab Router has no reviewed serving host'),
          ),
        ),
      );
      final open = ProviderAccount(config, 'k', null, null);
      final limited = ProviderAccount(
        config,
        'k',
        null,
        null,
        permissive: true,
        hosts: const ['wafer'],
      );
      expect(open.offers('lab/model-b'), true);
      expect(open.offers('lab/unlisted'), false);
      expect(limited.offers('lab/model-a'), true);
      expect(limited.offers('lab/model-b'), false);
    });

    test('a description must narrow, and never names a host Keep refuses', () {
      for (final refused in [
        file(fields: ['zdr']),
        file(fields: ['allow_fallbacks']),
        file(fields: ['allow_fallbacks', 'zdr', 'zdr']),
        file(fields: ['allow_fallbacks', 'zdr', 'store']),
        file(fields: 'allow_fallbacks zdr'),
        file(version: 2),
        file(tiers: ['US']),
        file(hosts: <String, Object?>{}),
        file(hosts: {'lab/model-a': <String>[]}),
        file(hosts: {'lab/model-a': 'kitani'}),
        file(
          hosts: {
            'lab/model-a': ['kitani', 'coreweave'],
          },
        ),
        file(
          hosts: {
            'lab/model-a': ['CoreWeave/fp8'],
          },
        ),
        file(
          hosts: {
            'lab/model-a': ['featherless-us'],
          },
        ),
        file(
          hosts: {
            'lab/model-a': ['z-ai'],
          },
        ),
        file(
          hosts: {
            'lab/model-a': ['aion-labs'],
          },
        ),
        file(
          hosts: {
            'lab/model-a': ['deepinfra-flex'],
          },
        ),
        {
          ...file(),
          'protocol': 'responses',
          'parameters': ['max_output_tokens'],
        },
        {
          ...file(),
          'routerHosts': {
            'lab/model-a': ['kitani'],
          },
        },
      ]) {
        expect(
          () => ProviderConfig(refused),
          throwsFormatException,
          reason: '$refused',
        );
      }
    });

    test('the marks name listed companies and choose nothing', () {
      final config = ProviderConfig({
        ...file(),
        'router': {
          ...file()['router'] as Map,
          'permissive': ['wafer'],
        },
      });
      expect(config.marked, ['wafer']);
      // A request follows the owner's choice, not the marks.
      expect((_envelope(config, 'lab/model-a')['provider'] as Map)['only'], [
        'kitani',
        'wafer',
        'wafer-us',
      ]);
      for (final marks in [
        ['wafer-us'],
        ['deepinfra'],
        ['wafer', 'wafer'],
      ]) {
        expect(
          () => ProviderConfig({
            ...file(),
            'router': {...file()['router'] as Map, 'permissive': marks},
          }),
          throwsFormatException,
          reason: '$marks',
        );
      }
      for (final name in ['nanogpt', 'openrouter']) {
        final shipped = ProviderConfig.parse(
          File('docs/$name.keep-provider.json').readAsStringSync(),
        );
        expect(shipped.marked, isNotEmpty);
        expect(shipped.companies, containsAll(shipped.marked));
      }
    });
  });

  group('NanoGPT', () {
    const nano = 'https://nano-gpt.com/api/v1/chat/completions';
    const uncensored = 'z-ai/glm-5.3-uncensored';
    ProviderConfig shipped() => ProviderConfig.parse(
      File('docs/nanogpt.keep-provider.json').readAsStringSync(),
    );

    test('the shipped file pins each model to the hosts it lists', () {
      final config = shipped();
      expect(config.router, true);
      expect(config.openRouter, false);
      final hosts = (config.json['router']['hosts'] as Map)[uncensored];
      expect(hosts, isNotEmpty);
      final body = modelEnvelope(
        config,
        uncensored,
        const {'max_tokens': 64},
        _messages,
        null,
      );
      expect(body['provider'], {
        'only': hosts,
        'allow_fallbacks': false,
        'require_parameters': true,
        'zdr': true,
      });
      expect(body.containsKey('service_tier'), false);
      expect(body.containsKey('session_id'), false);
      // NanoGPT does not class DeepInfra's GLM 5.3 as zero retention.
      expect(
        (config.json['router']['hosts'] as Map)['z-ai/glm-5.3'],
        isNot(contains('deepinfra')),
      );
    });

    test('its region and speed tiers belong to their companies', () {
      final config = shipped();
      expect(config.company('wafer-us'), 'wafer');
      expect(config.company('scx-fast'), 'scx');
      expect(config.company('sailresearch-standard'), 'sailresearch');
      expect(config.company('kitani'), 'kitani');
      final companies = config.companies;
      expect(companies, containsAll(['arnict', 'heabsy', 'kitani', 'wafer']));
      expect(companies.where((c) => c.contains('-')), isEmpty);
      expect(
        (_envelope(
              config,
              'z-ai/glm-5.3',
              permissiveHosts: ['kitani', 'wafer'],
            )['provider']
            as Map)['only'],
        ['kitani', 'wafer', 'wafer-us'],
      );
      final limited = ProviderAccount(
        config,
        'k',
        null,
        null,
        permissive: true,
        hosts: const ['kitani'],
      );
      expect(limited.offers('google/gemma4-31b-splituntied'), true);
      expect(limited.offers('z-ai/glm-4.6'), false);
      expect(limited.offers('lab/unlisted'), false);
    });

    test('a router connection without a host list is refused at send', () {
      // A version 1 OpenRouter connection, with or without the retired
      // routerHosts, is in the same place.
      expect(
        () => _envelope(
          _config(
            _router,
            routerHosts: {
              _model: ['deepinfra/fp8'],
            },
          ),
          _model,
        ),
        throwsStateError,
      );
      for (final endpoint in [
        nano,
        'https://api.nano-gpt.com/api/v1/chat/completions',
        _router,
      ]) {
        final config = _config(endpoint);
        expect(config.router, false);
        expect(
          () => _envelope(config, uncensored),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('Import the current Lab provider file'),
            ),
          ),
        );
      }
      // A name that only looks like NanoGPT is an ordinary endpoint.
      for (final endpoint in [
        'https://nano-gpt.com.example.org/api/v1/chat/completions',
        'https://notnano-gpt.com/api/v1/chat/completions',
      ]) {
        expect(
          _envelope(_config(endpoint), uncensored).containsKey('provider'),
          false,
        );
      }
    });

    test('one literal switch may end a version 2 catalog path', () {
      Map<String, dynamic> file(int version, String path) => {
        'version': version,
        'id': 'nanogpt',
        'name': 'NanoGPT',
        'endpoint': nano,
        'researched': '2026-12-11',
        'sources': ['https://docs.nano-gpt.com/quickstart'],
        'protocol': 'chat-completions',
        'auth': 'bearer',
        'stream': 'sse-usage',
        'parameters': ['max_tokens', 'temperature'],
        'discovery': {'path': path, 'auth': 'none', 'rows': 'data', 'id': 'id'},
      };
      for (final version in [2, 3]) {
        expect(
          ProviderConfig(
            file(version, '/api/v1/models?detailed=true'),
          ).json['discovery']['path'],
          '/api/v1/models?detailed=true',
        );
      }
      for (final refused in [
        file(1, '/api/v1/models?detailed=true'),
        file(2, '/api/v1/models?detailed=true&sort=mostused'),
        file(2, '/api/v1/models?next=//example.org'),
        file(2, '/api/v1/models?'),
        file(4, '/api/v1/models'),
      ]) {
        expect(() => ProviderConfig(refused), throwsFormatException);
      }
    });
  });

  test('sampling is the maker’s, the owner’s, or absent', () {
    final config = ProviderConfig.parse(
      File('docs/nanogpt.keep-provider.json').readAsStringSync(),
    );
    (Object?, Object?) sent(
      String model, {
      String effort = 'default',
      double? temperature,
    }) {
      final body = config.options(
        ModelSettings(model: model, effort: effort, temperature: temperature),
        true,
        4000,
      );
      return (body['temperature'], body['top_p']);
    }

    expect(sent('xiaomi/mimo-v2.6-flash-uncensored'), (1.0, .95));
    expect(sent('xiaomi/mimo-v2.6-pro', temperature: .8), (.8, .95));
    expect(sent('qwen/qwen4-35b-a3b', effort: 'high'), (1.0, .95));
    expect(sent('qwen/qwen4-35b-a3b', effort: 'none'), (.7, .8));
    expect(sent('qwen/qwen3.6-27b:thinking'), (1.0, .95));
    expect(sent('z-ai/glm-4.6'), (1.0, null));
    // No recommendation, or somebody else's tune of the model.
    for (final model in [
      'moonshotai/kimi-k3.1-pro',
      'meta-llama/llama-3.3-70b-instruct',
      'qwen/qwen3.8-27b-novelist',
      'Gemma-4-31B-Agares-v1',
    ]) {
      expect(sent(model), (null, null), reason: model);
      expect(sent(model, temperature: .9), (.9, null), reason: model);
    }
  });

  test('a router request without the limit keeps every reviewed tag', () {
    final body = _envelope(_openRouter(), _model);
    final provider = body['provider'] as Map;
    expect(provider['only'], _listed(_openRouter(), _model));
    expect(provider['allow_fallbacks'], false);
    expect(provider['zdr'], true);
    expect(provider['data_collection'], 'deny');
  });

  test('permissive hosts narrow the reviewed tags and nothing else', () {
    final plain = _envelope(_openRouter(), _model);
    final narrowed = _envelope(
      _openRouter(),
      _model,
      permissiveHosts: ['deepinfra', 'wafer'],
    );
    expect((narrowed['provider'] as Map)['only'], [
      'deepinfra/fp8',
      'wafer/mxfp4',
    ]);
    // Everything except the host list is the request Keep sent before.
    final a = {...plain}..remove('provider');
    final b = {...narrowed}..remove('provider');
    expect(b, a);
    expect(
      {...narrowed['provider'] as Map}..remove('only'),
      {...plain['provider'] as Map}..remove('only'),
    );
  });

  test('a host that was not reviewed for the model is never added', () {
    final body = _envelope(
      _openRouter(),
      'google/gemma-3-27b-it',
      permissiveHosts: ['deepinfra', 'wafer', 'aionlabs'],
    );
    expect((body['provider'] as Map)['only'], ['deepinfra/fp8']);
  });

  test('a model none of the permissive hosts serves is refused locally', () {
    expect(
      () => _envelope(
        _openRouter(),
        'mistralai/mistral-saba',
        permissiveHosts: ['deepinfra'],
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('None of your permissive hosts'),
        ),
      ),
    );
    expect(
      () => _envelope(_openRouter(), _model, permissiveHosts: const []),
      throwsStateError,
    );
  });

  test('an unreviewed router model is still refused first', () {
    expect(
      () => _envelope(
        _openRouter(),
        'lab/unreviewed-model',
        permissiveHosts: ['deepinfra'],
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('no reviewed serving host'),
        ),
      ),
    );
  });

  test('a direct provider sends the same request with or without the note', () {
    final config = _config(_direct);
    expect(
      _envelope(config, 'some-model', permissiveHosts: ['deepinfra']),
      _envelope(config, 'some-model'),
    );
    expect(_envelope(config, 'some-model').containsKey('provider'), false);
  });

  test('an account limits a router only when the switch is on', () {
    final router = _openRouter(), direct = _config(_direct);
    const hosts = ['deepinfra'];
    final off = ProviderAccount(router, 'k', null, null, hosts: hosts);
    final on = ProviderAccount(
      router,
      'k',
      null,
      null,
      permissive: true,
      hosts: hosts,
    );
    final marked = ProviderAccount(direct, 'k', null, null, permissive: true);
    expect(off.permissiveHosts, isNull);
    expect(on.permissiveHosts, hosts);
    expect(marked.permissiveHosts, isNull);

    expect(off.offers('mistralai/mistral-saba'), true);
    expect(on.offers('mistralai/mistral-saba'), false);
    expect(on.offers(_model), true);
    expect(on.offers('lab/unreviewed-model'), false);
    // A router model with no reviewed tag would be refused at send, so it is
    // not offered with the switch off either.
    expect(off.offers('lab/unreviewed-model'), false);
    expect(marked.offers('anything'), true);

    expect(off.label, 'OpenRouter');
    expect(on.label, 'OpenRouter · permissive hosts');
    expect(marked.label, 'Lab · permissive');
    expect(ProviderAccount(direct, 'k', null, null).label, 'Lab');
  });

  group('catalog capabilities', () {
    Map<String, dynamic> file(int version, Map<String, Object?> discovery) => {
      'version': version,
      'id': 'lab',
      'name': 'Lab',
      'endpoint': _direct,
      'researched': '2026-12-08',
      'sources': ['https://example.com/docs'],
      'protocol': 'chat-completions',
      'auth': 'bearer',
      'stream': 'sse',
      'parameters': ['max_tokens'],
      'discovery': {
        'path': '/v1/models',
        'auth': 'none',
        'id': 'id',
        ...discovery,
      },
    };
    const listed = {'field': 'architecture.input_modalities', 'has': 'image'};

    // Rows cut down from the public catalogs as they answered on 2026-12-08.
    test('a boolean property is read as the provider states it', () {
      expect(catalogCapability({'vlm': true}, 'vlm'), true);
      expect(catalogCapability({'vlm': false}, 'vlm'), false);
    });

    test('a nested boolean is read through its path', () {
      const venice = {
        'model_spec': {
          'capabilities': {'supportsVision': true, 'supportsReasoning': false},
        },
      };
      const path = 'model_spec.capabilities.supportsVision';
      expect(catalogCapability(venice, path), true);
      expect(
        catalogCapability(venice, 'model_spec.capabilities.supportsReasoning'),
        false,
      );
      expect(
        catalogCapability({
          'capabilities': {'vision': true},
        }, 'capabilities.vision'),
        true,
      );
    });

    test('a list states the capability only by the exact word', () {
      const vision = {
        'architecture': {
          'modality': 'text+image+video->text',
          'input_modalities': ['text', 'image', 'video'],
        },
      };
      const text = {
        'architecture': {
          'modality': 'text->text',
          'input_modalities': ['text'],
        },
      };
      expect(catalogCapability(vision, listed), true);
      expect(catalogCapability(text, listed), false);
      expect(
        catalogCapability(
          {
            'input_modalities': ['text', 'image'],
          },
          {'field': 'input_modalities', 'has': 'image'},
        ),
        true,
      );
      const tags = {
        'metadata': {
          'tags': ['chat', 'vlm', 'vision', 'reasoning_effort'],
        },
      };
      expect(
        catalogCapability(tags, {'field': 'metadata.tags', 'has': 'vision'}),
        true,
      );
      // Another spelling, another case or a longer word is not the word.
      for (final other in ['Image', 'images', 'image_generation', 'vis']) {
        expect(
          catalogCapability(
            {
              'input_modalities': ['text', other],
            },
            {'field': 'input_modalities', 'has': 'image'},
          ),
          false,
        );
      }
    });

    test('anything else leaves the capability unknown', () {
      const described = {
        'id': 'lab/sees-vl',
        'name': 'Vision model',
        'description': 'Accepts text and images.',
        'vlm': 'true',
        'modality': 'text+image->text',
        'architecture': {'input_modalities': 'text,image'},
        'mixed': ['image', 1],
      };
      expect(catalogCapability(described, 'vlm'), isNull);
      expect(catalogCapability(described, 'missing'), isNull);
      expect(catalogCapability(described, 'name.length'), isNull);
      expect(catalogCapability(described, null), isNull);
      expect(catalogCapability(described, listed), isNull);
      expect(
        catalogCapability(described, {'field': 'modality', 'has': 'image'}),
        isNull,
      );
      expect(
        catalogCapability(described, {'field': 'mixed', 'has': 'image'}),
        isNull,
      );
      expect(
        catalogCapability(described, {'field': 'missing', 'has': 'image'}),
        isNull,
      );
    });

    test('a path reaches the other catalog fields too', () {
      const row = {
        'id': 'm',
        'top_provider': {'context_length': 262144},
      };
      expect(catalogValue(row, 'top_provider.context_length'), 262144);
      expect(catalogValue(row, 'id'), 'm');
      expect(catalogValue(row, 'id.more'), isNull);
    });

    test('version 2 accepts paths and the list form', () {
      ProviderConfig(
        file(2, {
          'context': 'top_provider.context_length',
          'vision': listed,
          'thinking': 'model_spec.capabilities.supportsReasoning',
        }),
      );
      ProviderConfig(file(2, {'vision': 'vlm'}));
    });

    test('version 1 keeps its single-property rule', () {
      ProviderConfig(file(1, {'vision': 'vlm'}));
      expect(
        () => ProviderConfig(file(1, {'vision': listed})),
        throwsFormatException,
      );
      expect(
        () => ProviderConfig(file(1, {'vision': 'capabilities.vision'})),
        throwsFormatException,
      );
      expect(() => ProviderConfig(file(4, {})), throwsFormatException);
    });

    test('version 2 refuses anything that is not a literal path', () {
      for (final bad in <Object>[
        'a.b.c.d.e',
        'a..b',
        '.a',
        'a.',
        'tags[0]',
        'a.*',
        r'$.a',
        {'field': 'tags'},
        {'has': 'image'},
        {'field': 'tags', 'has': ''},
        {'field': 'tags', 'has': 'image', 'any': true},
        {'field': 'tags[0]', 'has': 'image'},
        {
          'field': 'tags',
          'has': ['image'],
        },
      ]) {
        expect(
          () => ProviderConfig(file(2, {'vision': bad})),
          throwsFormatException,
          reason: '$bad',
        );
      }
      // The list form is for capabilities only.
      expect(
        () => ProviderConfig(
          file(2, {
            'available': {'field': 'tags', 'has': 'live'},
          }),
        ),
        throwsFormatException,
      );
      expect(
        () => ProviderConfig(file(2, {'rows': 'result.models'})),
        throwsFormatException,
      );
    });
  });

  test('the shipped provider files import', () {
    for (final name in ['arliai', 'nanogpt', 'openrouter']) {
      final config = ProviderConfig.parse(
        File('docs/$name.keep-provider.json').readAsStringSync(),
      );
      expect(config.id, name);
    }
    final openrouter = ProviderConfig.parse(
      File('docs/openrouter.keep-provider.json').readAsStringSync(),
    );
    expect(openrouter.router, true);
    expect(
      catalogCapability({
        'architecture': {
          'input_modalities': ['text', 'image'],
        },
      }, openrouter.json['discovery']['vision']),
      true,
    );
  });

  test('a refusal names the rule that was broken', () {
    expect(
      () => checkedEndpoint('https://example.com:8443/v1/chat/completions'),
      _refuses('port 443'),
    );
    expect(
      () => ProviderConfig({
        ..._config(_direct).json,
        'notes': 'First line.\nSecond line.',
      }),
      _refuses('one line'),
    );
  });

  group('a saved connection', () {
    useThrowawayVault();
    setUp(() {
      final old = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = old);
    });

    // A provider on this machine. [answer] writes the reply to one path.
    Future<int> serve(void Function(String path, HttpResponse res) answer) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await req.drain<void>();
        answer(req.uri.path, req.response);
        await req.response.close();
      });
      return server.port;
    }

    void models(HttpResponse res, List<Map<String, Object?>> rows) {
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode({'data': rows}));
    }

    ProviderAccount lab(
      int port, {
      Map<String, Object?> discovery = const {},
      bool status = false,
    }) => ProviderAccount(
      ProviderConfig({
        'version': 1,
        'id': 'lab',
        'name': 'Lab',
        'endpoint': 'http://127.0.0.1:$port/v1/chat/completions',
        'researched': '2026-12-07',
        'sources': ['https://example.com/docs'],
        'protocol': 'chat-completions',
        'auth': 'none',
        'stream': 'sse',
        'parameters': ['max_tokens'],
        'discovery': {
          'path': '/v1/models',
          'auth': 'none',
          'rows': 'data',
          'id': 'id',
          ...discovery,
        },
        if (status)
          'status': {
            'path': '/status',
            'auth': 'none',
            'rows': 'data',
            'id': 'id',
            'context': 'size',
          },
      }),
      '',
      null,
      1,
    );

    test('a taken name and a changed connection are different refusals', () async {
      final first = lab(9), second = lab(10);
      await ProviderAccount.store('lab', first);
      await expectLater(
        ProviderAccount.store('lab', second),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('already has a provider with the ID "lab"'),
          ),
        ),
      );
      await ProviderAccount.store('lab', second, previous: first);
      await expectLater(
        ProviderAccount.store('lab', null, previous: first),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Provider changed'),
          ),
        ),
      );
    });

    test('a page in place of a model list is not quoted', () async {
      final port = await serve(
        (_, res) => res.write('<html><body>Sign in to the harbour</body></html>'),
      );
      final account = lab(port);
      await ProviderAccount.store('lab', account);
      await expectLater(account.models(), _refuses('other than JSON'));
    });

    test('a price per token has no stray digits per million', () async {
      final port = await serve(
        (_, res) => models(res, [
          for (var n = 1; n <= 400; n++)
            {'id': 'm$n', 'in': '${n}e-8', 'out': '${n}e-8'},
        ]),
      );
      final account = lab(
        port,
        discovery: {
          'inputPrice': 'in',
          'outputPrice': 'out',
          'priceUnit': 'usdPerToken',
        },
      );
      await ProviderAccount.store('lab', account);
      final listed = await account.models();
      expect(listed, hasLength(400));
      for (final model in listed) {
        final cents = int.parse(model.id.substring(1));
        expect(model.outputPrice, cents / 100, reason: model.id);
      }
    });

    test('a status list that fails is named until it loads', () async {
      var broken = true;
      final port = await serve((path, res) {
        if (path == '/status' && broken) {
          res.statusCode = 500;
        } else {
          models(res, [
            {'id': 'lab/alpha', 'size': 65536},
          ]);
        }
      });
      final account = lab(port, status: true);
      await ProviderAccount.store('lab', account);
      expect((await account.models()).single.context, isNull);
      expect(
        ProviderAccount.statusProblems['lab'],
        contains('The status list did not load.'),
      );
      broken = false;
      expect((await account.models(refresh: true)).single.context, 65536);
      expect(ProviderAccount.statusProblems['lab'], isNull);
    });

    void desktop(WidgetTester t) {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1400, 1100);
      addTearDown(t.view.reset);
    }

    Future<Vault> show(
      WidgetTester t,
      Widget Function(Vault vault) page, [
      Future<void> Function(Vault vault)? before,
    ]) async {
      desktop(t);
      final vault = (await t.runAsync(() async {
        final vault = await Vault.open();
        await before?.call(vault);
        return vault;
      }))!;
      await t.pumpWidget(
        MaterialApp(
          theme: keepTheme(KeepPalette.keep),
          home: Scaffold(body: page(vault)),
        ),
      );
      return vault;
    }

    Future<Vault> browse(WidgetTester t, String shortlist) async {
      final account = (await t.runAsync(() async {
        final port = await serve(
          (_, res) => models(res, [
            for (final name in ['alpha', 'bravo', 'charlie'])
              {'id': 'lab/$name'},
          ]),
        );
        final account = lab(port);
        await ProviderAccount.store('lab', account);
        // The picker then reads the list from memory.
        await account.models();
        return account;
      }))!;
      final vault = await show(
        t,
        (vault) => ModelPicker(account, vault, ModelRole.actor),
        (vault) => vault.db.execute('INSERT INTO preferences VALUES(?,?)', [
          'recommend.Actor.lab',
          shortlist,
        ]),
      );
      await t.until(
        () => find.text('alpha').evaluate().isNotEmpty,
        'the models',
      );
      await t.pumpAndSettle();
      return vault;
    }

    Future<void> close(WidgetTester t, Vault vault) async {
      await t.pumpWidget(const SizedBox());
      await t.settle(vault.close(), 'the vault to close');
    }

    testWidgets('the shortlist keeps to the search', (t) async {
      final vault = await browse(t, 'lab/alpha\nlab/bravo');
      await t.tap(find.text('Shortlist'));
      await t.pumpAndSettle();
      expect(find.textContaining('lab/bravo'), findsWidgets);
      await t.enterText(find.byType(TextField), 'alpha');
      await t.tap(find.text('Shortlist'));
      await t.pumpAndSettle();
      expect(find.textContaining('lab/alpha'), findsWidgets);
      expect(find.textContaining('lab/bravo'), findsNothing);
      await close(t, vault);
    });

    testWidgets('an empty shortlist says how to fill it', (t) async {
      final vault = await browse(t, '');
      await t.tap(find.text('Shortlist'));
      await t.pumpAndSettle();
      expect(
        find.text(
          'Your Fabulous Five for Lab is empty. Choose Edit Fabulous Five to add model IDs.',
        ),
        findsOneWidget,
      );
      await close(t, vault);
    });

    testWidgets('a group tells a screen reader whether it is open', (t) async {
      final vault = await browse(t, '');
      final row = find.widgetWithText(ListTile, 'alpha').first;
      expect(
        t.getSemantics(row),
        isSemantics(hasExpandedState: true, isExpanded: false),
      );
      await t.tap(row);
      await t.pumpAndSettle();
      expect(
        t.getSemantics(row),
        isSemantics(hasExpandedState: true, isExpanded: true),
      );
      await close(t, vault);
    });

    testWidgets('only a plan with a limit is a choice', (t) async {
      final shipped = [
        for (final name in ['openrouter', 'arliai'])
          ProviderConfig.parse(
            File('docs/$name.keep-provider.json').readAsStringSync(),
          ),
      ];
      final vault = await show(t, ProvidersDialog.new, (_) async {
        for (final config in shipped) {
          await ProviderAccount.store(
            config.id,
            ProviderAccount(config, 'invented', null, 1),
          );
        }
      });
      for (final config in shipped) {
        await t.until(
          () => find.text(config.name).evaluate().isNotEmpty,
          config.name,
        );
        await t.tap(find.text(config.name));
        await t.until(
          () => find.text('Save provider').evaluate().isNotEmpty,
          'the editor',
        );
        await t.pumpAndSettle();
        expect(
          find.byType(ActionChip),
          config.id == 'openrouter' ? findsNothing : findsWidgets,
        );
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
      }
      await close(t, vault);
    });

    testWidgets('a removed provider leaves no host settings', (t) async {
      final vault = await show(t, ProvidersDialog.new, (vault) async {
        await ProviderAccount.store('lab', lab(9));
        await pinHost(vault.db, 'lab', 'test', 'first');
      });
      await t.until(() => find.text('Lab').evaluate().isNotEmpty, 'the row');
      await t.tap(find.byTooltip('Show menu'));
      await t.pumpAndSettle();
      await t.tap(find.text('Remove'));
      await t.until(
        () => find.text('Remove Lab?').evaluate().isNotEmpty,
        'the question',
      );
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Remove'));
      await t.until(() => find.text('Lab').evaluate().isEmpty, 'the removal');
      // Queued behind the deletion.
      final left = await t.settle(
        vault.db.writeTransaction(
          (tx) => tx.getAll(
            "SELECT key FROM preferences WHERE key GLOB 'host.*'",
          ),
        ),
        'the read',
      );
      expect(left, isEmpty);
      await close(t, vault);
    });
  });

  test('model settings are untouched by the account note', () {
    // The note lives on the account. A route carries no copy of it.
    expect(const ModelSettings().fields.containsKey('permissive'), false);
  });
}
