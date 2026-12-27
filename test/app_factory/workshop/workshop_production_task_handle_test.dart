import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_repair.dart';

import 'package:ai_orchestrator/app_factory/models/workshop_model_roles.dart';
import 'package:ai_orchestrator/app_factory/workspace/git_workspace_gateway.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_apply_approval_gate.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_capability_reuse_planner.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_library_read_client.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_library_remote_client.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_library_reuse_service.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_library_snapshot.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_module_assembly_plan.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_preflight_inference_pipeline.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_lifecycle_bundle.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_production_task_handle.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_project_executor.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_project_plan.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_resume_context.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/features/chat_memory/domain/chat_turn.dart';

void main() {
  test(
      'real build repair preparer selects compact scope and preserves the workspace and gates',
      () async {
    final workspace =
        _RecordingWorkspaceGateway(files: {'lib/app.dart': 'old'});
    final executor = WorkshopProjectExecutor(gateway: workspace);
    final calls = <AppAiRole>[];
    final gateways = _gateways(calls);
    final architect = _QueueGateway(
        role: AppAiRole.architect,
        calls: calls,
        results: [_success('{"affectedPaths":["lib/app.dart"]}')]);
    gateways[AppAiRole.architect] = architect;
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
        projectExecutor: executor, roleGateways: gateways);
    addTearDown(bundle.dashboardController.dispose);
    final originalCriteria = <String>[
      'Existing drawings remain readable.',
      ...List.generate(7, (i) => 'Required criterion $i.'),
      'Long required criterion: ${'preserve drawing data ' * 15}END_ACCEPTANCE',
    ];
    final original = bundle.dashboardController.startProduction(
        title: 'Manga Kids',
        instruction: 'Keep drawings',
        validationCriteria: originalCriteria);
    final handle = await WorkshopBuildRepairPreparer(bundle: bundle).prepare(
        failedPlan: original,
        repairNumber: 1,
        failedBuild: WorkshopBuildResult(
            requestId: 'failed-build',
            target: WorkshopBuildTarget.android,
            status: WorkshopBuildStatus.failed,
            startedAt: DateTime.utc(2026, 10, 3),
            finishedAt: DateTime.utc(2026, 10, 3),
            errors: ['remote_validation_failed'],
            stderr: 'lib/app.dart: invalid symbol'));
    expect(calls, [AppAiRole.architect]);
    expect(architect.lastPrompt, contains('Return only {"affectedPaths"'));
    expect(handle.plan.effectiveWorkspaceProjectId,
        original.effectiveWorkspaceProjectId);
    expect(bundle.dashboardController.engine.plans, contains(original));
    expect(handle.session.context.request.targetFiles, ['lib/app.dart']);
    // Every exact owner acceptance survives independently, not as a
    // truncated mega-string. The original long trailing criterion stays whole.
    final receivedConstraints = handle.session.context.request.constraints;
    for (var index = 0; index < originalCriteria.length; index++) {
      expect(
        receivedConstraints,
        contains('Project acceptance [PROJECT-${(index + 1).toString().padLeft(3, '0')}]: '
            '${originalCriteria[index]}'),
      );
    }
    expect(handle.plan.validationCriteria, containsAll(originalCriteria));
    expect(handle.plan.tasks.single.validationCriteria.length,
        lessThanOrEqualTo(8));
    expect(
        handle.plan.tasks.single.validationCriteria
            .every((c) => c.length <= 240),
        isTrue);
    expect(handle.plan.tasks.single.completed, isFalse);
    expect(bundle.dashboardController.state.projectApproval, isNull);
    expect(workspace.files['lib/app.dart'], 'old');
    expect(workspace.writeCalls, 0);
  });

  test('production task handle keeps one session through approval and apply',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: _gateways(calls),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Handle test',
      instruction: 'Update the application safely.',
    );

    final requestId = bundle.dashboardController.state.requestId;

    expect(requestId, isNotNull);
    expect(handle.taskId, endsWith(':initial-implementation'));
    expect(identical(executor.sessionForTask(handle.taskId), handle.session),
        isTrue);
    expect(workspaceGateway.writeCalls, 0);

    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(workspaceGateway.files['lib/app.dart'], 'old');
    expect(workspaceGateway.writeCalls, 0);
    expect(
      calls,
      <AppAiRole>[
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ],
    );

    final approved = coordinator.decide(
      handle: handle,
      decision: WorkshopApplyDecision.approve,
    );

    expect(identical(approved, handle.session), isTrue);
    expect(workspaceGateway.writeCalls, 0);

    final applied = await coordinator.applyApproved(handle: handle);

    expect(identical(applied, handle.session), isTrue);
    expect(workspaceGateway.files['lib/app.dart'], 'new');
    expect(workspaceGateway.writeCalls, 1);
    expect(workspaceGateway.commitCalls, 0);
    expect(workspaceGateway.pushCalls, 0);
    expect(workspaceGateway.pullRequestCalls, 0);

    final dashboardState = bundle.dashboardController.state;

    expect(dashboardState.projectStatus, WorkshopProjectStatus.inProgress);
    expect(dashboardState.progress, closeTo(1 / 2, 0.0001));
    expect(dashboardState.completedTasks, 1);
    expect(dashboardState.totalTasks, 2);
    expect(dashboardState.activeTaskId, isNull);
    expect(
      handle.plan.nextAvailableTask?.id,
      endsWith(':acceptance-verification'),
    );
    expect(
      bundle.dashboardController.engine.stageOf(requestId!),
      WorkshopStage.planning,
    );
  });

  test(
      'approved conversation proposal reaches task preflight without duplicate Orchestrator',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: <AppAiRole, WorkshopInferenceGateway>{
        AppAiRole.workshopOrchestrator: _QueueGateway(
          role: AppAiRole.workshopOrchestrator,
          calls: calls,
          results: <WorkshopInferenceResult>[],
        ),
        AppAiRole.architect: _QueueGateway(
          role: AppAiRole.architect,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_planningJson),
            _success('{}'),
          ],
        ),
        AppAiRole.engineer: _QueueGateway(
          role: AppAiRole.engineer,
          calls: calls,
          results: <WorkshopInferenceResult>[_success(_proposalJson)],
        ),
        AppAiRole.reviewer: _QueueGateway(
          role: AppAiRole.reviewer,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_approvedReviewJson),
            _success(_validValidationJson),
          ],
        ),
      },
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);
    final approvedProposal =
        WorkshopPreflightInferencePipeline.approvedProposalContextEntry(
      'Create the requested step counter app with the agreed scope.',
    );

    bundle.dashboardController.startProduction(
      title: 'Step counter',
      instruction: 'Create an app for counting steps.',
      context: <String>[approvedProposal],
    );
    bundle.dashboardController.approveCurrentProject();
    final session = await bundle.dashboardController.prepareNextTask();

    expect(session, isNotNull);
    expect(session!.context.request.context, contains(approvedProposal));

    final handle = coordinator.preparedHandle();
    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(
      calls,
      <AppAiRole>[
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ],
    );
    expect(workspaceGateway.writeCalls, 0);
  });

  test('long approved star proposal is provenance, not mandatory task text',
      () async {
    const ownerInstruction =
        'Crea una app Android Stella Colorata QA: sfondo nero, stella gialla che cambia colore al tocco.';
    const taskCriterion = 'Tapping the star changes its color.';
    const projectCriterion = 'After the first tap the star becomes blue.';
    const ownerConstraint = 'Funziona offline senza funzioni aggiuntive.';
    const provenanceMarker = 'ADVISORY_EXTRA_NOT_AUTHORIZED';
    final approvedProposal =
        WorkshopPreflightInferencePipeline.approvedProposalContextEntry(
      '$provenanceMarker ${'Optional project vision for later consideration. ' * 60}'
      ' The selected interaction was blue after the first tap.',
    );
    expect(approvedProposal.length, greaterThan(1800));
    const starSource = '''
import 'package:flutter/material.dart';
void main() => runApp(const MaterialApp(home: StarScreen()));
class StarScreen extends StatefulWidget {
  const StarScreen({super.key});
  @override
  State<StarScreen> createState() => _StarScreenState();
}
class _StarScreenState extends State<StarScreen> {
  Color starColor = Colors.yellow;
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: Center(child: GestureDetector(
      onTap: () => setState(() => starColor =
          starColor == Colors.yellow ? Colors.blue : Colors.yellow),
      child: Icon(Icons.star, color: starColor),
    )),
  );
}
''';
    final workspace = _RecordingWorkspaceGateway(
      files: <String, String>{'lib/main.dart': 'void main() {}'},
    );
    final executor = WorkshopProjectExecutor(gateway: workspace);
    final calls = <AppAiRole>[];
    final engineer = _QueueGateway(
      role: AppAiRole.engineer,
      calls: calls,
      results: [
        _success(jsonEncode({
          'explanation': 'Implement the requested star interaction.',
          'changes': [
            {
              'path': 'lib/main.dart',
              'type': 'modification',
              'content': starSource,
            }
          ],
          'validationNotes': [],
          'warnings': [],
        })),
      ],
    );
    final planningJson = jsonEncode({
      'phases': [
        {
          'id': 'implementation', 'title': 'Implementation',
          'description': 'Implement the star.', 'dependsOn': [],
        }
      ],
      'tasks': [
        {
          'id': 'implement', 'phaseId': 'implementation',
          'title': 'Stella Colorata QA',
          'description': 'Implement the star: tap to change color.',
          'dependsOn': [], 'affectedPaths': ['lib/main.dart'],
          'validationCriteria': [taskCriterion],
        }
      ],
    });
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: {
        AppAiRole.workshopOrchestrator: _QueueGateway(
          role: AppAiRole.workshopOrchestrator,
          calls: calls,
          results: [_success(_orchestratorBriefJson)],
        ),
        AppAiRole.architect: _QueueGateway(
          role: AppAiRole.architect,
          calls: calls,
          results: [_success(planningJson), _success('{}')],
        ),
        AppAiRole.engineer: engineer,
        AppAiRole.reviewer: _QueueGateway(
          role: AppAiRole.reviewer,
          calls: calls,
          results: [_success(_approvedReviewJson), _success(_validValidationJson)],
        ),
      },
    );
    addTearDown(bundle.dashboardController.dispose);
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);
    final plan = await bundle.dashboardController.startPlannedProduction(
      title: 'Stella Colorata QA',
      instruction: ownerInstruction,
      constraints: const [ownerConstraint],
      validationCriteria: const [projectCriterion],
      context: [approvedProposal],
      isOffline: true,
    );
    expect(plan.tasks, hasLength(1));
    expect(plan.validationCriteria, contains(projectCriterion));
    bundle.dashboardController.approveCurrentProject();
    final session = await bundle.dashboardController.prepareNextTask();
    expect(session, isNotNull);
    final request = session!.context.request;
    expect(request.context, contains(approvedProposal));
    expect(request.constraints, isNot(contains(approvedProposal)));
    expect(request.constraints, containsAll([
      'Owner project request: $ownerInstruction',
      'Task acceptance [TASK-001]: $taskCriterion',
      'Project acceptance [PROJECT-001]: $projectCriterion',
      ownerConstraint,
      ...WorkshopConstraints.defaults.map((entry) => entry.description),
    ]));
    expect(request.constraints.join(' | ').length, lessThanOrEqualTo(1800));
    final result = await coordinator.runPrepared(
      handle: coordinator.preparedHandle(),
      isOffline: true,
    );
    expect(result.readyForApproval, isTrue);
    expect(calls.where((role) => role == AppAiRole.engineer), hasLength(1));
    final prompt = engineer.lastPrompt!;
    for (final constraint in request.constraints) {
      expect(prompt, contains(constraint));
    }
    expect(prompt, isNot(contains(provenanceMarker)));
    expect(prompt, isNot(contains('WORKSHOP_APPROVED_PROPOSAL:')));
    expect(session.workspace.read('lib/main.dart'), starSource);
    expect(session.isApplyApproved, isFalse);
    expect(workspace.files['lib/main.dart'], 'void main() {}');
    expect(workspace.writeCalls, 0);
    expect(workspace.commitCalls, 0);
    expect(workspace.pushCalls, 0);
    expect(workspace.pullRequestCalls, 0);
  });

  test('coordinator recovers the exact task already prepared by dashboard',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{'lib/app.dart': 'old'},
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: _gateways(<AppAiRole>[]),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final plan = bundle.dashboardController.startProduction(
      title: 'Dashboard prepared task',
      instruction: 'Prepare through the existing dashboard flow.',
    );
    final session = await bundle.dashboardController.prepareNextTask();

    expect(session, isNotNull);

    final handle = coordinator.preparedHandle();

    expect(identical(handle.plan, plan), isTrue);
    expect(handle.taskId, 'task:initial-implementation');
    expect(identical(handle.session, session), isTrue);
    expect(identical(executor.sessionForTask(handle.taskId), handle.session),
        isTrue);
    expect(workspaceGateway.writeCalls, 0);
    expect(workspaceGateway.commitCalls, 0);
    expect(workspaceGateway.pushCalls, 0);
    expect(workspaceGateway.pullRequestCalls, 0);
  });

  test('production coordinator resumes same task and forwards stable identity',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final engineer = _QueueGateway(
      role: AppAiRole.engineer,
      calls: calls,
      results: <WorkshopInferenceResult>[_success(_proposalJson)],
    );
    final reviewer = _QueueGateway(
      role: AppAiRole.reviewer,
      calls: calls,
      results: <WorkshopInferenceResult>[
        _success(_approvedReviewJson),
        _success(_validValidationJson),
      ],
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: <AppAiRole, WorkshopInferenceGateway>{
        AppAiRole.workshopOrchestrator: _QueueGateway(
          role: AppAiRole.workshopOrchestrator,
          calls: calls,
          results: <WorkshopInferenceResult>[
          _success(_orchestratorBriefJson),
          _success('{}'),
        ],
        ),
        AppAiRole.architect: _QueueGateway(
          role: AppAiRole.architect,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_planningJson),
            _success('{}'),
          ],
        ),
        AppAiRole.engineer: engineer,
        AppAiRole.reviewer: reviewer,
      },
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);
    final handle = await coordinator.startAndPrepare(
      title: 'Resume handle test',
      instruction: 'Continue the application change safely.',
    );

    final resume = WorkshopResumeContext(
      executionId: 'execution-stable',
      attemptId: 'attempt-2',
      projectId: 'project-1',
      taskId: handle.taskId,
      sessionId: 'workshop-session-1',
      objective: 'Continue implementation safely',
      phase: 'implementation',
      checkpointId: 'checkpoint-4',
      completedSteps: <String>['analysis complete'],
      changedFiles: <String>['lib/app.dart'],
      decisions: <String>['preserve public API'],
      verified: <String>['baseline tests passed'],
      remainingWork: <String>['finish implementation'],
      nextStep: 'update lib/app.dart',
    );

    final result = await coordinator.runPreparedWithResumeContext(
      handle: handle,
      resumeContext: resume,
    );

    expect(result.readyForApproval, isTrue);
    expect(identical(executor.sessionForTask(handle.taskId), handle.session),
        isTrue);
    expect(workspaceGateway.files['lib/app.dart'], 'old');
    expect(workspaceGateway.writeCalls, 0);
    expect(
      calls,
      <AppAiRole>[
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ],
    );
    expect(engineer.lastIdentity, isNotNull);
    expect(engineer.lastIdentity!['executionId'], 'execution-stable');
    expect(engineer.lastIdentity!['attemptId'], 'attempt-2');
    expect(engineer.lastIdentity!['taskId'], handle.taskId);
    expect(engineer.lastIdentity!['projectId'], 'project-1');
    expect(engineer.lastIdentity!['checkpointId'], 'checkpoint-4');
    expect(engineer.lastIdentity!['sessionId'], 'workshop-session-1');
    expect(engineer.lastPrompt, contains('analysis complete'));
    expect(engineer.lastPrompt, contains('preserve public API'));
    expect(engineer.lastPrompt, contains('baseline tests passed'));
    expect(engineer.lastPrompt, contains('update lib/app.dart'));
  });

  test('production coordinator prefers certified remote Library reuse',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(),
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: _gateways(calls),
      libraryReuseService: WorkshopLibraryReuseService(
        client: libraryClient,
      ),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Certified reuse test',
      instruction:
          'Create an Android application that stores data in a local database.',
      requirements: const <String>[
        'Android application',
        'local database persistence',
      ],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadStateCalls, 1);
    expect(libraryClient.loadPackageCalls, 1);
    expect(
      WorkshopLibraryReuseService.verifiedStagedPaths(handle.session),
      contains('lib/certified_storage.dart'),
    );
    expect(
      handle.session.workspace.snapshot['lib/certified_storage.dart'],
      'class CertifiedStorage {}\n',
    );
    // A replaced/stale Library path immediately loses its digest-bound
    // authorization; temporal pre-existence cannot stand in for certification.
    handle.session.workspace.write(
      path: 'lib/certified_storage.dart',
      content: 'class TamperedStorage {}',
    );
    expect(
      WorkshopLibraryReuseService.verifiedStagedPaths(handle.session),
      isNot(contains('lib/certified_storage.dart')),
    );
    expect(workspaceGateway.files.containsKey('lib/certified_storage.dart'),
        isFalse);
    expect(workspaceGateway.writeCalls, 0);
    expect(
      calls,
      <AppAiRole>[
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ],
    );
  });

  test(
      'certified Library adaptation evidence reaches Architect and Engineer',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
        'pubspec.yaml': 'name: demo\n',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final architect = _QueueGateway(
      role: AppAiRole.architect,
      calls: calls,
      results: <WorkshopInferenceResult>[
        _success(_planningJson.replaceFirst(
          '"affectedPaths":["lib/app.dart"]',
          '"affectedPaths":["lib/app.dart","pubspec.yaml"]',
        )),
        _success('{}'),
      ],
    );
    final engineer = _QueueGateway(
      role: AppAiRole.engineer,
      calls: calls,
      results: <WorkshopInferenceResult>[_success(_proposalJsonWithDependency)],
    );
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(
        requirements: const <WorkshopAssemblyRequirement>[
          WorkshopAssemblyRequirement(
            kind: WorkshopAssemblyRequirementKind.dependency,
            description: 'Add sqflite dependency to pubspec.yaml',
            targetPaths: const <String>['pubspec.yaml'],
          ),
        ],
      ),
    );
    final reviewer = _QueueGateway(
      role: AppAiRole.reviewer,
      calls: calls,
      results: <WorkshopInferenceResult>[
        _success(_approvedReviewJson), // Complete three-file CREATE review.
        _success(_validValidationJson),
        _success(_validValidationJson), // Existing second validation batch.
        _success(_validValidationJson), // Existing cross-file check.
      ],
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: <AppAiRole, WorkshopInferenceGateway>{
        AppAiRole.workshopOrchestrator: _QueueGateway(
          role: AppAiRole.workshopOrchestrator,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_orchestratorBriefJson),
            _success('{}'),
          ],
        ),
        AppAiRole.architect: architect,
        AppAiRole.engineer: engineer,
        AppAiRole.reviewer: reviewer,
      },
      libraryReuseService: WorkshopLibraryReuseService(
        client: libraryClient,
      ),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Certified adaptation test',
      instruction:
          'Create an Android application that stores data in a local database.',
      requirements: const <String>[
        'Android application',
        'local database persistence',
      ],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(handle.session.context.request.targetFiles, contains('pubspec.yaml'));
    expect(handle.session.workspace.snapshot['pubspec.yaml'], contains('sqflite'));
    expect(libraryClient.loadStateCalls, 1);
    expect(libraryClient.loadPackageCalls, 1);
    expect(
      handle.session.workspace.snapshot['lib/certified_storage.dart'],
      'class CertifiedStorage {}\n',
    );
    expect(workspaceGateway.files.containsKey('lib/certified_storage.dart'), isFalse);
    expect(workspaceGateway.writeCalls, 0);

    expect(architect.lastPrompt, contains('CERTIFIED MODULE LIBRARY EVIDENCE'));
    expect(architect.lastPrompt, contains('adaptationRequired'));
    expect(
      architect.lastPrompt,
      contains('storage.local_db.certified@1.0.0'),
    );
    expect(
      architect.lastPrompt,
      contains('Add sqflite dependency to pubspec.yaml'),
    );

    expect(engineer.lastPrompt, contains('certifiedLibraryEvidence'));
    expect(engineer.lastPrompt, contains('adaptationRequired'));
    expect(
      engineer.lastPrompt,
      contains('storage.local_db.certified@1.0.0'),
    );
    expect(
      engineer.lastPrompt,
      contains('Add sqflite dependency to pubspec.yaml'),
    );
    expect(reviewer.prompts, hasLength(4));
    expect(reviewer.prompts.first, contains('"index":1,"count":1'));
    expect(reviewer.prompts.first, contains('"paths":["lib/app.dart",'
        '"lib/certified_storage.dart","pubspec.yaml"]'));
    expect(reviewer.prompts.skip(1).take(2),
        everyElement(contains('"validationBatch"')));
    expect(reviewer.prompts.last, contains('FINAL CROSS-FILE CONSISTENCY CHECK'));
    expect(reviewer._results, isEmpty);
    expect(
      calls,
      <AppAiRole>[
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ],
    );
  });

  test('required adaptation without authorized file scope falls back', () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
        'pubspec.yaml': 'name: demo\n',
      },
    );
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(
        requirements: const <WorkshopAssemblyRequirement>[
          WorkshopAssemblyRequirement(
            kind: WorkshopAssemblyRequirementKind.dependency,
            description: 'Add sqflite dependency to pubspec.yaml',
            targetPaths: <String>['pubspec.yaml'],
          ),
        ],
      ),
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: WorkshopProjectExecutor(gateway: workspaceGateway),
      roleGateways: _gateways(<AppAiRole>[]),
      libraryReuseService: WorkshopLibraryReuseService(client: libraryClient),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);
    final handle = await coordinator.startAndPrepare(
      title: 'Out-of-scope dependency fallback',
      instruction: 'Create an Android application that stores data locally.',
      requirements: const <String>['Android application', 'local database persistence'],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    expect(
      handle.session.context.request.targetFiles,
      isNot(contains('pubspec.yaml')),
    );
    final inference = await coordinator.runPrepared(handle: handle);
    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadPackageCalls, 1);
    expect(
      handle.session.workspace.snapshot.containsKey('lib/certified_storage.dart'),
      isFalse,
    );
    expect(workspaceGateway.writeCalls, 0);
  });

  test('required adaptation with unknown target paths fails closed', () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(
        requirements: const <WorkshopAssemblyRequirement>[
          WorkshopAssemblyRequirement(
            kind: WorkshopAssemblyRequirementKind.dependency,
            description: 'Dependency integration without structured target paths',
          ),
        ],
      ),
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: WorkshopProjectExecutor(gateway: workspaceGateway),
      roleGateways: _gateways(<AppAiRole>[]),
      libraryReuseService: WorkshopLibraryReuseService(client: libraryClient),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);
    final handle = await coordinator.startAndPrepare(
      title: 'Unknown adaptation scope fallback',
      instruction: 'Create an Android application that stores data locally.',
      requirements: const <String>['Android application', 'local database persistence'],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(handle: handle);
    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadPackageCalls, 1);
    expect(
      handle.session.workspace.snapshot.containsKey('lib/certified_storage.dart'),
      isFalse,
    );
    expect(workspaceGateway.writeCalls, 0);
  });

  test('certified Library file conflict falls back without trusted evidence',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
        'lib/certified_storage.dart': 'project-specific content',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final architect = _QueueGateway(
      role: AppAiRole.architect,
      calls: calls,
      results: <WorkshopInferenceResult>[
        _success(_planningJson),
        _success('{}'),
      ],
    );
    final engineer = _QueueGateway(
      role: AppAiRole.engineer,
      calls: calls,
      results: <WorkshopInferenceResult>[_success(_proposalJson)],
    );
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(),
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: <AppAiRole, WorkshopInferenceGateway>{
        AppAiRole.workshopOrchestrator: _QueueGateway(
          role: AppAiRole.workshopOrchestrator,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_orchestratorBriefJson),
            _success('{}'),
          ],
        ),
        AppAiRole.architect: architect,
        AppAiRole.engineer: engineer,
        AppAiRole.reviewer: _QueueGateway(
          role: AppAiRole.reviewer,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_approvedReviewJson),
            _success(_validValidationJson),
          ],
        ),
      },
      libraryReuseService: WorkshopLibraryReuseService(
        client: libraryClient,
      ),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Certified conflict fallback',
      instruction:
          'Create an Android application that stores data in a local database.',
      requirements: const <String>[
        'Android application',
        'local database persistence',
      ],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadStateCalls, 1);
    expect(libraryClient.loadPackageCalls, 1);
    expect(
      handle.session.workspace.snapshot['lib/certified_storage.dart'],
      'project-specific content',
    );
    expect(
      architect.lastPrompt,
      isNot(contains('CERTIFIED MODULE LIBRARY EVIDENCE')),
    );
    expect(engineer.lastPrompt, isNot(contains('certifiedLibraryEvidence')));
    expect(workspaceGateway.writeCalls, 0);
  });

  test('unverified certified package leaves VirtualWorkspace untouched',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final architect = _QueueGateway(
      role: AppAiRole.architect,
      calls: calls,
      results: <WorkshopInferenceResult>[
        _success(_planningJson),
        _success('{}'),
      ],
    );
    final engineer = _QueueGateway(
      role: AppAiRole.engineer,
      calls: calls,
      results: <WorkshopInferenceResult>[_success(_proposalJson)],
    );
    final badManifestSha = List<String>.filled(64, 'e').join();
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: WorkshopReusableModulePackage(
        assetId: 'storage.local_db.certified',
        version: '1.0.0',
        capabilities: const <String>['storage.local_db'],
        contracts: const <String>['storage.local_db.v1'],
        files: const <WorkshopReusableModuleFile>[
          WorkshopReusableModuleFile(
            sourcePath: 'lib/certified_storage.dart',
            targetPath: 'lib/certified_storage.dart',
            content: 'class CertifiedStorage {}\n',
          ),
        ],
        manifestDigest: badManifestSha,
        artifactDigest: List<String>.filled(64, 'b').join(),
      ),
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: <AppAiRole, WorkshopInferenceGateway>{
        AppAiRole.workshopOrchestrator: _QueueGateway(
          role: AppAiRole.workshopOrchestrator,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_orchestratorBriefJson),
            _success('{}'),
          ],
        ),
        AppAiRole.architect: architect,
        AppAiRole.engineer: engineer,
        AppAiRole.reviewer: _QueueGateway(
          role: AppAiRole.reviewer,
          calls: calls,
          results: <WorkshopInferenceResult>[
            _success(_approvedReviewJson),
            _success(_validValidationJson),
          ],
        ),
      },
      libraryReuseService: WorkshopLibraryReuseService(
        client: libraryClient,
      ),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Unverified package fallback',
      instruction:
          'Create an Android application that stores data in a local database.',
      requirements: const <String>[
        'Android application',
        'local database persistence',
      ],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadStateCalls, 1);
    expect(libraryClient.loadPackageCalls, 1);
    expect(
      handle.session.workspace.snapshot.containsKey(
        'lib/certified_storage.dart',
      ),
      isFalse,
    );
    expect(
      architect.lastPrompt,
      isNot(contains('CERTIFIED MODULE LIBRARY EVIDENCE')),
    );
    expect(engineer.lastPrompt, isNot(contains('certifiedLibraryEvidence')));
    expect(workspaceGateway.writeCalls, 0);
  });

  test('strict offline production never touches the remote Module Library',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(),
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: _gateways(calls),
      libraryReuseService: WorkshopLibraryReuseService(
        client: libraryClient,
      ),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Offline reuse boundary test',
      instruction:
          'Create an Android application that stores data in a local database.',
      requirements: const <String>[
        'Android application',
        'local database persistence',
      ],
      technologies: const <String>['Android'],
      isOffline: true,
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(
      handle: handle,
      isOffline: true,
    );

    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadStateCalls, 0);
    expect(libraryClient.loadPackageCalls, 0);
    expect(
      handle.session.workspace.snapshot
          .containsKey('lib/certified_storage.dart'),
      isFalse,
    );
    expect(workspaceGateway.writeCalls, 0);
  });

  test('remote Library failure is a reuse miss and normal AI path continues',
      () async {
    final workspaceGateway = _RecordingWorkspaceGateway(
      files: <String, String>{
        'lib/main.dart': 'void main() {}',
        'lib/app.dart': 'old',
      },
    );
    final executor = WorkshopProjectExecutor(gateway: workspaceGateway);
    final calls = <AppAiRole>[];
    final libraryClient = _FakeLibraryReadClient(
      state: _certifiedLibraryState(),
      package: _certifiedStoragePackage(),
      failLoadState: true,
    );
    final bundle = WorkshopProductionLifecycleBundleFactory.create(
      projectExecutor: executor,
      roleGateways: _gateways(calls),
      libraryReuseService: WorkshopLibraryReuseService(
        client: libraryClient,
      ),
    );
    final coordinator = WorkshopProductionTaskCoordinator(bundle: bundle);

    final handle = await coordinator.startAndPrepare(
      title: 'Remote fallback test',
      instruction:
          'Create an Android application that stores data in a local database.',
      requirements: const <String>[
        'Android application',
        'local database persistence',
      ],
      technologies: const <String>['Android'],
    );
    bundle.dashboardController.approveCurrentProject();

    final inference = await coordinator.runPrepared(handle: handle);

    expect(inference.readyForApproval, isTrue);
    expect(libraryClient.loadStateCalls, 1);
    expect(libraryClient.loadPackageCalls, 0);
    expect(
      handle.session.workspace.snapshot
          .containsKey('lib/certified_storage.dart'),
      isFalse,
    );
    expect(workspaceGateway.writeCalls, 0);
    expect(
      calls,
      <AppAiRole>[
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.workshopOrchestrator,
        AppAiRole.architect,
        AppAiRole.engineer,
        AppAiRole.reviewer,
        AppAiRole.reviewer,
      ],
    );
  });
}

