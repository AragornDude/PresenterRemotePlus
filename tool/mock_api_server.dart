// A fake ProPresenter 17/18 host speaking the HTTP API (`/v1/...`), for
// developing without a real ProPresenter machine.
//
//   dart run tool/mock_api_server.dart [--port 50001] [--name "Booth Mac"] [--simulate]
//
// Responses follow the shapes in the 17.1 API documentation. --simulate
// pretends a second operator is working: it advances the live slide every
// 8 s (pushed to the app over the chunked slide_index stream) and edits a
// slide every 30 s.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<void> main(List<String> args) async {
  String? arg(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final host = MockApiHost(
    name: arg('--name') ?? 'Mock ProPresenter 18 (${Platform.localHostname})',
    log: stdout.writeln,
  );
  final requested = int.parse(arg('--port') ?? '50001');
  final int port;
  try {
    port = await host.start(port: requested);
  } on SocketException catch (e) {
    stderr.writeln(
      'Could not listen on port $requested: ${e.osError?.message ?? e.message}.\n'
      'Another mock server (or ProPresenter) is probably already using it.\n'
      'Stop it, or pick another port with --port <number>.',
    );
    exitCode = 1;
    return;
  }
  if (args.contains('--simulate')) host.startSimulation();

  stdout.writeln('Mock ProPresenter 18 API "${host.name}" listening on port $port (no password)');
  for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final a in iface.addresses) {
      stdout.writeln('  http://${a.address}:$port/version   (${iface.name})');
    }
  }
}

class MockSlide {
  MockSlide(this.text, {this.label = ''});
  String text;
  String label;
}

class MockGroup {
  MockGroup(this.name, this.rgb, this.slides);
  final String name;
  final List<double> rgb;
  final List<MockSlide> slides;
}

class MockPresentation {
  MockPresentation(this.uuid, this.name, this.groups);
  final String uuid;
  final String name;
  final List<MockGroup> groups;

  List<(MockGroup, MockSlide)> get cues => [
    for (final g in groups)
      for (final s in g.slides) (g, s),
  ];
}

class MockApiHost {
  MockApiHost({this.name = 'Mock ProPresenter 18', this.log});

  final String name;
  final void Function(String)? log;

  HttpServer? _server;
  final _streams = <HttpResponse>[];
  final _timers = <Timer>[];
  int _edits = 0;

  /// Every request as "METHOD /path", for tests.
  final requests = <String>[];
  int thumbnailRequests = 0;
  final clearedLayers = <String>[];
  String? stageMessage;

  /// When true, stage messages are refused with 400 (to test error reporting).
  bool rejectStageMessages = false;

  /// Whether `/v1/playlist/{id}/{index}/thumbnail/{cue}` exists (newer
  /// hosts). Off behaves like 17.1, where only the active playlist's items
  /// have previews.
  bool playlistItemThumbnails = true;

  /// The playlist ProPresenter has active for the presentation destination.
  String? activePlaylistUuid = '22222222-0000-4000-8000-000000000001';

  /// Preview requests served, as "playlist name #index".
  final itemThumbnailRequests = <String>[];

  /// Playlist items triggered, as "playlist name #index → item name".
  final triggeredPlaylistItems = <String>[];

  /// Messages currently on screen: message name → rendered text.
  final shownMessages = <String, String>{};

  final messages = <Map<String, Object?>>[
    {
      'id': _id('44444444-0000-4000-8000-000000000001', 'Child pickup', 0),
      'message': 'Parent of {Number}, please come to the nursery',
      'tokens': [
        {
          'name': 'Number',
          'text': {'text': ''},
        },
      ],
      'theme': _id('55555555-0000-4000-8000-000000000001', 'Message Theme', 0),
      'visible_on_network': true,
    },
    {
      'id': _id('44444444-0000-4000-8000-000000000002', 'Service countdown', 1),
      'message': 'Service starts in {Countdown}',
      'tokens': [
        {
          'name': 'Countdown',
          'timer': {
            'configuration': {
              'id': _id('66666666-0000-4000-8000-000000000001', 'Countdown', 0),
              'allows_overrun': false,
              'countdown': {'duration': 300},
            },
            'format': {'hour': 'none', 'minute': 'short', 'second': 'short', 'millisecond': 'none'},
          },
        },
      ],
      'theme': _id('55555555-0000-4000-8000-000000000001', 'Message Theme', 0),
      'visible_on_network': true,
    },
    {
      'id': _id('44444444-0000-4000-8000-000000000003', 'Parking', 2),
      'message': 'A car in the lot has its lights on',
      'tokens': <Object?>[],
      'theme': _id('55555555-0000-4000-8000-000000000001', 'Message Theme', 0),
      'visible_on_network': true,
    },
  ];

