// ignore_for_file: prefer_initializing_formals
import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../analyzer/standard_analyzer.dart';
import '../analyzer/text_analyzer.dart';
import '../index/bm25f_scorer.dart';
import '../index/highlighter.dart';
import '../index/inverted_index.dart';
import '../models/search_cancellation.dart';
import '../models/search_field.dart';
import '../models/search_filter.dart';
import '../models/search_options.dart';
import '../models/search_response.dart';
import '../query/query_parser.dart';
import '../query/search_query.dart';
import '../storage/sqlite_storage.dart';
import '../storage/storage_adapter.dart';
import 'isolate_worker.dart';
import 'search_core.dart';

class _JsonFactoryConfig {
  final Set<String> facetFields;
  final Map<String, double> fieldWeights;
  final String Function(Map<String, dynamic> map)? customId;

  const _JsonFactoryConfig({
    required this.facetFields,
    required this.fieldWeights,
    this.customId,
  });
}

/// Persisted state for a resumable batch import identified by [importId].
class ImportCheckpoint {
  final String importId;
  final int completedBatches;
  final int processedDocs;

  const ImportCheckpoint({
    required this.importId,
    required this.completedBatches,
    required this.processedDocs,
  });
}

/// Ergonomic index handle exposed via `search.index` for bulk, batched,
/// incremental, and resumable indexing operations.
class LocalSearchIndex<T> {
  final FlutterLocalSearch<T> _engine;

  const LocalSearchIndex._(this._engine);

  /// Indexes [items] in chunks of [batchSize] so large datasets are processed
  /// efficiently without loading everything into memory at once.
  Future<BatchIndexReport> addDocuments(
    Iterable<T> items, {
    int batchSize = 1000,
    bool skipUnchanged = false,
    String? importId,
    void Function(int processedCount, int batchIndex)? onBatchProgress,
  }) => _engine.addDocuments(
    items,
    batchSize: batchSize,
    skipUnchanged: skipUnchanged,
    importId: importId,
    onBatchProgress: onBatchProgress,
  );

  /// Streams pre-chunked batches directly into atomic storage transactions.
  Future<BatchIndexReport> addDocumentsInBatches(
    Stream<List<T>> batches, {
    bool skipUnchanged = true,
    String? importId,
    void Function(int processedCount, int batchIndex)? onBatchProgress,
  }) => _engine.addDocumentsInBatches(
    batches,
    skipUnchanged: skipUnchanged,
    importId: importId,
    onBatchProgress: onBatchProgress,
  );

  /// Incrementally updates modified documents (skipping unchanged records).
  Future<BatchIndexReport> updateDocuments(
    Iterable<T> items, {
    int batchSize = 1000,
    bool skipUnchanged = true,
  }) => _engine.updateDocuments(
    items,
    batchSize: batchSize,
    skipUnchanged: skipUnchanged,
  );

  /// Deletes multiple documents by ID in a single atomic transaction.
  Future<void> deleteDocumentsByIds(List<String> docIds) =>
      _engine.deleteDocumentsByIds(docIds);

  /// Clears the entire index.
  Future<void> clearIndex() => _engine.clearIndex();

  /// Returns the saved [ImportCheckpoint] for [importId], if any.
  Future<ImportCheckpoint?> getCheckpoint(String importId) =>
      _engine.getImportCheckpoint(importId);

  /// Removes any saved checkpoint for [importId].
  Future<void> clearCheckpoint(String importId) =>
      _engine.clearImportCheckpoint(importId);
}

/// The primary full-text and faceted search orchestrator for generic type [T].
class FlutterLocalSearch<T> {
  static const String _checkpointPrefix = '_import_checkpoint_';

  final String indexName;
  final String Function(T item) id;
  final Map<String, SearchField> Function(T item) fields;
  final Map<String, dynamic> Function(T item) toJson;
  final T Function(Map<String, dynamic> json) fromJson;

