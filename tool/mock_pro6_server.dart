// A fake ProPresenter 6 host speaking the legacy remote protocol, for
// developing without a real ProPresenter machine.
//
//   dart run tool/mock_pro6_server.dart [--port 60152] [--password control] [--simulate] [--no-bonjour]
//
// The host is advertised over Bonjour as _pro6proremote._tcp (via Avahi's
// avahi-publish-service), like a real Pro6 host, so the app can discover it.
//
// --simulate pretends a second operator is working: it advances the live slide
// every 8 s and edits a slide every 30 s, so you can watch the app follow
// other people's changes and apply delta updates.
//
// Responses deliberately mimic Pro6 quirks: numbers sent as strings, and
// presentation responses that don't echo the requested path.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<void> main(List<String> args) async {
  String? arg(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  final host = MockPro6Host(
    password: arg('--password') ?? 'control',
    log: stdout.writeln,
  );
  final requested = int.parse(arg('--port') ?? '60152');
  final int port;
  try {
    port = await host.start(port: requested);
  } on SocketException catch (e) {
    stderr.writeln('Could not listen on port $requested: ${e.osError?.message ?? e.message}.\n'
        'Another mock server (or ProPresenter) is probably already using it.\n'
        'Stop it, or pick another port with --port <number>.');
    exitCode = 1;
    return;
  }
  if (args.contains('--simulate')) host.startSimulation();

  stdout.writeln('Mock ProPresenter 6 listening on port $port (password "${host.password}")');
  for (final iface in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
    for (final a in iface.addresses) {
      stdout.writeln('  ws://${a.address}:$port/remote   (${iface.name})');
    }
  }

  if (!args.contains('--no-bonjour')) await _advertise(port);
}

/// Publishes the remote service over Bonjour until this process exits.
Future<void> _advertise(int port) async {
  final name = 'Mock ProPresenter 6 (${Platform.localHostname})';
  final Process avahi;
  try {
    avahi = await Process.start('avahi-publish-service', [name, '_pro6proremote._tcp', '$port']);
  } on ProcessException {
    stdout.writeln('Bonjour: avahi-publish-service not found; the app can still '
        'find this host with its default-port scan.');
    return;
  }
  stdout.writeln('Bonjour: advertising "$name" as _pro6proremote._tcp');
  avahi.stdout.drain<void>();
  avahi.stderr.transform(utf8.decoder).listen((e) {
    if (!e.contains('Established')) stderr.write('avahi: $e');
  });

  // Take the advertisement down with us, or phones would keep listing it.
  for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    signal.watch().listen((_) {
      avahi.kill();
      exit(0);
    });
  }
}

class MockPresentation {
  MockPresentation(this.name, this.groups);
  final String name;

  /// (group name, group colour "r g b a", slide texts)
  final List<(String, String, List<String>)> groups;

  int get slideCount => groups.fold(0, (n, g) => n + g.$3.length);
}

class MockPro6Host {
  MockPro6Host({this.password = 'control', this.log});

  final String password;
  final void Function(String)? log;

  HttpServer? _server;
  final _clients = <WebSocket, bool>{}; // socket → authenticated
  final _timers = <Timer>[];
  final _imageCache = <String, String>{};
  int _edits = 0;

  static const _lib = '/Users/worship/Documents/ProPresenter6';
  final Map<String, MockPresentation> library = {
    '$_lib/Amazing Grace.pro6': MockPresentation('Amazing Grace', [
      ('Verse 1', '0.2 0.4 0.9 1', ['Amazing grace how sweet the sound', 'That saved a wretch like me']),
      ('Verse 2', '0.2 0.4 0.9 1', ["'Twas grace that taught my heart to fear", 'And grace my fears relieved']),
      ('Chorus', '0.9 0.3 0.2 1', ['My chains are gone', "I've been set free"]),
    ]),
    '$_lib/Welcome.pro6': MockPresentation('Welcome', [
      ('Intro', '0.3 0.8 0.4 1', ['Welcome!', 'Please silence your phones', 'Service starts soon']),
    ]),
    '$_lib/Announcements.pro6': MockPresentation('Announcements', [
      ('Slides', '0.8 0.7 0.2 1', ['Youth night Friday', 'Potluck Sunday', 'Volunteers needed', 'Baptism class']),
    ]),
  };