  static const _verse = [0.2, 0.4, 0.93];
  static const _chorus = [0.93, 0.4, 0.2];

  final presentations = <String, MockPresentation>{
    for (final p in [
      MockPresentation('11111111-0000-4000-8000-000000000001', 'Welcome', [
        MockGroup(
          'Welcome',
          [0.3, 0.7, 0.3],
          [MockSlide('Welcome to church!'), MockSlide('Please silence your phones')],
        ),
      ]),
      MockPresentation('11111111-0000-4000-8000-000000000002', 'Announcements', [
        MockGroup(
          'Announcements',
          [0.6, 0.6, 0.6],
          [MockSlide('Youth night Friday'), MockSlide('Potluck next Sunday'), MockSlide('Serve team sign-ups')],
        ),
      ]),
      MockPresentation('11111111-0000-4000-8000-000000000003', 'Amazing Grace', [
        MockGroup('Verse 1', _verse, [
          MockSlide('Amazing grace, how sweet the sound'),
          MockSlide('That saved a wretch like me'),
        ]),
        MockGroup('Verse 2', _verse, [
          MockSlide("'Twas grace that taught my heart to fear"),
          MockSlide('And grace my fears relieved'),
        ]),
        MockGroup('Chorus', _chorus, [
          MockSlide('My chains are gone, I\'ve been set free', label: 'Chorus A'),
          MockSlide('My God, my Savior has ransomed me', label: 'Chorus B'),
        ]),
      ]),
      MockPresentation('11111111-0000-4000-8000-000000000004', 'How Great Thou Art', [
        MockGroup('Verse 1', _verse, [MockSlide('O Lord my God, when I in awesome wonder')]),
        MockGroup('Chorus', _chorus, [MockSlide('Then sings my soul'), MockSlide('How great Thou art')]),
      ]),
    ])
      p.uuid: p,
  };

  /// Playlist tree; `items` hold presentation UUIDs, or `#header`/`#media`
  /// names for other item types.
  late final playlists = <Map<String, Object?>>[
    {
      'uuid': '22222222-0000-4000-8000-000000000001',
      'name': 'Sunday Service',
      'items': [
        '#header:Pre-service',
        _uuidOf('Welcome'),
        _uuidOf('Announcements'),
        '#header:Worship',
        _uuidOf('Amazing Grace'),
        '#hidden:Old announcement video',
        '#media:Countdown.mov',
      ],
    },
    {
      'uuid': '22222222-0000-4000-8000-000000000002',
      'name': 'Archive',
      'group': [
        {
          'uuid': '22222222-0000-4000-8000-000000000003',
          'name': 'Last Week',
          'items': [_uuidOf('How Great Thou Art')],
        },
      ],
    },
  ];

  String? liveUuid = '11111111-0000-4000-8000-000000000001';
  int liveIndex = 0;

  String _uuidOf(String name) => presentations.values.firstWhere((p) => p.name == name).uuid;

  Future<int> start({int port = 50001}) async {
    final server = _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    server.listen(_handle);
    return server.port;
  }

  Future<void> stop() async {
    for (final t in _timers) {
      t.cancel();
    }
    for (final s in List.of(_streams)) {
      try {
        await s.close();
      } catch (_) {}
    }
    _streams.clear();
    await _server?.close(force: true);
  }

  void startSimulation() {
    _timers.add(
      Timer.periodic(const Duration(seconds: 8), (_) {
        final p = presentations[liveUuid];
        if (p == null) return;
        liveIndex = (liveIndex + 1) % p.cues.length;
        log?.call('[simulated operator] live → ${p.name} #$liveIndex');
        broadcastSlideIndex();
      }),
    );
    _timers.add(
      Timer.periodic(const Duration(seconds: 30), (_) {
        presentations[_uuidOf('Announcements')]!.groups[0].slides[0].text = 'Youth night Friday (edit ${++_edits})';
        log?.call('[simulated operator] edited Announcements slide 1');
      }),
    );
  }

  // ---- Routing ----------------------------------------------------------------

  Future<void> _handle(HttpRequest req) async {
    final path = req.uri.path;
    final segs = req.uri.pathSegments;
    requests.add('${req.method} $path');
    if (!path.contains('/thumbnail/') && !path.endsWith('slide_index')) log?.call('← ${req.method} ${req.uri}');
    final res = req.response;

    Future<void> json(Object? body) async {
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(body));
      await res.close();
    }

    Future<void> noContent() async {
      res.statusCode = HttpStatus.noContent;
      await res.close();
    }

