import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../models/host_config.dart';
import '../models/playlist.dart';
import '../models/presentation.dart';
import '../protocol/protocol.dart';
import '../protocol/rest_api.dart';
import 'host_connection.dart';
import 'parser_worker.dart';

/// Connection to a host over ProPresenter's HTTP API (7.9+, 17, 18).
///
/// * "Connected" means `GET /version` answered as a ProPresenter host.
/// * Other operators' slide changes arrive instantly over the chunked
///   `presentation/slide_index` stream; the state layer's polling backs it up.
/// * Two network failures in a row (or the stream dropping) mark the link
///   dead and start reconnecting with backoff.
/// * JSON is decoded on the parser isolate.
class RestHostConnection implements HostConnection {
  RestHostConnection(this.host, {this.knownThumbnails});

  @override
  final HostConfig host;
  final KnownThumbnails? knownThumbnails;

  static const requestTimeout = Duration(seconds: 8);
  static const _thumbnailConcurrency = 4;

  @override
  final status = ValueNotifier(const ConnectionStatus(ConnectionPhase.idle));
  final _events = StreamController<HostEvent>.broadcast();
  @override
  Stream<HostEvent> get events => _events.stream;
  @override
  bool get isConnected => status.value.isConnected;

  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 4)
    ..idleTimeout = const Duration(seconds: 20)
    ..maxConnectionsPerHost = 6;

  ParserWorker? _worker;
  Completer<void>? _wake;
  Completer<void>? _lost;
  HttpClientRequest? _streamRequest;
  bool _started = false;
  bool _disposed = false;
  int _attempt = 0;
  int _failures = 0;

  @override
  bool supports(RemoteCommand command) => switch (command) {
        Clear(:final target) => _clearLayers(target).isNotEmpty,
        _ => true,
      };

  @override
  Future<void> start() async {
    if (_started) return;
    _started = true;
    _worker = await ParserWorker.spawn(null);
    if (_disposed) {
      _worker!.dispose();
      return;
    }
    unawaited(_runLoop());
  }

  @override
  void retryNow() => _wakeUp();

  @override
  bool send(RemoteCommand command) {
    if (!isConnected || !supports(command)) return false;
    unawaited(_execute(command));
    return true;
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _wakeUp();
    _markLost();
    _http.close(force: true);
    _worker?.dispose();
    await _events.close();
  }

  // ---- Session ------------------------------------------------------------------

  Future<void> _runLoop() async {
    while (!_disposed) {
      _setPhase(_attempt == 0 ? ConnectionPhase.connecting : ConnectionPhase.reconnecting,
          message: status.value.message);
      String error;
      try {
        await _session();
        error = 'Connection lost';
      } on _NotAnApiHost catch (e) {
        error = e.message;
      } catch (e) {
        error = describeNetworkError(e);
      }
      if (_disposed) break;
      _attempt++;
      final delay = Duration(seconds: min(10, 1 << min(_attempt - 1, 4)));
      _setPhase(ConnectionPhase.reconnecting, message: '$error — retrying in ${delay.inSeconds}s');
      await _sleep(delay);
    }
  }

  Future<void> _session() async {
    final response = await _request('GET', '/version', countFailure: false);
    final body = response.status == 200 ? utf8.decode(response.bytes, allowMalformed: true) : '';
    final info = body.isEmpty ? null : await _decode(RestApi.decodeVersion, body);
    if (info == null) {
      throw const _NotAnApiHost('No ProPresenter API on this port. Enable Network in '
          "ProPresenter's settings and check the port and version");
    }
    if (_disposed) return;
    _attempt = 0;
    _failures = 0;
    final lost = _lost = Completer<void>();
    _setPhase(ConnectionPhase.connected);
    unawaited(_followLiveSlide(lost));
    await lost.future;
  }

  /// Streams live slide changes until the link is lost. If the host doesn't
  /// offer the stream, polling alone keeps the live slide current.
  Future<void> _followLiveSlide(Completer<void> lost) async {
    while (!lost.isCompleted && !_disposed) {
      try {
        final request = _streamRequest = await _http.getUrl(_uri('/v1/presentation/slide_index', {'chunked': 'true'}));
        final response = await request.close().timeout(requestTimeout);
        if (response.statusCode != 200) {
          await response.drain<void>();
          return; // not supported: rely on polling
        }
        final splitter = JsonObjectSplitter();
        await for (final text in response.cast<List<int>>().transform(utf8.decoder)) {
          for (final chunk in splitter.add(text)) {
            _emit(await _decode(RestApi.decodeSlideIndex, chunk));
          }
        }
      } catch (e) {
        if (lost.isCompleted || _disposed) return;
        debugPrint('Live slide stream error: $e');
      }
      // The stream ended. If the host is still there, reopen it; if not, the
      // next request fails and marks the link lost.
      if (!lost.isCompleted) await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  void _markLost() {
    final lost = _lost;
    if (lost != null && !lost.isCompleted) lost.complete();
    _streamRequest?.abort();
    _streamRequest = null;
  }

  // ---- Commands -------------------------------------------------------------------

  Future<void> _execute(RemoteCommand command) async {
    try {
      switch (command) {
        case Authenticate():
          break; // the HTTP API has no login
        case RequestLibrary():
          await _loadLibrary();
        case RequestPlaylists():
          await _loadPlaylists();
        case RequestPresentation(:final path, :final thumbnailQuality):
          await _loadPresentation(path, thumbnailQuality);
        case RequestCurrentPresentation(:final thumbnailQuality):
          await _loadPresentation(null, thumbnailQuality);
        case RequestSlideIndex():
          final body = await _getText('/v1/presentation/slide_index');
          if (body != null) _emit(await _decode(RestApi.decodeSlideIndex, body));
        case TriggerSlide(:final path, :final index):
          await _command('Slide', 'GET', '/v1/presentation/${_seg(path)}/$index/trigger');
        case TriggerPlaylistItem(:final playlistId, :final index, :final name):
          await _command(name.isEmpty ? 'Playlist item' : '"$name"', 'GET',
              '/v1/playlist/${_seg(playlistId)}/$index/trigger');
        case TriggerNext():
          await _command('Next', 'GET', '/v1/presentation/active/next/trigger');
        case TriggerPrevious():
          await _command('Previous', 'GET', '/v1/presentation/active/previous/trigger');
        case Clear(:final target):
          await Future.wait([
            for (final layer in _clearLayers(target)) _command('Clear ${target.label}', 'GET', '/v1/clear/layer/$layer'),
          ]);
        case ShowStageMessage(:final text):
          await _command('Stage message', 'PUT', '/v1/stage/message', body: jsonEncode(text));
        case HideStageMessage():
          await _command('Hide stage message', 'DELETE', '/v1/stage/message');
        case RequestMessages():
          final body = await _getText('/v1/messages');
          _emit(MessagesReceived(body == null ? const [] : await _decode(RestApi.decodeMessages, body)));
        case ShowMessage(:final message, :final values):
          await _command('Message "${message.name}"', 'POST', '/v1/message/${_seg(message.id)}/trigger',
              body: RestApi.messageTriggerBody(message, values));
        case HideMessage(:final message):
          await _command('Hide "${message.name}"', 'GET', '/v1/message/${_seg(message.id)}/clear');
        case RequestPlaylistItemThumbnail(:final playlistId, :final index, :final itemId, :final quality):
          _emit(PlaylistItemThumbnailReceived(itemId, await _playlistItemThumbnail(playlistId, index, quality)));
      }
    } catch (e) {
      debugPrint('ProPresenter API ${command.runtimeType} failed: $e');
      switch (command) {
        case RequestPresentation(:final path):
          _emit(PresentationUnavailable(path: path));
        case RequestCurrentPresentation():
          _emit(const PresentationUnavailable());
        case RequestPlaylistItemThumbnail(:final itemId):
          _emit(PlaylistItemThumbnailReceived(itemId, null));
        default:
          break;
      }
    }
  }

  /// Whether the host has `/v1/playlist/{id}/{index}/thumbnail/{cue}` (newer
  /// hosts). Null until known; 17.1's documentation doesn't list it.
  bool? _playlistThumbnails;
  ({DateTime at, Future<String?> id})? _activePlaylist;

  /// Preview of a media/audio playlist item: from the playlist directly on
  /// hosts that offer it, otherwise through the active playlist (17.1) when
  /// [playlistId] is the one active in ProPresenter.
  Future<Uint8List?> _playlistItemThumbnail(String playlistId, int index, int quality) async {
    final query = {'quality': '$quality', 'thumbnail_type': 'jpeg'};
    Uint8List? image(({int status, Uint8List bytes}) r) =>
        r.status == 200 && RestApi.looksLikeImage(r.bytes) ? r.bytes : null;

    if (_playlistThumbnails != false) {
      final r = await _request('GET', '/v1/playlist/${_seg(playlistId)}/$index/thumbnail/0', query: query);
      final bytes = image(r);
      if (bytes != null) {
        _playlistThumbnails = true;
        return bytes;
      }
      // An unknown route on a host that never served one: stop asking.
      if (_playlistThumbnails == null && r.status >= 400 && r.status < 500) _playlistThumbnails = false;
      if (_playlistThumbnails == true) return null;
    }

    if (await _activePresentationPlaylist() != playlistId) return null;
    final r = await _request('GET', '/v1/playlist/active/presentation/$index/thumbnail/0', query: query);
    return image(r);
  }

  /// The active presentation playlist, looked up at most every few seconds
  /// (a playlist's items ask together).
  Future<String?> _activePresentationPlaylist() {
    final cached = _activePlaylist;
    if (cached != null && DateTime.now().difference(cached.at) < const Duration(seconds: 5)) return cached.id;
    final id = () async {
      final body = await _getText('/v1/playlist/active');
      return body == null ? null : await _decode(RestApi.decodeActivePresentationPlaylist, body);
    }();
    _activePlaylist = (at: DateTime.now(), id: id.catchError((Object _) => null));
    return _activePlaylist!.id;
  }

  Future<void> _loadLibrary() async {
    final body = await _getText('/v1/libraries');
    if (body == null) return;
    final libraries = await _decode(RestApi.decodeLibraries, body);
    final entries = <LibraryEntry>[];
    for (final lib in libraries) {
      // By name: the documentation deprecates looking libraries up by UUID.
      final items = await _getText('/v1/library/${_seg(lib.name)}');
      if (items != null) entries.addAll(await _decode(RestApi.decodeLibraryOf, (items, lib.name)));
    }
    _emit(LibraryReceived(entries));
  }

  Future<void> _loadPlaylists() async {
    final body = await _getText('/v1/playlists');
    if (body == null) return;
    final tree = await _decode(RestApi.decodePlaylistTree, body);
    Future<PlaylistNode> fill(PlaylistNode node) async {
      if (node.isGroup) {
        return PlaylistNode(
          name: node.name,
          location: node.location,
          isGroup: true,
          children: await Future.wait(node.children.map(fill)),
        );
      }
      final items = await _getText('/v1/playlist/${_seg(node.location)}');
      return PlaylistNode(
        name: node.name,
        location: node.location,
        isGroup: false,
        items: items == null ? const [] : await _decode(RestApi.decodePlaylistItems, items),
      );
    }

    _emit(PlaylistsReceived(await Future.wait(tree.map(fill))));
  }

  /// [path] null means "the active presentation".
  Future<void> _loadPresentation(String? path, int quality) async {
    final body = await _getText(path == null ? '/v1/presentation/active' : '/v1/presentation/${_seg(path)}');
    final decoded = body == null ? null : await _decode(RestApi.decodePresentation, body);
    if (decoded == null) {
      _emit(PresentationUnavailable(path: path));
      return;
    }
    // Attribute to the UUID that was asked for (a playlist item may name the
    // same presentation differently).
    final uuid = path ?? decoded.path;
    final presentation = quality > 0 ? await _withThumbnails(decoded.copyWith(path: uuid), quality) : decoded;
    _emit(PresentationReceived(presentation.copyWith(path: uuid), livePath: path == null ? uuid : null));
  }

  /// Downloads thumbnails only for slides whose content (and so expected
  /// image) differs from what the cache holds.
  Future<Presentation> _withThumbnails(Presentation p, int quality) async {
    final known = knownThumbnails?.call(p.path) ?? const {};
    final slides = List<Slide>.of(p.slides);
    final todo = <int>[];
    for (var i = 0; i < slides.length; i++) {
      final s = slides[i];
      final hash = RestApi.thumbnailHash(p.path, s, quality);
      slides[i] = _slide(s, hash, null);
      if (known[s.index] != hash) todo.add(i);
    }
    var next = 0;
    Future<void> worker() async {
      while (next < todo.length && isConnected) {
        final i = todo[next++];
        final s = slides[i];
        try {
          final r = await _request('GET', '/v1/presentation/${_seg(p.path)}/thumbnail/${s.index}',
              query: {'quality': '$quality', 'thumbnail_type': 'jpeg'});
          if (r.status == 200 && r.bytes.isNotEmpty) slides[i] = _slide(s, s.imageHash, r.bytes);
        } catch (_) {
          // Keep the cached image; the next refresh retries.
        }
      }
    }

    await Future.wait([for (var w = 0; w < _thumbnailConcurrency; w++) worker()]);
    return p.copyWith(slides: slides);
  }

  static Slide _slide(Slide s, int hash, Uint8List? image) => Slide(
        index: s.index,
        label: s.label,
        text: s.text,
        notes: s.notes,
        enabled: s.enabled,
        color: s.color,
        groupName: s.groupName,
        groupColor: s.groupColor,
        imageHash: hash,
        image: image,
      );

  static List<String> _clearLayers(ClearTarget target) => switch (target) {
        ClearTarget.all => RestApi.clearLayers,
        ClearTarget.slide => const ['slide'],
        ClearTarget.background => const ['media'],
        ClearTarget.props => const ['props'],
        ClearTarget.audio => const ['audio'],
        ClearTarget.messages => const ['messages'],
        ClearTarget.announcements => const ['announcements'],
        ClearTarget.videoInput => const ['video_input'],
        ClearTarget.telestrator || ClearTarget.toLogo => const [],
      };

  /// Sends a control command and reports a refusal or network failure to
  /// the user as [CommandFailed], labelled with [what].
  Future<void> _command(String what, String method, String path, {String? body}) async {
    try {
      final r = await _request(method, path, body: body);
      if (r.status < 200 || r.status >= 300) {
        final detail = utf8.decode(r.bytes, allowMalformed: true).trim();
        _emit(CommandFailed('$what: ProPresenter answered ${r.status}'
            '${detail.isEmpty || detail.length > 120 ? '' : ' ($detail)'}'));
      }
    } catch (e) {
      _emit(CommandFailed('$what: ${describeNetworkError(e)}'));
    }
  }

  // ---- HTTP -------------------------------------------------------------------------

  Future<T> _decode<A, T>(T Function(A) fn, A arg) => _worker!.run(fn, arg);

  /// GET [path] as text; null for "nothing there" (404/204/empty).
  Future<String?> _getText(String path) async {
    final r = await _request('GET', path);
    if (r.status != 200 || r.bytes.isEmpty) return null;
    return utf8.decode(r.bytes, allowMalformed: true);
  }

  Future<({int status, Uint8List bytes})> _request(
    String method,
    String path, {
    Map<String, String>? query,
    String? body,
    bool countFailure = true,
  }) async {
    try {
      final request = await _http.openUrl(method, _uri(path, query));
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(body);
      }
      final response = await request.close().timeout(requestTimeout);
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add).timeout(requestTimeout);
      _failures = 0;
      return (status: response.statusCode, bytes: builder.takeBytes());
    } catch (e) {
      if (countFailure && isConnected && ++_failures >= 2) _markLost();
      rethrow;
    }
  }

  Uri _uri(String path, [Map<String, String>? query]) => Uri(
        scheme: 'http',
        host: host.address.trim(),
        port: host.port,
        path: path,
        queryParameters: query,
      );

  static String _seg(String s) => Uri.encodeComponent(s);

  void _emit(HostEvent event) {
    if (!_events.isClosed && !_disposed) _events.add(event);
  }

  void _setPhase(ConnectionPhase phase, {String? message}) {
    if (_disposed) return;
    status.value = ConnectionStatus(phase, message: message);
  }

  Future<void> _sleep(Duration duration) async {
    final wake = _wake = Completer<void>();
    final timer = Timer(duration, _wakeUp);
    await wake.future;
    timer.cancel();
  }

  void _wakeUp() {
    final wake = _wake;
    if (wake != null && !wake.isCompleted) wake.complete();
  }
}

class _NotAnApiHost implements Exception {
  const _NotAnApiHost(this.message);
  final String message;
}
