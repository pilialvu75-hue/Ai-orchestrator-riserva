import 'package:ai_orchestrator/app_factory/workshop/workshop_source_prompt_policy.dart';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workspace/git_workspace_gateway.dart';
import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_proposal_review_runner.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_role_inference_executor.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_role_inference_router.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_stage_role_inference.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_event_log.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';

void main() {
  group('WorkshopProposalReviewRunner', () {
    test('host-sized source evidence retains the tail without bypassing rejection', () async {
      final reviewer = _StaticGateway(result: const WorkshopInferenceResult(
        text: '{"approved":false,"summary":"Source defect","findings":["Fix source"],"warnings":[]}',
        terminalState: InferenceTerminalState.success,
      ));
      final session = await _reviewSession();
      session.workspace.write(path: 'lib/app.dart', content:
        '${List<String>.filled(500, "// source evidence").join("\n")}\n// END OF SOURCE');
      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
        promptPolicy: const WorkshopSourcePromptPolicy(
          maxPromptChars: 24000, primaryFileChars: 10000, retryFileChars: 10000,
        ),
      ).run(session: session);
      expect(reviewer.lastPrompt, contains('// END OF SOURCE'));
      expect(verdict.approved, isFalse);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.isApplyApproved, isFalse);
    });

    test(
        'routes staged diff only to Reviewer and advances approval to validation',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":true,"summary":"Review passed","findings":[],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
          model: 'reviewer-model',
        ),
      );
      final gateways = _gateways(reviewer);
      final session = await _reviewSession();
      final longPlan = <String>[
        'Architect bounded task plan: implement walking tracking.',
        List<String>.filled(1200, 'middle').join(' '),
        'ACCEPTANCE: show visible user feedback for walking progress.',
      ].join('\n');

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(gateways),
      ).run(
        session: session,
        implementationPlan: longPlan,
      );

      expect(verdict.approved, isTrue);
      expect(verdict.summary, 'Review passed');
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.isApplyApproved, isFalse);
      expect(reviewer.calls, 1);
      expect(reviewer.lastPrompt, contains('"path":"lib/app.dart"'));
      expect(reviewer.lastPrompt, contains('"before":"old"'));
      expect(reviewer.lastPrompt, contains('"after":"new"'));
      expect(reviewer.lastPrompt, contains('SCOPE RULE:'));
      expect(reviewer.lastPrompt, contains('CONTRACT PRECEDENCE:'));
      expect(
        reviewer.lastPrompt,
        contains('GENERIC FLUTTER SCAFFOLD CONTRACT'),
      );
      expect(
        reviewer.lastPrompt,
        contains('pubspec.yaml is absent from the'),
      );
      expect(reviewer.lastPrompt, contains('UI LITERAL FIDELITY'));
      expect(reviewer.lastPrompt, contains('requested "+" becoming "+1"'));
      expect(
        reviewer.lastPrompt,
        contains('"targetFilesPolicy":"unspecified_for_initial_create_task"'),
      );
      expect(
        reviewer.lastPrompt,
        contains(
            'explicit task instruction and explicit constraints are authoritative'),
      );
      expect(
        reviewer.lastPrompt,
        contains('do NOT reject the current staged increment for'),
      );
      expect(
        reviewer.lastPrompt,
        contains('missing tests, documentation, cleanup, validation work'),
      );
      expect(reviewer.lastPrompt, contains('does NOT mean'));
      expect(reviewer.lastPrompt, contains('no files are'));
      expect(
        reviewer.lastPrompt,
        contains('allowed" and is not by itself a mismatch'),
      );
      expect(
        reviewer.lastPrompt,
        isNot(contains('WORKSHOP_APPROVED_PROPOSAL:')),
      );
      expect(
        reviewer.lastPrompt,
        isNot(contains('future oxygen tracking')),
      );
      expect(reviewer.lastPrompt, contains('Project goal: walking app'));
      expect(reviewer.lastPrompt, contains('Architect bounded task plan'));
      expect(
        reviewer.lastPrompt,
        contains(
            'ACCEPTANCE: show visible user feedback for walking progress.'),
      );
      expect(reviewer.lastPrompt, contains('[bounded middle omitted]'));
      expect(reviewer.lastPrompt, isNot(contains('true|false')));
      expect(reviewer.lastPrompt, contains('"approved" field MUST'));
      expect(
        gateways[AppAiRole.workshopOrchestrator]!.calls,
        0,
      );
      expect(gateways[AppAiRole.architect]!.calls, 0);
      expect(gateways[AppAiRole.engineer]!.calls, 0);
    });

    test('explicit scope rejects retained out-of-task diff before Reviewer',
        () async {
      RuntimeEventLog.instance.clear();
      const nativePath = 'android/app/src/main/res/drawable/star.xml';
      final gateway = _RecordingWorkspaceGateway(files: <String, String>{
        'lib/main.dart': 'void main() {}',
        nativePath: '<shape/>',
      });
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'star-create-retained-workspace',
          title: 'Black star app',
          instruction: 'Create a Flutter star that changes color on tap.',
          operation: WorkshopOperation.create,
          targetFiles: <String>['lib/main.dart'],
        ),
        gateway: gateway,
      );
      await session.initialize();
      // Simulate the existing virtual-workspace diff already carrying native
      // edits from an earlier recovery, alongside a valid current task edit.
      session.workspace.write(
        path: nativePath,
        content: '<shape android:shape="rectangle"/>',
      );
      session.workspace.write(
        path: 'lib/main.dart',
        content: 'void main() { print("star"); }',
      );
      session.beginReview();
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":true,"summary":"LLM would approve without checking scope"}',
          terminalState: InferenceTerminalState.success,
        ),
      );

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isFalse);
      expect(verdict.summary, contains('explicit_scope'));
      expect(verdict.findings, contains(contains(nativePath)));
      expect(reviewer.calls, 0);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.workspace.read(nativePath),
          '<shape android:shape="rectangle"/>');
      expect(session.isApplyApproved, isFalse);
      final receipts = RuntimeEventLog.instance.entries
          .where((entry) => entry.tag == 'WORKSHOP_REVIEW_SCOPE')
          .map((entry) => entry.message)
          .toList();
      expect(receipts, hasLength(1));
      expect(receipts.single, contains('outside=1'));
      expect(receipts.single, isNot(contains(nativePath)));
    });

    test('prior staged edits without Library proof cannot widen explicit scope',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '{"approved":true,"summary":"Model would approve"}',
          terminalState: InferenceTerminalState.success,
        ),
      );
      final gateway = _RecordingWorkspaceGateway(files: <String, String>{
        'lib/main.dart': 'old',
        'lib/reuse.dart': 'original',
      });
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'unverified-retained-scope',
          title: 'Update UI',
          instruction: 'Implement scoped entrypoint.',
          targetFiles: <String>['lib/main.dart'],
        ),
        gateway: gateway,
      );
      await session.initialize();
      session.workspace.write(path: 'lib/reuse.dart', content: 'unverified');
      session.workspace.write(path: 'lib/main.dart', content: 'new');
      session.beginReview();
      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isFalse);
      expect(verdict.findings, contains(contains('lib/reuse.dart')));
      expect(reviewer.calls, 0);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.workspace.read('lib/reuse.dart'), 'unverified');
    });

    test('in-scope CREATE diff still obeys a rejecting Reviewer verdict',
        () async {
      RuntimeEventLog.instance.clear();
      final gateway = _RecordingWorkspaceGateway(files: <String, String>{
        'lib/main.dart': 'void main() {}',
      });
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'star-create-correct-scope',
          title: 'Black star app',
          instruction: 'Create an interactive Flutter star.',
          operation: WorkshopOperation.create,
          targetFiles: <String>['lib/main.dart'],
        ),
        gateway: gateway,
      );
      await session.initialize();
      session.workspace.write(
        path: 'lib/main.dart',
        content: 'void main() { missingSymbol(); }',
      );
      session.beginReview();
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":false,"summary":"Invented out-of-scope path","findings":["lib/main.dart is missing from targetFiles"],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
      );

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      // The host attests to matching paths, but never silently overturns
      // either a false scope finding or a genuine source-code rejection.
      expect(verdict.approved, isFalse);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(reviewer.calls, 1);
      expect(reviewer.lastPrompt,
          contains('"deterministicScopeCheck":"staged_diff_within_target_or_certified_reuse"'));
      expect(reviewer.lastPrompt, contains('"targetFiles":["lib/main.dart"]'));
      expect(session.isApplyApproved, isFalse);
      expect(
        RuntimeEventLog.instance.entries
            .where((entry) => entry.tag == 'WORKSHOP_REVIEW_SCOPE')
            .single
            .message,
        contains('outside=0'),
      );
    });

    test('oversized first Reviewer prompt starts compact without extra retry',
        () async {
      RuntimeEventLog.instance.clear();
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":false,"summary":"Unresolved star.dart import","findings":["Missing source file"],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
      );
      final session = await _oversizedReviewSession();

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isFalse);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(reviewer.calls, 1);
      expect(reviewer.maxTokensSeen, <int?>[256]);
      expect(reviewer.promptsSeen.single,
          contains('Review only the current staged batch'));
      expect(reviewer.promptsSeen.single,
          contains('EVIDENCE TRANSPORT RULE'));
      expect(reviewer.promptsSeen.single,
          contains('"path":"lib/a.dart"'));
      expect(
        RuntimeEventLog.instance.entries.where(
          (entry) => entry.tag == 'WORKSHOP_REVIEW_PROMPT',
        ).map((entry) => entry.message).toList(),
        everyElement(contains('compact=true')),
      );
      expect(
        RuntimeEventLog.instance.entries.where(
          (entry) => entry.tag == 'WORKSHOP_REVIEW_RETRY',
        ),
        isEmpty,
      );
    });

    test('long mandatory Reviewer constraints fail closed before inference',
        () async {
      RuntimeEventLog.instance.clear();
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '{"approved":true,"summary":"unchecked"}',
          terminalState: InferenceTerminalState.success,
        ),
      );
      final session = await _longMandatoryReviewSession();
      await expectLater(
        WorkshopProposalReviewRunner(
          inference: _stageInference(_gateways(reviewer)),
        ).run(session: session),
        throwsA(isA<StateError>().having(
          (error) => error.toString(),
          'error',
          contains('bounded context size'),
        )),
      );
      expect(reviewer.calls, 0);
      expect(reviewer.promptsSeen, isEmpty);
      expect(session.status, WorkspaceSessionStatus.review);
      expect(session.hasChanges, isTrue);
      expect(session.isApplyApproved, isFalse);
      expect(
        RuntimeEventLog.instance.entries.any(
          (entry) => entry.tag == 'WORKSHOP_REVIEW_PROMPT_OVERSIZE' &&
              entry.message.contains('compact=true'),
        ),
        isTrue,
      );
    });

    test('retries one transient Reviewer runtime failure with compact bounds',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '',
          terminalState: InferenceTerminalState.failed,
        ),
        sequence: const <WorkshopInferenceResult>[
          WorkshopInferenceResult(
            text: '',
            terminalState: InferenceTerminalState.failed,
          ),
          WorkshopInferenceResult(
            text:
                '{"approved":true,"summary":"Retry passed","findings":[],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
            model: 'reviewer-model',
          ),
        ],
      );
      final session = await _reviewSession();

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(
        session: session,
        implementationPlan: <String>[
          'Architect retry contract: implement walking tracking.',
          List<String>.filled(220, 'Architect plan').join(' '),
          'ACCEPTANCE: visible user feedback remains required.',
        ].join('\n'),
      );

      expect(verdict.approved, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(reviewer.calls, 2);
      expect(reviewer.maxTokensSeen, <int?>[256, 192]);
      expect(
        reviewer.firstTokenTimeoutsSeen,
        <Duration?>[null, const Duration(seconds: 75)],
      );
      expect(reviewer.sessionIdsSeen.last, endsWith(':retry-1'));
      expect(reviewer.promptsSeen, hasLength(2));
      expect(
        reviewer.promptsSeen.last.length,
        lessThanOrEqualTo(reviewer.promptsSeen.first.length),
      );
      expect(
        reviewer.promptsSeen,
        everyElement(
          contains('ACCEPTANCE: visible user feedback remains required.'),
        ),
      );
      expect(
        reviewer.promptsSeen,
        everyElement(contains('[bounded middle omitted]')),
      );
    });

    test('critical-memory Reviewer retry waits for recovery before retrying',
        () async {
      var recoveryCalls = 0;
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(text: ''),
        sequence: const <WorkshopInferenceResult>[
          WorkshopInferenceResult(
            text: '',
            terminalState: InferenceTerminalState.failed,
            errorMessage:
                'AI_RUNTIME_ERROR|stage=critical_memory|message=pressure',
          ),
          WorkshopInferenceResult(
            text:
                '{"approved":true,"summary":"Recovered after memory pressure","findings":[],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
        ],
      );
      final session = await _reviewSession();

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
        memoryRecoveryWaiter: (token) async {
          recoveryCalls += 1;
          expect(token?.isCancelled ?? false, isFalse);
          return true;
        },
      ).run(session: session);

      expect(verdict.approved, isTrue);
      expect(recoveryCalls, 1);
      expect(reviewer.calls, 2);
      expect(
        RuntimeEventLog.instance.entries.any(
          (entry) =>
              entry.tag == 'WORKSHOP_REVIEW_RETRY' &&
              entry.message.contains('reason=critical_memory_recovered'),
        ),
        isTrue,
      );
    });

    test('critical-memory Reviewer does not retry while pressure stays critical',
        () async {
      var recoveryCalls = 0;
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '',
          terminalState: InferenceTerminalState.failed,
          errorMessage:
              'AI_RUNTIME_ERROR|stage=critical_memory|message=pressure',
        ),
      );
      final session = await _reviewSession();

      await expectLater(
        WorkshopProposalReviewRunner(
          inference: _stageInference(_gateways(reviewer)),
          memoryRecoveryWaiter: (token) async {
            recoveryCalls += 1;
            return false;
          },
        ).run(session: session),
        throwsA(isA<StateError>()),
      );

      expect(recoveryCalls, 1);
      expect(reviewer.calls, 1);
      expect(session.status, WorkspaceSessionStatus.review);
    });

    for (final invalid in <String>[
      '{\n "', // The +2979 screenshot's unterminated-string error shape.
      '{"approved":"true","summary":"wrong boolean"}',
      '{"approved":true,"summary":""}',
      '{"approved":false,"summary":"Missing star",'
          '"findings":[{"path":"lib/main.dart","issue":"Circle instead of star"}]}',
    ]) {
      test('recovers an invalid Reviewer verdict once: $invalid', () async {
        RuntimeEventLog.instance.clear();
        final reviewer = _StaticGateway(
          result: const WorkshopInferenceResult(text: ''),
          sequence: <WorkshopInferenceResult>[
            WorkshopInferenceResult(
              text: invalid,
              terminalState: InferenceTerminalState.success,
            ),
            const WorkshopInferenceResult(
              text: '{"approved":true,"summary":"Checked staged code"}',
              terminalState: InferenceTerminalState.success,
            ),
          ],
        );
        final session = await _reviewSession();
        final verdict = await WorkshopProposalReviewRunner(
          inference: _stageInference(_gateways(reviewer)),
        ).run(session: session);

        expect(verdict.approved, isTrue);
        expect(session.status, WorkspaceSessionStatus.validation);
        expect(session.isApplyApproved, isFalse);
        expect(reviewer.calls, 2);
        expect(reviewer.temperaturesSeen, <double?>[null, 0.1]);
        expect(reviewer.maxTokensSeen, <int?>[256, 192]);
        expect(reviewer.promptsSeen.last.length,
            lessThan(reviewer.promptsSeen.first.length - 1800));
        Map<String, dynamic> input(String prompt) => jsonDecode(prompt
            .split('Workshop input JSON:\n')
            .last
            .split('\n\nReturn')
            .first) as Map<String, dynamic>;
        final primary = input(reviewer.promptsSeen.first);
        final compact = input(reviewer.promptsSeen.last);
        for (final key in <String>[
          'instruction',
          'constraints',
          'targetFiles',
          'coverageManifest',
          'reviewBatch',
          'changes',
        ]) {
          expect(compact[key], primary[key], reason: key);
        }
        expect(
            RuntimeEventLog.instance.entries.any((entry) =>
                entry.tag == 'WORKSHOP_REVIEW_RETRY' &&
                entry.message.contains('reason=malformed_output')),
            isTrue);
      });
    }

    for (final runtimeFirst in <bool>[false, true]) {
      test(
          'second invalid verdict stays fail-closed; runtimeFirst=$runtimeFirst',
          () async {
        const incomplete = WorkshopInferenceResult(
          text: '{\n "',
          terminalState: InferenceTerminalState.success,
        );
        final reviewer = _StaticGateway(result: incomplete, sequence: [
          runtimeFirst
              ? const WorkshopInferenceResult(
                  text: '', terminalState: InferenceTerminalState.timeout)
              : incomplete,
          incomplete,
        ]);
        final session = await _reviewSession();
        await expectLater(
            WorkshopProposalReviewRunner(
              inference: _stageInference(_gateways(reviewer)),
            ).run(session: session),
            throwsA(isA<FormatException>()));
        expect(reviewer.calls, 2);
        expect(session.status, WorkspaceSessionStatus.review);
        expect(session.workspace.read('lib/app.dart'), 'new');
        expect(session.isApplyApproved, isFalse);
      });
    }

    for (final terminal in <InferenceTerminalState>[
      InferenceTerminalState.cancelled,
      InferenceTerminalState.modelUnavailable,
    ]) {
      test('never retries terminal ${terminal.name}', () async {
        final reviewer = _StaticGateway(
            result: WorkshopInferenceResult(
          text: '{\n "',
          terminalState: terminal,
        ));
        final session = await _reviewSession();
        await expectLater(
            WorkshopProposalReviewRunner(
              inference: _stageInference(_gateways(reviewer)),
            ).run(session: session),
            throwsA(isA<StateError>()));
        expect(reviewer.calls, 1);
        expect(session.status, WorkspaceSessionStatus.review);
      });
    }

    test('caller cancellation prevents malformed-output recovery', () async {
      final token = CancellationToken();
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
            text: '{\n "', terminalState: InferenceTerminalState.success),
        onCall: (_) => token.cancel(),
      );
      final session = await _reviewSession();
      await expectLater(
          WorkshopProposalReviewRunner(
            inference: _stageInference(_gateways(reviewer)),
          ).run(session: session, cancellationToken: token),
          throwsA(isA<StateError>()));
      expect(reviewer.calls, 1);
      expect(session.status, WorkspaceSessionStatus.review);
    });

    test('recovered rejection remains authoritative', () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(text: ''),
        sequence: const [
          WorkshopInferenceResult(
              text: '{\n "', terminalState: InferenceTerminalState.success),
          WorkshopInferenceResult(
              text: '{"approved":false,"summary":"Regression found"}',
              terminalState: InferenceTerminalState.success),
        ],
      );
      final session = await _reviewSession();
      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);
      expect(verdict.approved, isFalse);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.isApplyApproved, isFalse);
      expect(reviewer.calls, 2);
    });

    test('small CREATE review keeps complete cross-file evidence on retry',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '{"approved":false,"summary":"Missing HomeScreen import",'
              '"findings":["main.dart references a public type without an import"],'
              '"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
        sequence: const <WorkshopInferenceResult>[
          WorkshopInferenceResult(
            text: '',
            errorMessage: 'runtime failure',
            terminalState: InferenceTerminalState.failed,
          ),
          WorkshopInferenceResult(
            text: '{"approved":false,"summary":"Missing HomeScreen import",'
                '"findings":["main.dart references a public type without an import"],'
                '"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
        ],
      );
      final session = await _smallCreateReviewSession();
      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isFalse);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.isApplyApproved, isFalse);
      expect(reviewer.calls, 2);
      for (final prompt in reviewer.promptsSeen) {
        expect(prompt.length, lessThanOrEqualTo(7000));
        expect(prompt, contains('"index":1,"count":1'));
        expect(prompt, contains('HomeScreen()'));
        expect(prompt, contains('class HomeScreen'));
        expect(prompt, contains('class ShapeWidget'));
        expect(prompt, contains('BoxShape.circle'));
        expect(prompt, contains('"paths":["lib/main.dart",'
            '"lib/screens/home_screen.dart","lib/widgets/shape_widget.dart"]'));
      }
    });

    test('small CREATE uses existing batches if retry would truncate source',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '{"approved":true,"summary":"Batch passed","findings":[],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
      );
      final session = await _smallCreateReviewSession();
      final result = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
        promptPolicy: const WorkshopSourcePromptPolicy(
          primaryFileChars: 1200,
          retryFileChars: 80,
        ),
      ).run(session: session);

      expect(result.approved, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(reviewer.calls, 2);
      expect(reviewer.promptsSeen.first,
          contains('"paths":["lib/main.dart","lib/screens/home_screen.dart"]'));
      expect(reviewer.promptsSeen.last,
          contains('"paths":["lib/widgets/shape_widget.dart"]'));
    });

    test('reviews every staged file before aggregate approval', () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":true,"summary":"Batch passed","findings":[],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
        sequence: const <WorkshopInferenceResult>[
          WorkshopInferenceResult(
            text:
                '{"approved":true,"summary":"Batch 1 passed","findings":[],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
          WorkshopInferenceResult(
            text:
                '{"approved":true,"summary":"Batch 2 passed","findings":[],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
          WorkshopInferenceResult(
            text:
                '{"approved":true,"summary":"Batch 3 passed","findings":[],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
        ],
      );
      final session = await _reviewSessionWithChangedFiles(5);

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(
        session: session,
        implementationPlan: 'Architect bounded task plan',
      );

      expect(verdict.approved, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(reviewer.calls, 3);
      expect(reviewer.promptsSeen, hasLength(3));
      expect(
        reviewer.promptsSeen,
        everyElement(contains('"coverageManifest"')),
      );
      for (var index = 1; index <= 5; index += 1) {
        expect(
          reviewer.promptsSeen
              .where((prompt) => prompt.contains('"after":"new-$index"')),
          hasLength(1),
          reason: 'Each staged file body must be reviewed exactly once.',
        );
      }
      expect(
        reviewer.promptsSeen.last,
        contains('"paths":["lib/file_5.dart"]'),
      );
    });

    test('a rejected intermediate batch blocks aggregate approval', () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":false,"summary":"Batch rejected","findings":["bug"],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
        sequence: const <WorkshopInferenceResult>[
          WorkshopInferenceResult(
            text:
                '{"approved":true,"summary":"Batch 1 passed","findings":[],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
          WorkshopInferenceResult(
            text:
                '{"approved":false,"summary":"Batch 2 rejected","findings":["bug"],"warnings":[]}',
            terminalState: InferenceTerminalState.success,
          ),
        ],
      );
      final session = await _reviewSessionWithChangedFiles(5);

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isFalse);
      expect(verdict.summary, 'Batch 2 rejected');
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.isApplyApproved, isFalse);
      expect(reviewer.calls, 2);
      expect(
        reviewer.promptsSeen
            .any((prompt) => prompt.contains('"after":"new-5"')),
        isFalse,
      );
    });

    test('changing the staged diff invalidates prior batch approval', () async {
      late WorkspaceSession session;
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":true,"summary":"Batch passed","findings":[],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
        ),
        onCall: (index) {
          if (index == 0) {
            session.workspace.write(
              path: 'lib/file_3.dart',
              content: 'changed-during-review',
            );
          }
        },
      );
      session = await _reviewSessionWithChangedFiles(3);

      await expectLater(
        WorkshopProposalReviewRunner(
          inference: _stageInference(_gateways(reviewer)),
        ).run(session: session),
        throwsA(isA<StateError>()),
      );

      expect(session.status, WorkspaceSessionStatus.review);
      expect(session.isApplyApproved, isFalse);
      expect(reviewer.calls, 1);
    });

    test('build repair review judges behavior instead of source-line preservation',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":true,"summary":"Repair is behavior-preserving","findings":[],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
          model: 'reviewer-model',
        ),
      );
      final session = await _buildRepairReviewSession();

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(reviewer.calls, 1);
      expect(reviewer.lastPrompt, contains('"buildRepair":true'));
      expect(reviewer.lastPrompt, contains('BUILD REPAIR SEMANTICS'));
      expect(reviewer.lastPrompt, contains('EVIDENCE TRANSPORT RULE'));
      expect(
        reviewer.lastPrompt,
        contains('"contentSemantics":"source_text"'),
      );
      expect(
        reviewer.lastPrompt,
        contains('"sourceLanguage":"dart"'),
      );
      expect(
        reviewer.lastPrompt,
        contains('"before":"import \'screens/favorites_screen.dart\';\\nvoid main() {}"'),
      );
      expect(
        reviewer.lastPrompt,
        contains('"after":"void main() {}"'),
      );
      expect(reviewer.maxTokensSeen, <int?>[256]);
      expect(reviewer.lastPrompt!.length, lessThan(6500));
      expect(
        reviewer.lastPrompt,
        contains('Removing an unused import'),
      );
      expect(
        reviewer.lastPrompt,
        contains('Never'),
      );
      expect(
        reviewer.lastPrompt,
        contains('require keeping a source line solely because it existed before the repair'),
      );
      expect(
        reviewer.lastPrompt,
        contains("import 'screens/favorites_screen.dart';"),
      );
      expect(
        reviewer.lastPrompt,
        contains("after"),
      );
    });

    test(
        'production build repair keeps diagnostic project-goal evidence in compact review',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text:
              '{"approved":true,"summary":"Concrete build failure is addressed","findings":[],"warnings":[]}',
          terminalState: InferenceTerminalState.success,
          model: 'reviewer-model',
        ),
      );
      final session = await _productionBuildRepairReviewSession();

      final verdict = await WorkshopProposalReviewRunner(
        inference: _stageInference(_gateways(reviewer)),
      ).run(session: session);

      expect(verdict.approved, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(reviewer.calls, 1);
      expect(
        reviewer.lastPrompt,
        startsWith('Review only the current staged batch.'),
      );
      expect(reviewer.lastPrompt, contains('"buildRepair":true'));
      expect(
        reviewer.lastPrompt,
        contains('"repairEvidence":"Project goal: BUILD REPAIR ATTEMPT: 1'),
      );
      expect(
        reviewer.lastPrompt,
        contains('Undefined name ShoppingListApp'),
      );
      expect(reviewer.lastPrompt, contains('"context":[]'));
      expect(
        reviewer.lastPrompt,
        contains('Do not'),
      );
      expect(
        reviewer.lastPrompt,
        contains('require a separate diagnostic-analysis document'),
      );
      expect(
        reviewer.lastPrompt,
        contains('the staged source diff is the correction'),
      );
      expect(reviewer.lastPrompt!.length, lessThan(6500));
    });

    test('failed Reviewer inference leaves staged workspace in review',
        () async {
      final reviewer = _StaticGateway(
        result: const WorkshopInferenceResult(
          text: '',
          terminalState: InferenceTerminalState.failed,
          errorMessage: 'review runtime failed',
        ),
      );
      final session = await _reviewSession();

      await expectLater(
        WorkshopProposalReviewRunner(
          inference: _stageInference(_gateways(reviewer)),
        ).run(session: session),
        throwsA(isA<StateError>()),
      );

      expect(session.status, WorkspaceSessionStatus.review);
      expect(session.hasChanges, isTrue);
      expect(session.isApplyApproved, isFalse);
      expect(reviewer.calls, 2);
    });
  });
}

