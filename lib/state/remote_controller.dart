import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../core/cache/cache_store.dart';
import '../core/cache/presentation_diff.dart';
import '../core/models/app_settings.dart';
import '../core/models/host_config.dart';
import '../core/models/host_message.dart';
import '../core/models/library_item.dart';
import '../core/models/playlist.dart';
import '../core/models/presentation.dart';
import '../core/network/host_connection.dart';
import '../core/protocol/protocol.dart';
import 'live_state.dart';

/// A cache change for one presentation, broadcast to any open screen.
class PresentationUpdate {
  const PresentationUpdate(this.path, this.diff);
  final String path;
  final PresentationDiff diff;
}

class PrefetchProgress {
  const PrefetchProgress(this.playlistLocation, this.done, this.total);
  final String playlistLocation;
  final int done;
  final int total;
}

/// Session state for one connected host.
///
/// Responsibilities:
///  * offline-first library/playlists (cache first, then host),
///  * a single-flight presentation fetch queue (the legacy protocol has no
///    request ids, so only one presentation request may be outstanding for
///    responses to be attributed correctly),
///  * optimistic live-slide tracking, corrected by host broadcasts and polls
///    so changes made by other operators show up quickly.
class RemoteController extends ChangeNotifier {
  RemoteController({required this.host, required this.cache})
      : connection = HostConnection(
          host,
          knownThumbnails: (path) => {
            for (final s in cache.presentation(host.id, path)?.slides ?? const <Slide>[]) s.index: s.imageHash,
          },
        ),
        library = _sorted(cache.library(host.id) ?? const []),
        playlists = cache.playlists(host.id) ?? const [] {
    _eventSub = connection.events.listen(_onEvent);
    connection.status.addListener(_onStatusChanged);
    _pollSeconds = settings.pollSeconds;
    cache.settings.addListener(_onSettingsChanged);
  }

  late int _pollSeconds;

  /// Settings can change mid-session; the poll interval applies at once.
  void _onSettingsChanged() {
    if (settings.pollSeconds == _pollSeconds) return;
    _pollSeconds = settings.pollSeconds;
    if (isConnected) _startPolling();
  }

  final HostConfig host;
  final CacheStore cache;
  final HostConnection connection;

  List<LibraryItem> library;
  List<PlaylistNode> playlists;
  bool listsLoading = false;
  String lastStageMessage = '';

  final live = ValueNotifier(const LiveState());

  /// ProPresenter Messages (audience screen), once loaded. Null until the
  /// first [refreshMessages] answer.
  final messages = ValueNotifier<List<HostMessage>?>(null);

  /// Last text entered per message and token, so reopening keeps it.
  final messageValues = <String, Map<String, String>>{};

  final _errors = StreamController<String>.broadcast();

  /// Commands the host refused or that failed, as user-facing text.
  Stream<String> get commandErrors => _errors.stream;
  final prefetchProgress = ValueNotifier<PrefetchProgress?>(null);

  final _updates = StreamController<PresentationUpdate>.broadcast();
  Stream<PresentationUpdate> get presentationUpdates => _updates.stream;

  ValueListenable<ConnectionStatus> get status => connection.status;
  bool get isConnected => connection.isConnected;
  AppSettings get settings => cache.settings.value;

  late final StreamSubscription<HostEvent> _eventSub;
  final _queue = <_FetchJob>[];
  _FetchJob? _inFlight;
  Timer? _inFlightTimer;
  int _timedOutResponses = 0;
  Timer? _pollTimer;
  Timer? _confirmTimer;
  Completer<void>? _listsDone;
  DateTime _lastListRefresh = DateTime.fromMillisecondsSinceEpoch(0);
  int? _liveSlideCount;
  bool _wasConnected = false;
  bool _disposed = false;

  void start() => connection.start();

  // ---- Commands (all return false when not sent) -----------------------------

  bool trigger(Presentation p, int index) {
    if (!connection.send(TriggerSlide(path: p.path, index: index))) return false;
    _liveSlideCount = p.slides.length;
    live.value = LiveState(path: p.path, name: p.name, index: index);
    _confirmSoon();
    return true;
  }

  bool next() => _step(1, const TriggerNext());
  bool previous() => _step(-1, const TriggerPrevious());

  bool clear(ClearTarget target) => connection.send(Clear(target));

  /// Whether this host's version has [target] at all.
  bool canClear(ClearTarget target) => connection.supports(Clear(target));

  /// Media/audio/other playlist items can be played (HTTP API hosts).
  bool get canTriggerPlaylistItems =>
      connection.supports(const TriggerPlaylistItem(playlistId: '', index: 0));