    Future<void> notFound() async {
      res.statusCode = HttpStatus.notFound;
      await res.close();
    }

    try {
      if (req.method == 'GET' && path == '/version') {
        return await json({
          'name': name,
          'platform': 'mac',
          'os_version': '14.5',
          'host_description': name,
          'api_version': 'v1',
        });
      }
      if (segs.isEmpty || segs.first != 'v1') return await notFound();
      final rest = segs.sublist(1);

      switch ((req.method, rest)) {
        case ('GET', ['libraries']):
          return await json([
            {'id': _id('11111111-0000-4000-8000-0000000000aa', 'Default', 0)},
          ]);
        case ('GET', ['library', final lib]):
          if (lib != 'Default' && lib != '11111111-0000-4000-8000-0000000000aa' && lib != '0') return await notFound();
          var i = 0;
          return await json({
            'updateType': 'all',
            'items': [for (final p in presentations.values) _id(p.uuid, p.name, i++)],
          });
        case ('GET', ['playlists']):
          return await json(_playlistTree(playlists));
        case ('GET', ['playlist', 'active']):
          final pl = activePlaylistUuid == null ? null : _findPlaylist(playlists, activePlaylistUuid!);
          return await json({
            'presentation': {
              'playlist': pl == null ? null : _id(pl['uuid']! as String, pl['name']! as String, 0),
              'item': null,
            },
            'announcements': {'playlist': null, 'item': null},
          });
        case ('GET', ['playlist', 'active', 'presentation', final index, 'thumbnail', _]):
          final pl = activePlaylistUuid == null ? null : _findPlaylist(playlists, activePlaylistUuid!);
          final image = pl == null ? null : _itemThumbnail(pl, index);
          if (image == null) return await notFound();
          res.headers.contentType = ContentType('image', 'bmp');
          res.add(image);
          return await res.close();
        case ('GET', ['playlist', final id, final index, 'thumbnail', _]) when playlistItemThumbnails:
          final pl = _findPlaylist(playlists, id);
          final image = pl == null ? null : _itemThumbnail(pl, index);
          if (image == null) return await notFound();
          res.headers.contentType = ContentType('image', 'bmp');
          res.add(image);
          return await res.close();
        case ('GET', ['playlist', final id]):
          final pl = _findPlaylist(playlists, id);
          if (pl == null) return await notFound();
          return await json(_playlistItems(pl));
        case ('GET', ['presentation', 'slide_index']):
          if (req.uri.queryParameters['chunked'] == 'true') return await _openStream(res);
          return await json(_slideIndex());
        case ('GET', ['presentation', 'active']):
          final p = presentations[liveUuid];
          return await json({'presentation': p == null ? null : _presentation(p)});
        case ('GET', ['presentation', 'active', 'next' || 'previous', 'trigger']):
          final p = presentations[liveUuid];
          if (p == null) return await noContent();
          liveIndex = (liveIndex + (rest[2] == 'next' ? 1 : -1)).clamp(0, p.cues.length - 1);
          broadcastSlideIndex();
          return await noContent();
        case ('GET', ['presentation', final uuid, final index, 'trigger']):
          final p = presentations[uuid];
          final i = int.tryParse(index);
          if (p == null || i == null || i < 0 || i >= p.cues.length) return await notFound();
          liveUuid = uuid;
          liveIndex = i;
          broadcastSlideIndex();
          return await noContent();
        case ('GET', ['presentation', final uuid, 'thumbnail', final index]):
          final p = presentations[uuid];
          final i = int.tryParse(index);
          if (p == null || i == null || i < 0 || i >= p.cues.length) return await notFound();
          thumbnailRequests++;
          final quality = int.tryParse(req.uri.queryParameters['quality'] ?? '') ?? 400;
          res.headers.contentType = ContentType('image', 'bmp');
          res.add(_thumbnail(p, i, quality));
          await res.close();
          return;
        case ('GET', ['presentation', final uuid]):
          final p = presentations[uuid];
          if (p == null) return await notFound();
          return await json(_presentation(p));
        case ('GET', ['clear', 'layer', final layer]):
          clearedLayers.add(layer);
          return await noContent();
        case ('PUT', ['stage', 'message']):
          final text = jsonDecode(await utf8.decodeStream(req));
          if (rejectStageMessages || text is! String) {
            res.statusCode = HttpStatus.badRequest;
            res.write('Stage message rejected');
            await res.close();
            return;
          }
          stageMessage = text;
          return await noContent();
        case ('GET', ['playlist', final id, final index, 'trigger']):
          final pl = _findPlaylist(playlists, id);
          final i = int.tryParse(index);
          final items = pl == null ? null : (_playlistItems(pl)['items']! as List).cast<Map<String, Object?>>();
          if (items == null || i == null || i < 0 || i >= items.length) return await notFound();
          final name = (items[i]['id']! as Map)['name'];
          triggeredPlaylistItems.add('${pl!['name']} #$i → $name');
          log?.call('[playlist] triggered $name');
          return await noContent();
        case ('GET', ['messages']):
          return await json(messages);
        case ('POST', ['message', final id, 'trigger']):
          final m = _findMessage(id);
          if (m == null) return await notFound();
          final tokens = (jsonDecode(await utf8.decodeStream(req)) as List).cast<Map<String, Object?>>();
          var text = m['message']! as String;
          for (final t in tokens) {
            final value = switch (t) {
              {'text': {'text': final String v}} => v,
              {'timer': _} => '5:00',
              _ => '',
            };
            text = text.replaceAll('{${t['name']}}', value);
          }
          final name = (m['id']! as Map)['name']! as String;
          shownMessages[name] = text;
          log?.call('[message] showing "$text"');
          return await noContent();
        case ('GET', ['message', final id, 'clear']):
          final m = _findMessage(id);
          if (m == null) return await notFound();
          shownMessages.remove((m['id']! as Map)['name']);
          return await noContent();
        case ('DELETE', ['stage', 'message']):
          stageMessage = null;
          return await noContent();
        default:
          return await notFound();
      }
    } catch (e) {
      log?.call('mock error: $e');
      res.statusCode = HttpStatus.badRequest;
      await res.close();
    }
  }

  // ---- Payloads ---------------------------------------------------------------

  static Map<String, Object?> _id(String uuid, String name, int index) => {'uuid': uuid, 'name': name, 'index': index};

  static Map<String, Object?> _color(List<double> rgb) => {
    'red': rgb[0],
    'green': rgb[1],
    'blue': rgb[2],
    'alpha': 1.0,
  };

  Map<String, Object?> _presentation(MockPresentation p) => {
    'id': _id(p.uuid, p.name, 0),
    'groups': [
      for (final g in p.groups)
        {
          'name': g.name,
          'color': _color(g.rgb),
          'slides': [
            for (final s in g.slides)
              {
                'enabled': true,
                'notes': '',
                'text': s.text,
                'label': s.label,
                'size': {'width': 1920, 'height': 1080},
                'color': _color(const [0, 0, 0]),
              },
          ],
        },
    ],
    'has_timeline': false,
    'presentation_path': '/Users/booth/Documents/ProPresenter/Libraries/Default/${p.name}.pro',
    'destination': 'presentation',
  };

  Map<String, Object?> _slideIndex() {
    final p = presentations[liveUuid];
    return {
      'presentation': p == null ? null : {'index': liveIndex, 'presentation_id': _id(p.uuid, p.name, 0)},
    };
  }

  List<Map<String, Object?>> _playlistTree(List<Map<String, Object?>> nodes) => [
    for (final (i, n) in nodes.indexed)
      {
        'id': _id(n['uuid']! as String, n['name']! as String, i),
        'type': n.containsKey('group') ? 'group' : 'playlist',
        if (n.containsKey('group')) 'playlists': _playlistTree((n['group']! as List).cast()),
      },
  ];

  Map<String, Object?>? _findMessage(String id) {
    for (final m in messages) {
      final mid = m['id']! as Map;
      if (mid['uuid'] == id || mid['name'] == id || '${mid['index']}' == id) return m;
    }
    return null;
  }

  Map<String, Object?>? _findPlaylist(List<Map<String, Object?>> nodes, String id) {
    for (final n in nodes) {
      if (n['uuid'] == id || n['name'] == id) return n;
      if (n['group'] case final List<Object?> children) {
        final found = _findPlaylist(children.cast(), id);
        if (found != null) return found;
      }
    }
    return null;
  }

  Map<String, Object?> _playlistItems(Map<String, Object?> pl) {
    final items = <Map<String, Object?>>[];
    for (final (i, ref) in (pl['items']! as List<String>).indexed) {
      final itemUuid = '33333333-0000-4000-8000-${(i + 1).toString().padLeft(12, '0')}${pl['uuid'].hashCode % 10}';
      if (ref.startsWith('#')) {
        final [kind, label] = ref.substring(1).split(':');
        items.add({
          'id': _id(itemUuid, label, i),
          'type': kind == 'hidden' ? 'media' : kind,
          'is_hidden': kind == 'hidden',
          'is_pco': false,
          if (kind == 'header') 'header_color': _color(const [0.5, 0.5, 0.5]),
          if (kind == 'media') 'duration': 10,
        });
      } else {
        final p = presentations[ref]!;
        items.add({
          'id': _id(itemUuid, p.name, i),
          'type': 'presentation',
          'is_hidden': false,
          'is_pco': false,
          'presentation_info': {'presentation_uuid': p.uuid, 'arrangement_name': '', 'arrangement_uuid': ''},
        });
      }
    }
    return {'id': _id(pl['uuid']! as String, pl['name']! as String, 0), 'items': items};
  }

  // ---- Live stream ----------------------------------------------------------------

  Future<void> _openStream(HttpResponse res) async {
    res.headers.contentType = ContentType.json;
    res.bufferOutput = false;
    _streams.add(res);
    log?.call('live slide stream opened (${_streams.length} open)');
    _write(res, _slideIndex()); // like ProPresenter: current state first
    res.done.whenComplete(() => _streams.remove(res)).ignore();
  }

  void broadcastSlideIndex() {
    final body = _slideIndex();
    for (final s in List.of(_streams)) {
      _write(s, body);
    }
  }

  void _write(HttpResponse res, Object? body) {
    try {
      res.write('${jsonEncode(body)}\r\n\r\n');
      res.flush().ignore();
    } catch (_) {
      _streams.remove(res);
    }
  }

  // ---- Thumbnails -------------------------------------------------------------------

  final _imageCache = <String, Uint8List>{};

  /// BMP thumbnail: the group colour with a bar showing the slide's position
  /// and a stripe derived from its text, so edits change the image.
  /// Preview of a playlist's media item, or null for other items.
  Uint8List? _itemThumbnail(Map<String, Object?> pl, String index) {
    final i = int.tryParse(index);
    final items = (_playlistItems(pl)['items']! as List).cast<Map<String, Object?>>();
    if (i == null || i < 0 || i >= items.length || items[i]['type'] != 'media') return null;
    itemThumbnailRequests.add('${pl['name']} #$i');
    const w = 64, h = 36, rowSize = w * 3;
    final data = ByteData(54 + rowSize * h)
      ..setUint8(0, 0x42)
      ..setUint8(1, 0x4d)
      ..setUint32(2, 54 + rowSize * h, Endian.little)
      ..setUint32(10, 54, Endian.little)
      ..setUint32(14, 40, Endian.little)
      ..setInt32(18, w, Endian.little)
      ..setInt32(22, h, Endian.little)
      ..setUint16(26, 1, Endian.little)
      ..setUint16(28, 24, Endian.little)
      ..setUint32(34, rowSize * h, Endian.little);
    for (var o = 54; o < data.lengthInBytes; o += 3) {
      data
        ..setUint8(o, 40)
        ..setUint8(o + 1, 120)
        ..setUint8(o + 2, 230);
    }
    return data.buffer.asUint8List();
  }

  Uint8List _thumbnail(MockPresentation p, int index, int quality) {
    final (group, slide) = p.cues[index];
    final w = quality.clamp(32, 400), h = (w * 9 / 16).round();
    return _imageCache.putIfAbsent('${p.uuid}/$index/${slide.text}/$w', () {
      final rgb = group.rgb.map((c) => (c * 255).round()).toList();
      final stripe = slide.text.hashCode % w;
      final rowSize = (w * 3 + 3) & ~3;
      final data = ByteData(54 + rowSize * h);
      data
        ..setUint8(0, 0x42)
        ..setUint8(1, 0x4d)
        ..setUint32(2, data.lengthInBytes, Endian.little)
        ..setUint32(10, 54, Endian.little)
        ..setUint32(14, 40, Endian.little)
        ..setInt32(18, w, Endian.little)
        ..setInt32(22, h, Endian.little)
        ..setUint16(26, 1, Endian.little)
        ..setUint16(28, 24, Endian.little)
        ..setUint32(34, rowSize * h, Endian.little);
      final barEnd = ((index + 1) / p.cues.length * w).round();
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          final inBar = y < h ~/ 9 && x < barEnd;
          final inStripe = (x - stripe).abs() < 3;
          final shade = inBar || inStripe ? 1.0 : 0.35 + 0.4 * (y / h);
          final o = 54 + y * rowSize + x * 3;
          data
            ..setUint8(o, inBar ? 255 : (rgb[2] * shade).round())
            ..setUint8(o + 1, inBar ? 255 : (rgb[1] * shade).round())
            ..setUint8(o + 2, inBar ? 255 : (rgb[0] * shade).round());
        }
      }
      return data.buffer.asUint8List();
    });
  }
}
