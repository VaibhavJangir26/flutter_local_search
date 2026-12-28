import '../analyzer/text_analyzer.dart';
import '../index/bm25f_scorer.dart';
import '../index/inverted_index.dart';
import '../models/search_cancellation.dart';
import '../models/search_response.dart';
import 'search_core.dart';

/// Web-compatible stub for [IsolateWorker].
///
/// Dart Web (`dart2js` / `dart2wasm`) does not support `dart:isolate`.
/// [FlutterLocalSearch] automatically executes on the main thread with
/// [MemoryStorage] on Web, so this stub is never started in normal usage.
class IsolateWorker {
  final String dbPath;
  final TextAnalyzer analyzer;
  final BM25FScorer scorer;

  IsolateWorker({
    required this.dbPath,
    required this.analyzer,
    required this.scorer,
  });

  bool get isRunning => false;

  Future<void> start() {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<BatchIndexReport> indexBatch(
    List<RawDocumentInput> inputs, {
    bool skipUnchanged = false,
  }) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<BatchIndexReport> indexJsonBatch(
    List<Map<String, dynamic>> maps, {
    List<String>? explicitIds,
    required Set<String> facetFields,
    required Map<String, double> fieldWeights,
    bool skipUnchanged = false,
  }) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<BatchIndexReport> indexStringBatch(
    List<String> strings, {
    bool skipUnchanged = false,
  }) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<void> remove(String docId) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<void> removeBatch(List<String> docIds) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<void> saveMetadata(String key, String value) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<String?> getMetadata(String key) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<void> deleteMetadata(String key) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<void> clear() {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<RawSearchResult> search(
    RawSearchRequest request, {
    SearchCancellationToken? cancellationToken,
  }) {
    throw UnsupportedError('IsolateWorker is not supported on Web platforms.');
  }

  Future<void> stop() async {}
}
