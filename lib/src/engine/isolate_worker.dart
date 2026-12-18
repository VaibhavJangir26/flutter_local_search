import 'dart:async';
import 'dart:isolate';

import '../analyzer/text_analyzer.dart';
import '../index/bm25f_scorer.dart';
import '../index/inverted_index.dart';
import '../models/search_cancellation.dart';
import '../models/search_response.dart';
import '../storage/sqlite_storage.dart';
import 'search_core.dart';

class _WorkerInitConfig {
  final SendPort replyPort;
  final String dbPath;
  final TextAnalyzer analyzer;
  final BM25FScorer scorer;

  const _WorkerInitConfig({
    required this.replyPort,
    required this.dbPath,
    required this.analyzer,
    required this.scorer,
  });
}

class _WorkerCommand {
  final int id;
  final String action;
  final dynamic payload;
  final SendPort replyPort;

  const _WorkerCommand({
    required this.id,
    required this.action,
    required this.payload,
    required this.replyPort,
  });
}

class _IndexBatchPayload {
  final List<RawDocumentInput> inputs;
  final bool skipUnchanged;

  const _IndexBatchPayload(this.inputs, this.skipUnchanged);
}

class _IndexJsonBatchPayload {
  final List<Map<String, dynamic>> maps;
  final List<String>? explicitIds;
  final Set<String> facetFields;
  final Map<String, double> fieldWeights;
  final bool skipUnchanged;

  const _IndexJsonBatchPayload({
    required this.maps,
    this.explicitIds,
    required this.facetFields,
    required this.fieldWeights,
    required this.skipUnchanged,
  });
}

class _IndexStringBatchPayload {
  final List<String> strings;
  final bool skipUnchanged;

  const _IndexStringBatchPayload(this.strings, this.skipUnchanged);
}

class _MetadataEntryPayload {
  final String key;
  final String value;

  const _MetadataEntryPayload(this.key, this.value);
}

class _WorkerResponse {
  final int id;
  final dynamic result;
  final String? error;
  final bool isCancelledError;

  const _WorkerResponse({
    required this.id,
    this.result,
    this.error,
    this.isCancelledError = false,
  });
}

/// Long-lived background Dart Isolate worker that handles heavy tokenization,
/// batch SQLite WAL writes, fuzzy scans, and BM25F ranking off the UI thread.
class IsolateWorker {
  final String dbPath;
  final TextAnalyzer analyzer;
  final BM25FScorer scorer;

  Isolate? _isolate;
  SendPort? _commandPort;
  ReceivePort? _responsePort;
  int _nextId = 0;
  final Map<int, Completer<dynamic>> _pending = {};

  IsolateWorker({
    required this.dbPath,
    required this.analyzer,
    required this.scorer,
  });

  bool get isRunning => _isolate != null && _commandPort != null;

  /// Spawns the worker isolate and opens the SQLite WAL database connection inside it.
  Future<void> start() async {
    if (isRunning) return;

    final initPort = ReceivePort();
    _responsePort = ReceivePort();

    _responsePort!.listen((message) {
      if (message is _WorkerResponse) {
        final completer = _pending.remove(message.id);
        if (completer == null || completer.isCompleted) return;
        if (message.isCancelledError) {
          completer.completeError(const SearchCancelledException());
        } else if (message.error != null) {
          completer.completeError(StateError(message.error!));
        } else {
          completer.complete(message.result);
        }
      }
    });

    _isolate = await Isolate.spawn(
      _workerEntryPoint,
      _WorkerInitConfig(
        replyPort: initPort.sendPort,
        dbPath: dbPath,
        analyzer: analyzer,
        scorer: scorer,
      ),
    );

    final firstMsg = await initPort.first;
    initPort.close();

    if (firstMsg is SendPort) {
      _commandPort = firstMsg;
    } else {
      await stop();
      throw StateError('Failed to initialize IsolateWorker: $firstMsg');
    }
  }