WorkshopStageRoleInference _stageInference(
  Map<AppAiRole, _StaticGateway> gateways,
) {
  return WorkshopStageRoleInference(
    executor: WorkshopRoleInferenceExecutor(
      router: WorkshopRoleInferenceRouter(gateways: gateways),
    ),
  );
}

Map<AppAiRole, _StaticGateway> _gateways(_StaticGateway reviewer) {
  const idleResult = WorkshopInferenceResult(
    text: '{}',
    terminalState: InferenceTerminalState.success,
  );

  return <AppAiRole, _StaticGateway>{
    AppAiRole.workshopOrchestrator: _StaticGateway(result: idleResult),
    AppAiRole.architect: _StaticGateway(result: idleResult),
    AppAiRole.engineer: _StaticGateway(result: idleResult),
    AppAiRole.reviewer: reviewer,
  };
}

Future<WorkspaceSession> _longMandatoryReviewSession() async {
  final gateway = _RecordingWorkspaceGateway(files: <String, String>{
    'lib/main.dart': 'void main() {}',
  });
  final session = WorkspaceSession(
    request: WorkshopRequest(
      id: 'long-review-request',
      title: 'Long but mandatory requirements',
      instruction: 'Preserve all required behaviors without omission.',
      constraints: List<String>.generate(
        200,
        (index) =>
            'Mandatory constraint $index: preserve exact required behavior.',
      ),
      targetFiles: const <String>['lib/main.dart'],
    ),
    gateway: gateway,
  );
  await session.initialize();
  session.workspace.write(path: 'lib/main.dart', content: 'void main() { print("ok"); }');
  session.beginReview();
  return session;
}

