import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/features/module_library/data/module_library_build_repository.dart';

void check(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

class FakeLocal implements WorkshopBuildProvider {
  int probes = 0;
  bool available = false;

  @override
  WorkshopBuildExecutionMode get executionMode =>
      WorkshopBuildExecutionMode.offlineLocal;

  @override
  Future<WorkshopToolchainInfo> inspectToolchain(
    WorkshopBuildTarget target,
  ) async {
    probes++;
    return WorkshopToolchainInfo(
      target: target,
      status: available
          ? WorkshopToolchainStatus.available
          : WorkshopToolchainStatus.incomplete,
      executionMode: executionMode,
      message: 'Missing Visual Studio C++ tools',
      missingComponents: const ['visual_studio_cpp'],
    );
  }

  @override
  Future<WorkshopBuildResult> build(WorkshopBuildRequest request) async =>
      WorkshopBuildResult(
        requestId: request.id,
        target: request.target,
        status: WorkshopBuildStatus.succeeded,
        startedAt: DateTime.utc(2026),
        finishedAt: DateTime.utc(2026),
        message: 'local build selected',
      );

  @override
  Future<void> cancel(String requestId) async {}
}

Future<void> main() async {
  check(
    normalizeWorkshopBuildRepository(' owner/cantiere-build ') ==
        'owner/cantiere-build',
    'ordinary repo was rejected',
  );
  for (final value in [
    '',
    'https://github.com/owner/repo',
    'owner/../tmp',
    'owner/repo?foo',
    'PILIALVU75-HUE/AI-ORCHESTRATOR-MODULE-LIBRARY',
  ]) {
    check(normalizeWorkshopBuildRepository(value) == null, 'accepted $value');
  }
  final local = FakeLocal();
  final lab = WorkshopBuildLab(
    providers: [
      const UnavailableWorkshopBuildProvider(
        mode: WorkshopBuildExecutionMode.remote,
        detail: 'Configure a private Android repository',
      ),
      local,
    ],
  );
  const windows = WorkshopBuildRequest(
    id: 'win',
    projectId: 'counter',
    projectPath: '.',
    target: WorkshopBuildTarget.windows,
  );
  const android = WorkshopBuildRequest(
    id: 'android',
    projectId: 'counter',
    projectPath: '.',
    target: WorkshopBuildTarget.android,
  );
  final w = await lab.build(windows);
  check(w.message == 'Missing Visual Studio C++ tools', 'Windows blocker lost');
  check(w.errors.contains('visual_studio_cpp'), 'Windows diagnostic code lost');
  check(local.probes == 1, 'duplicate inspection');
  final a = await lab.build(android);
  check(
    a.message == 'Configure a private Android repository',
    'remote blocker lost',
  );
  local.available = true;
  check((await lab.build(windows)).succeeded, 'local fallback broken');
  check((await lab.build(android)).succeeded, 'Android local fallback broken');
  await lab.dispose();
  stdout.writeln(
    'PASS: repository validation, Windows reason, Android reason, fallback',
  );
}
