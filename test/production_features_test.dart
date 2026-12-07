import 'dart:async';
import 'dart:io';

import 'package:flutter_local_search/flutter_local_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sq;

void main() {
  group('Priority 1 & 2: Bulk, Incremental, Deduplication & Resumable Imports', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fls_prod_batch_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'bulk chunked addDocuments, lazy Iterable, deduplication & deleteDocumentsByIds',
      () async {
        final dbPath = p.join(tempDir.path, 'bulk.db');
        final search = FlutterLocalSearch.fromJsonList(
          indexName: 'bulk_docs',
          customDbPath: dbPath,
          facetFields: ['category'],
          useIsolate: true,
        );
        await search.initialize();

        // Lazy generator that includes a duplicate ID in the same stream
        Iterable<Map<String, dynamic>> generateDocs() sync* {
          for (int i = 0; i < 120; i++) {
            yield {
              'id': 'doc_$i',
              'title': 'Document $i about Flutter search',
              'category': i.isEven ? 'mobile' : 'backend',
            };
          }
          // Duplicate ID with updated title should overwrite cleanly without UNIQUE errors
          yield {
            'id': 'doc_5',
            'title': 'Document 5 updated Elixir edition',
            'category': 'mobile',
          };
        }

        final batchesReported = <int>[];
        final report = await search.index.addDocuments(
          generateDocs(),
          batchSize: 50,
          onBatchProgress: (processed, batchIdx) {
            batchesReported.add(batchIdx);
          },
        );

        expect(batchesReported, [0, 1, 2]);
        expect(report.indexedCount, 121);

        final totalRes = await search.search(
          '',
          options: const SearchOptions(limit: 200),
        );
        expect(totalRes.totalHits, 120);

        final updatedDoc = await search.search('Elixir');
        expect(updatedDoc.totalHits, 1);
        expect(updatedDoc.hits.first.id, 'doc_5');

        // Delete multiple IDs atomically
        await search.index.deleteDocumentsByIds(['doc_0', 'doc_1', 'doc_5']);
        final afterDelete = await search.search(
          '',
          options: const SearchOptions(limit: 200),
        );
        expect(afterDelete.totalHits, 117);
        expect((await search.search('Elixir')).isEmpty, isTrue);

        // Clear entire index
        await search.index.clearIndex();
        final afterClear = await search.search('');
        expect(afterClear.totalHits, 0);

        // Input validation
        await expectLater(
          () => search.index.addDocuments(const [], batchSize: 0),
          throwsArgumentError,
        );

        await search.close();
      },
    );

    test(
      'addDocumentsInBatches streams batches and updateDocuments skips unchanged docs via content hash',
      () async {
        final search = FlutterLocalSearch.fromJsonList(
          indexName: 'incremental_hash',
          storage: MemoryStorage(),
          useIsolate: false,
        );
        await search.initialize();

        final stream = Stream<List<Map<String, dynamic>>>.fromIterable([
          List.generate(
            40,
            (i) => {'id': 'item_$i', 'title': 'Initial Dart topic $i'},
          ),
          List.generate(
            40,
            (i) => {
              'id': 'item_${i + 40}',
              'title': 'Initial Dart topic ${i + 40}',
            },
          ),
        ]);

        final initialReport = await search.index.addDocumentsInBatches(stream);
        expect(initialReport.indexedCount, 80);

        // Modify only 3 documents, keep 77 identical
        final modifiedBatch = List.generate(80, (i) {
          if (i == 10 || i == 25 || i == 79) {
            return {'id': 'item_$i', 'title': 'Updated Flutter 2026 doc $i'};
          }
          return {'id': 'item_$i', 'title': 'Initial Dart topic $i'};
        });

        final updateReport = await search.index.updateDocuments(
          modifiedBatch,
          batchSize: 50,
          skipUnchanged: true,
        );

        expect(updateReport.indexedCount, 3);
        expect(updateReport.skippedCount, 77);

        final updatedHits = await search.search('2026');
        expect(updatedHits.totalHits, 3);
        expect(
          updatedHits.hits.map((h) => h.id),
          containsAll(['item_10', 'item_25', 'item_79']),
        );

        await search.close();
      },
    );

    test(
      'resumes interrupted stream import cleanly across cold SQLite restart without duplicates',
      () async {
        final dbPath = p.join(tempDir.path, 'resumable.db');
        const importId = 'sync_v1';

        final engine1 = FlutterLocalSearch.fromJsonList(
          indexName: 'resumable',
          customDbPath: dbPath,
          useIsolate: true,
        );
        await engine1.initialize();

        Stream<List<Map<String, dynamic>>> faultyStream() async* {
          yield List.generate(
            50,
            (i) => {'id': 'd_$i', 'title': 'Batch zero item $i'},
          );
          yield List.generate(
            50,
            (i) => {'id': 'd_${i + 50}', 'title': 'Batch one item ${i + 50}'},
          );
          throw StateError('Simulated network drop mid-import');
        }

        await expectLater(
          engine1.index.addDocumentsInBatches(
            faultyStream(),
            importId: importId,
          ),
          throwsStateError,
        );

        final savedCheckpoint = await engine1.index.getCheckpoint(importId);
        expect(savedCheckpoint, isNotNull);
        expect(savedCheckpoint!.completedBatches, 2);
        expect(savedCheckpoint.processedDocs, 100);
        await engine1.close();

        // Reopen cold in a fresh engine instance & resume full dataset
        final engine2 = FlutterLocalSearch.fromJsonList(
          indexName: 'resumable',
          customDbPath: dbPath,
          useIsolate: true,
        );
        await engine2.initialize();

        final resumedBatches = <int>[];
        final fullDataset = List.generate(
          250,
          (i) => {'id': 'd_$i', 'title': 'Item $i synced safely'},
        );

        await engine2.index.addDocuments(
          fullDataset,
          batchSize: 50,
          importId: importId,
          onBatchProgress: (_, batchIdx) => resumedBatches.add(batchIdx),
        );

        // Batches 0 and 1 were skipped; only batches 2, 3, 4 executed
        expect(resumedBatches, [2, 3, 4]);

        // Checkpoint automatically cleared once complete
        expect(await engine2.index.getCheckpoint(importId), isNull);

        // Total count is exact 250 with zero duplicates
        final allRes = await engine2.search(
          '',
          options: const SearchOptions(limit: 500),
        );
        expect(allRes.totalHits, 250);
        await engine2.close();
      },
    );

    test(
      'non-destructive SQLite schema migration adds content_hash to legacy databases',
      () async {
        final dbPath = p.join(tempDir.path, 'legacy.db');
        final rawDb = sq.sqlite3.open(dbPath);
        rawDb.execute('''
          CREATE TABLE documents (
            doc_id TEXT PRIMARY KEY,
            payload_json TEXT NOT NULL,
            structured_json TEXT NOT NULL,
            field_lengths_json TEXT NOT NULL
          );
        ''');
        rawDb.close();

        final migrated = FlutterLocalSearch.fromJsonList(
          indexName: 'legacy',
          customDbPath: dbPath,
          useIsolate: false,
        );
        await migrated.initialize();
        await migrated.index.updateDocuments([
          {'id': 'legacy_1', 'title': 'Migrated document'},
        ]);

        final res = await migrated.search('Migrated');
        expect(res.totalHits, 1);
        await migrated.close();
      },
    );
  });

  group('Priority 3 & 4: Structured Highlight Positions & Configurable Snippets', () {
    test(
      'returns response.highlights, exact Flutter TextSpan match positions, and plain long-doc snippets',
      () async {
        final search = FlutterLocalSearch.fromJsonList(
          indexName: 'highlights_snippets',
          facetFields: ['category'],
          storage: MemoryStorage(),
          useIsolate: false,
        );
        await search.initialize();

        final prefix = List.filled(
          45,
          'architecture documentation guide',
        ).join(' ');
        final longBody =
            '$prefix. Learn Flutter development with this comprehensive Flutter guide for mobile apps. '
            '${List.filled(40, 'more technical reference material').join(' ')}';

        await search.indexAll([
          {
            'id': 'doc_long',
            'title': 'Mobile Engineering Handbook',
            'body': longBody,
            'category': 'Engineering',
          },
        ]);

        // 1. Both highlight tags & structured positions
        final highlightedRes = await search.search(
          'flutter',
          options: const SearchOptions(
            highlight: true,
            snippets: true,
            maxSnippetLength: 90,
          ),
        );

        expect(highlightedRes.totalHits, 1);
        final hit = highlightedRes.hits.first;

        // Response-level map + hit-level map
        expect(highlightedRes.highlights['doc_long']?['body'], isNotEmpty);
        expect(hit.highlights['body']!.first, contains('<mark>Flutter</mark>'));

        // Structured match spans match the exact substring in original text
        final spans = hit.highlightPositions['body']!;
        expect(spans.length, 2);
        for (final span in spans) {
          expect(
            longBody.substring(span.start, span.end).toLowerCase(),
            'flutter',
          );
        }

        // Plain excerpt (snippets without <mark> tags) bounded cleanly near maxSnippetLength
        final plainRes = await search.search(
          'flutter',
          options: const SearchOptions(
            highlight: false,
            snippets: true,
            maxSnippetLength: 90,
          ),
        );
        final excerpt = plainRes.snippets['doc_long']!['body']!.first;
        expect(excerpt, contains('Flutter'));
        expect(excerpt.contains('<mark>'), isFalse);
        expect(
          excerpt.length,
          lessThanOrEqualTo(126),
        ); // max 30 lead + 90 + '...'

        // Filter-only search still provides clean leading snippet when snippets: true
        final filterOnly = await search.search(
          '',
          filters: [SearchFilter.equals('category', 'Engineering')],
          options: const SearchOptions(snippets: true, maxSnippetLength: 60),
        );
        expect(
          filterOnly.hits.first.snippets['body']!.first.length,
          lessThanOrEqualTo(63),
        );

        await search.close();
      },
    );
  });

  group('Priority 5: Cooperative Search Cancellation & Concurrency', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('fls_cancel_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'pre-cancelled and mid-flight cancelled searches throw SearchCancelledException while latest search succeeds cleanly',
      () async {
        final dbPath = p.join(tempDir.path, 'cancel.db');
        final search = FlutterLocalSearch.fromJsonList(
          indexName: 'cancel_test',
          customDbPath: dbPath,
          useIsolate: true,
        );
        await search.initialize();

        await search.indexAll(
          List.generate(
            500,
            (i) => {
              'id': 'c_$i',
              'title': 'Flutter item $i reactive search framework',
            },
          ),
        );

        // 1. Pre-cancelled token aborts immediately
        final preToken = SearchCancellationToken()..cancel();
        await expectLater(
          () => search.search('flutter', cancellationToken: preToken),
          throwsA(isA<SearchCancelledException>()),
        );

        // 2. Rapid-fire search-as-you-type bursts over IsolateWorker
        final futures = <Future<SearchResponse<Map<String, dynamic>>?>>[];
        final cancelledFlags = <int, bool>{};
        SearchCancellationToken? activeToken;

        for (int i = 0; i < 15; i++) {
          activeToken?.cancel();
          final token = SearchCancellationToken();
          activeToken = token;

          final queryText = i == 14 ? 'reactive' : 'item_$i';
          final index = i;
          futures.add(
            search
                .search(
                  queryText,
                  options: const SearchOptions(prefix: true, fuzzy: true),
                  cancellationToken: token,
                )
                .then<SearchResponse<Map<String, dynamic>>?>((res) => res)
                .catchError((Object err) {
                  if (err is SearchCancelledException) {
                    cancelledFlags[index] = true;
                    return null;
                  }
                  throw err;
                }),
          );
        }

        final results = await Future.wait(futures);
        for (int i = 0; i < 14; i++) {
          expect(cancelledFlags[i], isTrue);
          expect(results[i], isNull);
        }
        final finalResult = results[14];
        expect(finalResult, isNotNull);
        expect(finalResult!.totalHits, 500);

        await search.close();
      },
    );
  });

  group('Priority 6: Deterministic Offset & Cursor-Based Pagination', () {
    test(
      'cursor pagination traverses full result set cleanly even when docs mutate between pages',
      () async {
        final search = FlutterLocalSearch.fromJsonList(
          indexName: 'cursor_pagination',
          storage: MemoryStorage(),
          useIsolate: false,
        );
        await search.initialize();

        // Index 10 items with identical relevance text to test deterministic tie-breaking
        await search.indexAll(
          List.generate(
            10,
            (i) => {
              'id': 'p_${i.toString().padLeft(2, '0')}',
              'title': 'Flutter architecture note',
            },
          ),
        );

        final collectedIds = <String>[];
        String? cursor;
        int pages = 0;

        do {
          final page = await search.search(
            'flutter',
            options: SearchOptions(limit: 3, cursor: cursor),
          );
          pages++;
          expect(page.totalHits, 10);
          collectedIds.addAll(page.hits.map((h) => h.id));
          cursor = page.nextCursor;
        } while (cursor != null);

        expect(pages, 4); // 3 + 3 + 3 + 1
        expect(collectedIds.toSet().length, 10);
        expect(collectedIds.length, 10);

        // Test stability across dataset mutations between Page 1 and Page 2:
        final p1 = await search.search(
          'flutter',
          options: const SearchOptions(limit: 4),
        );
        final p1Ids = p1.hits.map((h) => h.id).toSet();
        expect(p1.hasMore, isTrue);

        // Insert a brand new doc AND remove one doc from Page 1 while user scrolls
        await search.upsert({
          'id': 'p_00_inserted',
          'title': 'Flutter Flutter Flutter high rank',
        });
        await search.remove('p_00');

        final p2 = await search.search(
          'flutter',
          options: SearchOptions(limit: 4, cursor: p1.nextCursor),
        );
        final p2Ids = p2.hits.map((h) => h.id).toSet();

        // Page 2 must NOT repeat anything already shown on Page 1
        expect(p1Ids.intersection(p2Ids), isEmpty);
        expect(p2Ids.contains('p_04'), isTrue);

        // Also test cursor resilience if the exact cursor anchor doc itself is deleted
        await search.remove('p_03');
        final p2AfterAnchorDeleted = await search.search(
          'flutter',
          options: SearchOptions(limit: 4, cursor: p1.nextCursor),
        );
        expect(
          p2AfterAnchorDeleted.hits
              .map((h) => h.id)
              .toSet()
              .intersection(p1Ids),
          isEmpty,
        );

        // Invalid cursor format is rejected cleanly
        await expectLater(
          () => search.search(
            'flutter',
            options: const SearchOptions(cursor: 'not-valid-base64!!!'),
          ),
          throwsFormatException,
        );

        await search.close();
      },
    );
  });

  group('Two-Step Fuzzy Optimization & Edge Cases', () {
    test(
      'scans candidate terms without loading unrelated length-window postings and guards maxEditDistance <= 0',
      () async {
        final spy = _SpyFuzzyStorage(MemoryStorage());
        final search = FlutterLocalSearch.fromJsonList(
          indexName: 'two_step_fuzzy',
          storage: spy,
          useIsolate: false,
        );
        await search.initialize();

        await search.indexAll([
          {'id': '1', 'title': 'Apple Watch Series'},
          {'id': '2', 'title': 'Music Player Audio'},
          {'id': '3', 'title': 'Light Desk Lamp'},
          {'id': '4', 'title': 'iPhone 15 Pro'},
          {'id': '5', 'title': 'iPhon Case'},
        ]);

        spy.resetCounts();

        // Multi-term typo + prefix: 'iphons' is edit distance 1 from both 'iphone' and 'iphon'
        final res = await search.search(
          'iphons',
          options: const SearchOptions(
            fuzzy: true,
            prefix: true,
            maxEditDistance: 1,
          ),
        );

        expect(res.totalHits, 2);
        // Must NEVER call legacy full-join length-window posting scan
        expect(spy.lengthWindowPostingsCalls, 0);
        // Must scan lightweight terms list once and fetch postings only for matched terms
        expect(spy.lengthWindowTermsCalls, 1);
        expect(
          spy.fetchedTermsBatches.expand((b) => b),
          isNot(anyElement(isIn(['apple', 'music', 'light', 'watch']))),
        );

        // maxEditDistance: 0 safely degrades to exact-only without errors
        final exactOnly = await search.search(
          'iphons',
          options: const SearchOptions(fuzzy: true, maxEditDistance: 0),
        );
        expect(exactOnly.totalHits, 0);

        await search.close();
      },
    );
  });
}