  Future<T> _send<T>(String action, dynamic payload) async {
    if (!isRunning) {
      throw StateError('IsolateWorker is not started.');
    }
    final id = _nextId++;
    final completer = Completer<T>();
    _pending[id] = completer;

    _commandPort!.send(
      _WorkerCommand(
        id: id,
        action: action,
        payload: payload,
        replyPort: _responsePort!.sendPort,
      ),
    );

    return completer.future;
  }

  /// Indexes documents on the background isolate inside a single SQLite transaction.
  Future<BatchIndexReport> indexBatch(
    List<RawDocumentInput> inputs, {
    bool skipUnchanged = false,
  }) {
    return _send<BatchIndexReport>(
      'indexBatch',
      _IndexBatchPayload(inputs, skipUnchanged),
    );
  }

  /// Indexes raw JSON maps on the background isolate, offloading `jsonEncode`
  /// and [SearchField] extraction completely off the UI isolate.
  Future<BatchIndexReport> indexJsonBatch(
    List<Map<String, dynamic>> maps, {
    List<String>? explicitIds,
    required Set<String> facetFields,
    required Map<String, double> fieldWeights,
    bool skipUnchanged = false,
  }) {
    return _send<BatchIndexReport>(
      'indexJsonBatch',
      _IndexJsonBatchPayload(
        maps: maps,
        explicitIds: explicitIds,
        facetFields: facetFields,
        fieldWeights: fieldWeights,
        skipUnchanged: skipUnchanged,
      ),
    );
  }

  /// Indexes plain strings on the background isolate, offloading `jsonEncode`,
  /// deterministic ID generation, and [SearchField] creation off the UI isolate.
  Future<BatchIndexReport> indexStringBatch(
    List<String> strings, {
    bool skipUnchanged = false,
  }) {
    return _send<BatchIndexReport>(
      'indexStringBatch',
      _IndexStringBatchPayload(strings, skipUnchanged),
    );
  }

  /// Removes a document on the background isolate.
  Future<void> remove(String docId) => _send<void>('remove', docId);

  /// Removes multiple documents on the background isolate in one transaction.
  Future<void> removeBatch(List<String> docIds) =>
      _send<void>('removeBatch', docIds);

  /// Persists a metadata key on the worker's SQLite database.
  Future<void> saveMetadata(String key, String value) =>
      _send<void>('saveMetadata', _MetadataEntryPayload(key, value));

  /// Reads a metadata key from the worker's SQLite database.
  Future<String?> getMetadata(String key) => _send<String?>('getMetadata', key);

  /// Deletes a metadata key from the worker's SQLite database.
  Future<void> deleteMetadata(String key) => _send<void>('deleteMetadata', key);

  /// Clears the entire index on the background isolate.
  Future<void> clear() => _send<void>('clear', null);

  /// Executes a search query on the background isolate with cooperative cancellation.
  Future<RawSearchResult> search(
    RawSearchRequest request, {
    SearchCancellationToken? cancellationToken,
  }) async {
    cancellationToken?.throwIfCancelled();
    if (!isRunning) {
      throw StateError('IsolateWorker is not started.');
    }

    final id = _nextId++;
    final completer = Completer<RawSearchResult>();
    _pending[id] = completer;

    void onCancel() {
      if (!completer.isCompleted) {
        _pending.remove(id);
        completer.completeError(const SearchCancelledException());
      }
      _commandPort?.send(
        _WorkerCommand(
          id: id,
          action: 'cancelSearch',
          payload: id,
          replyPort: _responsePort!.sendPort,
        ),
      );
    }

    cancellationToken?.addListener(onCancel);

    if (completer.isCompleted) {
      cancellationToken?.removeListener(onCancel);
      return completer.future;
    }

    _commandPort!.send(
      _WorkerCommand(
        id: id,
        action: 'search',
        payload: request,
        replyPort: _responsePort!.sendPort,
      ),
    );

    try {
      return await completer.future;
    } finally {
      cancellationToken?.removeListener(onCancel);
    }
  }

