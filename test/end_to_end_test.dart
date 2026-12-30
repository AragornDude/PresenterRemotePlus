// Full pipeline against the mock Pro6 host: WebSocket → parser isolate →
// RemoteController → Hive cache, including multi-operator sync.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:presenter_remote_plus/core/cache/cache_store.dart';
import 'package:presenter_remote_plus/core/models/host_config.dart';
import 'package:presenter_remote_plus/core/network/host_connection.dart';
import 'package:presenter_remote_plus/core/protocol/protocol.dart';
import 'package:presenter_remote_plus/state/live_state.dart';
import 'package:presenter_remote_plus/state/remote_controller.dart';

import '../tool/mock_pro6_server.dart';

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  late Directory dir;
  late MockPro6Host server;
  late int port;
  late CacheStore cache;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pp_remote_test');
    cache = await CacheStore.open(directory: dir.path);
    server = MockPro6Host();
    port = await server.start(port: 0);
  });

  tearDown(() async {
    await server.stop();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  HostConfig host({String password = 'control'}) => HostConfig(
        id: 'h1',
        name: 'Mock',
        address: '127.0.0.1',
        port: port,
        password: password,
        version: ProtocolVersion.pro6,
      );

  test('connects, syncs lists, caches presentations and follows other operators', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);

    await _until(() => remote.isConnected);
    await _until(() => remote.library.length == 3 && remote.playlists.length == 2);
    expect(cache.library('h1'), hasLength(3), reason: 'lists are cached for offline start');

    // First fetch: everything comes from the host and lands in the cache.
    final updates = <PresentationUpdate>[];
    final sub = remote.presentationUpdates.listen(updates.add);
    addTearDown(sub.cancel);
    final p = await remote.fetchPresentation('0:4', 'Amazing Grace');
    expect(p, isNotNull);
    expect(p!.slides, hasLength(6));
    expect(updates.where((u) => u.path == '0:4').single.diff.newThumbs, hasLength(6));

    // Instant render path: synchronous cache read + thumbnails.
    final cached = cache.presentation('h1', '0:4', expectName: 'Amazing Grace');
    expect(cached?.slides, hasLength(6));
    expect(await cache.loadThumbnails('h1', cached!), hasLength(6));
    expect(cache.presentation('h1', '0:4', expectName: 'Something Else'), isNull,
        reason: 'reordered playlist location must not show the wrong song');

    // Re-fetching unchanged content is silent.
    updates.clear();
    await remote.fetchPresentation('0:4', 'Amazing Grace');
    expect(updates.where((u) => u.path == '0:4'), isEmpty);

    // A host-side text edit produces a metadata-only delta.
    server.library.values.firstWhere((p) => p.name == 'Amazing Grace').groups[0].$3[0] = 'Edited';
    await remote.fetchPresentation('0:4', 'Amazing Grace');
    final delta = updates.where((u) => u.path == '0:4').single.diff;
    expect(delta.metadataChanged, isTrue);
    expect(delta.newThumbs, isEmpty);
    expect(delta.merged.slides.first.text, 'Edited');

    // Optimistic trigger, confirmed by the host broadcast.
    expect(remote.trigger(p, 2), isTrue);
    expect(remote.live.value, const LiveState(path: '0:4', name: 'Amazing Grace', index: 2));

    // Another operator triggers a slide: the host's broadcast moves us.
    await Future<void>.delayed(const Duration(milliseconds: 600)); // let our confirm poll settle
    server
      ..livePath = '0:2'
      ..liveIndex = 3
      ..broadcastTrigger();
    await _until(() => remote.live.value == const LiveState(path: '0:2', name: 'Announcements', index: 3));

    // A change the host never broadcasts is still picked up by polling.
    server.liveIndex = 1;
    await _until(() => remote.live.value.index == 1, timeout: const Duration(seconds: 6));
  });

  test('cache survives an app restart without spurious thumbnail rewrites', () async {
    var remote = RemoteController(host: host(), cache: cache)..start();
    await _until(() => remote.isConnected);
    await remote.fetchPresentation('0:1', 'Welcome');
    remote.dispose();

    // Simulate a cold start: everything is re-read from disk.
    await Hive.close();
    cache = await CacheStore.open(directory: dir.path);
    final cached = cache.presentation('h1', '0:1', expectName: 'Welcome');
    expect(cached?.slides, hasLength(3));
    expect(await cache.loadThumbnails('h1', cached!), hasLength(3));

    remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    final updates = <PresentationUpdate>[];
    final sub = remote.presentationUpdates.where((u) => u.path == '0:1').listen(updates.add);
    addTearDown(sub.cancel);
    await _until(() => remote.isConnected);
    await remote.fetchPresentation('0:1', 'Welcome');
    expect(updates, isEmpty, reason: 'unchanged content must not trigger rewrites or rebuilds');
  });

  test('wrong password stops with authFailed instead of retrying forever', () async {
    final remote = RemoteController(host: host(password: 'nope'), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.status.value.phase == ConnectionPhase.authFailed);
    expect(remote.status.value.message, 'Invalid Password');
    expect(remote.next(), isFalse, reason: 'commands are refused, never queued, while offline');
  });

  test('reconnects after the host restarts', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);

    await server.stop();
    await _until(() => !remote.isConnected);

    server = MockPro6Host();
    await server.start(port: port);
    remote.connection.retryNow();
    await _until(() => remote.isConnected);
  });
}
