import '../protocol/events.dart';

final _separators = RegExp(r'[\\/]');

/// A presentation in the host's library.
class LibraryItem {
  const LibraryItem({required this.path, required this.name, this.folder = ''});

  LibraryItem.fromEntry(LibraryEntry e) : this(path: e.id, name: e.name, folder: e.folder);

  /// Identifier used to open/trigger it (file path on Pro6, UUID on the API).
  final String path;
  final String name;

  /// The library or directory containing it.
  final String folder;

  Map<String, Object?> toMap() => {'id': path, 'name': name, 'folder': folder};

  /// Reads a cached entry. Older caches stored bare Pro6 file paths.
  static LibraryItem? fromCache(Object? raw) => switch (raw) {
        final String path => LibraryItem.fromEntry(libraryEntryFromPath(path)),
        final Map m => LibraryItem(
            path: m['id'] as String? ?? '',
            name: m['name'] as String? ?? '',
            folder: m['folder'] as String? ?? '',
          ),
        _ => null,
      };
}

/// Builds an entry from a Pro6 library file path: the name is the file name
/// without extension, the folder its parent directory.
LibraryEntry libraryEntryFromPath(String path) {
  final parts = path.split(_separators).where((p) => p.isNotEmpty).toList();
  final base = parts.isEmpty ? path : parts.last;
  final dot = base.lastIndexOf('.');
  return LibraryEntry(
    id: path,
    name: dot > 0 ? base.substring(0, dot) : base,
    folder: parts.length >= 2 ? parts[parts.length - 2] : '',
  );
}
