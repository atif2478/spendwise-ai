/// Everything about which model to call, kept apart from UI code.
///
/// Values come from `--dart-define-from-file=env.json` (see env.example.json)
/// or from Settings > AI assistant, where a key is kept in the phone's secure
/// storage. No key is ever written in source code.
class AiConfig {
  const AiConfig({this.apiKey = '', this.proxyUrl = '', this.proxyToken = '', this.model = defaultModel});

  /// The free tier allows far more requests a day on the lighter model, and one
  /// question needs two or more, so it is the default. The stronger model hands
  /// over to it whenever Google is busy or the quota is used up. Current limits:
  /// https://aistudio.google.com/rate-limit
  static const defaultModel = 'gemini-3.5-flash-lite';
  static const strongModel = 'gemini-3.8-flash';
  static const fallbackModel = defaultModel;

  static String nameOf(String model) => switch (model) {
        defaultModel => 'Gemini 3.5 Flash-Lite',
        strongModel => 'Gemini 3.8 Flash',
        _ => model,
      };

  static const _isRelease = bool.fromEnvironment('dart.vm.product');
  static const _envKey = String.fromEnvironment('GEMINI_API_KEY');
  static const _envModel = String.fromEnvironment('GEMINI_MODEL', defaultValue: defaultModel);

  static const environment = AiConfig(
    // A key compiled into a release build can be extracted from the app file, so
    // it is ignored there. Release builds use the proxy or the user's own key.
    apiKey: _isRelease ? '' : _envKey,
    proxyUrl: String.fromEnvironment('AI_PROXY_URL'),
    proxyToken: String.fromEnvironment('AI_PROXY_TOKEN'),
    model: _envModel == '' ? defaultModel : _envModel,
  );

  final String apiKey;
  final String proxyUrl;
  final String proxyToken;
  final String model;

  bool get usesProxy => proxyUrl.isNotEmpty && apiKey.isEmpty;
  bool get isReady => apiKey.isNotEmpty || proxyUrl.isNotEmpty;

  AiConfig copyWith({String? apiKey, String? model}) => AiConfig(
      apiKey: apiKey ?? this.apiKey, proxyUrl: proxyUrl, proxyToken: proxyToken, model: model ?? this.model);
}
