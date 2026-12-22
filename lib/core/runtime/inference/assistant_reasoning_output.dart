/// Desktop Assistant raw DeepSeek prompts already open <think>.
/// Keep reasoning out of visible answer/timing without buffering its contents.
class AssistantReasoningIncomplete implements Exception {}

/// Incremental cleaner for an optional generated leading Qwen think block.
///
/// The cleaner returns visible text only. It keeps at most a marker-sized
/// tail while a leading marker is still ambiguous, so callers can stream the
/// answer without buffering reasoning contents.
final class AssistantReasoningFilter {
  static const String _opening = '<think>';
  static const String _closing = '</think>';

  String _pending = '';
  bool _probing = true;
  bool _reasoning = false;
  bool _stripped = false;
  bool _hasAnswer = false;
  bool _finished = false;

  /// Consumes a transport chunk and returns newly visible text, if any.
  String? add(String chunk) {
    if (_finished) {
      throw StateError('AssistantReasoningFilter already finished.');
    }
    if (_probing) {
      _pending += chunk;
      final candidate = _pending.trimLeft();
      if (candidate.startsWith(_opening)) {
        _probing = false;
        _reasoning = true;
        _stripped = true;
        _pending = candidate.substring(_opening.length);
      } else if (_pending.length <= 256 && _opening.startsWith(candidate)) {
        return null;
      } else {
        _probing = false;
        final visible = _pending;
        _pending = '';
        return visible.isEmpty ? null : visible;
      }
    } else {
      _pending += chunk;
    }
    if (_reasoning) {
      final end = _pending.indexOf(_closing);
      if (end < 0) {
        if (_pending.length >= _closing.length) {
          _pending = _pending.substring(_pending.length - _closing.length + 1);
        }
        return null;
      }
      _reasoning = false;
      _pending = _pending.substring(end + _closing.length);
    }
    if (_stripped && !_hasAnswer) {
      _pending = _pending.trimLeft();
      if (_pending.isEmpty) return null;
      _hasAnswer = true;
    }
    final visible = _pending;
    _pending = '';
    return visible.isEmpty ? null : visible;
  }

  /// Flushes an ambiguous ordinary prefix at end of stream.
  ///
  /// A generated reasoning block that never produced a visible answer is an
  /// explicit incomplete answer instead of leaking its reasoning as output.
  String? finish() {
    if (_finished) return null;
    _finished = true;
    if (_stripped && (_reasoning || !_hasAnswer)) {
      throw AssistantReasoningIncomplete();
    }
    if (_probing && _pending.isNotEmpty) {
      final visible = _pending;
      _pending = '';
      return visible;
    }
    return null;
  }
}

abstract final class AssistantReasoningOutput {
  /// Only generated leading Qwen reasoning is a control sequence. Do not
  /// rewrite user text, code fences, or literal tags in ordinary answer text.
  static bool requestsLiteralThinkTags(String prompt) {
    final lower = prompt.toLowerCase();
    return lower.contains('<think>') ||
        lower.contains('</think>') ||
        lower.contains('&lt;think&gt;') ||
        lower.contains('&lt;/think&gt;');
  }

  /// Detect the optional opening marker across arbitrary transport chunks.
  /// Ordinary output passes through as soon as the prefix is disambiguated.
  /// A truncated reasoning block is an explicit incomplete answer, not a
  /// backend failure. Memory remains bounded while discarding reasoning.
  static Stream<String> answerAfterOptionalInitialReasoning(
    Stream<String> source,
  ) async* {
    final filter = AssistantReasoningFilter();
    await for (final chunk in source) {
      final visible = filter.add(chunk);
      if (visible != null) yield visible;
    }
    final tail = filter.finish();
    if (tail != null) yield tail;
  }

  static Stream<String> answerAfterInitialReasoning(
      Stream<String> source) async* {
    const closing = '</think>';
    var pending = '';
    var closed = false;
    var hasAnswer = false;
    await for (final chunk in source) {
      if (closed) {
        if (chunk.trim().isNotEmpty) hasAnswer = true;
        if (chunk.isNotEmpty) yield chunk;
        continue;
      }
      pending += chunk;
      final at = pending.indexOf(closing);
      if (at >= 0) {
        closed = true;
        final answer = pending.substring(at + closing.length);
        pending = '';
        if (answer.trim().isNotEmpty) hasAnswer = true;
        if (answer.isNotEmpty) yield answer;
      } else if (pending.length >= closing.length) {
        // Only a possible partial closing marker needs to survive the chunk.
        pending = pending.substring(pending.length - closing.length + 1);
      }
    }
    if (!closed || !hasAnswer) throw AssistantReasoningIncomplete();
  }
}
