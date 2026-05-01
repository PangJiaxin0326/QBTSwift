# Preferences Inventory

Inspected upstream paths:

- `qBittorrent/src/base/preferences.h`
- `qBittorrent/src/base/preferences.cpp`
- `qBittorrent/src/base/settingsstorage.h`
- `qBittorrent/src/base/settingsstorage.cpp`
- `qBittorrent/src/gui/optionsdialog.h`
- `qBittorrent/src/gui/optionsdialog.cpp`
- `qBittorrent/src/gui/optionsdialog.ui`
- `qBittorrent/src/gui/advancedsettings.h`
- `qBittorrent/src/gui/advancedsettings.cpp`
- `qBittorrent/src/gui/watchedfolderoptionsdialog*`
- `qBittorrent/src/gui/banlistoptionsdialog*`
- `qBittorrent/src/gui/ipsubnetwhitelistoptionsdialog*`

Retain:

- Typed preference groups for general UI behavior, transfer-list display, confirmations, add-torrent defaults, download paths, watched folders, connection/proxy use, speed scheduler, RSS, search, and macOS desktop integration.
- Explicit defaults close to upstream where they are product behavior, such as exit/delete confirmations on, toolbar/status bar on, status filter sidebar visible, search disabled until enabled, and network proxy off.
- A durable settings layer with typed load/store, dirty tracking, explicit save, and migration room for old keys.
- Preference editing as staged state: load current values into a view model, validate edits, then apply changes to repositories/services on save.
- Watched-folder download rules as typed codable preferences with per-folder save path, category, tags, start behavior, enabled state, recursive scanning, duplicate/overlap validation, security-scoped bookmarks, and Downloads settings editing.
- Scheduler concepts: start time, end time, and days selector.
- Search/RSS settings owned by preferences but implemented by their feature services.
- Advanced settings as a separate expert surface that writes through narrow service protocols, especially for torrent-session tuning.
- Advanced session settings for incoming connection behavior, listen port, UPnP/NAT-PMP mapping, global/per-torrent connection caps, HTTP/SOCKS5 proxy profile use, normal/alternative speed limits, scheduler state, DHT/PeX/LSD toggles, outgoing connection speed, request queue size, and DHT bootstrap nodes.
- Window/list state persistence for main window, transfer table, torrent properties, RSS splitters/open folders, and search tabs/header.

Drop or defer:

- Drop Qt theme/style plumbing, Qt widget state blobs, non-macOS tray/startup branches, and legacy cross-platform UI paths.
- Defer WebUI/API, dynamic DNS, SMTP notifications, autorun commands, auto-shutdown actions, embedded tracker controls, IP ban list import, and full legacy settings import until those features enter scope.
- Defer remaining low-level proxy and advanced knobs such as SOCKS4, proxy authentication, hostname lookup toggles, anonymous mode, encryption policy, and queue/share policy surfaces until the corresponding Swift domain and bridge contracts are defined.
- Defer arbitrary custom UI theme files unless a native SwiftUI theming plan is requested.

Implemented advanced session-settings slice:

- `AppPreferences`, `PreferencesRepository`, and `PreferencesViewModel` persist and validate the item 16 connection, proxy, speed, BitTorrent, and advanced libtorrent settings.
- `SettingsPlaceholderView` exposes native macOS tabs for Connection, Proxy, Speed, BitTorrent, and Advanced settings with staged Apply/Cancel/Reset behavior.
- `TorrentSessionSettingsApplying` accepts a Swift-native `TorrentSessionSettings` snapshot so the UI and view models do not know about libtorrent or Objective-C++ bridge types.
- `MainWindowViewModel.loadPreferences()` quietly applies the loaded session settings before startup watched-folder imports begin, and the app skips those imports if the initial session apply fails. Watched-folder scans also wait until the latest active session-settings apply chain revision has completed successfully, recheck that revision after scanning/reserving candidates and after an add returns, release stale reservations, and schedule a fresh scan if a later Settings Apply starts mid-scan. Runtime session-setting diffs are measured from the last successfully applied `TorrentSessionSettings` snapshot, so a failed proxy/rate/session apply remains pending and a later metadata-only preference edit cannot unblock watched-folder imports until the desired runtime settings apply successfully. Watched-folder engine adds participate in the same admission chain as session-setting applies; if Settings Apply starts while an automatic add is already in flight, the stale torrent handle is removed without deleting files and the source is retried under the latest proxy/rate/session settings before persistence records success.
- `LibtorrentTorrentEngine`, `LibtorrentDownloader`, and `QBTLibtorrentBridge` apply runtime-safe session settings through the narrow bridge, including PeX torrent flags, transfer-rate accounting knobs, and per-torrent connection caps for current and future transfers.
- `SpeedSchedulerEvaluator` preserves qBittorrent's inverted overnight-schedule behavior, and `NetworkPreferences.proxyConfiguration(for:)` maps per-feature proxy profile toggles to the shared downloader/session configuration surface.

Recommended Swift contracts:

- `AppPreferences`: value snapshot grouped by `General`, `Downloads`, `Connection`, `Speed`, `RSS`, `Search`, `Advanced`, and `MacOSIntegration`.
- `PreferencesRepository`: actor for loading, saving, observing, and migrating durable preferences.
- `PreferenceKey<Value>`: typed key/default metadata for low-level storage.
- `PreferencesViewModel`: `@MainActor` staged editor with apply/cancel/reset flows.
- `PreferencesValidator`: clamps and validates ports, history lengths, refresh intervals, scheduler ranges, paths, and proxy credentials.
- `TorrentSessionSettingsApplying`: protocol used by preferences to apply engine/session settings without exposing bridge types.
- `WatchedFolderPreferencesStore`: focused store for automatic-add folder rules.
- `MacOSIntegrationPreferences`: dock badge, menu bar item, notifications, and sleep-inhibition toggles.

Recommended tests:

- Defaults load correctly from an empty in-memory store.
- Mutating one preference group preserves unrelated groups.
- Validation rejects invalid ports and clamps bounded values such as search history and save-path history.
- Staged edits do not write to repositories or services until apply.
- Scheduler day/time values round-trip through persistence.
- Proxy profile toggles for BitTorrent, RSS, and general requests persist independently.
- Advanced settings adapter calls only the relevant service methods when values change.
- Live session-setting application is covered for settings diffing, bridge payload mapping, main-window preference application, validation failures, and scheduler/proxy helper behavior.
