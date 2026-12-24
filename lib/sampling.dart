/// What a model's own maker publishes for sampling. A null value is one the
/// maker does not state.
typedef Sampling = ({double? temperature, double? topP});

// A tag, date or change of refusals leaves the maker's model in place. A tune
// with a name of its own is somebody else's model.
const _same =
    r'(?:-(?:it|original|latest|fast|uncensored|abliterated|heretic|derestricted))*';

// Read from the makers' model cards and the generation_config.json they ship,
// December 22, 2026: temperature and top_p, then the same without reasoning
// where the maker gives other values. Only a recommendation counts. Settings
// a card reports for its benchmarks do not (Kimi K3 and K3.1). MiniMax M3.1
// Flash has one, but every host Keep may use for it refuses both settings.
const _published = <(String, double?, double?, (double, double)?)>[
  (r'mimo-v2\.(?:5(?:-pro)?|6-(?:flash|pro))', 1, .95, null),
  (r'qwen4-35b-a3b', 1, .95, (.7, .8)),
  (r'qwen3\.8-27b', 1, .95, (.7, .8)),
  (r'qwen3\.6-(?:27b|35b-a3b)', 1, .95, (.7, .8)),
  (r'qwen3\.5-(?:9b|27b|35b-a3b|122b-a10b)', 1, .95, (.7, .8)),
  (r'qwen3\.5-397b-a17b', .6, .95, (.7, .8)),
  (r'qwen3-(?:8b|14b|32b|30b-a3b)', .6, .95, (.7, .8)),
  (r'qwen3-235b-a22b-thinking-2507', .6, .95, null),
  (r'qwen3-(?:235b-a22b|30b-a3b)(?:-instruct)?-2507', .7, .8, null),
  (r'qwen3-next-80b-a3b-instruct', .7, .8, null),
  (r'qwen-?2\.5-72b-instruct', .7, .8, null),
  (r'gemma-4-(?:12b|26b-a4b|31b)', 1, .95, null),
  (r'deepseek-v4-(?:flash|pro)(?:-0423|-0731|-0813)?', 1, 1, null),
  (r'deepseek-v4\.1-flash(?:-1017)?', 1, 1, null),
  (r'deepseek-v3\.2', 1, .95, null),
  (r'deepseek-(?:chat-)?v3\.1', .6, .95, null),
  (r'deepseek-r1-0528', .6, .95, null),
  (r'kimi-k2\.[56]', 1, .95, (.6, .95)),
  (r'kimi-k2\.7-code', 1, .95, null),
  (r'glm-4\.6', 1, null, null),
  (r'glm-4\.7(?:-flash)?', 1, .95, null),
  (r'glm-5(?:\.[12]|\.3(?:-flash)?)?', 1, .95, null),
  (r'minimax-m(?:2\.[157]|3)', 1, .95, null),
  (r'mistral-large-4(?:-0)?', 1, .95, null),
  (
    r'mistral-small-(?:3\.[12]-24b-instruct|24b-instruct-2501)',
    .15,
    null,
    null,
  ),
  (r'ministral-3b-2512', .1, null, null),
  (r'step-5-preview', 1, .95, null),
  (r'hy4(?:-flash)?', .9, 1, null),
  (r'granite-4\.2-8b', 1, .95, null),
];

final _rules = [
  for (final (pattern, temperature, topP, plain) in _published)
    (
      name: RegExp('^(?:$pattern)$_same\$'),
      sampling: (temperature: temperature, topP: topP),
      plain: plain == null ? null : (temperature: plain.$1, topP: plain.$2),
    ),
];

/// The published sampling for [model], or null when its maker states none.
/// [effort] is the reasoning effort the request asks for. A model reasons
/// when nothing is asked, also under NanoGPT's plain ID beside a `:thinking`
/// one: its catalog says it does not, but a one-number answer can still be
/// billed with reasoning tokens.
Sampling? publishedSampling(String model, String effort) {
  var name = model.toLowerCase().split('/').last;
  final thinking = name.endsWith(':thinking');
  if (thinking) name = name.substring(0, name.length - ':thinking'.length);
  for (final rule in _rules) {
    if (rule.name.hasMatch(name)) {
      return effort == 'none' && !thinking
          ? rule.plain ?? rule.sampling
          : rule.sampling;
    }
  }
  return null;
}
