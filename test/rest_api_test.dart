import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:presenter_remote_plus/core/models/playlist.dart';
import 'package:presenter_remote_plus/core/protocol/events.dart';
import 'package:presenter_remote_plus/core/protocol/rest_api.dart';

void main() {
  group('version', () {
    test('reads the machine name', () {
      final info = RestApi.decodeVersion(jsonEncode({
        'name': 'Booth Mac',
        'platform': 'mac',
        'os_version': '14.5',
        'host_description': 'ProPresenter 18.4',
        'api_version': 'v1',
      }));
      expect(info?.name, 'Booth Mac');
      expect(info?.apiVersion, 'v1');
    });

    test('rejects other JSON', () {
      expect(RestApi.decodeVersion('{"status":"ok"}'), isNull);
      expect(RestApi.decodeVersion(''), isNull);
    });
  });

  test('libraries accept both id shapes', () {
    final spec = RestApi.decodeLibraries(jsonEncode([
      {
        'id': {'uuid': 'L1', 'name': 'Default', 'index': 0},
      },
    ]));
    final bare = RestApi.decodeLibraries(jsonEncode([
      {'uuid': 'L1', 'name': 'Default', 'index': 0},
    ]));
    expect(spec.single.name, 'Default');
    expect(bare.single.uuid, 'L1');
  });

  test('library items', () {
    final items = RestApi.decodeLibrary(
      jsonEncode({
        'updateType': 'all',
        'items': [
          {'uuid': 'P1', 'name': 'Amazing Grace', 'index': 0},
          {'uuid': '', 'name': 'broken', 'index': 1},
        ],
      }),
      folder: 'Songs',
    );
    expect(items.map((e) => (e.id, e.name, e.folder)), [('P1', 'Amazing Grace', 'Songs')]);
  });

  test('playlist tree and items', () {
    final tree = RestApi.decodePlaylistTree(jsonEncode([
      {
        'id': {'uuid': 'A', 'name': 'Sunday', 'index': 0},
        'type': 'playlist',
      },
      {
        'id': {'uuid': 'B', 'name': 'Archive', 'index': 1},
        'type': 'group',
        'playlists': [
          {
            'id': {'uuid': 'C', 'name': 'Last Week', 'index': 0},
            'type': 'playlist',
          },
        ],
      },
    ]));
    expect(tree.map((n) => (n.name, n.isGroup)), [('Sunday', false), ('Archive', true)]);
    expect(tree[1].children.single.location, 'C');

    final items = RestApi.decodePlaylistItems(jsonEncode({
      'id': {'uuid': 'A', 'name': 'Sunday', 'index': 0},
      'items': [
        {
          'id': {'uuid': 'I1', 'name': 'Worship', 'index': 0},
          'type': 'header',
        },
        {
          'id': {'uuid': 'I2', 'name': 'Amazing Grace', 'index': 1},
          'type': 'presentation',
          'presentation_info': {'presentation_uuid': 'P1'},
        },
        {
          'id': {'uuid': 'I3', 'name': 'Hidden', 'index': 2},
          'type': 'presentation',
          'is_hidden': true,
        },
        {
          'id': {'uuid': 'I4', 'name': 'Walk-in', 'index': 3},
          'type': 'audio',
        },
        {
          'id': {'uuid': 'I5', 'name': 'TBD', 'index': 4},
          'type': 'placeholder',
        },
      ],
    }));
    expect(items.map((i) => (i.name, i.location, i.kind)), [
      ('Worship', 'I1', PlaylistItemKind.header),
      ('Amazing Grace', 'P1', PlaylistItemKind.presentation),
      ('Walk-in', 'I4', PlaylistItemKind.media),
      ('TBD', 'I5', PlaylistItemKind.other),
    ]);
  });

  group('presentation', () {
    final body = {
      'id': {'uuid': 'P1', 'name': 'Amazing Grace', 'index': 0},
      'groups': [
        {
          'name': 'Verse 1',
          'color': {'red': 1.0, 'green': 0.0, 'blue': 0.0, 'alpha': 1.0},
          'slides': [
            {'enabled': true, 'notes': 'n', 'text': 'Line 1', 'label': '', 'color': null},
            {'enabled': false, 'notes': '', 'text': 'Line 2', 'label': 'Alt'},
          ],
        },
        {
          'name': 'Chorus',
          'color': {'red': 0.0, 'green': 0.0, 'blue': 1.0, 'alpha': 1.0},
          'slides': [
            {'enabled': true, 'notes': '', 'text': 'Chorus', 'label': ''},
          ],
        },
      ],
      'has_timeline': false,
    };

    test('flattens groups into cue indices', () {
      final p = RestApi.decodePresentation(jsonEncode(body))!;
      expect(p.path, 'P1');
      expect(p.name, 'Amazing Grace');
      expect(p.slides.map((s) => (s.index, s.groupName, s.text)),
          [(0, 'Verse 1', 'Line 1'), (1, 'Verse 1', 'Line 2'), (2, 'Chorus', 'Chorus')]);
      expect(p.slides[0].groupColor, 0xffff0000);
      expect(p.slides[1].enabled, isFalse);
      expect(p.slides[1].label, 'Alt');
      expect(p.slides[0].notes, 'n');
    });

    test('accepts the wrapped form and an empty active presentation', () {
      expect(RestApi.decodePresentation(jsonEncode({'presentation': body}))?.slides, hasLength(3));
      expect(RestApi.decodePresentation(jsonEncode({'presentation': null})), isNull);
      expect(RestApi.decodePresentation(''), isNull);
    });
  });

  group('slide index', () {
    test('documented and observed field names', () {
      for (final key in ['presentation', 'presentation_index']) {
        final e = RestApi.decodeSlideIndex(jsonEncode({
          key: {
            'index': 4,
            'presentation_id': {'uuid': 'P1', 'name': 'Amazing Grace', 'index': 0},
          },
        }));
        expect(e, isA<SlideTriggered>(), reason: key);
        e as SlideTriggered;
        expect((e.path, e.index, e.name), ('P1', 4, 'Amazing Grace'));
      }
    });

    test('nothing live', () {
      final e = RestApi.decodeSlideIndex(jsonEncode({'presentation': null}));
      expect((e as SlideIndexReceived).index, -1);
    });
  });

  test('thumbnail hash follows content and quality', () {
    final p = RestApi.decodePresentation(jsonEncode({
      'id': {'uuid': 'P1', 'name': 'x', 'index': 0},
      'groups': [
        {
          'name': 'g',
          'slides': [
            {'text': 'a'},
            {'text': 'b'},
          ],
        },
      ],
    }))!;
    final a = RestApi.thumbnailHash('P1', p.slides[0], 200);
    expect(RestApi.thumbnailHash('P1', p.slides[0], 200), a);
    expect(RestApi.thumbnailHash('P1', p.slides[1], 200), isNot(a));
    expect(RestApi.thumbnailHash('P1', p.slides[0], 400), isNot(a));
    expect(a & ~0xFFFFFFFFFFFFF, 0, reason: 'fits a Hive double');
  });

  test('playlist items keep the host index across hidden items', () {
    final items = RestApi.decodePlaylistItems(jsonEncode({
      'items': [
        {
          'id': {'uuid': 'A', 'name': 'Hidden', 'index': 0},
          'type': 'media',
          'is_hidden': true,
        },
        {
          'id': {'uuid': 'B', 'name': 'Walk-in video', 'index': 1},
          'type': 'media',
        },
      ],
    }));
    expect(items.single.index, 1);
  });

  group('messages', () {
    final body = jsonEncode([
      {
        'id': {'uuid': 'M1', 'name': 'Child pickup', 'index': 0},
        'message': 'Parent of {Number}, please come',
        'tokens': [
          {
            'name': 'Number',
            'text': {'text': '00'},
          },
          {
            'name': 'Clock',
            'clock': {
              'format': {'time': 'short'},
            },
          },
        ],
      },
      {
        'id': {'uuid': 'M2', 'name': 'Parking', 'index': 1},
        'message': 'Lights on',
        'tokens': <Object?>[],
      },
    ]);

    test('decodes templates and tokens', () {
      final list = RestApi.decodeMessages(body);
      expect(list.map((m) => m.name), ['Child pickup', 'Parking']);
      final pickup = list.first;
      expect(pickup.textTokens.map((t) => (t.name, t.text)), [('Number', '00')]);
      expect(pickup.tokens.last.isText, isFalse);
      expect(pickup.preview({'Number': '42'}), 'Parent of 42, please come');
      expect(pickup.preview({}), 'Parent of 00, please come');
    });

    test('trigger body fills text tokens and passes others through', () {
      final pickup = RestApi.decodeMessages(body).first;
      expect(jsonDecode(RestApi.messageTriggerBody(pickup, {'Number': '42'})), [
        {
          'name': 'Number',
          'text': {'text': '42'},
        },
        {
          'name': 'Clock',
          'clock': {
            'format': {'time': 'short'},
          },
        },
      ]);
    });
  });

  test('active playlist and image sniffing', () {
    expect(
        RestApi.decodeActivePresentationPlaylist(jsonEncode({
          'presentation': {
            'playlist': {'uuid': 'A', 'name': 'Sunday', 'index': 0},
            'item': null,
          },
          'announcements': {'playlist': null, 'item': null},
        })),
        'A');
    expect(
        RestApi.decodeActivePresentationPlaylist(jsonEncode({
          'presentation': {
            'playlist': {
              'id': {'uuid': 'B', 'name': 'x', 'index': 0},
            },
          },
        })),
        'B');
    expect(RestApi.decodeActivePresentationPlaylist(jsonEncode({'presentation': {'playlist': null}})), isNull);
    expect(RestApi.looksLikeImage([0xFF, 0xD8, 0xFF, 0xE0]), isTrue);
    expect(RestApi.looksLikeImage([0x89, 0x50, 0x4E, 0x47, 0x0D]), isTrue);
    expect(RestApi.looksLikeImage(utf8.encode('{"error":"not found"}')), isFalse);
  });

  test('JSON object splitter', () {
    final s = JsonObjectSplitter();
    expect(s.add('{"a":1}\r\n\r\n{"b":'), ['{"a":1}']);
    expect(s.add('"x}{"}'), ['{"b":"x}{"}']);
    expect(s.add('{"c":{"d":"\\"}"}}{"e":2}'), ['{"c":{"d":"\\"}"}}', '{"e":2}']);
    expect(s.add('  \n'), isEmpty);
  });
}
