import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ai_orchestrator/core/error/failures.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_attachment.dart';
import 'package:ai_orchestrator/core/orchestrator/state_engine/chat_message.dart';
import 'package:ai_orchestrator/core/runtime/ai_runtime_settings.dart';
import 'package:ai_orchestrator/core/tools/search/assistant_public_web_link.dart';
import 'package:ai_orchestrator/core/tools/search/search_provider.dart';
import 'package:ai_orchestrator/core/tools/web_search_tool.dart';
import 'package:ai_orchestrator/features/chat/data/repositories/cloud_web_enriching_chat_repository.dart';
import 'package:ai_orchestrator/features/chat/domain/repositories/chat_repository.dart';

final class _OfflineDiscovery implements SearchProvider {
  int calls = 0;
  @override Duration get timeout => const Duration(seconds: 1);
  @override Future<List<SearchResult>> search(String query, {int limit = 5}) async {
    calls++;
    return const [];
  }
}
final class _LocalReader implements AssistantPublicWebReader {
  _LocalReader({this.open = true,this.pending});
  final bool open;
  final Completer<AssistantPublicWebExcerpt?>? pending;
  final started = Completer<AssistantPublicWebLink>();
  final urls = <Uri>[];
  @override Future<AssistantPublicWebExcerpt?> read(AssistantPublicWebLink link) async {
    urls.add(link.url);
    expect(link.requestActivity?.call(), true);
    expect(link.destinationPolicy?.call(link.url), true);
    if (!started.isCompleted) started.complete(link);
    if (pending != null) return pending!.future;
    if (!open) return null;
    return AssistantPublicWebExcerpt(host:link.url.host,text:'Synthetic official source excerpt; no real fact asserted',sourceUrl:link.url);
  }
}
final class _RecordingRepo implements ChatRepository {
  _RecordingRepo({this.messages=const []});
  final List<ChatMessage> messages;
  String? prompt;
  String? system;
  @override Future<List<ChatMessage>> getMessages(String id) async => messages;
  @override Future<ChatMessage> sendMessage({required String sessionId,required String userPrompt,String? systemPrompt,List<ChatAttachment> attachments=const[],void Function(String)? onPartialResponse,void Function(String)? onRuntimeNotice}) async {
    prompt=userPrompt;system=systemPrompt;
    return ChatMessage(id:'a',sessionId:sessionId,role:'assistant',content:'Synthetic',timestamp:1);
  }
  @override Future<int> pruneHistory({int maxAgeDays=30,int maxRows=500}) async=>0;
  @override Future<void> clearSession(String id) async{}
  @override Future<int> deleteMessagesFrom(String id,String msg) async=>0;
}
void main(){
  for(final (question,url) in [
    ('Who is the current president of the United States?','https://www.whitehouse.gov/Administration/'),
    ('What is the latest version of GitHub CLI?','https://github.com/cli/cli/releases/latest'),
  ]){
    test('explicit Cloud official source: $question',()async{
      final discovery=_OfflineDiscovery();final reader=_LocalReader();final repo=_RecordingRepo();
      final tool=WebSearchTool(searchProvider:discovery,publicSourceReader:reader,enableOfficialSourceCatalogue:true,includeErrorDetailsInDiagnostics:false);
      expect(tool.matchOfficialSource(question)?.url,url);
      final cloud=CloudWebEnrichingChatRepository(delegate:repo,webSearchTool:tool,runtimeMode:()=>AiRuntimeMode.cloud);
      final prompt='Search the web for $question';
      await cloud.sendMessage(sessionId:'fixture',userPrompt:prompt);
      expect(repo.prompt,prompt);
      expect(discovery.calls,0,reason:'An explicit admitted catalogue question should use only the already implemented direct source');
      expect(reader.urls.map((u)=>u.toString()),[url]);
      expect(repo.system,contains('Synthetic official source excerpt'));
      expect(repo.system,isNot(contains('[WEB SEARCH UNAVAILABLE]')));
    });
  }

  test('explicit Cloud official prior topic never uses assistant assertion', () async {
    final discovery=_OfflineDiscovery();final reader=_LocalReader();
    final repo=_RecordingRepo(messages:const [ChatMessage(id:'u',sessionId:'fixture',role:'user',content:'Chi è il presidente degli Stati Uniti?',timestamp:1),ChatMessage(id:'a',sessionId:'fixture',role:'assistant',content:'Synthetic erroneous claim',timestamp:2)]);
    final tool=WebSearchTool(searchProvider:discovery,publicSourceReader:reader,enableOfficialSourceCatalogue:true);
    final cloud=CloudWebEnrichingChatRepository(delegate:repo,webSearchTool:tool,runtimeMode:()=>AiRuntimeMode.cloud);
    await cloud.sendMessage(sessionId:'fixture',userPrompt:'cerca in internet e conferma l’ultima risposta');
    expect(discovery.calls,0);expect(reader.urls.single.toString(),'https://www.whitehouse.gov/Administration/');
    expect(repo.system,contains('Synthetic official source excerpt'));expect(repo.system,isNot(contains('Synthetic erroneous claim')));
  });
  test('official read failure never retries discovery and marks unavailable',()async{
    final discovery=_OfflineDiscovery();final reader=_LocalReader(open:false);final repo=_RecordingRepo();
    final tool=WebSearchTool(searchProvider:discovery,publicSourceReader:reader,enableOfficialSourceCatalogue:true);
    final cloud=CloudWebEnrichingChatRepository(delegate:repo,webSearchTool:tool,runtimeMode:()=>AiRuntimeMode.cloud);
    await cloud.sendMessage(sessionId:'fixture',userPrompt:'Recherche sur Internet Quelle est la dernière version de GitHub CLI?');
    expect(discovery.calls,0);expect(reader.urls.single.toString(),'https://github.com/cli/cli/releases/latest');
    expect(repo.system,contains('[WEB SEARCH UNAVAILABLE]'));
  });
  test('official source lease revoked during read discards excerpt without discovery',()async{
    var mode=AiRuntimeMode.cloud;final pending=Completer<AssistantPublicWebExcerpt?>();
    final discovery=_OfflineDiscovery();final reader=_LocalReader(pending:pending);final repo=_RecordingRepo();
    final tool=WebSearchTool(searchProvider:discovery,publicSourceReader:reader,enableOfficialSourceCatalogue:true);
    final cloud=CloudWebEnrichingChatRepository(delegate:repo,webSearchTool:tool,runtimeMode:()=>mode);
    final send=cloud.sendMessage(sessionId:'fixture',userPrompt:'Search the web for Who is the current president of the United States?');
    final outcome=expectLater(send,throwsA(isA<Failure>().having(
      (f)=>f.message,'message',contains('AI mode changed'))));
    final link=await reader.started.future;
    mode=AiRuntimeMode.hybrid;expect(link.requestActivity!(),false);
    pending.complete(AssistantPublicWebExcerpt(host:link.url.host,text:'Late receipt must not be used',sourceUrl:link.url));
    await outcome;expect(discovery.calls,0);expect(repo.prompt,isNull);expect(repo.system,isNull);
  });
  test('catalogue never opens without existing explicit authorization; ordinary automatic discovery unchanged',()async{
    for(final (mode,gated,auto,prompt,expectedCalls) in [
      (AiRuntimeMode.cloud,false,false,'Who is the current president of the United States?',0),
      (AiRuntimeMode.cloud,false,true,'Who is the current president of the United States?',1),
      (AiRuntimeMode.cloud,true,false,'Search the web for Who is the current president of the United States?',0),
      (AiRuntimeMode.local,false,false,'Search the web for Who is the current president of the United States?',0),
      (AiRuntimeMode.hybrid,false,false,'Search the web for Who is the current president of the United States?',0),
      (AiRuntimeMode.cloud,false,false,'Search the web for Who discovered penicillin?',1),
      (AiRuntimeMode.cloud,false,false,'Search the web for Who was the first president of the United States?',1),
      (AiRuntimeMode.cloud,false,false,'Search the web for What is my password?',0),
    ]){
      final discovery=_OfflineDiscovery();final reader=_LocalReader();final repo=_RecordingRepo();
      final tool=WebSearchTool(searchProvider:discovery,publicSourceReader:reader,enableOfficialSourceCatalogue:true);
      final cloud=CloudWebEnrichingChatRepository(delegate:repo,webSearchTool:tool,runtimeMode:()=>mode,consentGatedAssistantCloud:gated,automaticPublicWeb:()=>auto);
      await cloud.sendMessage(sessionId:'fixture',userPrompt:prompt);
      expect(discovery.calls,expectedCalls,reason:prompt);expect(reader.urls,isEmpty,reason:prompt);
    }
  });
}
