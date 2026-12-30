import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/cache/cache_store.dart';
import '../../core/models/host_config.dart';
import '../../core/models/playlist.dart';
import '../../state/live_state.dart';
import '../../state/remote_controller.dart';
import '../widgets/connection_banner.dart';
import '../widgets/control_bar.dart';
import 'presentation_screen.dart';
import 'settings_screen.dart';

/// Connected-host screen: playlists and library tabs plus the control bar.
/// Owns the [RemoteController] for the lifetime of the session.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.host, required this.cache});

  final HostConfig host;
  final CacheStore cache;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final remote = RemoteController(host: widget.host, cache: widget.cache)..start();
  late final StreamSubscription<String> _errors;

  @override
  void initState() {
    super.initState();
    // Shown on whichever screen is on top (this one or a presentation).
    _errors = remote.commandErrors.listen((message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 4)));
    });
  }

  @override
  void dispose() {
    _errors.cancel();
    remote.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.host.name),
          actions: [
            _LiveButton(remote: remote),
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Icons.settings_outlined),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => SettingsScreen(cache: widget.cache)),
              ),
            ),
            ConnectionDot(remote: remote),
          ],
          bottom: const TabBar(tabs: [Tab(text: 'Playlists'), Tab(text: 'Library')]),
        ),
        body: Column(
          children: [
            ConnectionBanner(remote: remote),
            Expanded(
              child: TabBarView(children: [
                _PlaylistsView(remote: remote),
                _LibraryView(remote: remote),
              ]),
            ),
          ],
        ),
        bottomNavigationBar: ControlBar(remote: remote),
      ),
    );
  }
}

/// Jumps to whatever is live on the host (whoever triggered it).
class _LiveButton extends StatelessWidget {
  const _LiveButton({required this.remote});
  final RemoteController remote;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LiveState>(
      valueListenable: remote.live,
      builder: (context, live, _) {
        if (live.path == null || live.path!.isEmpty) return const SizedBox.shrink();
        return ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 160),
          child: TextButton.icon(
            icon: const Icon(Icons.play_circle_fill, size: 18),
            label: Text(live.name ?? 'Live', overflow: TextOverflow.ellipsis),
            onPressed: () => openPresentation(context, remote, live.path!, live.name ?? ''),
          ),
        );
      },
    );
  }
}

class _PlaylistsView extends StatefulWidget {
  const _PlaylistsView({required this.remote});
  final RemoteController remote;

  @override
  State<_PlaylistsView> createState() => _PlaylistsViewState();
}

class _PlaylistsViewState extends State<_PlaylistsView> with AutomaticKeepAliveClientMixin {
  RemoteController get remote => widget.remote;

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return ListenableBuilder(
      listenable: remote,
      builder: (context, _) {
        final playlists = remote.playlists;
        return RefreshIndicator(
          onRefresh: remote.refreshLists,
          child: playlists.isEmpty
              ? _EmptyList(loading: remote.listsLoading || !remote.isConnected, text: 'No playlists on this host')
              : ListView(
                  key: const PageStorageKey('playlists'),
                  children: [for (final p in playlists) _node(context, p, 0)],
                ),
        );
      },
    );
  }

  Widget _node(BuildContext context, PlaylistNode node, int depth) {
    final indent = EdgeInsets.only(left: 16.0 + depth * 16, right: 8);
    if (node.isGroup) {
      return ExpansionTile(
        key: PageStorageKey('g:${node.location}:${node.name}'),
        tilePadding: indent,
        leading: const Icon(Icons.folder_outlined),
        title: Text(node.name),
        children: [for (final c in node.children) _node(context, c, depth + 1)],
      );
    }
    return ExpansionTile(
      key: PageStorageKey('p:${node.location}:${node.name}'),
      tilePadding: indent,
      leading: const Icon(Icons.queue_music),
      title: Text(node.name),
      subtitle: Text('${node.items.where((i) => i.kind == PlaylistItemKind.presentation).length} presentations'),
      children: [
        _PrefetchTile(remote: remote, playlist: node, depth: depth),
        for (final item in node.items) _item(context, node, item, depth + 1),
      ],
    );
  }

  Widget _item(BuildContext context, PlaylistNode playlist, PlaylistItem item, int depth) {
    final padding = EdgeInsets.only(left: 16.0 + depth * 16, right: 16);
    switch (item.kind) {
      case PlaylistItemKind.header:
        return Padding(
          padding: padding.add(const EdgeInsets.only(top: 12, bottom: 4)),
          child: Text(item.name.toUpperCase(),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                    letterSpacing: 1.2,
                  )),
        );
      case PlaylistItemKind.presentation:
        return ValueListenableBuilder<LiveState>(
          valueListenable: remote.live,
          builder: (context, live, _) {
            final isLive = live.matches(item.location, item.name);
            return ListTile(
              dense: true,
              contentPadding: padding,
              leading: Icon(isLive ? Icons.play_circle_fill : Icons.slideshow,
                  color: isLive ? Theme.of(context).colorScheme.primary : null),
              title: Text(item.name),
              onTap: () => openPresentation(context, remote, item.location, item.name),
            );
          },
        );
      case PlaylistItemKind.media || PlaylistItemKind.other:
        // Media, audio and live video play straight from the playlist on
        // hosts that support it (HTTP API); placeholders never do.
        final playable =
            item.kind == PlaylistItemKind.media && item.index != null && remote.canTriggerPlaylistItems;
        void play() {
          final messenger = ScaffoldMessenger.of(context);
          messenger.hideCurrentSnackBar();
          if (remote.triggerPlaylistItem(playlist, item)) {
            HapticFeedback.lightImpact();
            messenger.showSnackBar(SnackBar(
              content: Text('Playing "${item.name}"'),
              duration: const Duration(milliseconds: 1500),
            ));
          } else {
            showNotSent(context);
          }
        }

        final preview = item.kind == PlaylistItemKind.media &&
            remote.canPreviewPlaylistItems &&
            remote.settings.thumbnailQuality > 0;
        return ListenableBuilder(
          listenable: remote.status,
          builder: (context, _) => preview
              ? _MediaItemTile(
                  key: ValueKey('media:${item.location}'),
                  name: item.name,
                  thumbnail: remote.playlistItemThumbnail(playlist, item),
                  padding: padding,
                  enabled: playable && remote.isConnected,
                  onTap: play,
                )
              : ListTile(
                  dense: true,
                  enabled: playable && remote.isConnected,
                  contentPadding: padding,
                  leading: Icon(item.kind == PlaylistItemKind.media ? Icons.movie_outlined : Icons.help_outline),
                  title: Text(item.name),
                  trailing: playable ? const Icon(Icons.play_arrow) : null,
                  onTap: play,
                ),
        );
    }
  }
}

