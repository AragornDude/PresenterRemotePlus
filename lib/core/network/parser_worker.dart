import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import '../protocol/protocol.dart';

/// Long-lived background isolate that turns raw host payloads into typed
/// [HostEvent]s: WebSocket frames via [parse], HTTP API bodies via [run].
///
/// Every frame goes through here — JSON decoding, base64 thumbnail decoding
/// and image hashing never touch the UI isolate. A single persistent isolate
/// (rather than `compute` per message) avoids spawn overhead on the many tiny
/// poll responses and preserves message order.
class ParserWorker {
  ParserWorker._(this._isolate, this._inbox, this._outbox, this._events, this._pending);

  final Isolate _isolate;
  final SendPort _inbox;
  final ReceivePort _outbox;
  final StreamController<HostEvent> _events;
  final Map<int, Completer<Object?>> _pending;
  int _nextTask = 0;

  Stream<HostEvent> get events => _events.stream;

  /// [version] selects the WebSocket adapter used by [parse]; pass null for
  /// a worker that only runs [run] tasks (HTTP API hosts).
  static Future<ParserWorker> spawn(ProtocolVersion? version) async {
    final outbox = ReceivePort('pp-parser-out');
    final events = StreamController<HostEvent>.broadcast();
    final pending = <int, Completer<Object?>>{};
    final ready = Completer<SendPort>();
    outbox.listen((msg) {
      if (msg is SendPort) {
        ready.complete(msg);
      } else if (msg is HostEvent) {
        events.add(msg);
      } else if (msg is _TaskResult) {
        final c = pending.remove(msg.id);
        if (c == null) return;
        msg.error == null ? c.complete(msg.value) : c.completeError(StateError(msg.error!));
      }
    });
    final isolate = await Isolate.spawn<_WorkerArgs>(
      _workerMain,
      (outbox.sendPort, version),
      debugName: 'pp-parser',
    );
    return ParserWorker._(isolate, await ready.future, outbox, events, pending);
  }

  /// Queues a raw frame for parsing. The resulting event arrives on [events].
  void parse(String frame) => _inbox.send(frame);

  /// Runs `fn(arg)` on the worker isolate and returns the result.
  ///
  /// [fn] must be a top-level or static function: a closure would carry its
  /// whole enclosing context (completers, `this`, …) to the isolate, which
  /// generally can't be sent. [arg] and the result must be plain data.
  Future<T> run<A, T>(T Function(A) fn, A arg) {
    final id = _nextTask++;
    final c = _pending[id] = Completer<Object?>();
    _inbox.send(_Task(id, fn, arg));
    return c.future.then((v) => v as T);
  }

  void dispose() {
    _isolate.kill(priority: Isolate.immediate);
    _outbox.close();
    _events.close();
    // Pending results are simply abandoned: their owner is shutting down.
    _pending.clear();
  }
}

typedef _WorkerArgs = (SendPort, ProtocolVersion?);

class _Task {
  _Task(this.id, this.fn, this.arg);
  final int id;
  final Function fn;
  final Object? arg;
}

class _TaskResult {
  _TaskResult(this.id, this.value, this.error);
  final int id;
  final Object? value;
  final String? error;
}

void _workerMain(_WorkerArgs args) {
  final (out, version) = args;
  final adapter = version == null ? null : adapterFor(version);
  final inbox = ReceivePort('pp-parser-in');
  out.send(inbox.sendPort);
  inbox.listen((msg) {
    if (msg is String && adapter != null) {
      out.send(decodeFrame(adapter, msg));
    } else if (msg is _Task) {
      try {
        out.send(_TaskResult(msg.id, Function.apply(msg.fn, [msg.arg]), null));
      } catch (e) {
        out.send(_TaskResult(msg.id, null, '$e'));
      }
    }
  });
}

/// Pure frame decoder; exposed for tests.
HostEvent decodeFrame(ProtocolAdapter adapter, String frame) {
  try {
    final json = jsonDecode(frame);
    if (json is! Map<String, dynamic>) {
      return const ParseFailure('Frame is not a JSON object');
    }
    return adapter.decode(json);
  } catch (e) {
    return ParseFailure('$e');
  }
}
