import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/android_vulkan_experiment_dialog.dart';

void main() {
  testWidgets('explicit warning and entered question allow just one isolated attempt', (tester) async {
    var calls = 0;
    String? sent;
    await tester.pumpWidget(MaterialApp(home: AndroidVulkanExperimentDialog(
      modelLabel: 'Fixture model',
      run: (prompt, token) async* {
        calls++;
        sent = prompt;
        yield InferenceResponse.token(text: 'Hello');
        yield InferenceResponse.finalChunk(text: 'Hello world', tokensGenerated: 2);
      },
    )));
    expect(find.textContaining('L’app potrebbe chiudersi.'), findsOneWidget);
    expect(calls, 0);
    final confirm = find.byKey(const ValueKey('android-vulkan-experiment-confirm'));
    await tester.tap(confirm);
    await tester.pump();
    expect(calls, 0);
    await tester.enterText(find.byType(TextField), 'A short question');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(sent, 'A short question');
    expect(find.text('Hello world'), findsOneWidget);
    expect(confirm, findsNothing);
    expect(find.text('Chiudi'), findsOneWidget);
  });

  testWidgets('confirmed bounded probe cannot silently enter the raw experiment', (tester) async {
    var rawCalls = 0, probeCalls = 0;
    await tester.pumpWidget(MaterialApp(home: AndroidVulkanExperimentDialog(
      modelLabel: 'Fixture model',
      run: (prompt, token) async* {
        rawCalls++;
        yield InferenceResponse.error('Unexpected raw path');
      },
      runBoundedProbe: (prompt, token) async* {
        probeCalls++;
        yield InferenceResponse.finalChunk(text: 'Probe done', tokensGenerated: 2);
      },
    )));
    final confirm = find.byKey(const ValueKey('android-vulkan-probe-confirm'));
    await tester.enterText(find.byType(TextField), 'Same fixed question');
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(probeCalls, 1);
    expect(rawCalls, 0);
    expect(find.text('Probe done'), findsOneWidget);
    expect(confirm, findsNothing);
    expect(find.byKey(const ValueKey('android-vulkan-experiment-confirm')), findsNothing);
  });
}
