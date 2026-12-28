import 'dart:convert';

import '../analyzer/text_analyzer.dart';
import '../filter/facet_engine.dart';
import '../index/bm25f_scorer.dart';
import '../index/fuzzy_matcher.dart';
import '../index/inverted_index.dart';
import '../index/phrase_matcher.dart';
import '../index/prefix_matcher.dart';
import '../models/search_cancellation.dart';
import '../models/search_options.dart';
import '../models/search_response.dart';
import '../models/search_sort.dart';
import '../query/search_query.dart';
import '../storage/storage_adapter.dart';
import '../storage/storage_records.dart';

/// Serializable search request passed into [SearchCoreExecutor] or [IsolateWorker].
class RawSearchRequest {
  final String rawQueryText;
  final SearchQuery query;
  final SearchOptions options;
  final List<String> facets;

  const RawSearchRequest({
    required this.rawQueryText,
    required this.query,
    required this.options,
    required this.facets,
  });
}

/// Serializable search hit returned by [SearchCoreExecutor].
class RawSearchHit {
  final String docId;
  final String payloadJson;
  final double score;

  const RawSearchHit({
    required this.docId,
    required this.payloadJson,
    required this.score,
  });
}

/// Serializable search result returned by [SearchCoreExecutor].
class RawSearchResult {
  final String queryText;
  final List<RawSearchHit> hits;
  final int totalHits;
  final Map<String, Map<String, int>> facetCounts;
  final Set<String> matchedTerms;
  final int queryTimeMs;
  final String? nextCursor;

  const RawSearchResult({
    required this.queryText,
    required this.hits,
    required this.totalHits,
    required this.facetCounts,
    required this.matchedTerms,
    required this.queryTimeMs,
    this.nextCursor,
  });
}

class _NodeEvaluation {
  final Map<String, double> scores;
  final Set<String> matchedTerms;

  const _NodeEvaluation(this.scores, this.matchedTerms);
}

class _SearchCursor {
  final double score;
  final String docId;

  const _SearchCursor(this.score, this.docId);

  static String encode(double score, String docId) {
    final payload = jsonEncode({'s': score, 'id': docId});
    return base64Url.encode(utf8.encode(payload));
  }

  static _SearchCursor? decode(String? cursor) {
    if (cursor == null || cursor.isEmpty) return null;
    try {
      final decoded = jsonDecode(utf8.decode(base64Url.decode(cursor)));
      if (decoded is! Map<String, dynamic>) return null;
      final score = decoded['s'];
      final docId = decoded['id'];
      if (score is num && docId is String) {
        return _SearchCursor(score.toDouble(), docId);
      }
      return null;
    } catch (_) {
      throw FormatException('Invalid search pagination cursor: "$cursor"');
    }
  }
}

/// Shared, storage-agnostic indexing and query execution engine.
/// Used identically on the main isolate (for memory/test adapters) and inside
/// the background [IsolateWorker] (for persistent SQLite WAL files).
class SearchCoreExecutor {
  static const String _metaFieldWeightsKey = '_internal_field_weights';
  static const int defaultDocLengthCacheCapacity = 16384;

  final StorageAdapter storage;
  final TextAnalyzer analyzer;
  final BM25FScorer scorer;
  final PrefixMatcher prefixMatcher;
  final PhraseMatcher phraseMatcher;
  final FacetEngine facetEngine;
  final int docLengthCacheCapacity;

  Map<String, double>? _cachedFieldWeights;
  final Map<String, Map<String, int>> _docLengthsLru = {};

  SearchCoreExecutor({
    required this.storage,
    required this.analyzer,
    required this.scorer,
    this.prefixMatcher = const PrefixMatcher(),
    this.phraseMatcher = const PhraseMatcher(),
    this.facetEngine = const FacetEngine(),
    this.docLengthCacheCapacity = defaultDocLengthCacheCapacity,
  });

  /// Number of document field-length entries currently cached in memory.
  int get docLengthCacheSize => _docLengthsLru.length;

