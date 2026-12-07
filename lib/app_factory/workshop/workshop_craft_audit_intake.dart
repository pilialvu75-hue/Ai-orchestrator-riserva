import 'dart:convert';

/// Read-only intake of Craft Anything v1 evidence exports.
/// Source format: storyteller upstream crates/engine/src/tools/session_tools.rs.
/// This is metadata inspection, NOT verification of upstream record hashes.
/// No raw target content, prompts, paths or model instructions are retained.
final class WorkshopCraftAuditIntake {
  const WorkshopCraftAuditIntake._();

  static const int maxBytes = 2 * 1024 * 1024;
  static const int maxRecords = 2000;
  static final _idPattern = RegExp(r'^ev_[a-f0-9]{64}$');

  static WorkshopCraftAuditSummary inspect(List<int> bytes) {
    if (bytes.length > maxBytes) {
      throw const FormatException('Audit export exceeds size limit.');
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'craft-anything-evidence-bundle' ||
        decoded['version'] is! int ||
        decoded['version'] != 1) {
      throw const FormatException('Unsupported audit export format.');
    }
    final records = decoded['records'];
    final unknowns = decoded['unknowns'];
    if (records is! List ||
        unknowns is! List ||
        records.length > maxRecords ||
        unknowns.length > maxRecords) {
      throw const FormatException('Invalid audit export collection.');
    }
    final ids = <String>{};
    var observed = 0;
    var derived = 0;
    var inferred = 0;
    var incomplete = 0;
    var limited = 0;
    for (final record in records) {
      if (record is! Map<String, dynamic>) {
        throw const FormatException('Invalid audit evidence record.');
      }
      final id = record['id'];
      final coverage = record['coverage'];
      final limitations = record['limitations'];
      final confidence = record['confidence'];
      if (id is! String ||
          id.length != 67 ||
          !_idPattern.hasMatch(id) ||
          !ids.add(id) ||
          coverage is! Map<String, dynamic> ||
          limitations is! List) {
        throw const FormatException('Invalid or duplicate evidence metadata.');
      }
      switch (confidence) {
        case 'observed':
          observed++;
          break;
        case 'derived':
          derived++;
          break;
        case 'inferred':
          inferred++;
          break;
        default:
          throw const FormatException('Unknown evidence confidence.');
      }
      switch (coverage['status']) {
        case 'complete':
          break;
        case 'partial':
        case 'unknown':
          incomplete++;
          break;
        default:
          throw const FormatException('Unknown evidence coverage.');
      }
      if (limitations.isNotEmpty) limited++;
    }
    return WorkshopCraftAuditSummary(
      observed: observed,
      derived: derived,
      inferred: inferred,
      incomplete: incomplete,
      limited: limited,
      unknowns: unknowns.length,
    );
  }
}

/// Counts of external claims, not trusted findings or proof of a passed audit.
final class WorkshopCraftAuditSummary {
  const WorkshopCraftAuditSummary({
    required this.observed,
    required this.derived,
    required this.inferred,
    required this.incomplete,
    required this.limited,
    required this.unknowns,
  });

  final int observed;
  final int derived;
  final int inferred;
  final int incomplete;
  final int limited;
  final int unknowns;

  int get total => observed + derived + inferred;

  /// Imported metadata alone can never certify a build or authorize a repair.
  bool get canCertifyBuild => false;
}
