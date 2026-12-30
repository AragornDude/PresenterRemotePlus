<img src="assets/icon/icon-source.jpg" width="96" alt="PresenterRemote+ logo" align="right">

# PresenterRemote+

A fast Android remote for ProPresenter, talking directly to the host — no
helper app on the host. Two host versions are supported:

| Version in the app   | Protocol                                      | Default port | Password |
|----------------------|-----------------------------------------------|--------------|----------|
| ProPresenter 17–18   | HTTP API (`/v1/...`), written against the 17.1 API docs | 50001 | none |
| ProPresenter 6       | legacy remote WebSocket (`ws://host:port/remote`) | 60152    | controller password |

## Installing on a phone

Download the APK from the [latest release](https://github.com/AragornDude/PresenterRemotePlus/releases/latest),
or let [Obtainium](https://github.com/ImranR98/Obtainium) keep it up to date:
in Obtainium tap **Add App**, paste
`https://github.com/AragornDude/PresenterRemotePlus` and tap **Add**.
New releases then show up as updates.

## Running

```bash
flutter pub get
flutter test                      # unit + end-to-end tests against a mock host
flutter run                       # with a phone attached (USB debugging on)
flutter build apk --release       # sideloadable APK
```

### No ProPresenter machine handy?

```bash
dart run tool/mock_api_server.dart --simulate    # ProPresenter 17/18, port 50001
dart run tool/mock_pro6_server.dart --simulate   # ProPresenter 6, port 60152
```

The API mock follows the 17.1 documentation's response shapes and pushes
live-slide changes over the chunked `slide_index` stream.

This starts a fake Pro6 host (password `control`), advertises it over
Bonjour (needs Avahi; `--no-bonjour` to skip) and prints its `ws://…`
addresses. The phone should list it under "Found on this network". `--simulate` acts as a second
operator: it moves the live slide every 8 s and edits a slide every 30 s.

### Host setup

- **ProPresenter 17/18:** Settings → Network: enable **Network** and note the
  port. No password.
- **ProPresenter 6:** Preferences → Network: enable **Network** and
  **ProPresenter Remote**, enable **Controller**, and note the port and
  controller password.

If a host uses a port other than the defaults, add it under Settings →
Searchable ports so the network search finds it.

## Architecture

```
lib/
  core/
    protocol/   commands.dart / events.dart — version-agnostic messages
                protocol.dart  — ProtocolVersion + ProtocolAdapter interface
                pro6_protocol.dart — the only file that knows Pro6 JSON
                rest_api.dart  — HTTP API (17/18) decoding, pure and isolate-safe
    network/    host_connection.dart — HostConnection interface + Pro6 WebSocket
                rest_connection.dart — HTTP API: requests, live stream, reconnect
                host_discovery.dart  — Bonjour + subnet scan with version probe
                parser_worker.dart   — background isolate: all JSON/base64 decoding
    cache/      cache_store.dart     — Hive boxes, LRU, serialised merges
                presentation_diff.dart — pure delta computation
    models/
  state/        remote_controller.dart — session: lists, fetch queue, live slide, polling
                presentation_controller.dart — optimistic open → sync → delta
  ui/
tool/mock_api_server.dart   tool/mock_pro6_server.dart
```

**Two transports, one contract.** UI and state code only build
`RemoteCommand`s and consume `HostEvent`s. `HostConnection(host)` returns the
Pro6 WebSocket connection or the HTTP API connection for the host's version.

**HTTP API specifics (17/18).** Presentations are addressed by UUID (playlist
items point at their presentation's UUID). Live changes by other operators
arrive over `GET /v1/presentation/slide_index?chunked=true`; polling backs it
up. Thumbnails are one request per slide, so the app downloads only those of
slides whose content changed since they were cached.

**Threading.** Every incoming payload (WebSocket frame or HTTP body) is
handed as a raw string to one long-lived parser isolate. The UI isolate only receives typed, decoded
events (thumbnail bytes included), so the UI never stalls on big payloads.

**Optimistic UI.** Opening a presentation renders from Hive synchronously,
then requests fresh data. The diff writes only changed slides/thumbnails and
the screen rebuilds only if something actually changed. Tapping a slide
highlights it immediately; the host's broadcast or the next poll corrects it.

**Multiple operators.** The host broadcasts triggers to every remote; in
addition the app polls the live slide (default 2 s), the live presentation,
the open presentation (20 s) and the library/playlists (60 s). All intervals
are in Settings.

**Offline.** Library, playlists and every viewed presentation are cached.
"Cache all for offline use" on a playlist pre-downloads every song in it.
Commands are never queued while disconnected — a stale "Next" replayed
mid-service would be worse than a dropped one.

**Discovery.** The hosts screen finds hosts two ways while it is open:
Bonjour (`_pro6proremote._tcp`, Pro6 only, any port) and a scan of the
phone's Wi-Fi /24 on 60152, 50001 and the user's searchable ports. Each open
port is identified with `GET /version` (17/18; also gives the machine name)
or a WebSocket upgrade on `/remote` (Pro6). The scan never logs in or
changes anything. Discovery stops while a host is in use.

**Request attribution.** Pro6 has no request ids and answers
`presentationRequest` with `action: presentationCurrent`, without echoing
the path. The app therefore keeps exactly one presentation request in flight.

## Releasing

```bash
tool/release.sh 1.2.0 "What changed"
```

This bumps the version in `pubspec.yaml`, runs the tests, builds the APK,
checks its signature, commits, tags `v1.2.0`, pushes and publishes a GitHub
release with the APK attached. It needs the GitHub CLI (`gh auth login`)
and the release signing key:

- `android/key.properties` (git-ignored) points at the keystore:
  ```properties
  storeFile=/path/to/presenter-remote-plus.jks
  storePassword=…
  keyAlias=presenterremoteplus
  keyPassword=…
  ```
- **Back up the keystore and its password.** Android only accepts an update
  signed with the same key as the installed app; if the key is lost, every
  phone has to uninstall and reinstall (losing its saved hosts).
- Without `key.properties`, release builds use the debug key, so a fresh
  clone still builds. Those APKs can't update the published app.

## Adding a version

`ProtocolVersion` in `protocol.dart` lists versions with their transport,
default port and optional Bonjour type. A new HTTP API version needs only an
enum value; a legacy WebSocket version also needs a `ProtocolAdapter`
(extend `Pro6Protocol`) returned from `adapterFor`.

## To verify against a real ProPresenter 17/18 host

Written against the 17.1 API documentation; where docs and real hosts are
known to differ, both forms are accepted. Worth confirming:

- the live slide stream (`slide_index?chunked=true`) pushes changes
- whether `/v1/presentation/{uuid}` is wrapped in `{"presentation": …}`
  (both are handled)
- playlist items open with their `presentation_info.presentation_uuid`
- triggering by presentation UUID from a playlist also advances
  ProPresenter's own playlist selection
- media items play via `/v1/playlist/{uuid}/{index}/trigger`, using the
  item's `id.index` (hidden items count)
- Messages: `POST /v1/message/{id}/trigger` with text tokens filled in and
  timer/clock tokens sent back unchanged
- media previews: `/v1/playlist/{uuid}/{index}/thumbnail/0` (newer docs;
  not in 17.1's). Without it the app falls back to
  `/v1/playlist/active/presentation/{index}/thumbnail/0`, which only covers
  the playlist currently active in ProPresenter

Commands the host refuses are shown to the operator with the HTTP status
(e.g. `Stage message: ProPresenter answered 400`), so these are easy to
diagnose on a real host.

## To verify against a real Pro6 host

These come from community protocol docs and are isolated in
`pro6_protocol.dart`:

- clear action names (`clearText` for slide, `clearVideo` for background)
- `stageDisplaySendMessage` / `stageDisplayHideMessage`
- the meaning of `presentationSlideQuality` and whether `0` omits images
- whether `controller` is reported in the auth reply
- the Bonjour service type `_pro6proremote._tcp` (`ProtocolVersion.bonjourType`);
  if wrong, the default-port scan still finds the host, just without its name

## License and trademarks

BSD 3-Clause; see [LICENSE](LICENSE).

ProPresenter is a trademark of Renewed Vision, LLC. This is an independent
project, not affiliated with or endorsed by Renewed Vision. The name is used
only to describe which software this app works with.