WorkshopLibraryRemoteState _certifiedLibraryState() {
  final manifestSha = List<String>.filled(64, 'a').join();
  final treeSha = List<String>.filled(64, 'b').join();
  final packageSha = List<String>.filled(64, 'c').join();
  final snapshotSha = List<String>.filled(64, 'd').join();
  const pin = 'storage.local_db.certified@1.0.0';

  return WorkshopLibraryRemoteState(
    snapshot: WorkshopLibrarySnapshot(
      libraryId: 'ai-orchestrator-module-library',
      catalogVersion: 'test-1',
      snapshotSha256: snapshotSha,
      assets: <WorkshopLibrarySnapshotAsset>[
        WorkshopLibrarySnapshotAsset(
          candidate: WorkshopLibraryCandidate(
            assetId: 'storage.local_db.certified',
            version: '1.0.0',
            capabilities: <String>['storage.local_db'],
            contracts: <String>['storage.local_db.v1'],
            targets: <String>['android'],
            availability: WorkshopLibraryCandidateAvailability.active,
            validationScore: 1,
            resolutionScore: 1,
            integrationEffort: WorkshopLibraryIntegrationEffort.trivial,
            observedSuccessRate: 1,
            evidenceCount: 5,
          ),
          manifestSha256: manifestSha,
          moduleTreeSha256: treeSha,
        ),
      ],
    ),
    packageIndex: <String, WorkshopLibraryPackageIndexEntry>{
      pin: WorkshopLibraryPackageIndexEntry(
        pin: pin,
        path: 'packages/storage.local_db.certified/1.0.0/package.json',
        packageSha256: packageSha,
        moduleTreeSha256: treeSha,
      ),
    },
  );
}

