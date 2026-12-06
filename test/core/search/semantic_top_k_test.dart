import 'dart:math' as math;
import 'package:ai_orchestrator/core/search/semantic_top_k.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bounded ranking matches full sort over 4000 distinct scores', () {
    final scores = List.generate(4000, (i) => (i + 1) / 4000)
      ..shuffle(math.Random(42));
    final expected = [...scores]..sort((a, b) => b.compareTo(a));
    final top = SemanticTopK<double>(6);
    var built = 0;
    for (final score in scores) {
      top.offer(score, () { built++; return score; });
    }
    expect(top.results(), expected.take(6).toList());
    expect(built, lessThan(scores.length));
  });

  test('ties retain input order and invalid scores are rejected', () {
    final top = SemanticTopK<String>(2);
    top.offer(1, () => 'first');
    top.offer(1, () => 'second');
    top.offer(1, () => 'third');
    top.offer(double.nan, () => 'invalid');
    top.offer(0, () => 'zero');
    expect(top.results(), ['first', 'second']);
    final empty = SemanticTopK<int>(0);
    empty.offer(1, () => 1);
    expect(empty.results(), isEmpty);
  });

  test('cosine preserves same-length and historical prefix scores', () {
    final scorer = SemanticCosineScorer([1, 2, 3]);
    expect(scorer.score([2, 4, 6]), closeTo(1, 1e-12));
    expect(scorer.score([2, 4]), 0);
    expect(scorer.score([2, 4], allowPrefix: true), closeTo(1, 1e-12));
    expect(scorer.score([1, 0, 0]), closeTo(1 / math.sqrt(14), 1e-12));
    expect(scorer.score([0, 0, 0]), 0);
    expect(scorer.score([double.nan, 0, 0]), 0);
  });
}
