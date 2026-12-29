import 'dart:async';

/// Replaceable JavaScript runtime abstraction isolating plugin execution
/// from the concrete JS binding (`quickjs_engine`, `flutter_js`, or test fake).
abstract class JsEngine {
  Future<void> initialize();

  /// Synchronously evaluates JS code inside the isolated runtime and returns
  /// the stringified result (or throws on JS syntax/runtime errors).
  Future<String> evaluate(String code, {String? sourceUrl});

  /// Registers an async host callback invoked by JS via the runtime bridge.
  void registerAsyncHandler(
    String name,
    Future<String> Function(String payloadJson) handler,
  );

  /// Evaluates a JS expression that may return a Promise and awaits its
  /// resolved string value without busy-polling.
  Future<String> evaluateAsyncResult(
    String expression, {
    Duration timeout = const Duration(seconds: 15),
    Future<void>? cancelFuture,
  });

  Future<void> dispose();
}

typedef JsEngineFactory = JsEngine Function();
