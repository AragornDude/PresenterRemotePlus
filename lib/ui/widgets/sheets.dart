import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/models/host_message.dart';
import '../../core/protocol/protocol.dart';
import '../../state/remote_controller.dart';
import 'control_bar.dart';

Future<void> showClearSheet(BuildContext context, RemoteController remote) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      void clear(ClearTarget target) {
        Navigator.pop(sheetContext);
        if (remote.clear(target)) {
          HapticFeedback.mediumImpact();
        } else {
          showNotSent(context);
        }
      }

      final scheme = Theme.of(sheetContext).colorScheme;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: scheme.error,
                  foregroundColor: scheme.onError,
                  minimumSize: const Size.fromHeight(56),
                ),
                icon: const Icon(Icons.clear_all),
                label: Text(ClearTarget.all.label, style: const TextStyle(fontSize: 17)),
                onPressed: () => clear(ClearTarget.all),
              ),
              const SizedBox(height: 12),
              GridView.count(
                crossAxisCount: 3,
                shrinkWrap: true,
                mainAxisSpacing: 8,
                crossAxisSpacing: 8,
                childAspectRatio: 2.2,
                physics: const NeverScrollableScrollPhysics(),
                children: [
                  for (final target in ClearTarget.values.where((t) => t != ClearTarget.all && remote.canClear(t)))
                    FilledButton.tonal(
                      onPressed: () => clear(target),
                      child: Text(target.label, textAlign: TextAlign.center),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> showStageMessageSheet(BuildContext context, RemoteController remote) {
  final text = TextEditingController(text: remote.lastStageMessage);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) {
      void done(bool sent) {
        Navigator.pop(sheetContext);
        if (!sent) showNotSent(context);
      }

      return Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Stage display message', style: Theme.of(sheetContext).textTheme.titleMedium),
            const SizedBox(height: 12),
            TextField(
              controller: text,
              autofocus: true,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'Shown to people on stage',
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    icon: const Icon(Icons.visibility_off),
                    label: const Text('Hide'),
                    onPressed: () => done(remote.hideStageMessage()),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    icon: const Icon(Icons.send),
                    label: const Text('Show'),
                    onPressed: () => done(remote.showStageMessage(text.text.trim())),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    },
  ).whenComplete(text.dispose);
}

/// ProPresenter Messages (audience screens) plus the stage display message.
/// Used for hosts that support Messages (HTTP API).
Future<void> showMessagesSheet(BuildContext context, RemoteController remote) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (_, scroll) => _MessagesSheet(remote: remote, scroll: scroll, parent: context),
    ),
  );
}

class _MessagesSheet extends StatefulWidget {
  const _MessagesSheet({required this.remote, required this.scroll, required this.parent});
  final RemoteController remote;
  final ScrollController scroll;

  /// Context outside the sheet, for snackbars after it closes.
  final BuildContext parent;

  @override
  State<_MessagesSheet> createState() => _MessagesSheetState();
}

class _MessagesSheetState extends State<_MessagesSheet> {
  late final _stage = TextEditingController(text: widget.remote.lastStageMessage);
  final _fields = <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    widget.remote.refreshMessages();
  }

  @override
  void dispose() {
    _stage.dispose();
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _field(HostMessage m, MessageToken t) => _fields.putIfAbsent('${m.id}\u0000${t.name}', () {
        final c = TextEditingController(text: widget.remote.messageValues[m.id]?[t.name] ?? t.text);
        c.addListener(() => setState(() {})); // live preview
        return c;
      });

  Map<String, String> _values(HostMessage m) => {for (final t in m.textTokens) t.name: _field(m, t).text.trim()};

  void _done(bool sent, String confirmation) {
    Navigator.pop(context);
    if (!sent) {
      showNotSent(widget.parent);
      return;
    }
    HapticFeedback.lightImpact();
    ScaffoldMessenger.of(widget.parent)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(confirmation), duration: const Duration(milliseconds: 1500)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      controller: widget.scroll,
      padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      children: [
        Text('Messages', style: theme.textTheme.titleMedium),
        Text('Shown on the audience screens. Set up in ProPresenter\'s Messages window.',
            style: theme.textTheme.bodySmall),
        const SizedBox(height: 8),
        ValueListenableBuilder<List<HostMessage>?>(
          valueListenable: widget.remote.messages,
          builder: (context, messages, _) {
            if (messages == null) {
              return const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: LinearProgressIndicator());
            }
            if (messages.isEmpty) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Text('No messages are set up on this host.'),
              );
            }
            return Column(children: [for (final m in messages) _card(context, m)]);
          },
        ),
        const SizedBox(height: 8),
        const Divider(),
        const SizedBox(height: 8),
        Text('Stage display message', style: theme.textTheme.titleMedium),
        Text('Shown only on stage screens whose layout has a Message element.', style: theme.textTheme.bodySmall),
        const SizedBox(height: 12),
        TextField(
          controller: _stage,
          minLines: 2,
          maxLines: 5,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(border: OutlineInputBorder(), hintText: 'Shown to people on stage'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.visibility_off),
                label: const Text('Hide'),
                onPressed: () => _done(widget.remote.hideStageMessage(), 'Hiding stage message'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.send),
                label: const Text('Show'),
                onPressed: () => _done(widget.remote.showStageMessage(_stage.text.trim()), 'Stage message sent'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _card(BuildContext context, HostMessage m) {
    final theme = Theme.of(context);
    final preview = m.preview(_values(m));
    return Card.outlined(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(m.name, style: theme.textTheme.titleSmall),
            if (preview.isNotEmpty && preview != m.name)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(preview, style: theme.textTheme.bodySmall),
              ),
            for (final t in m.textTokens)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextField(
                  controller: _field(m, t),
                  decoration: InputDecoration(labelText: t.name, isDense: true),
                ),
              ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => _done(widget.remote.hideMessage(m), 'Hiding "${m.name}"'),
                  child: const Text('Hide'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () => _done(widget.remote.showMessage(m, _values(m)), 'Showing "${m.name}"'),
                  child: const Text('Show'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
