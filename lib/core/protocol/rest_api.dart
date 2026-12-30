// ProPresenter HTTP API (`/v1/...`) decoding, written against the 17.1 API
// documentation and compatible through 18.x.
//
// Everything here is pure and isolate-safe: the connection runs these on the
// parser isolate via ParserWorker.run, so JSON parsing never touches the UI
// thread. Decoding is lenient where the documentation and real hosts are
// known to differ (e.g. responses wrapped in a `presentation` object or not).
import 'dart:convert';

import '../models/host_message.dart';
import '../models/playlist.dart';
import '../models/presentation.dart';
import '../util/hash.dart';
import 'events.dart';

/// `GET /version` response.
typedef ApiHostInfo = ({String name, String apiVersion, String platform});

/// A library as listed by `GET /v1/libraries`.
typedef ApiLibrary = ({String uuid, String name, int index});

abstract final class RestApi {
  /// Layers accepted by `GET /v1/clear/layer/{layer}`.
  static const clearLayers = ['audio', 'props', 'messages', 'announcements', 'slide', 'media', 'video_input'];

  /// Returns null unless [body] looks like a ProPresenter `/version` reply.
  static ApiHostInfo? decodeVersion(String body) {
    final json = _object(body);
    if (json == null) return null;
    final api = _str(json['api_version']);
    final name = _str(json['name']);
    final description = _str(json['host_description']);
    if (api.isEmpty && name.isEmpty && description.isEmpty) return null;
    return (
      name: name.isNotEmpty ? name : description,
      apiVersion: api,
      platform: _str(json['platform']),
    );
  }

  static List<ApiLibrary> decodeLibraries(String body) => [
        for (final l in _list(jsonDecode(body)))
          if (_anyId(l) case final id?) (uuid: id.uuid, name: id.name, index: id.index),
      ];

  /// [decodeLibrary] taking one argument, for ParserWorker.run.
  static List<LibraryEntry> decodeLibraryOf((String body, String folder) a) => decodeLibrary(a.$1, folder: a.$2);

  /// `GET /v1/library/{id}`: `{update_type, items: [{uuid, name, index}]}`.
  static List<LibraryEntry> decodeLibrary(String body, {required String folder}) {
    final json = jsonDecode(body);
    final items = json is Map ? _list(json['items']) : _list(json);
    return [
      for (final item in items)
        if (_anyId(item) case final id?)
          LibraryEntry(id: id.uuid, name: id.name, folder: folder),
    ];
  }

  /// `GET /v1/playlists`: the playlist/folder tree, without items.
  static List<PlaylistNode> decodePlaylistTree(String body) => _playlistNodes(_list(jsonDecode(body)));

  static List<PlaylistNode> _playlistNodes(List<Object?> raw) => [
        for (final node in raw)
          if (node is Map)
            if (_id(node) case final id?)
              PlaylistNode(
                name: id.name,
                location: id.uuid,
                isGroup: _str(node['type']) == 'group',
                children: _playlistNodes(_list(node['playlists'])),
              ),
      ];

  /// `GET /v1/playlist/{id}`: `{id, items: [...]}`. Presentation items point
  /// at their presentation's UUID so they can be opened and triggered.
  static List<PlaylistItem> decodePlaylistItems(String body) {
    final json = jsonDecode(body);
    final items = json is Map ? _list(json['items']) : _list(json);
    return [
      for (final item in items)
        if (item is Map && item['is_hidden'] != true)
          if (_id(item) case final id?) _playlistItem(item, id),
    ];
  }

  static PlaylistItem _playlistItem(Map<dynamic, dynamic> item, _Id id) {
    final type = _str(item['type']);
    final info = item['presentation_info'];
    final presentationUuid = info is Map ? _str(info['presentation_uuid']) : '';
    return PlaylistItem(
      name: id.name,
      index: id.index,
      location: type == 'presentation' && presentationUuid.isNotEmpty ? presentationUuid : id.uuid,
      kind: switch (type) {
        'presentation' => PlaylistItemKind.presentation,
        'header' => PlaylistItemKind.header,
        'media' || 'audio' || 'livevideo' => PlaylistItemKind.media,
        _ => PlaylistItemKind.other,
      },
    );
  }

  /// `GET /v1/messages`.
  static List<HostMessage> decodeMessages(String body) => [
        for (final m in _list(jsonDecode(body)))
          if (m is Map)
            if (_id(m) case final id?)
              HostMessage(
                id: id.uuid,
                name: id.name,
                template: _str(m['message']),
                tokens: [
                  for (final t in _list(m['tokens']))
                    if (t is Map)
                      MessageToken(
                        name: _str(t['name']),
                        isText: t['text'] is Map || (t['timer'] == null && t['clock'] == null),
                        text: t['text'] is Map ? _str((t['text'] as Map)['text']) : '',
                        rawJson: jsonEncode(t),
                      ),
                ],
              ),
      ];

  /// Body for `POST /v1/message/{id}/trigger`: every token, with text tokens
  /// set from [values] and timer/clock tokens passed back as the host gave them.
  static String messageTriggerBody(HostMessage message, Map<String, String> values) => jsonEncode([
        for (final t in message.tokens)
          t.isText
              ? {
                  'name': t.name,
                  'text': {'text': values[t.name] ?? t.text},
                }
              : jsonDecode(t.rawJson),
      ]);

