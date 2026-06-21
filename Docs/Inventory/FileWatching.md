> **TorrentKit migration note:** the libtorrent Objective-C++ bridge was replaced by the in-tree pure-Swift `TorrentKit` package. Mentions below of `LibtorrentTorrentEngine`, `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests` are historical (those files were deleted); the live engine is `TorrentKitTorrentEngine` over `TorrentKit/`. See `TorrentEngineBoundary.md` and `TorrentKit/DESIGN.md`.

# File Watching Inventory

Inspected upstream paths:

- `qBittorrent/src/base/torrentfileswatcher.h`
- `qBittorrent/src/base/torrentfileswatcher.cpp`
- `qBittorrent/src/base/torrentfileguard.h`
- `qBittorrent/src/base/torrentfileguard.cpp`
- `qBittorrent/src/base/bittorrent/addtorrentparams.*`
- `qBittorrent/src/base/bittorrent/sessionimpl.cpp`
- `qBittorrent/src/gui/watchedfolderoptionsdialog*`
- `qBittorrent/src/gui/optionsdialog*`

Swift target module and public surface:

- `WatchedTorrentAddOptions`: Swift-native save directory, category, tags, and start-immediately options for automatic adds.
- `WatchedFolderRule`: codable, identifiable watched-folder preference with enabled state, direct/recursive scanning, source folder, optional security-scoped bookmarks, and per-folder add options.
- `WatchedTorrentFolderService`: actor that validates watched-folder rules, scans for `.torrent` files, reserves candidates before import, marks success/failure, and remembers imported source paths to prevent repeated adds.
- `AppPreferences.DownloadPreferences.watchedFolders`, `PreferencesRepository`, `PreferencesViewModel`, and `SettingsPlaceholderView` persist and edit watched-folder rules from the Downloads settings pane, including folder pickers that create durable security-scoped bookmarks.
- `MainWindowViewModel.scanAndImportWatchedFolders()` and `runWatchedFolderImports()` connect configured rules to `TorrentEngineServicing.addTorrentFile` and the existing transfer list/persistence path after the latest session-settings apply revision has completed successfully; automatic adds are admitted through the shared session-settings engine-operation chain so a Settings Apply that starts during an in-flight add causes the stale handle to be removed and the source to be retried before success is persisted.

Behavior retained:

- Watches local folders for `.torrent` files with per-folder save path, category, tags, and start-paused/start-immediately options.
- Supports enabled/disabled rules and an explicit recursive scan option.
- Validates watched folders and save directories before apply/import, including duplicate and overlapping watched-folder detection. Disabled rules are retained but skipped by validation/import so offline external-volume rules do not block unrelated preference edits.
- Skips hidden files and package descendants, only imports regular `.torrent` files, and sorts candidates by normalized path for deterministic behavior.
- Uses a reservation/success/failure duplicate guard so scans do not mark a source consumed until an import is in progress or has completed.
- Treats engine duplicate rejections as consumed watched-folder sources to avoid retry loops.
- Holds security-scoped access while scanning and while submitting watched-folder torrent files to the engine.
- Honors per-folder start-paused behavior through the Swift request and libtorrent bridge.

Behavior intentionally dropped or deferred:

- `.magnet` sidecar file importing is deferred; this PLAN slice is scoped to automatic `.torrent` adds.
- Removing or renaming source `.torrent` files after import is deferred until product direction decides whether QBTSwift should mutate watched folders.
- Native filesystem event streams and network-folder polling heuristics are deferred; the app currently runs a periodic Swift scan after preferences load and after settings apply, with scans gated behind the latest active torrent session-settings apply chain revision and restarted if a newer revision appears after scan entry, candidate reservation, in-flight engine add, or the final pre-persistence revision check.
- Upstream's automatic subfolder-to-category/save-path modes are deferred behind the explicit per-folder rule model.

Tests added:

- `FeatureFallbackServicesTests.watchedFolderScanRecursesAndKeepsPerFolderAddOptions`
- `FeatureFallbackServicesTests.watchedFolderDuplicateGuardChangesStateOnlyAfterReservationOrSuccessfulImport`
- `FeatureFallbackServicesTests.watchedFolderValidationRejectsInvalidPathsAndDuplicateRules`
- `PreferencesViewModelTests.watchedFolderRulesPersistAndValidateConfiguredPaths`
- `MainWindowViewModelTests.watchedFolderScanImportsTorrentFilesThroughEngineAndPersistence`
- `MainWindowViewModelTests.loadPreferencesWaitsForSessionSettingsBeforeWatchedFolderImports`
- `MainWindowViewModelTests.manualPreferenceApplyWaitsForSessionSettingsBeforeWatchedFolderScan`
- `MainWindowViewModelTests.watchedFolderScanWaitsForOverlappingLatestSessionSettingsApply`
- `MainWindowViewModelTests.watchedFolderScanStopsWhenOverlappingLatestSessionSettingsApplyFails`
- `MainWindowViewModelTests.watchedFolderScanRestartsWhenSettingsApplyStartsAfterScanEntry`
- `MainWindowViewModelTests.watchedFolderScanRestartsWhenSettingsApplyStartsDuringEngineAdd`
- `MainWindowViewModelTests.nonRuntimePreferenceEditRetriesFailedSessionSettingsBeforeWatchedFolderScan`
- `LibtorrentTorrentEngineTests.delayedStartDownloaderStartWaitTimesOutWhenStartNeverArrives`
- `LibtorrentTorrentEngineTests.actorPassesStartPausedTorrentFileRequestToDownloader`
- `LibtorrentTorrentEngineTests.actorNormalizesDuplicateTorrentFileBridgeErrors`

Blockers:

- Product direction is needed before deleting, moving, or renaming imported source torrent files.
- Product direction is needed before adding upstream-compatible `.magnet` watched-file support.
