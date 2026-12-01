import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_audit_intake.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_craft_comparison_runner.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final executable = Platform.environment['CRAFT_NATIVE_CLI'];

  test('published Craft CLI exports and compares genuine evidence',
      () async {
    final cli = executable!;
    final root = await Directory.systemTemp.createTemp('craft-native-acceptance-');
    try {
      final target = File('${root.path}/fixture.txt');
      await target.writeAsString('AIVEXUS owned synthetic acceptance fixture\n');
      final project = '${root.path}/fixture.cany';
      final original = File('${root.path}/original.json');
      final changed = File('${root.path}/changed.json');
      final empty = File('${root.path}/empty.json');

      Future<void> invoke(String command, Map<String, Object> input) async {
        final result = await Process.run(
          cli,
          ['--deep', '--project', project, command, '--json', jsonEncode(input)],
          runInShell: false,
          includeParentEnvironment: false,
          environment: {
            'HOME': root.path,
            'XDG_CONFIG_HOME': '${root.path}/config',
            'PATH': '/usr/bin:/bin',
          },
        ).timeout(const Duration(seconds: 45));
        expect(result.exitCode, 0,
            reason: 'Craft native command $command failed: ${result.stderr}');
      }

      await invoke('core-target-triage', {'path': target.path});
      await invoke('core-evidence-export', {'path': original.path});
      final bytes = await original.readAsBytes();
      final summary = WorkshopCraftAuditIntake.inspect(bytes);
      expect(summary.total, greaterThan(0));
      expect(summary.canCertifyBuild, isFalse);

      final identical = await runCraftComparison(
        executable: cli, olderPath: original.path, newerPath: original.path,
      );
      expect(identical.unchanged, summary.total);
      expect(identical.integrityFailures, 0);
      expect(identical.changed, 0);

      final data = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      final records = data['records'] as List;
      (records.first as Map)['result'] = {'tampered_fixture': true};
      await changed.writeAsString(jsonEncode(data));
      final tampered = await runCraftComparison(
        executable: cli, olderPath: original.path, newerPath: changed.path,
      );
      expect(tampered.tampered, 1);
      expect(tampered.integrityFailures, 1);
      expect(tampered.changed, 1);
      expect(tampered.canCertifyBuild, isFalse);

      data['records'] = [];
      await empty.writeAsString(jsonEncode(data));
      final added = await runCraftComparison(
        executable: cli, olderPath: empty.path, newerPath: original.path,
      );
      expect(added.added, summary.total);
      expect(added.integrityFailures, 0);
      expect(added.removed, 0);
    } finally {
      await root.delete(recursive: true);
    }
  }, skip: executable == null ? 'Requires explicit verified Craft CLI' : false,
      timeout: const Timeout(Duration(minutes: 4)));
}