WorkshopReusableModulePackage _certifiedStoragePackage({
  List<WorkshopAssemblyRequirement> requirements =
      const <WorkshopAssemblyRequirement>[],
}) {
  final manifestSha = List<String>.filled(64, 'a').join();
  final treeSha = List<String>.filled(64, 'b').join();

  return WorkshopReusableModulePackage(
    assetId: 'storage.local_db.certified',
    version: '1.0.0',
    capabilities: const <String>['storage.local_db'],
    contracts: const <String>['storage.local_db.v1'],
    files: const <WorkshopReusableModuleFile>[
      WorkshopReusableModuleFile(
        sourcePath: 'lib/certified_storage.dart',
        targetPath: 'lib/certified_storage.dart',
        content: 'class CertifiedStorage {}\n',
      ),
    ],
    requirements: requirements,
    manifestDigest: manifestSha,
    artifactDigest: treeSha,
  );
}

final class _FakeLibraryReadClient implements WorkshopLibraryReadClient {
  _FakeLibraryReadClient({
    required this.state,
    required this.package,
    this.failLoadState = false,
  });

  final WorkshopLibraryRemoteState state;
  final WorkshopReusableModulePackage package;
  final bool failLoadState;
  int loadStateCalls = 0;
  int loadPackageCalls = 0;