class _SpyFuzzyStorage implements StorageAdapter {
  final StorageAdapter _inner;
  int lengthWindowPostingsCalls = 0;
  int lengthWindowTermsCalls = 0;
  final List<List<String>> fetchedTermsBatches = [];

  _SpyFuzzyStorage(this._inner);

  void resetCounts() {
    lengthWindowPostingsCalls = 0;
    lengthWindowTermsCalls = 0;
    fetchedTermsBatches.clear();
  }

  @override
  Future<void> open() => _inner.open();

  @override
  Future<void> close() => _inner.close();

  @override
  Future<void> clear() => _inner.clear();

  @override
  Future<void> saveMetadata(String key, String value) =>
      _inner.saveMetadata(key, value);

  @override
  Future<void> deleteMetadata(String key) => _inner.deleteMetadata(key);

  @override
  Future<String?> getMetadata(String key) => _inner.getMetadata(key);

  @override
  Future<void> saveBatch({
    required List<DocumentRecord> documents,
    required List<PostingRecord> postings,
    required List<FacetRecord> facets,
  }) => _inner.saveBatch(
    documents: documents,
    postings: postings,
    facets: facets,
  );

  @override
  Future<void> deleteDocument(String docId) => _inner.deleteDocument(docId);

  @override
  Future<void> deleteDocuments(List<String> docIds) =>
      _inner.deleteDocuments(docIds);