  /// Plays a non-presentation playlist item (media, audio, …).
  bool triggerPlaylistItem(PlaylistNode playlist, PlaylistItem item) {
    final index = item.index;
    if (index == null) return false;
    return connection.send(TriggerPlaylistItem(playlistId: playlist.location, index: index, name: item.name));
  }

  // ---- Playlist item previews ------------------------------------------------------

  final _itemThumbs = <String, ValueNotifier<Uint8List?>>{};
  final _itemThumbSources = <String, RequestPlaylistItemThumbnail>{};

  /// Items asked of the host this session (each at most once per session;
  /// media rarely changes and the cached image shows meanwhile).
  final _itemThumbsAsked = <String>{};

  /// Whether playlist items other than presentations can have previews.
  bool get canPreviewPlaylistItems => connection.supports(
      const RequestPlaylistItemThumbnail(playlistId: '', index: 0, itemId: '', quality: 1));

  /// Preview image of a media/audio [item]: the cached one at once, then
  /// the host's. Null while there is none.
  ValueListenable<Uint8List?> playlistItemThumbnail(PlaylistNode playlist, PlaylistItem item) {
    final id = item.location;
    final index = item.index;
    if (index != null) {
      _itemThumbSources[id] = RequestPlaylistItemThumbnail(
        playlistId: playlist.location,
        index: index,
        itemId: id,
        quality: settings.thumbnailQuality,
      );
    }
    final existing = _itemThumbs[id];
    if (existing != null) {
      _askItemThumbnail(id);
      return existing;
    }
    final notifier = _itemThumbs[id] = ValueNotifier(null);
    cache.itemThumbnail(host.id, id).then((bytes) {
      if (!_disposed && bytes != null && notifier.value == null) notifier.value = bytes;
    });
    _askItemThumbnail(id);
    return notifier;
  }

  void _askItemThumbnail(String id) {
    final request = _itemThumbSources[id];
    if (request == null || request.quality <= 0 || _itemThumbsAsked.contains(id)) return;
    if (connection.send(request)) _itemThumbsAsked.add(id);
  }

  void _onItemThumbnail(String id, Uint8List? bytes) {
    if (bytes == null || _disposed) return;
    final notifier = _itemThumbs[id];
    if (notifier != null && !listEquals(notifier.value, bytes)) notifier.value = bytes;
    cache.saveItemThumbnail(host.id, id, bytes);
  }

  /// ProPresenter Messages are available (HTTP API hosts).
  bool get canUseMessages => connection.supports(const RequestMessages());

  void refreshMessages() => connection.send(const RequestMessages());

  bool showMessage(HostMessage message, Map<String, String> values) {
    messageValues[message.id] = Map.of(values);
    return connection.send(ShowMessage(message, values));
  }

  bool hideMessage(HostMessage message) => connection.send(HideMessage(message));

  bool showStageMessage(String text) {
    lastStageMessage = text;
    return connection.send(ShowStageMessage(text));
  }

  bool hideStageMessage() => connection.send(const HideStageMessage());

  bool _step(int delta, RemoteCommand command) {
    if (!connection.send(command)) return false;
    final index = live.value.index;
    if (index != null && index >= 0) {
      var target = index + delta;
      final count = _liveSlideCount;
      if (count != null && target >= count) target = count - 1;
      if (target < 0) target = 0;
      live.value = live.value.withIndex(target);
    }
    _confirmSoon();
    return true;
  }

  /// Ask the host shortly after an optimistic change so it can correct us.
  void _confirmSoon() {
    _confirmTimer?.cancel();
    _confirmTimer = Timer(const Duration(milliseconds: 400), () {
      connection.send(const RequestSlideIndex());
    });
  }

  // ---- Lists ------------------------------------------------------------------

  Future<void> refreshLists() {
    if (!isConnected) return Future.value();
    _lastListRefresh = DateTime.now();
    final done = _listsDone ??= Completer<void>();
    if (!listsLoading) {
      listsLoading = true;
      notifyListeners();
    }
    connection.send(const RequestLibrary());
    connection.send(const RequestPlaylists());
    return done.future.timeout(const Duration(seconds: 8), onTimeout: _finishListLoad);
  }

  void _finishListLoad() {
    listsLoading = false;
    final done = _listsDone;
    _listsDone = null;
    if (done != null && !done.isCompleted) done.complete();
    if (!_disposed) notifyListeners();
  }

  // ---- Presentation fetching ----------------------------------------------------