  void _putDocLengthInCache(String docId, Map<String, int> lengths) {
    if (docLengthCacheCapacity <= 0) return;
    _docLengthsLru.remove(docId);
    _docLengthsLru[docId] = lengths;
    if (_docLengthsLru.length > docLengthCacheCapacity) {
      _docLengthsLru.remove(_docLengthsLru.keys.first);
    }
  }

  Future<Map<String, Map<String, int>>> _getDocLengths(
    List<String> docIds,
  ) async {
    if (docIds.isEmpty) return const {};
    if (docLengthCacheCapacity <= 0) {
      return storage.getDocumentFieldLengths(docIds);
    }

    final result = <String, Map<String, int>>{};
    final missingIds = <String>[];

    for (final docId in docIds) {
      final cached = _docLengthsLru.remove(docId);
      if (cached != null) {
        _docLengthsLru[docId] = cached;
        result[docId] = cached;
      } else {
        missingIds.add(docId);
      }
    }

    if (missingIds.isNotEmpty) {
      final fetched = await storage.getDocumentFieldLengths(missingIds);
      for (final entry in fetched.entries) {
        _putDocLengthInCache(entry.key, entry.value);
        result[entry.key] = _docLengthsLru[entry.key] ?? entry.value;
      }
    }

    return result;
  }

  /// Indexes a batch of [RawDocumentInput]s atomically, collapsing duplicate
  /// IDs within the batch and optionally skipping unchanged documents.
  Future<BatchIndexReport> indexBatch(
    List<RawDocumentInput> inputs, {
    bool skipUnchanged = false,
  }) async {
    if (inputs.isEmpty) {
      return const BatchIndexReport(indexedCount: 0);
    }

    // Deduplicate incoming IDs, keeping the latest occurrence while preserving final order.
    final dedupMap = <String, RawDocumentInput>{};
    for (final input in inputs) {
      dedupMap.remove(input.docId);
      dedupMap[input.docId] = input;
    }
    final deduped = dedupMap.values.toList();
    final deduplicatedCount = inputs.length - deduped.length;

    List<RawDocumentInput> toIndex = deduped;
    int skippedCount = 0;

    if (skipUnchanged) {
      final existingHashes = await storage.getDocumentHashes(
        deduped.map((e) => e.docId).toList(),
      );
      if (existingHashes.isNotEmpty) {
        toIndex = <RawDocumentInput>[];
        for (final input in deduped) {
          final existingHash = existingHashes[input.docId];
          if (existingHash != null &&
              existingHash == input.computeContentHash()) {
            skippedCount++;
          } else {
            toIndex.add(input);
          }
        }
      }
    }

    if (toIndex.isEmpty) {
      return BatchIndexReport(
        indexedCount: 0,
        skippedCount: skippedCount,
        deduplicatedCount: deduplicatedCount,
      );
    }

    final builder = InvertedIndexBuilder(analyzer);
    final built = builder.buildBatch(toIndex);

    await storage.saveBatch(
      documents: built.documents,
      postings: built.postings,
      facets: built.facets,
    );

    for (final doc in built.documents) {
      _putDocLengthInCache(doc.docId, doc.fieldLengths);
    }

    if (built.fieldWeights.isNotEmpty) {
      final existing = await _loadFieldWeights();
      final merged = Map<String, double>.from(existing)
        ..addAll(built.fieldWeights);
      _cachedFieldWeights = merged;
      await storage.saveMetadata(_metaFieldWeightsKey, jsonEncode(merged));
    }

    return BatchIndexReport(
      indexedCount: toIndex.length,
      skippedCount: skippedCount,
      deduplicatedCount: deduplicatedCount,
    );
  }

  /// Removes a single document by ID.
  Future<void> remove(String docId) async {
    await storage.deleteDocument(docId);
    _docLengthsLru.remove(docId);
  }

  /// Removes multiple documents by ID in one atomic transaction.
  Future<void> removeBatch(List<String> docIds) async {
    await storage.deleteDocuments(docIds);
    for (final docId in docIds) {
      _docLengthsLru.remove(docId);
    }
  }

  /// Saves a metadata entry.
  Future<void> saveMetadata(String key, String value) =>
      storage.saveMetadata(key, value);

