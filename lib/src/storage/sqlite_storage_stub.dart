import '../models/search_filter.dart';
import 'memory_storage.dart';
import 'storage_adapter.dart';
import 'storage_records.dart';

/// Web-compatible fallback implementation of [SqliteStorage] backed by
/// [MemoryStorage] when `dart:io` / native SQLite FFI is unavailable.
class SqliteStorage implements StorageAdapter {
  final String? dbPath;
  final MemoryStorage _memory = MemoryStorage();

  SqliteStorage({this.dbPath});

  /// Creates an in-memory storage instance compatible with Web and native builds.
  factory SqliteStorage.inMemory() => SqliteStorage(dbPath: null);

  /// Always `false` on Web builds where native SQLite FFI is unavailable.
  bool get isNativeSqlite => false;

  @override
  Future<void> open() => _memory.open();

  @override
  Future<void> close() => _memory.close();

  @override
  Future<void> clear() => _memory.clear();

  @override
  Future<void> saveMetadata(String key, String value) =>
      _memory.saveMetadata(key, value);

  @override
  Future<void> deleteMetadata(String key) => _memory.deleteMetadata(key);

  @override
  Future<String?> getMetadata(String key) => _memory.getMetadata(key);

  @override
  Future<void> saveBatch({
    required List<DocumentRecord> documents,
    required List<PostingRecord> postings,
    required List<FacetRecord> facets,
  }) => _memory.saveBatch(
    documents: documents,
    postings: postings,
    facets: facets,
  );

  @override
  Future<void> deleteDocument(String docId) => _memory.deleteDocument(docId);

  @override
  Future<void> deleteDocuments(List<String> docIds) =>
      _memory.deleteDocuments(docIds);

  @override
  Future<Map<String, String>> getDocumentHashes(List<String> docIds) =>
      _memory.getDocumentHashes(docIds);

  @override
  Future<DocumentRecord?> getDocument(String docId) =>
      _memory.getDocument(docId);

  @override
  Future<List<DocumentRecord>> getDocuments(List<String> docIds) =>
      _memory.getDocuments(docIds);

  @override
  Future<Map<String, Map<String, int>>> getDocumentFieldLengths(
    List<String> docIds,
  ) => _memory.getDocumentFieldLengths(docIds);

  @override
  Future<List<PostingRecord>> getPostingsForTerm(
    String term, {
    bool includePositions = true,
    Set<String>? allowedDocIds,
  }) => _memory.getPostingsForTerm(
    term,
    includePositions: includePositions,
    allowedDocIds: allowedDocIds,
  );

  @override
  Future<List<PostingRecord>> getPostingsForTerms(
    List<String> terms, {
    bool includePositions = true,
    Set<String>? allowedDocIds,
  }) => _memory.getPostingsForTerms(
    terms,
    includePositions: includePositions,
    allowedDocIds: allowedDocIds,
  );

  @override
  Future<List<PostingRecord>> getPostingsForPrefix(
    String prefix, {
    bool includePositions = true,
    Set<String>? allowedDocIds,
  }) => _memory.getPostingsForPrefix(
    prefix,
    includePositions: includePositions,
    allowedDocIds: allowedDocIds,
  );

  @override
  Future<List<PostingRecord>> getPostingsForLengthWindow(
    int minLength,
    int maxLength, {
    bool includePositions = true,
  }) => _memory.getPostingsForLengthWindow(
    minLength,
    maxLength,
    includePositions: includePositions,
  );

  @override
  Future<List<String>> getTermsInLengthWindow(int minLength, int maxLength) =>
      _memory.getTermsInLengthWindow(minLength, maxLength);

  @override
  Future<Map<String, int>> getDocFrequencies(List<String> terms) =>
      _memory.getDocFrequencies(terms);

  @override
  Future<int> getDocumentCount() => _memory.getDocumentCount();

  @override
  Future<Map<String, int>> getFieldTotalLengths() =>
      _memory.getFieldTotalLengths();

  @override
  Future<Set<String>> filterDocIds(List<SearchFilter> filters) =>
      _memory.filterDocIds(filters);

  @override
  Future<Map<String, Map<String, int>>> aggregateFacets({
    required List<String> facetFields,
    Set<String>? docIdFilter,
  }) => _memory.aggregateFacets(
    facetFields: facetFields,
    docIdFilter: docIdFilter,
  );
}
