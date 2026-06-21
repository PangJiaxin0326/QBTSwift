> **TorrentKit migration note:** the libtorrent Objective-C++ bridge was replaced by the in-tree pure-Swift `TorrentKit` package. Mentions below of `LibtorrentTorrentEngine`, `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests` are historical (those files were deleted); the live engine is `TorrentKitTorrentEngine` over `TorrentKit/`. See `TorrentEngineBoundary.md` and `TorrentKit/DESIGN.md`.

# Fake Torrent Engine

## Upstream Reference

- No upstream qBittorrent files were inspected for this fake. It is test support for the Swift protocol surface only and does not model libtorrent internals.

## Swift Target

- `QBTSwift/TorrentEngine/TorrentEngineServicing.swift`
- `QBTSwift/TorrentEngine/Fakes/FakeTorrentEngine.swift`

## Public Surface

- `TorrentEngineServicing` defines async operations for adding magnets, starting, stopping, removing, reading snapshots, and subscribing to `AsyncStream<TorrentEngineEvent>`.
- `AddMagnetRequest`, `TorrentEngineEvent`, `TorrentEngineRejection`, and `TorrentEngineError` are Swift-native value/error types.
- `FakeTorrentEngine` is an in-memory actor with deterministic info-hash identifiers and buffered event streams.

## Behavior

- Retained for fake support: magnet `xt=urn:btih:` parsing, display-name and tracker extraction, duplicate rejection by info hash, command-driven snapshot state transitions, event publishing, stream cancellation cleanup, and explicit stream finish.
- Intentionally dropped: real libtorrent session behavior, metadata fetching, file layout, network activity, resume data, and bridge/C++ integration.
- Deferred: live bridge implementation and app UI wiring.

## Tests

- `QBTSwiftTests/TorrentEngine/FakeTorrentEngineTests.swift` covers add magnet, duplicate rejection, command events, stream cancellation, and stream finish.