  @override
  Future<WorkshopLibraryRemoteState> loadState() async {
    loadStateCalls += 1;
    if (failLoadState) {
      throw StateError('simulated Library outage');
    }
    return state;
  }

  @override
  Future<WorkshopReusableModulePackage> loadPackage({
    required WorkshopLibraryRemoteState state,
    required String pin,
  }) async {
    loadPackageCalls += 1;
    if (pin != package.pin) {
      throw StateError('unexpected Library pin: $pin');
    }
    return package;
  }
}

const String _orchestratorBriefJson =
    '{"objective":"Implement approved app behavior",'
    '"implementationGuidance":"Keep the project in Flutter",'
    '"verificationIdeas":["Verify intended interaction"],'
    '"assumptions":[]}';

const String _planningJson =
    '{"phases":[{"id":"implementation","title":"Implementation",'
    '"description":"Implement and verify the requested change","dependsOn":[]}],'
    '"tasks":[{"id":"initial-implementation","phaseId":"implementation",'
    '"title":"Funzionalità principale","description":"Implement the requested change",'
    '"dependsOn":[],"affectedPaths":["lib/app.dart"],'
    '"validationCriteria":["Requested change is implemented"]},'
    '{"id":"acceptance-verification","phaseId":"implementation",'
    '"title":"Verifica e rifinitura","description":"Verify the requested change",'
    '"dependsOn":["initial-implementation"],'
    '"affectedPaths":["lib/app.dart"],'
    '"validationCriteria":["Requested change is verified"]}]}';