/// A media item shown like ProPresenter's own remote: a preview of what it
/// puts on screen beside its name. Tapping plays it.
class _MediaItemTile extends StatelessWidget {
  const _MediaItemTile({
    super.key,
    required this.name,
    required this.thumbnail,
    required this.padding,
    required this.enabled,
    required this.onTap,
  });

  final String name;
  final ValueListenable<Uint8List?> thumbnail;
  final EdgeInsets padding;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final width = (MediaQuery.sizeOf(context).width * 0.42).clamp(120.0, 220.0);
    final decodeWidth = (width * MediaQuery.devicePixelRatioOf(context)).round();
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Padding(
        padding: padding.add(const EdgeInsets.symmetric(vertical: 6)),
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Row(children: [
            SizedBox(
              width: width,
              child: AspectRatio(
                aspectRatio: 16 / 9,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ColoredBox(
                    color: scheme.surfaceContainerHighest,
                    child: ValueListenableBuilder<Uint8List?>(
                      valueListenable: thumbnail,
                      builder: (context, bytes, _) => bytes == null
                          ? Icon(Icons.movie_outlined, color: scheme.onSurfaceVariant)
                          : Image.memory(
                              bytes,
                              fit: BoxFit.cover,
                              gaplessPlayback: true,
                              cacheWidth: decodeWidth,
                              errorBuilder: (_, _, _) =>
                                  Icon(Icons.movie_outlined, color: scheme.onSurfaceVariant),
                            ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(name, maxLines: 3, overflow: TextOverflow.ellipsis),
            ),
            if (enabled) const Icon(Icons.play_arrow),
          ]),
        ),
      ),
    );
  }
}

class _PrefetchTile extends StatelessWidget {
  const _PrefetchTile({required this.remote, required this.playlist, required this.depth});
  final RemoteController remote;
  final PlaylistNode playlist;
  final int depth;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PrefetchProgress?>(
      valueListenable: remote.prefetchProgress,
      builder: (context, progress, _) {
        final mine = progress?.playlistLocation == playlist.location;
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.only(left: 32.0 + depth * 16, right: 16),
          leading: const Icon(Icons.download_for_offline_outlined),
          title: Text(mine ? 'Caching ${progress!.done}/${progress.total}…' : 'Cache all for offline use'),
          subtitle: mine ? LinearProgressIndicator(value: progress!.done / progress.total) : null,
          enabled: progress == null,
          onTap: () async {
            final messenger = ScaffoldMessenger.of(context);
            final ok = await remote.prefetchPlaylist(playlist);
            messenger.showSnackBar(SnackBar(content: Text('Cached $ok presentation${ok == 1 ? '' : 's'}')));
          },
        );
      },
    );
  }
}

class _LibraryView extends StatefulWidget {
  const _LibraryView({required this.remote});
  final RemoteController remote;

  @override
  State<_LibraryView> createState() => _LibraryViewState();
}

class _LibraryViewState extends State<_LibraryView> with AutomaticKeepAliveClientMixin {
  String _query = '';

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final remote = widget.remote;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
          child: SearchBar(
            hintText: 'Search library',
            leading: const Icon(Icons.search),
            onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
          ),
        ),
        Expanded(
          child: ListenableBuilder(
            listenable: remote,
            builder: (context, _) {
              final items = _query.isEmpty
                  ? remote.library
                  : remote.library.where((i) => i.name.toLowerCase().contains(_query)).toList();
              return RefreshIndicator(
                onRefresh: remote.refreshLists,
                child: items.isEmpty
                    ? _EmptyList(
                        loading: _query.isEmpty && (remote.listsLoading || !remote.isConnected),
                        text: _query.isEmpty ? 'The library is empty' : 'No matches',
                      )
                    : ListView.builder(
                        key: const PageStorageKey('library'),
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final item = items[i];
                          return ListTile(
                            leading: const Icon(Icons.slideshow),
                            title: Text(item.name),
                            subtitle: item.folder.isEmpty ? null : Text(item.folder),
                            onTap: () => openPresentation(context, remote, item.path, item.name),
                          );
                        },
                      ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _EmptyList extends StatelessWidget {
  const _EmptyList({required this.loading, required this.text});
  final bool loading;
  final String text;

  @override
  Widget build(BuildContext context) {
    // Must stay scrollable so pull-to-refresh works.
    return ListView(children: [
      const SizedBox(height: 120),
      Center(child: loading ? const CircularProgressIndicator() : Text(text)),
    ]);
  }
}