  /// Fetches [path] from the host and merges it into the cache. Any open
  /// screen is updated through [presentationUpdates]; the merged result is
  /// also returned. Resolves to null on failure or disconnect.
  ///
  /// Background requests (prefetch) yield to foreground ones.
  Future<Presentation?> fetchPresentation(String path, String name, {bool background = false}) {
    if (_inFlight?.path == path) return _inFlight!.completer.future;
    final queued = _queue.where((j) => j.path == path).firstOrNull;
    if (queued != null) {
      if (!background && queued.background) {
        _queue.remove(queued);
        queued.background = false;
        _insert(queued);
      }
      return queued.completer.future;
    }
    final job = _FetchJob(path: path, name: name, background: background);
    _insert(job);
    _pump();
    return job.completer.future;
  }

  /// Download every presentation in a playlist so it works offline.
  /// Returns how many were fetched successfully.
  Future<int> prefetchPlaylist(PlaylistNode playlist) async {
    final items = playlist.items.where((i) => i.kind == PlaylistItemKind.presentation).toList();
    if (items.isEmpty || prefetchProgress.value != null) return 0;
    var done = 0, ok = 0;
    prefetchProgress.value = PrefetchProgress(playlist.location, 0, items.length);
    await Future.wait([
      for (final item in items)
        fetchPresentation(item.location, item.name, background: true).then((p) {
          done++;
          if (p != null) ok++;
          if (!_disposed) {
            prefetchProgress.value = PrefetchProgress(playlist.location, done, items.length);
          }
        }),
    ]);
    if (!_disposed) prefetchProgress.value = null;
    return ok;
  }

  void _insert(_FetchJob job) {
    if (job.background) {
      _queue.add(job);
    } else {
      final firstBackground = _queue.indexWhere((j) => j.background);
      _queue.insert(firstBackground == -1 ? _queue.length : firstBackground, job);
    }
  }

  void _enqueueCurrent() {
    if (_inFlight?.isCurrent == true || _queue.any((j) => j.isCurrent)) return;
    _queue.add(_FetchJob.current());
    _pump();
  }

  void _pump() {
    if (_inFlight != null || !isConnected) return;
    while (_queue.isNotEmpty) {
      final job = _queue.removeAt(0);
      final command = job.isCurrent
          // Live-state polls only need text/structure; thumbnails come from
          // the normal per-presentation fetch.
          ? const RequestCurrentPresentation(thumbnailQuality: 0)
          : RequestPresentation(path: job.path!, thumbnailQuality: settings.thumbnailQuality);
      if (connection.send(command)) {
        _inFlight = job;
        _inFlightTimer = Timer(
          job.isCurrent ? const Duration(seconds: 6) : const Duration(seconds: 25),
          _onFetchTimeout,
        );
        return;
      }
      job.complete(null);
    }
  }

  void _onFetchTimeout() {
    final job = _inFlight;
    _inFlight = null;
    if (job != null) {
      // Its response may still arrive later; remember not to attribute it
      // to the next request.
      _timedOutResponses++;
      job.complete(null);
    }
    _pump();
  }

  Future<void> _onPresentation(PresentationReceived event) async {
    var job = _inFlight;
    final responseName = event.presentation.name;

    if (job != null && !job.isCurrent && _timedOutResponses > 0 && !_namesAgree(job.name, responseName)) {
      // Late answer to a request that already timed out — not ours, and not
      // necessarily live either, so drop it.
      _timedOutResponses--;
      return;
    } else if (job != null) {
      _inFlight = null;
      _inFlightTimer?.cancel();
      _pump();
    }

    final String path;
    final String requestedName;
    if (job != null && !job.isCurrent) {
      path = job.path!;
      requestedName = job.name;
    } else {
      path = event.livePath ?? event.presentation.path;
      requestedName = responseName;
    }
    if (path.isEmpty) {
      job?.complete(null);
      return;
    }

    final fresh = event.presentation.copyWith(
      path: path,
      name: responseName.isEmpty ? requestedName : null,
    );

    if (job == null || job.isCurrent) {
      _liveSlideCount = fresh.slides.length;
      _setLive(path: path, name: fresh.name);
    } else if (event.livePath != null && event.livePath != live.value.path) {
      _setLive(path: event.livePath);
    }

    final diff = await cache.merge(host.id, fresh, requestedName: requestedName);
    if (_disposed) return;
    if (diff.hasChanges) _updates.add(PresentationUpdate(path, diff));
    job?.complete(diff.merged);
  }

  static bool _namesAgree(String a, String b) {
    if (a.isEmpty || b.isEmpty) return true;
    final x = a.toLowerCase(), y = b.toLowerCase();
    return x == y || x.contains(y) || y.contains(x);
  }

  // ---- Events & lifecycle ---------------------------------------------------------

