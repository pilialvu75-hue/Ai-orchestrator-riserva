import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workspace/git_workspace_gateway.dart';
import 'package:ai_orchestrator/app_factory/workspace/workspace_diff.dart';
import 'package:ai_orchestrator/app_factory/workspace/workspace_session.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_change_proposal.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_proposal_review_gate.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_gate_evidence_export.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_preflight_inference_pipeline.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_role_inference_executor.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_role_inference_router.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_stage_role_inference.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_resume_context.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_task_inference_pipeline.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';

void main() {
  group('WorkshopTaskInferencePipeline', () {
    test(
        'runs Engineer then Reviewer review and validation without real writes',
        () async {
      final callOrder = <AppAiRole>[];
      final stages = <WorkshopStage>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final gateways = _gateways(
        engineer: engineer,
        reviewer: reviewer,
        callOrder: callOrder,
      );
      final realGateway = _RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      );
      final session = await _session(realGateway);
      const preflight = WorkshopPreflightInferenceResult(
        analysis: WorkshopInferenceResult(
          text: 'owner-approved scope',
          terminalState: InferenceTerminalState.success,
        ),
        architecture: WorkshopInferenceResult(
          text: 'Architect bounded task plan',
          terminalState: InferenceTerminalState.success,
        ),
      );

      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(gateways),
      ).run(
        session: session,
        preflight: preflight,
        onStage: stages.add,
      );

      expect(result.readyForApproval, isTrue);
      expect(
        stages,
        <WorkshopStage>[
          WorkshopStage.implementation,
          WorkshopStage.review,
          WorkshopStage.validation,
        ],
      );
      expect(result.review.approved, isTrue);
      expect(result.validation?.valid, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.isApplyApproved, isFalse);
      expect(session.workspace.read('lib/app.dart'), 'new');
      expect(
        callOrder,
        <AppAiRole>[
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.reviewer,
        ],
      );
      expect(gateways[AppAiRole.workshopOrchestrator]!.calls, 0);
      expect(gateways[AppAiRole.architect]!.calls, 0);
      expect(reviewer.prompts, hasLength(2));
      expect(
        reviewer.prompts,
        everyElement(contains('Architect bounded task plan')),
      );
      expect(realGateway.writeCalls, 0);
      expect(realGateway.deleteCalls, 0);
      expect(realGateway.commitCalls, 0);
      expect(realGateway.pushCalls, 0);
      expect(realGateway.pullRequestCalls, 0);
    });

    test(
        'Engineer recovery then truncated Reviewer recovers without repeating task',
        () async {
      final callOrder = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: [
          _success('{"explanation":"unfinished'),
          _success(_proposalJson)
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: [
          _success('{\n "'),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final gateway =
          _RecordingWorkspaceGateway(files: {'lib/app.dart': 'old'});
      final session = await _session(gateway);
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(_gateways(
          engineer: engineer,
          reviewer: reviewer,
          callOrder: callOrder,
        )),
      ).run(session: session);
      expect(result.review.approved, isTrue);
      expect(result.validation?.valid, isTrue);
      expect(engineer.calls, 2);
      expect(reviewer.calls, 3); // Review, compact review, then validation.
      expect(callOrder, [
        AppAiRole.engineer,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ]);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.isApplyApproved, isFalse);
      expect(gateway.writeCalls, 0);
      expect(gateway.commitCalls, 0);
      expect(gateway.pushCalls, 0);
    });

    test('architecture rejection hands off to Architect then the same Engineer',
        () async {
      final order = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success('{"approved":false,"summary":"Plan needs a state design",'
              '"findings":["HANDOFF:ARCHITECT"],"warnings":[]}'),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final gateways = _gateways(
        engineer: engineer,
        reviewer: reviewer,
        callOrder: order,
      );
      gateways[AppAiRole.architect] = _QueueGateway(
        role: AppAiRole.architect,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success('Use a local stateful widget for the requested change.'),
        ],
      );
      final realGateway = _RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      );
      final session = await _session(realGateway);
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(gateways),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(order, <AppAiRole>[
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ]);
      expect(engineer.prompts.last, contains('stateful widget'));
      expect(gateways[AppAiRole.architect]!.prompts.single,
          contains('Authorized file scope: lib/app.dart'));
      expect(realGateway.writeCalls, 0);
    });

    test('owner conflict routes Orchestrator then Architect before Engineer',
        () async {
      final order = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success('{"approved":false,"summary":"Owner scope needs analysis",'
              '"findings":["HANDOFF:ORCHESTRATOR"],"warnings":[]}'),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final gateways = _gateways(
        engineer: engineer,
        reviewer: reviewer,
        callOrder: order,
      );
      gateways[AppAiRole.workshopOrchestrator] = _QueueGateway(
        role: AppAiRole.workshopOrchestrator,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success('Keep the original owner task; do not add features.'),
        ],
      );
      gateways[AppAiRole.architect] = _QueueGateway(
        role: AppAiRole.architect,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success('Implement only the current authorized files.'),
        ],
      );
      final session = await _session(_RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      ));
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(gateways),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(order, <AppAiRole>[
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ]);
      expect(engineer.prompts.last,
          contains('Implement only the current authorized files.'));
    });

    test('failed Architect handoff leaves Reviewer rejection authoritative',
        () async {
      final order = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success('{"approved":false,"summary":"Replan required",'
              '"findings":["HANDOFF:ARCHITECT"],"warnings":[]}'),
        ],
      );
      final gateways = _gateways(
        engineer: engineer,
        reviewer: reviewer,
        callOrder: order,
      );
      gateways[AppAiRole.architect] = _QueueGateway(
        role: AppAiRole.architect,
        callOrder: order,
        results: const <WorkshopInferenceResult>[
          WorkshopInferenceResult(
            text: '',
            terminalState: InferenceTerminalState.failed,
          ),
        ],
      );
      final session = await _session(_RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      ));
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(gateways),
      ).run(session: session);

      expect(result.readyForApproval, isFalse);
      expect(result.review.approved, isFalse);
      expect(engineer.calls, 1);
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(session.isApplyApproved, isFalse);
      expect(order, <AppAiRole>[
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.architect,
      ]);
    });

    test('Reviewer rejection triggers one Engineer revision and re-review',
        () async {
      final callOrder = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_rejectedReviewJson),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final realGateway = _RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      );
      final session = await _session(realGateway);
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(
            engineer: engineer,
            reviewer: reviewer,
            callOrder: callOrder,
          ),
        ),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(result.review.approved, isTrue);
      expect(result.validation?.valid, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.workspace.read('lib/app.dart'), 'repaired');
      expect(engineer.calls, 2);
      expect(engineer.prompts[1], contains('gateFeedback'));
      expect(engineer.prompts[1], contains('regression'));
      expect(
        callOrder,
        <AppAiRole>[
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.reviewer,
        ],
      );
      expect(realGateway.writeCalls, 0);
      expect(realGateway.deleteCalls, 0);
    });

    test(
        'Reviewer revision recovers after repeated empty CREATE proposal',
        () async {
      final callOrder = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(
            '{"summary":"No change","explanation":"Nothing to change",'
            '"changes":[],"validationNotes":[],"warnings":[]}',
          ),
          _success(
            '{"summary":"Still empty","explanation":"No files emitted",'
            '"changes":[],"validationNotes":[],"warnings":[]}',
          ),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_rejectedReviewJson),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final realGateway = _RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      );
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'pipeline-create-revision-empty',
          title: 'Create app',
          instruction: 'Create the requested app safely',
          operation: WorkshopOperation.create,
          targetFiles: <String>['lib/app.dart'],
          constraints: <String>['No regressions'],
        ),
        gateway: realGateway,
      );
      await session.initialize();

      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(
            engineer: engineer,
            reviewer: reviewer,
            callOrder: callOrder,
          ),
        ),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(result.review.approved, isTrue);
      expect(result.validation?.valid, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.workspace.read('lib/app.dart'), 'repaired');
      expect(engineer.calls, 4);
      expect(
        engineer.prompts.last,
        contains('Engineer already failed CREATE materialization'),
      );
      expect(
        callOrder,
        <AppAiRole>[
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.engineer,
          AppAiRole.engineer,
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.reviewer,
        ],
      );
      expect(realGateway.writeCalls, 0);
      expect(realGateway.deleteCalls, 0);
    });

    test(
        'long Reviewer feedback cannot hide required main.dart recovery',
        () async {
      final callOrder = <AppAiRole>[];
      final longFinding =
          List<String>.filled(90, 'verbose reviewer finding').join(' ');
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(
            '{"summary":"Initial","explanation":"Create entry point",'
            '"changes":[{"path":"lib/main.dart","type":"addition",'
            '"content":"void main() {}"}],"validationNotes":[],"warnings":[]}',
          ),
          _success(
            '{"summary":"Catalog","explanation":"Catalog only",'
            '"changes":[{"path":"lib/catalog.dart","type":"addition",'
            '"content":"const items = <String>[];"}],'
            '"validationNotes":[],"warnings":[]}',
          ),
          _success(
            '{"summary":"Still catalog","explanation":"Still catalog only",'
            '"changes":[{"path":"lib/catalog.dart","type":"addition",'
            '"content":"const items = <String>[];"}],'
            '"validationNotes":[],"warnings":[]}',
          ),
          _success(
            '{"summary":"Repair","explanation":"Materialize required entry",'
            '"changes":[{"path":"lib/main.dart","type":"addition",'
            '"content":"void main() { print(\\\"ready\\\"); }"}],'
            '"validationNotes":[],"warnings":[]}',
          ),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(
            '{"approved":false,"summary":"Needs correction",'
            '"findings":["$longFinding"],"warnings":[]}',
          ),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final realGateway =
          _RecordingWorkspaceGateway(files: <String, String>{});
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'pipeline-create-long-review-required-main',
          title: 'Lista Spesa Lite',
          instruction: 'Create the requested Flutter app safely',
          operation: WorkshopOperation.create,
          targetFiles: <String>['lib/main.dart', 'lib/catalog.dart'],
          constraints: <String>['No regressions'],
        ),
        gateway: realGateway,
      );
      await session.initialize();

      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(
            engineer: engineer,
            reviewer: reviewer,
            callOrder: callOrder,
          ),
        ),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(result.review.approved, isTrue);
      expect(result.validation?.valid, isTrue);
      expect(engineer.calls, 4);
      expect(engineer.prompts.first, contains('prefer one complete lib/main.dart'));
      expect(engineer.prompts.first, isNot(contains('explicitly multi-file CREATE')));
      expect(engineer.prompts.last, isNot(contains('"gateReferencedPaths"')));
      expect(
        engineer.prompts.last,
        contains('Engineer already failed CREATE materialization'),
      );
      expect(engineer.prompts.last, contains('lib/main.dart'));
      expect(
        session.workspace.read('lib/main.dart'),
        'void main() { print("ready"); }',
      );
      expect(realGateway.writeCalls, 0);
      expect(realGateway.deleteCalls, 0);
    });


    test('multi-file CREATE recovery preserves exact rejected-gate paths',
        () async {
      final order = <AppAiRole>[];
      const first =
          '{"explanation":"Entry point only","changes":[{"path":"lib/main.dart",'
          '"type":"addition","content":"void main() {}"}]}';
      const empty = '{"explanation":"No files","changes":[]}';
      const all =
          '{"explanation":"Complete required files","changes":['
          '{"path":"lib/main.dart","type":"addition","content":"void main() {}"},'
          '{"path":"lib/screens/home_screen.dart","type":"addition",'
          '"content":"const home = true;"},'
          '{"path":"lib/widgets/star_widget.dart","type":"addition",'
          '"content":"const star = true;"}]}';
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(first),
          _success(empty),
          _success(empty),
          _success(all),
        ],
      );
      final longFinding =
          List<String>.filled(90, 'verbose reviewer finding').join(' ');
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(
            '{"approved":false,"summary":"Implementation incomplete",'
            '"findings":["$longFinding",'
            '"Missing lib/screens/home_screen.dart and lib/widgets/star_widget.dart"],'
            '"warnings":[]}',
          ),
          _success(_approvedReviewJson), // One complete three-file review.
          _success(_validValidationJson),
          _success(_validValidationJson), // Second validation batch.
          _success(_validValidationJson), // Cross-file holistic check.
        ],
      );
      final gateway =
          _RecordingWorkspaceGateway(files: <String, String>{});
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'pipeline-create-three-paths',
          title: 'Star test',
          instruction: 'Create lib/main.dart, lib/screens/home_screen.dart '
              'and lib/widgets/star_widget.dart for the requested app.',
          operation: WorkshopOperation.create,
          targetFiles: <String>[
            'lib/main.dart',
            'lib/screens/home_screen.dart',
            'lib/widgets/star_widget.dart',
          ],
        ),
        gateway: gateway,
      );
      await session.initialize();
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(engineer: engineer, reviewer: reviewer, callOrder: order),
        ),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(reviewer.calls, 5); // Rejected batch, one full review, three validation.
      expect(reviewer.prompts[1], contains('"index":1,"count":1'));
      expect(reviewer.prompts[1], contains('"paths":["lib/main.dart",'
          '"lib/screens/home_screen.dart","lib/widgets/star_widget.dart"]'));
      expect(reviewer.prompts.skip(2).take(2),
          everyElement(contains('"validationBatch"')));
      expect(reviewer.prompts.last, contains('FINAL CROSS-FILE CONSISTENCY CHECK'));
      expect(reviewer._results, isEmpty);
      expect(engineer.calls, 4);
      expect(engineer.prompts.first, contains('explicitly multi-file CREATE'));
      for (final prompt in engineer.prompts.skip(1)) {
        expect(prompt, contains('"gateReferencedPaths":['
            '"lib/screens/home_screen.dart","lib/widgets/star_widget.dart"]'));
        expect(prompt, contains('Missing lib/screens/home_screen.dart and '
            'lib/widgets/star_widget.dart'));
        expect(prompt, isNot(contains('prefer a complete self-contained')));
      }
      expect(engineer.prompts.last, contains('Engineer already failed CREATE materialization'));
      expect(engineer.prompts.last, contains('Implementation incomplete'));
      expect(engineer.prompts.last, contains('do not omit required supporting files'));
      expect(session.workspace.read('lib/screens/home_screen.dart'), 'const home = true;');
      expect(session.workspace.read('lib/widgets/star_widget.dart'), 'const star = true;');
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.isApplyApproved, isFalse);
      expect(gateway.writeCalls, 0);
      expect(gateway.deleteCalls, 0);
    });


    for (final semantic in [false, true]) {
      test('explicit rejected CREATE retry keeps gate evidence ($semantic semantic)',
          () async {
        final order = <AppAiRole>[];
        const first =
            '{"explanation":"Entry point only","changes":[{"path":"lib/main.dart",'
            '"type":"addition","content":"void main() {}"}]}';
        const all =
            '{"explanation":"Complete required files","changes":['
            '{"path":"lib/main.dart","type":"addition","content":"void main() {}"},'
            '{"path":"lib/screens/home_screen.dart","type":"addition",'
            '"content":"const home = true;"},'
            '{"path":"lib/widgets/star_widget.dart","type":"addition",'
            '"content":"const star = true;"}]}';
        final engineer = _QueueGateway(
          role: AppAiRole.engineer,
          callOrder: order,
          results: [
            _success(first), _success(first), _success(first), _success(all),
          ],
        );
        final rejection = jsonEncode(<String, Object>{
          'approved': false,
          'summary': List<String>.filled(100, 'verbose rejection').join(' '),
          'findings': [
            'Missing lib/screens/home_screen.dart and lib/widgets/star_widget.dart. '
                'Bidi\u202e control\u0000 marker',
          ],
          'warnings': <String>[],
        });
        final reviewer = _QueueGateway(
          role: AppAiRole.reviewer,
          callOrder: order,
          results: [
            _success(rejection), _success(rejection), _success(rejection),
            _success(_approvedReviewJson),
            _success(_validValidationJson),
            _success(_validValidationJson),
            _success(_validValidationJson),
          ],
        );
        final gateway = _RecordingWorkspaceGateway(files: <String, String>{});
        final session = WorkspaceSession(
          request: const WorkshopRequest(
            id: 'explicit-retry-three-files',
            title: 'Star test',
            instruction: 'Create lib/main.dart, lib/screens/home_screen.dart '
                'and lib/widgets/star_widget.dart. Use only these sources.',
            operation: WorkshopOperation.create,
            targetFiles: [
              'lib/main.dart',
              'lib/screens/home_screen.dart',
              'lib/widgets/star_widget.dart',
            ],
          ),
          gateway: gateway,
        );
        await session.initialize();
        final pipeline = WorkshopTaskInferencePipeline(
          inference: _stageInference(
            _gateways(engineer: engineer, reviewer: reviewer, callOrder: order),
          ),
        );
        final rejected = await pipeline.run(session: session, isOffline: true);
        expect(rejected.readyForApproval, isFalse);
        expect(engineer.calls, 3, reason: 'initial attempt plus existing two repairs');
        expect(reviewer.calls, 3);
        expect(session.status, WorkspaceSessionStatus.blocked);
        expect(session.isApplyApproved, isFalse);
        session.workspace.write(path: 'lib/main.dart', content: 'changed staged source');
        expect(
          () => WorkshopTaskInferencePipeline.captureRejectedGateRetry(
            session: session, result: rejected,
          ),
          throwsStateError,
        );
        session.workspace.write(path: 'lib/main.dart', content: 'void main() {}');
        final retry = WorkshopTaskInferencePipeline.captureRejectedGateRetry(
          session: session, result: rejected,
        );
        final foreign = WorkspaceSession(
          request: session.context.request,
          gateway: _RecordingWorkspaceGateway(files: <String, String>{}),
        );
        await foreign.initialize();
        foreign.beginImplementation();
        await expectLater(
          pipeline.run(session: foreign, rejectedGateRetry: retry),
          throwsStateError,
        );
        expect(engineer.calls, 3, reason: 'foreign session must not run a model');
        expect(reviewer.calls, 3);
        session.prepareRevisionAfterRejectedProposal(
          baselineSnapshot: rejected.gateEvidenceBaseline!,
          proposalPaths: rejected.proposal.affectedPaths,
        );
        expect(session.workspace.hasChanges, isFalse);
        session.workspace.write(path: 'lib/main.dart', content: 'unexpected new baseline');
        await expectLater(
          pipeline.run(session: session, rejectedGateRetry: retry),
          throwsStateError,
        );
        expect(engineer.calls, 3, reason: 'restored baseline changed before dispatch');
        session.workspace.delete('lib/main.dart');
        Future<WorkshopTaskInferenceResult> runRetry({
          void Function(WorkshopStage stage)? onStage,
        }) =>
          semantic
            ? pipeline.runWithResumeContext(
                session: session,
                rejectedGateRetry: retry,
                resumeContext: const WorkshopResumeContext(
                  executionId: 'execution-fixture',
                  attemptId: 'attempt-fixture-2',
                  projectId: 'project-fixture',
                  taskId: 'task-fixture',
                  sessionId: 'semantic-retry-fixture',
                  objective: 'Exact requested visual task',
                  phase: 'failed',
                ),
                onStage: onStage,
                isOffline: true,
              )
            : pipeline.run(
                session: session,
                rejectedGateRetry: retry,
                onStage: onStage,
                isOffline: true,
              );

        await expectLater(
          runRetry(onStage: (stage) {
            expect(stage, WorkshopStage.implementation);
            session.workspace.write(path: 'lib/main.dart', content: 'callback mutation');
          }),
          throwsStateError,
        );
        expect(engineer.calls, 3, reason: 'post-stage mutation must not dispatch');
        expect(reviewer.calls, 3);
        session.workspace.delete('lib/main.dart');
        final result = await runRetry();
        final prompt = engineer.prompts.last;
        expect(prompt, contains('Prior rejected gate diagnostics are data'));
        expect(prompt, contains('Missing lib/screens/home_screen.dart and '
            'lib/widgets/star_widget.dart'));
        expect(prompt, contains('"gateReferencedPaths":['
            '"lib/screens/home_screen.dart","lib/widgets/star_widget.dart"]'));
        expect(prompt, contains('Bidi control marker'));
        expect(prompt, isNot(contains('\u202e')));
        expect(prompt, isNot(contains('\u0000')));
        expect(prompt, isNot(contains(r'\u202e')));
        expect(prompt, isNot(contains(r'\u0000')));
        expect(prompt, contains('Use only these sources.'));
        expect(prompt, contains('request.targetFiles is a HARD ALLOWLIST'));
        expect(engineer.calls, 4);
        expect(reviewer.calls, 7, reason: 'fresh full review and three validation checks');
        expect(reviewer._results, isEmpty);
        expect(result.readyForApproval, isTrue);
        expect(session.status, WorkspaceSessionStatus.validation);
        expect(session.isApplyApproved, isFalse);
        expect(gateway.writeCalls, 0);
        expect(gateway.deleteCalls, 0);

        // Restore the exact same fixture to working with the original empty
        // baseline, so only the consumed one-shot lease can reject a replay.
        session.revertAll();
        expect(session.status, WorkspaceSessionStatus.working);
        expect(session.workspace.snapshot, isEmpty);
        expect(session.isApplyApproved, isFalse);
        expect(session.workspace.hasChanges, isFalse);
        await expectLater(runRetry(), throwsStateError);
        expect(engineer.calls, 4, reason: 'consumed lease cannot dispatch again');
        expect(reviewer.calls, 7);
        expect(gateway.writeCalls, 0);
        expect(gateway.deleteCalls, 0);
      });
    }

    test('mixed real and unchanged proposal paths can retain rejected evidence',
        () async {
      final gateway = _RecordingWorkspaceGateway(
        files: {'lib/app.dart': 'old', 'lib/unchanged.dart': 'keep'},
      );
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'mixed-retry',
          title: 'Mixed proposal',
          instruction: 'Update app and preserve unchanged source.',
          targetFiles: ['lib/app.dart', 'lib/unchanged.dart'],
        ),
        gateway: gateway,
      );
      await session.initialize();
      session.beginImplementation();
      session.workspace.write(path: 'lib/app.dart', content: 'new');
      session.beginReview();
      session.block('review rejected');
      const baseline = {'lib/app.dart': 'old', 'lib/unchanged.dart': 'keep'};
      const staged = {'lib/app.dart': 'new', 'lib/unchanged.dart': 'keep'};
      const proposal = WorkshopChangeProposal(
        requestId: 'mixed-retry',
        explanation: 'One changed and one unchanged path',
        changes: [
          WorkspaceFileChange(
            path: 'lib/app.dart',
            type: WorkspaceChangeType.modification,
            beforeContent: 'old',
            afterContent: 'new',
          ),
          WorkspaceFileChange(
            path: 'lib/unchanged.dart',
            type: WorkspaceChangeType.modification,
            beforeContent: 'keep',
            afterContent: 'keep',
          ),
        ],
      );
      const review = WorkshopReviewVerdict(
        approved: false,
        summary: 'Incorrect implementation',
      );
      final retry = WorkshopTaskInferencePipeline.captureRejectedGateRetry(
        session: session,
        result: const WorkshopTaskInferenceResult(
          proposal: proposal,
          review: review,
          gateEvidenceBaseline: baseline,
          gateEvidenceStaged: staged,
        ),
      );
      expect(
        () => WorkshopTaskInferencePipeline.captureRejectedGateRetry(
          session: session,
          result: const WorkshopTaskInferenceResult(
            proposal: proposal,
            review: review,
            gateEvidenceBaseline: staged,
            gateEvidenceStaged: staged,
          ),
        ),
        throwsStateError,
        reason: 'entirely unchanged proposal evidence is still rejected',
      );
      session.prepareRevisionAfterRejectedProposal(
        baselineSnapshot: baseline,
        proposalPaths: proposal.affectedPaths,
      );
      expect(session.workspace.hasChanges, isFalse);
      retry.requireRestoredSession(session);
      expect(gateway.writeCalls, 0);
      expect(gateway.deleteCalls, 0);
    });

    test('explicit validation retry carries fresh validation findings only', () async {
      final order = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: order,
        results: List<WorkshopInferenceResult>.filled(4, _success(_proposalJson)),
      );
      const invalid = '{"valid":false,"summary":"Bad import",'
          '"checks":["Missing correct source import"],"warnings":[]}';
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: order,
        results: [
          for (var i = 0; i < 3; i++) ...[
            _success(_approvedReviewJson),
            _success(invalid),
          ],
          _success(_approvedReviewJson), _success(_validValidationJson),
        ],
      );
      final gateway = _RecordingWorkspaceGateway(files: {'lib/app.dart': 'old'});
      final session = await _session(gateway);
      final pipeline = WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(engineer: engineer, reviewer: reviewer, callOrder: order),
        ),
      );
      final rejected = await pipeline.run(session: session);
      expect(rejected.review.approved, isTrue);
      expect(rejected.validation?.valid, isFalse);
      final retry = WorkshopTaskInferencePipeline.captureRejectedGateRetry(
        session: session, result: rejected,
      );
      session.prepareRevisionAfterRejectedProposal(
        baselineSnapshot: rejected.gateEvidenceBaseline!,
        proposalPaths: rejected.proposal.affectedPaths,
      );
      final result = await pipeline.run(session: session, rejectedGateRetry: retry);
      expect(engineer.prompts.last,
          contains('Validation rejected the previous staged proposal.'));
      expect(engineer.prompts.last, contains('Missing correct source import'));
      expect(engineer.prompts.last, isNot(contains('Reviewer rejected the previous')));
      expect(engineer.calls, 4);
      expect(reviewer.calls, 8);
      expect(result.readyForApproval, isTrue);
      expect(session.isApplyApproved, isFalse);
      expect(gateway.writeCalls, 0);
    });

    test('long specialist guidance cannot eclipse named CREATE gate findings',
        () async {
      final order = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(
            '{"explanation":"Entry point only","changes":[{"path":"lib/main.dart",'
            '"type":"addition","content":"void main() {}"}]}',
          ),
          _success(
            '{"explanation":"Complete required files","changes":['
            '{"path":"lib/main.dart","type":"addition","content":"void main() {}"},'
            '{"path":"lib/screens/home_screen.dart","type":"addition",'
            '"content":"const home = true;"},'
            '{"path":"lib/widgets/star_widget.dart","type":"addition",'
            '"content":"const star = true;"}]}',
          ),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(
            '{"approved":false,"summary":"Need all required files",'
            '"findings":["HANDOFF:ARCHITECT","Missing lib/screens/home_screen.dart '
            'and lib/widgets/star_widget.dart"],"warnings":[]}',
          ),
          _success(_approvedReviewJson), // One complete three-file review.
          _success(_validValidationJson),
          _success(_validValidationJson), // Second validation batch.
          _success(_validValidationJson), // Cross-file holistic check.
        ],
      );
      final gateways = _gateways(
        engineer: engineer,
        reviewer: reviewer,
        callOrder: order,
      );
      gateways[AppAiRole.architect] = _QueueGateway(
        role: AppAiRole.architect,
        callOrder: order,
        results: <WorkshopInferenceResult>[
          _success(List<String>.filled(100, 'specialist advice').join(' ')),
        ],
      );
      final gateway =
          _RecordingWorkspaceGateway(files: <String, String>{});
      final session = WorkspaceSession(
        request: const WorkshopRequest(
          id: 'pipeline-create-three-paths-handoff',
          title: 'Star test',
          instruction: 'Create lib/main.dart, lib/screens/home_screen.dart '
              'and lib/widgets/star_widget.dart for the requested app.',
          operation: WorkshopOperation.create,
          targetFiles: <String>[
            'lib/main.dart',
            'lib/screens/home_screen.dart',
            'lib/widgets/star_widget.dart',
          ],
        ),
        gateway: gateway,
      );
      await session.initialize();
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(gateways),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(reviewer.calls, 5); // Rejected batch, one full review, three validation.
      expect(reviewer.prompts[1], contains('"index":1,"count":1'));
      expect(reviewer.prompts[1], contains('"paths":["lib/main.dart",'
          '"lib/screens/home_screen.dart","lib/widgets/star_widget.dart"]'));
      expect(reviewer.prompts.skip(2).take(2),
          everyElement(contains('"validationBatch"')));
      expect(reviewer.prompts.last, contains('FINAL CROSS-FILE CONSISTENCY CHECK'));
      expect(reviewer._results, isEmpty);
      expect(engineer.calls, 2);
      final prompt = engineer.prompts.last;
      expect(prompt, contains('Missing lib/screens/home_screen.dart and '
          'lib/widgets/star_widget.dart'));
      expect(prompt, contains('"gateReferencedPaths":['
          '"lib/screens/home_screen.dart","lib/widgets/star_widget.dart"]'));
      expect(prompt, contains('Specialist architect guidance'));
      expect(
        prompt.indexOf('Missing lib/screens/home_screen.dart'),
        lessThan(prompt.indexOf('Specialist architect guidance')),
      );
      expect(order, <AppAiRole>[
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ]);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.isApplyApproved, isFalse);
      expect(gateway.writeCalls, 0);
    });

    test('third Reviewer rejection remains authoritative and blocked',
        () async {
      final callOrder = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(_repairedProposalJson),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_rejectedReviewJson),
          _success(_rejectedReviewJson),
          _success(_rejectedReviewJson),
        ],
      );
      final realGateway = _RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      );
      final session = await _session(realGateway);
      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(
            engineer: engineer,
            reviewer: reviewer,
            callOrder: callOrder,
          ),
        ),
      ).run(session: session);

      expect(result.readyForApproval, isFalse);
      expect(result.review.approved, isFalse);
      expect(result.validation, isNull);
      expect(result.gateEvidenceBaseline, <String, String>{'lib/app.dart': 'old'});
      expect(result.gateEvidenceStaged, <String, String>{'lib/app.dart': 'repaired'});
      final report = WorkshopGateEvidenceExport.encode(
        projectId: 'project-1',
        taskRequestId: 'pipeline-request',
        result: result,
      );
      final changes = (jsonDecode(report) as Map<String, dynamic>)['changes']
          as List<dynamic>;
      expect(changes, hasLength(1));
      expect((changes.single as Map<String, dynamic>)['before'], 'old');
      expect((changes.single as Map<String, dynamic>)['after'], 'repaired');
      expect(report, isNot(contains('lib/reuse.dart')));
      expect(session.status, WorkspaceSessionStatus.blocked);
      expect(engineer.calls, 3);
      expect(reviewer.calls, 3);
      expect(engineer.prompts[2], contains('gateFeedback'));
      expect(
        callOrder,
        <AppAiRole>[
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.engineer,
          AppAiRole.reviewer,
        ],
      );
      expect(realGateway.writeCalls, 0);
      expect(realGateway.deleteCalls, 0);
    });

    test('failed validation gets one Engineer revision and repeats both gates',
        () async {
      final callOrder = <AppAiRole>[];
      final engineer = _QueueGateway(
        role: AppAiRole.engineer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_proposalJson),
          _success(_repairedProposalJson),
        ],
      );
      final reviewer = _QueueGateway(
        role: AppAiRole.reviewer,
        callOrder: callOrder,
        results: <WorkshopInferenceResult>[
          _success(_approvedReviewJson),
          _success(_invalidValidationJson),
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      );
      final realGateway = _RecordingWorkspaceGateway(
        files: <String, String>{'lib/app.dart': 'old'},
      );
      final session = await _session(realGateway);

      final result = await WorkshopTaskInferencePipeline(
        inference: _stageInference(
          _gateways(
            engineer: engineer,
            reviewer: reviewer,
            callOrder: callOrder,
          ),
        ),
      ).run(session: session);

      expect(result.readyForApproval, isTrue);
      expect(result.review.approved, isTrue);
      expect(result.validation?.valid, isTrue);
      expect(session.status, WorkspaceSessionStatus.validation);
      expect(session.isApplyApproved, isFalse);
      expect(session.workspace.read('lib/app.dart'), 'repaired');
      expect(engineer.calls, 2);
      expect(engineer.prompts[1], contains('gateFeedback'));
      expect(engineer.prompts[1], contains('unsafe'));
      expect(
        callOrder,
        <AppAiRole>[
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.reviewer,
          AppAiRole.engineer,
          AppAiRole.reviewer,
          AppAiRole.reviewer,
        ],
      );
      expect(realGateway.writeCalls, 0);
      expect(realGateway.deleteCalls, 0);
      expect(realGateway.commitCalls, 0);
      expect(realGateway.pushCalls, 0);
      expect(realGateway.pullRequestCalls, 0);
    });
  });
}

