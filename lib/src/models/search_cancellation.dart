/// Exception thrown when an in-flight search request is cancelled via
/// [SearchCancellationToken].
class SearchCancelledException implements Exception {
  final String message;

  const SearchCancelledException([this.message = 'Search was cancelled.']);

  @override
  String toString() => 'SearchCancelledException: $message';
}

/// Cooperative cancellation token passed to `search()` or `searchQuery()`.
///
/// Useful for search-as-you-type UIs where rapid keystrokes should cancel
/// outdated background searches before they deliver stale results.
class SearchCancellationToken {
  bool _isCancelled = false;
  final List<void Function()> _listeners = [];

  /// Whether [cancel] has been called on this token.
  bool get isCancelled => _isCancelled;

  /// Marks the token as cancelled and notifies registered listeners.
  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final snapshot = List<void Function()>.from(_listeners);
    _listeners.clear();
    for (final listener in snapshot) {
      listener();
    }
  }

  /// Registers a callback invoked immediately if already cancelled,
  /// or when [cancel] is called.
  void addListener(void Function() listener) {
    if (_isCancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  /// Removes a previously registered listener.
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  /// Throws [SearchCancelledException] if this token has been cancelled.
  void throwIfCancelled() {
    if (_isCancelled) {
      throw const SearchCancelledException();
    }
  }
}