  void _onEvent(HostEvent event) {
    switch (event) {
      case LibraryReceived(:final entries):
        final fresh = _sorted(entries.map(LibraryItem.fromEntry));
        if (_libraryFingerprint(fresh) != _libraryFingerprint(library)) {
          library = fresh;
          cache.saveLibrary(host.id, fresh);
          notifyListeners();
        }
      case PlaylistsReceived(playlists: final fresh):
        if (_fingerprint(fresh) != _fingerprint(playlists)) {
          playlists = fresh;
          cache.savePlaylists(host.id, fresh);
        }
        _finishListLoad();
      case PresentationReceived():
        _onPresentation(event);
      case SlideIndexReceived(:final index):
        if (index != live.value.index) live.value = live.value.withIndex(index < 0 ? null : index);
      case SlideTriggered(:final path, :final index, :final name):
        final changed = path != null && path != live.value.path;
        _setLive(path: path, name: name, index: index < 0 ? null : index);
        // Someone else went live with another presentation: learn its name
        // and slide count now rather than on the next slow poll.
        if (changed) _enqueueCurrent();
      case PresentationUnavailable(:final path):
        final job = _inFlight;
        if (job != null && (path == null ? job.isCurrent : job.path == path)) {
          _inFlight = null;
          _inFlightTimer?.cancel();
          job.complete(null);
          _pump();
        }
      case MessagesReceived(messages: final list):
        messages.value = list;
      case PlaylistItemThumbnailReceived(:final itemId, :final bytes):
        _onItemThumbnail(itemId, bytes);
      case CommandFailed(:final message):
        if (!_errors.isClosed) _errors.add(message);
      case AuthResult() || UnhandledEvent() || ParseFailure():
        break;
    }
  }

  void _setLive({String? path, String? name, int? index}) {
    final current = live.value;
    final samePresentation = path == null || path == current.path;
    if (!samePresentation) _liveSlideCount = null;
    live.value = LiveState(
      path: path ?? current.path,
      name: name ?? (samePresentation ? current.name : _nameFor(path)),
      index: index ?? current.index,
    );
  }

  String? _nameFor(String path) {
    for (final p in playlists) {
      final item = p.findItem(path);
      if (item != null) return item.name;
    }
    for (final l in library) {
      if (l.path == path) return l.name;
    }
    return null;
  }

  void _onStatusChanged() {
    final connected = isConnected;
    if (connected && !_wasConnected) {
      _startPolling();
      refreshLists();
      connection.send(const RequestSlideIndex());
      _enqueueCurrent();
      _pump();
      _itemThumbs.keys.forEach(_askItemThumbnail);
    } else if (!connected && _wasConnected) {
      _pollTimer?.cancel();
      _failAllFetches();
      _finishListLoad();
    }
    _wasConnected = connected;
    notifyListeners();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    var tick = 0;
    _pollTimer = Timer.periodic(Duration(seconds: settings.pollSeconds), (_) {
      if (!isConnected) return;
      tick++;
      connection.send(const RequestSlideIndex());
      // Live presentation identity/text: every ~4 polls.
      if (tick % 4 == 0) _enqueueCurrent();
      if (DateTime.now().difference(_lastListRefresh).inSeconds >= settings.listRefreshSeconds) {
        refreshLists();
      }
    });
  }

  void _failAllFetches() {
    _inFlightTimer?.cancel();
    _inFlight?.complete(null);
    _inFlight = null;
    _timedOutResponses = 0;
    for (final job in _queue) {
      job.complete(null);
    }
    _queue.clear();
  }

  @override
  void dispose() {
    _disposed = true;
    _pollTimer?.cancel();
    _confirmTimer?.cancel();
    _failAllFetches();
    connection.status.removeListener(_onStatusChanged);
    _eventSub.cancel();
    cache.settings.removeListener(_onSettingsChanged);
    for (final n in _itemThumbs.values) {
      n.dispose();
    }
    connection.dispose();
    _updates.close();
    _errors.close();
    super.dispose();
  }

  static List<LibraryItem> _sorted(Iterable<LibraryItem> items) =>
      items.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  static String _libraryFingerprint(List<LibraryItem> l) => jsonEncode([for (final i in l) i.toMap()]);

  static String _fingerprint(List<PlaylistNode> p) => jsonEncode([for (final n in p) n.toMap()]);
}

class _FetchJob {
  _FetchJob({required String this.path, required this.name, required this.background});
  _FetchJob.current()
      : path = null,
        name = '',
        background = true;

  /// Null for "whatever is live" requests.
  final String? path;
  final String name;
  bool background;
  final completer = Completer<Presentation?>();

  bool get isCurrent => path == null;

  void complete(Presentation? value) {
    if (!completer.isCompleted) completer.complete(value);
  }
}