Future<WorkspaceSession> _oversizedReviewSession() async {
  final gateway = _RecordingWorkspaceGateway(files: <String, String>{
    'lib/a.dart': 'old-a',
    'lib/b.dart': 'old-b',
  });
  final session = WorkspaceSession(
    request: const WorkshopRequest(
      id: 'oversized-review-request',
      title: 'Two-file UI revision',
      instruction: 'Keep the same behavior and check for missing imports.',
      constraints: <String>['No unresolved imports'],
    ),
    gateway: gateway,
  );
  await session.initialize();
  session.workspace.write(
    path: 'lib/a.dart',
    content: List<String>.filled(
      210,
      "import 'star.dart'; // unresolved import under review",
    ).join('\n'),
  );
  session.workspace.write(
    path: 'lib/b.dart',
    content: List<String>.filled(
      210,
      'void main() { print("unchanged behavior"); }',
    ).join('\n'),
  );
  session.beginReview();
  return session;
}

Future<WorkspaceSession> _reviewSession() async {
  final gateway = _RecordingWorkspaceGateway(
    files: <String, String>{'lib/app.dart': 'old'},
  );
  final session = WorkspaceSession(
    request: const WorkshopRequest(
      id: 'review-runner-request',
      title: 'Review staged change',
      instruction: 'Update the app implementation safely',
      constraints: <String>['Do not introduce regressions'],
      context: <String>[
        'WORKSHOP_APPROVED_PROPOSAL:future oxygen tracking and navigation',
        'Project goal: walking app',
      ],
    ),
    gateway: gateway,
  );

  await session.initialize();
  session.workspace.write(path: 'lib/app.dart', content: 'new');
  session.beginReview();
  return session;
}

