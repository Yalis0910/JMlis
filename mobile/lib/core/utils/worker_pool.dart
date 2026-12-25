import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;

import '../platform/platform_capabilities.dart';

class _WorkerRequest {
  final int id;
  final Function fn;
  final Object? payload;

  const _WorkerRequest(this.id, this.fn, this.payload);
}

class _WorkerResponse {
  final int id;
  final bool ok;
  final dynamic result;
  final String? error;
  final String? stackTrace;

  const _WorkerResponse.success(this.id, this.result)
      : ok = true,
        error = null,
        stackTrace = null;

  const _WorkerResponse.failure(this.id, this.error, this.stackTrace)
      : ok = false,
        result = null;
}

class _QueuedTask {
  final Function fn;
  final Object? payload;
  final Completer<dynamic> completer;

  _QueuedTask(this.fn, this.payload, this.completer);
}

class _PoolWorker {
  final Isolate isolate;
  final SendPort sendPort;
  final ReceivePort responsePort;
  final ReceivePort exitPort;
  final ReceivePort errorPort;
  bool busy = false;
  bool dead = false;
  int? activeTaskId;
  Completer<dynamic>? activeCompleter;

  _PoolWorker({
    required this.isolate,
    required this.sendPort,
    required this.responsePort,
    required this.exitPort,
    required this.errorPort,
  });

  void closePorts() {
    responsePort.close();
    exitPort.close();
    errorPort.close();
  }
}

void _workerEntryPoint(SendPort mainSendPort) {
  final cmdPort = ReceivePort();
  mainSendPort.send(cmdPort.sendPort);

  cmdPort.listen((dynamic raw) {
    if (raw == null) {
      cmdPort.close();
      return;
    }
    if (raw is! _WorkerRequest) return;
    try {
      final value = Function.apply(raw.fn, <dynamic>[raw.payload]);
      mainSendPort.send(_WorkerResponse.success(raw.id, value));
    } catch (e, st) {
      mainSendPort.send(_WorkerResponse.failure(raw.id, '$e', '$st'));
    }
  });
}

/// Persistent, self-healing Isolate worker pool for CPU-bound tasks
/// (offline image encoding, fallback strip descrambling, large API AES/JSON decoding).
///
/// Avoids repeated `Isolate.run` spawn/teardown overhead while guaranteeing
/// that worker exceptions or crashes never deadlock pending callers.
class BackgroundWorkerPool {
  static final BackgroundWorkerPool instance = BackgroundWorkerPool(
    maxWorkers: isDesktopPlatform ? 4 : 2,
  );

  final int maxWorkers;
  final List<_PoolWorker> _workers = <_PoolWorker>[];
  final Queue<_QueuedTask> _queue = Queue<_QueuedTask>();
  int _spawning = 0;
  int _taskSeq = 0;
  bool _disposed = false;

  BackgroundWorkerPool({required int maxWorkers})
      : maxWorkers = math.max(1, maxWorkers);

  int get activeWorkerCount => _workers.length;

  /// Runs a top-level or static function [fn] with [payload] on a pooled worker Isolate.
  Future<Res> run<Req, Res>(
    Res Function(Req payload) fn,
    Req payload,
  ) {
    if (_disposed) {
      return Future<Res>.error(StateError('BackgroundWorkerPool has been disposed'));
    }
    final completer = Completer<dynamic>();
    _queue.add(_QueuedTask(fn, payload, completer));
    _pump();
    return completer.future.then((dynamic value) => value as Res);
  }

  void _pump() {
    if (_disposed || _queue.isEmpty) return;

    for (final worker in _workers) {
      if (!worker.busy && !worker.dead) {
        final task = _queue.removeFirst();
        _dispatch(worker, task);
        if (_queue.isEmpty) return;
      }
    }

    while (_queue.isNotEmpty && (_workers.length + _spawning) < maxWorkers) {
      _spawning++;
      unawaited(_spawnWorker());
    }
  }

