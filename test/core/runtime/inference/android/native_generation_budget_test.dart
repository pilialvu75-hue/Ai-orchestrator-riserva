import 'package:ai_orchestrator/core/runtime/inference/android/native_generation_budget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('never exceeds the native context across prompt sizes', () {
    for (var promptTokens = 0; promptTokens < 2200; promptTokens++) {
      final reserve = NativeGenerationBudget.generationReserve(
        context: 2048,
        promptTokens: promptTokens,
        requested: 1024,
        safetyMargin: 32,
      );
      expect(reserve == 0 || promptTokens + reserve + 32 <= 2048, isTrue);
    }
  });
  test('spare space can exceed the old half-context ceiling safely', () {
    final cases = <(int, int, int, int)>[
      (1536, 300, 1024, 1024),
      (1536, 900, 1024, 604),
      (2048, 400, 1600, 1600),
      (2048, 1800, 1600, 216),
      (1536, 300, 128, 128),
    ];
    for (final (context, prompt, requested, expected) in cases) {
      final reserve = NativeGenerationBudget.generationReserve(
        context: context,
        promptTokens: prompt,
        requested: requested,
        safetyMargin: 32,
      );
      expect(reserve, expected);
      expect(prompt + reserve + 32, lessThanOrEqualTo(context));
    }
  });

  test('device web prompt reserves only the native capacity', () {
    expect(
      NativeGenerationBudget.generationReserve(
        context: 2048,
        promptTokens: 1188,
        requested: 1024,
        safetyMargin: 32,
      ),
      828,
    );
    expect(
      NativeGenerationBudget.generationReserve(
        context: 2048,
        promptTokens: 2016,
        requested: 1024,
        safetyMargin: 32,
      ),
      0,
    );
    expect(
      NativeGenerationBudget.generationReserve(
        context: 2048,
        promptTokens: -1,
        requested: 1024,
        safetyMargin: 32,
      ),
      0,
    );
    expect(
      NativeGenerationBudget.generationReserve(
        context: 2048,
        promptTokens: 600,
        requested: 256,
        safetyMargin: 32,
      ),
      256,
    );
  });
}
