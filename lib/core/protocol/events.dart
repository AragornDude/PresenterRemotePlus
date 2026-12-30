import 'dart:typed_data';

import '../models/host_message.dart';
import '../models/playlist.dart';
import '../models/presentation.dart';

/// Version-agnostic events decoded from host messages.
///
/// These are produced inside the parser isolate and sent to the UI isolate,
/// so they must stay plain data (no closures, ports or native resources).
sealed class HostEvent {
  const HostEvent();
}

final class AuthResult extends HostEvent {
  const AuthResult({
    required this.authenticated,
    required this.canControl,
    this.error,
    this.hostVersion,
  });

  final bool authenticated;

  /// False when the password only grants observe rights.
  final bool canControl;
  final String? error;
  final String? hostVersion;
}

/// One presentation in a host library.
final class LibraryEntry {
  const LibraryEntry({required this.id, required this.name, this.folder = ''});

  /// Identifier used to request/trigger it: a file path on Pro6, a UUID on
  /// the HTTP API.
  final String id;
  final String name;

  /// Library (or directory) it belongs to.
  final String folder;
}

final class LibraryReceived extends HostEvent {
  const LibraryReceived(this.entries);
  final List<LibraryEntry> entries;
}

final class PlaylistsReceived extends HostEvent {
  const PlaylistsReceived(this.playlists);
  final List<PlaylistNode> playlists;
}

final class PresentationReceived extends HostEvent {
  const PresentationReceived(this.presentation, {this.livePath});

  /// [Presentation.path] may be empty: legacy hosts don't always echo the
  /// requested path, so the caller attributes the response to its request.
  final Presentation presentation;

  /// Path of the presentation currently live on the host, when reported.
  final String? livePath;
}

final class SlideIndexReceived extends HostEvent {
  const SlideIndexReceived(this.index);
  final int index;
}

/// A slide was triggered, by this or any other connected client.
final class SlideTriggered extends HostEvent {
  const SlideTriggered({required this.index, this.path, this.name});
  final int index;
  final String? path;

  /// Presentation name, when the host reports it.
  final String? name;
}

/// A presentation request could not be answered (unknown presentation, or
/// nothing live for a current-presentation request). Lets the fetch queue
/// move on immediately instead of waiting for a timeout.
final class PresentationUnavailable extends HostEvent {
  const PresentationUnavailable({this.path});

  /// The requested path, or null for a current-presentation request.
  final String? path;
}

final class UnhandledEvent extends HostEvent {
  const UnhandledEvent(this.action);
  final String action;
}

final class ParseFailure extends HostEvent {
  const ParseFailure(this.message);
  final String message;
}

final class MessagesReceived extends HostEvent {
  const MessagesReceived(this.messages);
  final List<HostMessage> messages;
}

/// The host refused or failed a control command (trigger, clear, message…).
final class CommandFailed extends HostEvent {
  const CommandFailed(this.message);

  /// User-facing description, e.g. `Stage message: ProPresenter answered 400`.
  final String message;
}

/// Preview image for a playlist item; [bytes] is null when the host has none
/// (or can't serve one for this item).
final class PlaylistItemThumbnailReceived extends HostEvent {
  const PlaylistItemThumbnailReceived(this.itemId, this.bytes);
  final String itemId;
  final Uint8List? bytes;
}
