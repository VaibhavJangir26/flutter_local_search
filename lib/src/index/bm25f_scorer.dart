import 'dart:math' as math;

import '../storage/storage_records.dart';

/// BM25F relevance scorer that computes field-weighted Okapi BM25 scores
/// taking into account individual field weights, term match multipliers (exact/prefix/fuzzy),
/// document field length normalization, and Top-K min-heap selection.
class BM25FScorer {
  /// Controls non-linear term frequency saturation (typically between 1.2 and 2.0).
  final double k1;

  /// Default length normalization parameter b (0 = no length normalization, 1 = full normalization).
  final double b;

  const BM25FScorer({this.k1 = 1.2, this.b = 0.75});

  /// Calculates the Inverse Document Frequency (IDF) for a term.
  /// IDF = ln(1 + (N - df + 0.5) / (df + 0.5))
  double computeIdf(int totalDocs, int docFrequency) {
    if (totalDocs <= 0 || docFrequency <= 0) return 0.0;
    final numerator = totalDocs - docFrequency + 0.5;
    final denominator = docFrequency + 0.5;
    return math.log(1.0 + (numerator / denominator));
  }

  /// Scores matching documents using BM25F across all fields.
  ///
  /// Precomputes term IDF/multiplier constants outside the document loop and
  /// accumulates weighted term frequencies directly without intermediate posting lists.
  Map<String, double> scoreDocuments({
    required List<String> queryTerms,
    required List<PostingRecord> postings,
    required Map<String, Map<String, int>> docLengths,
    required Map<String, double> avgFieldLengths,
    required Map<String, double> fieldWeights,
    required Map<String, int> docFrequencies,
    required int totalDocs,
    Map<String, double> termMultipliers = const {},
  }) {
    if (postings.isEmpty || totalDocs <= 0 || queryTerms.isEmpty) {
      return const {};
    }

    // Precompute IDF * matchMultiplier once per active query term
    final activeTermWeights = <String, double>{};
    for (final term in queryTerms) {
      final df = docFrequencies[term] ?? 0;
      final idf = computeIdf(totalDocs, df);
      if (idf > 0.0) {
        final mult = termMultipliers[term] ?? 1.0;
        activeTermWeights[term] = mult * idf;
      }
    }
    if (activeTermWeights.isEmpty) return const {};

    // Fast flat path when scoring a single term (common exact single-word query)
    if (activeTermWeights.length == 1) {
      final entry = activeTermWeights.entries.first;
      final targetTerm = entry.key;
      final idfMult = entry.value;
      final docWeightedTf = <String, double>{};

      for (final p in postings) {
        if (p.term != targetTerm) continue;
        final field = p.field;
        final weight = fieldWeights[field] ?? 1.0;
        final lengths = docLengths[p.docId];
        final fieldLen = (lengths?[field] ?? p.termFrequency).toDouble();
        final avgLen = avgFieldLengths[field] ?? 1.0;
        final lenNorm = (avgLen > 0)
            ? (1.0 - b + b * (fieldLen / avgLen))
            : 1.0;
        final normFactor = lenNorm <= 0 ? 1.0 : lenNorm;

        docWeightedTf[p.docId] =
            (docWeightedTf[p.docId] ?? 0.0) +
            weight * (p.termFrequency / normFactor);
      }

      final scores = <String, double>{};
      for (final docEntry in docWeightedTf.entries) {
        final wtf = docEntry.value;
        final score = idfMult * (wtf / (k1 + wtf));
        if (score > 0) {
          scores[docEntry.key] = score;
        }
      }
      return scores;
    }

    // Multi-term accumulation: docId -> (term -> weightedTf)
    final docTermWtf = <String, Map<String, double>>{};
    for (final p in postings) {
      if (!activeTermWeights.containsKey(p.term)) continue;
      final field = p.field;
      final weight = fieldWeights[field] ?? 1.0;
      final lengths = docLengths[p.docId];
      final fieldLen = (lengths?[field] ?? p.termFrequency).toDouble();
      final avgLen = avgFieldLengths[field] ?? 1.0;
      final lenNorm = (avgLen > 0) ? (1.0 - b + b * (fieldLen / avgLen)) : 1.0;
      final normFactor = lenNorm <= 0 ? 1.0 : lenNorm;

      final termMap = docTermWtf.putIfAbsent(p.docId, () => {});
      termMap[p.term] =
          (termMap[p.term] ?? 0.0) + weight * (p.termFrequency / normFactor);
    }

    final scores = <String, double>{};
    for (final docEntry in docTermWtf.entries) {
      double totalDocScore = 0.0;
      for (final termEntry in docEntry.value.entries) {
        final idfMult = activeTermWeights[termEntry.key]!;
        final wtf = termEntry.value;
        totalDocScore += idfMult * (wtf / (k1 + wtf));
      }
      if (totalDocScore > 0) {
        scores[docEntry.key] = totalDocScore;
      }
    }

    return scores;
  }