const String _proposalJsonWithDependency =
    '{"summary":"Update app and include dependency",'
    '"explanation":"Integrate certified storage with scoped dependency",'
    '"changes":[{"path":"lib/app.dart","type":"modification","content":"new"},'
    '{"path":"pubspec.yaml","type":"modification",'
    '"content":"name: demo\\ndependencies:\\n  sqflite: ^2.0.0\\n"}],'
    '"validationNotes":[],"warnings":[]}';

const String _proposalJson =
    '{"summary":"Update app","explanation":"Implement requested change",'
    '"changes":[{"path":"lib/app.dart","type":"modification",'
    '"content":"new"}],"validationNotes":[],"warnings":[]}';
const String _approvedReviewJson =
    '{"approved":true,"summary":"Review passed","findings":[],"warnings":[]}';
const String _validValidationJson =
    '{"valid":true,"summary":"Validation passed","checks":["consistent"],'
    '"warnings":[]}';

Map<AppAiRole, WorkshopInferenceGateway> _gateways(List<AppAiRole> calls) =>
    <AppAiRole, WorkshopInferenceGateway>{
      AppAiRole.workshopOrchestrator: _QueueGateway(
        role: AppAiRole.workshopOrchestrator,
        calls: calls,
        results: <WorkshopInferenceResult>[
          _success(_orchestratorBriefJson),
          _success('{}'),
        ],
      ),
      AppAiRole.architect: _QueueGateway(
        role: AppAiRole.architect,
        calls: calls,
        results: <WorkshopInferenceResult>[
          _success(_planningJson),
          _success('{}'),
        ],
      ),
      AppAiRole.engineer: _QueueGateway(
        role: AppAiRole.engineer,
        calls: calls,
        results: <WorkshopInferenceResult>[_success(_proposalJson)],
      ),
      AppAiRole.reviewer: _QueueGateway(
        role: AppAiRole.reviewer,
        calls: calls,
        results: <WorkshopInferenceResult>[
          _success(_approvedReviewJson),
          _success(_validValidationJson),
        ],
      ),
    };