  /// Retrieves a metadata entry.
  Future<String?> getMetadata(String key) => storage.getMetadata(key);

  /// Deletes a metadata entry.
  Future<void> deleteMetadata(String key) => storage.deleteMetadata(key);

  /// Clears all documents, index terms, postings, and cached field weights.
  Future<void> clear() async {
    _cachedFieldWeights = null;
    _docLengthsLru.clear();
    await storage.clear();
  }

  Future<Map<String, double>> _loadFieldWeights() async {
    if (_cachedFieldWeights != null) return _cachedFieldWeights!;
    final raw = await storage.getMetadata(_metaFieldWeightsKey);
    if (raw == null || raw.isEmpty) {
      _cachedFieldWeights = {};
      return _cachedFieldWeights!;
    }
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    _cachedFieldWeights = decoded.map(
      (k, v) => MapEntry(k, (v as num).toDouble()),
    );
    return _cachedFieldWeights!;
  }

  void _checkCancelled(bool Function()? isCancelled) {
    if (isCancelled != null && isCancelled()) {
      throw const SearchCancelledException();
    }
  }

  /// Executes a structured [RawSearchRequest] and returns ranked raw hits + facets.
  Future<RawSearchResult> executeSearch(
    RawSearchRequest request, {
    bool Function()? isCancelled,
  }) async {
    _checkCancelled(isCancelled);
    final stopwatch = Stopwatch()..start();

    final filters = request.query.filters;
    final matchingFilterIds = await facetEngine.evaluateFilters(
      storage,
      filters,
    );
    _checkCancelled(isCancelled);

    final totalDocs = await storage.getDocumentCount();
    _checkCancelled(isCancelled);

    if (totalDocs == 0 || (filters.isNotEmpty && matchingFilterIds.isEmpty)) {
      stopwatch.stop();
      return RawSearchResult(
        queryText: request.rawQueryText,
        hits: const [],
        totalHits: 0,
        facetCounts: {for (final f in request.facets) f: const {}},
        matchedTerms: const {},
        queryTimeMs: stopwatch.elapsedMilliseconds,
      );
    }

    final fieldWeights = await _loadFieldWeights();
    final totalFieldLengths = await storage.getFieldTotalLengths();
    _checkCancelled(isCancelled);

    final avgFieldLengths = <String, double>{
      for (final entry in totalFieldLengths.entries)
        entry.key: totalDocs > 0 ? entry.value / totalDocs : 1.0,
    };

    final root = request.query.root;
    late Map<String, double> docScores;
    final matchedTerms = <String>{};

    if (root == null) {
      // No text query: return all documents matching filters
      docScores = {for (final id in matchingFilterIds) id: 1.0};
    } else {
      final evaluation = await _evaluateNode(
        node: root,
        options: request.options,
        allowedDocIds: filters.isNotEmpty ? matchingFilterIds : null,
        allFilterMatchedIds: matchingFilterIds,
        totalDocs: totalDocs,
        avgFieldLengths: avgFieldLengths,
        fieldWeights: fieldWeights,
        isCancelled: isCancelled,
      );
      docScores = evaluation.scores;
      matchedTerms.addAll(evaluation.matchedTerms);
    }

    _checkCancelled(isCancelled);

    // Apply structured filter boundary
    if (filters.isNotEmpty) {
      docScores.removeWhere((docId, _) => !matchingFilterIds.contains(docId));
    }

    final totalHits = docScores.length;
    final limit = request.options.limit < 0 ? 0 : request.options.limit;
    final offset = request.options.offset < 0 ? 0 : request.options.offset;
    final parsedCursor = _SearchCursor.decode(request.options.cursor);
    final sortCriteria = request.options.sortBy;
    final hasFieldSort = sortCriteria.any((s) => s.type == SortFieldType.field);

    // Preload documents once when sorting by structured fields so we reuse them for hits
    Map<String, DocumentRecord>? prefetchedDocMap;
    if (hasFieldSort) {
      final candidateDocs = await storage.getDocuments(docScores.keys.toList());
      _checkCancelled(isCancelled);
      prefetchedDocMap = {for (final d in candidateDocs) d.docId: d};
    }

    int compareEntries(MapEntry<String, double> a, MapEntry<String, double> b) {
      for (final criterion in sortCriteria) {
        int cmp = 0;
        if (criterion.type == SortFieldType.relevance) {
          cmp = criterion.descending
              ? b.value.compareTo(a.value)
              : a.value.compareTo(b.value);
        } else if (criterion.field != null && prefetchedDocMap != null) {
          final fieldName = criterion.field!;
          final valA = prefetchedDocMap[a.key]?.structuredData[fieldName];
          final valB = prefetchedDocMap[b.key]?.structuredData[fieldName];
          cmp = _compareFieldValues(
            valA,
            valB,
            descending: criterion.descending,
          );
        }
        if (cmp != 0) return cmp;
      }
      // Deterministic final tie-breaker
      return a.key.compareTo(b.key);
    }

    final List<MapEntry<String, double>> pagedEntries;
    final bool hasMore;

    if (parsedCursor != null) {
      final sortedEntries = docScores.entries.toList()
        ..sort(
          sortCriteria.isEmpty
              ? (a, b) {
                  final scoreCmp = b.value.compareTo(a.value);
                  return scoreCmp != 0 ? scoreCmp : a.key.compareTo(b.key);
                }
              : compareEntries,
        );
      final anchorIdx = sortedEntries.indexWhere(
        (e) => e.key == parsedCursor.docId,
      );
      final List<MapEntry<String, double>> afterCursor;
      if (anchorIdx != -1) {
        // Prefer exact anchor docId when still present so corpus IDF/avgLen
        // shifts from concurrent inserts do not invalidate raw score cursors.
        afterCursor = sortedEntries.sublist(anchorIdx + 1);
      } else if (sortCriteria.isEmpty) {
        afterCursor = sortedEntries.where((entry) {
          if (entry.value < parsedCursor.score) return true;
          if (entry.value == parsedCursor.score) {
            return entry.key.compareTo(parsedCursor.docId) > 0;
          }
          return false;
        }).toList();
      } else {
        afterCursor = const [];
      }
      pagedEntries = afterCursor.take(limit).toList();
      hasMore = afterCursor.length > pagedEntries.length;
    } else if (sortCriteria.isEmpty) {
      // Fast Top-K bounded min-heap avoids full O(N log N) sort on broad queries
      pagedEntries = scorer.selectTopK(docScores, limit: limit, offset: offset);
      hasMore = (offset + pagedEntries.length) < totalHits;
    } else {
      final sortedEntries = docScores.entries.toList()..sort(compareEntries);
      pagedEntries = sortedEntries.skip(offset).take(limit).toList();
      hasMore = (offset + pagedEntries.length) < totalHits;
    }

    final nextCursor = hasMore && pagedEntries.isNotEmpty
        ? _SearchCursor.encode(pagedEntries.last.value, pagedEntries.last.key)
        : null;

    final Map<String, DocumentRecord> docMap;
    if (prefetchedDocMap != null) {
      docMap = prefetchedDocMap;
    } else {
      final pagedIds = pagedEntries.map((e) => e.key).toList();
      final docs = await storage.getDocuments(pagedIds);
      _checkCancelled(isCancelled);
      docMap = {for (final d in docs) d.docId: d};
    }

    final hits = <RawSearchHit>[];
    for (final entry in pagedEntries) {
      final doc = docMap[entry.key];
      if (doc == null) continue;
      hits.add(
        RawSearchHit(
          docId: entry.key,
          payloadJson: doc.payloadJson,
          score: entry.value,
        ),
      );
    }

    // Aggregate facets across matching documents
    Map<String, Map<String, int>> facetCounts = const {};
    if (request.facets.isNotEmpty) {
      facetCounts = await facetEngine.aggregate(
        storage,
        request.facets,
        matchingDocIds: docScores.keys.toSet(),
      );
      _checkCancelled(isCancelled);
    }

    stopwatch.stop();

    return RawSearchResult(
      queryText: request.rawQueryText,
      hits: hits,
      totalHits: totalHits,
      facetCounts: facetCounts,
      matchedTerms: matchedTerms,
      queryTimeMs: stopwatch.elapsedMilliseconds,
      nextCursor: nextCursor,
    );
  }