  /// `GET /v1/presentation/{uuid}` or `/v1/presentation/active`. Returns null
  /// when there is no presentation (e.g. nothing active).
  static Presentation? decodePresentation(String body) {
    var json = _object(body);
    if (json == null) return null;
    final wrapped = json['presentation'];
    if (wrapped is Map<String, dynamic>) json = wrapped;
    if (json.containsKey('presentation') && wrapped == null) return null;
    final id = _id(json);
    if (id == null) return null;

    final slides = <Slide>[];
    for (final group in _list(json['groups'])) {
      if (group is! Map) continue;
      final groupName = _str(group['name']);
      final groupColor = colorToArgb(group['color']);
      for (final s in _list(group['slides'])) {
        if (s is! Map) continue;
        slides.add(Slide(
          index: slides.length, // cue index, in arrangement order
          label: _str(s['label']),
          text: _str(s['text']),
          notes: _str(s['notes']),
          enabled: s['enabled'] != false,
          color: colorToArgb(s['color']),
          groupName: groupName,
          groupColor: groupColor,
        ));
      }
    }
    return Presentation(path: id.uuid, name: id.name, slides: slides);
  }

  /// `GET /v1/presentation/slide_index` (also each chunk of its stream).
  /// The documentation names the field `presentation`; hosts have been seen
  /// sending `presentation_index`, so both are accepted.
  static HostEvent decodeSlideIndex(String body) {
    final json = _object(body);
    if (json == null) return const ParseFailure('slide_index: not a JSON object');
    final raw = json['presentation_index'] ?? json['presentation'];
    if (raw is! Map) return const SlideIndexReceived(-1);
    final index = _int(raw['index']) ?? -1;
    final id = raw['presentation_id'];
    final uuid = id is Map ? _str(id['uuid']) : '';
    if (uuid.isEmpty) return SlideIndexReceived(index);
    final name = _str((id as Map)['name']);
    return SlideTriggered(index: index, path: uuid, name: name.isEmpty ? null : name);
  }

  /// Hash identifying the thumbnail a slide should have: if a slide's content
  /// and the requested quality are unchanged, its cached image is reused.
  static int thumbnailHash(String presentationUuid, Slide s, int quality) => storableHash(
        [presentationUuid, s.index, quality, s.text, s.label, s.enabled, s.color, s.groupName, s.groupColor].join('\u0000'),
      );

  /// `{red, green, blue, alpha}` (0–1) to ARGB, or null.
  static int? colorToArgb(Object? c) {
    if (c is! Map) return null;
    int ch(Object? v) => ((v is num ? v.toDouble() : 0.0).clamp(0.0, 1.0) * 255).round();
    final alpha = c['alpha'] == null ? 255 : ch(c['alpha']);
    return (alpha << 24) | (ch(c['red']) << 16) | (ch(c['green']) << 8) | ch(c['blue']);
  }

  /// UUID of the playlist ProPresenter has active for the presentation
  /// destination (`GET /v1/playlist/active`), or null.
  static String? decodeActivePresentationPlaylist(String body) {
    final json = _object(body);
    final presentation = json?['presentation'];
    if (presentation is! Map) return null;
    return _anyId(presentation['playlist'])?.uuid;
  }

  /// Whether [bytes] look like an image (JPEG, PNG, BMP, GIF, WebP, TIFF)
  /// rather than an error body.
  static bool looksLikeImage(List<int> bytes) {
    if (bytes.length < 4) return false;
    bool starts(List<int> magic) {
      for (var i = 0; i < magic.length; i++) {
        if (bytes[i] != magic[i]) return false;
      }
      return true;
    }

    return starts(const [0xFF, 0xD8]) ||
        starts(const [0x89, 0x50, 0x4E, 0x47]) ||
        starts(const [0x42, 0x4D]) ||
        starts(const [0x47, 0x49, 0x46]) ||
        starts(const [0x52, 0x49, 0x46, 0x46]) ||
        starts(const [0x49, 0x49, 0x2A, 0x00]) ||
        starts(const [0x4D, 0x4D, 0x00, 0x2A]);
  }

  // ---- helpers ----------------------------------------------------------------

  static Map<String, dynamic>? _object(String body) {
    if (body.trim().isEmpty) return null;
    final json = jsonDecode(body);
    return json is Map<String, dynamic> ? json : null;
  }

  static List<Object?> _list(Object? v) => v is List ? v : const [];

  static String _str(Object? v) => v == null ? '' : '$v';

  static int? _int(Object? v) => v is int ? v : (v is num ? v.toInt() : int.tryParse('$v'));

  /// The documentation is inconsistent about whether a list entry *is* an
  /// id (`{uuid, name, index}`) or *contains* one (`{id: {...}}`); accept both.
  static _Id? _anyId(Object? node) => _id(node) ?? _idFields(node);

  /// Reads the `{uuid, name, index}` id object of [node].
  static _Id? _id(Object? node) => node is Map ? _idFields(node['id']) : null;

  static _Id? _idFields(Object? id) {
    if (id is! Map) return null;
    final uuid = _str(id['uuid']);
    if (uuid.isEmpty) return null;
    return (uuid: uuid, name: _str(id['name']), index: _int(id['index']) ?? 0);
  }
}

typedef _Id = ({String uuid, String name, int index});

/// Splits a byte-chunked stream of concatenated JSON objects (with or without
/// separators between them) into one string per object.
class JsonObjectSplitter {
  final _buf = StringBuffer();
  int _depth = 0;
  bool _inString = false;
  bool _escaped = false;

  List<String> add(String text) {
    final out = <String>[];
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (_depth == 0) {
        if (c != '{') continue; // separators/whitespace between objects
        _buf.clear();
      }
      _buf.write(c);
      if (_inString) {
        if (_escaped) {
          _escaped = false;
        } else if (c == r'\') {
          _escaped = true;
        } else if (c == '"') {
          _inString = false;
        }
      } else if (c == '"') {
        _inString = true;
      } else if (c == '{') {
        _depth++;
      } else if (c == '}') {
        if (--_depth == 0) out.add(_buf.toString());
      }
    }
    return out;
  }
}
