import 'package:ai_orchestrator/app_factory/workshop/workshop_build_environment_failure.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_repair.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Maven throttling does not spend model resources rewriting the app', () {
    final failure = classifyLocalBuildEnvironmentFailure(
      step: 'build',
      output: 'Could not resolve org.jetbrains.kotlin:kotlin-stdlib:2.2.21. '
          "Could not GET 'https://repo.maven.apache.org/example.pom'. "
          'Received status code 429 from server: Too Many Requests',
    );
    expect(failure, WorkshopBuildEnvironmentFailure.dependencyRateLimited);
    final now = DateTime.utc(2026);
    final result = WorkshopBuildResult(
      requestId: 'rate-limit',
      target: WorkshopBuildTarget.android,
      status: WorkshopBuildStatus.failed,
      startedAt: now,
      finishedAt: now,
      errors: [failure!.code],
    );
    expect(
        const WorkshopBuildRepairPlanner().assess(result).isRepairable, false);
  });

  test('reports missing offline cache and unreachable dependency repository',
      () {
    expect(
      classifyLocalBuildEnvironmentFailure(
        step: 'pub_get_offline',
        output:
            'could not find package cantiere_fixture_uncached_package in cache), version solving failed',
      ),
      WorkshopBuildEnvironmentFailure.cachedDependencyMissing,
    );
    expect(
      classifyLocalBuildEnvironmentFailure(
        step: 'build',
        output: 'Could not get resource. java.net.UnknownHostException',
      ),
      WorkshopBuildEnvironmentFailure.dependencyNetworkUnavailable,
    );
  });

  test('does not reclassify source or tester failures', () {
    expect(
      classifyLocalBuildEnvironmentFailure(
        step: 'build',
        output: 'lib/main.dart: Error: The getter is not defined',
      ),
      isNull,
    );
    expect(
      classifyLocalBuildEnvironmentFailure(
        step: 'test',
        output: 'Could not resolve text with status code 429',
      ),
      isNull,
    );
  });
}
