> **TorrentKit migration note:** the libtorrent Objective-C++ bridge was replaced by the in-tree pure-Swift `TorrentKit` package. Mentions below of `LibtorrentTorrentEngine`, `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests` are historical (those files were deleted); the live engine is `TorrentKitTorrentEngine` over `TorrentKit/`. See `TorrentEngineBoundary.md` and `TorrentKit/DESIGN.md`.

# Preferences Inventory

Describes the preferences code that exists today. QBTSwift is scoped solely to downloading torrents and magnets; only the preference groups needed for that flow are implemented.

## Implemented

- `AppPreferences`: value snapshot grouped into `DownloadPreferences`, `ConfirmationPreferences`, `TransferListPreferences`, `NetworkPreferences`, `SpeedPreferences`, `AdvancedPreferences`, and `MacOSIntegrationPreferences`.
- `PreferencesRepository`: actor that loads, saves, and persists durable preferences via `SettingsStore`.
- `PreferencesViewModel`: `@MainActor` staged editor with apply/cancel/reset flows, validation, and watched-folder rule editing.
- `SettingsPlaceholderView`: native macOS tabs for Connection, Proxy, Speed, BitTorrent, and Advanced settings with staged Apply/Cancel/Reset behavior.
- `TorrentSessionSettingsApplying`: protocol that accepts a Swift-native `TorrentSessionSettings` snapshot so the UI and view models never see libtorrent or C++ shim types.
- Watched-folder download rules (`WatchedFolderRule`) are typed codable preferences with per-folder save path, category, tags, start behavior, enabled state, recursive scanning, and duplicate/overlap validation.
- `SpeedSchedulerEvaluator` preserves qBittorrent's inverted overnight-schedule behavior.
- `NetworkProxyConfiguration+Preferences` maps per-feature proxy profile toggles to the shared downloader/session configuration surface.

## Session-settings application

- `MainWindowViewModel.loadPreferences()` quietly applies the loaded session settings before startup watched-folder imports begin, and the app skips those imports if the initial session apply fails. Watched-folder scans wait until the latest active session-settings apply chain revision has completed successfully, recheck that revision after scanning/reserving candidates and after an add returns, release stale reservations, and schedule a fresh scan if a later Settings Apply starts mid-scan. Runtime session-setting diffs are measured from the last successfully applied `TorrentSessionSettings` snapshot, so a failed proxy/rate/session apply remains pending and a later metadata-only preference edit cannot unblock watched-folder imports until the desired runtime settings apply successfully. Watched-folder engine adds participate in the same admission chain; if Settings Apply starts while an automatic add is in flight, the stale torrent handle is removed without deleting files and the source is retried under the latest settings before persistence records success.
- `LibtorrentTorrentEngine`, `LibtorrentDownloader`, and `LibtorrentNativeBridge` apply runtime-safe session settings through the narrow bridge, including PeX torrent flags, transfer-rate accounting knobs, and per-torrent connection caps for current and future transfers.

## Tests

- Defaults load correctly from an empty in-memory store.
- Mutating one preference group preserves unrelated groups.
- Staged edits do not write to repositories or services until apply.
- Scheduler day/time values round-trip through persistence.
- Proxy profile toggles for BitTorrent and general requests persist independently.
- Live session-setting application is covered for settings diffing, bridge payload mapping, main-window preference application, validation failures, and scheduler/proxy helper behavior.
