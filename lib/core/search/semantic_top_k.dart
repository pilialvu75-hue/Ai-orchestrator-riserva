import 'dart:math' as math;

/// Precompute query prefix norms once, preserving historical cosine scoring.
class SemanticCosineScorer {
  SemanticCosineScorer(List<double> query)
      : _query = List<double>.of(query),
        _norms = List<double>.filled(query.length + 1, 0) {
    for (var i = 0; i < _query.length; i++) {
      _norms[i + 1] = _norms[i] + _query[i] * _query[i];
    }
    for (var i = 1; i < _norms.length; i++) {
      _norms[i] = math.sqrt(_norms[i]);
    }
  }

  final List<double> _query;
  final List<double> _norms;

  double score(List<double> vector, {bool allowPrefix = false}) {
    if (!allowPrefix && vector.length != _query.length) return 0;
    final len = math.min(vector.length, _query.length);
    final norm = _norms[len];
    if (norm <= 0 || !norm.isFinite) return 0;
    var dot = 0.0;
    var normB = 0.0;
    for (var i = 0; i < len; i++) {
      dot += _query[i] * vector[i];
      normB += vector[i] * vector[i];
    }
    if (normB <= 0 || !normB.isFinite) return 0;
    final result = dot / (norm * math.sqrt(normB));
    return result.isFinite ? result : 0;
  }
}

/// Exact bounded ranking. Binary search insertion; equal scores retain input
/// order. Only admitted candidates are materialized. Intended for small K.
class SemanticTopK<T> {
  SemanticTopK(this.limit);
  final int limit;
  final List<({double score, T value})> _entries = [];

  void offer(double score, T Function() build) {
    if (limit <= 0 || !score.isFinite || score <= 0) return;
    if (_entries.length == limit && score <= _entries.last.score) return;
    var low = 0;
    var high = _entries.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_entries[mid].score >= score) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (_entries.length == limit) _entries.removeLast();
    _entries.insert(low, (score: score, value: build()));
  }

  List<T> results() => _entries.map((entry) => entry.value).toList(growable: false);
}
