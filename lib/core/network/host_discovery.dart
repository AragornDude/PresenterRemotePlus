// Finds ProPresenter hosts on the local network so the user only has to
// enter the password.
//
// Two sources, merged by address:port:
//  * Bonjour (mDNS), for versions that advertise their remote (Pro6). Gives
//    the computer's name and any port. Continuous while running.
//  * A scan of the phone's /24 subnet on every version's default port plus
//    the user's searchable ports. Each open port is identified by probing:
//    `GET /version` (HTTP API, 17/18; also returns the machine's name), then
//    a WebSocket upgrade on `/remote` (Pro6). Run once per start()/refresh().
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:nsd/nsd.dart' as nsd;

import '../protocol/protocol.dart';
import '../protocol/rest_api.dart';

/// What a probe found on a port.
typedef ProbeResult = ({ProtocolVersion version, String? name});

enum DiscoverySource { bonjour, scan }

@immutable
class DiscoveredHost {
  const DiscoveredHost({
    required this.name,
    required this.address,
    required this.port,
    required this.version,
    required this.source,
  });

  /// Computer name (Bonjour or `/version`), or the address if unknown.
  final String name;
  final String address;
  final int port;
  final ProtocolVersion version;
  final DiscoverySource source;

  String get key => '$address:$port';

  /// True when [name] is a real machine name rather than the address.
  bool get hasName => name != address;

  @override
  bool operator ==(Object other) =>
      other is DiscoveredHost &&
      other.name == name &&
      other.key == key &&
      other.version == version &&
      other.source == source;

  @override
  int get hashCode => Object.hash(name, key, version, source);

  @override
  String toString() => 'DiscoveredHost($name, $key, ${version.name}, ${source.name})';
}

/// A Bonjour browser for one service type. Abstracted so tests can fake it.
abstract interface class BonjourBrowser {
  /// Starts browsing; calls [onFound]/[onLost] as services come and go.
  Future<void> start(
    ProtocolVersion version, {
    required void Function(DiscoveredHost) onFound,
    required void Function(DiscoveredHost) onLost,
  });

  Future<void> stop();
}

/// Android NsdManager (via package:nsd).
class NsdBonjourBrowser implements BonjourBrowser {
  nsd.Discovery? _discovery;

  @override
  Future<void> start(
    ProtocolVersion version, {
    required void Function(DiscoveredHost) onFound,
    required void Function(DiscoveredHost) onLost,
  }) async {
    final discovery = _discovery = await nsd.startDiscovery(
      version.bonjourType!,
      ipLookupType: nsd.IpLookupType.v4,
    );
    discovery.addServiceListener((service, status) {
      final host = _toHost(service, version);
      if (host == null) return;
      status == nsd.ServiceStatus.found ? onFound(host) : onLost(host);
    });
  }

  static DiscoveredHost? _toHost(nsd.Service s, ProtocolVersion version) {
    final ipv4 = s.addresses?.where((a) => a.type == InternetAddressType.IPv4);
    final address = (ipv4 != null && ipv4.isNotEmpty) ? ipv4.first.address : s.host;
    if (address == null || s.port == null) return null;
    return DiscoveredHost(
      name: s.name ?? address,
      address: address,
      port: s.port!,
      version: version,
      source: DiscoverySource.bonjour,
    );
  }

  @override
  Future<void> stop() async {
    final d = _discovery;
    _discovery = null;
    if (d != null) await nsd.stopDiscovery(d);
  }
}

class HostDiscovery {
  HostDiscovery({
    BonjourBrowser Function()? bonjour,
    Future<List<String>> Function()? scanCandidates,
    List<int>? scanPorts,
    List<int> extraPorts = const [],
    this.versions = ProtocolVersion.values,
    this.probeTimeout = const Duration(milliseconds: 700),
    this.parallelProbes = 128,
  })  : _newBrowser = bonjour ?? NsdBonjourBrowser.new,
        _scanCandidates = scanCandidates ?? localSubnetAddresses,
        scanPorts = scanPorts ?? defaultScanPorts(extraPorts);

  /// Every version's default port, then [extra] (the user's searchable ports).
  static List<int> defaultScanPorts([List<int> extra = const []]) =>
      {for (final v in ProtocolVersion.values) v.defaultPort, ...extra}.toList();

