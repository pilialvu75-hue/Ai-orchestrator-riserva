import 'dart:convert';

import 'package:ai_orchestrator/core/config/app/app_constants.dart';
import 'package:ai_orchestrator/core/database/database_helper.dart';
import 'package:ai_orchestrator/core/search/semantic_top_k.dart';
import 'package:uuid/uuid.dart';

class SemanticChunkMatch {
  const SemanticChunkMatch({
    required this.documentPath,
    required this.documentTitle,
    required this.chunkIndex,
    required this.chunkText,
    required this.score,
  });

  final String documentPath;
  final String documentTitle;
  final int chunkIndex;
  final String chunkText;
  final double score;
}

class SemanticWorkspaceIndex {
  SemanticWorkspaceIndex({
    required DatabaseHelper databaseHelper,
  }) : _databaseHelper = databaseHelper;

  static const _uuid = Uuid();
  final DatabaseHelper _databaseHelper;

  Future<void> upsertChunk({
    required String workspaceId,
    required String documentPath,
    String? documentTitle,
    required int chunkIndex,
    required String chunkText,
    required List<double> vector,
  }) async {
    await _databaseHelper.insertDocumentChunk(<String, dynamic>{
      AppConstants.colId: _uuid.v4(),
      AppConstants.colDocumentId: workspaceId,
      AppConstants.colDocumentPath: documentPath,
      AppConstants.colDocumentTitle:
          (documentTitle != null && documentTitle.trim().isNotEmpty)
              ? documentTitle.trim()
              : documentPath.split('/').last,
      AppConstants.colChunkIndex: chunkIndex,
      AppConstants.colChunkText: chunkText,
      AppConstants.colVectorJson: jsonEncode(vector),
      AppConstants.colTimestamp: DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> clearWorkspace(String workspaceId) {
    return _databaseHelper.clearDocumentChunksByDocumentId(workspaceId);
  }

  Future<List<SemanticChunkMatch>> search({
    required List<double> queryVector,
    String? workspaceId,
    int topK = 6,
  }) async {
    if (topK <= 0 || queryVector.isEmpty) return const [];
    final scorer = SemanticCosineScorer(queryVector);
    final rows = await _databaseHelper.rankDocumentChunks(
      documentId: workspaceId,
      topK: topK,
      score: (encoded) => scorer.score(_decodeVector(encoded)),
    );
    return [
      for (final match in rows)
        SemanticChunkMatch(
          documentPath: match.row[AppConstants.colDocumentPath] as String? ?? '',
          documentTitle: match.row[AppConstants.colDocumentTitle] as String? ?? '',
          chunkIndex: match.row[AppConstants.colChunkIndex] as int? ?? 0,
          chunkText: match.row[AppConstants.colChunkText] as String? ?? '',
          score: match.score,
        ),
    ];
  }

  List<double> _decodeVector(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is! List) return const <double>[];
      return decoded
          .whereType<num>()
          .map((value) => value.toDouble())
          .toList(growable: false);
    } catch (_) {
      return const <double>[];
    }
  }

}
