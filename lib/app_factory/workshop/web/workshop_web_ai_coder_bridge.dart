import 'dart:convert';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'workshop_web_storage_lock.dart';

const aiCoderCommand = '/ai correggi la somma in demo/calculator.py';
const aiCoderPowerCommand = '/ai-potenza correggi la somma in demo/calculator.py';
const aiCoderTask = 'synthetic-addition';
const aiCoderRoute = '/api/cantiere/ai-coder/jobs';
const aiCoderIssue = 'https://github.com/pilialvu75-hue/AIVEXUS-AI-Coder-Pilot/issues/1';
final _uuidPattern = RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$');
bool _validUuid(String value) => _uuidPattern.matchAsPrefix(value)?.end == value.length;
bool _validMode(String mode) => mode == 'savings' || mode == 'power';

String _requestId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0,8)}-${hex.substring(8,12)}-${hex.substring(12,16)}-${hex.substring(16,20)}-${hex.substring(20)}';
}

class AiCoderPending {
  final String requestId, mode;
  AiCoderPending(this.requestId, this.mode) {
    if (!_validUuid(requestId) || !_validMode(mode)) {
      throw const FormatException('Invalid pilot receipt');
    }
  }
  bool matches(AiCoderPending other) => requestId == other.requestId && mode == other.mode;
  String encode() => jsonEncode({'requestId':requestId,'mode':mode});
  factory AiCoderPending.decode(String value) {
    if (value.length > 200) throw const FormatException('Invalid pilot receipt');
    final json = jsonDecode(value);
    if (json is! Map<String,dynamic> || json.length != 2) throw const FormatException('Invalid pilot receipt');
    return AiCoderPending(json['requestId'] as String,json['mode'] as String);
  }
}

/// One outstanding synthetic request per origin. Only the opaque request ID
/// and mode persist, not user prompts, owner identity, token or server response.
/// The server's verified owner/unique claim is authoritative; browser storage
/// is a recovery aid, not authentication. Never silently replace a receipt.
class AiCoderReceiptStore {
  static const key = 'aivexus.web.ai-coder.pending-pilot.v1';
  Future<T> _locked<T>(Future<T> Function(SharedPreferences prefs) work) =>
      withWorkshopStorageLock(key, () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        return work(prefs);
      });
  AiCoderPending? _read(SharedPreferences prefs) {
    final raw = prefs.getString(key);
    return raw == null ? null : AiCoderPending.decode(raw);
  }
  Future<AiCoderPending?> load() => _locked(_readAsync);
  Future<AiCoderPending?> _readAsync(SharedPreferences prefs) async => _read(prefs);
  Future<AiCoderPending> reserve(String mode, {AiCoderPending? retry}) => _locked((prefs) async {
    final existing = _read(prefs);
    if (retry != null) {
      if (existing == null || !existing.matches(retry) || existing.mode != mode) throw StateError('Receipt mismatch');
      return existing;
    }
    if (existing != null) throw StateError('Pilot receipt already exists');
    final next = AiCoderPending(_requestId(),mode);
    if (!await prefs.setString(key,next.encode())) throw StateError('Receipt save failed');
    await prefs.reload();
    if (_read(prefs)?.matches(next) != true) throw StateError('Receipt save failed');
    return next;
  });
  Future<void> clearConfirmed(AiCoderPending receipt, AiCoderJob job) => _locked((prefs) async {
    if (job.state != 'comment_submitted' || !job.receipt.matches(receipt) ||
        _read(prefs)?.matches(receipt) != true) throw StateError('Receipt not confirmed');
    if (!await prefs.remove(key)) throw StateError('Receipt removal failed');
  });
}

class AiCoderJob {
  final AiCoderPending receipt;
  final String jobId, state;
  final int? commentId;
  AiCoderJob._(this.receipt,this.jobId,this.state,this.commentId);
  String? get commentUrl => commentId == null ? null : '$aiCoderIssue#issuecomment-$commentId';

