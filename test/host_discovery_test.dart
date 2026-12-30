import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:presenter_remote_plus/core/cache/cache_store.dart';
import 'package:presenter_remote_plus/core/network/host_discovery.dart';
import 'package:presenter_remote_plus/core/protocol/protocol.dart';
import 'package:presenter_remote_plus/main.dart';
import 'package:presenter_remote_plus/ui/screens/settings_screen.dart';

import '../tool/mock_api_server.dart';
import '../tool/mock_pro6_server.dart';

class FakeBonjour implements BonjourBrowser {
  FakeBonjour(this.services);
  final List<DiscoveredHost> services;
  bool stopped = false;

  @override
  Future<void> start(
    ProtocolVersion version, {
    required void Function(DiscoveredHost) onFound,
    required void Function(DiscoveredHost) onLost,
  }) async {
    services.forEach(onFound);
  }

  @override
  Future<void> stop() async => stopped = true;
}

DiscoveredHost bonjourHost(String name, String address, int port) => DiscoveredHost(
      name: name,
      address: address,
      port: port,
      version: ProtocolVersion.pro6,
      source: DiscoverySource.bonjour,
    );

void main() {
  group('probe', () {
    late MockPro6Host pro6;
    late MockApiHost api;
    late int pro6Port, apiPort;

    setUp(() async {
      pro6 = MockPro6Host();
      pro6Port = await pro6.start(port: 0);
      api = MockApiHost(name: 'Booth Mac');
      apiPort = await api.start(port: 0);
    });
    tearDown(() async {
      await pro6.stop();
      await api.stop();
    });

    test('identifies a Pro6 remote endpoint', () async {
      final r = await HostDiscovery.probe('127.0.0.1', pro6Port);
      expect(r?.version, ProtocolVersion.pro6);
      expect(r?.name, isNull);
    });

    test('identifies a ProPresenter 17/18 API host and its name', () async {
      final r = await HostDiscovery.probe('127.0.0.1', apiPort);
      expect(r?.version, ProtocolVersion.api);
      expect(r?.name, 'Booth Mac');
      expect(api.requests, ['GET /version'], reason: 'the probe never does more than ask the version');
    });

    test('reads chunked and plain HTTP bodies', () {
      const chunked = 'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n'
          '5\r\n{"a":\r\n3\r\n12}\r\n0\r\n\r\n';
      expect(HostDiscovery.httpBody(chunked), '{"a":12}');
      expect(HostDiscovery.httpBody('HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}'), '{}');
      expect(HostDiscovery.httpBody('HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nzz\r\n'), isNull);
    });

    test('rejects a closed port', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final closed = s.port;
      await s.close();
      expect(await HostDiscovery.probe('127.0.0.1', closed), isNull);
    });

    test('rejects an ordinary web server on the port', () async {
      final http = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      http.listen((r) {
        r.response.headers.contentType = ContentType.json;
        r.response
          ..write(r.uri.path == '/version' ? '{"status":"fine"}' : 'nope')
          ..close();
      });
      addTearDown(() => http.close(force: true));
      expect(await HostDiscovery.probe('127.0.0.1', http.port), isNull);
    });

    test('gives up on a server that never answers', () async {
      final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      silent.listen((_) {});
      addTearDown(silent.close);
      final watch = Stopwatch()..start();
      expect(await HostDiscovery.probe('127.0.0.1', silent.port, timeout: const Duration(milliseconds: 300)), isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });

  group('discovery', () {
    late MockPro6Host mock;
    late MockApiHost api;
    late int port, apiPort;

    setUp(() async {
      mock = MockPro6Host();
      port = await mock.start(port: 0);
      api = MockApiHost(name: 'Booth Mac');
      apiPort = await api.start(port: 0);
    });
    tearDown(() async {
      await mock.stop();
      await api.stop();
    });

    test('scan finds hosts of both versions on all searched ports', () async {
      final d = HostDiscovery(
        bonjour: () => FakeBonjour(const []),
        scanCandidates: () async => ['127.0.0.1', '192.0.2.1'], // second is unroutable
        scanPorts: [port, apiPort],
      );
      addTearDown(d.dispose);
      await d.start();
      expect(d.hosts.value.map((h) => '${h.name} ${h.key} ${h.version.name}'),
          ['Booth Mac 127.0.0.1:$apiPort api', '127.0.0.1 127.0.0.1:$port pro6']);
      expect(d.hosts.value.first.hasName, isTrue, reason: 'named by /version');
      expect(d.scanning.value, isFalse);
    });

    test('searchable ports are added to the default ports', () {
      expect(HostDiscovery(extraPorts: [8080]).scanPorts, [60152, 50001, 8080]);
      expect(HostDiscovery(extraPorts: [50001]).scanPorts, [60152, 50001], reason: 'no duplicates');
    });

    test('Bonjour names win over a scan hit, and named hosts sort first', () async {
      final d = HostDiscovery(
        bonjour: () => FakeBonjour([
          bonjourHost('Lobby', '127.0.0.1', port),
          bonjourHost('Atrium', '10.1.1.9', 51000),
        ]),
        scanCandidates: () async => ['127.0.0.1'],
        scanPorts: [port],
      );
      addTearDown(d.dispose);
      await d.start();
      expect(d.hosts.value.map((h) => '${h.name} ${h.key}'), ['Atrium 10.1.1.9:51000', 'Lobby 127.0.0.1:$port']);
    });

    test('refresh drops hosts that went away', () async {
      final d = HostDiscovery(
        bonjour: () => FakeBonjour(const []),
        scanCandidates: () async => ['127.0.0.1'],
        scanPorts: [port],
      );
      addTearDown(d.dispose);
      await d.start();
      expect(d.hosts.value, hasLength(1));
      await mock.stop();
      await d.refresh();
      expect(d.hosts.value, isEmpty);
    });
  });

  test('a failing Bonjour browser does not stop the scan', () async {
    var scanned = false;
    final d = HostDiscovery(
      bonjour: () => throw UnsupportedError('no NSD'),
      scanCandidates: () async {
        scanned = true;
        return const [];
      },
    );
    addTearDown(d.dispose);
    await d.start();
    expect(scanned, isTrue);
  });

  group('hosts screen', () {
    late Directory dir;
    late CacheStore cache;

    setUp(() => dir = Directory.systemTemp.createTempSync('pp_discovery_test'));
    tearDown(() async {
      await Hive.close();
      dir.deleteSync(recursive: true);
    });

    testWidgets('found host only needs a password', (tester) async {
      await tester.runAsync(() async => cache = await CacheStore.open(directory: dir.path));
      await tester.pumpWidget(RemotePlusApp(
        cache: cache,
        discoveryFactory: () => HostDiscovery(
          bonjour: () => FakeBonjour([bonjourHost('Booth Mac', '10.1.1.5', 60152)]),
          scanCandidates: () async => const [],
        ),
      ));
      await tester.pump();
      await tester.pump();

      expect(find.text('Found on this network'), findsOneWidget);
      await tester.tap(find.text('Booth Mac'));
      await tester.pumpAndSettle();

      await tester.enterText(find.widgetWithText(TextField, 'Remote controller password'), 'secret');
      await tester.tap(find.text('More options'));
      await tester.pumpAndSettle();

      // The editor opens prefilled; saving keeps the discovered details.
      expect(find.widgetWithText(TextFormField, '10.1.1.5'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, '60152'), findsOneWidget);
      await tester.runAsync(() async {
        await tester.tap(find.text('Save'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();

      final saved = cache.hosts().single;
      expect((saved.name, saved.address, saved.port, saved.password), ('Booth Mac', '10.1.1.5', 60152, 'secret'));
      // Once saved it is listed as a host, not as a found one.
      expect(find.text('Booth Mac'), findsOneWidget);
      expect(find.text('No new hosts found'), findsOneWidget);
      // …marked as present, so the operator knows the phone is on its network.
      expect(find.text('On this network'), findsOneWidget);
    });

    testWidgets('host editor follows the chosen version', (tester) async {
      await tester.runAsync(() async => cache = await CacheStore.open(directory: dir.path));
      await tester.pumpWidget(RemotePlusApp(
        cache: cache,
        discoveryFactory: () => HostDiscovery(
          bonjour: () => FakeBonjour(const []),
          scanCandidates: () async => const [],
        ),
      ));
      await tester.pump();

      await tester.tap(find.text('Add manually'));
      await tester.pumpAndSettle();
      // New hosts default to the HTTP API version, its port, and no password.
      expect(find.text('ProPresenter 17–18'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, '50001'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Remote controller password'), findsNothing);

      // Switching to Pro6 follows its default port and asks for a password.
      await tester.tap(find.text('ProPresenter 17–18'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ProPresenter 6').last);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextFormField, '60152'), findsOneWidget);
      expect(find.widgetWithText(TextFormField, 'Remote controller password'), findsOneWidget);

      // A typed-in port is kept when switching back.
      await tester.enterText(find.widgetWithText(TextFormField, '60152'), '1234');
      await tester.tap(find.text('ProPresenter 6'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('ProPresenter 17–18').last);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextFormField, '1234'), findsOneWidget);
    });

    testWidgets('quick add for an API host skips the password', (tester) async {
      await tester.runAsync(() async => cache = await CacheStore.open(directory: dir.path));
      await tester.pumpWidget(RemotePlusApp(
        cache: cache,
        discoveryFactory: () => HostDiscovery(
          bonjour: () => FakeBonjour([
            const DiscoveredHost(
              name: 'Booth Mac',
              address: '10.1.1.7',
              port: 50001,
              version: ProtocolVersion.api,
              source: DiscoverySource.scan,
            ),
          ]),
          scanCandidates: () async => const [],
        ),
      ));
      await tester.pump();
      await tester.pump();

      await tester.tap(find.text('Booth Mac'));
      await tester.pumpAndSettle();
      final sheet = find.byType(BottomSheet);
      expect(find.descendant(of: sheet, matching: find.text('10.1.1.7:50001 · ProPresenter 17–18')), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Remote controller password'), findsNothing);
      expect(find.widgetWithText(TextField, 'Booth Mac'), findsOneWidget, reason: 'name prefilled');

      await tester.tap(find.text('More options'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Save'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      final saved = cache.hosts().single;
      expect((saved.name, saved.port, saved.version), ('Booth Mac', 50001, ProtocolVersion.api));
    });

    testWidgets('searchable ports can be added and removed', (tester) async {
      await tester.runAsync(() async => cache = await CacheStore.open(directory: dir.path));
      await tester.pumpWidget(MaterialApp(home: SettingsScreen(cache: cache)));
      await tester.scrollUntilVisible(find.text('Searchable ports'), 200, scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();

      Future<void> add(String port) async {
        await tester.enterText(find.widgetWithText(TextField, 'Add a port'), port);
        await tester.runAsync(() async {
          await tester.tap(find.widgetWithText(FilledButton, 'Add'));
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();
      }

      await add('8080');
      await add('1025');
      expect(cache.settings.value.scanPorts, [1025, 8080]);

      await add('50001');
      expect(find.textContaining('already searched'), findsOneWidget);
      await add('70000');
      expect(find.text('Enter a port between 1 and 65535'), findsOneWidget);
      expect(cache.settings.value.scanPorts, [1025, 8080]);

      await tester.runAsync(() async {
        await tester.tap(find.byTooltip('Remove port 8080'));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(cache.settings.value.scanPorts, [1025]);
    });
  });
}
