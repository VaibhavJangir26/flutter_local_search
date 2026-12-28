import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../storage/sqlite_storage.dart';
import '../storage/storage_adapter.dart';

/// Whether native file-backed SQLite WAL storage and background isolates are available.
const bool kSupportsNativeStorage = true;

/// Resolves the application documents directory database path for [indexName].
Future<String> resolveDefaultDbPath(String indexName) async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    return p.join(dir.path, '$indexName.db');
  } catch (_) {
    // Fallback when path_provider is unavailable (pure Dart VM / CLI tests)
    return '$indexName.db';
  }
}

/// Creates the default persistent SQLite WAL storage adapter for native builds.
StorageAdapter createDefaultStorage(String dbPath) =>
    SqliteStorage(dbPath: dbPath);
