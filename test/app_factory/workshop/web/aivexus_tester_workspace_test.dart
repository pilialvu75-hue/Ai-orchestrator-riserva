import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_broker.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_image_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_models.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_project_storage.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_project_type_status.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_projects_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_workspace_access.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_checkpoint_store.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:ai_orchestrator/web_main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('actual tester home is localized, scoped and responsive; revocation closes Studio',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    var deny = false, presenceCalls = 0, revoked = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/api/cantiere/access/status') {
        return http.Response(jsonEncode({
          'ok':true, 'role':'client', 'clientEnabled':true, 'canUseStudio':true,
          'storageScope':List.filled(64,'a').join(),
          'menus':['cad','image','comic'], 'availableMenus':['cad','image'],
        }),200);
      }
      expect(request.url.path, '/api/cantiere/access/presence');
      expect(request.method, 'POST');
      presenceCalls++;
      return http.Response(deny ? '{"ok":false}' : '{"ok":true}', deny ? 403 : 200);
    });
    final access = await readWorkshopWebAccess(client:client);
    expect(access.allowed,true);
    final storage = await WorkshopWebProjectStorage.open(accountScope:access.scope);
    final provider = _NoInference();
    final controller = WorkshopChatController(
      inferenceGateway:WorkshopInferenceGateway(provider:provider),
    );
    final language = WorkshopWebLanguage(initialCode:'it');
    final preference = WorkshopWebModelPreference();
    addTearDown(controller.dispose);
    addTearDown(language.dispose);
    addTearDown(preference.dispose);
    await tester.pumpWidget(WorkshopWebApp(
      checkpointStore:Future.value(InMemoryWorkshopCheckpointStore()),
      cloudHealth:Future.value(const WorkshopWebCloudBrokerHealth(capabilities:{})),
      chatController:controller, projectStorage:storage, language:language,
      modelPreference:preference, testerAccess:access, testerPresenceClient:client,
      onTesterRevoked:() async { revoked++; },
    ));
    await tester.pumpAndSettle();
    expect(presenceCalls,1);
    Finder tile(String menu) => find.byKey(ValueKey('tester_studio_$menu'));
    for (final menu in ['app','cad','game','image','comic']) {
      expect(tile(menu),findsOneWidget);
      final item = tester.widget<ListTile>(tile(menu));
      expect(item.enabled, ['cad','image'].contains(menu), reason:menu);
      expect(item.onTap != null, ['cad','image'].contains(menu),reason:menu);
    }
    const labels = <String,(String,String,String)>{
      'it':('Non autorizzato','Non ancora disponibile','Disponibile per il collaudo'),
      'fr':('Non autorisé','Pas encore disponible','Disponible pour les tests'),
      'en':('Not authorized','Not yet available','Available for testing'),
      'es':('No autorizado','Todavía no disponible','Disponible para pruebas'),
    };
    for (final entry in labels.entries) {
      await language.select(entry.key);
      await tester.pumpAndSettle();
      expect(find.text(entry.value.$1),findsNWidgets(2));
      expect(find.text(entry.value.$2),findsOneWidget);
      expect(find.text(entry.value.$3),findsNWidgets(2));
      for(final frame in find.byType(WorkshopWebProjectTypeStatusFrame).evaluate()) {
        final bounds=tester.getRect(find.byWidget(frame.widget));
        expect(bounds.left,greaterThanOrEqualTo(0));
        expect(bounds.right,lessThanOrEqualTo(390));
      }
      expect(tester.takeException(),isNull);
    }
    // A wide viewport uses the same restricted real entrypoint.
    tester.view.physicalSize = const Size(1280,900);
    await language.select('en');
    await tester.pumpAndSettle();
    expect(find.byType(WorkshopWebProjectTypeStatusFrame),findsNWidgets(5));
    await tester.tap(tile('cad'));
    await tester.pumpAndSettle();
    final cad = tester.widget<WorkshopWebProjectsPage>(find.byType(WorkshopWebProjectsPage));
    expect(cad.testerCadOnly,true);
    expect(find.text('3D Printing Studio'),findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(tile('image'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkshopWebImagePage),findsOneWidget);
    // Expiration/revocation response closes the already-open Studio, locks
    // the actual home immediately, then calls the status-bootstrap hook.
    deny = true;
    await tester.pump(const Duration(minutes:1,seconds:1));
    await tester.pumpAndSettle();
    expect(presenceCalls,2);
    expect(revoked,1);
    expect(find.byType(WorkshopWebImagePage),findsNothing);
    expect(find.text('Testing access revoked.'),findsOneWidget);
    expect(tile('image'),findsNothing);
    expect(provider.calls,0);
    expect(await storage.loadAll(),isEmpty);
    expect(tester.takeException(),isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

final class _NoInference implements RuntimeInferenceProvider {
  int calls = 0;
  @override
  TokenStream streamInference({
    required InferenceRequest request, required CancellationToken cancellationToken,
  }) async* {
    calls++;
    yield InferenceResponse.finalChunk(text:'Unexpected inference',tokensGenerated:1,model:'fixture');
  }
}