  /// Whether heavy indexing and search operations run on a background [IsolateWorker]
  /// when backed by a persistent SQLite WAL database file.
  final bool useIsolate;

  StorageAdapter? _storage;
  final TextAnalyzer _analyzer;
  final BM25FScorer _scorer;
  final String? _customDbPath;

  SearchCoreExecutor? _directExecutor;
  IsolateWorker? _isolateWorker;
  bool _isInitialized = false;
  final _JsonFactoryConfig? _jsonFactoryConfig;
  final bool _isStringsFactory;

  late final LocalSearchIndex<T> index = LocalSearchIndex<T>._(this);

  FlutterLocalSearch({
    required this.indexName,
    required this.id,
    required this.fields,
    required this.toJson,
    required this.fromJson,
    StorageAdapter? storage,
    TextAnalyzer? analyzer,
    BM25FScorer? scorer,
    String? customDbPath,
    this.useIsolate = true,
  }) : _storage = storage,
       _analyzer = analyzer ?? const StandardAnalyzer(),
       _scorer = scorer ?? const BM25FScorer(),
       _customDbPath = customDbPath,
       _jsonFactoryConfig = null,
       _isStringsFactory = false;

  FlutterLocalSearch._internal({
    required this.indexName,
    required this.id,
    required this.fields,
    required this.toJson,
    required this.fromJson,
    StorageAdapter? storage,
    TextAnalyzer? analyzer,
    BM25FScorer? scorer,
    String? customDbPath,
    this.useIsolate = true,
    _JsonFactoryConfig? jsonFactoryConfig,
    bool isStringsFactory = false,
  }) : _storage = storage,
       _analyzer = analyzer ?? const StandardAnalyzer(),
       _scorer = scorer ?? const BM25FScorer(),
       _customDbPath = customDbPath,
       _jsonFactoryConfig = jsonFactoryConfig,
       _isStringsFactory = isStringsFactory;

  /// Convenience factory for indexing dynamic JSON maps directly.
  /// Automatically indexes string keys as full-text fields, and numbers/booleans as filterable fields.
  static FlutterLocalSearch<Map<String, dynamic>> fromJsonList({
    required String indexName,
    String Function(Map<String, dynamic> map)? id,
    List<String>? facetFields,
    Map<String, double>? fieldWeights,
    StorageAdapter? storage,
    TextAnalyzer? analyzer,
    String? customDbPath,
    bool useIsolate = true,
  }) {
    final facetsSet = (facetFields ?? const []).toSet();
    final weights = fieldWeights ?? const {};

    return FlutterLocalSearch<Map<String, dynamic>>._internal(
      indexName: indexName,
      id:
          id ??
          (map) {
            final possibleId = map['id'] ?? map['_id'] ?? map['uuid'];
            if (possibleId != null) return possibleId.toString();
            return RawDocumentInput.deterministicStringId(jsonEncode(map));
          },
      fields: (map) {
        final fieldMap = <String, SearchField>{};
        for (final entry in map.entries) {
          final key = entry.key;
          final val = entry.value;
          final weight = weights[key] ?? 1.0;

          if (val is String) {
            if (facetsSet.contains(key)) {
              fieldMap[key] = SearchField.facet(val, weight: weight);
            } else {
              fieldMap[key] = SearchField.text(val, weight: weight);
            }
          } else if (val is num) {
            fieldMap[key] = SearchField.number(val);
          } else if (val is bool) {
            fieldMap[key] = SearchField.boolean(val);
          }
        }
        return fieldMap;
      },
      toJson: (map) => map,
      fromJson: (json) => json,
      storage: storage,
      analyzer: analyzer,
      customDbPath: customDbPath,
      useIsolate: useIsolate,
      jsonFactoryConfig: _JsonFactoryConfig(
        facetFields: facetsSet,
        fieldWeights: weights,
        customId: id,
      ),
    );
  }

