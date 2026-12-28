## 1.2.0

* **Flutter Web Support (6/6 Platforms)**:
  * Added conditional imports/exports (`if (dart.library.io)`) for `SqliteStorage`, `IsolateWorker`, and platform path/storage helpers so `flutter_local_search` compiles and runs seamlessly on **Web** (`dart2js` / `dart2wasm`) using `MemoryStorage` without importing `dart:ffi`, `dart:isolate`, or `path_provider`.
* **Custom Multi-Field Sorting (`SearchSort`)**:
  * Added `SearchOptions(sortBy: [...])` with `SearchSort.relevance()` and `SearchSort.field(name, descending: ...)` supporting numeric, boolean, and string/facet fields with `NULLS LAST` semantics, deterministic `docId ASC` tie-breaking, and cursor pagination compatibility.
* **Accent / Diacritic Folding (`StandardAnalyzer`)**:
  * Added `normalizeDiacritics` (`StandardAnalyzer.foldDiacritics`) covering Latin-1 Supplement and Latin Extended-A characters (e.g. `"café"` ↔ `"cafe"`, `"résumé"` ↔ `"resume"`, `"naïve"` ↔ `"naive"`, `"Straße"` ↔ `"strasse"`) with a zero-allocation ASCII fast path and analyzer-aware highlighting.

## 1.1.0

* **Offloaded `fromJsonList` & `strings` Serialization**:
  * Raw JSON maps and strings are now sent directly to `IsolateWorker` (`indexJsonBatch` / `indexStringBatch`) so `jsonEncode`, deterministic ID hashing, and `SearchField` extraction execute completely off the UI isolate.
* **Top-K Min-Heap Pruning & Precomputed BM25F Scoring**:
  * Added `BM25FScorer.selectTopK` (bounded `O(N log K)` min-heap for offset/limit queries) and eliminated per-document `math.log` IDF recomputation and nested posting-list allocations.
* **Optional English Stemming & Synonym Expansion**:
  * Added `enableStemming` (e.g. `"running"` → `"run"`, `"batteries"` / `"battery"` → `"batteri"`) and position-preserving `synonyms` expansion on `StandardAnalyzer`, plus analyzer-aware highlighting in `Highlighter`.

## 1.0.1

* **Query Performance & Storage Optimizations**:
  * Added bounded `docLengths` LRU cache (`16,384` entries) in `SearchCoreExecutor` with automatic invalidation on `indexBatch`, `remove`, `removeBatch`, and `clear`.
  * Tuned `SqliteStorage.open()` with `PRAGMA temp_store = MEMORY;` and `PRAGMA cache_size = -16000;` (16 MB page cache).
  * Pushed `allowedDocIds` structured filter pushdown directly into `StorageAdapter`, `SqliteStorage` (inline `IN` + indexed RAM `TEMP TABLE` for `> 350` IDs), `MemoryStorage`, and `PrefixMatcher` across exact, prefix, fuzzy, and phrase queries.

## 1.0.0

* **Two-Step Fuzzy Search Optimization**:
  * Added `getTermsInLengthWindow(minLength, maxLength)` on `StorageAdapter`, `SqliteStorage`, and `MemoryStorage` with a covering `idx_terms_len_term` SQLite index.
  * Fuzzy matching now scans lightweight candidate term strings first and fetches postings only for matched terms, cutting fuzzy disk I/O and memory allocations.

## 0.2.0

* **Bulk & Streaming Indexing (`search.index.*`)**:
  * Added `addDocuments(Iterable<T>, {batchSize = 1000, importId})`, `addDocumentsInBatches(Stream<List<T>>)`, `updateDocuments(...)`, `deleteDocumentsByIds(List<String>)`, and `clearIndex()`.
  * Automatic duplicate `docId` collapse within batches so dirty feeds never trigger SQLite `PRIMARY KEY` conflicts.
* **True Incremental Updates & Resumable Imports**:
  * Added deterministic `content_hash` storage (with non-destructive `ALTER TABLE` migration for older SQLite databases) so `updateDocuments` skips unchanged items.
  * Added `importId` checkpoint persistence (`getImportCheckpoint` / `clearImportCheckpoint`) to resume interrupted imports cleanly across app restarts.
* **Structured Highlight Positions & Configurable Snippets**:
  * Added `HighlightMatch(term, start, end)` spans in `hit.highlightPositions` for native Flutter `RichText` / `TextSpan` styling, plus `response.highlights` and `response.snippets`.
  * Added `snippets`, `maxSnippetLength`, and `maxSnippetsPerField` on `SearchOptions`.
* **Cooperative Search Cancellation**:
  * Added `SearchCancellationToken` and `SearchCancelledException` with immediate out-of-band `IsolateWorker` cancellation for rapid search-as-you-type UIs.
* **Cursor-Based Pagination**:
  * Added deterministic `(score DESC, docId ASC)` tie-breaking and hybrid `cursor` / `nextCursor` / `hasMore` pagination resilient to live dataset mutations.

## 0.1.1

* **Full pub.dev Scoring & Static Analysis Compliance**:
  * Migrated built-in widgets (`LocalSearchEmptyState`, `LocalSearchResultBuilder`) to `package:flutter/widgets.dart` for deprecation-free compatibility across Flutter `3.29` through `3.50+`.
  * Added `example/lib/main.dart` with a complete runnable Product Search example (unlocking the pub.dev **Example** tab).
  * Refined `pubspec.yaml` description length (166 chars) and fixed GitHub repository/issue tracker URLs.
  * Upgraded `README.md` with icons, a Product quickstart guide, AI/developer FAQ, and community sharing links.

## 0.1.0

* Initial production release of `flutter_local_search`.
* **Typed & Zero-Boilerplate Indexing**: Generic `FlutterLocalSearch<T>` with field weights, plus `fromJsonList` and `strings` factories.
* **BM25F Relevance Ranking**: Field-weighted Okapi BM25F scoring with persisted field weights and document-length normalization.
* **Typo-Tolerant Fuzzy Search**: Restricted Damerau-Levenshtein matching with term-length window pruning and relevance decay.
* **Prefix Autocomplete & Exact Phrase Search**: B-tree range prefix lookups and positional token proximity verification (`positions_blob`).
* **Query DSL & Boolean Parser**: Fluent `SearchQuery` builder and parser supporting quoted phrases, `AND`, `OR`, `NOT`, and `-term` exclusions.
* **Structured Filtering & Faceting**: SQLite JSON1 filters (`equals`, `inList`, `range`, `gt`, `gte`, `lt`, `lte`, `boolean`) with live facet counts.
* **Persistent SQLite WAL & Background Isolate Worker**: Non-blocking indexing and querying on iOS, Android, and desktop.
* **Built-in Empty State Widgets**: `LocalSearchEmptyState` and `LocalSearchResultBuilder<T>` plus `SearchResponse.isEmpty` helpers.
