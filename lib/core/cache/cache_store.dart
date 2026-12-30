import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import '../models/app_settings.dart';
import '../models/host_config.dart';
import '../models/library_item.dart';
import '../models/playlist.dart';
import '../models/presentation.dart';
import '../util/hash.dart';
import 'presentation_diff.dart';

/// Local persistence (Hive) for hosts, settings, lists and presentations.
///
/// Layout:
///  * `presentations` — regular box, metadata only (small, kept in memory so
///    an opened presentation renders synchronously).
///  * `thumbs` — lazy box of JPEG/PNG bytes, read on demand, fronted by a small
///    in-memory LRU of recently viewed presentations.
///
/// Keys are prefixed with the host id so caches never mix between hosts.
class CacheStore {
  CacheStore._(this._hosts, this._settings, this._lists, this._presentations, this._thumbs)
      : settings = ValueNotifier(AppSettings.fromMap(_settings.get('app') as Map?));

  static Future<CacheStore> open({String? directory}) async {
    if (directory != null) {
      Hive.init(directory);
    } else {
      await Hive.initFlutter('presenter_remote');
    }
    return CacheStore._(
      await Hive.openBox<dynamic>('hosts'),
      await Hive.openBox<dynamic>('settings'),
      await Hive.openBox<dynamic>('lists'),
      await Hive.openBox<dynamic>('presentations'),
      await Hive.openLazyBox<dynamic>('thumbs'),
    );
  }

  final Box<dynamic> _hosts;
  final Box<dynamic> _settings;
  final Box<dynamic> _lists;
  final Box<dynamic> _presentations;
  final LazyBox<dynamic> _thumbs;

  final ValueNotifier<AppSettings> settings;

  static const _lruCapacity = 12;
  final _lru = <String, Map<int, Uint8List>>{}; // insertion-ordered: LRU
  Future<void> _mergeChain = Future.value();

  // ---- Hosts & settings -----------------------------------------------------