  static int _compareFieldValues(
    dynamic a,
    dynamic b, {
    required bool descending,
  }) {
    if (a == null && b == null) return 0;
    // Always place null/missing values last (SQL NULLS LAST semantics)
    if (a == null) return 1;
    if (b == null) return -1;

    final int baseCmp;
    if (a is num && b is num) {
      baseCmp = a.compareTo(b);
    } else if (a is bool && b is bool) {
      baseCmp = (a ? 1 : 0).compareTo(b ? 1 : 0);
    } else {
      baseCmp = a.toString().toLowerCase().compareTo(
        b.toString().toLowerCase(),
      );
    }
    return descending ? -baseCmp : baseCmp;
  }

  Future<_NodeEvaluation> _evaluateNode({
    required QueryNode node,
    required SearchOptions options,
    required Set<String>? allowedDocIds,
    required Set<String> allFilterMatchedIds,
    required int totalDocs,
    required Map<String, double> avgFieldLengths,
    required Map<String, double> fieldWeights,
    bool Function()? isCancelled,
  }) async {
    _checkCancelled(isCancelled);
    switch (node) {
      case MatchQueryNode(:final text):
        return _evaluateMatch(
          text: text,
          options: options,
          allowedDocIds: allowedDocIds,
          totalDocs: totalDocs,
          avgFieldLengths: avgFieldLengths,
          fieldWeights: fieldWeights,
          isCancelled: isCancelled,
        );

      case PhraseQueryNode(:final phrase, :final slop):
        return _evaluatePhrase(
          phrase: phrase,
          slop: slop,
          allowedDocIds: allowedDocIds,
          totalDocs: totalDocs,
          avgFieldLengths: avgFieldLengths,
          fieldWeights: fieldWeights,
          isCancelled: isCancelled,
        );

      case OrQueryNode(:final children):
        final combinedScores = <String, double>{};
        final combinedTerms = <String>{};
        for (final child in children) {
          final res = await _evaluateNode(
            node: child,
            options: options,
            allowedDocIds: allowedDocIds,
            allFilterMatchedIds: allFilterMatchedIds,
            totalDocs: totalDocs,
            avgFieldLengths: avgFieldLengths,
            fieldWeights: fieldWeights,
            isCancelled: isCancelled,
          );
          combinedTerms.addAll(res.matchedTerms);
          for (final entry in res.scores.entries) {
            combinedScores[entry.key] =
                (combinedScores[entry.key] ?? 0.0) + entry.value;
          }
        }
        return _NodeEvaluation(combinedScores, combinedTerms);

      case AndQueryNode(:final children):
        final positiveNodes = children
            .where((c) => c is! NotQueryNode)
            .toList();
        final notNodes = children.whereType<NotQueryNode>().toList();

        Map<String, double>? currentScores;
        final combinedTerms = <String>{};

        if (positiveNodes.isEmpty) {
          currentScores = {for (final id in allFilterMatchedIds) id: 1.0};
        } else {
          for (final child in positiveNodes) {
            final res = await _evaluateNode(
              node: child,
              options: options,
              allowedDocIds: currentScores == null
                  ? allowedDocIds
                  : currentScores.keys.toSet(),
              allFilterMatchedIds: allFilterMatchedIds,
              totalDocs: totalDocs,
              avgFieldLengths: avgFieldLengths,
              fieldWeights: fieldWeights,
              isCancelled: isCancelled,
            );
            combinedTerms.addAll(res.matchedTerms);

            if (currentScores == null) {
              currentScores = Map<String, double>.from(res.scores);
            } else {
              currentScores.removeWhere(
                (docId, _) => !res.scores.containsKey(docId),
              );
              for (final docId in currentScores.keys.toList()) {
                currentScores[docId] =
                    currentScores[docId]! + res.scores[docId]!;
              }
            }

            if (currentScores.isEmpty) {
              return const _NodeEvaluation({}, {});
            }
          }
        }

        final resolvedScores = currentScores ?? <String, double>{};

        for (final notNode in notNodes) {
          final excludedRes = await _evaluateNode(
            node: notNode.child,
            options: options,
            allowedDocIds: resolvedScores.keys.toSet(),
            allFilterMatchedIds: allFilterMatchedIds,
            totalDocs: totalDocs,
            avgFieldLengths: avgFieldLengths,
            fieldWeights: fieldWeights,
            isCancelled: isCancelled,
          );
          for (final excludedId in excludedRes.scores.keys) {
            resolvedScores.remove(excludedId);
          }
        }

        return _NodeEvaluation(resolvedScores, combinedTerms);

      case NotQueryNode(:final child):
        final excludedRes = await _evaluateNode(
          node: child,
          options: options,
          allowedDocIds: allowedDocIds,
          allFilterMatchedIds: allFilterMatchedIds,
          totalDocs: totalDocs,
          avgFieldLengths: avgFieldLengths,
          fieldWeights: fieldWeights,
          isCancelled: isCancelled,
        );
        final surviving = <String, double>{};
        for (final id in allFilterMatchedIds) {
          if (!excludedRes.scores.containsKey(id)) {
            surviving[id] = 1.0;
          }
        }
        return _NodeEvaluation(surviving, const {});
    }
  }

