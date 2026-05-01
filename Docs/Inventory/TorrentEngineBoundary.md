# Torrent Engine Boundary Inventory

## Upstream Reference

- `qBittorrent/src/base/bittorrent/session.h`
- `qBittorrent/src/base/bittorrent/sessionimpl.cpp`
- `qBittorrent/src/base/bittorrent/torrent.h`
- `qBittorrent/src/base/bittorrent/torrentimpl.cpp`
- `qBittorrent/src/gui/mainwindow.cpp`

## Swift Target

- `QBTSwift/TorrentEngine/TorrentEngineServicing.swift`
- `QBTSwift/TorrentEngine/Libtorrent/LibtorrentTorrentEngine.swift`
- `QBTSwift/TorrentEngine/Fakes/FakeTorrentEngine.swift`
- `QBTSwift/ViewModels/MainWindowViewModel.swift`
- `QBTSwift/App/AppEnvironment.swift`

## Public Surface

- `TorrentEngineServicing` is the Swift-facing torrent engine contract used by the app and view models.
- `AddMagnetRequest` and `AddTorrentFileEngineRequest` describe add requests without exposing libtorrent or Objective-C++ types.
- `TorrentEngineEvent`, `TorrentEngineRejection`, and `TorrentEngineError` keep engine outcomes Swift-native.
- `LibtorrentTorrentEngine` contains the bridge-facing `LibtorrentDownloadEvent` mapping and owns live snapshot refresh and bridge-backed workflow commands.

## Behavior

- Retained: add magnet, add `.torrent` file, refresh active statuses, start, force start, pause/stop, remove, queue movement, per-torrent speed limits, selected transfer persistence, stale status suppression after removal, and local deletion fallback when a completed torrent's native handle is already gone. Normal add/start uses libtorrent auto-management, force start explicitly disables it, and pause clears auto-management so queued, forced, and user-stopped torrents stay behaviorally distinct.
- Intentionally contained: libtorrent event parsing, info-hash normalization, state mapping, progress/rate/ETA calculation, and bridge command calls stay under `TorrentEngine/Libtorrent`.
- Deferred: remaining non-session torrent mutations, real qBittorrent-style share/seeding stop enforcement, peer/content/tracker mutation, and resume-data policy. The older bridge-era `AddTorrentService`/`TorrentRemovalService` wrappers have been removed; add/remove now goes through `TorrentEngineServicing`.

## Tests

- `QBTSwiftTests/TorrentEngine/LibtorrentTorrentEngineTests.swift`
- `QBTSwiftTests/TorrentEngine/FakeTorrentEngineTests.swift`
- `QBTSwiftTests/ViewModels/AddMagnetViewModelTests.swift`
- `QBTSwiftTests/ViewModels/MainWindowViewModelTests.swift`

The regressions `removeFinishedTorrentFallsBackToLocalDeleteWhenEngineHandleIsMissing`, `actorDoesNotResurrectTorrentWhenStartCompletesAfterRemoval`, `actorWorkflowCommandsBridgeForceQueueAndLimitsWhenSupported`, `mapperPreservesForcedStartAndPausedAutoManagedState`, `actorRefreshPreservesForcedStartFromBridgeFlags`, `actorPauseAndRefreshClearPreviousForcedStartState`, `liveStatusRefreshClearsForcedQueueStateForStoppedSnapshots`, and `startupAndRefreshDoNotRestoreForcedQueueForStoppedServiceSnapshot` cover completed-handle removal, actor reentrancy, live bridge-backed force/queue/limit commands, pause auto-management state, force-start refresh persistence, and force-start-to-pause clearing through engine, live view-model, and startup/refresh merges.

## Blockers

Full qBittorrent feature parity is still blocked by remaining unported modules and share-rule policy details. Real share/seeding stop enforcement needs a Swift domain layer that keeps seeding handles alive, tracks ratio/time thresholds, defines qBittorrent's any/all matching semantics, and reconciles forced torrents and remove-with-content policy. This slice implements the nearest working fallback by stabilizing the engine boundary those later modules will depend on.
