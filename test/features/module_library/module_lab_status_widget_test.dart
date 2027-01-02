import 'dart:async';
import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/workshop_library_github_auth.dart';
import 'package:ai_orchestrator/features/module_library/data/module_lab_github_actions_source.dart';
import 'package:ai_orchestrator/features/module_library/data/module_library_status_repository.dart';
import 'package:ai_orchestrator/features/module_library/data/module_research_status_source.dart';
import 'package:ai_orchestrator/features/module_library/presentation/module_library_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MemorySecrets implements WorkshopLibrarySecretStorage {
  String? _value;
  @override
  Future<String?> read(String key) async => _value;
  @override
  Future<void> write(String key, String value) async { _value = value; }
  @override
  Future<void> delete(String key) async { _value = null; }
}

class _NoResearch implements ModuleResearchStatusSource {
  @override
  Future<Map<String, Object?>?> load() async => null;
}

const _secret = 'synthetic-only-token';
const _privateBody = 'synthetic-private-response-must-not-render';
http.Response _json(Object body) => http.Response(jsonEncode(body), 200);
http.Response _runs([List<Object?> runs = const []]) =>
    _json({'workflow_runs': runs});
const _active = {
  'id': 42,
  'status': 'in_progress',
  'conclusion': null,
  'created_at': '2026-10-16T12:36:38Z',
};

Future<void> _openModules(
  WidgetTester tester,
  Future<http.Response> Function(http.Request) labRespond,
) async {
  tester.view.physicalSize = const Size(1000, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final store = WorkshopLibraryGitHubCredentialStore(storage: _MemorySecrets());
  await store.save(const WorkshopGitHubUserCredential(accessToken: _secret));
  final repository = ModuleLibraryStatusRepository(
    credentialStore: store,
    researchSource: _NoResearch(),
    client: MockClient((request) async {
      final path = request.url.path;
      if (path.endsWith('/git/trees/main')) return _json({'tree': []});
      Object body;
      if (path.endsWith('/catalog/needs.json')) {
        body = {'items': []};
      } else if (path.endsWith('/catalog/index.json')) {
        body = {'assets': []};
      } else if (path.endsWith('/packages/development-index.json')) {
        body = {
          'schema': 'aivexus.library.development-qualified-index.v1',
          'production_certified': false,
          'production_approved': false,
          'policy': 'internal-development-only-no-production-or-redistribution',
          'packages': [],
        };
      } else {
        throw StateError('Unexpected mock Library route: $path');
      }
      return _json({'content': base64Encode(utf8.encode(jsonEncode(body)))});
    }),
  );
  final lab = ModuleLabGitHubActionsSource(
    client: MockClient(labRespond),
    accessTokenProvider: () async => _secret,
  );
  await tester.pumpWidget(MaterialApp(
    home: ModuleLibraryPage(repository: repository, labSource: lab),
  ));
  await tester.pumpAndSettle();
}

Future<void> _openLab(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Lab moduli'));
  await tester.pumpAndSettle();
  expect(find.text('Moduli — Lab'), findsOneWidget);
}

void main() {
  for (final status in [401, 403, 404]) {
    testWidgets('Modules summary and Moduli → Lab classify HTTP $status as unreadable',
        (tester) async {
      var reads = 0;
      var writes = 0;
      await _openModules(tester, (request) async {
        if (request.method == 'POST') writes++;
        expect(request.method, 'GET');
        expect(request.url.path, endsWith('/actions/workflows/autonomous-seeding.yml/runs'));
        reads++;
        return http.Response(_privateBody, status);
      });
      expect(reads, 1);
      expect(find.text('Stato Lab non leggibile'), findsOneWidget);
      expect(find.text('Nessun run disponibile'), findsNothing);
      final error = status == 401
          ? 'Autorizzazione GitHub scaduta'
          : 'HTTP $status';
      expect(find.textContaining(error), findsOneWidget);
      expect(find.textContaining(_secret), findsNothing);
      expect(find.textContaining(_privateBody), findsNothing);
      await _openLab(tester);
      expect(reads, 2);
      expect(find.text('Stato Lab non leggibile'), findsOneWidget);
      expect(find.text('Ultimo run: non disponibile'), findsNothing);
      expect(find.textContaining(error), findsOneWidget);
      expect(find.textContaining(_secret), findsNothing);
      expect(find.textContaining(_privateBody), findsNothing);
      expect(writes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('real empty 200 remains distinct in both entrypoints', (tester) async {
    await _openModules(tester, (_) async => _runs());
    expect(find.text('Nessun run disponibile'), findsOneWidget);
    expect(find.text('Stato Lab non leggibile'), findsNothing);
    await _openLab(tester);
    expect(find.text('Ultimo run: non disponibile'), findsOneWidget);
    expect(find.text('Stato Lab non leggibile'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('known active run survives failed refresh, dispatch remains disabled',
      (tester) async {
    var fail = false;
    await _openModules(tester, (request) async {
      expect(request.method, 'GET');
      return fail ? http.Response(_privateBody, 404) : _runs([_active]);
    });
    expect(find.text('Researcher in esecuzione'), findsOneWidget);
    await _openLab(tester);
    expect(find.text('Ultimo run #42: in_progress'), findsOneWidget);
    fail = true;
    await tester.tap(find.byTooltip('Aggiorna'));
    await tester.pumpAndSettle();
    expect(find.text('Ultimo stato noto — Ultimo run #42: in_progress'), findsOneWidget);
    expect(find.textContaining('HTTP 404'), findsOneWidget);
    expect(find.text('Stato Lab non leggibile'), findsNothing);
    final button = tester.widget<FilledButton>(find.ancestor(
      of: find.text('Researcher in esecuzione'),
      matching: find.byWidgetPredicate((widget) => widget is FilledButton),
    ));
    expect(button.onPressed, isNull);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Aggiorna stato Lab'));
    await tester.pumpAndSettle();
    expect(find.text('Ultimo stato noto — Researcher in esecuzione'), findsOneWidget);
    expect(find.textContaining('HTTP 404'), findsOneWidget);
    expect(find.text('Nessun run disponibile'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('malformed first run is not genuine empty', (tester) async {
    await _openModules(tester, (_) async => _runs(['malformed']));
    expect(find.text('Stato Lab non leggibile'), findsOneWidget);
    expect(find.text('Nessun run disponibile'), findsNothing);
    expect(find.textContaining('Run Researcher non valido'), findsOneWidget);
    await _openLab(tester);
    expect(find.text('Stato Lab non leggibile'), findsOneWidget);
    expect(find.text('Ultimo run: non disponibile'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('loading Lab shows progress, not absence', (tester) async {
    var reads = 0;
    final pending = Completer<http.Response>();
    await _openModules(tester, (_) async {
      reads++;
      return reads == 1 ? _runs() : pending.future;
    });
    await tester.tap(find.byTooltip('Lab moduli'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('Ultimo run: non disponibile'), findsNothing);
    pending.complete(_runs());
    await tester.pumpAndSettle();
    expect(find.text('Ultimo run: non disponibile'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
