import 'package:material_ui/material_ui.dart';

import '../../core/network/host_connection.dart';
import '../../state/remote_controller.dart';

/// Slim status strip shown only when something needs the user's attention.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.remote});

  final RemoteController remote;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ConnectionStatus>(
      valueListenable: remote.status,
      builder: (context, status, _) {
        final scheme = Theme.of(context).colorScheme;
        final (String? text, Color? bg, bool retry) = switch (status.phase) {
          ConnectionPhase.connected when !status.canControl => (status.message, scheme.tertiaryContainer, false),
          ConnectionPhase.connected => (null, null, false),
          ConnectionPhase.idle || ConnectionPhase.connecting => ('Connecting to ${remote.host.displayAddress}…', scheme.secondaryContainer, false),
          ConnectionPhase.authenticating => ('Logging in…', scheme.secondaryContainer, false),
          ConnectionPhase.reconnecting => ('${status.message ?? 'Reconnecting…'}\nShowing cached data.', scheme.errorContainer, true),
          ConnectionPhase.authFailed => (status.message ?? 'Login failed', scheme.errorContainer, true),
        };
        return AnimatedSize(
          duration: const Duration(milliseconds: 200),
          child: text == null
              ? const SizedBox(width: double.infinity)
              : Material(
                  color: bg,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
                    child: Row(
                      children: [
                        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall)),
                        if (retry)
                          TextButton(onPressed: remote.connection.retryNow, child: const Text('Retry now')),
                      ],
                    ),
                  ),
                ),
        );
      },
    );
  }
}

/// Small coloured dot for the app bar.
class ConnectionDot extends StatelessWidget {
  const ConnectionDot({super.key, required this.remote});

  final RemoteController remote;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ConnectionStatus>(
      valueListenable: remote.status,
      builder: (context, status, _) {
        final color = switch (status.phase) {
          ConnectionPhase.connected => Colors.greenAccent,
          ConnectionPhase.authFailed || ConnectionPhase.reconnecting => Colors.redAccent,
          _ => Colors.amberAccent,
        };
        return Tooltip(
          message: status.phase.name,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Icon(Icons.circle, size: 12, color: color),
          ),
        );
      },
    );
  }
}
