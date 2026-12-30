import '../protocol/protocol.dart';

/// A saved ProPresenter host machine.
class HostConfig {
  const HostConfig({
    required this.id,
    required this.name,
    required this.address,
    required this.port,
    required this.password,
    required this.version,
  });

  final String id;
  final String name;
  final String address;
  final int port;
  final String password;
  final ProtocolVersion version;

  String get displayAddress => '$address:$port';

  static String newId() =>
      DateTime.now().microsecondsSinceEpoch.toRadixString(36);

  HostConfig copyWith({
    String? name,
    String? address,
    int? port,
    String? password,
    ProtocolVersion? version,
  }) =>
      HostConfig(
        id: id,
        name: name ?? this.name,
        address: address ?? this.address,
        port: port ?? this.port,
        password: password ?? this.password,
        version: version ?? this.version,
      );

  Map<String, Object?> toMap() => {
        'id': id,
        'name': name,
        'address': address,
        'port': port,
        'password': password,
        'version': version.name,
      };

  factory HostConfig.fromMap(Map<dynamic, dynamic> m) => HostConfig(
        id: m['id'] as String,
        name: m['name'] as String? ?? '',
        address: m['address'] as String? ?? '',
        port: m['port'] as int? ?? ProtocolVersion.pro6.defaultPort,
        password: m['password'] as String? ?? '',
        version: ProtocolVersion.values.asNameMap()[m['version']] ??
            ProtocolVersion.pro6,
      );
}
