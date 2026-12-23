import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';

/// Abstract contract for chat persistence + AI dispatch.
///
/// Defined in core so [OrchestratorStateEngine] depends only on the abstraction
/// without importing the features layer.
abstract class IChatRepository {
  Future<List<ChatMessage>> getMessages(String sessionId);

  Future<ChatMessage> sendMessage({
    required String sessionId,
    required String userPrompt,
    String? systemPrompt,
    List<ChatAttachment> attachments = const <ChatAttachment>[],
    void Function(String partialText)? onPartialResponse,
    void Function(String notice)? onRuntimeNotice,
  });

  Future<int> pruneHistory({
    int maxAgeDays,
    int maxRows,
  });

  Future<void> clearSession(String sessionId);

  /// Removes the selected message and every message after it
  /// from the specified conversation session.
  ///
  /// Messages before [messageId] remain untouched.
  Future<int> deleteMessagesFrom(
    String sessionId,
    String messageId,
  );
}

/// Optional capability for stopping the exact, currently bound inference stream.
/// False means no cancellation was accepted (preflight, command, terminal,
/// previously stopped or unsupported). Never clears the conversation.
abstract interface class IChatInferenceCancellation {
  bool requestStopInference(String sessionId);
}
