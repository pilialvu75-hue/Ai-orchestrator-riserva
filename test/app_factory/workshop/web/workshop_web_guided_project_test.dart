import 'dart:async';
import 'dart:convert';

import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_constructor_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_cloud_broker.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_language.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_models.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_checkpoint_store.dart';
import 'package:ai_orchestrator/web_main.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_chat_controller.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_guided_planner.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_guided_project.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_guided_project_page.dart';
import 'package:ai_orchestrator/app_factory/workshop/web/workshop_web_project_storage.dart';
import 'package:ai_orchestrator/app_factory/workshop/workshop_inference_gateway.dart';
import 'package:ai_orchestrator/core/runtime/inference/cancellation_token.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_request.dart';
import 'package:ai_orchestrator/core/runtime/inference/inference_response.dart';
import 'package:ai_orchestrator/core/runtime/inference/runtime_inference_provider.dart';
import 'package:ai_orchestrator/core/runtime/inference/token_stream.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

WorkshopWebGuidedProject _plan(String id) => WorkshopWebGuidedProject.create(
  id:id,goal:'Organizer',constraints:'Existing shelf only',materials:'Boxes and labels',
  acceptance:'All items accessible',steps:['Measure shelf','Arrange boxes'],
);

class _Provider implements RuntimeInferenceProvider {
  int calls=0;
  InferenceRequest? last;
  String reply='{"version":1,"kind":"plan","items":["Measure the space","Arrange containers"]}';
  @override
  TokenStream streamInference({required InferenceRequest request, required CancellationToken cancellationToken}) async* {
    calls++; last=request;
    yield InferenceResponse.finalChunk(text:reply,tokensGenerated:20);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(()=>SharedPreferences.setMockInitialValues({}));

  test('saved guided project revision, progress, evidence, account isolation and no software route',() async {
    final prefs=await SharedPreferences.getInstance();
    await prefs.setString('workshop.web.projects.v1',jsonEncode({'version':1,'projects':[],
      'futureField':{'untouched':['fixture',42]}}));
    final owner=await WorkshopWebProjectStorage.open();
    final client=await WorkshopWebProjectStorage.open(accountScope:'fixture-client');
    final project=await owner.createGuidedProject(_plan('first'));
    expect(await owner.loadAll(),isEmpty);
    expect(await client.loadGuidedProjects(),isEmpty);
    await expectLater(client.recordGuidedStep(project,'Foreign'),throwsA(isA<WorkshopWebProjectConflict>()));
    expect(await client.loadGuidedProjects(),isEmpty);
    await expectLater(owner.recordGuidedTrial(project,true,'Premature'),throwsStateError);
    final tool=await owner.requestGuidedTool(project,GuidedToolCapability.webResearch,'Find a public tutorial');
    expect(tool.tools.single.ownerEvidence,isNull);
    final result=await owner.recordGuidedToolEvidence(tool,0,'Read a reference manually');
    final tutorial=await owner.addGuidedTutorial(result,'Owner supplied title','https://youtu.be/aaaaaaaaaaa?si=x',42);
    expect(tutorial.tutorials.single.url,'https://www.youtube.com/watch?v=aaaaaaaaaaa');
    expect(tutorial.tutorials.single.seconds,42);
    final first=await owner.recordGuidedStep(tutorial,'Measured');
    await expectLater(owner.recordGuidedStep(project,'Stale'),throwsA(isA<WorkshopWebProjectConflict>()));
    final second=await owner.recordGuidedStep(first,'Arranged');
    final failed=await owner.recordGuidedTrial(second,false,'Box obstructed');
    expect(failed.ownerReportedPass,isFalse);
    final passed=await owner.recordGuidedTrial(failed,true,'Moved box and checked retrieval');
    expect(passed.ownerReportedPass,isTrue);
    expect(passed.trials.map((t)=>t.passed),[false,true]);
    final reopened=await WorkshopWebProjectStorage.open();
    expect((await reopened.loadGuidedProjects()).single.toJson(),passed.toJson());
    await expectLater(reopened.recordGuidedTrial(passed,false,'Late'),throwsStateError);
    await prefs.reload();
    expect(jsonDecode(prefs.getString('workshop.web.projects.v1')!)['futureField'],{'untouched':['fixture',42]});
  });

  test('prepared tool brief preserves bounded current owner requirements',(){
    final project=WorkshopWebGuidedProject.create(
      id:'cellar-pure', goal:'Private wine cellar',
      constraints:'Local household use; no account or purchases',
      materials:'ASUS and existing application workshop',
      acceptance:'Incoming and outgoing bottles update inventory correctly',
      steps:['Create inventory app','Test stock reconciliation'],
    );
    String label(String key)=>key;
    final brief=prepareGuidedToolBrief(project,GuidedToolCapability.appBuilder,label);
    expect(brief,[
      'goal: Private wine cellar',
      'constraints: Local household use; no account or purchases',
      'materials: ASUS and existing application workshop',
      'toolStep: Create inventory app',
      'acceptance: Incoming and outgoing bottles update inventory correctly',
    ].join('\n'));
    expect(prepareGuidedToolBrief(project,GuidedToolCapability.cad,label),brief);
    expect(prepareGuidedToolBrief(project,GuidedToolCapability.external,label),isNull);
    final next=project.recordStep('Private evidence never copied');
    final nextBrief=prepareGuidedToolBrief(next,GuidedToolCapability.appBuilder,label)!;
    expect(nextBrief,contains('Test stock reconciliation'));
    expect(nextBrief,isNot(contains('Create inventory app')));
    expect(nextBrief,isNot(contains('Private evidence never copied')));
    expect(prepareGuidedToolBrief(next.recordStep('Tested'),GuidedToolCapability.appBuilder,label),isNull);
    final long=WorkshopWebGuidedProject.create(
      id:'cellar-long',goal:List.filled(2001,'a').join(),
      constraints:'bounded',materials:'existing',acceptance:'works',steps:['first']);
    expect(prepareGuidedToolBrief(long,GuidedToolCapability.appBuilder,label),isNull);
  });

  test('tutorial validation rejects nonpublic or malformed sources',(){
    for(final value in ['https://youtube.com.evil.example/watch?v=aaaaaaaaaaa',
      'https://user@www.youtube.com/watch?v=aaaaaaaaaaa','http://youtu.be/aaaaaaaaaaa',
      'https://www.youtube.com/watch?v=short','https://www.youtube.com/watch?v=aaaaaaaaaaa&v=bbbbbbbbbbb']){
      expect(()=>WorkshopWebGuidedProject.canonicalYouTubeLink(value),throwsFormatException);
    }
    expect(WorkshopWebGuidedProject.canonicalYouTubeLink('https://www.youtube.com/shorts/aaaaaaaaaaa'),
      'https://www.youtube.com/watch?v=aaaaaaaaaaa');
  });

  test('structured provider suggestions are not saved or executed and malformed outputs fail',() async {
    final provider=_Provider();
    final planner=WorkshopWebGuidedPlanner(WorkshopInferenceGateway(provider:provider));
    Future<GuidedPlanSuggestion> suggest()=>planner.suggest(goal:'Organizer',constraints:'existing shelf',
        materials:'boxes',acceptance:'fits',language:'it',cancellation:CancellationToken());
    expect(provider.calls,0);
    final result=await suggest();
    expect(result.steps,['Measure the space','Arrange containers']);
    expect(provider.calls,1);
    expect(provider.last!.prompt,contains('Organizer'));
    expect(provider.last!.systemPrompt,contains('Do not claim'));
    provider.reply='{"version":1,"kind":"clarify","items":["What size is the shelf?"]}';
    expect((await suggest()).questions,['What size is the shelf?']);
    provider.reply='{"version":1,"kind":"plan","items":["x"],"run":"automatic"}';
    await expectLater(suggest(),throwsFormatException);
    final owner=await WorkshopWebProjectStorage.open();
    expect(await owner.loadGuidedProjects(),isEmpty);
  });

  testWidgets('Costruttore guided example saves and resumes actual project; legacy routes remain', (tester) async {
    tester.view.physicalSize=const Size(1000,1300);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final storage=await WorkshopWebProjectStorage.open();
    Widget home()=>MaterialApp(home:Scaffold(body:WorkshopWebConstructorPage(
      storage:storage,onNewProject:(_){},onOpenDraft:(_,__){},onNewWebApp:(){},
      onNewPhoto:(){},onOpenImages:(){},onOpenComics:(){},
    )));
    Future<void> tap(String key) async {
      final target=find.byKey(Key(key));
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }
    await tester.pumpWidget(home());
    for(final id in ['app','3d','game','images','comics']){
      expect(find.byKey(Key('web_constructor_$id')),findsOneWidget);
    }
    await tap('web_constructor_guided');
    await tap('guided_example');
    await tap('guided_goal_next');
    await tap('guided_clarify_next');
    expect(await storage.loadGuidedProjects(),isEmpty);
    await tap('guided_save');
    final project=(await storage.loadGuidedProjects()).single;
    expect(project.steps.length,3);
    final evidenceField=find.byKey(const Key('guided_evidence'));
    await tester.ensureVisible(evidenceField);
    expect(evidenceField.hitTestable(),findsOneWidget);
    final record=find.byKey(const Key('guided_record'));
    expect(tester.widget<FilledButton>(record).onPressed,isNull);
    await tester.enterText(evidenceField,'Measured the existing shelf.');
    // Typing schedules the field's onChanged/setState rebuild. A tap before
    // its next frame still sees the disabled button (desktop regression).
    await tester.pumpAndSettle();
    await tester.ensureVisible(record);
    await tester.pumpAndSettle();
    expect(record.hitTestable(),findsOneWidget);
    expect(tester.widget<FilledButton>(record).onPressed,isNotNull);
    await tap('guided_record');
    expect((await storage.loadGuidedProjects()).single.evidence.length,1);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(home());
    await tap('web_constructor_guided');
    await tap('guided_saved_${project.id}');
    expect(find.text('1/3 · v2'),findsOneWidget);
    expect((await storage.loadGuidedProjects()).single.evidence.single,'Measured the existing shelf.');
  });

  testWidgets('owner AI explicit send only, proposal review before save', (tester) async {
    tester.view.physicalSize=const Size(1000,1600);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final storage=await WorkshopWebProjectStorage.open();
    final provider=_Provider();
    final planner=WorkshopWebGuidedPlanner(WorkshopInferenceGateway(provider:provider));
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:WorkshopWebConstructorPage(
      storage:storage,guidedPlanner:planner,onNewProject:(_){},onOpenDraft:(_,__){},
      onNewWebApp:(){},onNewPhoto:(){},onOpenImages:(){},onOpenComics:(){},
    ))));
    Future<void> tap(String key) async {
      final target=find.byKey(Key(key));await tester.ensureVisible(target);await tester.tap(target);await tester.pumpAndSettle();
    }
    await tap('web_constructor_guided');await tap('guided_example');await tap('guided_goal_next');
    expect(provider.calls,0);
    await tap('guided_ask_ai');
    expect(provider.calls,1);
    expect(await storage.loadGuidedProjects(),isEmpty);
    expect(tester.widget<FilledButton>(find.byKey(const Key('guided_save'))).onPressed,isNull);
    await tap('guided_use_proposal');await tap('guided_save');
    expect((await storage.loadGuidedProjects()).single.steps,['Measure the space','Arrange containers']);
  });

  testWidgets('360x800 constructor clarification, revised plan review, scoped editor cancel and acceptance', (tester) async {
    tester.view.physicalSize=const Size(360,800);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final owner=await WorkshopWebProjectStorage.open();
    final client=await WorkshopWebProjectStorage.open(accountScope:'fixture-client');
    final provider=_Provider();
    final planner=WorkshopWebGuidedPlanner(WorkshopInferenceGateway(provider:provider));
    Widget home(WorkshopWebProjectStorage storage)=>MaterialApp(home:Scaffold(body:WorkshopWebConstructorPage(
      key:ValueKey(storage.accountScope),storage:storage,guidedPlanner:planner,onNewProject:(_){},onOpenDraft:(_,__){},
      onNewWebApp:(){},onNewPhoto:(){},onOpenImages:(){},onOpenComics:(){},
    )));
    Future<Finder> locate(String key) async {
      final target=find.byKey(Key(key));
      final scroll=find.byType(Scrollable).first;
      if(target.hitTestable().evaluate().isEmpty){
        tester.state<ScrollableState>(scroll).position.jumpTo(0);
        await tester.pumpAndSettle();
        if(target.evaluate().isEmpty) await tester.scrollUntilVisible(target,180,scrollable:scroll,maxScrolls:50);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
      }
      expect(target.hitTestable(),findsOneWidget);
      return target;
    }
    Future<void> tap(String key) async {await tester.tap(await locate(key));await tester.pumpAndSettle();}
    Future<void> enter(String key,String value) async {
      await tester.enterText(await locate(key),value);await tester.pumpAndSettle();
    }
    // Tester receives the same manual flow but no AI invocation.
    await tester.pumpWidget(home(client));
    await tap('web_constructor_guided');await tap('guided_new');
    await enter('guided_goal','Organizer');await tap('guided_goal_next');
    await enter('guided_constraints','Existing shelf');await enter('guided_materials','Boxes');
    await enter('guided_acceptance','Accessible');
    await locate('guided_clarify_next');
    expect(find.byKey(const Key('guided_ask_ai')),findsNothing);
    expect(provider.calls,0);
    await tester.pumpWidget(home(owner));
    await tester.pumpAndSettle();
    for(final id in ['app','3d','game','images','comics']) await locate('web_constructor_$id');
    await tap('web_constructor_guided');await tap('guided_new');
    await enter('guided_goal','Organizer');await tap('guided_goal_next');
    await enter('guided_constraints','Existing shelf');await enter('guided_materials','Boxes');
    await enter('guided_acceptance','Accessible');
    provider.reply='{"version":1,"kind":"clarify","items":["What size is the shelf?"]}';
    await tap('guided_ask_ai');expect(provider.calls,1);
    await locate('guided_question_0');expect(find.text('What size is the shelf?'),findsOneWidget);
    await enter('guided_constraints','Existing shelf, 80 cm');
    provider.reply='{"version":1,"kind":"plan","items":["Measure the shelf"]}';
    await tap('guided_ask_ai');await tap('guided_use_proposal');expect(provider.calls,2);
    // Go back and change a requirement. The previously accepted AI draft may
    // still be edited but cannot be saved without explicit new review.
    await tap('guided_plan_back');
    await enter('guided_constraints','Existing shelf, 65 cm');await tap('guided_clarify_next');
    final save=await locate('guided_save');expect(tester.widget<FilledButton>(save).onPressed,isNull);
    expect(await owner.loadGuidedProjects(),isEmpty);
    await enter('guided_steps','Measure actual shelf');
    await tap('guided_review_kept_plan');await tap('guided_save');
    final project=(await owner.loadGuidedProjects()).single;
    expect(project.constraints,'Existing shelf, 65 cm');expect(project.steps,['Measure actual shelf']);
    await tester.pumpWidget(const SizedBox());await tester.pumpWidget(home(owner));await tester.pumpAndSettle();
    await tap('web_constructor_guided');await tap('guided_saved_${project.id}');
    await enter('guided_tool_brief','Read a public tutorial');await tap('guided_tool_save');
    await tap('guided_tool_evidence_0');await enter('guided_tool_note','Discarded');await tap('guided_tool_cancel');
    expect((await owner.loadGuidedProjects()).single.tools.single.ownerEvidence,isNull);
    await tap('guided_tool_evidence_0');await enter('guided_tool_note','Confirmed external result');
    // Scope switch removes editor and its draft; it cannot save into either scope.
    await tester.pumpWidget(home(client));await tester.pumpAndSettle();
    expect(find.byKey(const Key('guided_tool_confirm')),findsNothing);
    expect((await owner.loadGuidedProjects()).single.tools.single.ownerEvidence,isNull);
    expect(await client.loadGuidedProjects(),isEmpty);
    await tester.pumpWidget(home(owner));await tester.pumpAndSettle();
    await tap('web_constructor_guided');await tap('guided_saved_${project.id}');
    await tap('guided_tool_evidence_0');await enter('guided_tool_note','Read reference manually');await tap('guided_tool_confirm');
    await enter('guided_evidence','Measured actual shelf');await tap('guided_record');
    await enter('guided_trial_evidence','Box obstructed');await tap('guided_trial_fail');
    await enter('guided_trial_evidence','Moved box and checked retrieval');await tap('guided_trial_pass');
    final result=(await owner.loadGuidedProjects()).single;
    expect(result.ownerReportedPass,isTrue);expect(result.trials.map((t)=>t.passed),[false,true]);
    expect(result.tools.single.ownerEvidence,'Read reference manually');
    expect(result.evidence,['Measured actual shelf']);
    final done=find.text('Collaudo riuscito dichiarato da te, non verificato automaticamente.');
    await locate('guided_final_pass');expect(done,findsOneWidget);
    expect(tester.takeException(),isNull);
  });


  test('only current pending CAD/App intent permits editable draft handoff',() async {
    final storage=await WorkshopWebProjectStorage.open();
    final initial=await storage.createGuidedProject(_plan('tool-eligibility'));
    final cad=await storage.requestGuidedTool(initial,GuidedToolCapability.cad,'Simple tray');
    final app=await storage.requestGuidedTool(cad,GuidedToolCapability.appBuilder,'Local organizer');
    final manual=await storage.requestGuidedTool(app,GuidedToolCapability.external,'Manual reference');
    expect(manual.editableToolDraftAt(0)?.brief,'Simple tray');
    expect(manual.editableToolDraftAt(1)?.brief,'Local organizer');
    expect(manual.editableToolDraftAt(2),isNull);
    expect(manual.editableToolDraftAt(-1),isNull);
    expect(manual.editableToolDraftAt(99),isNull);
    final recorded=await storage.recordGuidedToolEvidence(manual,0,'Already produced');
    expect(recorded.editableToolDraftAt(0),isNull);
    final advanced=await storage.recordGuidedStep(recorded,'Measured clearance');
    expect(advanced.editableToolDraftAt(1),isNull);
    final newStep=await storage.requestGuidedTool(advanced,GuidedToolCapability.cad,'Divider');
    expect(newStep.editableToolDraftAt(3)?.brief,'Divider');
    final complete=await storage.recordGuidedStep(newStep,'Arranged');
    expect(complete.editableToolDraftAt(3),isNull);
    final passed=await storage.recordGuidedTrial(complete,true,'Accessible');
    expect(passed.editableToolDraftAt(3),isNull);
  });

  test('delayed guided read cannot hand off after navigation away, away-back or consumed epoch',() async {
    final storage=await WorkshopWebProjectStorage.open();
    final base=await storage.createGuidedProject(_plan('delayed-tool'));
    final row=await storage.requestGuidedTool(base,GuidedToolCapability.cad,'Simple tray');
    Object? navigation=Object();
    bool currentAccount=true;
    Future<GuidedToolIntent?> begin(Completer<List<WorkshopWebGuidedProject>> read) {
      final captured=navigation;
      return resolveGuidedToolDraft(row,0,readScopedProjects:()=>read.future,
        mayContinue:()=>currentAccount && captured!=null && identical(navigation,captured));
    }
    final awayRead=Completer<List<WorkshopWebGuidedProject>>();
    final away=begin(awayRead);
    navigation=null; // hidden workspace
    awayRead.complete([row]);expect(await away,isNull);
    navigation=Object();
    final returnRead=Completer<List<WorkshopWebGuidedProject>>();
    final back=begin(returnRead);
    navigation=null;navigation=Object(); // away then back uses a fresh epoch
    returnRead.complete([row]);expect(await back,isNull);
    final scopeRead=Completer<List<WorkshopWebGuidedProject>>();
    final account=begin(scopeRead);
    currentAccount=false;
    scopeRead.complete([row]);expect(await account,isNull);
    currentAccount=true;navigation=Object();
    final firstRead=Completer<List<WorkshopWebGuidedProject>>(),secondRead=Completer<List<WorkshopWebGuidedProject>>();
    final first=begin(firstRead),second=begin(secondRead);
    firstRead.complete([row]);expect((await first)?.brief,'Simple tray');
    navigation=Object(); // Home's existing explicit project open consumes epoch
    secondRead.complete([row]);expect(await second,isNull);
    expect((await storage.loadGuidedProjects()).single.toJson(),row.toJson());
  });

  testWidgets('wine cellar requirements reach existing editable app chooser and cannot leak into next step', (tester) async {
    tester.view.physicalSize=const Size(1000,1600);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final owner=await WorkshopWebProjectStorage.open();
    final initial=await owner.createGuidedProject(WorkshopWebGuidedProject.create(
      id:'cellar-ui',goal:'Private wine cellar with bottle inventory',
      constraints:'No account and no purchases',materials:'ASUS and existing app workshop',
      acceptance:'Stock matches incoming and outgoing bottles',
      steps:['Prepare inventory application','Check stock reconciliation'],
    ));
    final provider=_Provider();
    final controller=WorkshopChatController(inferenceGateway:WorkshopInferenceGateway(provider:provider));
    addTearDown(controller.dispose);
    final language=WorkshopWebLanguage();
    final preference=WorkshopWebModelPreference();
    addTearDown(language.dispose);addTearDown(preference.dispose);
    Widget home()=>WorkshopWebApp(checkpointStore:Future.value(InMemoryWorkshopCheckpointStore()),
      cloudHealth:Future.value(const WorkshopWebCloudBrokerHealth(capabilities:<WorkshopWebCloudCapability>{})),
      chatController:controller,projectStorage:owner,language:language,modelPreference:preference);
    Future<Finder> locate(String key) async {
      final target=find.byKey(Key(key));
      if(target.hitTestable().evaluate().isEmpty){
        final root=find.byKey(const Key('guided_project_page'));
        if(root.evaluate().isNotEmpty){
          final scroll=find.descendant(of:root,matching:find.byType(Scrollable)).first;
          tester.state<ScrollableState>(scroll).position.jumpTo(0);await tester.pumpAndSettle();
          if(target.evaluate().isEmpty) await tester.scrollUntilVisible(target,180,scrollable:scroll,maxScrolls:50);
        }
        await tester.ensureVisible(target);await tester.pumpAndSettle();
      }
      expect(target.hitTestable(),findsOneWidget);return target;
    }
    Future<void> tap(String key) async {await tester.tap(await locate(key));await tester.pumpAndSettle();}
    Future<void> enter(String key,String text) async {await tester.enterText(await locate(key),text);await tester.pumpAndSettle();}
    Future<void> openConstructor() async {
      await tester.tap(find.byType(DrawerButton));await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('web_drawer_constructor')));await tester.pumpAndSettle();
    }
    await tester.pumpWidget(home());await tester.pumpAndSettle();
    await openConstructor();await tap('web_constructor_guided');await tap('guided_saved_${initial.id}');
    await tap('guided_tool_capability');
    await tester.tap(find.text('Cantiere applicazioni').hitTestable().last);
    await tester.pumpAndSettle();
    expect(tester.widget<DropdownButton<GuidedToolCapability>>(
      await locate('guided_tool_capability')).value,GuidedToolCapability.appBuilder);
    await enter('guided_tool_brief','Unsaved manual request');
    expect(find.byKey(const Key('guided_tool_prepare')),findsNothing);
    await enter('guided_evidence','Owner marked preparation manually');
    expect(tester.widget<FilledButton>(await locate('guided_record')).onPressed,isNull);
    expect((await owner.loadGuidedProjects()).single.toJson(),initial.toJson());
    await tap('guided_tool_discard');
    expect(tester.widget<FilledButton>(await locate('guided_record')).onPressed,isNotNull);
    await tap('guided_tool_prepare');
    final prepared=tester.widget<TextField>(await locate('guided_tool_brief')).controller!.text;
    for(final value in [initial.goal,initial.constraints,initial.materials,initial.acceptance,initial.steps.first]){
      expect(prepared,contains(value));
    }
    expect(prepared,isNot(contains(initial.steps.last)));
    expect(find.byKey(const Key('guided_tool_prepare')),findsNothing);
    expect(tester.widget<FilledButton>(await locate('guided_record')).onPressed,isNull);
    expect((await owner.loadGuidedProjects()).single.toJson(),initial.toJson());
    expect(await owner.loadAll(),isEmpty);expect(provider.calls,0);
    final edited='$prepared\nAdd manual bottle count.';
    await enter('guided_tool_brief',edited);await tap('guided_tool_save');
    final recorded=(await owner.loadGuidedProjects()).single;
    expect(recorded.tools.single.brief,edited);
    expect(recorded.tools.single.step,0);
    expect(recorded.tools.single.ownerEvidence,isNull);
    expect(await owner.loadAll(),isEmpty);expect(provider.calls,0);
    await tap('guided_tool_open_0');
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('web_project_type_software'))).selected,isTrue);
    expect(tester.widget<TextField>(await locate('web_project_goal')).controller!.text,edited);
    expect(await owner.loadAll(),isEmpty);expect(provider.calls,0);
    await openConstructor();
    await tap('guided_tool_evidence_0');await enter('guided_tool_note','Editable draft opened; no app generated');
    await tap('guided_tool_confirm');
    await enter('guided_evidence','Owner inspected draft requirements');await tap('guided_record');
    final next=(await owner.loadGuidedProjects()).single;
    expect(next.evidence.single,'Owner inspected draft requirements');
    expect(next.tools.single.step,0);
    expect(next.tools.single.ownerEvidence,'Editable draft opened; no app generated');
    expect(next.ownerReportedPass,isFalse);
    await tap('guided_tool_prepare');
    final nextBrief=tester.widget<TextField>(await locate('guided_tool_brief')).controller!.text;
    expect(nextBrief,contains(initial.steps.last));
    expect(nextBrief,isNot(contains(initial.steps.first)));
    expect(nextBrief,isNot(contains(next.tools.single.ownerEvidence!)));
    expect((await owner.loadGuidedProjects()).single.toJson(),next.toJson());
    expect(await owner.loadAll(),isEmpty);expect(provider.calls,0);
  });

  testWidgets('explicit guided tool opens actual editable CAD/App chooser; stale and switched account do not route', (tester) async {
    tester.view.physicalSize=const Size(1000,1600);
    tester.view.devicePixelRatio=1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final owner=await WorkshopWebProjectStorage.open();
    final client=await WorkshopWebProjectStorage.open(accountScope:'fixture-client');
    final initial=await owner.createGuidedProject(_plan('explicit-tool'));
    final cad=await owner.requestGuidedTool(initial,GuidedToolCapability.cad,'Measure and draft a tray');
    final app=await owner.requestGuidedTool(cad,GuidedToolCapability.appBuilder,'Editable organizer application');
    final project=await owner.requestGuidedTool(app,GuidedToolCapability.external,'Manual reference');
    final provider=_Provider();
    final controller=WorkshopChatController(inferenceGateway:WorkshopInferenceGateway(provider:provider));
    addTearDown(controller.dispose);
    final language=WorkshopWebLanguage();
    final preference=WorkshopWebModelPreference();
    addTearDown(language.dispose);addTearDown(preference.dispose);
    Widget home()=>WorkshopWebApp(checkpointStore:Future.value(InMemoryWorkshopCheckpointStore()),
      cloudHealth:Future.value(const WorkshopWebCloudBrokerHealth(capabilities:<WorkshopWebCloudCapability>{})),
      chatController:controller,projectStorage:owner,language:language,modelPreference:preference);
    Future<Finder> locate(String key) async {
      final target=find.byKey(Key(key));
      if(target.hitTestable().evaluate().isEmpty){
        final root=find.byKey(const Key('guided_project_page'));
        if(root.evaluate().isNotEmpty){
          final scroll=find.descendant(of:root,matching:find.byType(Scrollable)).first;
          tester.state<ScrollableState>(scroll).position.jumpTo(0);await tester.pumpAndSettle();
          if(target.evaluate().isEmpty) await tester.scrollUntilVisible(target,180,scrollable:scroll,maxScrolls:50);
        }
        await tester.ensureVisible(target);await tester.pumpAndSettle();
      }
      expect(target.hitTestable(),findsOneWidget);return target;
    }
    Future<void> tap(String key) async {await tester.tap(await locate(key));await tester.pumpAndSettle();}
    Future<void> openConstructor() async {
      await tester.tap(find.byType(DrawerButton));await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('web_drawer_constructor')));await tester.pumpAndSettle();
    }
    await tester.pumpWidget(home());await tester.pumpAndSettle();
    await openConstructor();await tap('web_constructor_guided');await tap('guided_saved_${project.id}');
    expect(provider.calls,0);expect(await owner.loadAll(),isEmpty);
    await tap('guided_tool_open_0');
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('web_project_type_cad'))).selected,isTrue);
    final goal=await locate('web_project_goal');
    expect(tester.widget<TextField>(goal).controller!.text,'Measure and draft a tray');
    expect(find.text('Continua nello Studio 3D'),findsOneWidget);
    expect(await owner.loadAll(),isEmpty);expect(provider.calls,0);
    await openConstructor();await tap('guided_tool_open_1');
    expect(tester.widget<ChoiceChip>(find.byKey(const Key('web_project_type_software'))).selected,isTrue);
    expect(tester.widget<TextField>(await locate('web_project_goal')).controller!.text,'Editable organizer application');
    expect(find.text('Prepara proposta'),findsOneWidget);
    expect(await owner.loadAll(),isEmpty);expect(provider.calls,0);
    await openConstructor();
    expect((await owner.loadGuidedProjects()).single.toJson(),project.toJson());
    // Another tab advances the saved project while this screen shows its old snapshot.
    final updated=await owner.recordGuidedStep(project,'Measured shelf');
    await tap('guided_tool_open_0');expect(find.byKey(const Key('guided_project_page')),findsOneWidget);
    expect(find.byKey(const Key('web_project_goal')),findsNothing);
    await tap('guided_reload');await tap('guided_saved_${project.id}');
    expect(find.byKey(const Key('guided_tool_open_0')),findsNothing);
    expect(find.byKey(const Key('guided_tool_open_1')),findsNothing);
    expect(find.byKey(const Key('guided_tool_open_2')),findsNothing);
    // Switching account must not carry the guided handoff or saved project.
    int foreignCalls=0;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:WorkshopWebConstructorPage(
      key:ValueKey(client.accountScope),storage:client,onNewProject:(_){},onNewWebApp:(){},onNewPhoto:(){},
      onOpenImages:(){},onOpenComics:(){},onOpenDraft:(_,__){foreignCalls++;},
    ))));await tester.pumpAndSettle();
    await tap('web_constructor_guided');
    expect(find.byKey(Key('guided_saved_${project.id}')),findsNothing);
    expect(find.byKey(const Key('guided_tool_open_0')),findsNothing);
    expect(await client.loadGuidedProjects(),isEmpty);expect(await client.loadAll(),isEmpty);
    expect((await owner.loadGuidedProjects()).single.toJson(),updated.toJson());
    expect(foreignCalls,0);expect(provider.calls,0);expect(tester.takeException(),isNull);
  });

}
