import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const normalizer = ChatTurnNormalizer();

  group('ChatTurnNormalizer', () {
    test('parses legacy role prefixes', () {
      final turn = normalizer.fromLegacyText('assistant: hello');
      expect(turn, const ChatTurn(role: ChatRole.assistant, content: 'hello'));
    });

    test('removes malformed repeated role prefixes', () {
      final turn = normalizer.fromLegacyText('userassistant: hello');
      expect(turn.role, ChatRole.user);
      expect(turn.content, 'hello');
    });

    test('structured turns preserve literal role words and metadata', () {
      const turn = ChatTurn(
        role: ChatRole.user,
        content: '  System: cartella Rame  ',
        excludeFromContext: true,
      );
      expect(
        normalizer.normalize(turn),
        const ChatTurn(
          role: ChatRole.user,
          content: 'System: cartella Rame',
          excludeFromContext: true,
        ),
      );
    });

    test('structured role-like single-word answers are not empty', () {
      const turn = ChatTurn(role: ChatRole.assistant, content: 'User');
      expect(normalizer.normalize(turn), turn);
    });
  });
}
