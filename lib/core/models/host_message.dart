/// A message set up in ProPresenter's Messages (shown on audience screens),
/// as listed by the HTTP API.
///
/// Plain data so it can be decoded on the parser isolate.
class HostMessage {
  const HostMessage({required this.id, required this.name, required this.template, required this.tokens});

  final String id;
  final String name;

  /// The message text with `{token}` placeholders, e.g. `Parent of {Number}`.
  final String template;
  final List<MessageToken> tokens;

  /// Text tokens the operator fills in before showing the message.
  Iterable<MessageToken> get textTokens => tokens.where((t) => t.isText);

  /// [template] with each text token replaced by its value in [values]
  /// (or its default text).
  String preview(Map<String, String> values) {
    var out = template;
    for (final t in textTokens) {
      out = out.replaceAll('{${t.name}}', values[t.name] ?? t.text);
    }
    return out;
  }
}

class MessageToken {
  const MessageToken({required this.name, required this.isText, this.text = '', required this.rawJson});

  final String name;

  /// Text tokens take operator input; timer and clock tokens are sent back
  /// to the host unchanged.
  final bool isText;

  /// Default text for a text token.
  final String text;

  /// The token exactly as the host described it (JSON), for sending back.
  final String rawJson;
}
