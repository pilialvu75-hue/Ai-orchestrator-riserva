import 'dart:convert';

/// Direct adapter to Craft Anything's existing core_evidence_exports_compare
/// operation. The engine is not copied into AIVEXUS. No raw target text is
/// exposed to the caller or to model prompts.
final class WorkshopCraftComparison {
  const WorkshopCraftComparison({
    required this.older,
    required this.newer,
    required this.added,
    required this.removed,
    required this.changed,
    required this.unchanged,
    required this.tampered,
    required this.integrityFailures,
  });

  final int older;
  final int newer;
  final int added;
  final int removed;
  final int changed;
  final int unchanged;
  final int tampered;
  final int integrityFailures;

  static List<String> arguments(String olderPath, String newerPath) => [
        '--deep',
        'core-evidence-exports-compare',
        '--json',
        jsonEncode({
          'older_bundle': olderPath,
          'newer_bundle': newerPath,
          'keep_pairs': false,
        }),
      ];

  static WorkshopCraftComparison parse(List<int> output) {
    final decoded = jsonDecode(utf8.decode(output));
    if (decoded is! Map ||
        decoded['operation'] != 'core_evidence_exports_compare' ||
        decoded['result'] is! Map) {
      throw const FormatException('Unexpected Craft comparison response.');
    }
    final result = decoded['result'] as Map;
    final counts = result['counts'];
    final integrity = result['integrity'];
    if (counts is! Map || integrity is! Map || integrity['failing'] is! List) {
      throw const FormatException('Incomplete Craft comparison response.');
    }
    int count(String key) {
      final value = counts[key];
      if (value is! int || value < 0 || value > 4000) {
        throw const FormatException('Invalid Craft comparison count.');
      }
      return value;
    }

    final summary = WorkshopCraftComparison(
      older: count('left'),
      newer: count('right'),
      added: count('added'),
      removed: count('removed'),
      changed: count('changed'),
      unchanged: count('unchanged'),
      tampered: count('tampered'),
      integrityFailures: (integrity['failing'] as List).length,
    );
    if (summary.older > 2000 ||
        summary.newer > 2000 ||
        summary.older != summary.removed + summary.changed + summary.unchanged ||
        summary.newer != summary.added + summary.changed + summary.unchanged ||
        summary.tampered > summary.integrityFailures ||
        summary.integrityFailures > summary.older + summary.newer) {
      throw const FormatException('Inconsistent Craft comparison response.');
    }
    return summary;
  }

  /// Even matching, hash-consistent records do not establish functional parity.
  bool get canCertifyBuild => false;
}
