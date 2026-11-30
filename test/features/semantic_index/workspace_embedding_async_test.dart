import 'package:ai_orchestrator/features/semantic_index/workspace_embedding_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('async embedding preserves existing vectors and dimensions', () async {
    for (final size in [64, 192]) {
      final service = WorkspaceEmbeddingService(embeddingSize: size);
      for (final text in [
        '',
        'local model decision 123',
        'é à ñ ç 東京',
        '... !!! ¿?',
        List.filled(500, 'mémoire locale Flutter').join(' '),
      ]) {
        final expected = service.embedText(text);
        final actual = await service.embedTextAsync(text);
        expect(actual, hasLength(size));
        expect(actual, orderedEquals(expected));
      }
    }
  });

  test('concurrent jobs preserve independent results and configuration', () async {
    const first = WorkspaceEmbeddingService();
    const second = WorkspaceEmbeddingService(embeddingSize: 64);
    final results = await Future.wait([
      first.embedTextAsync('alpha'),
      second.embedTextAsync('beta'),
      first.embedTextAsync('gamma'),
    ]);
    expect(results[0], orderedEquals(first.embedText('alpha')));
    expect(results[1], orderedEquals(second.embedText('beta')));
    expect(results[2], orderedEquals(first.embedText('gamma')));
  });

  test('failed job does not prevent subsequent embedding', () async {
    const invalid = WorkspaceEmbeddingService(embeddingSize: -1);
    const valid = WorkspaceEmbeddingService();
    final failed = expectLater(invalid.embedTextAsync('invalid'), throwsA(anything));
    final next = valid.embedTextAsync('recovery');
    await failed;
    expect(await next, orderedEquals(valid.embedText('recovery')));
  });
}
