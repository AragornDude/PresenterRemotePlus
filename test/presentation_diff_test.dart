import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:presenter_remote_plus/core/cache/presentation_diff.dart';
import 'package:presenter_remote_plus/core/models/presentation.dart';

Slide _slide(int i, {String text = '', int hash = 0, bool withImage = false}) => Slide(
      index: i,
      text: text,
      imageHash: hash,
      image: withImage ? Uint8List.fromList([i, hash & 0xff]) : null,
    );

Presentation _pres(List<Slide> slides) => Presentation(path: 'p', name: 'n', slides: slides);

void main() {
  test('no cache: everything is new', () {
    final d = diffPresentation(null, _pres([_slide(0, hash: 11, withImage: true), _slide(1, hash: 12, withImage: true)]));
    expect(d.metadataChanged, isTrue);
    expect(d.newThumbs.keys, [0, 1]);
    expect(d.merged.slides.every((s) => s.image == null), isTrue, reason: 'cached copy never holds bytes');
  });

  test('identical payload: no changes, no rebuild', () {
    final cached = _pres([_slide(0, text: 'a', hash: 11)]);
    final d = diffPresentation(cached, _pres([_slide(0, text: 'a', hash: 11, withImage: true)]));
    expect(d.hasChanges, isFalse);
  });

  test('text edit only: metadata changes, thumbnails untouched', () {
    final cached = _pres([_slide(0, text: 'a', hash: 11)]);
    final d = diffPresentation(cached, _pres([_slide(0, text: 'b', hash: 11, withImage: true)]));
    expect(d.metadataChanged, isTrue);
    expect(d.newThumbs, isEmpty);
  });

  test('changed image is the only thumbnail rewritten', () {
    final cached = _pres([_slide(0, hash: 11), _slide(1, hash: 12)]);
    final d = diffPresentation(cached, _pres([_slide(0, hash: 11, withImage: true), _slide(1, hash: 99, withImage: true)]));
    expect(d.newThumbs.keys, [1]);
  });

  test('payload without images keeps cached thumbnail hashes', () {
    final cached = _pres([_slide(0, text: 'a', hash: 11)]);
    final d = diffPresentation(cached, _pres([_slide(0, text: 'a')]));
    expect(d.hasChanges, isFalse);
    expect(d.merged.slides.single.imageHash, 11);
  });

  test('removed slides are reported', () {
    final cached = _pres([_slide(0, hash: 1), _slide(1, hash: 2), _slide(2, hash: 3)]);
    final d = diffPresentation(cached, _pres([_slide(0, hash: 1, withImage: true)]));
    expect(d.removedIndices, unorderedEquals([1, 2]));
    expect(d.metadataChanged, isTrue);
  });
}