  /// Selects the top `[offset, offset + limit)` entries ordered by
  /// `(score DESC, docId ASC)` using a bounded O(N log K) min-heap instead of
  /// allocating and sorting the entire result set on broad queries.
  List<MapEntry<String, double>> selectTopK(
    Map<String, double> scores, {
    required int limit,
    int offset = 0,
  }) {
    if (scores.isEmpty || limit <= 0) return const [];
    final safeOffset = offset < 0 ? 0 : offset;
    final k = safeOffset + limit;

    // If result count is small relative to k, direct sort is faster and simpler
    if (scores.length <= k * 2) {
      final sorted = scores.entries.toList()..sort(_compareDesc);
      if (safeOffset >= sorted.length) return const [];
      return sorted.skip(safeOffset).take(limit).toList();
    }

    final heap = <MapEntry<String, double>>[];

    for (final entry in scores.entries) {
      if (heap.length < k) {
        heap.add(entry);
        _siftUpMin(heap, heap.length - 1);
      } else if (_isBetterThan(entry, heap[0])) {
        heap[0] = entry;
        _siftDownMin(heap, 0);
      }
    }

    heap.sort(_compareDesc);
    if (safeOffset >= heap.length) return const [];
    return heap.sublist(safeOffset, math.min(heap.length, k));
  }

  static int _compareDesc(
    MapEntry<String, double> a,
    MapEntry<String, double> b,
  ) {
    final scoreCmp = b.value.compareTo(a.value);
    return scoreCmp != 0 ? scoreCmp : a.key.compareTo(b.key);
  }

  /// Returns `true` if [a] ranks strictly higher than [b] in `(score DESC, docId ASC)`.
  static bool _isBetterThan(
    MapEntry<String, double> a,
    MapEntry<String, double> b,
  ) {
    if (a.value > b.value) return true;
    if (a.value < b.value) return false;
    return a.key.compareTo(b.key) < 0;
  }

  static void _siftUpMin(List<MapEntry<String, double>> heap, int idx) {
    var i = idx;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      // Parent stays worst of the top-k: if heap[i] is worse than parent, swap up
      if (_isBetterThan(heap[parent], heap[i])) {
        final tmp = heap[i];
        heap[i] = heap[parent];
        heap[parent] = tmp;
        i = parent;
      } else {
        break;
      }
    }
  }

  static void _siftDownMin(List<MapEntry<String, double>> heap, int idx) {
    var i = idx;
    final len = heap.length;
    while (true) {
      final left = (i << 1) + 1;
      final right = left + 1;
      var worst = i;

      if (left < len && _isBetterThan(heap[worst], heap[left])) {
        worst = left;
      }
      if (right < len && _isBetterThan(heap[worst], heap[right])) {
        worst = right;
      }
      if (worst == i) break;

      final tmp = heap[i];
      heap[i] = heap[worst];
      heap[worst] = tmp;
      i = worst;
    }
  }
}
