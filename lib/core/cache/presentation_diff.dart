import 'dart:typed_data';

import '../models/presentation.dart';

/// Result of comparing a fresh host payload against the cached copy.
class PresentationDiff {
  const PresentationDiff({
    required this.merged,
    required this.metadataChanged,
    required this.newThumbs,
    required this.removedIndices,
  });

  /// What should now be cached/displayed (no image bytes; hashes resolved).
  final Presentation merged;

  /// Name, slide count, text, labels, colours or thumbnail hashes changed.
  final bool metadataChanged;

  /// Thumbnails that are new or different, by slide index.
  final Map<int, Uint8List> newThumbs;

  /// Slide indices that no longer exist.
  final List<int> removedIndices;

  bool get hasChanges =>
      metadataChanged || newThumbs.isNotEmpty || removedIndices.isNotEmpty;
}

/// Computes the minimal update from [cached] to [fresh].
///
/// A fresh slide without image bytes (e.g. a host response requested with
/// thumbnails disabled) keeps the cached thumbnail rather than erasing it.
PresentationDiff diffPresentation(Presentation? cached, Presentation fresh) {
  final oldByIndex = {for (final s in cached?.slides ?? const <Slide>[]) s.index: s};
  final newThumbs = <int, Uint8List>{};
  final mergedSlides = <Slide>[];

  for (final slide in fresh.slides) {
    final old = oldByIndex[slide.index];
    int hash;
    if (slide.hasFreshImage) {
      hash = slide.imageHash;
      if (old == null || old.imageHash != hash) newThumbs[slide.index] = slide.image!;
    } else {
      hash = old?.imageHash ?? 0;
    }
    mergedSlides.add(slide.withoutImage(hash));
  }

  final freshIndices = {for (final s in fresh.slides) s.index};
  final removed = [
    for (final i in oldByIndex.keys)
      if (!freshIndices.contains(i)) i,
  ];

  final merged = fresh.copyWith(slides: mergedSlides);
  return PresentationDiff(
    merged: merged,
    metadataChanged: cached == null || !_sameMetadata(cached, merged),
    newThumbs: newThumbs,
    removedIndices: removed,
  );
}

bool _sameMetadata(Presentation a, Presentation b) {
  if (a.name != b.name || a.path != b.path || a.slides.length != b.slides.length) {
    return false;
  }
  for (var i = 0; i < a.slides.length; i++) {
    if (!a.slides[i].sameContentAs(b.slides[i])) return false;
  }
  return true;
}
