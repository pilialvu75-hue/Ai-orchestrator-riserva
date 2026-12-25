import 'dart:io';
import 'package:ai_orchestrator/app_factory/workshop/workshop_local_toolchain_bridge.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('small streamed outputs stay exactly unchanged', () {
    final capture = WorkshopBoundedToolchainCapture(128)
      ..add('first line\n')
      ..add('second line 😀\n');
    expect(capture.text, 'first line\nsecond line 😀\n');
    expect(capture.truncated, isFalse);
  });

  test('long logs retain the first and final errors with exact budget', () {
    const limit = 512;
    final capture = WorkshopBoundedToolchainCapture(limit)
      ..add('BEGIN TOOL\n');
    // 10 MiB of noisy tool output, delivered as a stream, not one result.
    final chunk = List.filled(1024, 'x').join();
    for (var i = 0; i < 10 * 1024; i++) {
      capture.add(chunk);
      expect(capture.retainedCodeUnits, lessThanOrEqualTo(768));
    }
    capture.add('\nFINAL compiler error\n');
    final result = capture.text;
    expect(capture.truncated, isTrue);
    expect(result.length, lessThanOrEqualTo(limit));
    expect(result, startsWith('BEGIN TOOL'));
    expect(result, endsWith('FINAL compiler error\n'));
    final marker = RegExp(r'\n\[\.\.\. (\d+) output characters omitted \.\.\.\]\n')
        .firstMatch(result)!;
    final omitted = int.parse(marker.group(1)!);
    expect(omitted + result.length - marker.group(0)!.length,
        'BEGIN TOOL\n'.length + chunk.length * 10 * 1024 + '\nFINAL compiler error\n'.length);
  });

  test('truncation does not split UTF-16 surrogate pairs or overflow tiny caps', () {
    final input = List.filled(100, '😀').join();
    for (var limit = 0; limit <= 100; limit++) {
      final capture = WorkshopBoundedToolchainCapture(limit)
        ..add(input.substring(0, 101))
        ..add(input.substring(101));
      expect(capture.text.length, lessThanOrEqualTo(limit));
      expect(capture.text.runes, isNot(contains(0xfffd)));
    }
  });

  test('real allowed analyzer returns both ends and a nonzero exit', () async {
    final directory = await Directory.systemTemp.createTemp('workshop-capture');
    try {
      final file = File('${directory.path}/sample.dart');
      final source = StringBuffer('void main() {\n')
        ..writeln('  missingFirstSymbol;');
      for (var i = 0; i < 100; i++) {
        source.writeln('  missingIntermediateSymbol$i;');
      }
      source.writeln('  missingFinalSymbol;\n}');
      await file.writeAsString(source.toString());
      final bridge = WorkshopLocalToolchainBridge(
        config: const WorkshopLocalToolchainConfig(
          maxOutputCharacters: 512, defaultTimeout: Duration(seconds: 45),
        ),
      );
      final result = await bridge.execute(
        command: WorkshopLocalToolchainCommand.dartAnalyze,
        workingDirectory: directory.path,
        extraArguments: const ['--format=machine'],
      );
      expect(result.exitCode, isNot(0));
      expect(result.timedOut, isFalse);
      final output = [result.stdout, result.stderr].join('\n');
      expect(output, contains('missingFirstSymbol'));
      expect(output, contains('missingFinalSymbol'));
      expect(output, contains('output characters omitted'));
      expect(result.stdout.length, lessThanOrEqualTo(512));
      expect(result.stderr.length, lessThanOrEqualTo(512));
      expect(result.metadata['stdoutTruncated'] == true ||
          result.metadata['stderrTruncated'] == true, isTrue);
    } finally { await directory.delete(recursive: true); }
  }, skip: Platform.isWindows, timeout: const Timeout(Duration(minutes: 1)));
}
