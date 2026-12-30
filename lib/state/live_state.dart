import 'package:flutter/foundation.dart';

import '../core/models/presentation.dart';

/// What is currently live on the host, as best we know it.
@immutable
class LiveState {
  const LiveState({this.path, this.name, this.index});

  final String? path;
  final String? name;
  final int? index;

  bool get isKnown => (path?.isNotEmpty ?? false) || (name?.isNotEmpty ?? false);

  /// Pro6 may refer to the same presentation by library path or playlist
  /// location depending on who triggered it, so fall back to the name.
  bool matches(String otherPath, String otherName) =>
      (path != null && path!.isNotEmpty && path == otherPath) ||
      (name != null && name!.isNotEmpty && name == otherName);

  bool isLiveSlide(Presentation p, int slideIndex) =>
      index == slideIndex && matches(p.path, p.name);

  LiveState withIndex(int? index) => LiveState(path: path, name: name, index: index);

  @override
  bool operator ==(Object other) =>
      other is LiveState && other.path == path && other.name == name && other.index == index;

  @override
  int get hashCode => Object.hash(path, name, index);
}