  factory AiCoderJob.parse(Map<String,dynamic> data,AiCoderPending expected) {
    final requestId=data['requestId'];
    final mode=data['mode'];
    final jobId=data['jobId'];
    final state=data['state'];
    final comment=data['githubCommentId'];
    if (data['version']!=1 || data['ok']!=true || data['task']!=aiCoderTask ||
        data['workflowStatus']!='not_verified' || requestId!=expected.requestId || mode!=expected.mode ||
        jobId is! String || !_validUuid(jobId) || state is! String ||
        !const ['dispatching','comment_submitted','review_required'].contains(state) ||
        (comment!=null && (comment is! int || comment<=0 || comment>9007199254740991)) ||
        (state=='comment_submitted' && comment==null) ||
        (state=='dispatching' && comment!=null)) throw const FormatException('Unverified pilot result');
    if (comment != null && data['githubCommentUrl']!='$aiCoderIssue#issuecomment-$comment') {
      throw const FormatException('Unexpected comment URL');
    }
    if (comment == null && data.containsKey('githubCommentUrl')) throw const FormatException('Unexpected comment URL');
    return AiCoderJob._(expected,jobId,state,comment as int?);
  }
}

class AiCoderLookup {
  final AiCoderJob? job;
  final bool notFound;
  const AiCoderLookup({this.job,this.notFound=false});
}

class AiCoderBridge {
  AiCoderBridge(this.client);
  final http.Client client;

  Future<({int status, Map<String,dynamic> data})> _request(String method, {Map<String,String>? query, Map<String,String>? json}) async {
    final url=Uri.base.resolve(aiCoderRoute).replace(queryParameters:query);
    final request=http.Request(method,url)
      ..followRedirects=false
      ..headers['X-Requested-With']='XMLHttpRequest'
      ..headers['Accept']='application/json';
    if (json!=null) {
      request.headers['Content-Type']='application/json';
      request.body=jsonEncode(json);
    }
    final response=await client.send(request).timeout(const Duration(seconds:10));
    final contentType=response.headers['content-type']?.split(';').first.trim().toLowerCase();
    if (contentType!='application/json' || response.isRedirect ||
        (response.contentLength??0)>8192) throw const FormatException('Unexpected pilot response');
    Future<Map<String,dynamic>> read() async {
      final bytes=<int>[];
      await for(final chunk in response.stream) {
        if(bytes.length+chunk.length>8192) throw const FormatException('Oversized pilot response');
        bytes.addAll(chunk);
      }
      final data=jsonDecode(utf8.decode(bytes));
      if(data is! Map<String,dynamic>) throw const FormatException('Invalid pilot response');
      return data;
    }
    return (status:response.statusCode,data:await read().timeout(const Duration(seconds:10)));
  }
  Future<bool> ready() async {
    try {
      final r=await _request('GET',query:{'capability':'1'});
      return r.status==200 && r.data['version']==1 && r.data['ok']==true && r.data['task']==aiCoderTask && r.data['ready']==true;
    } catch (_) {return false;}
  }
  Future<AiCoderLookup> lookup(AiCoderPending pending) async {
    try {
      final r=await _request('GET',query:{'requestId':pending.requestId});
      if(r.status==404 && r.data['version']==1 && r.data['ok']==false && r.data['error']=='job_not_found') {
        return const AiCoderLookup(notFound:true);
      }
      if(r.status==200) return AiCoderLookup(job:AiCoderJob.parse(r.data,pending));
    } catch (_) {}
    return const AiCoderLookup();
  }
  Future<AiCoderJob?> submit(AiCoderPending pending) async {
    try {
      final r=await _request('POST',json:{
        'requestId':pending.requestId,'mode':pending.mode,'task':aiCoderTask,'command':aiCoderCommand,
      });
      if(r.status==200 || r.status==202) return AiCoderJob.parse(r.data,pending);
    } catch (_) {}
    // Unknown result: caller must retain receipt and explicitly query, never
    // automatically repeat a POST or generate a new request ID.
    return null;
  }
}
