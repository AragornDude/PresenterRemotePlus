import 'dart:typed_data';

/// A single slide, independent of ProPresenter version.
///
/// [image] is only populated on freshly parsed host payloads. Cached copies
/// never carry image bytes (thumbnails live in their own lazy Hive box); they
/// carry [imageHash] instead so changes can be detected without the bytes.
class Slide {
  const Slide({
    required this.index,
    this.label = '',
    this.text = '',
    this.notes = '',
    this.enabled = true,
    this.color,
    this.groupName = '',
    this.groupColor,
    this.imageHash = 0,
    this.image,
  });

  /// Index used by the host to trigger this slide (global across groups).
  final int index;
  final String label;
  final String text;
  final String notes;
  final bool enabled;

  /// ARGB colour, or null when the host reported none.
  final int? color;
  final String groupName;
  final int? groupColor;

  /// Hash of the host's encoded thumbnail. 0 means "no thumbnail known".
  final int imageHash;
  final Uint8List? image;

  bool get hasFreshImage => image != null && image!.isNotEmpty;

  /// Copy without image bytes, carrying [hash] as the resolved thumbnail hash.
  Slide withoutImage(int hash) => Slide(
        index: index,
        label: label,
        text: text,
        notes: notes,
        enabled: enabled,
        color: color,
        groupName: groupName,
        groupColor: groupColor,
        imageHash: hash,
      );

  /// Content equality ignoring the (transient) image bytes.
  bool sameContentAs(Slide other) =>
      index == other.index &&
      label == other.label &&
      text == other.text &&
      notes == other.notes &&
      enabled == other.enabled &&
      color == other.color &&
      groupName == other.groupName &&
      groupColor == other.groupColor &&
      imageHash == other.imageHash;

  Map<String, Object?> toCacheMap() => {
        'i': index,
        'l': label,
        't': text,
        'n': notes,
        'e': enabled,
        'c': color,
        'g': groupName,
        'gc': groupColor,
        'h': imageHash,
      };

  factory Slide.fromCacheMap(Map<dynamic, dynamic> m) => Slide(
        index: m['i'] as int,
        label: m['l'] as String? ?? '',
        text: m['t'] as String? ?? '',
        notes: m['n'] as String? ?? '',
        enabled: m['e'] as bool? ?? true,
        color: m['c'] as int?,
        groupName: m['g'] as String? ?? '',
        groupColor: m['gc'] as int?,
        imageHash: m['h'] as int? ?? 0,
      );
}

class Presentation {
  const Presentation({
    required this.path,
    required this.name,
    required this.slides,
  });

  /// Host-side identifier used to request and trigger this presentation.
  /// For Pro6 this is either a library file path or a playlist location
  /// such as `0:3`.
  final String path;
  final String name;
  final List<Slide> slides;

  Presentation copyWith({String? path, String? name, List<Slide>? slides}) =>
      Presentation(
        path: path ?? this.path,
        name: name ?? this.name,
        slides: slides ?? this.slides,
      );

  Map<String, Object?> toCacheMap() => {
        'p': path,
        'n': name,
        's': [for (final s in slides) s.toCacheMap()],
      };

  factory Presentation.fromCacheMap(Map<dynamic, dynamic> m) => Presentation(
        path: m['p'] as String? ?? '',
        name: m['n'] as String? ?? '',
        slides: [
          for (final s in (m['s'] as List? ?? const []))
            Slide.fromCacheMap(s as Map),
        ],
      );
}