  List<HostConfig> hosts() => [
        for (final m in _hosts.values)
          if (m is Map) HostConfig.fromMap(m),
      ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  Future<void> saveHost(HostConfig host) => _hosts.put(host.id, host.toMap());

  Future<void> deleteHost(String id) async {
    await _hosts.delete(id);
    await _lists.deleteAll(['$id:library', '$id:playlists']);
    final prefix = '$id:';
    await _presentations.deleteAll(_presentations.keys.where((k) => '$k'.startsWith(prefix)));
    await _thumbs.deleteAll(_thumbs.keys.where((k) => '$k'.startsWith(prefix)));
    _lru.removeWhere((k, _) => k.startsWith(prefix));
  }

  Future<void> saveSettings(AppSettings value) {
    settings.value = value;
    return _settings.put('app', value.toMap());
  }

  // ---- Library & playlists --------------------------------------------------

  List<LibraryItem>? library(String hostId) {
    final raw = _lists.get('$hostId:library') as List?;
    if (raw == null) return null;
    return [for (final r in raw) ?LibraryItem.fromCache(r)];
  }

  Future<void> saveLibrary(String hostId, List<LibraryItem> items) =>
      _lists.put('$hostId:library', [for (final i in items) i.toMap()]);

  List<PlaylistNode>? playlists(String hostId) => [
        for (final m in (_lists.get('$hostId:playlists') as List?) ?? const [])
          PlaylistNode.fromMap(m as Map),
      ];

  Future<void> savePlaylists(String hostId, List<PlaylistNode> playlists) =>
      _lists.put('$hostId:playlists', [for (final p in playlists) p.toMap()]);

  // ---- Presentations ----------------------------------------------------------

  static String presentationKey(String hostId, String path) => '$hostId:${hashHex(path)}';

  /// Synchronous cache read for instant rendering.
  ///
  /// When [expectName] is given and doesn't match any name this entry was
  /// fetched under, returns null. This guards against playlist locations
  /// (like `0:3`) that now point at a different item after a reorder.
  Presentation? presentation(String hostId, String path, {String? expectName}) {
    final raw = _presentations.get(presentationKey(hostId, path));
    if (raw is! Map) return null;
    final p = Presentation.fromCacheMap(raw['pres'] as Map);
    if (expectName != null && expectName.isNotEmpty && expectName != p.name) {
      final aliases = (raw['aliases'] as List?) ?? const [];
      if (!aliases.contains(expectName)) return null;
    }
    return p;
  }

  /// Thumbnails already in memory, or null if they must be loaded.
  Map<int, Uint8List>? memoryThumbnails(String hostId, String path) {
    final key = presentationKey(hostId, path);
    final hit = _lru.remove(key);
    if (hit != null) _lru[key] = hit;
    return hit;
  }

  Future<Map<int, Uint8List>> loadThumbnails(String hostId, Presentation p) async {
    final key = presentationKey(hostId, p.path);
    final hit = memoryThumbnails(hostId, p.path);
    if (hit != null) return hit;
    final out = <int, Uint8List>{};
    await Future.wait([
      for (final s in p.slides)
        if (s.imageHash != 0)
          _thumbs.get('$key:${s.index}').then((b) {
            if (b is Uint8List) out[s.index] = b;
          }),
    ]);
    _remember(key, out);
    return out;
  }

  /// Diffs [fresh] against the cache and persists only what changed.
  /// Merges are serialised so concurrent responses can't interleave writes.
  Future<PresentationDiff> merge(String hostId, Presentation fresh, {required String requestedName}) {
    final run = _mergeChain.then((_) => _merge(hostId, fresh, requestedName));
    _mergeChain = run.then((_) {}, onError: (_) {});
    return run;
  }

  Future<PresentationDiff> _merge(String hostId, Presentation fresh, String requestedName) async {
    final key = presentationKey(hostId, fresh.path);
    final raw = _presentations.get(key);
    final cached = raw is Map ? Presentation.fromCacheMap(raw['pres'] as Map) : null;
    final aliases = raw is Map ? [...((raw['aliases'] as List?) ?? const [])] : <Object?>[];
    final diff = diffPresentation(cached, fresh);

    final newAlias = requestedName.isNotEmpty && !aliases.contains(requestedName);
    if (newAlias) aliases.add(requestedName);
    if (diff.metadataChanged || newAlias) {
      await _presentations.put(key, {'pres': diff.merged.toCacheMap(), 'aliases': aliases});
    }
    if (diff.newThumbs.isNotEmpty) {
      await _thumbs.putAll({
        for (final e in diff.newThumbs.entries) '$key:${e.key}': e.value,
      });
    }
    if (diff.removedIndices.isNotEmpty) {
      await _thumbs.deleteAll([for (final i in diff.removedIndices) '$key:$i']);
    }

    final mem = _lru[key];
    if (mem != null) {
      mem
        ..removeWhere((i, _) => diff.removedIndices.contains(i))
        ..addAll(diff.newThumbs);
    } else if (cached == null && diff.newThumbs.isNotEmpty) {
      _remember(key, Map.of(diff.newThumbs));
    }
    return diff;
  }

  // ---- Playlist item previews (media, audio, …) ------------------------------

  Future<Uint8List?> itemThumbnail(String hostId, String itemId) async {
    final b = await _thumbs.get('$hostId:item:$itemId');
    return b is Uint8List ? b : null;
  }

  Future<void> saveItemThumbnail(String hostId, String itemId, Uint8List bytes) =>
      _thumbs.put('$hostId:item:$itemId', bytes);

  Future<void> clearPresentationCache() async {
    await _presentations.clear();
    await _thumbs.clear();
    _lru.clear();
  }

  void _remember(String key, Map<int, Uint8List> thumbs) {
    _lru.remove(key);
    _lru[key] = thumbs;
    while (_lru.length > _lruCapacity) {
      _lru.remove(_lru.keys.first);
    }
  }
}