  Future<_NodeEvaluation> _evaluateMatch({
    required String text,
    required SearchOptions options,
    required Set<String>? allowedDocIds,
    required int totalDocs,
    required Map<String, double> avgFieldLengths,
    required Map<String, double> fieldWeights,
    bool Function()? isCancelled,
  }) async {
    _checkCancelled(isCancelled);
    final tokens = analyzer.analyze(text);
    final queryTerms = tokens.map((t) => t.term).toSet().toList();
    if (queryTerms.isEmpty) {
      return const _NodeEvaluation({}, {});
    }

    final matchedPostings = <PostingRecord>[];
    final termMultipliers = <String, double>{};
    final alreadyFetchedTerms = <String>{};

    void recordMultiplier(String term, double multiplier) {
      final existing = termMultipliers[term];
      if (existing == null || multiplier > existing) {
        termMultipliers[term] = multiplier;
      }
    }

    // 1. Exact matches (weight = 1.0)
    final exactPostings = await storage.getPostingsForTerms(
      queryTerms,
      includePositions: false,
      allowedDocIds: allowedDocIds,
    );
    _checkCancelled(isCancelled);
    for (final p in exactPostings) {
      matchedPostings.add(p);
      recordMultiplier(p.term, 1.0);
      alreadyFetchedTerms.add(p.term);
    }

    // 2. Prefix matches (weight = 0.85)
    if (options.prefix) {
      for (final qTerm in queryTerms) {
        _checkCancelled(isCancelled);
        final prefixPostings = await prefixMatcher.matchPrefix(
          storage,
          qTerm,
          includePositions: false,
          allowedDocIds: allowedDocIds,
        );
        for (final p in prefixPostings) {
          if (p.term == qTerm) continue;
          matchedPostings.add(p);
          recordMultiplier(p.term, PrefixMatcher.defaultPrefixWeight);
          alreadyFetchedTerms.add(p.term);
        }
      }
    }

    // 3. Two-step fuzzy matches: evaluate edit distance over lightweight term
    // strings first, then fetch postings only for terms that actually match.
    if (options.fuzzy && options.maxEditDistance > 0) {
      final fuzzyTermsToFetch = <String>{};
      final windowTermsCache = <String, List<String>>{};

      for (final qTerm in queryTerms) {
        _checkCancelled(isCancelled);
        final rawMin = qTerm.length - options.maxEditDistance;
        final minLen = rawMin < 1 ? 1 : rawMin;
        final maxLen = qTerm.length + options.maxEditDistance;
        final cacheKey = '$minLen:$maxLen';
        final candidateTerms = windowTermsCache[cacheKey] ??= await storage
            .getTermsInLengthWindow(minLen, maxLen);

        for (final candidateTerm in candidateTerms) {
          if (candidateTerm == qTerm) continue;
          final dist = FuzzyMatcher.matchDistance(
            qTerm,
            candidateTerm,
            maxDistance: options.maxEditDistance,
          );
          if (dist != null) {
            recordMultiplier(
              candidateTerm,
              FuzzyMatcher.weightForDistance(dist),
            );
            if (!alreadyFetchedTerms.contains(candidateTerm)) {
              fuzzyTermsToFetch.add(candidateTerm);
            }
          }
        }
      }

      if (fuzzyTermsToFetch.isNotEmpty) {
        _checkCancelled(isCancelled);
        final fuzzyPostings = await storage.getPostingsForTerms(
          fuzzyTermsToFetch.toList(),
          includePositions: false,
          allowedDocIds: allowedDocIds,
        );
        matchedPostings.addAll(fuzzyPostings);
      }
    }

    if (matchedPostings.isEmpty) {
      return const _NodeEvaluation({}, {});
    }

    final filteredPostings = allowedDocIds != null
        ? matchedPostings.where((p) => allowedDocIds.contains(p.docId)).toList()
        : matchedPostings;

    if (filteredPostings.isEmpty) {
      return const _NodeEvaluation({}, {});
    }

    final seenPostings = <String>{};
    final dedupedPostings = <PostingRecord>[];
    for (final p in filteredPostings) {
      final key = '${p.term}\u0000${p.docId}\u0000${p.field}';
      if (seenPostings.add(key)) {
        dedupedPostings.add(p);
      }
    }

    final candidateIds = dedupedPostings.map((p) => p.docId).toSet().toList();
    final docLengths = await _getDocLengths(candidateIds);
    _checkCancelled(isCancelled);

    final matchedTerms = termMultipliers.keys.toList();
    final docFrequencies = await storage.getDocFrequencies(matchedTerms);
    _checkCancelled(isCancelled);

    final scores = scorer.scoreDocuments(
      queryTerms: matchedTerms,
      postings: dedupedPostings,
      docLengths: docLengths,
      avgFieldLengths: avgFieldLengths,
      fieldWeights: fieldWeights,
      docFrequencies: docFrequencies,
      totalDocs: totalDocs,
      termMultipliers: termMultipliers,
    );

    return _NodeEvaluation(scores, termMultipliers.keys.toSet());
  }

