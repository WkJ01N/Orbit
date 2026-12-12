/// Runs operations in submission order. Only the caller receives the error,
/// so a failed operation never prevents the next one from starting.
class SyncOperationQueue {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

final _localChanges = SyncOperationQueue();

/// WeMUST, Moodle and WebDAV share the same local schedule. Keep the read,
/// diff and write together, without holding the queue during network I/O
/// or provider refreshes. Actions must not enqueue another local change.
Future<T> serializeSyncChanges<T>(Future<T> Function() action) =>
    _localChanges.run(action);