  /// Convenience factory for simple lists of strings (e.g., tags, names, queries).
  static FlutterLocalSearch<String> strings({
    required String indexName,
    StorageAdapter? storage,
    TextAnalyzer? analyzer,
    String? customDbPath,
    bool useIsolate = true,
  }) {
    return FlutterLocalSearch<String>._internal(
      indexName: indexName,
      id: RawDocumentInput.deterministicStringId,
      fields: (s) => {'value': SearchField.text(s)},
      toJson: (s) => {'value': s},
      fromJson: (json) => json['value'] as String,
      storage: storage,
      analyzer: analyzer,
      customDbPath: customDbPath,
      useIsolate: useIsolate,
      isStringsFactory: true,
    );
  }

  void _ensureInitialized() {
    if (!_isInitialized) {
      throw StateError(
        'FlutterLocalSearch must be initialized. Call initialize() first.',
      );
    }
  }

  /// Exposes the direct [StorageAdapter] when running on the main isolate.
  /// Throws if running via [IsolateWorker] or before initialization.
  StorageAdapter get storage {
    _ensureInitialized();
    final s = _storage;
    if (s == null) {
      throw StateError(
        'Storage is managed inside the background IsolateWorker when useIsolate is enabled.',
      );
    }
    return s;
  }

  /// Initializes the storage engine or background [IsolateWorker].
  /// If no [storage] was passed, resolves the application documents directory
  /// and opens an optimized SQLite WAL database.
  Future<void> initialize() async {
    if (_isInitialized) return;

    String? fileDbPath;

    if (_storage == null) {
      if (_customDbPath != null) {
        fileDbPath = _customDbPath;
      } else {
        try {
          final dir = await getApplicationDocumentsDirectory();
          fileDbPath = p.join(dir.path, '$indexName.db');
        } catch (_) {
          // Fallback when path_provider is unavailable (pure Dart VM / CLI tests)
          fileDbPath = '$indexName.db';
        }
      }

      if (useIsolate) {
        _isolateWorker = IsolateWorker(
          dbPath: fileDbPath,
          analyzer: _analyzer,
          scorer: _scorer,
        );
        await _isolateWorker!.start();
        _isInitialized = true;
        return;
      }

      _storage = SqliteStorage(dbPath: fileDbPath);
    } else if (_storage is SqliteStorage &&
        (_storage as SqliteStorage).dbPath != null &&
        useIsolate) {
      fileDbPath = (_storage as SqliteStorage).dbPath!;
      _isolateWorker = IsolateWorker(
        dbPath: fileDbPath,
        analyzer: _analyzer,
        scorer: _scorer,
      );
      await _isolateWorker!.start();
      _isInitialized = true;
      return;
    }

    await _storage!.open();
    _directExecutor = SearchCoreExecutor(
      storage: _storage!,
      analyzer: _analyzer,
      scorer: _scorer,
    );
    _isInitialized = true;
  }

  RawDocumentInput _toRawInput(T item) => RawDocumentInput(
    docId: id(item),
    payloadJson: jsonEncode(toJson(item)),
    fields: fields(item),
  );

  Future<BatchIndexReport> _commitBatch(
    List<T> batch, {
    required bool skipUnchanged,
  }) async {
    if (batch.isEmpty) return const BatchIndexReport(indexedCount: 0);
    final worker = _isolateWorker;
    if (worker != null) {
      final jsonCfg = _jsonFactoryConfig;
      if (jsonCfg != null) {
        final maps = batch.cast<Map<String, dynamic>>();
        final explicitIds = jsonCfg.customId != null
            ? [for (final m in maps) jsonCfg.customId!(m)]
            : null;
        return worker.indexJsonBatch(
          maps,
          explicitIds: explicitIds,
          facetFields: jsonCfg.facetFields,
          fieldWeights: jsonCfg.fieldWeights,
          skipUnchanged: skipUnchanged,
        );
      }
      if (_isStringsFactory) {
        return worker.indexStringBatch(
          batch.cast<String>(),
          skipUnchanged: skipUnchanged,
        );
      }
      final inputs = [for (final item in batch) _toRawInput(item)];
      return worker.indexBatch(inputs, skipUnchanged: skipUnchanged);
    }
    final inputs = [for (final item in batch) _toRawInput(item)];
    return _directExecutor!.indexBatch(inputs, skipUnchanged: skipUnchanged);
  }