  @override
  Future<Map<String, String>> getDocumentHashes(List<String> docIds) =>
      _inner.getDocumentHashes(docIds);

  @override
  Future<DocumentRecord?> getDocument(String docId) =>
      _inner.getDocument(docId);

  @override
  Future<List<DocumentRecord>> getDocuments(List<String> docIds) =>
      _inner.getDocuments(docIds);

  @override
  Future<Map<String, Map<String, int>>> getDocumentFieldLengths(
    List<String> docIds,
  ) => _inner.getDocumentFieldLengths(docIds);

  @override
  Future<List<PostingRecord>> getPostingsForTerm(
    String term, {
    bool includePositions = true,
  }) => _inner.getPostingsForTerm(term, includePositions: includePositions);

  @override
  Future<List<PostingRecord>> getPostingsForTerms(
    List<String> terms, {
    bool includePositions = true,
  }) {
    fetchedTermsBatches.add(List<String>.from(terms));
    return _inner.getPostingsForTerms(
      terms,
      includePositions: includePositions,
    );
  }

  @override
  Future<List<PostingRecord>> getPostingsForPrefix(
    String prefix, {
    bool includePositions = true,
  }) => _inner.getPostingsForPrefix(prefix, includePositions: includePositions);

  @override
  Future<List<PostingRecord>> getPostingsForLengthWindow(
    int minLength,
    int maxLength, {
    bool includePositions = true,
  }) {
    lengthWindowPostingsCalls++;
    return _inner.getPostingsForLengthWindow(
      minLength,
      maxLength,
      includePositions: includePositions,
    );
  }

  @override
  Future<List<String>> getTermsInLengthWindow(int minLength, int maxLength) {
    lengthWindowTermsCalls++;
    return _inner.getTermsInLengthWindow(minLength, maxLength);
  }

  @override
  Future<Map<String, int>> getDocFrequencies(List<String> terms) =>
      _inner.getDocFrequencies(terms);

  @override
  Future<int> getDocumentCount() => _inner.getDocumentCount();

  @override
  Future<Map<String, int>> getFieldTotalLengths() =>
      _inner.getFieldTotalLengths();

  @override
  Future<Set<String>> filterDocIds(List<SearchFilter> filters) =>
      _inner.filterDocIds(filters);

  @override
  Future<Map<String, Map<String, int>>> aggregateFacets({
    required List<String> facetFields,
    Set<String>? docIdFilter,
  }) => _inner.aggregateFacets(
    facetFields: facetFields,
    docIdFilter: docIdFilter,
  );
}