  Future<_NodeEvaluation> _evaluatePhrase({
    required String phrase,
    required int slop,
    required Set<String>? allowedDocIds,
    required int totalDocs,
    required Map<String, double> avgFieldLengths,
    required Map<String, double> fieldWeights,
    bool Function()? isCancelled,
  }) async {
    _checkCancelled(isCancelled);
    final tokens = analyzer.analyze(phrase);
    final orderedTerms = tokens.map((t) => t.term).toList();
    if (orderedTerms.isEmpty) {
      return const _NodeEvaluation({}, {});
    }

    final uniqueTerms = orderedTerms.toSet().toList();
    final postings = await storage.getPostingsForTerms(
      uniqueTerms,
      allowedDocIds: allowedDocIds,
    );
    _checkCancelled(isCancelled);

    final filteredPostings = allowedDocIds != null
        ? postings.where((p) => allowedDocIds.contains(p.docId)).toList()
        : postings;

    final matchedDocIds = phraseMatcher.matchPhraseDocIds(
      phraseTerms: orderedTerms,
      postings: filteredPostings,
      slop: slop,
    );

    if (matchedDocIds.isEmpty) {
      return const _NodeEvaluation({}, {});
    }

    final phrasePostings = filteredPostings
        .where((p) => matchedDocIds.contains(p.docId))
        .toList();

    final docLengths = await _getDocLengths(matchedDocIds.toList());
    final docFrequencies = await storage.getDocFrequencies(uniqueTerms);
    _checkCancelled(isCancelled);

    final scores = scorer.scoreDocuments(
      queryTerms: uniqueTerms,
      postings: phrasePostings,
      docLengths: docLengths,
      avgFieldLengths: avgFieldLengths,
      fieldWeights: fieldWeights,
      docFrequencies: docFrequencies,
      totalDocs: totalDocs,
    );

    return _NodeEvaluation(scores, uniqueTerms.toSet());
  }
}