  Future<void> _saveMeta(String key, String value) => _isolateWorker != null
      ? _isolateWorker!.saveMetadata(key, value)
      : _directExecutor!.saveMetadata(key, value);

  Future<String?> _getMeta(String key) => _isolateWorker != null
      ? _isolateWorker!.getMetadata(key)
      : _directExecutor!.getMetadata(key);

  Future<void> _deleteMeta(String key) => _isolateWorker != null
      ? _isolateWorker!.deleteMetadata(key)
      : _directExecutor!.deleteMetadata(key);

  /// Retrieves a saved resumable import checkpoint for [importId].
  Future<ImportCheckpoint?> getImportCheckpoint(String importId) async {
    _ensureInitialized();
    final raw = await _getMeta('$_checkpointPrefix$importId');
    if (raw == null || raw.isEmpty) return null;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return ImportCheckpoint(
      importId: importId,
      completedBatches: decoded['completedBatches'] as int,
      processedDocs: decoded['processedDocs'] as int,
    );
  }

  /// Clears a saved resumable import checkpoint for [importId].
  Future<void> clearImportCheckpoint(String importId) async {
    _ensureInitialized();
    await _deleteMeta('$_checkpointPrefix$importId');
  }

  /// Indexes a collection of items, chunked cleanly in batches of [batchSize]
  /// (defaults to `1000`) to cap memory pressure on large imports.
  Future<void> indexAll(
    List<T> items, {
    int batchSize = 1000,
    bool skipUnchanged = false,
  }) async {
    await addDocuments(
      items,
      batchSize: batchSize,
      skipUnchanged: skipUnchanged,
    );
  }

  /// Streams [items] in chunks of [batchSize] without materializing the full
  /// serialized payload list in memory at once.
  ///
  /// When [importId] is supplied, commits a checkpoint after every batch so
  /// interrupted imports automatically resume where they left off.
  Future<BatchIndexReport> addDocuments(
    Iterable<T> items, {
    int batchSize = 1000,
    bool skipUnchanged = false,
    String? importId,
    void Function(int processedCount, int batchIndex)? onBatchProgress,
  }) async {
    _ensureInitialized();
    if (batchSize <= 0) {
      throw ArgumentError.value(
        batchSize,
        'batchSize',
        'Must be greater than 0',
      );
    }

    final checkpoint = importId != null
        ? await getImportCheckpoint(importId)
        : null;
    final skipBatches = checkpoint?.completedBatches ?? 0;

    int totalIndexed = 0;
    int totalSkipped = 0;
    int totalDeduped = 0;
    int processedDocs = checkpoint?.processedDocs ?? 0;
    int batchIndex = 0;

    var buffer = <T>[];

    Future<void> flushChunk() async {
      if (buffer.isEmpty) return;
      final chunk = buffer;
      buffer = <T>[];

      if (batchIndex < skipBatches) {
        batchIndex++;
        return;
      }

      final report = await _commitBatch(chunk, skipUnchanged: skipUnchanged);
      totalIndexed += report.indexedCount;
      totalSkipped += report.skippedCount;
      totalDeduped += report.deduplicatedCount;
      processedDocs += chunk.length;

      if (importId != null) {
        await _saveMeta(
          '$_checkpointPrefix$importId',
          jsonEncode({
            'completedBatches': batchIndex + 1,
            'processedDocs': processedDocs,
          }),
        );
      }

      onBatchProgress?.call(processedDocs, batchIndex);
      batchIndex++;
    }

    for (final item in items) {
      buffer.add(item);
      if (buffer.length >= batchSize) {
        await flushChunk();
      }
    }
    await flushChunk();

    if (importId != null) {
      await _deleteMeta('$_checkpointPrefix$importId');
    }

    return BatchIndexReport(
      indexedCount: totalIndexed,
      skippedCount: totalSkipped,
      deduplicatedCount: totalDeduped,
    );
  }

