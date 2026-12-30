import '../models/host_message.dart';

/// Version-agnostic commands the app can send to a ProPresenter host.
///
/// UI and state code only ever build these; a [ProtocolAdapter] translates
/// them into the wire format of a specific ProPresenter version.
sealed class RemoteCommand {
  const RemoteCommand();
}

final class Authenticate extends RemoteCommand {
  const Authenticate(this.password);
  final String password;
}

final class RequestLibrary extends RemoteCommand {
  const RequestLibrary();
}

final class RequestPlaylists extends RemoteCommand {
  const RequestPlaylists();
}

final class RequestPresentation extends RemoteCommand {
  const RequestPresentation({required this.path, required this.thumbnailQuality});
  final String path;
  final int thumbnailQuality;
}

/// Requests whatever presentation is currently live on the host.
final class RequestCurrentPresentation extends RemoteCommand {
  const RequestCurrentPresentation({required this.thumbnailQuality});
  final int thumbnailQuality;
}

final class RequestSlideIndex extends RemoteCommand {
  const RequestSlideIndex();
}

final class TriggerSlide extends RemoteCommand {
  const TriggerSlide({required this.path, required this.index});
  final String path;
  final int index;
}

/// Triggers an item of a playlist by its host index — how media, audio and
/// other non-presentation items are played.
final class TriggerPlaylistItem extends RemoteCommand {
  const TriggerPlaylistItem({required this.playlistId, required this.index, this.name = ''});
  final String playlistId;
  final int index;

  /// For error messages.
  final String name;
}

final class TriggerNext extends RemoteCommand {
  const TriggerNext();
}

final class TriggerPrevious extends RemoteCommand {
  const TriggerPrevious();
}

enum ClearTarget {
  all('Clear All'),
  slide('Slide'),
  background('Background'),
  props('Props'),
  audio('Audio'),
  telestrator('Telestrator'),
  toLogo('Logo'),
  messages('Messages'),
  announcements('Announcements'),
  videoInput('Video Input');

  const ClearTarget(this.label);
  final String label;
}

final class Clear extends RemoteCommand {
  const Clear(this.target);
  final ClearTarget target;
}

final class ShowStageMessage extends RemoteCommand {
  const ShowStageMessage(this.text);
  final String text;
}

final class HideStageMessage extends RemoteCommand {
  const HideStageMessage();
}

/// Asks for the messages configured in ProPresenter's Messages.
final class RequestMessages extends RemoteCommand {
  const RequestMessages();
}

/// Shows a ProPresenter message on the audience screens, filling its text
/// tokens from [values] (token name → text).
final class ShowMessage extends RemoteCommand {
  const ShowMessage(this.message, this.values);
  final HostMessage message;
  final Map<String, String> values;
}

final class HideMessage extends RemoteCommand {
  const HideMessage(this.message);
  final HostMessage message;
}

/// Asks for the preview image of a non-presentation playlist item (media,
/// audio, …). Answered with [PlaylistItemThumbnailReceived].
final class RequestPlaylistItemThumbnail extends RemoteCommand {
  const RequestPlaylistItemThumbnail({
    required this.playlistId,
    required this.index,
    required this.itemId,
    required this.quality,
  });
  final String playlistId;

  /// The host's index of the item in the playlist (hidden items count).
  final int index;
  final String itemId;
  final int quality;
}