  /// Closes the worker's SQLite connection and terminates the isolate cleanly.
  Future<void> stop() async {
    if (_commandPort != null) {
      try {
        await _send<void>('close', null);
      } catch (_) {
        // Ignore errors during teardown
      }
    }
    _responsePort?.close();
    _responsePort = null;
    _commandPort = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;

    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('IsolateWorker stopped'));
      }
    }
    _pending.clear();
  }

  static Future<void> _workerEntryPoint(_WorkerInitConfig config) async {
    final storage = SqliteStorage(dbPath: config.dbPath);
    try {
      await storage.open();
    } catch (e) {
      config.replyPort.send(e.toString());
      return;
    }

    final executor = SearchCoreExecutor(
      storage: storage,
      analyzer: config.analyzer,
      scorer: config.scorer,
    );

    final commandPort = ReceivePort();
    config.replyPort.send(commandPort.sendPort);

    final cancelledSearchIds = <int>{};
    Future<void> serialQueue = Future<void>.value();
    bool closed = false;

    commandPort.listen((message) {
      if (message is! _WorkerCommand || closed) return;

      // Handle cancellation immediately without waiting behind queued queries.
      if (message.action == 'cancelSearch') {
        cancelledSearchIds.add(message.payload as int);
        return;
      }

      serialQueue = serialQueue.then((_) async {
        if (closed) return;
        try {
          dynamic result;
          switch (message.action) {
            case 'indexBatch':
              final p = message.payload as _IndexBatchPayload;
              result = await executor.indexBatch(
                p.inputs,
                skipUnchanged: p.skipUnchanged,
              );
            case 'indexJsonBatch':
              final p = message.payload as _IndexJsonBatchPayload;
              final inputs = [
                for (int i = 0; i < p.maps.length; i++)
                  RawDocumentInput.fromDynamicJson(
                    p.maps[i],
                    explicitId: p.explicitIds != null
                        ? p.explicitIds![i]
                        : null,
                    facetFields: p.facetFields,
                    fieldWeights: p.fieldWeights,
                  ),
              ];
              result = await executor.indexBatch(
                inputs,
                skipUnchanged: p.skipUnchanged,
              );
            case 'indexStringBatch':
              final p = message.payload as _IndexStringBatchPayload;
              final inputs = [
                for (final s in p.strings) RawDocumentInput.fromPlainString(s),
              ];
              result = await executor.indexBatch(
                inputs,
                skipUnchanged: p.skipUnchanged,
              );
            case 'remove':
              await executor.remove(message.payload as String);
            case 'removeBatch':
              await executor.removeBatch(message.payload as List<String>);
            case 'saveMetadata':
              final p = message.payload as _MetadataEntryPayload;
              await executor.saveMetadata(p.key, p.value);
            case 'getMetadata':
              result = await executor.getMetadata(message.payload as String);
            case 'deleteMetadata':
              await executor.deleteMetadata(message.payload as String);
            case 'clear':
              await executor.clear();
            case 'search':
              final reqId = message.id;
              if (cancelledSearchIds.remove(reqId)) {
                throw const SearchCancelledException();
              }
              result = await executor.executeSearch(
                message.payload as RawSearchRequest,
                isCancelled: () => cancelledSearchIds.contains(reqId),
              );
              cancelledSearchIds.remove(reqId);
            case 'close':
              closed = true;
              await storage.close();
              message.replyPort.send(_WorkerResponse(id: message.id));
              commandPort.close();
              return;
          }
          message.replyPort.send(
            _WorkerResponse(id: message.id, result: result),
          );
        } on SearchCancelledException {
          cancelledSearchIds.remove(message.id);
          message.replyPort.send(
            _WorkerResponse(id: message.id, isCancelledError: true),
          );
        } catch (e) {
          message.replyPort.send(
            _WorkerResponse(id: message.id, error: e.toString()),
          );
        }
      });
    });
  }
}
