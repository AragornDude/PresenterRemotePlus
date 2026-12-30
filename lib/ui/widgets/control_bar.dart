import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/network/host_connection.dart';
import '../../state/remote_controller.dart';
import 'sheets.dart';

/// Persistent bottom bar: Previous, Clear, Messages, Next.
class ControlBar extends StatelessWidget {
  const ControlBar({super.key, required this.remote});

  final RemoteController remote;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ConnectionStatus>(
      valueListenable: remote.status,
      builder: (context, status, _) {
        final enabled = status.isConnected && status.canControl;
        return Material(
          color: Theme.of(context).colorScheme.surfaceContainer,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: _BigButton(
                      icon: Icons.chevron_left,
                      label: 'Prev',
                      onPressed: enabled ? () => _run(context, remote.previous()) : null,
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.layers_clear),
                    onPressed: enabled ? () => showClearSheet(context, remote) : null,
                  ),
                  IconButton.filledTonal(
                    tooltip: 'Messages',
                    icon: const Icon(Icons.chat_bubble_outline),
                    onPressed: enabled
                        ? () => remote.canUseMessages
                            ? showMessagesSheet(context, remote)
                            : showStageMessageSheet(context, remote)
                        : null,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: _BigButton(
                      icon: Icons.chevron_right,
                      label: 'Next',
                      primary: true,
                      onPressed: enabled ? () => _run(context, remote.next()) : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  static void _run(BuildContext context, bool sent) {
    if (sent) {
      HapticFeedback.lightImpact();
    } else {
      showNotSent(context);
    }
  }
}

void showNotSent(BuildContext context) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(
      content: Text('Not connected to the host — command not sent'),
      duration: Duration(milliseconds: 1500),
    ));
}

class _BigButton extends StatelessWidget {
  const _BigButton({required this.icon, required this.label, this.onPressed, this.primary = false});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size.fromHeight(56)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
    );
    final child = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [Icon(icon, size: 30), const SizedBox(width: 4), Text(label, style: const TextStyle(fontSize: 17))],
    );
    return primary
        ? FilledButton(style: style, onPressed: onPressed, child: child)
        : FilledButton.tonal(style: style, onPressed: onPressed, child: child);
  }
}