  void _dispatch(_PoolWorker worker, _QueuedTask task) {
    final id = ++_taskSeq;
    worker.busy = true;
    worker.activeTaskId = id;
    worker.activeCompleter = task.completer;
    try {
      worker.sendPort.send(_WorkerRequest(id, task.fn, task.payload));
    } catch (e, st) {
      worker.busy = false;
      worker.activeTaskId = null;
      worker.activeCompleter = null;
      if (!task.completer.isCompleted) {
        task.completer.completeError(e, st);
      }
      _retireWorker(worker, reason: 'Failed to dispatch task: $e');
      _pump();
    }
  }

  Future<void> _spawnWorker() async {
    final responsePort = ReceivePort();
    final exitPort = ReceivePort();
    final errorPort = ReceivePort();
    final readyCompleter = Completer<SendPort>();

    _PoolWorker? worker;

    responsePort.listen((dynamic message) {
      if (!readyCompleter.isCompleted && message is SendPort) {
        readyCompleter.complete(message);
        return;
      }
      if (worker == null || message is! _WorkerResponse) return;
      final w = worker;
      if (w.activeTaskId != message.id) return;
      final c = w.activeCompleter;
      w.busy = false;
      w.activeTaskId = null;
      w.activeCompleter = null;

      if (c != null && !c.isCompleted) {
        if (message.ok) {
          c.complete(message.result);
        } else {
          c.completeError(
            StateError(message.error ?? 'Worker task failed'),
            message.stackTrace != null
                ? StackTrace.fromString(message.stackTrace!)
                : StackTrace.current,
          );
        }
      }
      _pump();
    });

    try {
      final isolate = await Isolate.spawn(
        _workerEntryPoint,
        responsePort.sendPort,
        onExit: exitPort.sendPort,
        onError: errorPort.sendPort,
        debugName: 'jmlis_worker_${_workers.length}',
      );

      final sendPort = await readyCompleter.future.timeout(const Duration(seconds: 10));

      if (_disposed) {
        isolate.kill(priority: Isolate.immediate);
        responsePort.close();
        exitPort.close();
        errorPort.close();
        return;
      }

      worker = _PoolWorker(
        isolate: isolate,
        sendPort: sendPort,
        responsePort: responsePort,
        exitPort: exitPort,
        errorPort: errorPort,
      );

      errorPort.listen((dynamic errPair) {
        final w = worker;
        if (w == null || w.dead) return;
        _retireWorker(w, reason: 'Worker isolate uncaught error: $errPair');
        _pump();
      });

      exitPort.listen((_) {
        final w = worker;
        if (w == null || w.dead) return;
        _retireWorker(w, reason: 'Worker isolate exited unexpectedly');
        _pump();
      });

      _workers.add(worker);
    } catch (e, st) {
      responsePort.close();
      exitPort.close();
      errorPort.close();
      // If no other workers are alive or spawning, fail queued tasks so callers never hang.
      if (_workers.isEmpty && _spawning <= 1) {
        while (_queue.isNotEmpty) {
          final task = _queue.removeFirst();
          if (!task.completer.isCompleted) {
            task.completer.completeError(e, st);
          }
        }
      }
    } finally {
      _spawning = math.max(0, _spawning - 1);
      _pump();
    }
  }

  void _retireWorker(_PoolWorker worker, {required String reason}) {
    if (worker.dead) return;
    worker.dead = true;
    _workers.remove(worker);
    final pending = worker.activeCompleter;
    worker.busy = false;
    worker.activeTaskId = null;
    worker.activeCompleter = null;
    try {
      worker.isolate.kill(priority: Isolate.immediate);
    } catch (_) {}
    worker.closePorts();
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError(reason));
    }
  }

  /// Shuts down all workers and cancels any remaining queued tasks.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final copy = List<_PoolWorker>.from(_workers);
    for (final w in copy) {
      try {
        w.sendPort.send(null);
      } catch (_) {}
      _retireWorker(w, reason: 'BackgroundWorkerPool disposed');
    }
    while (_queue.isNotEmpty) {
      final task = _queue.removeFirst();
      if (!task.completer.isCompleted) {
        task.completer.completeError(StateError('BackgroundWorkerPool disposed'));
      }
    }
  }
}
