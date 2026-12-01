import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/search/semantic_top_k.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';

class LocalDocumentMatch {
  const LocalDocumentMatch({
    required this.documentId,
    required this.documentPath,
    required this.documentTitle,
    required this.chunkText,
    required this.score,
  });

  final String documentId;
  final String documentPath;
  final String documentTitle;
  final String chunkText;
  final double score;
}

class LocalDocumentIndexService {
  LocalDocumentIndexService({required DatabaseHelper databaseHelper})
      : _databaseHelper = databaseHelper;

  static const int _vectorSize = 96;
  static const int _chunkSizeChars = 900;
  static const int _chunkOverlapChars = 180;
  static const int _embeddingBatchSize = 16;
  static Future<void> _embeddingTail = Future<void>.value();

  final DatabaseHelper _databaseHelper;

  Future<int> indexDocument({
    required String filePath,
    String? documentId,
    bool replaceExistingPath = true,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw ArgumentError('Document not found: $filePath');
    }

    final text = (await _readDocumentText(file)).trim();
    if (text.isEmpty) {
      throw const FormatException('No readable text content found in document.');
    }

    final resolvedDocumentId = documentId?.trim().isNotEmpty == true
        ? documentId!.trim()
        : _deriveDocumentId(file);
    return indexExtractedText(
      documentId: resolvedDocumentId,
      documentPath: file.path,
      documentTitle: p.basename(file.path),
      text: text,
      replaceExistingPath: replaceExistingPath,
    );
  }

  /// Index only text supplied by a verified local parser (e.g. Android PDF).
  /// Do not pretend the legacy byte-scanning PDF helper is an extractor.
  Future<int> indexExtractedText({
    required String documentId,
    required String documentPath,
    required String documentTitle,
    required String text,
    bool replaceExistingPath = false,
  }) async {
    if (documentId.trim().isEmpty || documentPath.trim().isEmpty ||
        documentTitle.trim().isEmpty || text.trim().isEmpty) {
      throw const FormatException('Document index requires nonempty text and metadata.');
    }
    final resolvedDocumentId = documentId.trim();
    final chunks = _chunkText(text.trim());
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final db = await _databaseHelper.database;

    await db.transaction((txn) async {
      await txn.delete(
        AppConstants.tableDocumentChunks,
        where: replaceExistingPath
            ? '${AppConstants.colDocumentId} = ? OR ${AppConstants.colDocumentPath} = ?'
            : '${AppConstants.colDocumentId} = ?',
        whereArgs: replaceExistingPath
            ? <Object?>[resolvedDocumentId, documentPath]
            : <Object?>[resolvedDocumentId],
      );

      for (var start = 0; start < chunks.length; start += _embeddingBatchSize) {
        final end = math.min(start + _embeddingBatchSize, chunks.length);
        final vectors = await _embedBatch(chunks.sublist(start, end));
        for (var i = start; i < end; i++) {
          final vector = vectors[i - start];
          await txn.insert(
            AppConstants.tableDocumentChunks,
            {
              AppConstants.colId: '$resolvedDocumentId:$i',
              AppConstants.colDocumentId: resolvedDocumentId,
              AppConstants.colDocumentPath: documentPath,
              AppConstants.colDocumentTitle: documentTitle,
              AppConstants.colChunkIndex: i,
              AppConstants.colChunkText: chunks[i],
              AppConstants.colVectorJson: jsonEncode(vector),
              AppConstants.colTimestamp: timestamp,
            },
          );
        }
      }
    });

    return chunks.length;
  }

  Future<List<LocalDocumentMatch>> search(
    String query, {
    int limit = 6,
  }) async {
    final normalized = query.trim();
    if (normalized.isEmpty || limit <= 0) return const [];

    final queryVector = (await _embedBatch([normalized])).single;
    final scorer = SemanticCosineScorer(queryVector);
    final rows = await _databaseHelper.getAllDocumentChunks(limit: 4000);

    final scored = SemanticTopK<LocalDocumentMatch>(limit);
    for (final row in rows) {
      final vectorRaw = row[AppConstants.colVectorJson] as String? ?? '[]';
      final vector = _parseVector(vectorRaw);
      if (vector.isEmpty) continue;
      final score = scorer.score(vector, allowPrefix: true);
      scored.offer(score, () => LocalDocumentMatch(
          documentId: row[AppConstants.colDocumentId] as String? ?? '',
          documentPath: row[AppConstants.colDocumentPath] as String? ?? '',
          documentTitle: row[AppConstants.colDocumentTitle] as String? ?? '',
          chunkText: row[AppConstants.colChunkText] as String? ?? '',
          score: score,
        ),
      );
    }

    return scored.results();
  }

  Future<String> _readDocumentText(File file) async {
    final ext = p.extension(file.path).toLowerCase();
    if (ext == '.pdf') {
      final bytes = await file.readAsBytes();
      return _extractPdfText(bytes);
    }
    return file.readAsString();
  }

  String _extractPdfText(List<int> bytes) {
    final payload = latin1.decode(bytes, allowInvalid: true);
    final matches = RegExp(r'[\x20-\x7E]{5,}')
        .allMatches(payload)
        .map((m) => m.group(0) ?? '')
        .where((s) => s.trim().isNotEmpty)
        .toList(growable: false);
    return matches.join('\n');
  }

  String _deriveDocumentId(File file) {
    final path = file.path.toLowerCase();
    final fileStamp = file.lengthSync() ^ file.lastModifiedSync().millisecondsSinceEpoch;
    final seed = '$path::$fileStamp';
    return 'doc_${seed.hashCode.abs()}';
  }

  List<String> _chunkText(String text) {
    final chunks = <String>[];
    var start = 0;
    while (start < text.length) {
      final end = math.min(start + _chunkSizeChars, text.length);
      final chunk = text.substring(start, end).trim();
      if (chunk.isNotEmpty) chunks.add(chunk);
      if (end >= text.length) break;
      start = math.max(0, end - _chunkOverlapChars);
    }
    return chunks;
  }

  static Future<List<List<double>>> _embedBatch(List<String> texts) {
    final job = _embeddingTail.then(
      (_) => compute(_computeDocumentEmbeddings, texts,
          debugLabel: 'local_document_embedding'),
    );
    _embeddingTail = job.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return job;
  }

  List<double> _parseVector(String jsonVector) {
    try {
      final parsed = jsonDecode(jsonVector) as List<dynamic>;
      return parsed
          .map((value) => (value as num?)?.toDouble() ?? 0)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

}

// Native worker receives only text; the historical 96-dimensional algorithm
// and persisted vector encoding stay unchanged.
List<double> _embedDocumentText(String text) {
  final vector = List<double>.filled(LocalDocumentIndexService._vectorSize, 0);
  final tokens = RegExp(r"[a-zA-Z0-9_']+")
      .allMatches(text.toLowerCase())
      .map((m) => m.group(0)!)
      .where((token) => token.length >= 2);

  for (final token in tokens) {
    final hash = token.hashCode & 0x7fffffff;
    final idx = hash % LocalDocumentIndexService._vectorSize;
    final sign = (hash & 1) == 0 ? 1.0 : -1.0;
    vector[idx] += sign;
  }

  final norm = math.sqrt(vector.fold<double>(0, (sum, v) => sum + (v * v)));
  if (norm == 0) return vector;
  for (var i = 0; i < vector.length; i++) {
    vector[i] = vector[i] / norm;
  }
  return vector;
}

List<List<double>> _computeDocumentEmbeddings(List<String> texts) =>
    texts.map(_embedDocumentText).toList(growable: false);