const String _proposalJson =
    '{"summary":"Update app","explanation":"Implement requested change",'
    '"changes":[{"path":"lib/app.dart","type":"modification",'
    '"content":"new"}],"validationNotes":[],"warnings":[]}';

const String _repairedProposalJson =
    '{"summary":"Repair app","explanation":"Correct rejected change",'
    '"changes":[{"path":"lib/app.dart","type":"modification",'
    '"content":"repaired"}],"validationNotes":[],"warnings":[]}';

const String _approvedReviewJson =
    '{"approved":true,"summary":"Review passed","findings":[],"warnings":[]}';

const String _rejectedReviewJson =
    '{"approved":false,"summary":"Review rejected","findings":["regression"],'
    '"warnings":[]}';

const String _validValidationJson =
    '{"valid":true,"summary":"Validation passed","checks":["consistent"],'
    '"warnings":[]}';

const String _invalidValidationJson =
    '{"valid":false,"summary":"Validation failed","checks":["unsafe"],'
    '"warnings":[]}';

WorkshopInferenceResult _success(String text) => WorkshopInferenceResult(
      text: text,
      terminalState: InferenceTerminalState.success,
    );

WorkshopStageRoleInference _stageInference(
  Map<AppAiRole, _QueueGateway> gateways,
) {
  return WorkshopStageRoleInference(
    executor: WorkshopRoleInferenceExecutor(
      router: WorkshopRoleInferenceRouter(gateways: gateways),
    ),
  );
}

