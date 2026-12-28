import 'dart:async';
import 'dart:convert';

import 'package:quickjs_engine/quickjs_engine.dart';

import '../models/plugin_models.dart';
import 'js_engine.dart';

/// QuickJS-NG implementation backed by `quickjs_engine` (`QuickJsRuntime2`).
/// Uses an event-driven Promise bridge over `sendMessage` instead of the
/// package's broken `callFunction`/`handlePromise` helper.
class QuickJsEngineImpl implements JsEngine {
  static const int _defaultStackSize = 2 * 1024 * 1024;
  static const int _defaultMemoryLimit = 64 * 1024 * 1024;
  static const int _defaultSyncTimeoutMs = 5000;

  QuickJsRuntime2? _runtime;
  bool _disposed = false;
  int _invokeSeq = 0;

  final Map<String, Future<String> Function(String payloadJson)> _handlers = {};
  final Map<String, Completer<String>> _pendingInvokes = {};
  final Map<int, Timer> _timers = {};

  static const String _bridgeBootstrapJs = r'''
(function (root) {
  var _nextNativeId = 1;
  var _nativePending = Object.create(null);
  var _nextTimerId = 1;
  var _timerCbs = Object.create(null);

  function defConst(name, fn) {
    try {
      Object.defineProperty(root, name, {
        value: fn,
        writable: false,
        configurable: false,
        enumerable: false
      });
    } catch (_) {
      root[name] = fn;
    }
  }

  defConst('__jmlisNativeDone', function (reqId, ok, payloadJson) {
    var entry = _nativePending[reqId];
    if (!entry) return;
    delete _nativePending[reqId];
    var parsed;
    try {
      parsed = payloadJson ? JSON.parse(payloadJson) : null;
    } catch (_) {
      parsed = payloadJson;
    }
    if (ok) {
      entry.resolve(parsed);
    } else {
      var errMsg = (parsed && parsed.message) ? String(parsed.message) : String(parsed || 'Native error');
      var err = new Error(errMsg);
      if (parsed && parsed.code) err.code = String(parsed.code);
      if (parsed && parsed.statusCode !== undefined) err.statusCode = Number(parsed.statusCode);
      if (parsed && parsed.extra !== undefined) err.extra = parsed.extra;
      entry.reject(err);
    }
  });

  defConst('__jmlisCallNative', function (handlerName, payload) {
    return new Promise(function (resolve, reject) {
      var reqId = String(_nextNativeId++);
      _nativePending[reqId] = { resolve: resolve, reject: reject };
      try {
        sendMessage('jmlis_native', JSON.stringify({
          reqId: reqId,
          handler: String(handlerName),
          payload: typeof payload === 'string' ? payload : JSON.stringify(payload === undefined ? null : payload)
        }));
      } catch (e) {
        delete _nativePending[reqId];
        reject(e);
      }
    });
  });

  defConst('__jmlisTrackInvoke', function (invokeId, promiseOrValue) {
    Promise.resolve(promiseOrValue).then(
      function (res) {
        sendMessage('jmlis_invoke_done', JSON.stringify({
          invokeId: String(invokeId),
          ok: true,
          value: typeof res === 'string' ? res : JSON.stringify(res === undefined ? null : res)
        }));
      },
      function (err) {
        var msg = (err && err.message) ? String(err.message) : String(err || 'JS error');
        var code = (err && err.code) ? String(err.code) : 'INTERNAL';
        var payload = { code: code, message: msg };
        if (err && err.statusCode !== undefined && Number.isFinite(Number(err.statusCode))) {
          payload.statusCode = Number(err.statusCode);
        }
        sendMessage('jmlis_invoke_done', JSON.stringify({
          invokeId: String(invokeId),
          ok: false,
          error: JSON.stringify(payload)
        }));
      }
    );
    return 'pending';
  });

  defConst('__jmlisTimerFire', function (timerId) {
    var entry = _timerCbs[timerId];
    if (!entry) return;
    delete _timerCbs[timerId];
    try {
      entry.fn.apply(null, entry.args);
    } catch (_) {}
  });

  // Override QuickJsRuntime2's uncancelled setTimeout so disposed engines
  // cannot be resurrected by late timers and pending Promises always drain.
  root.setTimeout = function (fn, delay) {
    if (typeof fn !== 'function') return 0;
    var id = _nextTimerId++;
    var ms = Number(delay);
    if (!Number.isFinite(ms) || ms < 0) ms = 0;
    if (ms > 60000) ms = 60000;
    var extraArgs = Array.prototype.slice.call(arguments, 2);
    _timerCbs[id] = { fn: fn, args: extraArgs };
    try {
      sendMessage('jmlis_set_timeout', JSON.stringify({ id: id, ms: Math.floor(ms) }));
    } catch (_) {
      delete _timerCbs[id];
      return 0;
    }
    return id;
  };

  root.clearTimeout = function (id) {
    var numId = Number(id);
    if (!_timerCbs[numId]) return;
    delete _timerCbs[numId];
    try {
      sendMessage('jmlis_clear_timeout', JSON.stringify({ id: numId }));
    } catch (_) {}
  };
})(typeof globalThis !== 'undefined' ? globalThis : this);
''';

