import 'commands.dart';
import 'events.dart';
import 'pro6_protocol.dart';

export 'commands.dart';
export 'events.dart';

/// How the app talks to a host.
enum ProtocolTransport {
  /// Legacy remote protocol: one WebSocket, JSON messages, password login.
  legacyWebSocket,

  /// ProPresenter's HTTP API (`/v1/...`, 7.9 and later, including 17 and 18).
  /// No password.
  restApi,
}

/// ProPresenter versions the app can talk to.
///
/// To add a legacy-WebSocket version: add a value here, implement
/// [ProtocolAdapter] (extend [Pro6Protocol], override what differs) and
/// return it from [adapterFor]. HTTP API hosts all share
/// `RestHostConnection`. Nothing in the UI, state or cache layers changes.
enum ProtocolVersion {
  pro6(
    'ProPresenter 6',
    ProtocolTransport.legacyWebSocket,
    bonjourType: '_pro6proremote._tcp',
    defaultPort: 60152,
  ),
  api(
    'ProPresenter 17–18',
    ProtocolTransport.restApi,
    // No Bonjour type is documented for the HTTP API; the network scan's
    // `GET /version` probe finds these hosts (and their names) instead.
    bonjourType: null,
    defaultPort: 50001,
  );

  const ProtocolVersion(this.label, this.transport, {required this.bonjourType, required this.defaultPort});
  final String label;
  final ProtocolTransport transport;

  /// Bonjour (mDNS) service type the host advertises its remote under, if any.
  final String? bonjourType;

  /// Port prefilled for new hosts and probed by the network scan.
  final int defaultPort;

  bool get needsPassword => transport == ProtocolTransport.legacyWebSocket;

  /// What to tell the user about enabling the remote on the host.
  String get setupHint => switch (this) {
        pro6 => 'On the host: Preferences → Network, enable Network, '
            'ProPresenter Remote and Controller. Use the port and controller '
            'password shown there.',
        api => 'On the host: Settings → Network, enable Network. Use the port '
            'shown there. Works with ProPresenter 7.9 and later.',
      };
}

/// Translates between version-agnostic commands/events and one ProPresenter
/// version's legacy WebSocket wire format.
///
/// [decode] runs inside the parser isolate, so implementations must be
/// stateless and must not touch Flutter APIs.
abstract interface class ProtocolAdapter {
  ProtocolVersion get version;

  /// WebSocket path, e.g. `/remote`.
  String get endpointPath;

  bool supports(RemoteCommand command);

  /// Encodes [command] as a JSON-serialisable map.
  /// Throws [UnsupportedError] when [supports] is false.
  Map<String, Object?> encode(RemoteCommand command);

  HostEvent decode(Map<String, dynamic> json);
}

/// Legacy WebSocket adapter for [version]. Only valid for
/// [ProtocolTransport.legacyWebSocket] versions.
ProtocolAdapter adapterFor(ProtocolVersion version) => switch (version) {
      ProtocolVersion.pro6 => const Pro6Protocol(),
      ProtocolVersion.api => throw ArgumentError('${version.label} uses the HTTP API, not a WebSocket adapter'),
    };