Map<AppAiRole, _QueueGateway> _gateways({
  required _QueueGateway engineer,
  required _QueueGateway reviewer,
  required List<AppAiRole> callOrder,
}) {
  final idle = <WorkshopInferenceResult>[_success('{}')];

  return <AppAiRole, _QueueGateway>{
    AppAiRole.workshopOrchestrator: _QueueGateway(
      role: AppAiRole.workshopOrchestrator,
      callOrder: callOrder,
      results: List<WorkshopInferenceResult>.from(idle),
    ),
    AppAiRole.architect: _QueueGateway(
      role: AppAiRole.architect,
      callOrder: callOrder,
      results: List<WorkshopInferenceResult>.from(idle),
    ),
    AppAiRole.engineer: engineer,
    AppAiRole.reviewer: reviewer,
  };
}

Future<WorkspaceSession> _session(_RecordingWorkspaceGateway gateway) async {
  final session = WorkspaceSession(
    request: const WorkshopRequest(
      id: 'pipeline-request',
      title: 'Implement task',
      instruction: 'Update the app safely',
      targetFiles: <String>['lib/app.dart'],
      constraints: <String>['No regressions'],
    ),
    gateway: gateway,
  );

  await session.initialize();
  return session;
}

final class _QueueGateway extends WorkshopInferenceGateway {
  _QueueGateway({
    required this.role,
    required this.callOrder,
    required List<WorkshopInferenceResult> results,
  })  : _results = List<WorkshopInferenceResult>.from(results),
        super(provider: _NoopProvider());

