import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/app_settings.dart';
import '../../core/models/presentation.dart';
import '../../state/presentation_controller.dart';
import '../../state/remote_controller.dart';
import '../widgets/connection_banner.dart';
import '../widgets/control_bar.dart';
import '../widgets/slide_tile.dart';

void openPresentation(BuildContext context, RemoteController remote, String path, String title) {
  Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => PresentationScreen(remote: remote, path: path, title: title),
  ));
}

class PresentationScreen extends StatefulWidget {
  const PresentationScreen({
    super.key,
    required this.remote,
    required this.path,
    required this.title,
    this.saveColumns,
  });

  final RemoteController remote;
  final String path;
  final String title;

  /// Remembers the zoom level; saves to the settings by default.
  final void Function(int columns)? saveColumns;

  @override
  State<PresentationScreen> createState() => _PresentationScreenState();
}

class _PresentationScreenState extends State<PresentationScreen> {
  late final controller = PresentationController(
    remote: widget.remote,
    path: widget.path,
    title: widget.title,
  )..open();

  RemoteController get remote => widget.remote;

  @override
  void dispose() {
    controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _trigger(Presentation p, Slide slide) {
    if (remote.trigger(p, slide.index)) {
      HapticFeedback.selectionClick();
    } else {
      showNotSent(context);
    }
  }

  // --- Zoom: pinch out for bigger slides (fewer columns), pinch in for more.

  static const _spacing = 8.0;
  static const _pinchStep = 1.25;

  final _scroll = ScrollController();
  final _pointers = <int, Offset>{};
  late int _columns = remote.settings.gridColumns
      .clamp(AppSettings.minGridColumns, AppSettings.maxGridColumns);
  double _rowExtent = 0;
  double? _pinchSpan;
  bool _pinching = false;

  /// Set when a second finger lands, so the fingers of a pinch never trigger
  /// a slide when they lift. Reset when the next gesture starts.
  bool _suppressTaps = false;

  double get _span {
    final points = _pointers.values.take(2).toList();
    return (points[0] - points[1]).distance;
  }

  Offset get _focal {
    final points = _pointers.values.take(2).toList();
    return (points[0] + points[1]) / 2;
  }

  void _onPointerDown(PointerDownEvent e) {
    if (_pointers.isEmpty) _suppressTaps = false;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 2) {
      _suppressTaps = true;
      if (remote.settings.lockZoom) return;
      _pinchSpan = _span;
      setState(() => _pinching = true);
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    final start = _pinchSpan;
    if (!_pinching || start == null || start == 0) return;
    final ratio = _span / start;
    int? next;
    if (ratio >= _pinchStep && _columns > AppSettings.minGridColumns) next = _columns - 1;
    if (ratio <= 1 / _pinchStep && _columns < AppSettings.maxGridColumns) next = _columns + 1;
    if (next != null) {
      _pinchSpan = _span;
      _setColumns(next, focusY: _focal.dy, focusX: _focal.dx);
    }
  }

  void _onPointerEnd(PointerEvent e) {
    _pointers.remove(e.pointer);
    if (_pointers.length < 2 && _pinching) {
      _pinchSpan = null;
      setState(() => _pinching = false);
      _saveColumns();
    }
  }

  /// Changes the column count, keeping the slide at [focusY] (the pinch
  /// point; the top of the grid otherwise) where it was on screen.
  void _setColumns(int columns, {double focusY = 0, double? focusX}) {
    if (columns == _columns) return;
    final oldColumns = _columns;
    var anchor = 0;
    var offsetInView = focusY;
    if (_scroll.hasClients && _rowExtent > 0) {
      final y = _scroll.offset + focusY - _spacing;
      final row = (y / _rowExtent).floor().clamp(0, 1 << 30);
      final width = context.size?.width ?? 0;
      final column = width > 0 && focusX != null
          ? (focusX / width * oldColumns).floor().clamp(0, oldColumns - 1)
          : 0;
      anchor = row * oldColumns + column;
      // Keep the anchor slide's top at the same distance from the focus.
      offsetInView = focusY - (y - row * _rowExtent);
    }
    HapticFeedback.selectionClick();
    setState(() => _columns = columns);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = (anchor ~/ columns) * _rowExtent + _spacing - offsetInView;
      _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  void _saveColumns() {
    final settings = remote.settings;
    if (settings.gridColumns == _columns) return;
    final save = widget.saveColumns ??
        (columns) => remote.cache.saveSettings(settings.copyWith(gridColumns: columns));
    save(_columns);
  }

  void _cycleColumns() {
    _setColumns(_columns >= AppSettings.maxGridColumns ? AppSettings.minGridColumns : _columns + 1);
    _saveColumns();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final p = controller.presentation;
        return Scaffold(
          appBar: AppBar(
            title: Text(p?.name.isNotEmpty == true ? p!.name : widget.title, overflow: TextOverflow.ellipsis),
            actions: [
              if (controller.syncing)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 12),
                  child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                )
              else
                IconButton(tooltip: 'Sync now', icon: const Icon(Icons.sync), onPressed: controller.refresh),
              IconButton(
                tooltip: 'Columns (or pinch the slides)',
                icon: const Icon(Icons.grid_view),
                onPressed: _cycleColumns,
              ),
            ],
          ),
          body: Column(
            children: [
              ConnectionBanner(remote: remote),
              Expanded(child: _body(p)),
            ],
          ),
          bottomNavigationBar: ControlBar(remote: remote),
        );
      },
    );
  }

  Widget _body(Presentation? p) {
    if (p == null) {
      if (controller.error != null) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(controller.error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton.tonal(onPressed: controller.refresh, child: const Text('Try again')),
            ]),
          ),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }
    if (p.slides.isEmpty) return const Center(child: Text('This presentation has no slides.'));

    return Listener(
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerEnd,
      onPointerCancel: _onPointerEnd,
      child: LayoutBuilder(builder: (context, constraints) {
        final columns = _columns;
        final tileWidth = (constraints.maxWidth - _spacing * (columns + 1)) / columns;
        final tileHeight = tileWidth * 9 / 16 + 26;
        _rowExtent = tileHeight + _spacing;
        final decodeWidth = (tileWidth * MediaQuery.devicePixelRatioOf(context)).round();
        return GridView.builder(
          controller: _scroll,
          // Two fingers zoom instead of scrolling.
          physics: _pinching ? const NeverScrollableScrollPhysics() : null,
          padding: const EdgeInsets.all(_spacing),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            mainAxisSpacing: _spacing,
            crossAxisSpacing: _spacing,
            mainAxisExtent: tileHeight,
          ),
          itemCount: p.slides.length,
          itemBuilder: (context, i) {
            final slide = p.slides[i];
            return SlideTile(
              key: ValueKey(slide.index),
              presentation: p,
              slide: slide,
              thumb: controller.thumbs[slide.index],
              live: remote.live,
              decodeWidth: decodeWidth,
              onTap: () {
                if (!_suppressTaps) _trigger(p, slide);
              },
            );
          },
        );
      }),
    );
  }
}