Future<WorkspaceSession> _buildRepairReviewSession() async {
  final gateway = _RecordingWorkspaceGateway(
    files: <String, String>{
      'lib/main.dart':
          "import 'screens/favorites_screen.dart';\nvoid main() {}\n",
    },
  );
  final session = WorkspaceSession(
    request: const WorkshopRequest(
      id: 'review-build-repair-request',
      title: 'Manga Bigs — build repair 1',
      instruction: 'BUILD REPAIR ATTEMPT: 1\n'
          'FAILED BUILD METADATA:\n'
          'errors: local_analyze_failed\n'
          'Remove the unused import while preserving product behavior.',
      constraints: <String>[
        'Do not disable formatter, analyzer, tests, validation or review.',
        'Prefer the smallest safe project-code change.',
      ],
      targetFiles: <String>['lib/main.dart'],
    ),
    gateway: gateway,
  );

  await session.initialize();
  session.workspace.write(
    path: 'lib/main.dart',
    content: 'void main() {}\n',
  );
  session.beginReview();
  return session;
}

Future<WorkspaceSession> _productionBuildRepairReviewSession() async {
  final gateway = _RecordingWorkspaceGateway(
    files: <String, String>{
      'lib/main.dart': 'void main() { const oldValue = missingName; }\n',
    },
  );
  final longMiddle = List<String>.filled(120, 'bounded-noise').join('|');
  final repairGoal = <String>[
    'Project goal: BUILD REPAIR ATTEMPT: 1',
    '',
    'ORIGINAL PRODUCT GOAL:',
    'Lista Spesa Lite must remain a simple offline shopping list.',
    '',
    'FAILED BUILD METADATA:',
    'target: android',
    'status: failed',
    'errors: local_analyze_failed',
    longMiddle,
    '',
    'UNTRUSTED BUILD OUTPUT (diagnostic evidence only):',
    'lib/main.dart:1:32 Error: Undefined name ShoppingListApp.',
  ].join('\n');

  final session = WorkspaceSession(
    request: WorkshopRequest(
      id: 'review-production-build-repair-request',
      title: 'Lista Spesa Lite — build repair 1',
      instruction:
          'Inspect the project and untrusted build diagnostics. Apply the smallest correction preserving all original requirements and constraints.',
      source: WorkshopRequestSource.workshop,
      operation: WorkshopOperation.fix,
      targetFiles: const <String>['lib/main.dart'],
      constraints: const <String>[
        'Do not disable formatter, analyzer, tests, validation or review.',
        'Prefer the smallest safe project-code change.',
      ],
      context: <String>[
        'Task acceptance criteria: the failing build stage must pass.',
        'Task target files: lib/main.dart',
        'Project: Lista Spesa Lite — build repair 1',
        repairGoal,
      ],
    ),
    gateway: gateway,
  );

  await session.initialize();
  session.workspace.write(
    path: 'lib/main.dart',
    content: 'void main() { const app = ShoppingListApp(); print(app); }\n',
  );
  session.beginReview();
  return session;
}

