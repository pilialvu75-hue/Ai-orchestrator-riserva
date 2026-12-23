import 'package:equatable/equatable.dart';

/// Base class for all domain-layer failures.
abstract class Failure extends Equatable {
  const Failure([this.message = '']);

  final String message;

  @override
  List<Object> get props => [message];
}

/// Failure originating from a local database operation.
class DatabaseFailure extends Failure {
  const DatabaseFailure([super.message]);
}

/// Failure originating from a remote API call (OpenAI / Gemini).
class ServerFailure extends Failure {
  const ServerFailure([super.message]);
}

enum CloudFailureKind {
  authentication,
  rateLimit,
  quota,
  providerUnavailable,
  network,
  timeout,
  incompleteOutput,
  emptyOutput,
  unsupported,
  other,
}

/// Structured Cloud failure used by routing, health and diagnostics.
class CloudFailure extends Failure {
  const CloudFailure(
    super.message, {
    required this.kind,
    this.statusCode,
    this.retryable = false,
    this.retryAfter,
  });

  final CloudFailureKind kind;
  final int? statusCode;
  final bool retryable;
  final Duration? retryAfter;

  @override
  List<Object> get props => <Object>[
        ...super.props,
        kind,
        if (statusCode != null) statusCode!,
        retryable,
        if (retryAfter != null) retryAfter!,
      ];
}

/// The only supported categories from a structured direct Copilot HTTP 400.
/// They are not claims about the eligibility of the legacy endpoint.
enum CopilotBadRequestReason {
  unknown,
  modelNotAvailable,
  temperatureRejected,
  maxTokensRejected,
}

/// A fixed-text failure, incapable of carrying an upstream response body.
/// Keep this type through the runtime mapper rather than guessing from words
/// such as "connection" or "unavailable" in its actionable description.
final class CopilotDirectBadRequestFailure extends CloudFailure {
  CopilotDirectBadRequestFailure(this.reason)
      : super(
          'GitHub Copilot rejected the direct request (HTTP 400). '
          '${_detail(reason)}',
          kind: reason == CopilotBadRequestReason.modelNotAvailable
              ? CloudFailureKind.unsupported
              : CloudFailureKind.other,
          statusCode: 400,
        );

  final CopilotBadRequestReason reason;

  static String _detail(CopilotBadRequestReason reason) => switch (reason) {
        CopilotBadRequestReason.modelNotAvailable =>
          'GitHub Copilot reports that the selected model is unavailable. '
              'Check the model list in the official Copilot client.',
        CopilotBadRequestReason.temperatureRejected =>
          'GitHub Copilot rejected the temperature option sent by this app. '
              'Changing the token or spending settings will not fix this option.',
        CopilotBadRequestReason.maxTokensRejected =>
          'GitHub Copilot rejected the output-length option sent by this app. '
              'Changing the token or spending settings will not fix this option.',
        CopilotBadRequestReason.unknown =>
          'This app connection does not use Copilot SDK login. '
              'Verify model availability in the official Copilot client; '
              'working there does not confirm access through this connection. '
              'For this chat, choose another provider already configured in the app. '
              'Do not change tokens or spending settings based on this error alone.',
      };
}

/// Failure when the device has no network connection.
class NetworkFailure extends Failure {
  const NetworkFailure([super.message]);
}

/// Failure when a requested entity cannot be found.
class NotFoundFailure extends Failure {
  const NotFoundFailure([super.message]);
}

/// Failure when a provided value is invalid.
class ValidationFailure extends Failure {
  const ValidationFailure([super.message]);
}

/// Failure when an Android Intent operation fails.
class IntentFailure extends Failure {
  const IntentFailure([super.message]);
}

/// Failure when a file download operation fails.
class DownloadFailure extends Failure {
  const DownloadFailure([super.message]);
}

/// Failure when a required device permission is denied.
class PermissionFailure extends Failure {
  const PermissionFailure([super.message]);
}
