/// Accepts only a repository identifier, never a URL, token or checkout path.
/// The actual privacy check is mandatory in the remote provider before dispatch.
String? normalizeWorkshopBuildRepository(String? input) {
  final value = input?.trim();
  if (value == null ||
      !RegExp(
        r'^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9][A-Za-z0-9._-]{0,99}$',
      ).hasMatch(value)) {
    return null;
  }

  if (value.toLowerCase() == 'pilialvu75-hue/ai-orchestrator-module-library') {
    return null;
  }
  return value;
}
