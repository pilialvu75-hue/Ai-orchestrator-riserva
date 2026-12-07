/// Hard terminal states that every inference request MUST end in.
///
/// Consumers MUST check [InferenceResponse.terminalState] when
/// [InferenceResponse.isFinal] is `true` to distinguish success from failure
/// instead of relying solely on the boolean [InferenceResponse.isError].
enum InferenceTerminalState {
  /// Inference completed normally and a response was produced.
  success,

  /// Inference was stopped because a time limit was exceeded.
  timeout,

  /// Inference failed due to a runtime or network error.
  failed,

  /// Inference was cancelled by the caller.
  cancelled,

  /// No validated local model is available and cloud providers are unreachable.
  modelUnavailable,
}

/// Typed reason for privacy-sensitive routing, not localized error text.
enum InferenceErrorCode {
  cloudConsentDenied,

  /// Approved Cloud HTTP transport returned no usable response.
  cloudTransportUnavailable,

  /// A provider dispatch failed; this is not a connectivity or consent event.
  cloudProviderUnavailable,
}

class InferenceResponse {
  const InferenceResponse({
    required this.text,
    required this.timestamp,
    this.model,
    this.providerId,
    this.tokensGenerated = 0,
    this.isFinal = false,
    this.isError = false,
    this.errorMessage,
    this.errorCode,
    this.runtimeNotice,
    this.terminalState,
  });

  final String text;
  final String? model;

  /// Concrete runtime/provider that produced this response.
  ///
  /// Cloud responses populate values such as `openAi`, `gemini`, `claude`,
  /// `grok` or `copilot`. Local runtimes may leave it null.
  final String? providerId;

  final int tokensGenerated;
  final int timestamp;
  final bool isFinal;
  final bool isError;
  final String? errorMessage;
  final InferenceErrorCode? errorCode;
  final String? runtimeNotice;

  /// Set on every response where [isFinal] is `true`.
  ///
  /// `null` on intermediate token chunks and runtime-notice chunks.
  final InferenceTerminalState? terminalState;

  factory InferenceResponse.token({
    required String text,
    String? model,
    String? providerId,
  }) {
    return InferenceResponse(
      text: text,
      model: model,
      providerId: providerId,
      timestamp: DateTime.now().millisecondsSinceEpoch,
    );
  }

  factory InferenceResponse.finalChunk({
    required String text,
    required int tokensGenerated,
    String? model,
    String? providerId,
  }) {
    return InferenceResponse(
      text: text,
      model: model,
      providerId: providerId,
      tokensGenerated: tokensGenerated,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      isFinal: true,
      terminalState: InferenceTerminalState.success,
    );
  }

  /// Creates a terminal error response.
  ///
  /// [state] defaults to [InferenceTerminalState.failed]; callers may supply a
  /// more specific value (e.g. [InferenceTerminalState.cancelled] or
  /// [InferenceTerminalState.timeout]).
  factory InferenceResponse.error(
    String message, {
    InferenceTerminalState state = InferenceTerminalState.failed,
    String? providerId,
    InferenceErrorCode? errorCode,
  }) {
    return InferenceResponse(
      text: '',
      providerId: providerId,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      isFinal: true,
      isError: true,
      errorMessage: message,
      errorCode: errorCode,
      terminalState: state,
    );
  }

  factory InferenceResponse.notice(
    String message, {
    String? providerId,
  }) {
    return InferenceResponse(
      text: '',
      providerId: providerId,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      isFinal: false,
      runtimeNotice: message,
    );
  }
}

/// Report a LOCAL transition only after the replacement stream actually
/// produces answer text. Loading notices and terminal failures do not prove
/// that the local model has started. Never infer network loss from error text.
Stream<InferenceResponse> withConfirmedLocalFallbackNotice(
  Stream<InferenceResponse> local, InferenceErrorCode? cause,
) async* {
  final notice = switch (cause) {
    InferenceErrorCode.cloudTransportUnavailable => 'hybrid_fallback:network_lost',
    InferenceErrorCode.cloudConsentDenied => 'hybrid_fallback:consent_denied',
    _ => 'hybrid_fallback:provider_unavailable',
  };
  var announced = false;
  await for (final chunk in local) {
    if (!announced && !chunk.isError && chunk.runtimeNotice == null &&
        chunk.text.trim().isNotEmpty) {
      announced = true;
      yield InferenceResponse.notice(notice, providerId: 'local');
    }
    yield chunk;
  }
}
