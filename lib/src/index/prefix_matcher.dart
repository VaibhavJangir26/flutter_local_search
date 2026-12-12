import '../storage/storage_adapter.dart';
import '../storage/storage_records.dart';

/// Handles fast B-tree indexed prefix lookups for search-as-you-type autocomplete.
class PrefixMatcher {
  /// Default relevance discount for prefix matches compared to exact matches.
  static const double defaultPrefixWeight = 0.85;

  const PrefixMatcher();

  /// Fetches postings for all terms starting with [prefix] from [storage],
  /// optionally restricting results to [allowedDocIds] at the storage layer.
  Future<List<PostingRecord>> matchPrefix(
    StorageAdapter storage,
    String prefix, {
    bool includePositions = false,
    Set<String>? allowedDocIds,
  }) async {
    if (prefix.isEmpty) return const [];
    if (allowedDocIds != null && allowedDocIds.isEmpty) return const [];
    return storage.getPostingsForPrefix(
      prefix,
      includePositions: includePositions,
      allowedDocIds: allowedDocIds,
    );
  }
}