  /// Indexes incoming batches from a [Stream] in atomic storage transactions,
  /// optionally checkpointing each batch via [importId].
  Future<BatchIndexReport> addDocumentsInBatches(
    Stream<List<T>> batches, {
    bool skipUnchanged = true,
    String? importId,
    void Function(int processedCount, int batchIndex)? onBatchProgress,
  }) async {
    _ensureInitialized();

    final checkpoint = importId != null
        ? await getImportCheckpoint(importId)
        : null;
    final skipBatches = checkpoint?.completedBatches ?? 0;

    int totalIndexed = 0;
    int totalSkipped = 0;
    int totalDeduped = 0;
    int processedDocs = checkpoint?.processedDocs ?? 0;
    int batchIndex = 0;

    await for (final batch in batches) {
      if (batch.isEmpty) continue;
      if (batchIndex < skipBatches) {
        batchIndex++;
        continue;
      }

      final report = await _commitBatch(batch, skipUnchanged: skipUnchanged);
      totalIndexed += report.indexedCount;
      totalSkipped += report.skippedCount;
      totalDeduped += report.deduplicatedCount;
      processedDocs += batch.length;

      if (importId != null) {
        await _saveMeta(
          '$_checkpointPrefix$importId',
          jsonEncode({
            'completedBatches': batchIndex + 1,
            'processedDocs': processedDocs,
          }),
        );
      }

      onBatchProgress?.call(processedDocs, batchIndex);
      batchIndex++;
    }

    if (importId != null) {
      await _deleteMeta('$_checkpointPrefix$importId');
    }

    return BatchIndexReport(
      indexedCount: totalIndexed,
      skippedCount: totalSkipped,
      deduplicatedCount: totalDeduped,
    );
  }

  /// Incrementally updates modified items while skipping unchanged documents.
  Future<BatchIndexReport> updateDocuments(
    Iterable<T> items, {
    int batchSize = 1000,
    bool skipUnchanged = true,
  }) => addDocuments(items, batchSize: batchSize, skipUnchanged: skipUnchanged);

  /// Inserts or updates an individual item in the search index.
  Future<void> upsert(T item) async {
    await indexAll([item]);
  }

  /// Removes an item by its unique identifier.
  Future<void> remove(String docId) async {
    _ensureInitialized();
    if (_isolateWorker != null) {
      await _isolateWorker!.remove(docId);
    } else {
      await _directExecutor!.remove(docId);
    }
  }

  /// Removes multiple items by ID in a single atomic transaction.
  Future<void> removeAll(List<String> docIds) => deleteDocumentsByIds(docIds);

  /// Deletes multiple documents by ID in a single atomic transaction.
  Future<void> deleteDocumentsByIds(List<String> docIds) async {
    _ensureInitialized();
    if (docIds.isEmpty) return;
    if (_isolateWorker != null) {
      await _isolateWorker!.removeBatch(docIds);
    } else {
      await _directExecutor!.removeBatch(docIds);
    }
  }

  /// Clears the entire index.
  Future<void> clear() async {
    _ensureInitialized();
    if (_isolateWorker != null) {
      await _isolateWorker!.clear();
    } else {
      await _directExecutor!.clear();
    }
  }

  /// Alias for [clear].
  Future<void> clearIndex() => clear();

