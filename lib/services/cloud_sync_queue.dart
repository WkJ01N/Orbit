/// Runs operations in submission order. Only the caller receives the error,
/// so a failed operation never prevents the next one from starting.
class SyncOperationQueue {
  Future<void>? _tail;

  Future<T> run<T>(Future<T> Function() action) {
    final result = (_tail ?? Future<void>.value()).then((_) => action());
    // A shared, idle queue must not retain the last caller's scheduling zone.
    // Only the final operation may release it, including on failure.
    late final Future<void> tail;
    void finish() {
      if (identical(_tail, tail)) _tail = null;
    }

    tail = result.then<void>(
      (_) => finish(),
      onError: (Object _, StackTrace _) => finish(),
    );
    _tail = tail;
    return result;
  }
}

final _localChanges = SyncOperationQueue();

/// WeMUST, Moodle and WebDAV share the same local schedule. Keep the read,
/// diff and write together, without holding the queue during network I/O
/// or provider refreshes. Actions must not enqueue another local change.
Future<T> serializeSyncChanges<T>(Future<T> Function() action) =>
    _localChanges.run(action);