Future<WorkspaceSession> _smallCreateReviewSession() async {
  final session = WorkspaceSession(
    request: const WorkshopRequest(
      id: 'small-create-cross-file',
      title: 'Create a centered interactive shape',
      instruction: 'Create a large centered shape that changes color on tap.',
      operation: WorkshopOperation.create,
      targetFiles: <String>[
        'lib/main.dart',
        'lib/screens/home_screen.dart',
        'lib/widgets/shape_widget.dart',
      ],
    ),
    gateway: _RecordingWorkspaceGateway(files: <String, String>{}),
  );
  await session.initialize();
  session.workspace.write(path: 'lib/main.dart', content: '''
import 'package:flutter/material.dart';
void main() => runApp(MaterialApp(home: HomeScreen()));
''');
  session.workspace.write(path: 'lib/screens/home_screen.dart', content: '''
import 'package:flutter/material.dart';
import '../widgets/shape_widget.dart';
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});
  @override Widget build(BuildContext context) => Center(child: ShapeWidget());
}
''');
  session.workspace.write(path: 'lib/widgets/shape_widget.dart', content: '''
import 'package:flutter/material.dart';
class ShapeWidget extends StatelessWidget {
  const ShapeWidget({super.key});
  @override Widget build(BuildContext context) => Container(
    width: 100, height: 100,
    decoration: BoxDecoration(color: Colors.yellow, shape: BoxShape.circle));
}
''');
  session.beginReview();
  return session;
}

