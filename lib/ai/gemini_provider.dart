import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;

import 'ai_config.dart';
import 'ai_provider.dart';

/// Google Gemini over its REST API.
///
/// Uses `streamGenerateContent`, which is stateless: Google's newer Interactions
/// API stores conversations on its servers by default, which is the wrong trade
/// for financial data.
class GeminiProvider implements AiProvider {
  GeminiProvider(this.config, {http.Client? client, this.idleTimeout = const Duration(seconds: 40), this.retryBase = const Duration(seconds: 1)})
      : _client = client ?? http.Client();

  final AiConfig config;
  final http.Client _client;
  final Duration idleTimeout;
  final Duration retryBase;
  static const _maxAttempts = 3;

  @override
  String get name => 'Gemini';
  @override
  bool get isRemote => true;

  @override
  Stream<AiEvent> generate(AiRequest request) async* {
    final body = {
      'systemInstruction': {
        'parts': [
          {'text': request.system}
        ]
      },
      'contents': [for (final t in request.turns) _content(t)],
      if (request.tools.isNotEmpty)
        'tools': [
          {
            'functionDeclarations': [
              for (final t in request.tools)
                {'name': t.name, 'description': t.description, 'parametersJsonSchema': t.parameters},
            ]
          }
        ],
    };

    final parts = <Map<String, dynamic>>[];
    final text = StringBuffer();
    final calls = <ToolCall>[];
    String? finish;
    final response = await _open('streamGenerateContent', body, stream: true);
    if (_switchReason != null) {
      yield AiNotice('${AiConfig.nameOf(config.model)} $_switchReason, so ${AiConfig.nameOf(AiConfig.fallbackModel)} answered.');
    }
    final lines = response.stream.timeout(idleTimeout).transform(utf8.decoder).transform(const LineSplitter());
    try {
      await for (final line in lines) {
        if (!line.startsWith('data:')) continue;
        final payload = line.substring(5).trim();
        if (payload.isEmpty || payload == '[DONE]') continue;
        final chunk = jsonDecode(payload) as Map<String, dynamic>;
        if (chunk['error'] != null) throw _mapError((chunk['error'] as Map)['code'] as int? ?? 500, payload);
        if ((chunk['promptFeedback'] as Map?)?['blockReason'] != null) throw const AiException(AiErrorKind.blocked);
        final candidates = chunk['candidates'] as List?;
        if (candidates == null || candidates.isEmpty) continue;
        final c = candidates.first as Map<String, dynamic>;
        finish = c['finishReason'] as String? ?? finish;
        for (final p in ((c['content'] as Map?)?['parts'] as List? ?? const [])) {
          final part = (p as Map).cast<String, dynamic>();
          parts.add(part);
          final call = part['functionCall'] as Map?;
          if (call != null) {
            calls.add(ToolCall(call['id'] as String? ?? 'call_${calls.length}', call['name'] as String,
                (call['args'] as Map?)?.cast<String, dynamic>() ?? {}));
          } else if (part['text'] is String && part['thought'] != true) {
            text.write(part['text']);
            yield AiTextDelta(part['text'] as String);
          }
        }
      }
    } on TimeoutException {
      throw const AiException(AiErrorKind.timeout);
    } on http.ClientException catch (e) {
      throw AiException(AiErrorKind.offline, e.message);
    } on FormatException catch (e) {
      throw AiException(AiErrorKind.invalid, e.message);
    } on TypeError {
      throw const AiException(AiErrorKind.invalid);
    }
    if (text.isEmpty && calls.isEmpty) {
      throw AiException(finish == null || finish == 'STOP' ? AiErrorKind.invalid : AiErrorKind.blocked, finish ?? '');
    }
    yield AiDone(AiTurn.assistant(text.toString(), calls: calls, raw: {'role': 'model', 'parts': parts}));
  }