WorkshopInferenceResult _success(String text) => WorkshopInferenceResult(
      text: text,
      terminalState: InferenceTerminalState.success,
    );

final class _QueueGateway extends WorkshopInferenceGateway {
  _QueueGateway({
    required this.role,
    required this.calls,
    required List<WorkshopInferenceResult> results,
  })  : _results = List<WorkshopInferenceResult>.from(results),
        super(provider: _NoopProvider());

  final AppAiRole role;
  final List<AppAiRole> calls;
  final List<WorkshopInferenceResult> _results;
  Map<String, String?>? lastIdentity;
  String? lastPrompt;
  final List<String> prompts = <String>[];

  WorkshopInferenceResult _nextResult(String prompt) {
    calls.add(role);
    lastPrompt = prompt;
    prompts.add(prompt);
    if (_results.isEmpty) {
      throw StateError('No queued result for ${role.id}.');
    }
    return _results.removeAt(0);
  }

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
  }) async =>
      _nextResult(prompt);

  @override
  Future<WorkshopInferenceResult> completeWithIdentity({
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
    String? requestId,
    String? projectId,
    String? taskId,
    String? executionId,
    String? attemptId,
    String? checkpointId,
    CancellationToken? cancellationToken,
  }) async {
    lastIdentity = <String, String?>{
      'requestId': requestId,
      'projectId': projectId,
      'taskId': taskId,
      'executionId': executionId,
      'attemptId': attemptId,
      'checkpointId': checkpointId,
      'sessionId': sessionId,
    };
    return _nextResult(prompt);
  }
}