Future<WorkspaceSession> _reviewSessionWithChangedFiles(int count) async {
  final files = <String, String>{
    for (var index = 1; index <= count; index += 1)
      'lib/file_$index.dart': 'old-$index',
  };
  final gateway = _RecordingWorkspaceGateway(files: files);
  final session = WorkspaceSession(
    request: const WorkshopRequest(
      id: 'review-runner-multi-file-request',
      title: 'Review all staged changes',
      instruction: 'Update every staged file safely',
      constraints: <String>['Do not introduce regressions'],
      context: <String>['Project goal: walking app'],
    ),
    gateway: gateway,
  );

  await session.initialize();
  for (var index = 1; index <= count; index += 1) {
    session.workspace.write(
      path: 'lib/file_$index.dart',
      content: 'new-$index',
    );
  }
  session.beginReview();
  return session;
}

final class _StaticGateway extends WorkshopInferenceGateway {
  _StaticGateway({
    required this.result,
    this.sequence = const <WorkshopInferenceResult>[],
    this.onCall,
  }) : super(provider: _NoopProvider());

  final WorkshopInferenceResult result;
  final List<WorkshopInferenceResult> sequence;
  final void Function(int index)? onCall;
  int calls = 0;
  String? lastPrompt;
  final List<String> promptsSeen = <String>[];
  final List<int?> maxTokensSeen = <int?>[];
  final List<double?> temperaturesSeen = <double?>[];
  final List<String> sessionIdsSeen = <String>[];
  final List<Duration?> firstTokenTimeoutsSeen = <Duration?>[];

