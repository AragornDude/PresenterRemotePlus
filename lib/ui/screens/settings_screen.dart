import 'package:material_ui/material_ui.dart';

import '../../core/cache/cache_store.dart';
import '../../core/models/app_settings.dart';
import '../../core/protocol/protocol.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.cache});
  final CacheStore cache;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ValueListenableBuilder<AppSettings>(
        valueListenable: cache.settings,
        builder: (context, s, _) {
          void save(AppSettings next) => cache.saveSettings(next);
          return ListView(
            padding: const EdgeInsets.symmetric(vertical: 8),
            children: [
              _Choice(
                title: 'Thumbnail quality',
                subtitle: 'Higher looks sharper but takes longer to transfer. Off shows slide text only.',
                value: s.thumbnailQuality,
                options: const {0: 'Off', 100: 'Low', 200: 'Medium', 400: 'High'},
                onChanged: (v) => save(s.copyWith(thumbnailQuality: v)),
              ),
              _Choice(
                title: 'Live slide check',
                subtitle: 'How fast changes made by other operators appear.',
                value: s.pollSeconds,
                options: const {1: '1 s', 2: '2 s', 3: '3 s', 5: '5 s'},
                onChanged: (v) => save(s.copyWith(pollSeconds: v)),
              ),
              _Choice(
                title: 'Open presentation re-sync',
                subtitle: 'Picks up slide edits made on the host.',
                value: s.contentRefreshSeconds,
                options: const {10: '10 s', 20: '20 s', 30: '30 s', 60: '60 s'},
                onChanged: (v) => save(s.copyWith(contentRefreshSeconds: v)),
              ),
              _Choice(
                title: 'Library & playlist re-sync',
                value: s.listRefreshSeconds,
                options: const {30: '30 s', 60: '1 min', 120: '2 min', 300: '5 min'},
                onChanged: (v) => save(s.copyWith(listRefreshSeconds: v)),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Text('Changes apply right away; the re-sync of an open presentation '
                    'changes from the next one you open.'),
              ),
              const Divider(),
              SwitchListTile(
                secondary: const Icon(Icons.pinch_outlined),
                title: const Text('Lock zoom'),
                subtitle: const Text('Turns off pinching the slides to resize them. '
                    'The columns button still works.'),
                value: s.lockZoom,
                onChanged: (v) => save(s.copyWith(lockZoom: v)),
              ),
              const Divider(),
              _SearchablePorts(
                ports: s.scanPorts,
                onChanged: (ports) => save(s.copyWith(scanPorts: ports)),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.delete_sweep_outlined),
                title: const Text('Clear cached presentations'),
                subtitle: const Text('Hosts and settings are kept.'),
                onTap: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  await cache.clearPresentationCache();
                  messenger.showSnackBar(const SnackBar(content: Text('Presentation cache cleared')));
                },
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Choice extends StatelessWidget {
  const _Choice({
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final int value;
  final Map<int, String> options;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          if (subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(subtitle!, style: Theme.of(context).textTheme.bodySmall),
            ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                for (final e in options.entries) ButtonSegment(value: e.key, label: Text(e.value)),
              ],
              selected: {options.containsKey(value) ? value : options.keys.first},
              onSelectionChanged: (s) => onChanged(s.first),
            ),
          ),
        ],
      ),
    );
  }
}

/// Extra ports for the network search, for hosts not on a default port.
class _SearchablePorts extends StatefulWidget {
  const _SearchablePorts({required this.ports, required this.onChanged});
  final List<int> ports;
  final ValueChanged<List<int>> onChanged;

  @override
  State<_SearchablePorts> createState() => _SearchablePortsState();
}

class _SearchablePortsState extends State<_SearchablePorts> {
  final _field = TextEditingController();
  String? _error;

  static final _defaults = {for (final v in ProtocolVersion.values) v.defaultPort: v.label};

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  void _add() {
    final port = int.tryParse(_field.text.trim());
    String? error;
    if (port == null || port < 1 || port > 65535) {
      error = 'Enter a port between 1 and 65535';
    } else if (_defaults.containsKey(port)) {
      error = 'Port $port is already searched (${_defaults[port]} default)';
    } else if (widget.ports.contains(port)) {
      error = 'Port $port is already in the list';
    }
    setState(() => _error = error);
    if (error != null) return;
    widget.onChanged([...widget.ports, port!]..sort());
    _field.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Searchable ports', style: theme.textTheme.titleSmall),
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              'The network search always checks '
              '${_defaults.entries.map((e) => '${e.key} (${e.value})').join(' and ')}. '
              'Add a port here if a host uses a different one.',
              style: theme.textTheme.bodySmall,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final e in _defaults.entries)
                Chip(label: Text('${e.key}'), avatar: const Icon(Icons.lock_outline, size: 16)),
              for (final p in widget.ports)
                InputChip(
                  label: Text('$p'),
                  onDeleted: () => widget.onChanged([...widget.ports]..remove(p)),
                  deleteButtonTooltipMessage: 'Remove port $p',
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  controller: _field,
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _add(),
                  decoration: InputDecoration(labelText: 'Add a port', errorText: _error, isDense: true),
                ),
              ),
              const SizedBox(width: 8),
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: FilledButton.tonal(onPressed: _add, child: const Text('Add')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