  late final List<Map<String, Object?>> playlists = [
    {
      'playlistLocation': '0',
      'playlistType': 'playlistTypePlaylist',
      'playlistName': 'Sunday Service',
      'playlist': [
        _item('Pre-service', '0:0', 'playlistItemTypeHeader'),
        _item('Welcome', '0:1', 'playlistItemTypePresentation'),
        _item('Announcements', '0:2', 'playlistItemTypePresentation'),
        _item('Worship', '0:3', 'playlistItemTypeHeader'),
        _item('Amazing Grace', '0:4', 'playlistItemTypePresentation'),
        _item('Countdown.mov', '0:5', 'playlistItemTypeVideo'),
      ],
    },
    {
      'playlistLocation': '1',
      'playlistType': 'playlistTypeGroup',
      'playlistName': 'Archive',
      'playlist': [
        {
          'playlistLocation': '1.0',
          'playlistType': 'playlistTypePlaylist',
          'playlistName': 'Last Week',
          'playlist': [_item('Amazing Grace', '1.0:0', 'playlistItemTypePresentation')],
        },
      ],
    },
  ];

  /// Playlist locations resolve to library files.
  late final Map<String, String> _locations = {
    '0:1': '$_lib/Welcome.pro6',
    '0:2': '$_lib/Announcements.pro6',
    '0:4': '$_lib/Amazing Grace.pro6',
    '1.0:0': '$_lib/Amazing Grace.pro6',
  };

  String livePath = '0:1';
  int liveIndex = 0;

  static Map<String, Object?> _item(String name, String location, String type) =>
      {'playlistItemName': name, 'playlistItemLocation': location, 'playlistItemType': type};

  Future<int> start({int port = 60152}) async {
    final server = _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    server.listen((request) async {
      if (request.uri.path == '/remote' && WebSocketTransformer.isUpgradeRequest(request)) {
        final ws = await WebSocketTransformer.upgrade(request);
        _clients[ws] = false;
        log?.call('client connected (${_clients.length} total)');
        ws.listen(
          (data) => _handle(ws, data is String ? data : utf8.decode(data as List<int>)),
          onDone: () {
            _clients.remove(ws);
            log?.call('client disconnected');
          },
        );
      } else {
        request.response
          ..statusCode = HttpStatus.notFound
          ..close();
      }
    });
    return server.port;
  }

  void startSimulation() {
    _timers.add(Timer.periodic(const Duration(seconds: 8), (_) {
      final pres = _resolve(livePath);
      if (pres == null) return;
      liveIndex = (liveIndex + 1) % pres.slideCount;
      log?.call('[simulated operator] live → $livePath #$liveIndex');
      broadcastTrigger();
    }));
    _timers.add(Timer.periodic(const Duration(seconds: 30), (_) {
      final p = library['$_lib/Announcements.pro6']!;
      p.groups[0].$3[0] = 'Youth night Friday (edit ${++_edits})';
      log?.call('[simulated operator] edited Announcements slide 1');
    }));
  }

  Future<void> stop() async {
    for (final t in _timers) {
      t.cancel();
    }
    for (final ws in _clients.keys.toList()) {
      await ws.close();
    }
    await _server?.close(force: true);
  }

  MockPresentation? _resolve(String path) => library[_locations[path] ?? path];

  void _send(WebSocket ws, Map<String, Object?> msg) => ws.add(jsonEncode(msg));

  void broadcastTrigger() {
    for (final e in _clients.entries) {
      if (e.value) {
        _send(e.key, {
          'action': 'presentationTriggerIndex',
          'slideIndex': liveIndex,
          'presentationPath': livePath,
        });
      }
    }
  }