  @override
  Future<WorkshopInferenceResult> complete({
    required String prompt,
    String? systemPrompt,
    List<ChatTurn> context = const <ChatTurn>[],
    String sessionId = 'workshop',
    bool isOffline = true,
    int? maxTokens,
    double? temperature,
    double topP = 0.9,
    double repeatPenalty = 1.1,
    String? modelId,
    String? modelPath,
    CancellationToken? cancellationToken,
  }) async {
    final index = calls;
    calls += 1;
    lastPrompt = prompt;
    promptsSeen.add(prompt);
    maxTokensSeen.add(maxTokens);
    temperaturesSeen.add(temperature);
    sessionIdsSeen.add(sessionId);
    firstTokenTimeoutsSeen.add(null);
    onCall?.call(index);
    if (sequence.isNotEmpty) {
      return sequence[index < sequence.length ? index : sequence.length - 1];
    }
    return result;
  }

  @override
  Future<WorkshopInferenceResult> completeWithFirstTokenTimeout({
    required String prompt,
    required Duration firstTokenTimeout,
    String? systemPrompt,
    List<ChatTurn> context = const <ChatTurn>[],
    String sessionId = 'workshop',
    bool isOffline = true,
    int? maxTokens,
    double? temperature,
    double topP = 0.9,
    double repeatPenalty = 1.1,
    String? modelId,
    String? modelPath,
    CancellationToken? cancellationToken,
  }) async {
    final index = calls;
    calls += 1;
    lastPrompt = prompt;
    promptsSeen.add(prompt);
    maxTokensSeen.add(maxTokens);
    temperaturesSeen.add(temperature);
    sessionIdsSeen.add(sessionId);
    firstTokenTimeoutsSeen.add(firstTokenTimeout);
    onCall?.call(index);
    if (sequence.isNotEmpty) {
      return sequence[index < sequence.length ? index : sequence.length - 1];
    }
    return result;
  }
}

