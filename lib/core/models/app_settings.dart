/// User-tunable behaviour. Intervals trade freshness (important when several
/// operators share a host) against network and host load.
class AppSettings {
  const AppSettings({
    this.thumbnailQuality = 200,
    this.pollSeconds = 2,
    this.contentRefreshSeconds = 20,
    this.listRefreshSeconds = 60,
    this.gridColumns = 3,
    this.scanPorts = const [],
    this.lockZoom = false,
  });

  /// Sent to the host as `presentationSlideQuality`. 0 requests no images.
  final int thumbnailQuality;

  /// How often the live slide index is polled.
  final int pollSeconds;

  /// How often an open presentation is re-synced with the host.
  final int contentRefreshSeconds;

  /// How often the library and playlists are re-synced.
  final int listRefreshSeconds;

  /// Slides side by side in a presentation; pinch to change.
  final int gridColumns;
  static const minGridColumns = 1;
  static const maxGridColumns = 4;

  /// Extra ports the network search probes, on top of each version's
  /// default port (for hosts set to a custom port).
  final List<int> scanPorts;

  /// Turns off pinch-to-zoom on the slide grid (the columns button still works).
  final bool lockZoom;

  AppSettings copyWith({
    int? thumbnailQuality,
    int? pollSeconds,
    int? contentRefreshSeconds,
    int? listRefreshSeconds,
    int? gridColumns,
    List<int>? scanPorts,
    bool? lockZoom,
  }) =>
      AppSettings(
        thumbnailQuality: thumbnailQuality ?? this.thumbnailQuality,
        pollSeconds: pollSeconds ?? this.pollSeconds,
        contentRefreshSeconds:
            contentRefreshSeconds ?? this.contentRefreshSeconds,
        listRefreshSeconds: listRefreshSeconds ?? this.listRefreshSeconds,
        gridColumns: gridColumns ?? this.gridColumns,
        scanPorts: scanPorts ?? this.scanPorts,
        lockZoom: lockZoom ?? this.lockZoom,
      );

  Map<String, Object?> toMap() => {
        'thumbnailQuality': thumbnailQuality,
        'pollSeconds': pollSeconds,
        'contentRefreshSeconds': contentRefreshSeconds,
        'listRefreshSeconds': listRefreshSeconds,
        'gridColumns': gridColumns,
        'scanPorts': scanPorts,
        'lockZoom': lockZoom,
      };

  factory AppSettings.fromMap(Map<dynamic, dynamic>? m) {
    const d = AppSettings();
    if (m == null) return d;
    return AppSettings(
      thumbnailQuality: m['thumbnailQuality'] as int? ?? d.thumbnailQuality,
      pollSeconds: m['pollSeconds'] as int? ?? d.pollSeconds,
      contentRefreshSeconds:
          m['contentRefreshSeconds'] as int? ?? d.contentRefreshSeconds,
      listRefreshSeconds:
          m['listRefreshSeconds'] as int? ?? d.listRefreshSeconds,
      gridColumns: (m['gridColumns'] as int? ?? d.gridColumns).clamp(minGridColumns, maxGridColumns),
      scanPorts: [
        for (final p in (m['scanPorts'] as List?) ?? const [])
          if (p is num) p.toInt(),
      ],
      lockZoom: m['lockZoom'] as bool? ?? d.lockZoom,
    );
  }
}