  void _handle(WebSocket ws, String raw) {
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final action = msg['action'];
    if (action != 'presentationSlideIndex') log?.call('← $raw');

    if (action == 'authenticate') {
      final ok = msg['password'] == password && '${msg['protocol']}' == '600';
      _clients[ws] = ok;
      _send(ws, {
        'action': 'authenticate',
        'authenticated': ok ? 1 : 0,
        'controller': ok ? 1 : 0,
        'error': ok ? '' : 'Invalid Password',
        'majorVersion': 6,
        'minorVersion': 3,
      });
      return;
    }
    if (_clients[ws] != true) return; // Pro6 ignores unauthenticated commands

    switch (action) {
      case 'libraryRequest':
        _send(ws, {'action': 'libraryRequest', 'library': library.keys.toList()});
      case 'playlistRequestAll':
        _send(ws, {'action': 'playlistRequestAll', 'playlistAll': playlists});
      case 'presentationRequest':
        final path = '${msg['presentationPath']}';
        final pres = _resolve(path);
        if (pres != null) _send(ws, _presentationJson(pres, _quality(msg)));
      case 'presentationCurrent':
        final pres = _resolve(livePath);
        if (pres != null) _send(ws, _presentationJson(pres, _quality(msg)));
      case 'presentationSlideIndex':
        _send(ws, {'action': 'presentationSlideIndex', 'slideIndex': '$liveIndex'});
      case 'presentationTriggerIndex':
        livePath = '${msg['presentationPath']}';
        liveIndex = int.tryParse('${msg['slideIndex']}') ?? 0;
        broadcastTrigger();
      case 'presentationTriggerNext' || 'presentationTriggerPrevious':
        final count = _resolve(livePath)?.slideCount ?? 1;
        liveIndex = (liveIndex + (action == 'presentationTriggerNext' ? 1 : -1)).clamp(0, count - 1);
        broadcastTrigger();
      default:
        // clear*, stageDisplay* etc. — accepted silently, like Pro6.
        break;
    }
  }

  int _quality(Map<String, dynamic> msg) => int.tryParse('${msg['presentationSlideQuality']}') ?? 0;

  Map<String, Object?> _presentationJson(MockPresentation pres, int quality) {
    var index = 0;
    return {
      'action': 'presentationCurrent', // Pro6 answers presentationRequest this way too
      'presentation': {
        'presentationName': pres.name,
        'presentationHasTimeline': 0,
        'presentationCurrentLocation': livePath,
        'presentationSlideGroups': [
          for (final (group, color, texts) in pres.groups)
            {
              'groupName': group,
              'groupColor': color,
              'groupSlides': [
                for (final text in texts)
                  {
                    'slideEnabled': true,
                    'slideNotes': '',
                    'slideAttachmentMask': 0,
                    'slideText': text,
                    'slideImage': quality > 0 ? _image(color, index, pres.slideCount) : '',
                    'slideIndex': '${index++}',
                    'slideTransitionType': -1,
                    'slideLabel': '',
                    'slideColor': '0 0 0 1',
                  },
              ],
            },
        ],
      },
    };
  }

  /// Base64 BMP thumbnail: the group colour with a progress bar showing the
  /// slide's position, so slides are visually distinguishable.
  String _image(String color, int index, int count) => _imageCache.putIfAbsent('$color/$index/$count', () {
        final rgb = color.split(' ').take(3).map((c) => (double.parse(c) * 255).round()).toList();
        const w = 192, h = 108;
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
        final barEnd = ((index + 1) / count * w).round();
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final inBar = y < 12 && x < barEnd;
            final shade = inBar ? 1.0 : 0.35 + 0.4 * (y / h);
            final o = 54 + y * rowSize + x * 3;
            data
              ..setUint8(o, inBar ? 255 : (rgb[2] * shade).round())
              ..setUint8(o + 1, inBar ? 255 : (rgb[1] * shade).round())
              ..setUint8(o + 2, inBar ? 255 : (rgb[0] * shade).round());
          }
        }
        return base64.encode(data.buffer.asUint8List());
      });
}
