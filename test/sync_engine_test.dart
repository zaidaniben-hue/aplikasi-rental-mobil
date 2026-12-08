import 'package:flutter_test/flutter_test.dart';
import 'package:rentdesk/services/local_cache_service.dart';
import 'package:rentdesk/services/sync_engine.dart';

SyncOperation _op(String id, {String type = 'create_booking'}) => SyncOperation(
      id: id,
      type: SyncOperationType.fromCode(type),
      payload: {'id': id},
      createdAt: DateTime.utc(2026, 1, 1),
    );

void main() {
  late List<List<SyncOperation>> persisted;
  late int changes;

  SyncEngine buildEngine({
    required Future<SyncFailure?> Function(SyncOperation op) execute,
    int maxRetries = 3,
  }) {
    return SyncEngine(
      execute: execute,
      persist: (queue) async => persisted.add(List.of(queue)),
      onChanged: () => changes++,
      maxRetries: maxRetries,
    );
  }

  Future<int> flush(SyncEngine engine, {bool reachable = true}) => engine.flush(
        isEnabled: () => true,
        checkReachable: () async => reachable,
        onAllFlushed: () async {},
      );

  setUp(() {
    persisted = [];
    changes = 0;
  });

  test('enqueue persists the queue and reports the pending count', () async {
    final engine = buildEngine(execute: (_) async => null);

    await engine.enqueue(_op('a'));

    expect(engine.pendingCount, 1);
    expect(persisted.single.single.id, 'a');
    expect(changes, 1);
  });

  test('flush replays operations in FIFO order and drains the queue', () async {
    final executed = <String>[];
    final engine = buildEngine(execute: (op) async {
      executed.add(op.id);
      return null;
    });
    await engine.enqueue(_op('a'));
    await engine.enqueue(_op('b'));

    final flushed = await flush(engine);

    expect(executed, ['a', 'b']);
    expect(flushed, 2);
    expect(engine.isEmpty, isTrue);
  });

  test('an unreachable backend leaves the queue untouched', () async {
    var attempts = 0;
    final engine = buildEngine(execute: (_) async {
      attempts++;
      return null;
    });
    await engine.enqueue(_op('a'));

    final flushed = await flush(engine, reachable: false);

    expect(flushed, 0);
    expect(attempts, 0);
    expect(engine.pendingCount, 1);
  });

  test('a failure stops the batch and increments the retry count', () async {
    final executed = <String>[];
    final engine = buildEngine(execute: (op) async {
      executed.add(op.id);
      return op.id == 'a' ? const SyncFailure('boom') : null;
    });
    await engine.enqueue(_op('a'));
    await engine.enqueue(_op('b'));

    await flush(engine);

    expect(executed, ['a']);
    expect(engine.pendingCount, 2);
    expect(engine.queue.first.retryCount, 1);
    expect(engine.queue.first.isDeadLetter, isFalse);
    expect(engine.queue.first.lastError, isNotNull);
  });

  test('exhausted retries become a dead letter that is skipped', () async {
    var attempts = 0;
    final engine = buildEngine(
      maxRetries: 2,
      execute: (_) async {
        attempts++;
        return const SyncFailure('boom');
      },
    );
    await engine.enqueue(_op('a'));

    await flush(engine);
    await flush(engine);

    expect(engine.failedCount, 1);
    expect(engine.queue.single.isDeadLetter, isTrue);
    expect(engine.queue.single.retryCount, 2);

    final attemptsAtDeadLetter = attempts;
    await flush(engine);
    expect(attempts, attemptsAtDeadLetter);
  });

  test('a dead letter does not block later operations', () async {
    final executed = <String>[];
    final engine = buildEngine(
      maxRetries: 1,
      execute: (op) async {
        executed.add(op.id);
        return op.id != 'poison' ? null : const SyncFailure('poison');
      },
    );
    await engine.enqueue(_op('poison'));
    await engine.enqueue(_op('healthy'));

    await flush(engine); // poison dies, healthy still queued
    await flush(engine); // poison skipped, healthy runs

    expect(executed, ['poison', 'healthy']);
    expect(engine.pendingCount, 1);
    expect(engine.failedCount, 1);
  });

  test('clearFailed drops dead letters only', () async {
    final engine = buildEngine(
      maxRetries: 1,
      execute: (_) async => const SyncFailure('boom'),
    );
    await engine.enqueue(_op('a'));
    await flush(engine);

    await engine.clearFailed();

    expect(engine.pendingCount, 0);
    expect(engine.failedCount, 0);
  });

  test('a permanent failure dead-letters immediately and does not block later operations', () async {
    final executed = <String>[];
    final engine = buildEngine(
      maxRetries: 5,
      execute: (op) async {
        executed.add(op.id);
        return op.id == 'poison'
            ? const SyncFailure('VIN sudah terdaftar', permanent: true)
            : null;
      },
    );
    await engine.enqueue(_op('poison'));
    await engine.enqueue(_op('healthy'));

    final flushed = await flush(engine);

    expect(executed, ['poison', 'healthy']);
    expect(flushed, 1);
    expect(engine.failedCount, 1);
    expect(engine.pendingCount, 1);
    expect(engine.queue.single.id, 'poison');
    expect(engine.queue.single.isDeadLetter, isTrue);
    expect(engine.queue.single.retryCount, 1);
    expect(engine.queue.single.lastError, 'VIN sudah terdaftar');
  });

  test('remove drops a single operation from the queue', () async {
    final engine = buildEngine(execute: (_) async => null);
    await engine.enqueue(_op('a'));
    await engine.enqueue(_op('b'));

    await engine.remove('a');

    expect(engine.pendingCount, 1);
    expect(engine.queue.single.id, 'b');
  });
}
