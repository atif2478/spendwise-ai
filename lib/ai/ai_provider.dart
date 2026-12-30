/// Provider-neutral contract. The agent and the UI only know these types, so
/// adding another model vendor means writing one class that implements
/// [AiProvider].
library;

class ToolCall {
  const ToolCall(this.id, this.name, this.args);
  final String id;
  final String name;
  final Map<String, dynamic> args;
}

class ToolResult {
  const ToolResult(this.call, this.result);
  final ToolCall call;
  final Map<String, dynamic> result;
}

enum AiRole { user, assistant, tool }

class AiTurn {
  const AiTurn.user(this.text)
      : role = AiRole.user,
        calls = const [],
        results = const [],
        raw = null;
  const AiTurn.assistant(this.text, {this.calls = const [], this.raw})
      : role = AiRole.assistant,
        results = const [];
  const AiTurn.tool(this.results)
      : role = AiRole.tool,
        text = '',
        calls = const [],
        raw = null;

  final AiRole role;
  final String text;
  final List<ToolCall> calls;
  final List<ToolResult> results;

  /// The provider's own form of the turn, returned to it untouched. Gemini needs
  /// this: its thought signatures must come back exactly as they were sent.
  final Object? raw;
}

class ToolSpec {
  const ToolSpec(this.name, this.description, this.parameters, {this.changesData = false});
  final String name;
  final String description;

  /// JSON Schema for the arguments.
  final Map<String, dynamic> parameters;

  /// True for tools that only ever produce a proposal for the user to approve.
  final bool changesData;
}

class AiRequest {
  const AiRequest({required this.system, required this.turns, required this.tools, this.previousCalls = const []});
  final String system;
  final List<AiTurn> turns;
  final List<ToolSpec> tools;

  /// Tools the last answer used; the on-device assistant resolves follow-ups with it.
  final List<ToolCall> previousCalls;
}

sealed class AiEvent {
  const AiEvent();
}

class AiTextDelta extends AiEvent {
  const AiTextDelta(this.text);
  final String text;
}

/// Something the user should know about how the answer was made.
class AiNotice extends AiEvent {
  const AiNotice(this.text);
  final String text;
}

/// Always the last event. Carries the complete turn.
class AiDone extends AiEvent {
  const AiDone(this.turn);
  final AiTurn turn;
}

enum AiErrorKind { offline, timeout, rateLimit, badKey, blocked, unavailable, invalid }

class AiException implements Exception {
  const AiException(this.kind, [this.detail = '']);
  final AiErrorKind kind;
  final String detail;

  String get userMessage => switch (kind) {
        AiErrorKind.offline => 'You appear to be offline, so online AI is unavailable.',
        AiErrorKind.timeout => 'The AI service took too long to answer.',
        AiErrorKind.rateLimit => 'The AI service\'s request limit was reached. Try again in a minute.',
        AiErrorKind.badKey => 'The AI service rejected the API key. Check it in Settings > AI assistant.',
        AiErrorKind.blocked => 'The AI service declined to answer that message.',
        AiErrorKind.unavailable => 'The AI service is having problems right now.',
        AiErrorKind.invalid => 'The AI service returned an answer that could not be read.',
      };

  /// Whether answering on the device is a sensible substitute.
  bool get canFallBack => kind != AiErrorKind.blocked;

  @override
  String toString() => 'AiException($kind, $detail)';
}

abstract interface class AiProvider {
  String get name;

  /// True when prompts leave the phone.
  bool get isRemote;

  Stream<AiEvent> generate(AiRequest request);

  /// One-shot request whose answer must match [schema].
  Future<Map<String, dynamic>> generateJson(
      {required String system, required String prompt, required Map<String, dynamic> schema});
}
