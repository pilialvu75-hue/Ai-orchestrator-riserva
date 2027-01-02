import 'dart:async';
import 'dart:convert';

import 'package:ai_orchestrator/features/module_library/data/module_lab_github_actions_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('dispatches the Researcher workflow on main', () async {
    var dispatched = false;
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        return http.Response(jsonEncode(<String, Object?>{'workflow_runs': <Object?>[
          <String, Object?>{'id': 10, 'status': 'completed', 'conclusion': 'success', 'created_at': '2026-09-28T12:00:00Z'},
        ]}), 200);
      }
      if (request.method == 'POST' && request.url.path.endsWith('/actions/workflows/autonomous-seeding.yml/dispatches')) {
        dispatched = true;
        expect(jsonDecode(request.body), <String, Object?>{'ref': 'main'});
        return http.Response('', 204);
      }
      return http.Response('unexpected', 500);
    });
    final source = ModuleLabGitHubActionsSource(
      client: client,
      accessTokenProvider: () async => 'test-token',
    );
    await source.dispatchResearcher();
    expect(dispatched, isTrue);
  });

  test('refuses a second Researcher run while one is active', () async {
    var posts = 0;
    final client = MockClient((request) async {
      if (request.method == 'POST') posts += 1;
      return http.Response(jsonEncode(<String, Object?>{'workflow_runs': <Object?>[
        <String, Object?>{'id': 11, 'status': 'in_progress', 'conclusion': null, 'created_at': '2026-09-28T12:00:00Z'},
      ]}), 200);
    });
    final source = ModuleLabGitHubActionsSource(
      client: client,
      accessTokenProvider: () async => 'test-token',
    );
    await expectLater(source.dispatchResearcher(), throwsA(isA<StateError>()));
    expect(posts, 0);
  });
  test('times out a stalled Lab status request without spinning forever', () async {
    final client = MockClient((request) async {
      await Completer<void>().future;
      return http.Response('', 200);
    });
    final source = ModuleLabGitHubActionsSource(
      client: client,
      accessTokenProvider: () async => 'test-token',
      requestTimeout: const Duration(milliseconds: 10),
    );
    await expectLater(
      source.latestResearcherRun(),
      throwsA(isA<StateError>().having(
        (error) => error.toString(), 'message', contains('20 secondi'),
      )),
    );
  });

  test('times out a stalled dispatch without falsely reporting success', () async {
    final client = MockClient((request) async {
      if (request.method == 'GET') {
        return http.Response(jsonEncode(<String, Object?>{'workflow_runs': <Object?>[
          <String, Object?>{'id': 10, 'status': 'completed', 'conclusion': 'failure', 'created_at': '2026-09-28T12:00:00Z'},
        ]}), 200);
      }
      await Completer<void>().future;
      return http.Response('', 204);
    });
    final source = ModuleLabGitHubActionsSource(
      client: client,
      accessTokenProvider: () async => 'test-token',
      requestTimeout: const Duration(milliseconds: 10),
    );
    await expectLater(
      source.dispatchResearcher(),
      throwsA(isA<StateError>().having(
        (error) => error.toString(), 'message', contains('Controlla lo stato'),
      )),
    );
  });


  for (final status in [401, 403, 404]) {
    test('denied status $status cannot dispatch and does not expose response body', () async {
      const nonPublic = 'synthetic-response-not-for-ui';
      var writes = 0;
      final source = ModuleLabGitHubActionsSource(
        accessTokenProvider: () async => 'test-token',
        client: MockClient((request) async {
          if (request.method == 'POST') writes++;
          return http.Response(nonPublic, status);
        }),
      );
      await expectLater(source.latestResearcherRun(), throwsA(isA<StateError>()));
      await expectLater(source.dispatchResearcher(), throwsA(
        isA<StateError>().having(
          (error) => error.toString(),
          'safe message',
          allOf(isNot(contains(nonPublic)), isNot(contains('test-token'))),
        ),
      ));
      expect(writes, 0);
    });
  }

  test('true empty 200 is null, malformed first run throws', () async {
    var malformed = false;
    final source = ModuleLabGitHubActionsSource(
      accessTokenProvider: () async => 'test-token',
      client: MockClient((_) async => http.Response(jsonEncode({
        'workflow_runs': malformed ? ['not a run'] : [],
      }), 200)),
    );
    expect(await source.latestResearcherRun(), isNull);
    malformed = true;
    await expectLater(source.latestResearcherRun(), throwsA(isA<FormatException>()));
  });

  test('missing authorization cannot send a request', () async {
    var requests = 0;
    final source = ModuleLabGitHubActionsSource(
      accessTokenProvider: () async => '',
      client: MockClient((_) async {
        requests++;
        return http.Response('', 500);
      }),
    );
    await expectLater(source.dispatchResearcher(), throwsA(isA<StateError>()));
    expect(requests, 0);
  });
}