  final List<ProtocolVersion> versions;
  final Duration probeTimeout;
  final int parallelProbes;

  /// Ports probed on every address by the subnet scan.
  final List<int> scanPorts;
  final BonjourBrowser Function() _newBrowser;
  final Future<List<String>> Function() _scanCandidates;

  /// Hosts currently known, Bonjour-named entries first.
  final ValueNotifier<List<DiscoveredHost>> hosts = ValueNotifier(const []);

  /// True while a subnet scan is running.
  final ValueNotifier<bool> scanning = ValueNotifier(false);

  final Map<String, DiscoveredHost> _bonjour = {};
  final Map<String, DiscoveredHost> _scanned = {};
  final List<BonjourBrowser> _browsers = [];
  int _generation = 0;
  bool _disposed = false;

  /// Starts Bonjour browsing and one subnet scan.
  Future<void> start() async {
    if (_browsers.isEmpty) {
      for (final v in versions.where((v) => v.bonjourType != null)) {
        try {
          final browser = _newBrowser();
          await browser.start(
            v,
            onFound: (h) => _update(() => _bonjour[h.key] = h),
            onLost: (h) => _update(() => _bonjour.remove(h.key)),
          );
          _browsers.add(browser);
        } catch (e) {
          // No plugin (tests, desktop) or NSD unavailable: the scan still works.
          debugPrint('Bonjour browse for ${v.bonjourType} failed: $e');
        }
      }
    }
    await refresh();
  }

  /// Re-runs the subnet scan, dropping scan results that no longer answer.
  Future<void> refresh() async {
    if (_disposed) return;
    final generation = ++_generation;
    scanning.value = true;
    try {
      final candidates = await _scanCandidates();
      final found = <String, DiscoveredHost>{};
      final jobs = [
        for (final port in scanPorts)
          for (final a in candidates) (address: a, port: port),
      ];
      var next = 0;
      Future<void> worker() async {
        while (next < jobs.length && generation == _generation && !_disposed) {
          final job = jobs[next++];
          final result = await probe(job.address, job.port, timeout: probeTimeout);
          if (result != null && versions.contains(result.version)) {
            final host = DiscoveredHost(
              name: result.name ?? job.address,
              address: job.address,
              port: job.port,
              version: result.version,
              source: DiscoverySource.scan,
            );
            found[host.key] = host;
            // Show hits as they arrive rather than at the end of the scan.
            if (generation == _generation) _update(() => _scanned[host.key] = host);
          }
        }
      }

      await Future.wait([for (var i = 0; i < parallelProbes; i++) worker()]);
      if (generation == _generation) {
        _update(() => _scanned
          ..clear()
          ..addAll(found));
      }
    } finally {
      if (generation == _generation && !_disposed) scanning.value = false;
    }
  }

