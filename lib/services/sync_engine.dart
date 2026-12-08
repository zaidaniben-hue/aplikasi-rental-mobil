import 'local_cache_service.dart';

/// A single replay failure: a human-readable [message] and whether retrying the
/// same payload can ever succeed ([permanent]).
///
/// Permanent failures (unique violations, RLS denials, malformed payloads) are
/// dead-lettered immediately instead of burning every retry on a payload the
/// server will always reject.
class SyncFailure {
  const SyncFailure(this.message, {this.permanent = false});

  final String message;
  final bool permanent;

  @override
  String toString() => message;
}

/// Owns the offline sync queue: FIFO replay, retry with a cap, dead-lettering,
/// and persistence.
///
/// It deliberately knows nothing about Supabase or application state. The
/// owner supplies the executor (which replays one operation), the persistence
/// callback (which stores the queue for the active account), and a change
/// callback (usually `notifyListeners`).
class SyncEngine {
  SyncEngine({
    required Future<SyncFailure?> Function(SyncOperation op) execute,
    required Future<void> Function(List<SyncOperation> queue) persist,
    required void Function() onChanged,
    this.maxRetries = 5,
  })  : _execute = execute,
        _persist = persist,
        _onChanged = onChanged;

  final Future<SyncFailure?> Function(SyncOperation op) _execute;
  final Future<void> Function(List<SyncOperation> queue) _persist;
  final void Function() _onChanged;
  final int maxRetries;

  final List<SyncOperation> _queue = [];
  bool _isFlushing = false;

  List<SyncOperation> get queue => List.unmodifiable(_queue);
  int get pendingCount => _queue.length;
  int get failedCount => _queue.where((op) => op.isDeadLetter).length;
  bool get isEmpty => _queue.isEmpty;
  bool get isNotEmpty => _queue.isNotEmpty;

  /// Replaces the in-memory queue (used when restoring an account workspace).
  void restore(Iterable<SyncOperation> operations) {
    _queue
      ..clear()
      ..addAll(operations);
  }

  void clear() => _queue.clear();

  /// Adds an operation, persists the queue, and notifies.
  Future<void> enqueue(SyncOperation operation) async {
    _queue.add(operation);
    await _persist(_queue);
    _onChanged();
  }

  /// Replays queued operations in FIFO order.
  ///
  /// [isEnabled] gates the flush (offline mode forced or backend disconnected).
  /// [checkReachable] probes the network and must return false when offline.
  /// [onAllFlushed] runs once the queue drains successfully.
  Future<int> flush({
    required bool Function() isEnabled,
    required Future<bool> Function() checkReachable,
    required Future<void> Function() onAllFlushed,
  }) async {
    // Re-entrancy guard: enqueue and sync both trigger flushes.
    if (_isFlushing || !isEnabled() || _queue.isEmpty) return 0;

    if (!await checkReachable()) {
      _onChanged();
      return 0;
    }

    _isFlushing = true;
    try {
      int flushed = 0;
      bool stopOnFailure = false;

      // Process the queue in passes. A pass works on a snapshot so operations
      // enqueued while an HTTP call is in flight (for example a vehicle plus its
      // default service schedule) do not trigger a concurrent-modification
      // error, and they are picked up by the next pass instead of being lost.
      for (var pass = 0; pass < 5; pass++) {
        final snapshot = List<SyncOperation>.of(_queue);
        if (snapshot.isEmpty) break;
        final snapshotIds = snapshot.map((op) => op.id).toSet();
        final remaining = <SyncOperation>[];
        var processedAny = false;

        for (final op in snapshot) {
          if (stopOnFailure) {
            remaining.add(op);
            continue;
          }

          // Already gave up on this one; never retry it automatically.
          if (op.isDeadLetter) {
            remaining.add(op);
            continue;
          }

          processedAny = true;
          final failure = await _execute(op);
          if (failure == null) {
            flushed++;
          } else {
            final retries = op.retryCount + 1;
            final isDead = failure.permanent || retries >= maxRetries;
            remaining.add(
              op.copyWith(
                retryCount: retries,
                lastError: isDead && !failure.permanent
                    ? 'Gagal ${op.type.label} setelah $retries percobaan: ${failure.message}'
                    : failure.message,
                isDeadLetter: isDead,
              ),
            );
            // A permanent failure will never succeed on retry, so keep replaying
            // the rest of the queue. Transient failures stop the batch so later
            // operations do not overtake each other.
            if (!failure.permanent) stopOnFailure = true;
          }
        }

        final queuedDuringPass =
            _queue.where((op) => !snapshotIds.contains(op.id)).toList();
        // Do not resurrect an operation the user discarded while it was being
        // executed (e.g. a permanent failure that is already dead-lettered).
        final stillQueuedIds = _queue.map((op) => op.id).toSet();
        final retained = remaining.where((op) => stillQueuedIds.contains(op.id)).toList();
        _queue
          ..clear()
          ..addAll(retained)
          ..addAll(queuedDuringPass);
        await _persist(_queue);

        if (stopOnFailure || !processedAny || queuedDuringPass.isEmpty) break;
      }

      if (flushed > 0 && _queue.isEmpty) {
        await onAllFlushed();
      }
      _onChanged();
      return flushed;
    } finally {
      _isFlushing = false;
    }
  }

  /// Drops operations that exhausted their retries.
  Future<void> clearFailed() async {
    if (failedCount == 0) return;
    _queue.removeWhere((op) => op.isDeadLetter);
    await _persist(_queue);
    _onChanged();
  }

  /// Drops a single operation (used when the user discards a poisoned item).
  Future<void> remove(String operationId) async {
    final before = _queue.length;
    _queue.removeWhere((op) => op.id == operationId);
    if (_queue.length == before) return;
    await _persist(_queue);
    _onChanged();
  }

  /// Re-queues a dead-lettered operation for another sync attempt, keeping the
  /// original payload but resetting failure bookkeeping.
  Future<void> retryDeadLetter(SyncOperation operation) async {
    _queue.add(operation.copyWith(retryCount: 0, lastError: null, isDeadLetter: false));
    await _persist(_queue);
    _onChanged();
  }
}
