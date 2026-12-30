enum PlaylistItemKind { presentation, header, media, other }

class PlaylistItem {
  const PlaylistItem({
    required this.name,
    required this.location,
    required this.kind,
    this.index,
  });

  final String name;

  /// Host-side location (e.g. `0:3` on Pro6). Used as the presentation path
  /// when requesting or triggering this item.
  final String location;
  final PlaylistItemKind kind;

  /// The item's position in its playlist as the host counts it (hidden items
  /// included), used to trigger media and other non-presentation items.
  /// Null when the host doesn't report it (Pro6).
  final int? index;

  Map<String, Object?> toMap() =>
      {'name': name, 'location': location, 'kind': kind.name, 'index': index};

  factory PlaylistItem.fromMap(Map<dynamic, dynamic> m) => PlaylistItem(
        name: m['name'] as String? ?? '',
        location: m['location'] as String? ?? '',
        kind: PlaylistItemKind.values.asNameMap()[m['kind']] ??
            PlaylistItemKind.other,
        index: (m['index'] as num?)?.toInt(),
      );
}

/// A playlist, or a group (folder) of playlists.
class PlaylistNode {
  const PlaylistNode({
    required this.name,
    required this.location,
    required this.isGroup,
    this.children = const [],
    this.items = const [],
  });

  final String name;
  final String location;
  final bool isGroup;

  /// Sub-playlists, when [isGroup].
  final List<PlaylistNode> children;

  /// Items, when not [isGroup].
  final List<PlaylistItem> items;

  Map<String, Object?> toMap() => {
        'name': name,
        'location': location,
        'isGroup': isGroup,
        'children': [for (final c in children) c.toMap()],
        'items': [for (final i in items) i.toMap()],
      };

  factory PlaylistNode.fromMap(Map<dynamic, dynamic> m) => PlaylistNode(
        name: m['name'] as String? ?? '',
        location: m['location'] as String? ?? '',
        isGroup: m['isGroup'] as bool? ?? false,
        children: [
          for (final c in (m['children'] as List? ?? const []))
            PlaylistNode.fromMap(c as Map),
        ],
        items: [
          for (final i in (m['items'] as List? ?? const []))
            PlaylistItem.fromMap(i as Map),
        ],
      );

  /// Depth-first search for an item at [location].
  PlaylistItem? findItem(String location) {
    for (final item in items) {
      if (item.location == location) return item;
    }
    for (final child in children) {
      final found = child.findItem(location);
      if (found != null) return found;
    }
    return null;
  }
}
