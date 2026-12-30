import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:presenter_remote_plus/core/models/playlist.dart';
import 'package:presenter_remote_plus/core/network/parser_worker.dart';
import 'package:presenter_remote_plus/core/protocol/pro6_protocol.dart';
import 'package:presenter_remote_plus/core/protocol/protocol.dart';

void main() {
  const pro6 = Pro6Protocol();
  final png = base64.encode([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);

  group('encode', () {
    test('authenticate uses protocol 600', () {
      expect(pro6.encode(const Authenticate('pw')),
          {'action': 'authenticate', 'protocol': '600', 'password': 'pw'});
    });

    test('trigger, clear and stage message', () {
      expect(pro6.encode(const TriggerSlide(path: '0:1', index: 3)),
          {'action': 'presentationTriggerIndex', 'slideIndex': '3', 'presentationPath': '0:1'});
      expect(pro6.encode(const Clear(ClearTarget.all)), {'action': 'clearAll'});
      expect(pro6.encode(const Clear(ClearTarget.slide)), {'action': 'clearText'});
      expect(pro6.encode(const ShowStageMessage('hi')),
          {'action': 'stageDisplaySendMessage', 'stageDisplayMessage': 'hi'});
    });
  });

  group('decode', () {
    HostEvent decode(Map<String, Object?> json) => decodeFrame(pro6, jsonEncode(json));

    test('auth success and failure', () {
      final ok = decode({'action': 'authenticate', 'authenticated': 1, 'controller': 1, 'error': ''}) as AuthResult;
      expect(ok.authenticated, isTrue);
      expect(ok.canControl, isTrue);
      final bad = decode({'action': 'authenticate', 'authenticated': 0, 'error': 'Invalid Password'}) as AuthResult;
      expect(bad.authenticated, isFalse);
      expect(bad.error, 'Invalid Password');
    });

    test('presentation with string indices, colours and base64 thumbnails', () {
      final event = decode({
        'action': 'presentationCurrent',
        'presentation': {
          'presentationName': 'Song',
          'presentationCurrentLocation': '0:4',
          'presentationSlideGroups': [
            {
              'groupName': 'Verse',
              'groupColor': '1 0 0 1',
              'groupSlides': [
                {'slideIndex': '0', 'slideText': 'a', 'slideImage': png, 'slideEnabled': true},
                {'slideIndex': '1', 'slideText': 'b', 'slideImage': '', 'slideEnabled': 0},
              ],
            },
          ],
        },
      }) as PresentationReceived;
      final p = event.presentation;
      expect(event.livePath, '0:4');
      expect(p.name, 'Song');
      expect(p.path, isEmpty, reason: 'Pro6 does not echo the requested path');
      expect(p.slides, hasLength(2));
      expect(p.slides[0].image, [0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
      expect(p.slides[0].imageHash, isNot(0));
      expect(p.slides[0].groupColor, 0xffff0000);
      expect(p.slides[1].image, isNull);
      expect(p.slides[1].imageHash, 0);
      expect(p.slides[1].enabled, isFalse);
    });

    test('nested playlists', () {
      final event = decode({
        'action': 'playlistRequestAll',
        'playlistAll': [
          {
            'playlistLocation': '1',
            'playlistType': 'playlistTypeGroup',
            'playlistName': 'Group',
            'playlist': [
              {
                'playlistLocation': '1.0',
                'playlistType': 'playlistTypePlaylist',
                'playlistName': 'Inner',
                'playlist': [
                  {'playlistItemName': 'Song', 'playlistItemLocation': '1.0:0', 'playlistItemType': 'playlistItemTypePresentation'},
                  {'playlistItemName': 'Hdr', 'playlistItemLocation': '1.0:1', 'playlistItemType': 'playlistItemTypeHeader'},
                ],
              },
            ],
          },
        ],
      }) as PlaylistsReceived;
      final group = event.playlists.single;
      expect(group.isGroup, isTrue);
      final inner = group.children.single;
      expect(inner.items.map((i) => i.kind), [PlaylistItemKind.presentation, PlaylistItemKind.header]);
      expect(group.findItem('1.0:0')?.name, 'Song');
    });

    test('trigger broadcast with int index', () {
      final e = decode({'action': 'presentationTriggerIndex', 'slideIndex': 5, 'presentationPath': 'x'}) as SlideTriggered;
      expect(e.index, 5);
      expect(e.path, 'x');
    });

    test('garbage frames become ParseFailure, not exceptions', () {
      expect(decodeFrame(pro6, '{not json'), isA<ParseFailure>());
      expect(decodeFrame(pro6, '[1,2]'), isA<ParseFailure>());
      expect(decode({'action': 'somethingNew'}), isA<UnhandledEvent>());
    });
  });

  test('parser isolate decodes off the main isolate and preserves order', () async {
    final worker = await ParserWorker.spawn(ProtocolVersion.pro6);
    addTearDown(worker.dispose);
    final events = worker.events.take(3).toList();
    worker.parse(jsonEncode({'action': 'presentationSlideIndex', 'slideIndex': '1'}));
    worker.parse(jsonEncode({'action': 'presentationSlideIndex', 'slideIndex': '2'}));
    worker.parse(jsonEncode({'action': 'presentationSlideIndex', 'slideIndex': '3'}));
    expect((await events).map((e) => (e as SlideIndexReceived).index), [1, 2, 3]);
  });
}
