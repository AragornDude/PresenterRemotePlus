/// FNV-1a 64-bit hash. Fast, dependency-free, and stable across runs, which
/// makes it suitable for cache keys and change detection (not for security).
///
/// Dart's native `int` arithmetic wraps at 64 bits, which is what FNV needs.
int fnv1a64(String input) {
  var hash = 0xcbf29ce484222325;
  const prime = 0x100000001b3;
  for (var i = 0; i < input.length; i++) {
    hash ^= input.codeUnitAt(i);
    hash *= prime;
  }
  return hash;
}

/// [fnv1a64] as a fixed-width hex string, safe to use inside Hive keys.
String hashHex(String input) =>
    fnv1a64(input).toUnsigned(64).toRadixString(16).padLeft(16, '0');

/// [fnv1a64] truncated to 52 bits and never 0. Hive persists integers as
/// doubles, so anything wider than 2^53 would change after a round trip.
int storableHash(String input) => (fnv1a64(input) & 0xFFFFFFFFFFFFF) | 1;
