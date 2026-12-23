import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/runtime/app_localizations.dart';
import 'package:ai_orchestrator/features/chat/presentation/widgets/chat_local_model_menu.dart';
import 'package:ai_orchestrator/features/local_ai/domain/entities/ai_model.dart';
import 'package:ai_orchestrator/features/local_ai/presentation/bloc/model_download_state.dart';

const _ready = AiModel(
  id: 'ready',
  displayName: 'Validated model',
  fileName: 'fixture.gguf',
  downloadUrl: '',
  version: 'test',
  sizeBytes: 8,
  description: 'fixture',
  localPath: '/fixture/ready.gguf',
  isDownloaded: true,
  validationStatus: ModelValidationStatus.validatedOk,
);

Widget _harness(ValueNotifier<ModelDownloadState> modelState,
        ValueChanged<String> onSelected) =>
    MaterialApp(
      localizationsDelegates: const [AppLocalizations.delegate],
      supportedLocales: const [Locale('en')],
      locale: const Locale('en'),
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder<ModelDownloadState>(
            valueListenable: modelState,
            builder: (_, state, __) => ChatLocalModelMenu(
              state: state,
              automatic: true,
              automaticValue: '__automatic_local__',
              displayName: null,
              surfaceColor: Colors.white,
              compact: true,
              onSelected: onSelected,
              child: const Text('Model menu'),
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('actual popup opens while catalogue validation is still pending',
      (tester) async {
    final pending = Completer<ModelDownloadState>();
    final modelState = ValueNotifier<ModelDownloadState>(
        const ModelDownloadLoading());
    final chosen = <String>[];
    unawaited(pending.future.then<void>((value) {
      modelState.value = value;
    }));
    await tester.pumpWidget(_harness(modelState, chosen.add));
    // Locale delegate loads asynchronously; render the real MaterialApp first.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-local-model-selector')), findsOneWidget);

    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();
    expect(pending.isCompleted, isFalse,
        reason: 'Opening must not await file/provider work.');
    expect(find.text('Automatic'), findsOneWidget);
    expect(find.text('Checking installed models… Reopen the menu when ready.'),
        findsOneWidget);
    expect(find.text('Validated model'), findsNothing);
    expect(chosen, isEmpty);

    // Completing a scan does not magically grant a stale popup a new action.
    final invalid = _ready.copyWith(
      id: 'invalid',
      displayName: 'Invalid model',
      validationStatus: ModelValidationStatus.invalidModel,
    );
    final noPath = _ready.copyWith(
      id: 'no-path',
      displayName: 'Unresolved model',
      localPath: '',
    );
    pending.complete(ModelsLoaded(models: [_ready, invalid, noPath]));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();

    expect(find.text('Validated model'), findsOneWidget);
    expect(find.text('Invalid model'), findsNothing);
    expect(find.text('Unresolved model'), findsNothing);
    await tester.tap(find.text('Validated model'));
    await tester.pumpAndSettle();
    expect(chosen, ['ready']);
    await tester.pumpWidget(const SizedBox());
    modelState.dispose();
  });

  testWidgets('catalogue failure is not misrepresented as no installed model',
      (tester) async {
    final modelState = ValueNotifier<ModelDownloadState>(
      const ModelDownloadError(message: 'synthetic'),
    );
    await tester.pumpWidget(_harness(modelState, (_) {}));
    // Locale delegate loads asynchronously; render the real MaterialApp first.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('chat-local-model-selector')), findsOneWidget);
    await tester.tap(find.byKey(const Key('chat-local-model-selector')));
    await tester.pumpAndSettle();
    expect(find.text('Model check failed. Retry under Models.'), findsOneWidget);
    expect(find.text('Validated model'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    modelState.dispose();
  });
}