final class _NoopProvider implements RuntimeInferenceProvider {
  @override
  TokenStream streamInference({
    required InferenceRequest request,
    required CancellationToken cancellationToken,
  }) =>
      const Stream.empty();
}

final class _RecordingWorkspaceGateway implements GitWorkspaceGateway {
  _RecordingWorkspaceGateway({required Map<String, String> files})
      : files = Map<String, String>.from(files);

  final Map<String, String> files;
  int writeCalls = 0;
  int commitCalls = 0;
  int pushCalls = 0;
  int pullRequestCalls = 0;

  @override
  Future<GitWorkspaceInfo> openWorkspace() async => const GitWorkspaceInfo(
        repository: 'test/repository',
        branch: 'main',
      );

  @override
  Future<String?> readFile(String path) async => files[path];

  @override
  Future<bool> fileExists(String path) async => files.containsKey(path);

  @override
  Future<List<String>> listFiles({String? directory}) async =>
      files.keys.toList(growable: false);

  @override
  Future<void> createBranch(String branchName) async {}

  @override
  Future<void> writeFile(
      {required String path, required String content}) async {
    writeCalls += 1;
    files[path] = content;
  }

  @override
  Future<void> deleteFile(String path) async {
    files.remove(path);
  }

  @override
  Future<GitWorkspaceDiff> getDiff() async => const GitWorkspaceDiff(
        files: <GitWorkspaceFileChange>[],
      );

  @override
  Future<String> commit(String message) async {
    commitCalls += 1;
    return 'test-commit-sha';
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
    return 'https://example.invalid/pull/1';
  }
}
