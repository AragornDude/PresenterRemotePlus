// Renders every screen offline from cached data to catch layout errors.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:presenter_remote_plus/ui/widgets/slide_tile.dart';
import 'package:presenter_remote_plus/core/cache/cache_store.dart';
import 'package:presenter_remote_plus/core/models/host_config.dart';
import 'package:presenter_remote_plus/core/models/playlist.dart';
import 'package:presenter_remote_plus/core/models/presentation.dart';
import 'package:presenter_remote_plus/core/network/host_discovery.dart';
import 'package:presenter_remote_plus/core/protocol/protocol.dart';
import 'package:presenter_remote_plus/main.dart';
import 'package:presenter_remote_plus/state/remote_controller.dart';
import 'package:presenter_remote_plus/ui/screens/home_screen.dart';
import 'package:presenter_remote_plus/ui/screens/presentation_screen.dart';
import 'package:presenter_remote_plus/ui/screens/settings_screen.dart';

void main() {
  late Directory dir;
  late CacheStore cache;
  const host = HostConfig(
    id: 'h1',
    name: 'Booth',
    address: '10.0.0.5',
    port: 60152,
    password: 'x',
    version: ProtocolVersion.pro6,
  );

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pp_ui_test');
  });

  tearDown(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });

  // Hive does real file I/O, which can't progress inside testWidgets'
  // fake-async zone, so all cache writes go through runAsync.
  Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
        cache = await CacheStore.open(directory: dir.path);
        await cache.saveHost(host);
        await cache.savePlaylists('h1', const [
          PlaylistNode(name: 'Sunday', location: '0', isGroup: false, items: [
            PlaylistItem(name: 'Worship', location: '0:0', kind: PlaylistItemKind.header),
            PlaylistItem(name: 'Amazing Grace', location: '0:1', kind: PlaylistItemKind.presentation),
          ]),
        ]);
        await cache.merge(
          'h1',
          Presentation(path: '0:1', name: 'Amazing Grace', slides: [
            for (var i = 0; i < 9; i++)
              Slide(
                index: i,
                text: 'Line $i of the song',
                groupName: i < 4 ? 'Verse' : 'Chorus',
                groupColor: 0xff3366ee,
              ),
          ]),
          requestedName: 'Amazing Grace',
        );
      });

  testWidgets('host list and settings render', (tester) async {
    await seed(tester);
    // No real network scan from tests.
    await tester.pumpWidget(RemotePlusApp(
      cache: cache,
      discoveryFactory: () => HostDiscovery(scanCandidates: () async => const []),
    ));
    expect(find.text('Booth'), findsOneWidget);
    expect(find.text('10.0.0.5:60152 · ProPresenter 6'), findsOneWidget);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cached presentation renders instantly while offline', (tester) async {
    await seed(tester);
    // Not started: the remote stays offline, as on a dead network.
    final remote = RemoteController(host: host, cache: cache);
    addTearDown(remote.dispose);

    await tester.pumpWidget(MaterialApp(
      home: PresentationScreen(remote: remote, path: '0:1', title: 'Amazing Grace'),
    ));
    await tester.pump();

    expect(find.text('Amazing Grace'), findsOneWidget);
    expect(find.text('Line 0 of the song'), findsOneWidget);
    expect(find.text('Connecting to 10.0.0.5:60152…'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Offline: control buttons are disabled, not silently swallowing taps.
    final next = tester.widget<FilledButton>(
        find.ancestor(of: find.text('Next'), matching: find.byType(FilledButton)));
    expect(next.onPressed, isNull);

    // Every column setting lays out without overflow.
    for (final columns in [1, 2, 3, 4]) {
      await tester.runAsync(
          () => cache.saveSettings(cache.settings.value.copyWith(gridColumns: columns)));
      await tester.pumpWidget(MaterialApp(
        key: ValueKey(columns),
        home: PresentationScreen(remote: remote, path: '0:1', title: 'Amazing Grace'),
      ));
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$columns columns');
    }
  });

  testWidgets('pinching zooms the slide grid between 1 and 4 columns', (tester) async {
    await seed(tester);
    final remote = RemoteController(host: host, cache: cache);
    addTearDown(remote.dispose);
    // Hive writes can't finish inside the widget test's fake clock.
    final saved = <int>[];
    await tester.pumpWidget(MaterialApp(
      home: PresentationScreen(
          remote: remote, path: '0:1', title: 'Amazing Grace', saveColumns: saved.add),
    ));
    await tester.pump();

    int columns() => _columns(tester);
    Future<void> pinch(double from, double to) => _pinch(tester, from, to);

    expect(columns(), 3);

    await pinch(100, 135); // out: bigger slides
    expect(columns(), 2);
    await pinch(80, 300); // far out: stops at one column
    expect(columns(), 1, reason: 'stops at one column');

    await pinch(300, 40); // far in: stops at four columns
    expect(columns(), 4, reason: 'stops at four columns');
    expect(tester.takeException(), isNull);

    // The fingers of a pinch never trigger a slide.
    expect(find.byType(SnackBar), findsNothing);
    // A plain tap still does (offline here, so it reports "not sent").
    await tester.tap(find.byType(SlideTile).first);
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);

    expect(saved.last, 4, reason: 'remembered');
  });

  testWidgets('lock zoom turns pinching off', (tester) async {
    await seed(tester);
    await tester.runAsync(() => cache.saveSettings(cache.settings.value.copyWith(lockZoom: true)));
    final remote = RemoteController(host: host, cache: cache);
    addTearDown(remote.dispose);
    await tester.pumpWidget(MaterialApp(
      home: PresentationScreen(remote: remote, path: '0:1', title: 'Amazing Grace', saveColumns: (_) {}),
    ));
    await tester.pump();

    await _pinch(tester, 100, 300);
    expect(_columns(tester), 3, reason: 'locked');
    expect(find.byType(SnackBar), findsNothing, reason: 'two fingers still never trigger a slide');

    await tester.tap(find.byTooltip('Columns (or pinch the slides)'));
    await tester.pump();
    expect(_columns(tester), 4, reason: 'the button still works');
  });

  testWidgets('connected screen: settings button and media previews', (tester) async {
    await seed(tester);
    const apiHost = HostConfig(
      id: 'a1',
      name: 'Booth 18',
      address: '127.0.0.1',
      port: 9, // nothing listens: stays offline
      password: '',
      version: ProtocolVersion.api,
    );
    await tester.runAsync(() => cache.savePlaylists('a1', const [
          PlaylistNode(name: 'Sunday', location: 'P', isGroup: false, items: [
            PlaylistItem(name: 'Welcome', location: 'W', kind: PlaylistItemKind.presentation, index: 0),
            PlaylistItem(name: 'Walk-in loop', location: 'M', kind: PlaylistItemKind.media, index: 1),
          ]),
        ]));
    await tester.pumpWidget(MaterialApp(home: HomeScreen(host: apiHost, cache: cache)));
    await tester.pump();

    await tester.tap(find.text('Sunday'));
    await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 2)).catchError((_) => 0);
    expect(find.text('Walk-in loop'), findsOneWidget);
    expect(find.byIcon(Icons.movie_outlined), findsOneWidget, reason: 'preview placeholder until the image loads');
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(SettingsScreen), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Lock zoom'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('Lock zoom'), findsOneWidget);
  });
}

int _columns(WidgetTester tester) =>
    (tester.widget<GridView>(find.byType(GridView)).gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
        .crossAxisCount;

var _pointer = 100;

Future<void> _pinch(WidgetTester tester, double from, double to) async {
  final centre = tester.getCenter(find.byType(GridView));
  final a = await tester.startGesture(centre - Offset(from / 2, 0), pointer: _pointer++);
  final b = await tester.startGesture(centre + Offset(from / 2, 0), pointer: _pointer++);
  for (var step = 1; step <= 10; step++) {
    final span = from + (to - from) * step / 10;
    await a.moveTo(centre - Offset(span / 2, 0));
    await b.moveTo(centre + Offset(span / 2, 0));
    await tester.pump();
  }
  await a.up();
  await b.up();
  await tester.pump(const Duration(milliseconds: 50));
}