  void _update(void Function() change) {
    if (_disposed) return;
    change();
    final merged = <String, DiscoveredHost>{..._scanned, ..._bonjour};
    final list = merged.values.toList()
      ..sort((a, b) {
        if (a.hasName != b.hasName) return a.hasName ? -1 : 1;
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    if (!listEquals(list, hosts.value)) hosts.value = List.unmodifiable(list);
  }

  Future<void> dispose() async {
    _disposed = true;
    _generation++;
    final browsers = List.of(_browsers);
    _browsers.clear();
    for (final b in browsers) {
      try {
        await b.stop();
      } catch (_) {}
    }
    hosts.dispose();
    scanning.dispose();
  }

  /// Identifies what (if anything) answers on [address]:[port]: the HTTP API
  /// (`GET /version`, which also names the machine) or the Pro6 remote
  /// WebSocket. Never logs in; connections are closed straight away.
  static Future<ProbeResult?> probe(
    String address,
    int port, {
    Duration timeout = const Duration(milliseconds: 700),
  }) async {
    final version = await _httpExchange(address, port, timeout, 'GET /version HTTP/1.1\r\n'
        'Host: $address:$port\r\n'
        'Accept: application/json\r\n'
        'Connection: close\r\n'
        '\r\n');
    if (version == _closed) return null; // nothing listening
    if (version != null && RegExp(r'^HTTP/1\.[01] 200\b').hasMatch(version)) {
      final body = httpBody(version);
      if (body != null) {
        try {
          final info = RestApi.decodeVersion(body);
          if (info != null) {
            return (version: ProtocolVersion.api, name: info.name.isEmpty ? null : info.name);
          }
        } catch (_) {
          // Not JSON: not the API. Fall through to the WebSocket check.
        }
      }
    }
    final ws = await _httpExchange(address, port, timeout, 'GET /remote HTTP/1.1\r\n'
        'Host: $address:$port\r\n'
        'Upgrade: websocket\r\n'
        'Connection: Upgrade\r\n'
        'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n'
        'Sec-WebSocket-Version: 13\r\n'
        '\r\n', headersOnly: true);
    if (ws != null && ws != _closed && RegExp(r'^HTTP/1\.[01] 101\b').hasMatch(ws)) {
      return (version: ProtocolVersion.pro6, name: null);
    }
    return null;
  }

  static const _closed = '\u0000closed';

  /// Sends [request] and returns the response text (headers only, or until
  /// the server closes, capped at 16 KB), null on a timeout or junk, or
  /// [_closed] if the port refused the connection.
  static Future<String?> _httpExchange(
    String address,
    int port,
    Duration timeout,
    String request, {
    bool headersOnly = false,
  }) async {
    Socket? socket;
    try {
      socket = await Socket.connect(address, port, timeout: timeout);
    } catch (_) {
      return _closed;
    }
    try {
      socket.write(request);
      final buffer = StringBuffer();
      await for (final chunk in socket.timeout(timeout)) {
        buffer.write(latin1.decode(chunk));
        final text = buffer.toString();
        if (headersOnly && text.contains('\r\n\r\n')) return text;
        if (!headersOnly && _complete(text)) return text;
        if (text.length > 16384) return null;
      }
      return buffer.toString();
    } catch (_) {
      return null;
    } finally {
      socket.destroy();
    }
  }

  /// True once [text] holds a whole response (Content-Length or chunked).
  static bool _complete(String text) {
    final end = text.indexOf('\r\n\r\n');
    if (end < 0) return false;
    final headers = text.substring(0, end);
    if (_isChunked(headers)) return text.endsWith('0\r\n\r\n');
    final m = RegExp(r'^content-length:\s*(\d+)', caseSensitive: false, multiLine: true).firstMatch(headers);
    return m != null && text.length - end - 4 >= int.parse(m.group(1)!);
  }

  static bool _isChunked(String headers) =>
      RegExp(r'^transfer-encoding:\s*chunked', caseSensitive: false, multiLine: true).hasMatch(headers);

  /// The body of a raw HTTP/1.1 response, de-chunking if needed; null if
  /// malformed.
  @visibleForTesting
  static String? httpBody(String response) {
    final end = response.indexOf('\r\n\r\n');
    if (end < 0) return null;
    final body = response.substring(end + 4);
    if (!_isChunked(response.substring(0, end))) return body;
    final out = StringBuffer();
    var i = 0;
    while (true) {
      final lineEnd = body.indexOf('\r\n', i);
      if (lineEnd < 0) return null;
      final size = int.tryParse(body.substring(i, lineEnd).split(';').first.trim(), radix: 16);
      if (size == null) return null;
      if (size == 0) return out.toString();
      final start = lineEnd + 2;
      if (start + size > body.length) return null;
      out.write(body.substring(start, start + size));
      i = start + size + 2; // skip the chunk's trailing CRLF
    }
  }

  /// Every other address in the /24 of each private IPv4 LAN interface.
  static Future<List<String>> localSubnetAddresses() async {
    final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    final result = <String>{};
    for (final iface in interfaces) {
      if (_ignoredInterface(iface.name)) continue;
      for (final addr in iface.addresses) {
        final b = addr.rawAddress;
        if (!_isPrivate(b)) continue;
        for (var i = 1; i < 255; i++) {
          if (i == b[3]) continue;
          result.add('${b[0]}.${b[1]}.${b[2]}.$i');
        }
      }
    }
    return result.toList();
  }

  /// Cellular, VPN and container interfaces never hold a ProPresenter host.
  static bool _ignoredInterface(String name) => const [
        'rmnet', 'ccmni', 'v4-', 'tun', 'ppp', 'docker', 'br-', 'veth', 'virbr', 'lo',
      ].any(name.startsWith);

  static bool _isPrivate(List<int> b) =>
      b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
      (b[0] == 192 && b[1] == 168);
}
