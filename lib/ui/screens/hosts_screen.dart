import 'package:material_ui/material_ui.dart';

import '../../core/network/host_discovery.dart';

import '../../core/cache/cache_store.dart';
import '../../core/models/host_config.dart';
import '../../core/protocol/protocol.dart';
import 'home_screen.dart';
import 'settings_screen.dart';

class HostsScreen extends StatefulWidget {
  const HostsScreen({super.key, required this.cache, this.discoveryFactory});
  final CacheStore cache;

  /// Overridable for tests; defaults to Bonjour plus a default-port scan.
  final HostDiscovery Function()? discoveryFactory;

  @override
  State<HostsScreen> createState() => _HostsScreenState();
}

class _HostsScreenState extends State<HostsScreen> {
  late List<HostConfig> _hosts = widget.cache.hosts();
  HostDiscovery? _discovery;

  @override
  void initState() {
    super.initState();
    _startDiscovery();
  }

  @override
  void dispose() {
    _stopDiscovery();
    super.dispose();
  }

  void _startDiscovery() {
    if (_discovery != null) return;
    final d = _discovery =
        (widget.discoveryFactory ?? () => HostDiscovery(extraPorts: widget.cache.settings.value.scanPorts))();
    d.start();
    if (mounted) setState(() {});
  }

  /// Discovery only runs while this screen is visible, so it never competes
  /// with a live session for the network.
  void _stopDiscovery() {
    _discovery?.dispose();
    _discovery = null;
  }

  void _reload() => setState(() => _hosts = widget.cache.hosts());

  Future<void> _edit([HostConfig? host, HostConfig? draft]) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HostEditScreen(cache: widget.cache, host: host, draft: draft),
      ),
    );
    _reload();
  }

  Future<void> _connect(HostConfig host) async {
    _stopDiscovery();
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HomeScreen(host: host, cache: widget.cache),
      ),
    );
    if (mounted) _startDiscovery();
  }

  Future<void> _addFound(DiscoveredHost found) async {
    final result = await showModalBottomSheet<_QuickAddResult>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _QuickAddSheet(found: found),
    );
    if (result == null || !mounted) return;
    final host = HostConfig(
      id: HostConfig.newId(),
      name: result.name,
      address: found.address,
      port: found.port,
      password: result.password,
      version: found.version,
    );
    if (result.moreOptions) {
      await _edit(null, host);
      return;
    }
    await widget.cache.saveHost(host);
    _reload();
    await _connect(host);
  }

  @override
  Widget build(BuildContext context) {
    final discovery = _discovery;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Hosts'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () =>
                Navigator.of(context)
                    .push(MaterialPageRoute<void>(builder: (_) => SettingsScreen(cache: widget.cache))),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.add),
        label: const Text('Add manually'),
        onPressed: _edit,
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 96),
        children: [
          for (final h in _hosts)
            _SavedHostTile(
              host: h,
              discovery: discovery,
              onTap: () => _connect(h),
              onEdit: () => _edit(h),
            ),
          if (discovery != null)
            _FoundSection(discovery: discovery, saved: {for (final h in _hosts) h.displayAddress}, onTap: _addFound),
          if (_hosts.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(32, 24, 32, 0),
              child: Text(
                'Hosts on the same Wi-Fi show up above. If yours doesn\'t, '
                'enable Network in ProPresenter\'s settings (and ProPresenter '
                'Remote on version 6), add its port under Settings → Searchable '
                'ports, or add it manually.',
                textAlign: TextAlign.center,
              ),
            ),
        ],
      ),
    );
  }
}

/// A saved host, marked when the network search finds it at its saved
/// address — a quick check that the phone is on the right network.
class _SavedHostTile extends StatelessWidget {
  const _SavedHostTile({required this.host, required this.discovery, required this.onTap, required this.onEdit});
  final HostConfig host;
  final HostDiscovery? discovery;
  final VoidCallback onTap;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final d = discovery;
    if (d == null) return _tile(context, found: false);
    return ValueListenableBuilder<List<DiscoveredHost>>(
      valueListenable: d.hosts,
      builder: (context, hosts, _) => _tile(
        context,
        found: hosts.any((f) => f.key == host.displayAddress && f.version == host.version),
      ),
    );
  }

  Widget _tile(BuildContext context, {required bool found}) {
    const green = Color(0xFF34C759);
    final theme = Theme.of(context);
    return ListTile(
      leading: Badge(
        isLabelVisible: found,
        smallSize: 10,
        backgroundColor: green,
        child: const Icon(Icons.computer),
      ),
      title: Text(host.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('${host.displayAddress} · ${host.version.label}'),
          if (found)
            Text('On this network',
                style: theme.textTheme.bodySmall?.copyWith(color: green, fontWeight: FontWeight.w600)),
        ],
      ),
      trailing: IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: onEdit),
      onTap: onTap,
    );
  }
}

class _FoundSection extends StatelessWidget {
  const _FoundSection({required this.discovery, required this.saved, required this.onTap});
  final HostDiscovery discovery;

  /// `address:port` of saved hosts, hidden from the found list.
  final Set<String> saved;
  final void Function(DiscoveredHost) onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([discovery.hosts, discovery.scanning]),
      builder: (context, _) {
        final found = discovery.hosts.value.where((h) => !saved.contains(h.key)).toList();
        final scanning = discovery.scanning.value;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 4, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Found on this network',
                      style: theme.textTheme.titleSmall?.copyWith(color: theme.colorScheme.primary),
                    ),
                  ),
                  if (scanning)
                    const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                    )
                  else
                    IconButton(tooltip: 'Search again', icon: const Icon(Icons.refresh), onPressed: discovery.refresh),
                ],
              ),
            ),
            if (found.isEmpty) ListTile(dense: true, title: Text(scanning ? 'Searching…' : 'No new hosts found')),
            for (final h in found)
              ListTile(
                leading: const Icon(Icons.wifi_tethering),
                title: Text(h.name),
                subtitle: Text('${h.key} · ${h.version.label}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => onTap(h),
              ),
          ],
        );
      },
    );
  }
}

