import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';

import '../models/host_config.dart';
import '../protocol/protocol.dart';
import 'parser_worker.dart';
import 'rest_connection.dart';

enum ConnectionPhase { idle, connecting, authenticating, connected, reconnecting, authFailed }

@immutable
class ConnectionStatus {
  const ConnectionStatus(this.phase, {this.message, this.canControl = true});
  final ConnectionPhase phase;
  final String? message;

  /// False when the host granted observe-only access.
  final bool canControl;

  bool get isConnected => phase == ConnectionPhase.connected;
}

/// Thumbnail hashes the cache already holds for a presentation, by slide
/// index. Lets a connection skip downloading images that haven't changed.
typedef KnownThumbnails = Map<int, int> Function(String path);

/// A live link to one host: connects, reconnects with backoff, detects dead
/// links, sends [RemoteCommand]s and exposes decoded [HostEvent]s.
///
/// Commands are never queued while disconnected — replaying a stale "next
/// slide" after a reconnect mid-service would be worse than dropping it.
abstract interface class HostConnection {
  factory HostConnection(HostConfig host, {KnownThumbnails? knownThumbnails}) => switch (host.version.transport) {
        ProtocolTransport.legacyWebSocket => LegacyHostConnection(host),
        ProtocolTransport.restApi => RestHostConnection(host, knownThumbnails: knownThumbnails),
      };

  HostConfig get host;
  ValueNotifier<ConnectionStatus> get status;
  Stream<HostEvent> get events;
  bool get isConnected;

  /// Whether this host can carry out [command] at all (e.g. some clear
  /// targets exist only on some versions).
  bool supports(RemoteCommand command);

  Future<void> start();

  /// Skips any backoff wait, and retries after an auth failure.
  void retryNow();

  /// Sends [command] if connected. Returns false if it was not sent.
  bool send(RemoteCommand command);

  Future<void> dispose();
}

/// The legacy remote WebSocket (Pro6): one socket, password login.
class LegacyHostConnection implements HostConnection {
  LegacyHostConnection(this.host) : adapter = adapterFor(host.version);

  @override

  final HostConfig host;
  final ProtocolAdapter adapter;

  @override
  bool supports(RemoteCommand command) => adapter.supports(command);

  /// No frame for this long while connected ⇒ link is considered dead.
  /// The state layer polls every few seconds, so a live host is never silent
  /// this long.
  static const staleAfter = Duration(seconds: 15);
  static const authTimeout = Duration(seconds: 8);

  @override
  final status = ValueNotifier(const ConnectionStatus(ConnectionPhase.idle));
  final _events = StreamController<HostEvent>.broadcast();
  @override
  Stream<HostEvent> get events => _events.stream;

  @override
  bool get isConnected => status.value.isConnected;

  ParserWorker? _worker;
  StreamSubscription<HostEvent>? _workerSub;
  IOWebSocketChannel? _channel;
  Timer? _watchdog;
  Completer<void>? _wake;
  bool _started = false;
  bool _disposed = false;
  int _attempt = 0;
  int _closedDuringAuth = 0;
  DateTime _lastRx = DateTime.now();
  DateTime _phaseSince = DateTime.now();

