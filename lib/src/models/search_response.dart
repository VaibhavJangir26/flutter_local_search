import '../index/highlighter.dart';

/// A single matching item in the search results.
class SearchHit<T> {
  /// The original hydrated entity of type [T].
  final T item;

  /// The unique document identifier.
  final String id;

  /// The relevance score computed by BM25F ranking.
  final double score;

  /// Highlighted snippets keyed by field name.
  final Map<String, List<String>> highlights;

  /// Plain-text contextual excerpts keyed by field name.
  final Map<String, List<String>> snippets;

  /// Exact whole-word match character offsets keyed by field name.
  final Map<String, List<HighlightMatch>> highlightPositions;

  const SearchHit({
    required this.item,
    required this.id,
    required this.score,
    this.highlights = const {},
    this.snippets = const {},
    this.highlightPositions = const {},
  });
}

/// Summary report returned after indexing or updating a batch of documents.
class BatchIndexReport {
  /// Number of documents written or updated in storage.
  final int indexedCount;

  /// Number of documents skipped because their content hash matched storage.
  final int skippedCount;

  /// Number of duplicate document IDs collapsed within incoming batches.
  final int deduplicatedCount;

  const BatchIndexReport({
    required this.indexedCount,
    this.skippedCount = 0,
    this.deduplicatedCount = 0,
  });
}

/// The complete response returned from a search query.
class SearchResponse<T> {
  /// The raw query string that produced this response.
  final String query;

  /// Ordered list of search hits, ranked by relevance score descending.
  final List<SearchHit<T>> hits;

  /// Total count of documents matching the search criteria (before pagination limit).
  final int totalHits;

  /// Aggregated facet counts keyed by field name, then facet value.
  /// Example: `{'brand': {'Apple': 12, 'Samsung': 8}}`
  final Map<String, Map<String, int>> facetCounts;

  /// Search execution latency in milliseconds.
  final int queryTimeMs;

  /// Opaque cursor for fetching the next page via `SearchOptions(cursor: ...)`.
  /// `null` when there are no more results after this page.
  final String? nextCursor;

  const SearchResponse({
    this.query = '',
    required this.hits,
    required this.totalHits,
    this.facetCounts = const {},
    required this.queryTimeMs,
    this.nextCursor,
  });

  /// Returns `true` when no matching documents were found.
  bool get isEmpty => hits.isEmpty;

  /// Returns `true` when at least one matching document was found.
  bool get isNotEmpty => hits.isNotEmpty;

  /// Whether another page of results is available via [nextCursor].
  bool get hasMore => nextCursor != null;

  /// Convenience getter for just the hydrated items.
  List<T> get items => hits.map((hit) => hit.item).toList();

  /// Convenience view of highlighted snippets keyed by document ID, then field name.
  Map<String, Map<String, List<String>>> get highlights => {
    for (final hit in hits)
      if (hit.highlights.isNotEmpty) hit.id: hit.highlights,
  };

  /// Convenience view of plain snippets keyed by document ID, then field name.
  Map<String, Map<String, List<String>>> get snippets => {
    for (final hit in hits)
      if (hit.snippets.isNotEmpty) hit.id: hit.snippets,
  };
}