  @override
  Future<Map<String, dynamic>> generateJson(
      {required String system, required String prompt, required Map<String, dynamic> schema}) async {
    final response = await _open('generateContent', {
      'systemInstruction': {
        'parts': [
          {'text': system}
        ]
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {'text': prompt}
          ]
        }
      ],
      'generationConfig': {'responseMimeType': 'application/json', 'responseJsonSchema': schema},
    });
    try {
      final data = jsonDecode(await response.stream.bytesToString().timeout(idleTimeout)) as Map<String, dynamic>;
      final parts = ((data['candidates'] as List).first as Map)['content']['parts'] as List;
      final text = parts.where((p) => (p as Map)['thought'] != true).map((p) => (p as Map)['text'] ?? '').join();
      return jsonDecode(text) as Map<String, dynamic>;
    } on TimeoutException {
      throw const AiException(AiErrorKind.timeout);
    } on http.ClientException catch (e) {
      throw AiException(AiErrorKind.offline, e.message);
    } catch (_) {
      throw const AiException(AiErrorKind.invalid);
    }
  }

  static Map<String, dynamic> _content(AiTurn t) => switch (t.role) {
        AiRole.user => {
            'role': 'user',
            'parts': [
              {'text': t.text}
            ]
          },
        AiRole.assistant => t.raw is Map<String, dynamic>
            ? t.raw! as Map<String, dynamic>
            : {
                'role': 'model',
                'parts': [
                  {'text': t.text.isEmpty ? '(no text)' : t.text}
                ]
              },
        AiRole.tool => {
            'role': 'user',
            'parts': [
              for (final r in t.results)
                {
                  'functionResponse': {
                    if (!r.call.id.startsWith('call_')) 'id': r.call.id,
                    'name': r.call.name,
                    'response': r.result,
                  }
                }
            ]
          },
      };

  /// Until when the chosen model is left alone, and why. Asking a model that has
  /// no quota left only wastes time, and failed tries can use up quota too.
  DateTime? _restUntil;
  String? _switchReason;

  /// Sends with retries. Only the opening of a request is retried, so the user
  /// never sees half an answer replaced by another.
  Future<http.StreamedResponse> _open(String method, Map<String, dynamic> body, {bool stream = false}) async {
    if (_restUntil?.isBefore(DateTime.now()) ?? true) {
      _restUntil = null;
      _switchReason = null;
    }
    var model = _restUntil == null ? config.model : AiConfig.fallbackModel;
    for (var attempt = 1;;) {
      AiException error;
      Duration? wait;
      String? reason;
      var rest = const Duration(minutes: 2);
      try {
        final r = await _client.send(_request(model, method, body, stream)).timeout(const Duration(seconds: 30));
        if (r.statusCode == 200) return r;
        final text = await r.stream.bytesToString().timeout(const Duration(seconds: 10));
        error = _mapError(r.statusCode, text);
        wait = _retryDelay(text);
        if (r.statusCode == 429) {
          final daily = text.contains('PerDay');
          reason = daily ? 'has used up its free requests for today' : 'reached its request limit';
          if (daily) rest = const Duration(hours: 1);
        } else if (r.statusCode == 404) {
          reason = 'is not available for this key';
          rest = const Duration(hours: 1);
        } else if (r.statusCode >= 500) {
          reason = 'is too busy right now';
        } else {
          throw error; // A bad key or request fails the same way on any model.
        }
      } on TimeoutException {
        error = const AiException(AiErrorKind.timeout);
        reason = 'took too long';
      } on http.ClientException catch (e) {
        // dart:io socket and TLS failures also arrive as ClientException.
        error = AiException(AiErrorKind.offline, e.message);
      }
      if (reason != null && model != AiConfig.fallbackModel) {
        // The lighter model has a separate quota: move to it at once.
        model = AiConfig.fallbackModel;
        _switchReason = reason;
        _restUntil = DateTime.now().add(rest);
        continue;
      }
      if (attempt >= _maxAttempts) throw error;
      wait ??= retryBase * pow(2, attempt - 1).toInt() + Duration(milliseconds: Random().nextInt(250));
      if (wait > const Duration(seconds: 8)) throw error; // Too long to leave someone waiting.
      attempt++;
      await Future<void>.delayed(wait);
    }
  }

  http.Request _request(String model, String method, Map<String, dynamic> body, bool stream) {
    final base = config.usesProxy
        ? config.proxyUrl.replaceAll(RegExp(r'/+$'), '')
        : 'https://generativelanguage.googleapis.com';
    return http.Request('POST', Uri.parse('$base/v1beta/models/$model:$method${stream ? '?alt=sse' : ''}'))
      ..headers.addAll({
        'content-type': 'application/json',
        // The key travels in a header, never in the URL, so it stays out of logs.
        if (config.usesProxy) 'x-app-token': config.proxyToken else 'x-goog-api-key': config.apiKey,
      })
      ..body = jsonEncode(body);
  }

  static AiException _mapError(int status, String body) {
    final badKey = status == 401 || status == 403 || (status == 400 && body.contains('API_KEY_INVALID'));
    return AiException(
      badKey
          ? AiErrorKind.badKey
          : switch (status) {
              429 => AiErrorKind.rateLimit,
              404 || >= 500 => AiErrorKind.unavailable,
              _ => AiErrorKind.invalid,
            },
      'HTTP $status',
    );
  }

  static Duration? _retryDelay(String body) {
    final m = RegExp(r'"retryDelay"\s*:\s*"(\d+(?:\.\d+)?)s"').firstMatch(body);
    return m == null ? null : Duration(milliseconds: (double.parse(m.group(1)!) * 1000).ceil());
  }
}