  final AppAiRole role;
  final List<AppAiRole> callOrder;
  final List<WorkshopInferenceResult> _results;
  final List<String> prompts = <String>[];
  int calls = 0;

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
  }) =>
      complete(
        prompt: prompt,
        systemPrompt: systemPrompt,
        context: context,
        sessionId: sessionId,
        isOffline: isOffline,
        maxTokens: maxTokens,
        temperature: temperature,
        topP: topP,
        repeatPenalty: repeatPenalty,
        modelId: modelId,
        modelPath: modelPath,
        cancellationToken: cancellationToken,
      );

  @override
  Future<WorkshopInferenceResult> completeWithIdentity({
    required String prompt,
    String? systemPrompt,
    List<ChatTurn> context = const <ChatTurn>[],
    String sessionId = 'workshop',
    bool isOffline = false,
    int? maxTokens,
    double? temperature,
    double topP = 0.9,
    double repeatPenalty = 1.1,
    String? modelId,
    String? modelPath,
    String? requestId,
    String? projectId,
    String? taskId,
    String? executionId,
    String? attemptId,
    String? checkpointId,
    CancellationToken? cancellationToken,
  }) =>
      complete(
        prompt: prompt,
        systemPrompt: systemPrompt,
        context: context,
        sessionId: sessionId,
        isOffline: isOffline,
        maxTokens: maxTokens,
        temperature: temperature,
        topP: topP,
        repeatPenalty: repeatPenalty,
        modelId: modelId,
        modelPath: modelPath,
        cancellationToken: cancellationToken,
      );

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
    calls += 1;
    prompts.add(prompt);
    callOrder.add(role);
    if (_results.isEmpty) {
      throw StateError('No queued result for ${role.id}.');
    }
    return _results.removeAt(0);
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
  int writeCalls = 0;
  int deleteCalls = 0;
  int commitCalls = 0;
  int pushCalls = 0;
  int pullRequestCalls = 0;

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
    writeCalls += 1;
    _files[path] = content;
  }

  @override
  Future<void> deleteFile(String path) async {
    deleteCalls += 1;
    _files.remove(path);
  }

  @override
  Future<GitWorkspaceDiff> getDiff() async =>
      const GitWorkspaceDiff(files: <GitWorkspaceFileChange>[]);

  @override
  Future<String> commit(String message) async {
    commitCalls += 1;
    return 'commit';
  }

  @override
  Future<void> push() async {
    pushCalls += 1;
  }

  @override
  Future<String> createPullRequest({
    required String title,
    required String body,
    required String headBranch,
    required String baseBranch,
  }) async {
    pullRequestCalls += 1;
    return 'pr';
  }
}
