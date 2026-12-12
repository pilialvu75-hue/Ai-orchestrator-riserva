/// Failures while resolving build tooling aren't repairable by editing app code.
enum WorkshopBuildEnvironmentFailure {
  cachedDependencyMissing(
    'local_build_offline_dependency_missing',
    'Dipendenze non presenti in cache. Preparale con la rete una volta, '
        'poi ripeti la compilazione offline: il progetto è stato conservato.',
  ),
  dependencyRateLimited(
    'local_build_dependency_rate_limited',
    'Il repository delle dipendenze sta limitando le richieste. '
        'Riprova più tardi senza rigenerare il progetto.',
  ),
  dependencyNetworkUnavailable(
    'local_build_dependency_network_unavailable',
    'La compilazione non trova le dipendenze e il repository '
        'non è raggiungibile. Il progetto è stato conservato.',
  );

  const WorkshopBuildEnvironmentFailure(this.code, this.message);
  final String code;
  final String message;
}

WorkshopBuildEnvironmentFailure? classifyLocalBuildEnvironmentFailure({
  required String step,
  required String output,
}) {
  if (step != 'build' && step != 'pub_get_offline') return null;
  final text = output.toLowerCase();
  final resolutionFailure = text.contains('could not resolve') ||
      text.contains('could not get resource') ||
      text.contains('could not download') ||
      text.contains('failed to fetch');
  final missingInCache = text.contains('not in cache') ||
      RegExp(r'could not find package [^\r\n]+ in cache').hasMatch(text) ||
      text.contains('no cached version') ||
      text.contains('no cached artifact') ||
      text.contains('not available in offline mode');
  if (missingInCache &&
      (step == 'pub_get_offline' ||
          resolutionFailure ||
          text.contains('offline mode'))) {
    return WorkshopBuildEnvironmentFailure.cachedDependencyMissing;
  }
  if (!resolutionFailure) return null;
  if (text.contains('status code 429') ||
      text.contains('429 too many requests')) {
    return WorkshopBuildEnvironmentFailure.dependencyRateLimited;
  }
  if (text.contains('unknownhostexception') ||
      text.contains('could not resolve host') ||
      text.contains('network is unreachable') ||
      text.contains('no route to host')) {
    return WorkshopBuildEnvironmentFailure.dependencyNetworkUnavailable;
  }
  return null;
}
