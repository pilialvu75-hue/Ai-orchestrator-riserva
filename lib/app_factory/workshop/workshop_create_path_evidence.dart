import 'package:ai_orchestrator/app_factory/workshop/workshop_contract.dart';

/// Path names in an explicit CREATE instruction or gate feedback are evidence,
/// not an expansion of the task allowlist or proof every allowed file is required.
abstract final class WorkshopCreatePathEvidence {
  static List<String> referencedPaths(WorkshopRequest request, String text) {
    if (request.operation != WorkshopOperation.create) return const <String>[];
    final result = <String>[];
    for (final path in request.targetFiles.toSet()) {
      if (path.isEmpty) continue;
      // Do not match main.dart.bak or a different path with the same suffix.
      final pattern = RegExp(
        r'(^|[^A-Za-z0-9_./\\-])' + RegExp.escape(path) +
            r'($|[^A-Za-z0-9_./\\-]|\.(?=$|\s))',
      );
      if (pattern.hasMatch(text)) result.add(path);
    }
    return result;
  }

  /// A named supporting path plus the authorized Flutter entry point, or
  /// multiple named paths, warrants neutral multi-file instructions. Optional
  /// paths in targetFiles alone must not trigger a mandatory-file instruction.
  static bool hasNamedMultiFileScope(
    WorkshopRequest request, {
    String feedback = '',
  }) {
    if (request.targetFiles.toSet().length < 2) return false;
    final named = referencedPaths(
      request,
      <String>[request.instruction, ...request.constraints, feedback].join(' '),
    );
    return named.length > 1 ||
        (request.targetFiles.contains('lib/main.dart') &&
            named.any((path) => path != 'lib/main.dart'));
  }

  /// Compact evidence survives prose truncation for the small task scope.
  /// Larger scopes continue to have their full targetFiles and owner contract;
  /// do not silently present only a subset as the complete referenced set.
  static List<String> compactGatePaths(WorkshopRequest request, String feedback) {
    final names = referencedPaths(request, feedback);
    if (names.length > 3 ||
        names.fold<int>(0, (total, path) => total + path.length) > 360) {
      return const <String>[];
    }
    return names;
  }
}
