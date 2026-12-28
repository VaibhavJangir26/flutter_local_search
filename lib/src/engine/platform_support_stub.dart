import '../storage/memory_storage.dart';
import '../storage/storage_adapter.dart';

/// Whether native file-backed SQLite WAL storage and background isolates are available.
const bool kSupportsNativeStorage = false;

/// Returns a placeholder index name on Web where file paths are unused.
Future<String> resolveDefaultDbPath(String indexName) async => '$indexName.db';

/// Creates the default in-memory storage adapter for Web builds.
StorageAdapter createDefaultStorage(String dbPath) => MemoryStorage();
