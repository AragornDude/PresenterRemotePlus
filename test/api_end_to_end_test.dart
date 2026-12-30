// Full pipeline against the mock ProPresenter 17/18 HTTP API host:
// HTTP → parser isolate → RemoteController → Hive cache, including the live
// slide stream, thumbnail reuse and reconnecting.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:presenter_remote_plus/core/cache/cache_store.dart';
import 'package:presenter_remote_plus/core/models/host_config.dart';
import 'package:presenter_remote_plus/core/models/playlist.dart';
import 'package:presenter_remote_plus/core/network/host_connection.dart';
import 'package:presenter_remote_plus/core/protocol/protocol.dart';
import 'package:presenter_remote_plus/state/remote_controller.dart';

import '../tool/mock_api_server.dart';
import '../tool/mock_pro6_server.dart';

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 10)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

const _amazingGrace = '11111111-0000-4000-8000-000000000003';
const _announcements = '11111111-0000-4000-8000-000000000002';

void main() {
  late Directory dir;
  late MockApiHost server;
  late int port;
  late CacheStore cache;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pp_api_test');
    cache = await CacheStore.open(directory: dir.path);
    // Slow polling, so anything faster than that came over the live stream.
    await cache.saveSettings(cache.settings.value.copyWith(pollSeconds: 30));
    server = MockApiHost(name: 'Booth Mac');
    port = await server.start(port: 0);
  });

  tearDown(() async {
    await server.stop();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  HostConfig host({int? atPort}) => HostConfig(
        id: 'h1',
        name: 'Booth',
        address: '127.0.0.1',
        port: atPort ?? port,
        password: '',
        version: ProtocolVersion.api,
      );

  test('connects without a password and syncs library and playlists', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);

    await _until(() => remote.isConnected);
    await _until(() => remote.library.length == 4 && remote.playlists.length == 2);

    expect(remote.library.map((l) => l.name), ['Amazing Grace', 'Announcements', 'How Great Thou Art', 'Welcome']);
    expect(remote.library.first.folder, 'Default');
    expect(remote.library.first.path, _amazingGrace, reason: 'opened and triggered by UUID');

    final sunday = remote.playlists[0];
    expect(sunday.name, 'Sunday Service');
    expect(sunday.items.map((i) => (i.name, i.kind)), [
      ('Pre-service', PlaylistItemKind.header),
      ('Welcome', PlaylistItemKind.presentation),
      ('Announcements', PlaylistItemKind.presentation),
      ('Worship', PlaylistItemKind.header),
      ('Amazing Grace', PlaylistItemKind.presentation),
      ('Countdown.mov', PlaylistItemKind.media),
    ]);
    expect(sunday.items[4].location, _amazingGrace, reason: 'playlist items point at the presentation');

    final archive = remote.playlists[1];
    expect(archive.isGroup, isTrue);
    expect(archive.children.single.items.single.name, 'How Great Thou Art');

    expect(cache.library('h1'), hasLength(4), reason: 'lists are cached for offline start');
    expect(cache.playlists('h1'), hasLength(2));
  });

  test('downloads only the thumbnails of slides that changed', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);

    final updates = <PresentationUpdate>[];
    final sub = remote.presentationUpdates.listen(updates.add);
    addTearDown(sub.cancel);

    final p = await remote.fetchPresentation(_amazingGrace, 'Amazing Grace');
    expect(p!.slides, hasLength(6));
    expect(p.slides.map((s) => s.groupName).toSet(), {'Verse 1', 'Verse 2', 'Chorus'});
    expect(p.slides[4].label, 'Chorus A');
    expect(p.slides[0].groupColor, isNotNull);
    expect(server.thumbnailRequests, 6);
    expect(await cache.loadThumbnails('h1', cache.presentation('h1', _amazingGrace)!), hasLength(6));

    // Unchanged: no thumbnail downloads and no screen update.
    updates.clear();
    await remote.fetchPresentation(_amazingGrace, 'Amazing Grace');
    expect(server.thumbnailRequests, 6);
    expect(updates.where((u) => u.path == _amazingGrace), isEmpty);

    // Another operator edits one slide: only that thumbnail is fetched.
    server.presentations[_amazingGrace]!.groups[1].slides[0].text = 'Edited on the host';
    final edited = await remote.fetchPresentation(_amazingGrace, 'Amazing Grace');
    expect(edited!.slides[2].text, 'Edited on the host');
    expect(server.thumbnailRequests, 7);
    final update = updates.where((u) => u.path == _amazingGrace).single;
    expect(update.diff.newThumbs.keys, [2]);
  });

  test('controls the host and follows other operators over the live stream', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);
    await _until(() => remote.live.value.name == 'Welcome', timeout: const Duration(seconds: 5));

    final p = (await remote.fetchPresentation(_amazingGrace, 'Amazing Grace'))!;
    expect(remote.trigger(p, 3), isTrue);
    expect(remote.live.value.index, 3, reason: 'optimistic');
    await _until(() => server.liveUuid == _amazingGrace && server.liveIndex == 3);

    expect(remote.next(), isTrue);
    await _until(() => server.liveIndex == 4);

    // Another operator switches presentation: pushed, not polled (poll is 30 s).
    server
      ..liveUuid = _announcements
      ..liveIndex = 2
      ..broadcastSlideIndex();
    await _until(
      () => remote.live.value.path == _announcements && remote.live.value.index == 2,
      timeout: const Duration(seconds: 3),
    );
    expect(remote.live.value.name, 'Announcements');

    expect(remote.clear(ClearTarget.all), isTrue);
    await _until(() => server.clearedLayers.length == 7);
    expect(server.clearedLayers.toSet(),
        {'audio', 'props', 'messages', 'announcements', 'slide', 'media', 'video_input'});
    expect(remote.clear(ClearTarget.background), isTrue);
    await _until(() => server.clearedLayers.last == 'media');
    expect(remote.canClear(ClearTarget.telestrator), isFalse);
    expect(remote.canClear(ClearTarget.videoInput), isTrue);

    expect(remote.showStageMessage('Wrap up, please'), isTrue);
    await _until(() => server.stageMessage == 'Wrap up, please');
    expect(remote.hideStageMessage(), isTrue);
    await _until(() => server.stageMessage == null);
  });

  test('plays media items straight from the playlist', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected && remote.playlists.isNotEmpty);
    expect(remote.canTriggerPlaylistItems, isTrue);

    final sunday = remote.playlists.first;
    final video = sunday.items.firstWhere((i) => i.name == 'Countdown.mov');
    expect(video.kind, PlaylistItemKind.media);
    expect(video.index, 6, reason: "the host's index, counting the hidden item the app doesn't list");

    expect(remote.triggerPlaylistItem(sunday, video), isTrue);
    await _until(() => server.triggeredPlaylistItems.isNotEmpty);
    expect(server.triggeredPlaylistItems, ['Sunday Service #6 → Countdown.mov']);
  });

  test('media items get a preview, cached for next time', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected && remote.playlists.isNotEmpty);
    expect(remote.canPreviewPlaylistItems, isTrue);

    final sunday = remote.playlists.first;
    final video = sunday.items.firstWhere((i) => i.name == 'Countdown.mov');
    final preview = remote.playlistItemThumbnail(sunday, video);
    await _until(() => preview.value != null);
    expect(preview.value!.sublist(0, 2), [0x42, 0x4d], reason: 'the image the host served');
    expect(server.itemThumbnailRequests, ['Sunday Service #6']);

    // Asked once per session, however often the list rebuilds.
    remote.playlistItemThumbnail(sunday, video);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(server.itemThumbnailRequests, hasLength(1));
    Uint8List? cached;
    for (var i = 0; i < 50 && cached == null; i++) {
      cached = await cache.itemThumbnail('h1', video.location);
      if (cached == null) await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(cached, isNotNull, reason: 'kept for offline start');
  });

  test('on 17.1 hosts, previews come from the active playlist', () async {
    server.playlistItemThumbnails = false;
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected && remote.playlists.isNotEmpty);

    final sunday = remote.playlists.first;
    final video = sunday.items.firstWhere((i) => i.name == 'Countdown.mov');
    final preview = remote.playlistItemThumbnail(sunday, video);
    await _until(() => preview.value != null);
    expect(server.itemThumbnailRequests, ['Sunday Service #6']);
    expect(server.requests.where((r) => r.contains('/v1/playlist/active/presentation/6/thumbnail')), isNotEmpty);
  });

  test('on 17.1 hosts, other playlists show no preview and stop asking', () async {
    server
      ..playlistItemThumbnails = false
      ..activePlaylistUuid = null;
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected && remote.playlists.isNotEmpty);

    final sunday = remote.playlists.first;
    final video = sunday.items.firstWhere((i) => i.name == 'Countdown.mov');
    final preview = remote.playlistItemThumbnail(sunday, video);
    await _until(() => server.requests.any((r) => r.endsWith('/v1/playlist/active')));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(preview.value, isNull);
    expect(server.itemThumbnailRequests, isEmpty);
    expect(remote.isConnected, isTrue, reason: 'a missing preview is not a lost link');
  });

  test('shows and hides ProPresenter messages', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);
    expect(remote.canUseMessages, isTrue);

    remote.refreshMessages();
    await _until(() => remote.messages.value != null);
    final byName = {for (final m in remote.messages.value!) m.name: m};
    expect(byName.keys, ['Child pickup', 'Service countdown', 'Parking']);

    expect(remote.showMessage(byName['Child pickup']!, {'Number': '42'}), isTrue);
    await _until(() => server.shownMessages.containsKey('Child pickup'));
    expect(server.shownMessages['Child pickup'], 'Parent of 42, please come to the nursery');
    expect(remote.messageValues[byName['Child pickup']!.id], {'Number': '42'}, reason: 'remembered for next time');

    // Timer tokens go back to the host as it described them.
    expect(remote.showMessage(byName['Service countdown']!, const {}), isTrue);
    await _until(() => server.shownMessages['Service countdown'] == 'Service starts in 5:00');

    expect(remote.hideMessage(byName['Child pickup']!), isTrue);
    await _until(() => !server.shownMessages.containsKey('Child pickup'));
  });

  test('reports commands the host refuses', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);
    final errors = <String>[];
    final sub = remote.commandErrors.listen(errors.add);
    addTearDown(sub.cancel);

    server.rejectStageMessages = true;
    expect(remote.showStageMessage('Hello world!'), isTrue);
    await _until(() => errors.isNotEmpty);
    expect(errors.single, 'Stage message: ProPresenter answered 400 (Stage message rejected)');

    // A bad trigger is reported too, without disturbing the connection.
    final p = (await remote.fetchPresentation(_amazingGrace, 'Amazing Grace'))!;
    remote.trigger(p, 99);
    await _until(() => errors.length == 2);
    expect(errors.last, 'Slide: ProPresenter answered 404');
    expect(remote.isConnected, isTrue);
  });

  test('Pro6 hosts offer neither messages nor media triggers', () {
    final pro6 = RemoteController(
      host: const HostConfig(
        id: 'p6',
        name: 'Old',
        address: '127.0.0.1',
        port: 1,
        password: '',
        version: ProtocolVersion.pro6,
      ),
      cache: cache,
    );
    addTearDown(pro6.dispose);
    expect(pro6.canUseMessages, isFalse);
    expect(pro6.canTriggerPlaylistItems, isFalse);
    expect(pro6.canPreviewPlaylistItems, isFalse);
  });

  test('an unknown presentation fails fast instead of timing out', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);

    final watch = Stopwatch()..start();
    expect(await remote.fetchPresentation('no-such-uuid', 'Gone'), isNull);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
  });

  test('reconnects after the host restarts', () async {
    final remote = RemoteController(host: host(), cache: cache)..start();
    addTearDown(remote.dispose);
    await _until(() => remote.isConnected);

    await server.stop();
    // Detected by failing requests (the stream dropping + a poll/ask).
    remote.connection.send(const RequestSlideIndex());
    remote.connection.send(const RequestSlideIndex());
    await _until(() => !remote.isConnected);

    server = MockApiHost();
    await server.start(port: port);
    remote.connection.retryNow();
    await _until(() => remote.isConnected);
  });

  test('a Pro6 host on the port is reported as not an API host', () async {
    final pro6 = MockPro6Host();
    final pro6Port = await pro6.start(port: 0);
    addTearDown(pro6.stop);

    final connection = HostConnection(host(atPort: pro6Port));
    addTearDown(connection.dispose);
    await connection.start();
    await _until(() => connection.status.value.message?.contains('No ProPresenter API') ?? false);
    expect(connection.isConnected, isFalse);
  });
}