typedef _QuickAddResult = ({String name, String password, bool moreOptions});

class _QuickAddSheet extends StatefulWidget {
  const _QuickAddSheet({required this.found});
  final DiscoveredHost found;

  @override
  State<_QuickAddSheet> createState() => _QuickAddSheetState();
}

class _QuickAddSheetState extends State<_QuickAddSheet> {
  late final _name = TextEditingController(text: widget.found.hasName ? widget.found.name : '');
  final _password = TextEditingController();
  bool _showPassword = false;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  void _finish({bool moreOptions = false}) {
    final name = _name.text.trim();
    Navigator.pop<_QuickAddResult>(context, (
      name: name.isEmpty ? widget.found.address : name,
      password: _password.text,
      moreOptions: moreOptions,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.found;
    return Padding(
      padding: EdgeInsets.fromLTRB(24, 0, 24, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(f.hasName ? f.name : f.address, style: Theme.of(context).textTheme.titleLarge),
          Text('${f.key} · ${f.version.label}'),
          const SizedBox(height: 16),
          if (f.version.needsPassword) ...[
            TextField(
              controller: _password,
              autofocus: true,
              obscureText: !_showPassword,
              autocorrect: false,
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _finish(),
              decoration: InputDecoration(
                labelText: 'Remote controller password',
                suffixIcon: IconButton(
                  icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => _showPassword = !_showPassword),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          TextField(
            controller: _name,
            textCapitalization: TextCapitalization.words,
            decoration: InputDecoration(labelText: 'Name (optional)', hintText: f.address),
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _finish(),
          ),
          const SizedBox(height: 20),
          Row(
            children: [
              TextButton(onPressed: () => _finish(moreOptions: true), child: const Text('More options')),
              const Spacer(),
              FilledButton(onPressed: _finish, child: const Text('Save & connect')),
            ],
          ),
        ],
      ),
    );
  }
}

class HostEditScreen extends StatefulWidget {
  const HostEditScreen({super.key, required this.cache, this.host, this.draft});
  final CacheStore cache;

  /// The saved host being edited, or null when adding one.
  final HostConfig? host;

  /// Prefill for a new host, e.g. one found on the network.
  final HostConfig? draft;

  @override
  State<HostEditScreen> createState() => _HostEditScreenState();
}

class _HostEditScreenState extends State<HostEditScreen> {
  final _form = GlobalKey<FormState>();
  late final HostConfig? _initial = widget.host ?? widget.draft;
  late final _name = TextEditingController(text: _initial?.name ?? '');
  late final _address = TextEditingController(text: _initial?.address ?? '');
  late ProtocolVersion _version = _initial?.version ?? ProtocolVersion.api;
  late final _port = TextEditingController(text: '${_initial?.port ?? _version.defaultPort}');
  late final _password = TextEditingController(text: _initial?.password ?? '');
  bool _showPassword = false;

  @override
  void dispose() {
    for (final c in [_name, _address, _port, _password]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final address = _address.text.trim();
    final host = HostConfig(
      id: widget.host?.id ?? HostConfig.newId(),
      name: _name.text.trim().isEmpty ? address : _name.text.trim(),
      address: address,
      port: int.parse(_port.text.trim()),
      password: _password.text,
      version: _version,
    );
    await widget.cache.saveHost(host);
    if (mounted) Navigator.pop(context);
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete host?'),
        content: const Text('Its cached presentations will also be removed.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.cache.deleteHost(widget.host!.id);
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.host == null ? 'Add host' : 'Edit host'),
        actions: [
          if (widget.host != null)
            IconButton(tooltip: 'Delete', icon: const Icon(Icons.delete_outline), onPressed: _delete),
        ],
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name', hintText: 'Sanctuary booth'),
              textCapitalization: TextCapitalization.words,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _address,
              decoration: const InputDecoration(labelText: 'IP address or hostname', hintText: '192.168.1.20'),
              keyboardType: TextInputType.url,
              autocorrect: false,
              validator: (v) => (v == null || v.trim().isEmpty) ? 'Required' : null,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<ProtocolVersion>(
              initialValue: _version,
              decoration: InputDecoration(
                labelText: 'ProPresenter version',
                helperText: _version.setupHint,
                helperMaxLines: 4,
              ),
              items: [for (final v in ProtocolVersion.values) DropdownMenuItem(value: v, child: Text(v.label))],
              onChanged: (v) => setState(() {
                if (v == null) return;
                // Follow the version's default port unless one was typed in.
                if (_port.text.trim() == '${_version.defaultPort}') _port.text = '${v.defaultPort}';
                _version = v;
              }),
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _port,
              decoration: const InputDecoration(labelText: 'Port'),
              keyboardType: TextInputType.number,
              validator: (v) {
                final p = int.tryParse(v?.trim() ?? '');
                return (p == null || p < 1 || p > 65535) ? 'Enter a port between 1 and 65535' : null;
              },
            ),
            if (_version.needsPassword) ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _password,
                obscureText: !_showPassword,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Remote controller password',
                  suffixIcon: IconButton(
                    icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                    onPressed: () => setState(() => _showPassword = !_showPassword),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 24),
            FilledButton(onPressed: _save, child: const Text('Save')),
          ],
        ),
      ),
    );
  }
}
