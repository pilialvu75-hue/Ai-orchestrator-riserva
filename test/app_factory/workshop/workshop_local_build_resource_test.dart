import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/workshop_build_lab.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_build_repair.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_local_build_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('large real process output keeps the final diagnostic within budget',
      () async {
    final root = await Directory.systemTemp.createTemp('workshop-log-limit-');
    final tool = File('${root.path}/fake_flutter.sh');
    await tool.writeAsString(
      '#!/bin/sh\n'
      'if [ "\$1" = "--version" ]; then\n'
      '  echo \'{"frameworkVersion":"3.47.5"}\'\n'
      '  exit 0\n'
      'fi\n'
      'printf "FIRST_DIAGNOSTIC\\n" >&2\n'
      'i=0\n'
      'while [ "\$i" -lt 2000 ]; do\n'
      '  printf "abcdefghijklmnopqrstuvwxyz0123456789\\n" >&2\n'
      '  i=\$((i+1))\n'
      'done\n'
      'printf "FINAL_DIAGNOSTIC\\n" >&2\n'
      'exit 7\n',
    );
    expect((await Process.run('chmod', ['+x', tool.path])).exitCode, 0);
    final provider = WorkshopLocalBuildProvider(
      configuration: WorkshopLocalBuildConfiguration(
        flutterExecutable: tool.path,
        maxOutputCharacters: 1024,
        timeout: const Duration(seconds: 5),
      ),
    );
    try {
      final result = await provider.build(WorkshopBuildRequest(
        id: 'large-log',
        projectId: 'test',
        projectPath: root.path,
        target: WorkshopBuildTarget.android,
      ));
      expect(result.exitCode, 7);
      expect(result.errors, contains('local_pub_get_offline_failed'));
      expect(result.stderr, contains('FIRST_DIAGNOSTIC'));
      expect(result.stderr, contains('FINAL_DIAGNOSTIC'));
      expect(result.stderr, contains('output characters omitted'));
      expect(result.stderr.length, lessThan(1200));
    } finally {
      await provider.dispose();
      await root.delete(recursive: true);
    }
  }, skip: Platform.isWindows ? 'POSIX subprocess fixture' : false);

  test('a real analyzer timeout cannot trigger AI source repair', () async {
    final root = await Directory.systemTemp.createTemp('workshop-timeout-');
    final tool = File('${root.path}/fake_flutter.sh');
    await tool.writeAsString(
      '#!/bin/sh\n'
      'if [ "\$1" = "--version" ]; then\n'
      '  echo \'{"frameworkVersion":"3.47.5"}\'\n'
      '  exit 0\n'
      'fi\n'
      'if [ "\$1" = "analyze" ]; then\n'
      '  while :; do :; done\n'
      'fi\n'
      'exit 0\n',
    );
    expect((await Process.run('chmod', ['+x', tool.path])).exitCode, 0);
    final provider = WorkshopLocalBuildProvider(
      configuration: WorkshopLocalBuildConfiguration(
        flutterExecutable: tool.path,
        timeout: const Duration(seconds: 1),
      ),
    );
    try {
      final result = await provider.build(WorkshopBuildRequest(
        id: 'timeout',
        projectId: 'test',
        projectPath: root.path,
        target: WorkshopBuildTarget.android,
        runFormatter: false,
        runTests: false,
      )).timeout(const Duration(seconds: 8));
      expect(result.status, WorkshopBuildStatus.failed);
      expect(result.errors, ['local_process_timeout']);
      expect(result.analysisPassed, isFalse);
      expect(const WorkshopBuildRepairPlanner().assess(result).isRepairable,
          isFalse);
      expect(result.stderr, contains('timed out'));
    } finally {
      await provider.dispose();
      await root.delete(recursive: true);
    }
  }, skip: Platform.isWindows ? 'POSIX subprocess fixture' : false);
}
