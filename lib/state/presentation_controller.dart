import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/models/presentation.dart';
import 'remote_controller.dart';

/// Optimistic-UI state for one open presentation.
///
/// 1. Instant render: cached metadata is read synchronously; thumbnails come
///    from memory or the lazy box a few milliseconds later.
/// 2. Background sync: the host is asked for the fresh presentation at once
///    and then periodically.
/// 3. Delta updates: only when the merged result differs does this notify,
///    so unchanged refreshes cause no rebuild at all.
class PresentationController extends ChangeNotifier {
  PresentationController({required this.remote, required this.path, required this.title});

  final RemoteController remote;
  final String path;
  final String title;

  Presentation? presentation;
  Map<int, Uint8List> thumbs = const {};
  bool syncing = false;
  String? error;

  StreamSubscription<PresentationUpdate>? _updates;
  Timer? _refreshTimer;
  bool _disposed = false;

  void open() {
    final cached = remote.cache.presentation(remote.host.id, path, expectName: title);
    if (cached != null) {
      presentation = cached;
      final inMemory = remote.cache.memoryThumbnails(remote.host.id, path);
      if (inMemory != null) {
        thumbs = Map.of(inMemory);
      } else {
        _loadThumbs(cached);
      }
    }
    _updates = remote.presentationUpdates.where((u) => u.path == path).listen(_apply);
    refresh();
    _refreshTimer = Timer.periodic(
      Duration(seconds: remote.settings.contentRefreshSeconds),
      (_) {
        if (remote.isConnected && !syncing) refresh();
      },
    );
  }

  Future<void> refresh() async {
    if (!remote.isConnected) {
      if (presentation == null) {
        error = "Not connected, and this presentation isn't cached yet.";
        notifyListeners();
      }
      return;
    }
    syncing = true;
    error = null;
    notifyListeners();
    final result = await remote.fetchPresentation(path, title);
    if (_disposed) return;
    syncing = false;
    if (result != null && presentation == null) {
      // Cache already matched the host (so no update event fired) but we
      // didn't render it, e.g. because of a name mismatch.
      presentation = result;
      _loadThumbs(result);
    }
    if (result == null && presentation == null) {
      error = 'The host did not send this presentation.';
    }
    notifyListeners();
  }

  Future<void> _loadThumbs(Presentation p) async {
    final loaded = await remote.cache.loadThumbnails(remote.host.id, p);
    if (_disposed || loaded.isEmpty) return;
    // Anything that arrived from the host meanwhile wins.
    thumbs = {...loaded, ...thumbs};
    notifyListeners();
  }

  void _apply(PresentationUpdate update) {
    final diff = update.diff;
    presentation = diff.merged;
    if (diff.newThumbs.isNotEmpty || diff.removedIndices.isNotEmpty) {
      thumbs = Map.of(thumbs)
        ..removeWhere((i, _) => diff.removedIndices.contains(i))
        ..addAll(diff.newThumbs);
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _refreshTimer?.cancel();
    _updates?.cancel();
    super.dispose();
  }
}