  /// Closes the underlying storage engine and stops any background isolate.
  Future<void> close() async {
    if (!_isInitialized) return;
    if (_isolateWorker != null) {
      await _isolateWorker!.stop();
      _isolateWorker = null;
    }
    if (_storage != null) {
      await _storage!.close();
    }
    _directExecutor = null;
    _isInitialized = false;
  }

  /// Executes a full-text, fuzzy, prefix, phrase, boolean, and faceted search query.
  Future<SearchResponse<T>> search(
    String query, {
    SearchOptions options = const SearchOptions(),
    List<SearchFilter> filters = const [],
    List<String> facets = const [],
    SearchCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    final parsed = QueryParser.parse(query).whereAll(filters);
    return searchQuery(
      parsed,
      rawQueryText: query,
      options: options,
      facets: facets,
      cancellationToken: cancellationToken,
    );
  }

  /// Executes a structured [SearchQuery] built via the fluent Query DSL.
  Future<SearchResponse<T>> searchQuery(
    SearchQuery query, {
    String rawQueryText = '',
    SearchOptions options = const SearchOptions(),
    List<String> facets = const [],
    SearchCancellationToken? cancellationToken,
  }) async {
    _ensureInitialized();
    cancellationToken?.throwIfCancelled();

    final request = RawSearchRequest(
      rawQueryText: rawQueryText,
      query: query,
      options: options,
      facets: facets,
    );

    final rawResult = _isolateWorker != null
        ? await _isolateWorker!.search(
            request,
            cancellationToken: cancellationToken,
          )
        : await _directExecutor!.executeSearch(
            request,
            isCancelled: () => cancellationToken?.isCancelled ?? false,
          );

    cancellationToken?.throwIfCancelled();

    final needExtraction = options.highlight || options.snippets;
    final highlighter = needExtraction
        ? Highlighter(
            preTag: options.highlightPreTag,
            postTag: options.highlightPostTag,
            maxSnippetLength: options.maxSnippetLength,
            maxSnippetsPerField: options.maxSnippetsPerField,
            analyzer: _analyzer,
          )
        : null;

    final hits = <SearchHit<T>>[];
    for (final rawHit in rawResult.hits) {
      cancellationToken?.throwIfCancelled();
      final json = jsonDecode(rawHit.payloadJson) as Map<String, dynamic>;
      final item = fromJson(json);

      final highlights = <String, List<String>>{};
      final snippets = <String, List<String>>{};
      final highlightPositions = <String, List<HighlightMatch>>{};

      if (highlighter != null) {
        final itemFields = fields(item);
        for (final f in itemFields.entries) {
          if (!f.value.isTextual) continue;
          final text = f.value.value.toString();

          if (options.highlight && rawResult.matchedTerms.isNotEmpty) {
            final res = highlighter.extract(
              text,
              rawResult.matchedTerms,
              wrapMatches: true,
            );
            if (res.snippets.isNotEmpty) highlights[f.key] = res.snippets;
            if (res.positions.isNotEmpty) {
              highlightPositions[f.key] = res.positions;
            }
          }

          if (options.snippets) {
            final plain = highlighter.extract(
              text,
              rawResult.matchedTerms,
              wrapMatches: false,
            );
            if (plain.snippets.isNotEmpty) snippets[f.key] = plain.snippets;
            if (!options.highlight && plain.positions.isNotEmpty) {
              highlightPositions[f.key] = plain.positions;
            }
          }
        }
      }

      hits.add(
        SearchHit<T>(
          item: item,
          id: rawHit.docId,
          score: rawHit.score,
          highlights: highlights,
          snippets: snippets,
          highlightPositions: highlightPositions,
        ),
      );
    }

    return SearchResponse<T>(
      query: rawResult.queryText,
      hits: hits,
      totalHits: rawResult.totalHits,
      facetCounts: rawResult.facetCounts,
      queryTimeMs: rawResult.queryTimeMs,
      nextCursor: rawResult.nextCursor,
    );
  }
}