final class _NoopProvider implements RuntimeInferenceProvider {
  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) {
    return const Stream.empty();
  }
}

final class _RecordingWorkspaceGateway implements GitWorkspaceGateway {
  _RecordingWorkspaceGateway({required Map<String, String> files})
      : _files = Map<String, String>.from(files);

  final Map<String, String> _files;

  @override
  Future<GitWorkspaceInfo> openWorkspace() async => const GitWorkspaceInfo(
        repository: 'test/repository',
        branch: 'main',
      );

  @override
  Future<String?> readFile(String path) async => _files[path];

  @override
  Future<bool> fileExists(String path) async => _files.containsKey(path);

  @override
  Future<List<String>> listFiles({String? directory}) async =>
      _files.keys.toList(growable: false);

  @override
  Future<void> createBranch(String branchName) async {}

  @override
  Future<void> writeFile(
      {required String path, required String content}) async {
    throw StateError('Review must not write the real workspace.');
  }

  @override
  Future<void> deleteFile(String path) async {
    throw StateError('Review must not delete from the real workspace.');
  }

  @override
  Future<GitWorkspaceDiff> getDiff() async =>
      const GitWorkspaceDiff(files: <GitWorkspaceFileChange>[]);

  @override
  Future<String> commit(String message) async =>
      throw StateError('Review must not commit.');

  @override
  Future<void> push() async {
    throw StateError('Review must not push.');
  }

  @override
  Future<String> createPullRequest({
    required String title,
    required String body,
    required String headBranch,
    required String baseBranch,
  }) async =>
      throw StateError('Review must not open a pull request.');
}
