import 'package:ai_orchestrator/core/tools/search/assistant_public_query_policy.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';

/// Small reviewed source directory, not general discovery or a fact database.
/// Match exact public questions only. Always read the current source, never
/// treat this directory as evidence or transmit a user's query to the site.
abstract final class AssistantOfficialSourceCatalogue {
  static const _office = SearchResult(
    title: 'White House Administration',
    url: 'https://www.whitehouse.gov/Administration/',
    snippet: 'Official source selected; directory entry is not evidence.',
  );
  static const _cli = SearchResult(
    title: 'GitHub CLI official release',
    url: 'https://github.com/cli/cli/releases/latest',
    snippet: 'Official source selected; directory entry is not evidence.',
  );
  static const _officeQuestions = {
    "chi è l'attuale presidente degli stati uniti",
    "chi è il presidente degli stati uniti",
    'qui est le président actuel des états-unis',
    'qui est le président des états-unis',
    'who is the current us president',
    'who is the current president of the united states',
    'who is the president of the united states',
  };
  static const _cliQuestions = {
    "qual è l'ultima versione di github cli",
    "qual è l'ultima versione stabile di github cli",
    'quelle est la dernière version de github cli',
    'what is the latest version of github cli',
    'what is the latest stable version of github cli',
  };

  static SearchResult? match(String question) {
    final admitted = AssistantPublicQueryPolicy.admit(question);
    if (admitted == null) return null;
    final key = admitted
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(RegExp(r'[.!?]+$'), '')
        .replaceAll(RegExp(r' +'), ' ')
        .trim();
    if (_officeQuestions.contains(key)) return _office;
    if (_cliQuestions.contains(key)) return _cli;
    return null;
  }

  /// A safe transport can follow public redirects, but nearby content or a
  /// different destination is not evidence from this reviewed source.
  static bool acceptsDestination(SearchResult selected, String destination) {
    final uri = Uri.tryParse(destination);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort) {
      return false;
    }
    if (selected.url == _office.url) {
      return uri.host == 'www.whitehouse.gov' &&
          (uri.path.toLowerCase() == '/administration/' ||
              uri.path.toLowerCase() == '/administration');
    }
    if (selected.url == _cli.url) {
      return uri.host == 'github.com' &&
          (uri.path == '/cli/cli/releases/latest' ||
              RegExp(r'^/cli/cli/releases/tag/[^/]+$').hasMatch(uri.path));
    }
    return false;
  }
}
