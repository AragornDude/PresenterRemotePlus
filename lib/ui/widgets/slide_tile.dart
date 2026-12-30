
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/presentation.dart';
import '../../state/live_state.dart';

/// One slide in the grid.
///
/// The expensive part (thumbnail) is built once and passed as `child` to the
/// live-state listener, so a slide change only repaints borders — it never
/// re-decodes images. `Image.memory` keyed on the same bytes instance also
/// hits Flutter's image cache across rebuilds.
class SlideTile extends StatelessWidget {
  const SlideTile({
    super.key,
    required this.presentation,
    required this.slide,
    required this.thumb,
    required this.live,
    required this.decodeWidth,
    required this.onTap,
  });

  final Presentation presentation;
  final Slide slide;
  final Uint8List? thumb;
  final ValueListenable<LiveState> live;
  final int decodeWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final groupColor = slide.groupColor ?? slide.color;
    final caption = slide.label.isNotEmpty ? slide.label : slide.groupName;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ColoredBox(
            color: Colors.black,
            child: thumb != null
                ? Image.memory(
                    thumb!,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    cacheWidth: decodeWidth,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => _TextPreview(slide: slide),
                  )
                : _TextPreview(slide: slide),
          ),
        ),
        Container(
          height: 26,
          color: scheme.surfaceContainerHighest,
          child: Row(
            children: [
              Container(width: 5, color: groupColor != null ? Color(groupColor) : Colors.transparent),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Text('${slide.index + 1}', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ),
              Expanded(
                child: Text(caption, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
              ),
            ],
          ),
        ),
      ],
    );

    return Opacity(
      opacity: slide.enabled ? 1 : 0.4,
      child: ValueListenableBuilder<LiveState>(
        valueListenable: live,
        child: content,
        builder: (context, state, child) {
          final isLive = state.isLiveSlide(presentation, slide.index);
          return AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isLive ? scheme.primary : scheme.outlineVariant,
                width: isLive ? 3 : 1,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(isLive ? 5 : 7),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  child!,
                  Material(
                    type: MaterialType.transparency,
                    child: InkWell(onTap: onTap),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TextPreview extends StatelessWidget {
  const _TextPreview({required this.slide});
  final Slide slide;

  @override
  Widget build(BuildContext context) {
    final text = slide.text.trim().isNotEmpty ? slide.text.trim() : slide.label;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(6),
        child: Text(
          text,
          textAlign: TextAlign.center,
          maxLines: 4,
          overflow: TextOverflow.fade,
          style: const TextStyle(color: Colors.white70, fontSize: 11, height: 1.2),
        ),
      ),
    );
  }
}