  @override
  Future<void> initialize() async {
    if (_disposed) {
      throw const PluginException(PluginErrorCode.internal, 'JS 引擎已销毁');
    }
    if (_runtime != null) return;
    final rt = QuickJsRuntime2(
      stackSize: _defaultStackSize,
      memoryLimit: _defaultMemoryLimit,
      timeout: _defaultSyncTimeoutMs,
    );

    try {
      rt.onMessage('jmlis_set_timeout', (dynamic args) {
        if (_disposed || args is! Map) return;
        final id = (args['id'] as num?)?.toInt() ?? 0;
        final ms = ((args['ms'] as num?)?.toInt() ?? 0).clamp(0, 60000);
        if (id <= 0) return;
        _timers.remove(id)?.cancel();
        _timers[id] = Timer(Duration(milliseconds: ms), () {
          _timers.remove(id);
          final live = _runtime;
          if (_disposed || live == null) return;
          try {
            live.evaluate('globalThis.__jmlisTimerFire($id);', name: 'jmlis_timer.js');
            live.executePendingJob();
          } catch (_) {}
        });
      });

      rt.onMessage('jmlis_clear_timeout', (dynamic args) {
        if (args is! Map) return;
        final id = (args['id'] as num?)?.toInt() ?? 0;
        _timers.remove(id)?.cancel();
      });

      rt.onMessage('jmlis_native', (dynamic args) {
        if (_disposed || args is! Map) return;
        final reqId = args['reqId']?.toString() ?? '';
        final handlerName = args['handler']?.toString() ?? '';
        final payload = args['payload']?.toString() ?? 'null';
        if (reqId.isEmpty) return;

        final handler = _handlers[handlerName];
        if (handler == null) {
          scheduleMicrotask(() {
            _completeNativeCall(
              reqId,
              ok: false,
              payloadJson: jsonEncode({'code': 'UNSUPPORTED', 'message': 'Unknown handler: $handlerName'}),
            );
          });
          return;
        }

        unawaited(() async {
          try {
            final resultJson = await handler(payload);
            _completeNativeCall(reqId, ok: true, payloadJson: resultJson);
          } on PluginException catch (e) {
            _completeNativeCall(
              reqId,
              ok: false,
              payloadJson: jsonEncode({
                'code': e.code.wireName,
                'message': e.message,
                if (e.statusCode != null) 'statusCode': e.statusCode,
                if (e.extra != null) 'extra': e.extra,
              }),
            );
          } catch (e) {
            _completeNativeCall(
              reqId,
              ok: false,
              payloadJson: jsonEncode({
                'code': 'INTERNAL',
                'message': '$e'.replaceFirst('Exception: ', ''),
              }),
            );
          }
        }());
      });

      rt.onMessage('jmlis_invoke_done', (dynamic args) {
        if (args is! Map) return;
        final invokeId = args['invokeId']?.toString() ?? '';
        final completer = _pendingInvokes.remove(invokeId);
        if (completer == null || completer.isCompleted) return;
        if (args['ok'] == true) {
          completer.complete(args['value']?.toString() ?? 'null');
        } else {
          final errRaw = args['error']?.toString() ?? '';
          try {
            final errMap = jsonDecode(errRaw);
            if (errMap is Map) {
              completer.completeError(
                PluginException.fromJson(Map<String, dynamic>.from(errMap)),
              );
              return;
            }
          } catch (_) {}
          completer.completeError(PluginException(PluginErrorCode.internal, errRaw));
        }
      });

      final evalRes = rt.evaluate(_bridgeBootstrapJs, name: 'jmlis_bridge_bootstrap.js');
      if (evalRes.isError) {
        throw PluginException(
          PluginErrorCode.internal,
          'JS 桥接初始化失败: ${evalRes.stringResult}',
        );
      }
      rt.executePendingJob();
      _runtime = rt;
    } catch (_) {
      for (final t in _timers.values) {
        t.cancel();
      }
      _timers.clear();
      JavascriptRuntime.channelFunctionsRegistered.remove(rt.getEngineInstanceId());
      try {
        rt.dispose();
      } catch (_) {}
      rethrow;
    }
  }

