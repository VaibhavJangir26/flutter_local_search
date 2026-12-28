import 'search_sort.dart';

/// Query execution configuration options.
class SearchOptions {
  /// Whether to enable typo-tolerant fuzzy matching (Damerau-Levenshtein distance).
  final bool fuzzy;

  /// Maximum edit distance for fuzzy matching (default: 2).
  final int maxEditDistance;

  /// Whether to enable prefix matching (search-as-you-type).
  final bool prefix;

  /// Whether to generate highlighted match snippets and structured match positions.
  final bool highlight;

  /// Whether to extract plain contextual excerpts in `hit.snippets`.
  final bool snippets;

  /// Maximum character window length per extracted snippet (default: 120).
  final int maxSnippetLength;

  /// Maximum number of snippets returned per field (default: 3).
  final int maxSnippetsPerField;

  /// Pre-tag for highlighting matched terms (default: `<mark>`).
  final String highlightPreTag;

  /// Post-tag for highlighting matched terms (default: `</mark>`).
  final String highlightPostTag;

  /// Maximum number of results to return (pagination limit).
  final int limit;

  /// Offset-based pagination index (ignored when [cursor] is supplied).
  final int offset;

  /// Opaque cursor returned by a previous [SearchResponse.nextCursor] for
  /// stable pagination over changing datasets.
  final String? cursor;

  /// Optional custom sort criteria (e.g., price ascending, rating descending,
  /// or date newest first). When empty, results sort by BM25F relevance descending.
  final List<SearchSort> sortBy;

  const SearchOptions({
    this.fuzzy = false,
    this.maxEditDistance = 2,
    this.prefix = false,
    this.highlight = false,
    this.snippets = false,
    this.maxSnippetLength = 120,
    this.maxSnippetsPerField = 3,
    this.highlightPreTag = '<mark>',
    this.highlightPostTag = '</mark>',
    this.limit = 20,
    this.offset = 0,
    this.cursor,
    this.sortBy = const [],
  });

  SearchOptions copyWith({
    bool? fuzzy,
    int? maxEditDistance,
    bool? prefix,
    bool? highlight,
    bool? snippets,
    int? maxSnippetLength,
    int? maxSnippetsPerField,
    String? highlightPreTag,
    String? highlightPostTag,
    int? limit,
    int? offset,
    String? cursor,
    bool clearCursor = false,
    List<SearchSort>? sortBy,
  }) {
    return SearchOptions(
      fuzzy: fuzzy ?? this.fuzzy,
      maxEditDistance: maxEditDistance ?? this.maxEditDistance,
      prefix: prefix ?? this.prefix,
      highlight: highlight ?? this.highlight,
      snippets: snippets ?? this.snippets,
      maxSnippetLength: maxSnippetLength ?? this.maxSnippetLength,
      maxSnippetsPerField: maxSnippetsPerField ?? this.maxSnippetsPerField,
      highlightPreTag: highlightPreTag ?? this.highlightPreTag,
      highlightPostTag: highlightPostTag ?? this.highlightPostTag,
      limit: limit ?? this.limit,
      offset: offset ?? this.offset,
      cursor: clearCursor ? null : (cursor ?? this.cursor),
      sortBy: sortBy ?? this.sortBy,
    );
  }
}
