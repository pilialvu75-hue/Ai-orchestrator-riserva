import 'dart:convert';

enum CopilotOfficialCapability {
  unavailable,
  unsupportedPlatform,
  accountNotConfirmed,
  modelUnavailable,
  modelAvailable,
  inconclusive,
}

/// Read-only comparison output. A catalog match is not a successful reply.
///
/// The verified runner returns only the bounded stdout of the pinned SDK
/// comparator. Do not bind arbitrary local command output to this port.
class CopilotOfficialCapabilityProbe {
  const CopilotOfficialCapabilityProbe({
    required this.isWindows,
    this.readVerifiedComparatorOutput,
  });

  final bool isWindows;
  final Future<List<int>> Function()? readVerifiedComparatorOutput;

  /// #1475 checks exactly this model; never imply other models were checked.
  static const comparatorModel = 'gpt-6.2-sol';

  Future<CopilotOfficialCapability> checkModel(String? configuredModel) async {
    if (!isWindows) return CopilotOfficialCapability.unsupportedPlatform;
    final run = readVerifiedComparatorOutput;
    if (run == null) return CopilotOfficialCapability.unavailable;
    if (configuredModel?.trim() != comparatorModel) {
      return CopilotOfficialCapability.inconclusive;
    }

    try {
      final stdout = await run();
      if (stdout.isEmpty || stdout.length > 512) {
        return CopilotOfficialCapability.inconclusive;
      }
      final result = jsonDecode(utf8.decode(stdout));
      if (result is! Map<String, dynamic>) {
        return CopilotOfficialCapability.inconclusive;
      }
      if (result.length == 1) {
        return switch (result['status']) {
          'not_authenticated' => CopilotOfficialCapability.accountNotConfirmed,
          'pinned_sdk_unavailable' => CopilotOfficialCapability.unavailable,
          _ => CopilotOfficialCapability.inconclusive,
        };
      }
      if (result.length == 2 && result['status'] == 'catalog_received') {
        return switch (result['requestedModelAvailable']) {
          true => CopilotOfficialCapability.modelAvailable,
          false => CopilotOfficialCapability.modelUnavailable,
          _ => CopilotOfficialCapability.inconclusive,
        };
      }
    } on Exception {
      // Do not surface process errors, account details, or raw output.
    }

    return CopilotOfficialCapability.inconclusive;
  }
}
