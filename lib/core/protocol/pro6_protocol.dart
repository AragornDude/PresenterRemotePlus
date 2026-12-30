import 'dart:convert';
import 'dart:typed_data';

import '../models/library_item.dart';
import '../models/playlist.dart';
import '../models/presentation.dart';
import '../util/hash.dart';
import 'protocol.dart';

/// ProPresenter 6 legacy remote protocol (`ws://host:port/remote`).
///
/// Decoding is deliberately lenient: Pro6 is inconsistent about sending
/// numbers as strings, booleans as 0/1, and which keys appear in which
/// response, so every field is read defensively.
///
/// Later versions can extend this class and override only what differs.
class Pro6Protocol implements ProtocolAdapter {
  const Pro6Protocol();

  @override
  ProtocolVersion get version => ProtocolVersion.pro6;

  @override
  String get endpointPath => '/remote';

  /// Value sent as `protocol` in the `authenticate` payload.
  String get protocolCode => '600';

  @override
  bool supports(RemoteCommand command) => switch (command) {
        Clear(:final target) => clearAction(target) != null,
        // Not available over the Pro6 remote protocol.
        TriggerPlaylistItem() || RequestMessages() || ShowMessage() || HideMessage() || RequestPlaylistItemThumbnail() => false,
        _ => true,
      };

  @override
  Map<String, Object?> encode(RemoteCommand command) => switch (command) {
        Authenticate(:final password) => {
            'action': 'authenticate',
            'protocol': protocolCode,
            'password': password,
          },
        RequestLibrary() => {'action': 'libraryRequest'},
        RequestPlaylists() => {'action': 'playlistRequestAll'},
        RequestPresentation(:final path, :final thumbnailQuality) => {
            'action': 'presentationRequest',
            'presentationPath': path,
            'presentationSlideQuality': thumbnailQuality,
          },
        RequestCurrentPresentation(:final thumbnailQuality) => {
            'action': 'presentationCurrent',
            'presentationSlideQuality': thumbnailQuality,
          },
        RequestSlideIndex() => {'action': 'presentationSlideIndex'},
        TriggerSlide(:final path, :final index) => {
            'action': 'presentationTriggerIndex',
            'slideIndex': '$index',
            'presentationPath': path,
          },
        TriggerNext() => {'action': 'presentationTriggerNext'},
        TriggerPrevious() => {'action': 'presentationTriggerPrevious'},
        Clear(:final target) => {
            'action': clearAction(target) ?? (throw UnsupportedError('Pro6 cannot clear ${target.name}')),
          },
        ShowStageMessage(:final text) => {
            'action': 'stageDisplaySendMessage',
            'stageDisplayMessage': text,
          },
        HideStageMessage() => {'action': 'stageDisplayHideMessage'},
        TriggerPlaylistItem() ||
        RequestMessages() ||
        ShowMessage() ||
        HideMessage() ||
        RequestPlaylistItemThumbnail() =>
          throw UnsupportedError('Pro6 has no ${command.runtimeType}'),
      };

  /// Pro6 action for [target], or null if Pro6 has no such clear.
  String? clearAction(ClearTarget target) => switch (target) {
        ClearTarget.all => 'clearAll',
        ClearTarget.slide => 'clearText',
        ClearTarget.background => 'clearVideo',
        ClearTarget.props => 'clearProps',
        ClearTarget.audio => 'clearAudio',
        ClearTarget.telestrator => 'clearTelestrator',
        ClearTarget.toLogo => 'clearToLogo',
        ClearTarget.messages || ClearTarget.announcements || ClearTarget.videoInput => null,
      };

  @override
  HostEvent decode(Map<String, dynamic> json) {
    final action = str(json['action']);
    switch (action) {
      case 'authenticate':
        final error = str(json['error']);
        final major = json['majorVersion'];
        final minor = json['minorVersion'];
        return AuthResult(
          authenticated: asInt(json['authenticated']) == 1,
          // Older builds omit `controller`; assume control was granted.
          canControl: json['controller'] == null ||
              asInt(json['controller']) == 1,
          error: error.isEmpty ? null : error,
          hostVersion: major == null ? null : '$major.${minor ?? 0}',
        );
      case 'libraryRequest':
        return LibraryReceived([
          for (final p in list(json['library']))
            if (p is String && p.isNotEmpty) libraryEntryFromPath(p),
        ]);
      case 'playlistRequestAll':
        return PlaylistsReceived([
          for (final p in list(json['playlistAll']))
            if (p is Map) _playlist(p),
        ]);
      case 'presentationCurrent' || 'presentationRequest':
        return _presentation(json);
      case 'presentationSlideIndex':
        return SlideIndexReceived(asInt(json['slideIndex']) ?? -1);
      case 'presentationTriggerIndex':
        final path = str(json['presentationPath']);
        return SlideTriggered(
          index: asInt(json['slideIndex']) ?? -1,
          path: path.isEmpty ? null : path,
        );
      default:
        return UnhandledEvent(action);
    }
  }

