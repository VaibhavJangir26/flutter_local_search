/// Sort mode for ordering search results.
enum SortFieldType {
  /// Orders results by BM25F relevance score.
  relevance,

  /// Orders results by a structured field value (`number`, `boolean`, or `facet`).
  field,
}

/// Defines a sort criterion passed via `SearchOptions(sortBy: [...])`.
///
/// Multiple [SearchSort] entries are applied in order (primary, secondary, ...),
/// followed by a deterministic `docId ASC` tie-breaker. Documents missing a sorted
/// field are always placed last (`NULLS LAST`).
class SearchSort {
  /// Whether this criterion sorts by BM25F relevance or a structured document field.
  final SortFieldType type;

  /// The structured field name when [type] is [SortFieldType.field].
  final String? field;

  /// Whether to sort descending (`true` by default for relevance, `false` for fields).
  final bool descending;

  const SearchSort._({
    required this.type,
    this.field,
    required this.descending,
  });

  /// Sorts by BM25F relevance score (highest relevance first by default).
  const SearchSort.relevance({this.descending = true})
    : type = SortFieldType.relevance,
      field = null;

  /// Sorts by a structured field (`number`, `boolean`, or `facet` string).
  factory SearchSort.field(String field, {bool descending = false}) {
    return SearchSort._(
      type: SortFieldType.field,
      field: field,
      descending: descending,
    );
  }
}
