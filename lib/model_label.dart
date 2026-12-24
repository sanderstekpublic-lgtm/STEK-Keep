// Display only. Routes and saved preferences always use the original ID.
class ModelLabel {
  final String identity;
  final String? variant;
  final String? suffix;
  const ModelLabel._(this.identity, [this.variant, this.suffix]);

  static final _separator = RegExp(r'[-_ ]+');
  static const _variants = {
    'flash': 'Flash',
    'pro': 'Pro',
    'max': 'Max',
    'ultra': 'Ultra',
    'lite': 'Lite',
    'mini': 'Mini',
    'turbo': 'Turbo',
    'preview': 'Preview',
  };
  static const _families = {
    'mimo': 'MiMo',
    'kimi': 'Kimi',
    'deepseek': 'DeepSeek',
    'glm': 'GLM',
    'qwen': 'Qwen',
    'minimax': 'MiniMax',
    'gpt': 'GPT',
    'gemini': 'Gemini',
  };
  static final _version = RegExp(r'^[vk]?\d+(?:\.\d+)*$', caseSensitive: false);
  static final _revision = RegExp(
    r'^(?:\d{4,8}|v\d+(?:\.\d+)*)$',
    caseSensitive: false,
  );

  factory ModelLabel.parse(String name) {
    final leaf = name.split('/').last.trim();
    final raw = ModelLabel._(leaf.isEmpty ? name : leaf);
    final parts = leaf.split(_separator);
    if (parts.length < 2) return raw;
    String? variant;
    var index = parts.length;
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].isEmpty) return raw;
      final match = _variants[parts[i].toLowerCase()];
      if (match == null) continue;
      if (i == 0 || variant != null) return raw;
      variant = match;
      index = i;
    }
    final family = _families[parts.first.toLowerCase()];
    // Qualifiers keep their original order. Unknown fine-tunes remain verbatim.
    final suffix = parts.skip(index + 1);
    if (suffix.any(
      (s) =>
          !_revision.hasMatch(s) &&
          !(family != null &&
              const {'uncensored', 'abliterated'}.contains(s.toLowerCase())),
    )) {
      return raw;
    }
    if (family == null &&
        (variant == null || !_version.hasMatch(parts[index - 1]))) {
      return raw;
    }
    if (family != null) parts.first = family;
    if (index > 1 && _version.hasMatch(parts[1])) {
      parts[1] = parts[1].toUpperCase();
    }
    return ModelLabel._(
      parts.take(index).join(' '),
      variant,
      suffix.isEmpty ? null : suffix.join(' '),
    );
  }

  String get display => [identity, ?variant, ?suffix].join(' ');
}

/// A count that is easy to read: 1,048,576. [text] may already hold commas.
String grouped(Object text) {
  final digits = '$text'.replaceAll(',', '');
  return digits.replaceAllMapped(RegExp(r'(?<=^\d+)(?=(\d{3})+$)'), (_) => ',');
}
