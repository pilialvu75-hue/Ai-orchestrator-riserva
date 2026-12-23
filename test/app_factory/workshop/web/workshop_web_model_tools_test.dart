import 'dart:convert';
import 'dart:io';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_broker.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_self_test.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_models.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_tools_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Model catalogue contains only sanitized server-owned route aliases',
      () async {
    var requests = 0;
    final catalog = await WorkshopWebModelCatalogueClient(
      baseUri: Uri.parse('https://example.invalid/'),
      client: MockClient((req) async {
        requests++;
        expect(req.method, 'GET');
        expect(req.url.path, '/api/cantiere/models');
        expect(req.headers.containsKey('Authorization'), isFalse);
        return http.Response(jsonEncode(<String, Object>{
          'version': 1,
          'capability': 'orchestration',
          'configStatus': 'configured',
          'models': <Map<String, Object>>[
            <String, Object>{
              'routeId': 'safe-nim',
              'model': 'nemotron-example',
              'provider': 'NVIDIA NIM',
              'bindingPresent': true,
              'testApproved': true,
              'selectable': true,
            },
            <String, Object>{
              'routeId': 'not-free',
              'model': 'another-example',
              'provider': 'Altro provider',
              'bindingPresent': true,
              'testApproved': false,
              'selectable': true, // malicious response must be rejected
            },
          ],
        }), 200);
      }),
    ).load();
    expect(requests, 1);
    expect(catalog.models, hasLength(2));
    expect(catalog.models.first.selectable, isTrue);
    expect(catalog.models.last.selectable, isFalse);
    expect(catalog.hasTestRoutes, isTrue);
  });

  test('New catalogue rows are retained and prototype-only flag is parsed',
      () async {
    final catalog = await WorkshopWebModelCatalogueClient(
      baseUri: Uri.parse('https://example.invalid/'),
      client: MockClient((req) async => http.Response(jsonEncode({
        'version': 1,
        'capability': 'orchestration',
        'configStatus': 'configured',
        'models': [
          for (var i = 0; i < 20; i++)
            {
              'routeId': 'route-$i', 'model': 'example-$i',
              'provider': 'Example', 'bindingPresent': true,
              'testApproved': true, 'selectable': true,
            },
          {
            'routeId': 'kimi-k31-pro-nvidia-probe',
            'model': 'moonshotai/kimi-k3.1-pro', 'provider': 'NVIDIA NIM',
            'bindingPresent': true, 'testApproved': true, 'selectable': true,
            'manualOnly': true, 'prototypeOnly': true,
          },
        ],
      }), 200)),
    ).load();
    expect(catalog.models, hasLength(21));
    expect(catalog.models.last.prototypeOnly, isTrue);
    expect(catalog.models.last.manualOnly, isTrue);
    expect(catalog.models.first.prototypeOnly, isFalse);
  });

  test('Manual Web model choice persists but disabled choices fail closed',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final preference = WorkshopWebModelPreference(preferences: prefs);
    const allowed = WorkshopWebModelRoute(
      routeId: 'safe-nim', model: 'example', provider: 'NVIDIA NIM',
      bindingPresent: true, testApproved: true, selectable: true,
    );
    const denied = WorkshopWebModelRoute(
      routeId: 'paid', model: 'example', provider: 'Altro provider',
      bindingPresent: true, testApproved: false, selectable: false,
    );
    await preference.select(denied);
    expect(preference.automatic, isTrue);
    await preference.select(allowed);
    expect(preference.routeId, 'safe-nim');
    expect(prefs.getString(WorkshopWebModelPreference.storageKey), 'safe-nim');
    await preference.reconcile(const WorkshopWebModelCatalogue(
      configStatus: 'configured', models: <WorkshopWebModelRoute>[],
    ));
    expect(preference.automatic, isTrue);
    expect(prefs.getString(WorkshopWebModelPreference.storageKey), isNull);
  });


  test('Prototype routes cannot become or remain the ordinary preference',
      () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final preference = WorkshopWebModelPreference(preferences: prefs);
    const ordinary = WorkshopWebModelRoute(
      routeId: 'safe-nim', model: 'example', provider: 'NVIDIA NIM',
      bindingPresent: true, testApproved: true, selectable: true,
    );
    const prototype = WorkshopWebModelRoute(
      routeId: 'kimi-k31-pro-nvidia-probe', model: 'test-example',
      provider: 'NVIDIA NIM', bindingPresent: true, testApproved: true,
      selectable: true, manualOnly: true, prototypeOnly: true,
    );
    final catalogue = WorkshopWebModelCatalogue(
      configStatus: 'configured', models: const [ordinary, prototype],
    );
    await preference.select(ordinary);
    await preference.select(prototype);
    expect(preference.routeId, ordinary.routeId);
    expect(prefs.getString(WorkshopWebModelPreference.storageKey),
        ordinary.routeId);
    await preference.reconcile(catalogue);
    expect(preference.routeId, ordinary.routeId);

    // Repair a diagnostic alias saved by an earlier client.
    await prefs.setString(WorkshopWebModelPreference.storageKey,
        prototype.routeId);
    final restored = await WorkshopWebModelPreference.open();
    await restored.reconcile(catalogue);
    expect(restored.automatic, isTrue);
    expect(prefs.getString(WorkshopWebModelPreference.storageKey), isNull);
  });

  testWidgets('Self-Test selects a prototype separately from chat and builder',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = await SharedPreferences.getInstance();
    final preference = WorkshopWebModelPreference(preferences: prefs);
    const ordinary = WorkshopWebModelRoute(
      routeId: 'safe-nim', model: 'example', provider: 'NVIDIA NIM',
      bindingPresent: true, testApproved: true, selectable: true,
    );
    await preference.select(ordinary);
    const prototypeId = 'kimi-k31-pro-nvidia-probe';
    final requests = <Map<String, dynamic>>[];
    final catalogueClient = WorkshopWebModelCatalogueClient(
      baseUri: Uri.parse('https://example.invalid/'),
      client: MockClient((req) async => http.Response(jsonEncode({
        'version': 1,
        'capability': 'orchestration',
        'configStatus': 'configured',
        'models': [
          {
            'routeId': ordinary.routeId, 'model': ordinary.model,
            'provider': ordinary.provider, 'bindingPresent': true,
            'testApproved': true, 'selectable': true,
          },
          {
            'routeId': prototypeId,
            'model': 'prototype-example', 'provider': 'NVIDIA NIM',
            'bindingPresent': true, 'testApproved': true, 'selectable': true,
            'manualOnly': true, 'prototypeOnly': true,
          },
          {
            'routeId': 'prototype-disabled',
            'model': 'disabled-example', 'provider': 'NVIDIA NIM',
            'bindingPresent': true, 'testApproved': false, 'selectable': false,
            'manualOnly': true, 'prototypeOnly': true,
          },
        ],
      }), 200)),
    );
    final testClient = WorkshopWebCloudSelfTestClient(
      baseUri: Uri.parse('https://example.invalid/'),
      client: MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        requests.add(body);
        return http.Response(jsonEncode({
          'version': 1,
          'text': WorkshopWebCloudSelfTestClient.expectedMarker,
          'model': 'configured', 'reportedModel': 'upstream',
          'provider': 'NVIDIA NIM', 'routeId': body['routeId'],
        }), 200);
      }),
    );
    await tester.pumpWidget(MaterialApp(home: WorkshopWebCloudToolsPage(
      initialTab: 1,
      language: WorkshopWebLanguage(),
      preference: preference,
      cloudHealth: Future.value(const WorkshopWebCloudBrokerHealth(
        capabilities: <WorkshopWebCloudCapability>{},
      )),
      catalogueClient: catalogueClient,
      selfTestClient: testClient,
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('web_model_safe-nim')), findsOneWidget);
    expect(find.byKey(const Key('web_model_kimi-k31-pro-nvidia-probe')),
        findsNothing);

    await tester.tap(find.widgetWithText(Tab, 'Self-Test'));
    await tester.pumpAndSettle();
    final choice = find.byKey(const Key('web_self_test_route_kimi-k31-pro-nvidia-probe'));
    expect(choice, findsOneWidget);
    expect(tester.widget<ListTile>(find.byKey(
      const Key('web_self_test_route_prototype-disabled'))).enabled, isFalse);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    final run = find.byKey(const Key('web_run_cloud_self_test'));
    await tester.ensureVisible(run);
    await tester.tap(run);
    await tester.pumpAndSettle();
    expect(requests, hasLength(1));
    expect(requests.single['selfTest'], isTrue);
    expect(requests.single['routeId'], prototypeId);
    expect(requests.single.containsKey('messages'), isFalse);
    expect(preference.routeId, ordinary.routeId);
    expect(prefs.getString(WorkshopWebModelPreference.storageKey),
        ordinary.routeId);

    final defaultRoute = find.byKey(const Key('web_self_test_default'));
    await tester.ensureVisible(defaultRoute);
    await tester.tap(defaultRoute);
    await tester.pumpAndSettle();
    await tester.ensureVisible(run);
    await tester.tap(run);
    await tester.pumpAndSettle();
    expect(requests, hasLength(2));
    expect(requests.last['routeId'], ordinary.routeId);
    expect(preference.routeId, ordinary.routeId);
  });

  test('Manual orchestration request sends route alias only', () async {
    Map<String, dynamic>? sent;
    final provider = WorkshopWebCloudRuntimeProvider(
      capability: WorkshopWebCloudCapability.orchestration,
      selectedRouteId: () => 'safe-nim',
      baseUri: Uri.parse('https://example.invalid/'),
      client: MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(<String, Object>{
          'version': 1, 'text': 'PROPOSAL: Tested',
          'model': 'server-model', 'routeId': 'safe-nim',
          'tokensGenerated': 3,
        }), 200);
      }),
    );
    final result = await provider.streamInference(
      request: const InferenceRequest(
        sessionId: 'web-model-test', prompt: 'Synthetic test',
      ),
      cancellationToken: CancellationToken(),
    ).toList();
    expect(result.single.isFinal, isTrue);
    expect(sent!['routeId'], 'safe-nim');
    expect(sent!.containsKey('model'), isFalse);
    expect(sent!.containsKey('apiKey'), isFalse);
    expect(sent!.containsKey('endpoint'), isFalse);
  });

  test('Self-Test can target only a route alias, not an arbitrary endpoint',
      () async {
    Map<String, dynamic>? sent;
    final client = WorkshopWebCloudSelfTestClient(
      baseUri: Uri.parse('https://example.invalid/'),
      client: MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response(jsonEncode(<String, Object>{
          'version': 1,
          'text': WorkshopWebCloudSelfTestClient.expectedMarker,
          'model': 'configured-model',
          'reportedModel': 'upstream-model',
          'provider': 'NVIDIA NIM',
          'routeId': 'safe-nim',
        }), 200);
      }),
    );
    final result = await client.run(selectedRouteId: 'safe-nim');
    expect(result.passed, isTrue);
    expect(sent!['routeId'], 'safe-nim');
    expect(sent!.containsKey('endpoint'), isFalse);
  });

  test('Server protects the manual route from unapproved and paid fallbacks',
      () {
    final source = File('functions/api/cantiere/inference.js').readAsStringSync();
    final catalogue = File('functions/api/cantiere/models.js').readAsStringSync();
    expect(source, contains("return error('route_not_authorized', 403)"));
    expect(source, contains('route.selfTestFree'));
    expect(source, contains('route.id === selectedRouteId'));
    expect(catalogue, contains("      model,"));
    expect(catalogue, contains("bindingPresent"));
    expect(catalogue, contains("testApproved"));
    expect(catalogue, isNot(contains('sk-')));
    expect(catalogue, isNot(contains('Authorization: Bearer')));
  });
}
