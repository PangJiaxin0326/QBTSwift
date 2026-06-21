# Torrent Engine Boundary Inventory

## Upstream Reference

- `qBittorrent/src/base/bittorrent/session.h`
- `qBittorrent/src/base/bittorrent/sessionimpl.cpp`
- `qBittorrent/src/base/bittorrent/torrent.h`
- `qBittorrent/src/base/bittorrent/torrentimpl.cpp`
- `qBittorrent/src/gui/mainwindow.cpp`

## Swift Target

- `QBTSwift/TorrentEngine/TorrentEngineServicing.swift`
- `QBTSwift/TorrentEngine/TorrentKit/TorrentKitTorrentEngine.swift`
- `QBTSwift/TorrentEngine/TorrentKit/TorrentKitMapping.swift`
- `QBTSwift/TorrentEngine/Fakes/FakeTorrentEngine.swift`
- `TorrentKit/` (standalone pure-Swift BitTorrent engine package; see `TorrentKit/DESIGN.md`)
- `QBTSwift/ViewModels/MainWindowViewModel.swift`
- `QBTSwift/App/AppEnvironment.swift`

## Public Surface

- `TorrentEngineServicing` is the Swift-facing torrent engine contract used by the
  app and view models.
- `AddMagnetRequest` and `AddTorrentFileEngineRequest` describe add requests as
  pure Swift values, with no C++ or libtorrent types anywhere in the app.
- `TorrentEngineEvent`, `TorrentEngineRejection`, and `TorrentEngineError` keep
  engine outcomes Swift-native.
- `TorrentKitTorrentEngine` is the live implementation: it adapts the `TorrentKit`
  package's `Session` actor to `TorrentEngineServicing`. `TorrentKitMapping`
  converts `TorrentKit` value types (`TorrentStatus`, `SessionEvent`,
  `SessionConfiguration`, `InfoHash`, …) to and from the app's `TorrentSnapshot`,
  `TorrentEngineEvent`, and settings types.

## Engine (TorrentKit)

The BitTorrent protocol implementation lives entirely in the in-tree `TorrentKit`
SwiftPM package — a from-scratch, pure-Swift engine with **no libtorrent, no
Boost, and no C++**. It is built on Apple first-party frameworks only (`Network`,
`CryptoKit`, `Foundation`). Scope: bencode, metainfo/magnet parsing, multi-file
piece storage, fast-resume, torrent creation, HTTP(S) + UDP (BEP-15) trackers,
mainline DHT (BEP-5), the BEP-3 peer wire protocol with BEP-10/BEP-9 metadata
exchange, a piece picker, and an actor `Session` orchestrator. See
`TorrentKit/DESIGN.md` for the module map and per-BEP details.

> History: earlier phases used an Objective-C++ bridge to Homebrew
> libtorrent-rasterbar (`TorrentEngine/Libtorrent/`). That bridge — and the
> libtorrent/Boost build settings — were removed when TorrentKit replaced it.
> Other inventory docs that still name `LibtorrentTorrentEngine`,
> `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests`
> describe that historical bridge era.

## Behavior

- Retained: add magnet, add `.torrent` file, refresh active statuses, start, force
  start, pause/stop, remove, queue movement, per-torrent speed limits, selected
  transfer persistence, and stale status suppression after removal. Normal
  add/start uses queued auto-management; force start disables it; pause clears it
  so queued, forced, and user-stopped torrents stay behaviorally distinct.
- Native (newly real in TorrentKit, previously `.unimplemented` in the bridge era):
  rename, set location, force recheck, and force reannounce.
- Intentionally contained: peer-wire/tracker/DHT/metadata protocol work,
  info-hash normalization, state mapping, and progress/rate/ETA calculation all
  stay inside the `TorrentKit` package, behind its `Session` API.

## Tests

- `TorrentKit/Tests/TorrentKitTests/` (engine unit + loopback integration tests,
  including the create→seed→download→verify self-test)
- `QBTSwiftTests/TorrentEngine/TorrentKitTorrentEngineTests.swift`
- `QBTSwiftTests/TorrentEngine/TorrentKitMappingTests.swift`
- `QBTSwiftTests/TorrentEngine/FakeTorrentEngineTests.swift`
- `QBTSwiftTests/ViewModels/MainWindowViewModelTests.swift`

## Out of Scope

TorrentKit deliberately omits µTP, message-stream encryption (BEP-8), PEX, local
service discovery, web seeds (BEP-19), and NAT-PMP/UPnP port mapping. Inbound
connections are best-effort; downloads proceed over outbound TCP to tracker/DHT
discovered peers. Real share/seeding-time stop enforcement beyond the stored
rules remains a domain-layer concern.