  @override
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _worker = await ParserWorker.spawn(host.version);
    if (_disposed) {
      _worker!.dispose();
      return;
    }
    _workerSub = _worker!.events.listen(_onEvent);
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) => _checkLiveness());
    unawaited(_runLoop());
  }

  @override
  void retryNow() {
    if (status.value.phase == ConnectionPhase.authFailed) {
      _closedDuringAuth = 0;
      _setPhase(ConnectionPhase.connecting);
    }
    _wakeUp();
  }

  @override
  bool send(RemoteCommand command) {
    final channel = _channel;
    if (!isConnected || channel == null || !adapter.supports(command)) {
      return false;
    }
    return _sendRaw(channel, adapter.encode(command));
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _watchdog?.cancel();
    _wakeUp();
    await _channel?.sink.close();
    await _workerSub?.cancel();
    _worker?.dispose();
    await _events.close();
  }

  // ---------------------------------------------------------------------------

  Future<void> _runLoop() async {
    while (!_disposed) {
      if (status.value.phase == ConnectionPhase.authFailed) {
        await _sleep(null); // until retryNow()
        continue;
      }
      _setPhase(_attempt == 0 ? ConnectionPhase.connecting : ConnectionPhase.reconnecting,
          message: status.value.message);
      String? error;
      try {
        await _session();
      } catch (e) {
        error = _describe(e);
      }
      _channel = null;
      if (_disposed) break;
      if (status.value.phase == ConnectionPhase.authenticating) {
        // Host hung up before answering auth: usually a bad password or the
        // wrong protocol version. Stop hammering it after a few tries.
        if (++_closedDuringAuth >= 3) {
          _setPhase(ConnectionPhase.authFailed,
              message: 'Host closed the connection during login. '
                  'Check the password and ProPresenter version.');
          continue;
        }
      }
      if (status.value.phase == ConnectionPhase.authFailed) continue;
      _attempt++;
      final delay = Duration(seconds: min(10, 1 << min(_attempt - 1, 4)));
      _setPhase(ConnectionPhase.reconnecting,
          message: '${error ?? 'Connection lost'} — retrying in ${delay.inSeconds}s');
      await _sleep(delay);
    }
  }

  Future<void> _session() async {
    final uri = Uri(
      scheme: 'ws',
      host: host.address.trim(),
      port: host.port,
      path: adapter.endpointPath,
    );
    final channel = IOWebSocketChannel.connect(uri, connectTimeout: const Duration(seconds: 5));
    await channel.ready;
    if (_disposed) {
      await channel.sink.close();
      return;
    }
    _channel = channel;
    _lastRx = DateTime.now();
    _setPhase(ConnectionPhase.authenticating);
    _sendRaw(channel, adapter.encode(Authenticate(host.password)));

    await for (final frame in channel.stream) {
      _lastRx = DateTime.now();
      if (frame is String) {
        _worker!.parse(frame);
      } else if (frame is List<int>) {
        _worker!.parse(utf8.decode(frame, allowMalformed: true));
      }
    }
  }

  void _onEvent(HostEvent event) {
    if (event is AuthResult) {
      if (event.authenticated) {
        _attempt = 0;
        _closedDuringAuth = 0;
        _setPhase(
          ConnectionPhase.connected,
          message: event.canControl ? null : 'Observe-only: this password cannot control slides',
          canControl: event.canControl,
        );
      } else {
        _setPhase(ConnectionPhase.authFailed, message: event.error ?? 'Wrong password');
        _channel?.sink.close();
      }
    } else if (event is ParseFailure) {
      debugPrint('ProPresenter frame could not be parsed: ${event.message}');
    }
    if (!_events.isClosed) _events.add(event);
  }

  void _checkLiveness() {
    final phase = status.value.phase;
    final now = DateTime.now();
    final dead = (phase == ConnectionPhase.connected && now.difference(_lastRx) > staleAfter) ||
        (phase == ConnectionPhase.authenticating && now.difference(_phaseSince) > authTimeout);
    if (dead) _channel?.sink.close();
  }

  bool _sendRaw(IOWebSocketChannel channel, Map<String, Object?> payload) {
    try {
      channel.sink.add(jsonEncode(payload));
      return true;
    } catch (_) {
      return false;
    }
  }

  void _setPhase(ConnectionPhase phase, {String? message, bool canControl = true}) {
    if (_disposed) return;
    if (phase != status.value.phase) _phaseSince = DateTime.now();
    status.value = ConnectionStatus(phase, message: message, canControl: canControl);
  }

  Future<void> _sleep(Duration? duration) async {
    final wake = _wake = Completer<void>();
    final timer = duration == null ? null : Timer(duration, () => _wakeUp());
    await wake.future;
    timer?.cancel();
  }

  void _wakeUp() {
    final wake = _wake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }

  static String _describe(Object e) => describeNetworkError(e);
}

/// Short, user-facing description of a connection error.
String describeNetworkError(Object e) {
  final text = '$e';
  if (text.contains('Connection refused')) return 'Host refused the connection';
  if (text.contains('timed out') || text.contains('TimeoutException')) {
    return 'Host did not respond';
  }
  if (text.contains('No route to host') || text.contains('Network is unreachable')) {
    return 'Host unreachable — check Wi-Fi';
  }
  return 'Connection error';
}