  PlaylistNode _playlist(Map<dynamic, dynamic> m) {
    final isGroup = str(m['playlistType']) == 'playlistTypeGroup';
    final entries = list(m['playlist']);
    return PlaylistNode(
      name: str(m['playlistName']),
      location: str(m['playlistLocation']),
      isGroup: isGroup,
      children: isGroup
          ? [for (final c in entries) if (c is Map) _playlist(c)]
          : const [],
      items: isGroup
          ? const []
          : [for (final i in entries) if (i is Map) _playlistItem(i)],
    );
  }

  PlaylistItem _playlistItem(Map<dynamic, dynamic> m) => PlaylistItem(
        name: str(m['playlistItemName']),
        location: str(m['playlistItemLocation']),
        kind: switch (str(m['playlistItemType'])) {
          'playlistItemTypePresentation' => PlaylistItemKind.presentation,
          'playlistItemTypeHeader' => PlaylistItemKind.header,
          'playlistItemTypeVideo' ||
          'playlistItemTypeAudio' ||
          'playlistItemTypeImage' =>
            PlaylistItemKind.media,
          _ => PlaylistItemKind.other,
        },
      );

  PresentationReceived _presentation(Map<String, dynamic> json) {
    final p = json['presentation'] is Map
        ? json['presentation'] as Map
        : json as Map<dynamic, dynamic>;
    final slides = <Slide>[];
    var running = 0;
    for (final g in list(p['presentationSlideGroups'])) {
      if (g is! Map) continue;
      final groupName = str(g['groupName']);
      final groupColor = color(g['groupColor']);
      for (final s in list(g['groupSlides'])) {
        if (s is! Map) continue;
        final encoded = str(s['slideImage']);
        final image = encoded.isEmpty ? null : decodeImage(encoded);
        slides.add(Slide(
          index: asInt(s['slideIndex']) ?? running,
          label: str(s['slideLabel']),
          text: str(s['slideText']),
          notes: str(s['slideNotes']),
          enabled: asBool(s['slideEnabled'], fallback: true),
          color: color(s['slideColor']),
          groupName: groupName,
          groupColor: groupColor,
          imageHash: image == null ? 0 : storableHash(encoded),
          image: image,
        ));
        running++;
      }
    }
    final path = str(p['presentationPath'] ?? json['presentationPath']);
    final live = str(
        p['presentationCurrentLocation'] ?? json['presentationCurrentLocation']);
    return PresentationReceived(
      Presentation(path: path, name: str(p['presentationName']), slides: slides),
      livePath: live.isEmpty ? null : live,
    );
  }

  // ---- Lenient field readers ------------------------------------------------

  static String str(Object? v) => v == null ? '' : '$v';

  static List<Object?> list(Object? v) => v is List ? v : const [];

  static int? asInt(Object? v) => switch (v) {
        int i => i,
        num n => n.toInt(),
        String s => int.tryParse(s.trim()),
        bool b => b ? 1 : 0,
        _ => null,
      };

  static bool asBool(Object? v, {required bool fallback}) => switch (v) {
        bool b => b,
        num n => n != 0,
        String s => s == '1' || s.toLowerCase() == 'true',
        _ => fallback,
      };

  /// Parses Pro6's `"r g b a"` (0..1 floats) into ARGB.
  static int? color(Object? v) {
    final parts = str(v).trim().split(RegExp(r'\s+'));
    if (parts.length < 3) return null;
    final c = parts.map(double.tryParse).toList();
    if (c.take(3).any((x) => x == null)) return null;
    int ch(double? x) => ((x ?? 1).clamp(0.0, 1.0) * 255).round();
    final a = c.length > 3 ? ch(c[3]) : 255;
    if (a == 0) return null;
    return (a << 24) | (ch(c[0]) << 16) | (ch(c[1]) << 8) | ch(c[2]);
  }

  static Uint8List? decodeImage(String encoded) {
    var data = encoded;
    final comma = data.indexOf(',');
    if (data.startsWith('data:') && comma != -1) {
      data = data.substring(comma + 1);
    }
    try {
      return base64.decode(data);
    } on FormatException {
      try {
        return base64.decode(base64.normalize(data.replaceAll(RegExp(r'\s'), '')));
      } on FormatException {
        return null;
      }
    }
  }
}