  void _completeNativeCall(
    String reqId, {
    required bool ok,
    required String payloadJson,
  }) {
    final rt = _runtime;
    if (_disposed || rt == null) return;
    try {
      final safeReqId = jsonEncode(reqId);
      final safePayload = jsonEncode(payloadJson);
      final evalRes = rt.evaluate(
        'globalThis.__jmlisNativeDone($safeReqId, ${ok ? 'true' : 'false'}, $safePayload);',
        name: 'jmlis_native_cb.js',
      );
      if (evalRes.isError) {
        final msg = evalRes.stringResult;
        for (final c in _pendingInvokes.values.toList(growable: false)) {
          if (!c.isCompleted) {
            c.completeError(
              PluginException(PluginErrorCode.internal, 'JS 回调执行失败: $msg'),
            );
          }
        }
        _pendingInvokes.clear();
        return;
      }
      rt.executePendingJob();
    } catch (e) {
      for (final c in _pendingInvokes.values.toList(growable: false)) {
        if (!c.isCompleted) {
          c.completeError(
            PluginException(PluginErrorCode.internal, 'JS 回调异常: $e'),
          );
        }
      }
      _pendingInvokes.clear();
    }
  }

  @override
  void registerAsyncHandler(
    String name,
    Future<String> Function(String payloadJson) handler,
  ) {
    _handlers[name] = handler;
  }

  @override
  Future<String> evaluate(String code, {String? sourceUrl}) async {
    final rt = _runtime;
    if (_disposed || rt == null) {
      throw const PluginException(PluginErrorCode.internal, 'JS 引擎未初始化或已销毁');
    }
    final res = rt.evaluate(code, name: sourceUrl ?? '<plugin>');
    rt.executePendingJob();
    if (res.isError) {
      throw PluginException(
        PluginErrorCode.parse,
        'JS 执行错误: ${res.stringResult}',
      );
    }
    return res.stringResult;
  }

  @override
  Future<String> evaluateAsyncResult(
    String expression, {
    Duration timeout = const Duration(seconds: 15),
    Future<void>? cancelFuture,
  }) async {
    final rt = _runtime;
    if (_disposed || rt == null) {
      throw const PluginException(PluginErrorCode.internal, 'JS 引擎未初始化或已销毁');
    }
    final invokeId = 'inv_${++_invokeSeq}';
    final completer = Completer<String>();
    _pendingInvokes[invokeId] = completer;

    final wrapped = 'globalThis.__jmlisTrackInvoke(${jsonEncode(invokeId)}, ($expression));';
    final evalRes = rt.evaluate(wrapped, name: 'jmlis_invoke.js');
    rt.executePendingJob();
    if (evalRes.isError) {
      _pendingInvokes.remove(invokeId);
      throw PluginException(
        PluginErrorCode.parse,
        'JS 调用异常: ${evalRes.stringResult}',
      );
    }

    if (cancelFuture != null) {
      unawaited(cancelFuture.then((_) {
        final pending = _pendingInvokes.remove(invokeId);
        if (pending != null && !pending.isCompleted) {
          pending.completeError(
            const PluginException(PluginErrorCode.timeout, '请求已取消'),
          );
        }
      }, onError: (_) {}));
    }

    try {
      return await completer.future.timeout(timeout);
    } on TimeoutException {
      _pendingInvokes.remove(invokeId);
      throw PluginException(
        PluginErrorCode.timeout,
        '插件执行超时 (${timeout.inSeconds}s)',
      );
    } finally {
      _pendingInvokes.remove(invokeId);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final t in _timers.values) {
      t.cancel();
    }
    _timers.clear();
    for (final c in _pendingInvokes.values) {
      if (!c.isCompleted) {
        c.completeError(const PluginException(PluginErrorCode.timeout, '插件实例已回收'));
      }
    }
    _pendingInvokes.clear();
    _handlers.clear();

    final rt = _runtime;
    _runtime = null;
    if (rt != null) {
      JavascriptRuntime.channelFunctionsRegistered.remove(rt.getEngineInstanceId());
      try {
        rt.dispose();
      } catch (_) {}
    }
  }
}
